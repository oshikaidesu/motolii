#include "document/evaluate/fx_list.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>

#include "base/file_read.h"
#include "base/json.h"
#include "community/isf/isf.h"
#include "community/quickjs/script.h"
#include "document/cards.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/value_at.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"
#include "shelf/shelf_folders.h"
#include "stage/layer_effects/fx_kind.h"
#include "stage/layer_effects/layer_fx.h"

namespace motolii {

bool vism_pack_is(const std::string& file) {
  if (file.empty()) return false;
  const std::string path = fx_source(fx_entry_path(file));
  const std::filesystem::path p(path);
  return p.filename() == "vism.json" || p.extension() == ".vism";
}

static std::string vism_first_about(const std::string& stepPath) {
  const std::string text = read_text(stepPath);
  if (text.empty()) return "";
  std::istringstream in(text);
  std::string first;
  if (std::getline(in, first)) {
    if (first.rfind("// ", 0) == 0 || first.rfind("/* ", 0) == 0) {
      const size_t colon = first.find(':');
      if (colon != std::string::npos) {
        const size_t s = first.find_first_not_of(' ', colon + 1);
        if (s != std::string::npos) return first.substr(s);
      }
    }
  }
  for (std::string line; std::getline(in, line) && line.rfind("//", 0) == 0;) {
    if (const size_t at = line.find("--about:"); at != std::string::npos)
      return line.substr(at + 8);
  }
  return "";
}

std::shared_ptr<const VismPack> doc_vism_pack(const std::string& file) {
  if (!vism_pack_is(file)) return nullptr;
  const std::string path = fx_source(fx_entry_path(file));
  static std::mutex cacheLock;
  static std::map<std::string, std::shared_ptr<VismPack>> cache;
  std::lock_guard<std::mutex> guard(cacheLock);
  auto& slot = cache[path];
  const int curSeen = files_changed();
  if (slot && slot->stamp >= 0 && slot->seen == curSeen) return slot;
  std::error_code ec;
  const std::filesystem::path raw(path);
  const bool isManifest = raw.filename() == "vism.json";
  const std::filesystem::path dir = isManifest ? raw.parent_path() : raw;
  const std::filesystem::path manifest = isManifest ? raw : (dir / "vism.json");
  const bool hasManifest = std::filesystem::is_regular_file(manifest, ec);
  ec.clear();
  if (!hasManifest && !std::filesystem::is_directory(dir, ec))
    return (slot && slot->stamp >= 0) ? slot : nullptr;
  const std::filesystem::path stampTarget = hasManifest ? manifest : dir;
  const long long stamp =
      (long long)std::filesystem::last_write_time(stampTarget, ec)
          .time_since_epoch()
          .count();
  if (ec) return (slot && slot->stamp >= 0) ? slot : nullptr;
  if (slot && slot->stamp == stamp) {
    auto updated = std::make_shared<VismPack>(*slot);
    updated->seen = curSeen;
    slot = updated;
    return slot;
  }

  const std::string folderStem = dir.extension() == ".vism"
                                     ? dir.stem().generic_string()
                                     : dir.filename().generic_string();
  auto fresh = std::make_shared<VismPack>();
  fresh->stamp = stamp;
  fresh->seen = curSeen;
  fresh->name = folderStem;

  if (hasManifest) {
    const std::string text = read_text(manifest);
    rapidjson::Document doc;
    if (doc.Parse(text.c_str()).HasParseError() || !doc.IsObject())
      return (slot && slot->stamp >= 0) ? slot : nullptr;
    if (doc.HasMember("name") && doc["name"].IsString() &&
        doc["name"].GetStringLength() > 0)
      fresh->name = doc["name"].GetString();
    if (doc.HasMember("about") && doc["about"].IsString() &&
        doc["about"].GetStringLength() > 0)
      fresh->about = doc["about"].GetString();
    if (doc.HasMember("ui") && doc["ui"].IsString() &&
        doc["ui"].GetStringLength() > 0) {
      const std::filesystem::path uiPath = dir / doc["ui"].GetString();
      if (std::filesystem::is_regular_file(uiPath, ec))
        fresh->ui = uiPath.generic_string();
    }
    if (doc.HasMember("steps") && doc["steps"].IsArray()) {
      for (const auto& item : doc["steps"].GetArray()) {
        if (!item.IsString() || item.GetStringLength() == 0) continue;
        const std::filesystem::path rel(item.GetString());
        const std::filesystem::path resolved =
            rel.is_absolute() ? rel : (dir / rel);
        if (std::filesystem::is_regular_file(resolved, ec))
          fresh->steps.push_back(resolved.generic_string());
      }
    }
  }
  if (fresh->ui.empty()) {
    for (const std::filesystem::path& cand :
         {dir / "ui.js", dir / (folderStem + ".ui.js"), dir / "card.ui.js"}) {
      if (std::filesystem::is_regular_file(cand, ec)) {
        fresh->ui = cand.generic_string();
        break;
      }
    }
  }
  // Convention-based entry lookup for `.vism` bundles without an explicit
  // `vism.json` steps list.
  if (fresh->steps.empty()) {
    for (const std::string& candName : std::initializer_list<std::string>{
             "main.js", "main.fs", "main.wgsl", "main.css", folderStem + ".js",
             folderStem + ".fs", folderStem + ".wgsl", folderStem + ".css"}) {
      const std::filesystem::path cand = dir / candName;
      if (std::filesystem::is_regular_file(cand, ec)) {
        fresh->steps.push_back(cand.generic_string());
        break;
      }
    }
  }
  if (fresh->about.empty() && !fresh->steps.empty())
    fresh->about = vism_first_about(fresh->steps.front());
  slot = std::move(fresh);
  return slot;
}

std::vector<std::string> doc_fx_expand(const std::vector<std::string>& list) {
  std::vector<std::string> out;
  out.reserve(list.size());
  for (const std::string& w : list) {
    if (const auto pack = doc_vism_pack(w)) {
      for (const std::string& step : pack->steps) out.push_back(step);
    } else {
      out.push_back(w);
    }
  }
  return out;
}

std::vector<std::string> doc_fx_entries_from_word(Doc& d, int layer,
                                                  const std::string& fxWord,
                                                  bool off) {
  std::vector<std::string> said, all;
  const std::string hidden =
      off ? std::string() : ";" + doc_word(d, layer, "fx_off") + ";";
  const auto seen = [&](const std::string& w) {
    return hidden.size() <= 2 ||
           hidden.find(";" + doc_fx_title(w) + ";") == std::string::npos;
  };
  for (const std::string& w : script_files(fxWord))
    if (w != "none") said.push_back(w);
  for (const std::string& w : said)
    if (seen(w)) all.push_back(w);
  // Add the effect being dragged onto the layer, as it is drawn; see
  // doc_carry_effect.
  if (!off && d.held.layer == layer)
    if (const auto e = d.held.said.find(" effect");
        e != d.held.said.end() &&
        std::none_of(all.begin(), all.end(), [&](const std::string& w) {
          return fx_entry_path(w) == e->second;
        }))
      all.push_back(e->second);
  return all;
}

std::vector<std::string> doc_fx_entries(Doc& d, int layer, bool off) {
  return doc_fx_entries_from_word(
      d, layer, doc_word_at(d, layer, "fx", doc_stage_now(d)), off);
}

std::vector<std::string> doc_fx_list(Doc& d, int layer, bool off) {
  std::vector<std::string> all = doc_fx_entries(d, layer, off);
  for (std::string& w : all) w = fx_entry_path(w);
  return all;
}

std::string doc_fx_values_id(Doc& d, const std::string& entry) {
  const std::string id = fx_entry_id(entry), file = fx_entry_path(entry);
  if (id.empty()) return "";
  if (vism_pack_is(file)) return id;
  if (doc_expression(d, file)) return "";
  const FxKind k = fx_kind(file);
  return k == FxKind::AviUtl || k == FxKind::Splat ||
                 k == FxKind::AbsentMotion || k == FxKind::Json ||
                 k == FxKind::Solid
             ? ""
             : id;
}

bool doc_fx_files(const std::vector<std::string>& list) {
  return std::any_of(list.begin(), list.end(), [](const std::string& w) {
    if (const auto pack = doc_vism_pack(w))
      return doc_fx_files(pack->steps);
    const FxKind k = fx_kind(w);
    return k != FxKind::Splat && k != FxKind::AbsentMotion &&
           k != FxKind::Json && k != FxKind::Material;
  });
}
std::vector<std::string> doc_fx_steps_from_entries(
    Doc& d, const std::vector<std::string>& entries) {
  // An entry keeps its ID only where what draws it reads its values by it.
  std::vector<std::string> result;
  const auto push_step = [&](const std::string& id, std::string path) {
    if (doc_expression(d, path)) return;
    if (std::filesystem::path(path).extension() == ".am")
      if (const DocScript* sc = doc_script_of(d, path);
          sc && (sc->absent == "motionblur" || sc->absent == "shutterblur"))
        path = (std::filesystem::path(path).parent_path() /
                "am_directionalblur.wgsl")
                   .generic_string();
    result.push_back(id.empty() ? path : id + ":" + path);
  };
  for (const std::string& w : entries) {
    const std::string id = doc_fx_values_id(d, w);
    const std::string path = fx_entry_path(w);
    if (const auto pack = doc_vism_pack(path)) {
      for (const std::string& step : pack->steps) push_step(id, step);
    } else {
      push_step(id, path);
    }
  }
  return result;
}

std::vector<std::string> doc_fx_steps_with_ids(Doc& d, int layer) {
  return doc_fx_steps_from_entries(d, doc_fx_entries(d, layer));
}

DocFxDual doc_fx_dual_steps(Doc& d, int layer, double now) {
  DocFxDual out;
  const DocSample s = doc_sample(d, layer, "fx", EvalCtx{now}, 0.0);
  if (!s.is_word || !s.blending() || s.how == Transition::Step) return out;
  out.a = doc_fx_steps_from_entries(
      d, doc_fx_entries_from_word(d, layer, s.a_word, false));
  out.b = doc_fx_steps_from_entries(
      d, doc_fx_entries_from_word(d, layer, s.b_word, false));
  if (out.a != out.b && (!out.a.empty() || !out.b.empty())) {
    out.active = true;
    out.u = std::clamp(s.u, 0.0, 1.0);
    if (s.how == Transition::Crossfade || s.how == Transition::Quantum ||
        s.how == Transition::Ising || s.how == Transition::Cell ||
        s.how == Transition::Ortho || s.how == Transition::Lift ||
        s.how == Transition::Causal) {
      out.cascade = false;
      out.collapseMode = s.how == Transition::Quantum  ? 1
                         : s.how == Transition::Ising  ? 2
                         : s.how == Transition::Cell   ? 3
                         : s.how == Transition::Ortho  ? 4
                         : s.how == Transition::Lift   ? 5
                         : s.how == Transition::Causal ? 6
                                                       : 0;
      return out;
    }
    // Zero-ghost structural cascade (default for Auto / Morph):
    // Keep common prefix/suffix at weight 1.0; detect 2-op order swap (X|Y <-> Y|X)
    // and emit a sandwich homotopy `X(1-u) | Y(1) | X(u)`; otherwise emit the
    // serial pipe `midA(1-u) | midB(u)`.
    out.cascade = true;
    size_t pre = 0;
    while (pre < out.a.size() && pre < out.b.size() && out.a[pre] == out.b[pre])
      ++pre;
    size_t suf = 0;
    while (suf + pre < out.a.size() && suf + pre < out.b.size() &&
           out.a[out.a.size() - 1 - suf] == out.b[out.b.size() - 1 - suf])
      ++suf;
    const size_t midAEnd = out.a.size() - suf;
    const size_t midBEnd = out.b.size() - suf;
    const size_t midALen = midAEnd - pre;
    const size_t midBLen = midBEnd - pre;
    const float wA = (float)(1.0 - out.u);
    const float wB = (float)out.u;
    for (size_t i = 0; i < pre; ++i) {
      out.steps.push_back(out.a[i]);
      out.weights.push_back(1.f);
    }
    if (midALen == 2 && midBLen == 2 && out.a[pre] == out.b[pre + 1] &&
        out.a[pre + 1] == out.b[pre]) {
      out.steps.push_back(out.a[pre]);
      out.weights.push_back(wA);
      out.steps.push_back(out.a[pre + 1]);
      out.weights.push_back(1.f);
      out.steps.push_back(out.a[pre]);
      out.weights.push_back(wB);
    } else {
      for (size_t i = pre; i < midAEnd; ++i) {
        out.steps.push_back(out.a[i]);
        out.weights.push_back(wA);
      }
      for (size_t i = pre; i < midBEnd; ++i) {
        out.steps.push_back(out.b[i]);
        out.weights.push_back(wB);
      }
    }
    for (size_t i = midAEnd; i < out.a.size(); ++i) {
      out.steps.push_back(out.a[i]);
      out.weights.push_back(1.f);
    }
  }
  return out;
}

bool doc_fx_any_screen(Doc& d, int layer) {
  if (doc_fx_files(doc_fx_steps(d, layer))) return true;
  if (doc_fx_dual_steps(d, layer, doc_stage_now(d)).active) return true;
  doc_core_refresh(d);
  const core::Property* p = doc_core_prop(d, layer, "fx");
  if (!p) return false;
  for (const core::Keyframe& kf : p->keyframes) {
    if (!kf.isWord || kf.word.empty()) continue;
    std::vector<std::string> steps;
    for (const std::string& w : doc_fx_steps_from_entries(
             d, doc_fx_entries_from_word(d, layer, kf.word, false)))
      steps.push_back(fx_entry_path(w));
    if (doc_fx_files(steps)) return true;
  }
  return false;
}

std::vector<std::string> doc_fx_steps(Doc& d, int layer) {
  std::vector<std::string> result;
  for (const std::string& w : doc_fx_steps_with_ids(d, layer))
    result.push_back(fx_entry_path(w));
  return result;
}
std::string doc_fx_join(const std::vector<std::string>& list) {
  std::string all;
  for (const std::string& w : list) all += (all.empty() ? "" : " ") + w;
  return all;
}
double doc_most(Doc& d, int layer, const char* name, double otherwise) {
  double most = doc_number(d, layer, name, 0, otherwise);
  const DocKeys& k = doc_keys_of(d, layer, name);
  if (!k.value.empty()) {
    most = k.value.front();
    for (double v : k.value)
      if (v > most) most = v;
  }
  return most;
}
// Returns the signed value with the largest magnitude among `at` (including any
// live drag value), t=0, and all stored keyframes so negative extremes (e.g.
// bloat=-0.83) size the canvas properly.
static double doc_extreme(Doc& d, int layer, const char* name, double at,
                          double otherwise) {
  double best = doc_number(d, layer, name, at, otherwise);
  const auto pick = [&](double v) {
    if (std::fabs(v) > std::fabs(best)) best = v;
  };
  pick(doc_number(d, layer, name, 0.0, otherwise));
  const DocKeys& k = doc_keys_of(d, layer, name);
  for (double v : k.value) pick(v);
  return best;
}
bool doc_fx(Doc& d, int layer, double at, bool most, Canvas2DFx& fx,
            std::string& why) {
  const auto num = [&](const char* name, double otherwise) {
    return most ? doc_extreme(d, layer, name, at, otherwise)
                : doc_number(d, layer, name, at, otherwise);
  };
  bool ok = true;
  // Expressions lay copies and are not drawn.
  for (const std::string& w :
       doc_fx_drawn(d, doc_fx_expand(doc_fx_list(d, layer)))) {
    const FxKind k = fx_kind(w);
    if (!fx_exists(w)) {
      ok = false, why = "there is no such file: " + w;
    } else if (fx_is_gpu_shader(k) && isf_file(w).empty()) {
      const std::string detail = fx_trouble_message(w);
      ok = false;
      why = detail.empty() ? ("the shader effect could not be built: " + w)
                           : (w + ": " + detail);
    }
  }
  // Carry the path operators at their extreme magnitudes. place_canvas bends
  // the real path by these and fits the image to where the bent outline
  // reaches, so the box follows the geometry itself. Path operator values
  // update live via bend_at / cut_at (overflow triggers one rebuild).
  const std::string kind = doc_word(d, layer, "kind");
  if (kind == "text" ||
      (kind == "shape" && doc_word(d, layer, "shape") != "null")) {
    DocBuildTrackPause pause(d.build_track);
    fx.round = (float)num("round", 0);
    fx.bloat = (float)num("bloat", 0);
    fx.zigzag = (float)num("zigzag", 0);
    fx.ridges = (float)num("zigzag_ridges", 5);
    fx.smooth = (float)num("zigzag_smooth", 0);
    fx.offset = (float)num("offset", 0);
    fx.pathSteps.clear();
    if (const std::string ops = doc_word(d, layer, "path_ops"); !ops.empty()) {
      std::istringstream in(ops);
      for (std::string entry; in >> entry;) {
        const std::string id = fx_entry_id(entry);
        const std::string op = fx_entry_path(entry);
        const std::string pfx = id.empty() ? std::string() : id + ":";
        if (op == "round") {
          const float v = (float)num((pfx + "round").c_str(), 0);
          if (v > 0.f) fx.pathSteps.push_back({0, v, 0.f, 0.f});
        } else if (op == "bloat") {
          const float v = (float)num((pfx + "bloat").c_str(), 0);
          if (v != 0.f) fx.pathSteps.push_back({1, v, 0.f, 0.f});
        } else if (op == "zigzag") {
          const float v = (float)num((pfx + "zigzag").c_str(), 0);
          if (v != 0.f)
            fx.pathSteps.push_back(
                {2, v, (float)num((pfx + "zigzag_ridges").c_str(), 5),
                 (float)num((pfx + "zigzag_smooth").c_str(), 0)});
        } else if (op == "offset") {
          const float v = (float)num((pfx + "offset").c_str(), 0);
          if (v != 0.f) fx.pathSteps.push_back({3, v, 0.f, 0.f});
        } else if (op == "rough") {
          const float v = (float)num((pfx + "rough").c_str(), 0);
          if (v > 0.f)
            fx.pathSteps.push_back(
                {4, v, (float)num((pfx + "rough_detail").c_str(), 0.03),
                 (float)num((pfx + "rough_seed").c_str(), 0)});
        } else if (op == "resample") {
          const float v =
              std::round((float)num((pfx + "resample").c_str(), 0));
          if (v >= 2.f) fx.pathSteps.push_back({5, v, 0.f, 0.f});
        } else if (op == "voxel") {
          const float v = (float)num((pfx + "voxel").c_str(), 0);
          if (v > 0.f) fx.pathSteps.push_back({6, v, 0.f, 0.f});
        } else if (op == "path_smooth") {
          const float v = (float)num((pfx + "path_smooth").c_str(), 0);
          if (v > 0.f) fx.pathSteps.push_back({7, v, 0.f, 0.f});
        }
      }
    }
  }
  return ok;
}

}  // namespace motolii
