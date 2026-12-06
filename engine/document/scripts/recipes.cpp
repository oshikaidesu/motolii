#include "document/scripts/recipes.h"

#include <cstring>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <cctype>
#include <sstream>
#include <system_error>
#include <utility>

#include "base/cache_folder.h"
#include "base/file_read.h"
#include "base/hash.h"
#include "community/after_effects_plugin/ae_plugin.h"
#include "community/aviutl/aviutl.h"
#include "community/isf/isf.h"
#include "community/vision/vision_fx.h"
#include "community/quickjs/script.h"
#include "community/quickjs/tgpu_compile.h"
#include "community/sites/site_adapter.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/value_at.h"
#include "document/scripts/script_reads.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/viewer_settings.h"

namespace motolii {

namespace {

// Returns the tile fields for a file, as "\timage\thome\tsame".
// image: the preview image drawn for the file in
// ~/Library/Caches/Motolii/tiles. Its animation frames sit beside it as
// home_0..7.png
// .png beside the file, as fx_tiles.sh writes for the library, or empty if
// there is none yet. home: where the image for the file is written. The name is
// a hash of the file's path and modification time, the modification time of the
// first.tsv beside it, and the version of the app's tile drawing, so a change
// to any of them draws the tile again. For a script inside an @ file the path
// is "file#name", as midi_roll_file names its rolls. same: "same" when none of
// the frames differs from the sample (home.same). The app draws and measures
// the frames in app/lib/workspace/state/tiles/effect_tiles.dart.
std::string doc_tile(const std::string& ref,
                     const std::filesystem::path& beside) {
  std::error_code wrong;
  const std::string file = ref.substr(0, ref.find('#'));
  std::string key = ref;
  if (auto at = std::filesystem::last_write_time(file, wrong); !wrong)
    key += "|" + std::to_string((long long)at.time_since_epoch().count());
  // The values the script starts with are in first.tsv (script_first), so its
  // time is part of the key.
  if (auto at = std::filesystem::last_write_time(
          std::filesystem::path(file).parent_path() / "first.tsv", wrong);
      !wrong)
    key += "|first " + std::to_string((long long)at.time_since_epoch().count());
  wrong.clear();
  // Version of the app's tile drawing in effect_tiles.dart. Changing it draws
  // every tile again.
  key += "|tiles 3";
  const uint64_t hash = fnv1a64(key);
  char name[24];
  std::snprintf(name, sizeof name, "%016llx.png", (unsigned long long)hash);
  const std::string drawn = (cache_folder("tiles") / name).generic_string();
  const std::string picture =
      std::filesystem::exists(drawn, wrong) ? drawn
      : !beside.empty() && std::filesystem::exists(beside, wrong)
          ? beside.generic_string()
          : "";
  return "\t" + picture + "\t" + drawn + "\t" +
         (std::filesystem::exists(drawn + ".same", wrong) ? "same" : "");
}

// Returns space-separated tags describing a WGSL effect, read from the file as
// isf_tags reads an ISF file. From the head comment lines, which are Motolii's
// own (screen_fx.h): "multipass" for more than one pass (--pass@), "feedback"
// when a pass is kept from frame to frame (its first flag is 1, or --history@),
// and "image" when it takes another image (--picture@). A line `// --tag:a b`
// adds the words it names, so a file can say what it is (for example "basic").
// From the body: "time" when it reads the stage's clock (.time or .frame).
std::string doc_wgsl_tags(const std::filesystem::path& file) {
  std::ifstream in(file);
  int passes = 0;
  bool feedback = false, image = false, clock = false;
  std::string said;
  // Matches a member read such as `knobs.time` or `knobs.frame` without regex.
  auto hasClockField = [](const std::string& line) {
    for (size_t p = 0; (p = line.find('.', p)) != std::string::npos; ++p) {
      size_t q = p + 1;
      while (q < line.size() && std::isspace((unsigned char)line[q])) ++q;
      for (const char* w : {"time", "frame"}) {
        const size_t len = std::strlen(w);
        if (line.compare(q, len, w) == 0 &&
            (q + len >= line.size() ||
             !(std::isalnum((unsigned char)line[q + len]) ||
               line[q + len] == '_')))
          return true;
      }
    }
    return false;
  };
  for (std::string line; std::getline(in, line);) {
    if (line.rfind("//", 0) == 0) {
      if (const size_t at = line.find("--pass@"); at != std::string::npos) {
        ++passes;
        if (const size_t colon = line.find(':', at);
            colon != std::string::npos && line.compare(colon + 1, 1, "1") == 0)
          feedback = true;
      }
      feedback = feedback || line.find("--history@") != std::string::npos;
      image = image || line.find("--picture@") != std::string::npos;
      if (line.rfind("// --tag:", 0) == 0)
        said += (said.empty() ? "" : " ") + line.substr(9);
    } else if (!clock && hasClockField(line))
      clock = true;
  }
  std::string tags;
  for (const auto& [on, word] : {std::pair{passes > 1, "multipass"},
                                 {feedback, "feedback"},
                                 {clock, "time"},
                                 {image, "image"}})
    if (on) tags += (tags.empty() ? "" : " ") + std::string(word);
  return tags + (tags.empty() || said.empty() ? "" : " ") + said;
}

std::mutex& doc_own_easings_lock() {
  static std::mutex one;
  return one;
}

}  // namespace

std::vector<DocRecipe> doc_recipes_read() {
  struct CachedRecipe {
    std::filesystem::file_time_type when{};
    bool ok = false;
    DocRecipe recipe;
  };
  static std::mutex cache_lock;
  static std::map<std::string, CachedRecipe> cache;
  std::lock_guard<std::mutex> hold(cache_lock);
  std::vector<DocRecipe> all;
  std::error_code wrong;
  for (const auto& f : doc_folder_files("create", ".js")) {
    const std::string path = f.generic_string();
    const auto stamp = std::filesystem::last_write_time(f, wrong);
    if (!wrong) {
      if (auto it = cache.find(path);
          it != cache.end() && it->second.when == stamp) {
        if (it->second.ok) all.push_back(it->second.recipe);
        continue;
      }
    }
    wrong.clear();
    DocRecipe r;
    r.path = path;
    const std::string text = read_text(path);
    // Detect which program the pasted sketch comes from and convert it to plain
    // JavaScript (adapter.h).
    const std::string form = adapter_form(text), told = adapter_js(text, form);
    // A p5.js sketch as pasted has no head of ours, so it gets a default recipe
    // that adds one layer.
    if (text.find("\n// make ") == std::string::npos &&
        script_is_sketch(told)) {
      // The sketch makes its own layers and motion, see
      // docs/design/create_and_program_shelves.md. The code flag is set for a
      // WEBGL sketch.
      r.name = f.stem().generic_string(),
      r.what = form.empty() ? "A p5.js sketch" : "A sketch from the net",
      r.code = told.find("WEBGL") != std::string::npos,
      r.program = adapter_name(form);
      // In 3D the sketch's solids stand in the world. In 2D what it paints
      // becomes an image layer.
      r.lines = {r.code ? "make solid cube" : "make picture " + r.path};
      // Scale the image layer to fill the frame (doc_fit
      // Fit to Comp).
      if (!r.code) r.lines.push_back("fit fit");
      cache[path] = {stamp, true, r};
      all.push_back(std::move(r));
      continue;
    }
    std::istringstream lines(text);
    for (std::string line; std::getline(lines, line);) {
      if (line.rfind("//", 0) != 0) {
        if (line.find_first_not_of(" \t\r") != std::string::npos) {
          r.code = true;
          break;
        }
        continue;
      }
      line.erase(0, line.find_first_not_of("/ "));
      // A head line "--label:" names the program the recipe was written for,
      // for example
      // "--label:Cavalry" at the top of a whole Cavalry script.
      if (line.rfind("--label:", 0) == 0) {
        const size_t last = line.find_last_not_of(" \r");
        r.program = (last != std::string::npos && last >= 8)
                        ? line.substr(8, last - 7)
                        : "";
        continue;
      }
      // Other "--" lines declare parameters and are read elsewhere.
      if (line.rfind("--", 0) == 0) continue;
      // The first remaining comment line is "name: what it does". Later ones
      // are the recipe's commands.
      if (r.name.empty()) {
        const size_t colon = line.find(':');
        r.name = line.substr(0, colon);
        const size_t whatStart = colon == std::string::npos
                                     ? std::string::npos
                                     : line.find_first_not_of(' ', colon + 1);
        r.what = whatStart == std::string::npos ? "" : line.substr(whatStart);
      } else if (!line.empty())
        r.lines.push_back(line);
    }
    // Keep only recipes whose first command is "make".
    const bool valid = !r.name.empty() && !r.lines.empty() &&
                       r.lines[0].rfind("make ", 0) == 0;
    cache[path] = {stamp, valid, r};
    if (valid) all.push_back(std::move(r));
  }
  return all;
}

std::string doc_recipe_names() {
  std::string all;
  for (const DocRecipe& r : doc_recipes())
    all += (all.empty() ? "" : "\n") + r.name + "\t" + r.what +
           (r.program.empty() ? "" : "\t" + r.program + "\t" + r.path);
  return all;
}

bool doc_files_moved(Doc& d) {
  bool moved = screen_moved(d.effects.screen);
  // Each layer checks its script file's modification time and rereads the file
  // if it changed.
  for (int t : doc_laid(d)) doc_scripts_on(d, t);
  // Scripts reread since the last check also count as moved. The app may have
  // reread them first, when it asked for the layer cards.
  if (DocScripts& kept = doc_scripts_kept(d); kept.made != kept.told)
    kept.told = kept.made, moved = true, d.place_cache.scripted.clear();
  return moved;
}

std::string doc_folder_names(const char* folder, const char* extension) {
  static std::mutex lock;
  std::lock_guard<std::mutex> hold(lock);
  struct Seen {
    std::string all;
    int seen = -1;
  };
  struct ParsedFile {
    std::filesystem::file_time_type when{};
    bool ok = false;
    std::string name, label, about, tags;
  };
  static std::map<std::string, Seen> seen;
  static std::map<std::string, ParsedFile> parsed;
  const std::string cacheKey =
      std::string(folder ? folder : "") + "\x1f" + (extension ? extension : "");
  Seen& one = seen[cacheKey];
  std::string& all = one.all;
  if (!doc_folder_moved(one.seen)) return all;
  all.clear();
  std::error_code wrong;
  for (const auto& f : doc_folder_files(folder, extension)) {
    const std::string path = f.generic_string();
    const auto stamp = std::filesystem::last_write_time(f, wrong);
    const bool has_stamp = !wrong;
    wrong.clear();
    ParsedFile* entry = nullptr;
    if (has_stamp) {
      if (auto it = parsed.find(path);
          it != parsed.end() && it->second.when == stamp)
        entry = &it->second;
    }
    const DocEvalHost& eval = doc_eval_host();
    const bool is_vism = eval.vism_pack_is && eval.vism_pack_is(path);
    if (!entry) {
      ParsedFile fresh;
      fresh.when = stamp;
      // A `.vism` bundle or `vism.json` pack resolves through `doc_vism_pack`.
      if (is_vism) {
        std::string vname, vabout;
        if (eval.vism_pack_info && eval.vism_pack_info(path, &vname, &vabout)) {
          fresh.ok = true;
          fresh.name = std::move(vname);
          fresh.about = std::move(vabout);
          fresh.tags = "vism bundle";
        }
      } else if (f.extension() == ".json" && !viewer_is(path)) {
        fresh.ok = false;
      } else if (f.extension() == ".fs") {
        // Parse ISF header directly so listing effects does not synchronously
        // compile hundreds of shaders through glslang+Tint on a cold cache.
        const IsfMeta meta = isf_meta(path);
        fresh.ok = meta.ok;
        if (fresh.ok) {
          fresh.name = f.stem().generic_string();
          fresh.label = meta.label;
          fresh.about = meta.about;
          fresh.tags = meta.tags;
        }
      } else if (vision_fx_is(path)) {
        fresh.ok = true;
        fresh.name = vision_fx_title(path);
        const bool isOnnx = f.extension() == ".onnx";
        fresh.label = isOnnx ? "AI" : "Mask";
        if (isOnnx) {
          fresh.about = "ONNX neural network effect";
        } else {
          std::ifstream in(path);
          for (std::string line; std::getline(in, line);) {
            if (const size_t at = line.find("--label:");
                at != std::string::npos)
              fresh.label = line.substr(at + 8);
            if (const size_t at = line.find("--about:");
                at != std::string::npos && fresh.about.empty())
              fresh.about = line.substr(at + 8);
          }
          if (fresh.about.empty()) fresh.about = "Apple Vision recognition mask";
        }
      } else if (f.extension() == ".af") {
        fresh.ok = true;
        fresh.name = f.stem().generic_string();
        fresh.label = "Audio";
        std::ifstream in(path);
        std::string first;
        if (std::getline(in, first) && first.rfind("// ", 0) == 0) {
          const size_t colon = first.find(':');
          if (colon != std::string::npos) {
            fresh.name = first.substr(3, colon - 3);
            const size_t s = first.find_first_not_of(' ', colon + 1);
            if (s != std::string::npos) fresh.about = first.substr(s);
          }
        }
        if (fresh.about.empty()) fresh.about = "Audio DSP filter chain";
        fresh.tags = "sound audio";
      } else {
        const std::string read = isf_file(path);
        if (!read.empty()) {
          fresh.ok = true;
          fresh.name = f.stem().generic_string();
          std::ifstream in(read);
          std::string first;
          // (A CSS file, which has no // comments, gives its name as /* Name:
          // ... */.)
          if (std::getline(in, first) &&
              (first.rfind("// ", 0) == 0 || first.rfind("/* ", 0) == 0) &&
              first.find(':') != std::string::npos)
            fresh.name = first.substr(3, first.find(':') - 3);
          for (std::string line;
               std::getline(in, line) && line.rfind("//", 0) == 0;) {
            if (const size_t at = line.find("--label:");
                at != std::string::npos && fresh.label.empty())
              fresh.label = line.substr(at + 8);
            // --about: is a one-line description, in the effect author's words.
            if (const size_t at = line.find("--about:");
                at != std::string::npos && fresh.about.empty())
              fresh.about = line.substr(at + 8);
          }
          // A PlayCanvas splat effect, for a point cloud.
          if (f.extension() == ".mjs") fresh.label = "Points";
          if (f.extension() == ".wgsl" || tgpu_is(path))
            fresh.tags = doc_wgsl_tags(read);
        }
      }
      std::replace(fresh.about.begin(), fresh.about.end(), '\t', ' ');
      entry = &(parsed[path] = std::move(fresh));
    }
    if (!entry->ok) continue;
    // The last two fields are the description and the tags read from the file
    // by isf_meta or doc_wgsl_tags.
    const std::filesystem::path thumb =
        is_vism
            ? ((f.filename() == "vism.json" ? f.parent_path() : f) /
               "preview.png")
            : std::filesystem::path(f).replace_extension(".png");
    all += (all.empty() ? "" : "\n") + entry->name + "\t" + path + "\t" +
           entry->label + doc_tile(path, thumb) + "\t" + entry->about + "\t" +
           entry->tags;
  }
  return all;
}

std::string doc_aviutl_names() {
  static std::mutex lock;
  std::lock_guard<std::mutex> hold(lock);
  static std::string all;
  static int seen = -1;
  // Cache of each file's output lines, with the modification time they were
  // read at.
  static std::map<std::string,
                  std::pair<std::filesystem::file_time_type, std::string>>
      read;
  if (!doc_folder_moved(seen)) return all;
  all.clear();
  std::error_code wrong;
  for (const auto& dir : doc_folders("aviutl_scripts")) {
    std::vector<std::filesystem::path> files;
    for (auto e = std::filesystem::recursive_directory_iterator(dir, wrong);
         !wrong && e != std::filesystem::recursive_directory_iterator();
         e.increment(wrong))
      if (e->is_regular_file(wrong) && aviutl_is(e->path().generic_string()))
        files.push_back(e->path());
    wrong.clear();
    std::sort(files.begin(), files.end());
    for (const auto& f : files) {
      const auto stamp = std::filesystem::last_write_time(f, wrong);
      auto& [when, lines] = read[f.generic_string()];
      if (lines.empty() || when != stamp) {
        when = stamp, lines.clear();
        std::istringstream in(aviutl_read_file(f.generic_string()));
        const bool many = f.filename().generic_string()[0] == '@';
        std::string name = many ? "" : f.stem().generic_string(), label;
        // Also read the tags from the script, as isf_tags does for an ISF file.
        // The extension gives AviUtl's own kinds: a custom object .obj/.obj2 is
        // a "generator" and a scene change .scn/.scn2 is a "transition".
        // obj.getaudio marks "sound" and obj.time or obj.frame marks "time".
        bool sound = false, clock = false;
        const std::string ext = f.extension().generic_string();
        // Writes the line for the script read so far, then resets the tags.
        const auto put = [&] {
          std::string tags;
          for (const auto& [on, word] :
               {std::pair{ext == ".scn2" || ext == ".scn", "transition"},
                {ext == ".obj2" || ext == ".obj", "generator"},
                {sound, "sound"},
                {clock, "time"}})
            if (on) tags += (tags.empty() ? "" : " ") + std::string(word);
          if (!name.empty())
            lines +=
                name + "\t" + f.generic_string() +
                (many ? "#" + aviutl_word(name) : "") + "\t" + label +
                doc_tile(
                    f.generic_string() + (many ? "#" + aviutl_word(name) : ""),
                    many ? std::filesystem::path()
                         : std::filesystem::path(f).replace_extension(".png")) +
                "\t\t" + tags + "\n";
          sound = clock = false;
        };
        for (std::string line; std::getline(in, line);) {
          if (line.rfind("\xEF\xBB\xBF", 0) == 0) line.erase(0, 3);
          line.erase(line.find_last_not_of(" \t\r") + 1);
          // A line starting with @ begins a new script in an @ file.
          if (many && line.rfind("@", 0) == 0) {
            put(), name = line.substr(1), label.clear();
            continue;
          }
          if (label.empty() && line.rfind("--label:", 0) == 0)
            label = line.substr(8);
          sound = sound || line.find("obj.getaudio") != std::string::npos;
          clock = clock || line.find("obj.time") != std::string::npos ||
                  line.find("obj.frame") != std::string::npos;
        }
        put();
      }
      all += lines;
    }
  }
  if (!all.empty()) all.pop_back();
  return all;
}

std::string doc_ae_plugin_names() {
  static std::mutex lock;
  std::lock_guard<std::mutex> hold(lock);
  static std::string all;
  static int seen = -1;
  if (!doc_folder_moved(seen)) return all;
  all.clear();
  std::error_code wrong;
  for (const auto& dir : doc_folders("ae_plugins")) {
    std::vector<std::filesystem::path> files;
    for (auto e = std::filesystem::recursive_directory_iterator(
             dir, std::filesystem::directory_options::follow_directory_symlink,
             wrong);
         !wrong && e != std::filesystem::recursive_directory_iterator();
         e.increment(wrong)) {
      const std::string p = e->path().generic_string();
      if (ae_plugin_is(p)) {
        files.push_back(e->path());
        // On macOS a .plugin is a bundle directory; do not descend into it.
        if (e->is_directory(wrong)) e.disable_recursion_pending();
      }
    }
    wrong.clear();
    std::sort(files.begin(), files.end());
    for (const auto& f : files) {
      const std::string p = f.generic_string();
      const AePluginInfo info = ae_plugin_probe(p);
      if (!info.ok) continue;
      std::string about = info.about;
      std::replace(about.begin(), about.end(), '\t', ' ');
      all += (all.empty() ? "" : "\n") + ae_plugin_title(p) + "\t" + p +
             "\tAfter Effects" +
             doc_tile(p, std::filesystem::path(f).replace_extension(".png")) +
             "\t" + about + "\t" + info.tags;
    }
  }
  return all;
}

std::atomic<int>& doc_own_easings_made() {
  static std::atomic<int> made{0};
  return made;
}

std::map<std::string, std::string> doc_own_easings() {
  std::lock_guard<std::mutex> hold(doc_own_easings_lock());
  static std::map<std::string, std::string> kept;
  static int seen = -1;
  // Look again only when the app reports a file change. The OS file watch,
  // GIO's GFileMonitor, reports only while GLib's default main context runs,
  // and none runs here. dart:io's watch runs in the app.
  if (seen == files_changed()) return kept;
  seen = files_changed();
  std::map<std::string, std::string> all;
  std::error_code wrong;
  for (const auto& dir : doc_folders("ease"))
    for (const auto& e : std::filesystem::directory_iterator(dir, wrong)) {
      if (e.path().extension() != ".way") continue;
      std::ifstream in(e.path());
      std::string line, name, expression;
      while (std::getline(in, line)) {
        if (line.rfind("//", 0) != 0) {
          expression += line + " ";
          continue;
        }
        if (name.empty() && line.find(':') != std::string::npos)
          name = line.substr(2, line.find(':') - 2);
      }
      name.erase(0, name.find_first_not_of(' '));
      if (name.empty()) name = e.path().stem().generic_string();
      // The user's folder is read last, so the user's easing of a name replaces
      // the library's.
      if (expression.find_first_not_of(' ') != std::string::npos)
        all[name] = expression;
    }
  if (all != kept) kept = all, ++doc_own_easings_made();
  return kept;
}

std::string doc_recipe_code_path(const std::string& name) {
  for (const DocRecipe& one : doc_recipes())
    if (one.code && one.name == name) return one.path;
  return "";
}

int doc_make(Doc& d, const char* name) {
  std::vector<DocRecipe> all = doc_recipes();
  const DocRecipe* r = nullptr;
  for (const DocRecipe& one : all)
    if (one.name == name) r = &one;
  if (!r) return d.error = std::string("there is no recipe ") + name, 0;
  doc_act(d);
  // now: the layer the current line applies to. "make" starts the first layer
  // and "then" starts another, each named after the recipe. first: the first
  // layer made. before: the layer made before now.
  int now = 0, first = 0, before = 0;
  // Time that key times count from. "here" sets it to the playhead.
  double from = 0.0;
  for (const std::string& line : r->lines) {
    std::istringstream w(line);
    std::string call, value;
    w >> call >> value;
    std::string rest;
    std::getline(w, rest);
    rest.erase(0, rest.find_first_not_of(' '));
    if (call == "make" || call == "then") {
      before = now;
      if (!(now = doc_add(d, value.c_str(), rest.c_str()))) break;
      if (!first) first = now;
      // Start at the beginning of the project, wherever the stage is now, so
      // the image layer loops with the project.
      doc_say(d, now, "name", r->name.c_str()), doc_set(d, now, "start", 0);
      if (now == first && r->code) doc_say(d, now, "script", r->path.c_str());
      continue;
    }
    const int layer = now;
    if (!layer) break;
    // A set line takes a number, "first" or "before" for the id of the recipe's
    // first layer or of the layer made before this one, or "behind", which is
    // half a step below the first layer's id so it orders just behind it.
    if (call == "set")
      doc_set(d, layer, value.c_str(),
              rest == "first"    ? first
              : rest == "before" ? before
              : rest == "behind" ? first - 0.5
                                 : std::atof(rest.c_str()));
    // A say line sets a text property. For "script", "this" runs the layer with
    // the recipe's own code. Another recipe's name runs that recipe's code, for
    // example a preset that lays copies out says "Repeater" (doc_say). A shelf
    // file is given as shelf and name, such as "expressions/wave.js"
    // (script_shelf_file).
    else if (call == "say")
      doc_say(d, layer, value.c_str(),
              value == "script" && rest == "this" ? r->path.c_str()
              : value == "script" ? script_shelf_file(rest).c_str()
                                  : rest.c_str());
    // "here" starts the layer at the playhead, like a placed clip, instead of
    // looping with the project.
    else if (call == "here")
      from = d.stage->now, doc_set(d, layer, "start", from);
    else if (call == "fit")
      doc_fit(d, layer, value);
    // Key times are relative to the start set above, wherever the stage is now,
    // so the video loops as made.
    else if (call == "key") {
      std::istringstream k(rest);
      double at = 0, is = 0;
      k >> at >> is;
      doc_key(d, layer, value.c_str(), from + at, is);
    }
  }
  if (!now) d.act.ok = false;
  return doc_acted(d) && now ? first : 0;
}

}  // namespace motolii
