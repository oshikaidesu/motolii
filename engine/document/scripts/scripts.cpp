#include "document/scripts/scripts.h"

#include <cctype>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <sstream>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "community/absent_motion/absent_motion.h"
#include "community/after_effects/lottie_slots.h"
#include "community/isf/isf.h"
#include "community/playcanvas/splatfx.h"
#include "community/quickjs/script.h"
#include "community/script_runner/script_parameters.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/values.h"
#include "shelf/shelf_folders.h"
#include "stage/layer_effects/fx_kind.h"
#include "stage/effects/viewer_settings.h"

namespace motolii {

namespace {

const DocShown* doc_shown_impl(Doc& d, int layer, const char* name, int depth) {
  if (!name || !*name || depth >= 8) return nullptr;
  if (!strncmp(name, "pub_", 4)) {
    const auto resolve_on = [&](int lid) -> const DocShown* {
      for (const DocExposedSlot& slot : doc_exposed_slots(d, lid)) {
        if (slot.slot_key != name) continue;
        // Resolve base first and copy all pointed-to strings into locals before
        // populating our thread_local slot, avoiding nested pub_* clobbering.
        const DocShown* base =
            doc_shown_impl(d, slot.child_layer, slot.child_prop.c_str(), depth + 1);
        const std::string lookCopy = (base && base->look) ? base->look : "";
        const std::string unitCopy = (base && base->unit) ? base->unit : "";
        const double lowCopy = base ? base->low : 0.0;
        const double highCopy = base ? base->high : 1.0;
        const bool openCopy = base ? base->open : false;
        static thread_local std::string slotName;
        static thread_local std::string slotLabel;
        static thread_local std::string slotLook;
        static thread_local std::string slotUnit;
        static thread_local DocShown slotShown;
        slotName = slot.slot_key;
        slotLabel = slot.label;
        slotLook = lookCopy;
        slotUnit = unitCopy;
        slotShown = DocShown{slotName.c_str(), slotLook.c_str(), slotUnit.c_str(),
                             slotLabel.c_str(), lowCopy, highCopy, nullptr,
                             openCopy};
        return &slotShown;
      }
      return nullptr;
    };
    if (layer > 0) {
      if (const DocShown* s = resolve_on(layer)) return s;
    } else {
      for (const int lid : doc_laid(d)) {
        if (const DocShown* s = resolve_on(lid)) return s;
      }
    }
    return nullptr;
  }
  for (const DocShown& one : doc_shown)
    if (!strcmp(one.name, name)) return &one;
  for (const auto& [file, script] : doc_scripts(d))
    for (const DocShown& one : script.shown)
      if (!strcmp(one.name, name)) return &one;
  // Per-instance stored names carry a 6-hex instance-ID prefix, as in
  // "a1b2c3:stroke_width" (fx effects, extra strokes). The display metadata is
  // the same for every instance of a property, so fall back to the base name.
  if (const std::string base = fx_entry_path(name);
      base != name && !base.empty())
    return doc_shown_impl(d, layer, base.c_str(), depth + 1);
  return nullptr;
}

}  // namespace

const DocShown* doc_shown_of(Doc& d, int layer, const char* name) {
  return doc_shown_impl(d, layer, name, 0);
}

const DocShown* doc_shown_of(Doc& d, const char* name) {
  return doc_shown_impl(d, -1, name, 0);
}

std::string doc_screen_parameter(const std::string& file,
                                 const std::string& parameter,
                                 const std::string& instance_id) {
  std::string stem = std::filesystem::path(file).stem().generic_string();
  // Replace byte by byte, ASCII letters and digits are kept. std::isalnum
  // depends on the locale and takes the byte of a UTF-8 character for a letter,
  // which leaves half a letter in the name. See _stem in
  // app/lib/workspace/state/tiles/effect_tiles.dart.
  for (char& c : stem)
    if (!(c >= '0' && c <= '9') && !(c >= 'A' && c <= 'Z') &&
        !(c >= 'a' && c <= 'z') && c != '_')
      c = '_';
  const std::string base = "js_" + stem + "_" + parameter;
  return instance_id.empty() ? base : instance_id + ":" + base;
}

DocScript* doc_script_of(Doc& d, const std::string& file, bool runs) {
  // The notes of a MIDI file are copies, not a script, see
  // engine/media/midi_notes.h. A Vism pack manifest (`vism.json`) delegates to
  // its step files rather than acting as a single script or Lottie file.
  if (file.empty() || file == "none" || vism_pack_is(file)) return nullptr;
  const std::string ext =
      std::filesystem::path(file).extension().generic_string();
  if (ext == ".mid") return nullptr;
  DocScript& s = doc_scripts(d)[file];
  const FxKind kind = fx_kind(file);
  const bool screen = fx_is_screen_entry(kind);
  const bool absent = kind == FxKind::AbsentMotion;
  const bool lottie = kind == FxKind::Json;
  const bool runnable = !screen && !absent && !lottie && ext != ".css";
  // Checked already. This must come first, because the code below opens the
  // file. Skip fast return when a previously metadata-only entry now needs s.run.
  if (s.stamp >= 0 && s.seen == files_changed() &&
      (!runs || s.run || !runnable))
    return &s;
  s.seen = files_changed();
  std::error_code wrong;
  const long long stamp =
      (long long)std::filesystem::last_write_time(fx_disk_path(file), wrong)
          .time_since_epoch()
          .count();
  // Keep the loaded script when the file can no longer be read.
  if (wrong) return s.stamp >= 0 ? &s : nullptr;
  if (s.stamp != stamp) {
    DocScript was = std::move(s);
    s = DocScript{};
    s.viewer = lottie && viewer_is(file);
    // A duplicated expression such as "repeater~2.js" reads its parameters from
    // the original file, see doc_fx_duplicate.
    s.stamp = stamp, s.seen = files_changed();
    if (!fx_runtime_parameters(file, s.parameters)) {
      s.parameters =
          kind == FxKind::Splat    ? SplatEffect(file).parameters()
          : s.viewer               ? viewer_parameters(file)
          : lottie                 ? lottie_parameters(file)
          : kind == FxKind::Material ? script_parameters(fx_source(file))
                                   : script_parameters(
                                         screen ? isf_file(file)
                                                : fx_source(file));
    }
    // Apply the values the effect comes with, where its own declarations show
    // none, see shelves/effects/sources/fx_first.sh.
    if (screen) script_first(file, s.parameters);
    // What is behind the effect is given, not chosen on its card, see
    // engine/stage/effects/screen_fx.h.
    std::erase_if(s.parameters, [](const ScriptParameter& k) {
      return k.kind == "picture" && k.name == "backdrop";
    });
    // Everything worked out from the old version is forgotten.
    doc_scripts_made(d)++;
    // An effect, or a duplicate of one, names its properties with the file
    // first, so that they are its own.
    for (const ScriptParameter& k : s.parameters)
      s.names.push_back(screen || lottie || absent || fx_source(file) != file
                            ? doc_screen_parameter(file, k.name)
                            : "js_" + k.name);
    // All the names are created first, because the values below point into them
    // and they must not move.
    for (size_t i = 0; i < s.parameters.size(); ++i) {
      const ScriptParameter& k = s.parameters[i];
      // The range of a number parameter is its author's. It is what the
      // parameter shows and not a limit on what it may be, as in Houdini, where
      // a range is not strict, see FloatParmTemplate minIsStrict. A low bound
      // of 0 or more is still a floor, see engine/document/edit/layer_edit.h.
      const bool isSelect = k.kind == "select";
      const bool isText = k.kind == "text";
      const bool isWord = isSelect || isText;
      const bool open = k.kind == "track";
      // The last text is the layer kinds that the property applies to. A layer
      // moved by AbsentMotion also allows a camera.
      s.values.push_back(
          DocValue{s.names[i].c_str(),
                   absent ? "video image text shape solid stage camera"
                          : "video image text shape solid stage",
                   isWord ? 0.0 : k.low, isWord ? 0.0 : k.high,
                   k.kind == "track",
                   isSelect ? k.words.c_str() : (isText ? "" : nullptr), open});
      // Check boxes show as on and off, picture/sound parameters pick layers,
      // and free-text script inputs use "words". The group names the fold.
      s.shown.push_back(
          DocShown{s.names[i].c_str(),
                   k.kind == "check"                          ? "onoff"
                   : k.kind == "picture" || k.kind == "sound" ? "thing"
                   : isText                                   ? "words"
                                                              : "",
                   "", k.label.c_str(), isWord ? 0.0 : k.low,
                   isWord ? 0.0 : k.high,
                   k.group.empty() ? nullptr : k.group.c_str(), open});
    }
    // An AbsentMotion file is read, not run. Its head says which motion it is.
    if (absent) {
      std::ifstream in(file);
      for (std::string line; std::getline(in, line);)
        if (line.rfind("// --absent:", 0) == 0) s.absent = line.substr(12);
      return &s;
    }
    // A Lottie file is read, not run.
    if (lottie) return &s;
    // A .css file is read, not run here: community/css plays it on a text's
    // letters (doc_expressions_lay), with the pen's HTML when it is beside it.
    // Its letters may each have their own opacity.
    if (ext == ".css") {
      std::filesystem::path html = fx_source(file);
      s.css = read_text(html),
      s.html = read_text(html.replace_extension(".html")), s.clears = true;
      return &s;
    }
    // A .wgsl or ISF .fs file is drawn, not run, see
    // engine/stage/effects/screen_fx.h.
    if (runnable && runs)
      s.run = std::make_unique<Script>(
          fx_source(file),
          (doc_engine("third_party/js/p5") / "p5.min.js").generic_string());
    // The new code does not compile but the old code ran. Keep the old script
    // and record the error, so that code that is half typed does not break the
    // layer.
    if (s.run && !s.run->ok() && was.run && was.run->ok()) {
      doc_scripts_kept(d).why[file] = d.error = s.run->trouble();
      s = std::move(was), s.stamp = stamp, s.seen = files_changed();
      return &s;
    }
    doc_scripts_kept(d).why.erase(file);
    s.clears =
        read_text(screen ? isf_file(file) : fx_source(file)).find("opacity") !=
        std::string::npos;
  } else if (runs && !s.run && runnable) {
    // Entry was cached earlier with runs=false; initialize QuickJS runtime now.
    s.run = std::make_unique<Script>(
        fx_source(file),
        (doc_engine("third_party/js/p5") / "p5.min.js").generic_string());
    if (s.run && !s.run->ok())
      doc_scripts_kept(d).why[file] = d.error = s.run->trouble();
    else
      doc_scripts_kept(d).why.erase(file);
  }
  return &s;
}

std::string doc_script_asked(Doc& d, const std::string& file,
                             const std::string& js) {
  DocScript* s = doc_script_of(d, file);
  return s && s->run ? s->run->answers(js) : "";
}

std::vector<DocScript*> doc_scripts_on(Doc& d, int layer) {
  const std::string said = doc_word(d, layer, "script");
  std::vector<DocScript*> all;
  if (layer != 0) {
    if (DocScript* sc = doc_script_of(d, said)) all.push_back(sc);
    for (const std::string& file : doc_fx_expand(doc_fx_list(d, layer, true)))
      if (DocScript* sc = doc_script_of(d, file)) all.push_back(sc);
    // An image layer can be an After Effects file, which has slots, or a
    // sketch, which has lines that draw. The image layer runs a sketch itself,
    // see doc_match, so a .js file is not run here.
    if (const std::string file = doc_word(d, layer, "file");
        doc_word(d, layer, "kind") == "image")
      if (const std::string ext =
              std::filesystem::path(file).extension().generic_string();
          ext == ".json" || ext == ".lot" || ext == ".js")
        if (DocScript* sc = doc_script_of(d, file, ext != ".js");
            sc && !sc->parameters.empty())
          all.push_back(sc);
    return all;
  }
  for (const std::string& file : script_files(said))
    if (DocScript* sc = doc_script_of(d, file)) all.push_back(sc);
  return all;
}

bool doc_word_stored(Doc& d, int layer, const char* name, std::string& out) {
  if (!name || !*name) return false;
  if (const auto* sd = d.held.said_for(layer))
    if (const auto it = sd->find(name); it != sd->end()) {
      out = it->second;
      return true;
    }
  if (const core::Property* p =
          doc_core_prop(d, layer, std::string_view(name));
      p && p->hasWord) {
    out = p->word;
    return true;
  }
  return false;
}

std::string doc_script_default_word(Doc& d, int layer, const char* name) {
  if (!name || !*name) return "";
  if (!fx_entry_id(name).empty()) name += 7;
  if (strncmp(name, "js_", 3) != 0) return "";
  for (const DocScript* sc : doc_scripts_on(d, layer)) {
    for (size_t i = 0; i < sc->names.size() && i < sc->parameters.size(); ++i) {
      if (sc->names[i] != name) continue;
      const ScriptParameter& k = sc->parameters[i];
      if (k.kind == "text") return k.words;
      if (k.kind == "select" && !k.words.empty()) {
        std::istringstream ws(k.words);
        std::string tok, first;
        const int want = (int)std::lround(k.usual);
        int idx = 0;
        while (ws >> tok) {
          if (idx == 0) first = tok;
          if (idx == want) return tok;
          ++idx;
        }
        return first;
      }
      return "";
    }
  }
  return "";
}

std::vector<AbsentEffect> doc_absent_on(Doc& d, int layer, double now) {
  std::vector<AbsentEffect> all;
  // Effects that are switched off are not listed.
  for (const std::string& file : doc_fx_list(d, layer))
    if (std::filesystem::path(file).extension() == ".am")
      if (DocScript* sc = doc_script_of(d, file); sc && !sc->absent.empty()) {
        AbsentEffect e{sc->absent, {}};
        for (size_t i = 0; i < sc->parameters.size(); ++i) {
          std::string name = sc->parameters[i].name;
          const size_t cut = name.rfind('_');
          // A name that ends in _x, _y, _z or _w is one component of a vector
          // parameter.
          const bool part =
              cut != std::string::npos && cut + 2 == name.size() &&
              std::string("xyzw").find(name[cut + 1]) != std::string::npos;
          if (part) name = name.substr(0, cut);
          const float v = (float)doc_number(d, layer, sc->names[i].c_str(), now,
                                            sc->parameters[i].usual);
          if (part && !e.params.empty() && e.params.back().first == name)
            e.params.back().second.push_back(v);
          else
            e.params.push_back({name, {v}});
        }
        all.push_back(e);
      }
  return all;
}

}  // namespace motolii
