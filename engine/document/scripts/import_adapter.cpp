#include "document/scripts/import_adapter.h"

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
#include "base/text_util.h"
#include "community/isf/isf.h"
#include "shelf/fx_entry.h"
#include "community/script_runner/script_runner.h"
#include "community/sites/adapter_net.h"
#include "community/sites/site_adapter.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/fx_put.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/paths.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/recipes.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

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
      doc_set(d, solid, "copies", maxCopies > 0 ? std::min(most, maxCopies) : most);
  doc_say(d, solid, "script", file.generic_string().c_str()),
      doc_set(d, solid, "js_part", p);
  return solid;
}

std::string doc_three_saved(Doc& d, const std::filesystem::path& file) {
  Script run(file.generic_string(),
             (doc_engine("third_party/js/p5") / "p5.min.js").generic_string());
  const int parts = std::atoi(run.said("__three_parts()").c_str());
  if (!run.ok()) return run.trouble();
  if (!parts) return "this three.js scene drew no meshes";
  std::map<int, std::vector<int>> stood;
  std::vector<int> gone;
  for (const int t : doc_laid(d))
    if (doc_word(d, t, "script") == file.generic_string())
      stood[(int)doc_number(d, t, "parent", 0, 0)].push_back(t);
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
  for (const int t : gone) doc_remove(d, t);
  d.act.together = together;
  doc_acted(d);
  return "";
}

bool shader_reads_input(const std::string& form, const std::string& src) {
  if (form == "wgsl")
    return adapter_has(src, "texture_2d") ||
           adapter_has(src, "texture_external") ||
           adapter_has(src, "textureSample") ||
           adapter_has(src, "textureLoad");
  return adapter_has(src, "inputImage") || adapter_has(src, "iChannel0") ||
         adapter_has(src, "IMG_NORM_PIXEL") || adapter_has(src, "IMG_PIXEL");
}

int apply_shader_fx_layer(Doc& d, int picked, const std::string& fxPath,
                          const std::string& layerName, bool readsInput) {
  int layer = picked;
  if (!layer) {
    layer = doc_add(d, "shape", "rect");
    if (!layer) return 0;
    doc_fit(d, layer, "stretch");
    if (readsInput) doc_say(d, layer, "fill", "behind");
    doc_say(d, layer, "name", layerName.c_str());
  }
  if (!doc_fx_file(d, layer, fxPath.c_str(), d.stage->now)) return 0;
  return layer;
}

bool is_direct_fx_file(const std::string& path) {
  const std::string low = ascii_lower(path);
  static constexpr const char* kExts[] = {
      ".blend", ".blend.py", ".tsl.js", ".webgpu.js", ".webgl.js",
      ".wgsl",  ".fs",       ".glsl",   ".py",        ".ts"};
  for (const char* e : kExts) {
    const size_t n = std::char_traits<char>::length(e);
    if (low.size() >= n && low.compare(low.size() - n, n, e) == 0) return true;
  }
  return false;
}

bool direct_fx_reads_input(const std::string& path) {
  const std::string low = ascii_lower(path);
  const auto ends = [&](const char* e) {
    const size_t n = std::char_traits<char>::length(e);
    return low.size() >= n && low.compare(low.size() - n, n, e) == 0;
  };
  if (ends(".wgsl")) return shader_reads_input("wgsl", read_text(path));
  if (ends(".fs") || ends(".glsl"))
    return shader_reads_input("glsl", read_text(path));
  return false;
}

bool is_shader_form(const std::string& form) {
  return form == "wgsl" || form == "shadertoy" || form == "sandbox" ||
         form == "twigl" || form == "bonzomatic";
}

const char* shader_form_ext(const std::string& form) {
  return form == "wgsl" ? ".wgsl" : (form == "shadertoy" ? ".glsl" : ".fs");
}

}  // namespace

int doc_door(Doc& d, const std::string& said, int picked) {
  std::string word = said, why;
  std::error_code wrong;
  if (const std::string work = adapter_site_work(said);
      !work.empty() &&
      (word =
           adapter_openprocessing(
               work, doc_folders("sites").back() / "openprocessing" / work, why)
               .generic_string())
          .empty())
    return d.error = why, 0;
  if (const std::string raw_url = adapter_code_url(word); !raw_url.empty()) {
    const size_t q = raw_url.find_first_of("?#");
    const std::string clean =
        q == std::string::npos ? raw_url : raw_url.substr(0, q);
    const std::string base =
        std::filesystem::path(clean).filename().generic_string();
    const std::string ext =
        std::filesystem::path(base).extension().generic_string();
    const uint64_t h = fnv1a64(raw_url);
    const std::filesystem::path dst_dir = doc_folders("sites").back() / "urls";
    std::filesystem::create_directories(dst_dir, wrong);
    const std::filesystem::path dst =
        dst_dir / (std::to_string(h & 0xffffffffull) + "_" +
                   (base.empty() ? ("code" + ext) : base));
    if (!adapter_fetch(raw_url, dst))
      return d.error = "could not download " + raw_url, 0;
    word = dst.generic_string();
  }
  if (word.size() < 1024 && std::filesystem::is_regular_file(word, wrong) &&
      is_direct_fx_file(word)) {
    doc_act(d);
    const std::string stem =
        std::filesystem::path(word).stem().generic_string();
    const int layer =
        apply_shader_fx_layer(d, picked, word, stem, direct_fx_reads_input(word));
    if (!layer) return d.act.ok = false, doc_acted(d), 0;
    return doc_acted(d) ? layer : 0;
  }
  std::string text = word;
  if (word.size() < 1024 && std::filesystem::is_regular_file(word, wrong))
    text = read_text(word);
  const std::filesystem::path folder = doc_folders("programs").back();
  const bool kept = std::filesystem::path(word).parent_path() == folder;
  std::vector<std::pair<std::string, std::filesystem::path>> libraries;
  const std::filesystem::path brought = doc_folders("libraries").back();
  text = adapter_page(text,
                      text != word ? std::filesystem::path(word).parent_path()
                                   : std::filesystem::path{},
                      [&](const std::string& url) {
                        // Hash URL to a deterministic filename and cache once.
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
  const std::string came = text, form = adapter_form(text),
                    told = adapter_js(text, form);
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
  // Prefer editable SVG shapes; fall back to image layer (preserves CSS animations).
  if (form == "svg") {
    const std::filesystem::path file = stored(".svg");
    if (const int on = doc_svg_paths(d, file.generic_string().c_str()))
      return on;
    doc_act(d);
    const int on = doc_add(d, "image", file.generic_string().c_str());
    if (!on) d.act.ok = false;
    return doc_acted(d) && on ? on : 0;
  }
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
  if (form == "after_effects") {
    if (!picked)
      return d.error = "select the layer this expression is for, then paste", 0;
    const std::filesystem::path file = stored(".js");
    doc_act(d);
    doc_fx_file(d, picked, file.generic_string().c_str(), d.stage->now);
    return doc_acted(d) ? picked : 0;
  }
  if (form == "webgpu" || form == "tsl" || form == "blender" ||
      form == "python") {
    const char* ext =
        form == "blender"
            ? ".blend.py"
            : form == "python"
                  ? ".py"
                  : ((form == "tsl" || adapter_has(came, "three/tsl"))
                         ? ".tsl.js"
                         : ".webgpu.js");
    const std::filesystem::path file = stored(ext);
    doc_act(d);
    int layer = picked;
    if (!layer && (layer = doc_add(d, "shape", "rect")) &&
        doc_say(d, layer, "name", adapter_name(form).c_str()))
      doc_fit(d, layer, "stretch");
    if (!layer) return d.act.ok = false, doc_acted(d), 0;
    doc_fx_file(d, layer, file.generic_string().c_str(), d.stage->now);
    return doc_acted(d) ? layer : 0;
  }
  const bool shader = is_shader_form(form);
  if (!shader && !script_is_sketch(told))
    return d.error = "this is not code that Motolii can read", 0;
  // Pass WGSL directly (.wgsl) and GLSL unmodified to ANGLE (Shadertoy as .glsl, others as .fs).
  const std::filesystem::path file = stored(shader ? shader_form_ext(form) : ".js");
  const std::string name = adapter_name(form);
  if (word != came && !kept)
    adapter_files(text, std::filesystem::path(word).parent_path(), file);
  for (const auto& [name, from] : libraries) {
    const std::filesystem::path to = file.parent_path() / file.stem();
    std::filesystem::create_directories(to, wrong);
    std::filesystem::copy_file(
        from, to / name, std::filesystem::copy_options::skip_existing, wrong);
  }
  const std::string fx = file.generic_string();
  const bool effect = shader;
  doc_act(d);
  int layer = 0;
  if (effect) {
    const bool readsInput = shader_reads_input(form, text);
    const std::string title =
        (!picked && readsInput) ? (name + " (Whole Screen)") : name;
    layer = apply_shader_fx_layer(d, picked, fx, title, readsInput);
    if (!layer) d.act.ok = false;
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
    const bool together = d.act.together;
    // Defer doc_match until all parts are added.
    d.act.together = true;
    if (parts > 1 && (layer = doc_add(d, "shape", "null")))
      doc_say(d, layer, "name", name.c_str());
    for (int p = 0; p < parts; ++p) {
      const int solid = doc_three_part(d, run, file, p, 0);
      if (!solid) break;
      if (!layer) layer = solid;
      doc_say(d, solid, "name", (name + " " + std::to_string(p + 1)).c_str());
      if (parts > 1) doc_set(d, solid, "parent", layer);
    }
    d.act.together = together;
  } else if (told.find("WEBGL") != std::string::npos) {
    if ((layer = doc_add(d, "solid", "cube")))
      doc_say(d, layer, "name", name.c_str()),
          doc_say(d, layer, "script", file.generic_string().c_str());
    if (DocScript* sc =
            layer ? doc_script_of(d, file.generic_string()) : nullptr;
        sc && sc->run && !sc->run->ok())
      return d.error = sc->run->trouble(), d.act.ok = false, doc_acted(d), 0;
  } else if ((layer = doc_add(d, "image", file.generic_string().c_str())))
    doc_say(d, layer, "name", name.c_str()), doc_fit(d, layer, "fit");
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
  if (!wrong && stamp != seen) {
    seen = stamp, why.clear();
    if (three) why = doc_three_saved(d, file);
  }
  ++files_changed();
  doc_files_moved(d);
  if (ext == ".js" && !three) doc_sketch_written(d, file);
  doc_match(d);
  // Re-populate ISF error after doc_match, which may clear `why`.
  if (isf_is(file))
    isf_file(file), doc_scripts_kept(d).why[file] = isf_trouble(file);
  return doc_scripts_kept(d).why[file];
}

}  // namespace motolii
