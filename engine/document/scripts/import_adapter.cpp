#include "document/scripts/import_adapter.h"

#include <sqlite3.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <ios>
#include <map>
#include <sstream>
#include <system_error>
#include <utility>
#include <vector>

#include "base/default_font.h"
#include "base/file_read.h"
#include "base/hash.h"
#include "base/json.h"
#include "community/hydra/hydra_isf.h"
#include "community/isf/isf.h"
#include "community/p5js/adapter_p5_shader.h"
#include "community/quickjs/script.h"
#include "community/script_runner/script_runner.h"
#include "community/sites/adapter_net.h"
#include "community/sites/adapter_shadertoy_json.h"
#include "community/sites/site_adapter.h"
#include "community/three/three_material.h"
#include "community/three/tsl_shelf.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/fx_put.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/paths.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/recipes.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// Writes the animated parameters of imported code as keyframes on the layer
// that carries the effect `fx`, so that the user can edit them. A straight line
// needs only two keyframes; any other motion gets one keyframe per sample,
// HYDRA_STEP seconds apart.
void doc_door_keys(Doc& d, int layer, const std::string& fx,
                   const std::vector<HydraParameter>& moving) {
  for (const HydraParameter& k : moving) {
    if (k.keys.empty()) continue;
    const std::string name = doc_screen_parameter(fx, k.name);
    if (adapter_line(k.keys))
      doc_key(d, layer, name.c_str(), 0, k.keys[0]),
          doc_key(d, layer, name.c_str(), ADAPTER_LINE_ENDS,
                  adapter_line_end(k.keys));
    else
      for (size_t i = 0; i < k.keys.size(); ++i)
        doc_key(d, layer, name.c_str(), (double)i * HYDRA_STEP, k.keys[i]);
  }
}

// Extracts the shader of a p5.js sketch as an effect stored beside the sketch,
// as a .fs file and a .vs file. Returns the text of the .fs file. Returns an
// empty string when the sketch has no usable shader; `why` is then set if the
// sketch has a shader that cannot be used.
std::string doc_p5_shaded(const std::filesystem::path& file,
                          std::vector<HydraParameter>& moving,
                          std::string& why) {
  Script run(file.generic_string(),
             (doc_engine("third_party/js/p5") / "p5.min.js").generic_string());
  const std::string got = run.said("__shaded_take(30)");
  std::string fs, vs;
  if (!run.ok()) return why = run.trouble(), "";
  if (got.empty() || !adapter_p5_shader(got, fs, vs, moving, why)) return "";
  std::ofstream(std::filesystem::path(file).replace_extension(".fs")) << fs;
  std::ofstream(std::filesystem::path(file).replace_extension(".vs")) << vs;
  return fs;
}

std::string doc_json_object(const rapidjson::Value& of, const char* name) {
  const auto it = of.FindMember(name);
  if (it == of.MemberEnd() || !it->value.IsObject()) return {};
  rapidjson::StringBuffer buf;
  rapidjson::Writer<rapidjson::StringBuffer> writer(buf);
  it->value.Accept(writer);
  return buf.GetString();
}

// Writes a Filament .mat beside the GLB and attaches it as custom material fx
// when part `p` uses a three.js ShaderMaterial or RawShaderMaterial.
void doc_three_shader(Doc& d, Script& run, const std::filesystem::path& file,
                      int p, int solid) {
  const std::string said =
      run.said("__three_shader(" + std::to_string(p) + ")");
  if (said.empty()) return;
  rapidjson::Document json;
  json.Parse(said.c_str());
  if (json.HasParseError() || !json.IsObject()) return;
  const auto vert = json.FindMember("vert");
  const auto frag = json.FindMember("frag");
  if (vert == json.MemberEnd() || frag == json.MemberEnd() ||
      !vert->value.IsString() || !frag->value.IsString())
    return;
  ThreeMaterialSpec spec;
  spec.name = file.stem().generic_string() + "_" + std::to_string(p);
  spec.vertSrc = vert->value.GetString();
  spec.fragSrc = frag->value.GetString();
  spec.definesJson = doc_json_object(json, "defines");
  spec.uniformsJson = doc_json_object(json, "uniforms");
  const auto trans = json.FindMember("transparent");
  spec.transparent = trans != json.MemberEnd() && trans->value.IsBool() &&
                     trans->value.GetBool();
  const auto side = json.FindMember("side");
  spec.side = side != json.MemberEnd() && side->value.IsInt()
                  ? side->value.GetInt()
                  : 0;
  const auto raw = json.FindMember("raw");
  spec.isRaw =
      raw != json.MemberEnd() && raw->value.IsBool() && raw->value.GetBool();
  std::string matText, why;
  if (!three_build_filament_material(spec, matText, why)) {
    std::fprintf(stderr, "three.js ShaderMaterial %s part %d: %s\n",
                 file.generic_string().c_str(), p, why.c_str());
    return;
  }
  const std::filesystem::path matPath =
      file.parent_path() /
      (file.stem().generic_string() + "-" + std::to_string(p) + ".mat");
  std::ofstream out(matPath, std::ios::binary | std::ios::trunc);
  out.write(matText.data(), (std::streamsize)matText.size());
  out.close();
  const std::string matStr = matPath.generic_string();
  const std::vector<std::string> existing = doc_fx_list(d, solid, true);
  if (std::find(existing.begin(), existing.end(), matStr) == existing.end())
    doc_fx_file(d, solid, matStr.c_str(), d.stage ? d.stage->now : 0.0);
}

// Creates or updates one part of a three.js scene as a solid layer. The mesh is
// written as a .glb file beside the script, the material comes from the scene,
// and the layer is placed where the scene places the part. The layer's js_part
// property holds `p`, so that the script can find its part again (see
// __three_each in community/p5js/p5_stand.h). Passing `solid` as 0 creates a
// new layer; otherwise that layer is updated. Returns the layer, or 0 on
// failure.
int doc_three_part(Doc& d, Script& run, const std::filesystem::path& file,
                   int p, int solid) {
  const std::vector<uint8_t> shape =
      run.bytes("__three_glb(" + std::to_string(p) + ")");
  const std::filesystem::path glb =
      file.parent_path() /
      (file.stem().generic_string() + "-" + std::to_string(p) + ".glb");
  std::ofstream out(glb, std::ios::binary);
  out.write((const char*)shape.data(), (std::streamsize)shape.size());
  out.close();
  // The scene reports the number of copies, the fill color, the metallic and
  // roughness of its material, and whether the mesh has a look of its own.
  std::istringstream says(run.said("__three_says(" + std::to_string(p) + ")"));
  int most = 1, ownLook = 0;
  double metal = 0, rough = 1;
  std::string colour;
  says >> most >> colour >> metal >> rough;
  if (!(says >> ownLook)) ownLook = 0;
  if (!solid && !(solid = doc_add(d, "solid", glb.generic_string().c_str())))
    return 0;
  int maxCopies = 1000;
  {
    const std::string src = read_text(file);
    if (const size_t pos = src.find("--max_copies:"); pos != std::string::npos)
      maxCopies = std::max(0, std::atoi(src.c_str() + pos + 13));
  }
  doc_say(d, solid, "fill", ownLook ? "" : colour.c_str());
  doc_set(d, solid, "metallic", metal), doc_set(d, solid, "roughness", rough),
      doc_set(d, solid, "copies",
              maxCopies > 0 ? std::min(most, maxCopies) : most);
  doc_say(d, solid, "script", file.generic_string().c_str()),
      doc_set(d, solid, "js_part", p);
  doc_three_shader(d, run, file, p, solid);
  return solid;
}

double doc_json_number(const rapidjson::Value& of, const char* name,
                       double otherwise) {
  const auto it = of.FindMember(name);
  return it != of.MemberEnd() && it->value.IsNumber() ? it->value.GetDouble()
                                                      : otherwise;
}

std::string doc_json_word(const rapidjson::Value& of, const char* name,
                          const char* otherwise) {
  const auto it = of.FindMember(name);
  return it != of.MemberEnd() && it->value.IsString() ? it->value.GetString()
                                                      : otherwise;
}

int doc_three_light_count(const std::string& said) {
  rapidjson::Document json;
  json.Parse(said.c_str());
  return json.HasParseError() || !json.IsArray() ? 0 : (int)json.Size();
}

// A light's type is its file keyframe and js_light is bookkeeping; neither is
// an editable light value, so both are written directly.
bool doc_light_index(Doc& d, int light, int k) {
  return doc_change(
      d,
      sqlite3_mprintf("insert into keyframe(layer, name, at, value) values(%d, "
                      "'js_light', 0.0, %d) on conflict do update set value = "
                      "excluded.value, easing = null",
                      light, k));
}

bool doc_light_type(Doc& d, int light, const std::string& type) {
  return doc_change(
      d, sqlite3_mprintf(
             "insert into keyframe(layer, name, at, value) values(%d, 'file', "
             "0.0, %Q) on conflict do update set value = excluded.value, "
             "easing = null",
             light, type.c_str()));
}

// Creates or updates the light layers of one imported three.js scene group.
// Lights whose index no longer exists in the scene are removed; lights without
// the scene's js_light bookkeeping are left alone. Returns how many lights the
// scene reported.
int doc_three_lights(Doc& d, Script& run, const std::filesystem::path& file,
                     int group) {
  rapidjson::Document json;
  json.Parse(run.said("__three_lights()").c_str());
  if (json.HasParseError() || !json.IsArray()) return 0;
  const std::string script = file.generic_string();
  std::map<int, int> had;
  for (const int t : doc_layers(d))
    if (doc_word(d, t, "kind") == "light" &&
        doc_word(d, t, "script") == script &&
        (int)doc_number(d, t, "parent", 0, 0) == group) {
      const int k = (int)doc_number(d, t, "js_light", 0, -1);
      if (k >= 0) had[k] = t;
    }
  for (rapidjson::SizeType i = 0; i < json.Size(); ++i) {
    if (!json[i].IsObject()) continue;
    const rapidjson::Value& one = json[i];
    const int k = (int)i;
    const std::string type = doc_json_word(one, "type", "point");
    if (!doc_among("sun point spot", type.c_str())) continue;
    int light = had.count(k) ? had[k] : 0;
    if (light && doc_word(d, light, "file") != type)
      doc_light_type(d, light, type);
    if (!light && !(light = doc_add(d, "light", type.c_str()))) continue;
    // doc_parent keeps a layer where it stood; the scene's own coordinates are
    // written after it instead.
    if (group && (int)doc_number(d, light, "parent", 0, 0) != group)
      doc_set(d, light, "parent", group);
    const std::string name =
        file.stem().generic_string() + " Light " + std::to_string(k + 1);
    const std::string fill = doc_json_word(one, "color", "ffffff");
    doc_say(d, light, "name", name.c_str());
    doc_say(d, light, "fill", fill.c_str());
    doc_set(d, light, "x", doc_json_number(one, "x", 0));
    doc_set(d, light, "y", doc_json_number(one, "y", 0));
    doc_set(d, light, "z", doc_json_number(one, "z", 0));
    doc_set(d, light, "rotate_x", doc_json_number(one, "rx", 0));
    doc_set(d, light, "rotate_y", doc_json_number(one, "ry", 0));
    doc_set(d, light, "rotate", doc_json_number(one, "rz", 0));
    doc_set(d, light, "intensity", doc_json_number(one, "intensity", 1));
    if (type != "sun")
      doc_set(d, light, "falloff", doc_json_number(one, "falloff", 10));
    if (type == "spot")
      doc_set(d, light, "cone", doc_json_number(one, "cone", 30));
    doc_set(d, light, "shadows", doc_json_number(one, "shadows", 0));
    doc_say(d, light, "script", script.c_str());
    doc_light_index(d, light, k);
    had.erase(k);
  }
  for (const auto& [_, light] : had) doc_remove(d, light);
  return (int)json.Size();
}

// Called when the code of a three.js scene is saved. Rebuilds its parts and
// lights so that they match the scene as it is now. Existing layers stay in
// their groups, new ones are added, and layers whose part or light no longer
// exists are removed. Returns the reason the code cannot run, or an empty
// string.
std::string doc_three_saved(Doc& d, const std::filesystem::path& file) {
  Script run(file.generic_string(),
             (doc_engine("third_party/js/p5") / "p5.min.js").generic_string());
  const int parts = std::atoi(run.said("__three_parts()").c_str());
  if (!run.ok()) return run.trouble();
  if (!parts) return "this three.js scene drew no meshes";
  // The solids made from this script, grouped by their parent layer; 0 means no
  // parent. A group key is also kept where one of the script's light layers is.
  std::map<int, std::vector<int>> stood;
  std::map<int, bool> groups;
  std::vector<int> gone;
  for (const int t : doc_layers(d))
    if (doc_word(d, t, "script") == file.generic_string()) {
      const int group = (int)doc_number(d, t, "parent", 0, 0);
      if (doc_word(d, t, "kind") == "solid")
        stood[group].push_back(t), groups[group] = true;
      else if (doc_word(d, t, "kind") == "light" &&
               doc_number(d, t, "js_light", 0, -1) >= 0)
        groups[group] = true;
    }
  doc_act(d);
  const bool together = d.act.together;
  d.act.together = true;
  for (const auto& [group, layers] : stood) {
    std::map<int, int> part;
    for (const int t : layers) part[(int)doc_number(d, t, "js_part", 0, 0)] = t;
    for (int p = 0; p < parts; ++p) {
      const int solid =
          doc_three_part(d, run, file, p, part.count(p) ? part[p] : 0);
      if (solid && !part.count(p) && group) doc_set(d, solid, "parent", group);
      part.erase(p);
    }
    for (const auto& [_, t] : part) gone.push_back(t);
  }
  for (const auto& [group, _] : groups) doc_three_lights(d, run, file, group);
  for (const int t : gone) doc_remove(d, t);
  d.act.together = together;
  doc_acted(d);
  return "";
}

// Called when Hydra code is saved. Converts it to an ISF effect again and
// re-creates the keyframes of its animated parameters on every layer that uses
// the effect. Returns the reason the code cannot run, or an empty string.
std::string doc_hydra_saved(Doc& d, const std::filesystem::path& file,
                            const std::string& text) {
  std::string why, isf;
  std::vector<HydraParameter> moving;
  if (!hydra_isf(doc_folders("extensions/hydra").back().generic_string(),
                 adapter_page(text), 30.0, isf, moving, why))
    return why;
  const std::string made =
      std::filesystem::path(file).replace_extension(".fs").generic_string();
  std::ofstream(made) << isf;
  doc_act(d);
  for (const int t : doc_layers(d))
    if (doc_word(d, t, "fx").find(made) != std::string::npos)
      doc_door_keys(d, t, made, moving);
  doc_acted(d);
  return "";
}

// Called when the code of a p5.js sketch whose shader is an effect is saved.
// Extracts the effect again and re-creates its keyframes on every layer that
// uses it. Returns the reason the code cannot run, or an empty string.
std::string doc_p5_shaded_saved(Doc& d, const std::filesystem::path& file) {
  std::string why;
  std::vector<HydraParameter> moving;
  if (doc_p5_shaded(file, moving, why).empty()) return why;
  const std::string made =
      std::filesystem::path(file).replace_extension(".fs").generic_string();
  doc_act(d);
  for (const int t : doc_layers(d))
    if (doc_word(d, t, "fx").find(made) != std::string::npos)
      doc_door_keys(d, t, made, moving);
  doc_acted(d);
  return "";
}

// Called when TSL code is saved. Re-runs tsl_shelf and overwrites the WGSL
// files beside it so that layers using them pick up the change. Returns the
// reason the code cannot run, or an empty string.
std::string doc_tsl_saved(Doc& d, const std::filesystem::path& file) {
  const std::string text = read_text(file);
  std::string effect, points, why;
  if (!tsl_shelf(doc_engine("third_party/js/three").generic_string(),
                 doc_engine("community/three_shading_language_to_shelf")
                     .generic_string(),
                 text, file.stem().generic_string(), effect, points, why))
    return why;
  const std::string stem = file.stem().generic_string();
  if (!effect.empty())
    std::ofstream(file.parent_path() / (stem + ".effect.wgsl")) << effect;
  if (!points.empty())
    std::ofstream(file.parent_path() / (stem + ".points.wgsl")) << points;
  return "";
}

}  // namespace

int doc_door(Doc& d, const std::string& said, int picked) {
  std::string word = said, why;
  std::error_code wrong;
  // A link to an OpenProcessing sketch is downloaded first.
  if (const std::string work = adapter_site_work(said);
      !work.empty() &&
      (word =
           adapter_openprocessing(
               work, doc_folders("sites").back() / "openprocessing" / work, why)
               .generic_string())
          .empty())
    return d.error = why, 0;
  std::string text = word;
  // If `word` is a short path of an existing file, read the code from it.
  // Otherwise `word` is the code.
  if (word.size() < 1024 && std::filesystem::is_regular_file(word, wrong))
    text = read_text(word);
  const std::filesystem::path folder = doc_folders("programs").back();
  // True when the code is already a file in the programs/ folder. It is
  // then used where it is and not stored again.
  const bool kept = std::filesystem::path(word).parent_path() == folder;
  // Libraries that the page loads: each file's name and the place it was
  // downloaded to.
  std::vector<std::pair<std::string, std::filesystem::path>> libraries;
  const std::filesystem::path brought = doc_folders("libraries").back();
  text = adapter_page(text,
                      text != word ? std::filesystem::path(word).parent_path()
                                   : std::filesystem::path{},
                      [&](const std::string& url) {
                        // A web address is not a usable file name, so the name
                        // is the FNV-1a hash of the address. Each address is
                        // downloaded once.
                        const uint64_t mark = fnv1a64(url);
                        const std::string name =
                            std::to_string(mark & 0xffffff) + ".js";
                        std::filesystem::create_directories(brought, wrong);
                        if (!std::filesystem::exists(brought / name, wrong) &&
                            !adapter_fetch(url, brought / name))
                          return std::string();
                        libraries.push_back({name, brought / name});
                        return name;
                      });
  if (text != word)
    text =
        adapter_shader_files(text, std::filesystem::path(word).parent_path());
  const bool tabs = adapter_has(text, "\"renderpass\"");
  // A Shadertoy file with all its tabs is converted here to one ISF file, as
  // Hydra code is.
  if (tabs) {
    std::string why;
    if ((text = adapter_shadertoy(text, why)).empty()) return d.error = why, 0;
  }
  // `came` keeps the text as it arrived, before Hydra conversion. `told` is its
  // JavaScript form.
  const std::string came = text, form = tabs ? "shadertoy" : adapter_form(text),
                    told = adapter_js(text, form);
  // Text kept in programs/ as a file of its own: named by its form and
  // the FNV-1a hash of the text (its last four hex digits), so different code
  // gets a different file, written once. Code already a file in the shelf is
  // used as it is when `as_is`.
  const auto stored = [&](const char* ext, bool as_is = true) {
    const uint64_t mark = fnv1a64(text);
    char tail[16];
    std::snprintf(tail, sizeof tail, "-%04llx",
                  (unsigned long long)(mark & 0xffff));
    std::filesystem::create_directories(folder, wrong);
    const std::filesystem::path file =
        kept && as_is ? std::filesystem::path(word)
                      : folder / (adapter_name(form) + tail + ext);
    if (!std::filesystem::exists(file, wrong)) std::ofstream(file) << text;
    return file;
  };
  // An SVG comes in as editable path shapes by default, so its points can be
  // moved and an expression can drive them (doc_svg_paths makes its own
  // change). A drawing that cannot be turned into shapes faithfully is placed
  // as a picture instead, which plays its CSS animations if it has any
  // (image_canvas).
  if (form == "svg") {
    const std::filesystem::path file = stored(".svg");
    if (const int on = doc_svg_paths(d, file.generic_string().c_str()))
      return on;
    doc_act(d);
    const int on = doc_add(d, "image", file.generic_string().c_str());
    if (!on) d.act.ok = false;
    return doc_acted(d) && on ? on : 0;
  }
  // A pen's CSS moves the letters of the text layer picked, or of a new text
  // when no text is picked (community/css). It is kept in programs/ as
  // a .css file and put on the layer's effect list as an expression; a text
  // not split yet is split into letters.
  if (form == "css") {
    const std::filesystem::path file = stored(".css");
    doc_act(d);
    const int on = picked && doc_word(d, picked, "kind") == "text"
                       ? picked
                       : doc_add(d, "text", default_font());
    if (!on) return d.act.ok = false, doc_acted(d), 0;
    if (doc_word(d, on, "split").empty() || doc_word(d, on, "split") == "none")
      doc_say(d, on, "split", "letters");
    doc_fx_file(d, on, file.generic_string().c_str(), d.stage->now);
    return doc_acted(d) ? on : 0;
  }
  // An After Effects expression goes on the selected layer as one of its
  // expressions, the text kept as it was posted (community/sites/adapter.cpp
  // runs it). With no layer selected there is nothing for it to be on.
  if (form == "after_effects") {
    if (!picked)
      return d.error = "select the layer this expression is for, then paste", 0;
    const std::filesystem::path file = stored(".js");
    doc_act(d);
    doc_fx_file(d, picked, file.generic_string().c_str(), d.stage->now);
    return doc_acted(d) ? picked : 0;
  }
  // three.js Shading Language is written as shelf files by three.js's own
  // builder (community/three/tsl_shelf.h): the colour as an effect, on the
  // selected layer or on a rectangle over the canvas, and what moves the
  // mesh's points as a points file on the same layer.
  if (form == "tsl") {
    std::string effect, points, why;
    if (!tsl_shelf(doc_engine("third_party/js/three").generic_string(),
                   doc_engine("community/three_shading_language_to_shelf")
                       .generic_string(),
                   came, adapter_name(form), effect, points, why))
      return d.error = why, 0;
    // The original TSL is stored as a .js file so the user can edit and
    // hot-reload it (doc_tsl_saved). The WGSL files are named after the .js
    // stem so that doc_tsl_saved can find and overwrite them on save.
    const std::filesystem::path tsl_file = stored(".js");
    const std::string stem = tsl_file.stem().generic_string();
    std::filesystem::path made[2];
    if (!effect.empty()) {
      made[0] = tsl_file.parent_path() / (stem + ".effect.wgsl");
      std::ofstream(made[0]) << effect;
    }
    if (!points.empty()) {
      made[1] = tsl_file.parent_path() / (stem + ".points.wgsl");
      std::ofstream(made[1]) << points;
    }
    doc_act(d);
    int layer = picked;
    if (!layer && (layer = doc_add(d, "shape", "rect")) &&
        doc_say(d, layer, "name", adapter_name(form).c_str()))
      doc_fit(d, layer, "stretch");
    if (!layer) return d.act.ok = false, doc_acted(d), 0;
    for (const std::filesystem::path& file : made)
      if (!file.empty())
        doc_fx_file(d, layer, file.generic_string().c_str(), d.stage->now);
    return doc_acted(d) ? layer : 0;
  }
  const bool hydra = form == "hydra",
             shader = hydra || form == "shadertoy" || form == "sandbox" ||
                      form == "twigl" || form == "bonzomatic";
  std::vector<HydraParameter> moving;
  // Hydra code is converted to an ISF effect and stored in that form. The
  // converter is hydra_isf.cpp.
  if (hydra) {
    std::string why, isf;
    if (!hydra_isf(doc_folders("extensions/hydra").back().generic_string(),
                   text, 30.0, isf, moving, why))
      return d.error = why, 0;
    text = isf;
  }
  if (!shader && !script_is_sketch(told))
    return d.error = "this is not code that Motolii can read", 0;
  // Hydra code is stored converted, even when it came from the shelf.
  const std::filesystem::path file = stored(shader ? ".fs" : ".js", !hydra);
  const std::string name = adapter_name(form);
  // The pictures and data that the code loads are copied from the place it came
  // from to beside the stored file.
  if (word != came && !kept)
    adapter_files(text, std::filesystem::path(word).parent_path(), file);
  // The code needs its libraries beside it, as it needs its images.
  for (const auto& [name, from] : libraries) {
    const std::filesystem::path to = file.parent_path() / file.stem();
    std::filesystem::create_directories(to, wrong);
    std::filesystem::copy_file(
        from, to / name, std::filesystem::copy_options::skip_existing, wrong);
  }
  // The Hydra code as it was written is kept beside the converted effect. The
  // Create tab lists this file under Code.
  if (hydra)
    std::ofstream(file.parent_path() /
                  (file.stem().generic_string() + ".hydra"))
        << came;
  // A p5.js sketch that paints its canvas with a shader is imported as that
  // shader, an effect like any other, and not as an image of its output.
  std::string shaded;
  if (form.empty() && adapter_has(told, "hader(") &&
      (shaded = doc_p5_shaded(file, moving, why)).empty() && !why.empty())
    return d.error = why, 0;
  const std::string fx = shaded.empty() ? file.generic_string()
                                        : std::filesystem::path(file)
                                              .replace_extension(".fs")
                                              .generic_string();
  const bool effect = shader || !shaded.empty();
  // Begin the undo step.
  doc_act(d);
  int layer = 0;
  // An effect that reads an input image goes on the selected layer.
  if (effect &&
      adapter_has(shaded.empty() ? adapter_isf(text) : shaded, "inputImage") &&
      picked) {
    if (doc_fx_file(d, picked, fx.c_str(), d.stage->now)) layer = picked;
    // An effect that makes its own pixels becomes a rectangle layer stretched
    // over the canvas.
  } else if (effect) {
    if ((layer = doc_add(d, "shape", "rect")) &&
        doc_say(d, layer, "name", name.c_str()) &&
        doc_fx_file(d, layer, fx.c_str(), d.stage->now))
      doc_fit(d, layer, "stretch");
    // Each pair of a mesh and a material becomes a solid layer of its own, and
    // each light a light layer, under a group when there is more than one
    // layer. They are placed in the 3D world and are not a picture of it.
  } else if (form == "three") {
    Script run(
        file.generic_string(),
        (doc_engine("third_party/js/p5") / "p5.min.js").generic_string());
    const int parts = std::atoi(run.said("__three_parts()").c_str());
    if (!run.ok())
      return d.error = run.trouble(), d.act.ok = false, doc_acted(d), 0;
    if (!parts)
      return d.error = "this three.js scene drew no meshes", d.act.ok = false,
             doc_acted(d), 0;
    const int lights = doc_three_light_count(run.said("__three_lights()"));
    const bool together = d.act.together;
    // Rebuild the canvas (doc_match) once at the end. Otherwise each part is an
    // undo step of its own and each one rebuilds all the parts.
    d.act.together = true;
    int group = 0;
    if ((parts > 1 || lights > 0) && (group = doc_add(d, "shape", "null")))
      layer = group, doc_say(d, group, "name", name.c_str());
    for (int p = 0; p < parts; ++p) {
      const int solid = doc_three_part(d, run, file, p, 0);
      if (!solid) break;
      if (!layer) layer = solid;
      doc_say(d, solid, "name", (name + " " + std::to_string(p + 1)).c_str());
      if (group) doc_set(d, solid, "parent", group);
    }
    if (lights) doc_three_lights(d, run, file, group);
    d.act.together = together;
    // A p5.js sketch in WEBGL mode becomes a cube solid that runs the script.
  } else if (told.find("WEBGL") != std::string::npos) {
    if ((layer = doc_add(d, "solid", "cube")))
      doc_say(d, layer, "name", name.c_str()),
          doc_say(d, layer, "script", file.generic_string().c_str());
    // If the script failed on its first run, report that. A white box is not
    // what the sketch drew.
    if (DocScript* sc =
            layer ? doc_script_of(d, file.generic_string()) : nullptr;
        sc && sc->run && !sc->run->ok())
      return d.error = sc->run->trouble(), d.act.ok = false, doc_acted(d), 0;
    // Any other p5.js sketch becomes an image layer fitted to the canvas.
  } else if ((layer = doc_add(d, "image", file.generic_string().c_str())))
    doc_say(d, layer, "name", name.c_str()), doc_fit(d, layer, "fit");
  // What moves in the code becomes keyframes, so that it can be edited.
  if (layer && !moving.empty()) {
    doc_evaluate(d, d.stage->now);
    doc_door_keys(d, layer, fx, moving);
  }
  return doc_acted(d) ? layer : 0;
}

std::string doc_code_saved(Doc& d, const std::string& file) {
  std::string& why = doc_scripts_kept(d).why[file];
  std::error_code wrong;
  const long long stamp =
      (long long)std::filesystem::last_write_time(file, wrong)
          .time_since_epoch()
          .count();
  long long& seen = doc_scripts_kept(d).sketches[file].saved;
  const std::string ext =
      std::filesystem::path(file).extension().generic_string();
  const std::string text = read_text(file);
  const bool three = ext == ".js" && adapter_form(text) == "three";
  const bool shaded =
      ext == ".js" &&
      std::filesystem::exists(
          std::filesystem::path(file).replace_extension(".vs"), wrong);
  const bool tsl = ext == ".js" && adapter_form(text) == "tsl";
  if (!wrong && stamp != seen) {
    seen = stamp, why.clear();
    if (ext == ".hydra")
      why = doc_hydra_saved(d, file, text);
    else if (three)
      why = doc_three_saved(d, file);
    else if (shaded)
      why = doc_p5_shaded_saved(d, file);
    else if (tsl)
      why = doc_tsl_saved(d, file);
  }
  ++files_changed();
  doc_files_moved(d);
  if (ext == ".js" && !three && !shaded && !tsl) doc_sketch_written(d, file);
  doc_match(d);
  // An ISF effect that is half typed keeps being drawn as it was last built,
  // and the reason is reported (see community/isf/isf.cpp). The reason is
  // stored here and not in `why`, because doc_match may have erased `why`. See
  // doc_script_of.
  if (ext == ".fs")
    isf_file(file), doc_scripts_kept(d).why[file] = isf_trouble(file);
  return doc_scripts_kept(d).why[file];
}

}  // namespace motolii
