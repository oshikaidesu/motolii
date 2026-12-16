// Document property resolution: derived cache invalidation, live-held overrides,
// signal pipes, exposed group slots, Each-group propagation, and audio clock.
#include "document/evaluate/value_at.h"
#include "document/evaluate/value_at_internal.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <set>
#include <string>
#include <string_view>
#include <type_traits>
#include <vector>

#include "base/color.h"
#include "base/color_morph.h"
#include "base/text_util.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/shown.h"
#include "document/scripts/scripts.h"
#include "document/signals/signals_eval.h"

namespace motolii {

bool doc_rows(Doc& d, char* ask,
              const std::function<void(sqlite3_stmt*)>& each) {
  sqlite3_stmt* rows = nullptr;
  bool ok = sqlite3_prepare_v2(d.file, ask, -1, &rows, nullptr) == SQLITE_OK;
  while (ok && sqlite3_step(rows) == SQLITE_ROW)
    if (each) each(rows);
  sqlite3_finalize(rows);
  sqlite3_free(ask);
  return ok;
}

void doc_clear_derived_caches(Doc& d, bool include_place_layout) {
  d.place_cache.scripted.clear();
  d.place_cache.tracks.clear();
  d.value_cache.signal_pipes.clear();
  d.value_cache.held_signals_layer = 0;
  d.value_cache.held_signals_raw.clear();
  d.value_cache.held_signals_entry = {};
  d.look.jsonHoldersValid = false;
  if (include_place_layout) {
    d.place_cache.halves.clear();
    d.place_cache.talls.clear();
    d.place_cache.placing.clear();
  }
}

void doc_forget(Doc& d) {
  doc_core_invalidate(d);
  doc_clear_derived_caches(d, /*include_place_layout=*/true);
}

void doc_forget_keys(Doc& d, int layer) {
  doc_core_reload_layer(d, layer);
  d.value_cache.signal_pipes.erase(layer);
  // Invalidate scripted caches only for `layer`, its ancestor chain (so parent
  // CSS/flex layouts reflow live), and layers whose scripts read other layers.
  if (!d.place_cache.scripted.empty()) {
    std::set<int> drop{layer};
    int up = (int)doc_number(d, layer, "parent", 0, 0);
    for (int hop = 0; up > 0 && hop < 64 && drop.insert(up).second; ++hop)
      up = (int)doc_number(d, up, "parent", 0, 0);
    std::erase_if(d.place_cache.scripted, [&](const auto& kv) {
      if (drop.count(kv.first)) return true;
      for (const std::string& f : script_files(kv.second.from))
        if (DocScript* sc = doc_script_of(d, f); sc && sc->run && sc->run->asks())
          return true;
      return false;
    });
  }
  if (!d.place_cache.tracks.empty()) {
    std::erase_if(d.place_cache.tracks, [layer](const auto& kv) {
      return std::get<0>(kv.first) == layer;
    });
  }
}

const std::vector<int>& doc_laid(Doc& d) {
  doc_core_refresh(d);
  return d.core.layer_order();
}

const core::Property* doc_prop_of(Doc& d, int layer, const char* name) {
  doc_note_used(d.build_track, layer, name);
  if (d.solver.reading) d.solver.reading->insert(layer);
  if (!name || !*name) return nullptr;
  return doc_core_prop(d, layer, std::string_view(name));
}

namespace {

struct BoolGuard {
  bool& flag;
  explicit BoolGuard(bool& f) : flag(f) { flag = true; }
  ~BoolGuard() { flag = false; }
};

const std::string* held_said(const Doc& d, int layer, const char* name) {
  if (const auto* sd = d.held.said_for(layer))
    if (const auto it = sd->find(name); it != sd->end()) return &it->second;
  return nullptr;
}

const double* held_tried(const Doc& d, int layer, const char* name) {
  if (const auto* tr = d.held.tried_for(layer))
    if (const auto it = tr->find(name); it != tr->end()) return &it->second;
  return nullptr;
}

bool is_schema_word_prop(Doc& d, int layer, const char* name, int depth = 0) {
  if (!name || !*name || depth >= 8) return false;
  if (!std::strncmp(name, "pub_", 4) && layer > 0) {
    for (const DocExposedSlot& slot : doc_exposed_slots(d, layer)) {
      if (slot.slot_key == name)
        return is_schema_word_prop(d, slot.child_layer,
                                   slot.child_prop.c_str(), depth + 1);
    }
    return false;
  }
  const std::string base = fx_entry_path(name);
  const char* check = base.empty() ? name : base.c_str();
  const std::string kind =
      layer == 0 ? std::string("stage")
                 : (!std::strcmp(check, "kind") ? std::string()
                                                : doc_word_ref(d, layer, "kind"));
  for (const DocValue& one : doc_values) {
    if (!std::strcmp(one.name, check) &&
        (kind.empty() || doc_among(one.kinds, kind))) {
      return one.words != nullptr;
    }
  }
  if (!std::strncmp(check, "js_", 3)) {
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        if (!std::strcmp(one.name, check)) return one.words != nullptr;
  }
  return false;
}

DocSample doc_eval_held_sample(Doc& d, int layer, const char* name,
                               const core::Property* p, double at,
                               double otherwise) {
  DocSample s;
  if (!p) {
    if (is_schema_word_prop(d, layer, name)) {
      s.is_word = true;
      s.a_word = s.b_word = doc_script_default_word(d, layer, name);
    } else {
      s.a_num = s.b_num = otherwise;
    }
    return s;
  }
  if (!p->hasWord || p->hasNumeric) {
    s.a_num = s.b_num = doc_eval_held_prop(d, layer, name, p, at, otherwise);
    return s;
  }
  return doc_eval_held_word_sample(d, layer, name, *p, at, otherwise);
}

bool lookup_held_bar_num(const Doc& d, int layer, const char* name,
                         double& out) {
  if (!name || !*name) return false;
  if (!d.held.bar_spans.empty()) {
    if (const auto it = d.held.bar_spans.find(layer);
        it != d.held.bar_spans.end()) {
      if (!std::strcmp(name, "start")) return out = it->second.start, true;
      if (!std::strcmp(name, "duration"))
        return out = it->second.duration, true;
      if (it->second.hasBegin && !std::strcmp(name, "begin"))
        return out = it->second.begin, true;
      if (it->second.updateElementLength &&
          !std::strcmp(name, "element_length"))
        return out = it->second.duration, true;
    }
  }
  if (!d.held.bar_from_start.empty() && !std::strcmp(name, "start")) {
    if (const auto it = d.held.bar_from_start.find(layer);
        it != d.held.bar_from_start.end()) {
      out = std::max(0.0, it->second + d.held.bar_shift);
      return true;
    }
  }
  return false;
}

const core::Property* doc_committed_prop(Doc& d, int layer, const char* name,
                                         const core::Layer*& coreLayer) {
  doc_core_refresh(d);
  if (d.solver.reading) d.solver.reading->insert(layer);
  coreLayer = (name && *name) ? d.core.committed_layer(layer) : nullptr;
  if (!coreLayer) return nullptr;
  const auto pit = coreLayer->properties.find(std::string_view(name));
  return pit != coreLayer->properties.end() ? &pit->second : nullptr;
}

template <typename T>
const T& record_dep(Doc& d, int layer, const char* name, const T& val) {
  if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
    if (layer == d.build_track.layer) {
      if constexpr (std::is_same_v<T, double>)
        d.build_track.deps->nums.try_emplace(name, val);
      else
        d.build_track.deps->words.try_emplace(name, val);
    } else {
      d.build_track.deps->cross[layer].insert(name);
    }
  }
  return val;
}

void apply_exposed_word_override(Doc& d, int layer, const char* name,
                                 const EvalCtx& ctx, double otherwise,
                                 DocSample& s) {
  static thread_local bool in_exposed_sample = false;
  if (in_exposed_sample || !s.is_word || layer <= 0 ||
      std::strncmp(name, "pub_", 4) == 0 ||
      value_is_one_of(name, {"exposed", "parent", "kind"}))
    return;
  int expGroup = 0;
  std::string expSlot;
  if (!doc_exposed_source(d, layer, name, &expGroup, &expSlot)) return;
  const bool groupHasWord =
      !doc_word_ref(d, expGroup, expSlot.c_str()).empty() ||
      doc_prop_of(d, expGroup, expSlot.c_str()) != nullptr ||
      doc_pipes_ref(d, expGroup, expSlot.c_str()) != nullptr;
  if (!groupHasWord) return;
  BoolGuard guard(in_exposed_sample);
  s = doc_sample(d, expGroup, expSlot.c_str(), ctx, otherwise);
}

void apply_each_group_word_pipes(Doc& d, int layer, const char* name,
                                 const EvalCtx& ctx, DocSample& s) {
  static thread_local bool in_each_word_pass = false;
  if (in_each_word_pass || !s.is_word || layer <= 0 ||
      !doc_has_any_each_groups(d) ||
      value_is_one_of(name, {"kind", "name", "signals", "group_apply",
                             "group_links", "fx", "fx_off"}))
    return;
  const auto& gms = doc_each_group_members_ref(d, layer);
  if (gms.empty()) return;
  BoolGuard guard(in_each_word_pass);
  for (const EachGroupMember& gm : gms) {
    if (const auto gpipes = doc_pipes_ref(d, gm.group, name)) {
      const EvalCtx gctx = doc_each_eval_ctx(d, gm.group, layer, ctx.time);
      apply_pipes_to_sample(d, gm.group, name, *gpipes, gctx, s);
    }
  }
}

std::string resolve_sample_word(const char* name, const DocSample& s) {
  if (!s.blending()) return s.word();
  if (s.how == Transition::Scramble)
    return scramble_words(s.a_word, s.b_word, s.u);
  if (s.how != Transition::Step) {
    std::string hex;
    if (morph_color_ramp(s.a_word, s.b_word, s.u, hex)) return hex;
    if (name && value_is_one_of(name, {"box_shape", "avoid_shape"}) &&
        (s.how == Transition::Morph || s.how == Transition::Auto)) {
      char buf[32];
      std::snprintf(buf, sizeof(buf), "%.4f", s.u);
      return "morph|" + s.a_word + "|" + s.b_word + "|" + buf;
    }
  }
  return s.word();
}

EvalCtx doc_default_ctx(const Doc& d, double at) {
  EvalCtx ctx;
  ctx.time = at;
  if (d.copy_context.n > 1) {
    ctx.index = d.copy_context.copy;
    ctx.count = d.copy_context.n;
  }
  if (d.copy_context.has_at) {
    ctx.x = d.copy_context.at.x;
    ctx.y = d.copy_context.at.y;
    ctx.z = d.copy_context.at.z;
  }
  return ctx;
}

void apply_exposed_num_override(Doc& d, int layer, const char* name,
                                const EvalCtx& ctx, double& val) {
  static thread_local bool in_exposed_num = false;
  if (in_exposed_num || layer <= 0 || !name || !*name ||
      std::strncmp(name, "pub_", 4) == 0 ||
      value_is_one_of(name, {"parent", "start", "duration", "order"}))
    return;
  int expGroup = 0;
  std::string expSlot;
  if (!doc_exposed_source(d, layer, name, &expGroup, &expSlot)) return;
  const core::Property* gp = doc_prop_of(d, expGroup, expSlot.c_str());
  if (held_tried(d, expGroup, expSlot.c_str()) == nullptr &&
      !(gp && gp->hasNumeric) &&
      doc_pipes_ref(d, expGroup, expSlot.c_str()) == nullptr)
    return;
  BoolGuard guard(in_exposed_num);
  val = doc_number(d, expGroup, expSlot.c_str(), ctx, val);
}

bool is_each_passthrough_excluded(std::string_view sv) {
  return value_is_one_of(
             sv, {"x", "y", "z", "size", "scale_x", "scale_y", "scale_z",
                  "rotate", "rotate_x", "rotate_y", "opacity", "parent",
                  "start", "end", "order", "visible", "solo", "lock",
                  "target"}) ||
         (sv.size() > 11 && sv.ends_with("_mod_amount")) ||
         (sv.size() > 8 && sv.ends_with("_mod_min")) ||
         (sv.size() > 10 && sv.ends_with("_mod_phase"));
}

void apply_each_group_num_pipes(Doc& d, int layer, const char* name,
                                const EvalCtx& ctx, double& val) {
  static thread_local bool in_each_prop_pass = false;
  if (in_each_prop_pass || layer <= 0 || !name || !*name ||
      !doc_has_any_each_groups(d) || is_each_passthrough_excluded(name))
    return;
  const auto& gms = doc_each_group_members_ref(d, layer);
  if (gms.empty()) return;
  const bool hasColon = std::strchr(name, ':') != nullptr;
  BoolGuard guard(in_each_prop_pass);
  for (const EachGroupMember& gm : gms) {
    auto gpipes = doc_pipes_ref(d, gm.group, name);
    const char* matchProp = name;
    std::string stripped;
    if (!gpipes && hasColon) {
      stripped = fx_entry_path(name);
      if (!stripped.empty() && stripped != name) {
        gpipes = doc_pipes_ref(d, gm.group, stripped.c_str());
        matchProp = stripped.c_str();
      }
    }
    if (gpipes) {
      const EvalCtx gctx = doc_each_eval_ctx(d, gm.group, layer, ctx.time);
      val = apply_pipes_num(d, gm.group, matchProp, *gpipes, gctx, val);
    }
  }
}

}  // namespace

bool doc_has_signals(Doc& d, int layer) {
  return doc_layer_pipes_entry(d, layer).has_active;
}

double doc_base_number(Doc& d, int layer, const char* name, double at,
                       double otherwise) {
  if (layer < 0 || !name || !*name) return otherwise;
  if (double barVal = 0.0; lookup_held_bar_num(d, layer, name, barVal))
    return barVal;
  if (const double* tried = held_tried(d, layer, name)) return *tried;
  const core::Property* p = doc_prop_of(d, layer, name);
  if (!std::strcmp(name, "target"))
    return doc_eval_held_target(d, layer, p, at, otherwise);
  return doc_eval_held_prop(d, layer, name, p, at, otherwise);
}

bool doc_signal_base(Doc& d, int layer, const char* name, double at,
                     double otherwise, double* base_out) {
  if (!base_out || layer < 0 || !name || !*name) return false;
  if (!has_active_num_pipe(doc_pipes_ref(d, layer, name))) return false;
  *base_out = doc_base_number(d, layer, name, at, otherwise);
  return true;
}

DocSample doc_sample(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                     double otherwise) {
  doc_note_used(d.build_track, layer, name);
  DocSample s;
  if (!name || !*name) {
    s.a_num = s.b_num = otherwise;
    return s;
  }
  if (double barVal = 0.0; lookup_held_bar_num(d, layer, name, barVal)) {
    s.a_num = s.b_num = barVal;
    return s;
  }
  const core::Layer* coreLayer = nullptr;
  if (const std::string* said = held_said(d, layer, name)) {
    s.is_word = true;
    s.a_word = s.b_word = *said;
  } else if (const double* tried = held_tried(d, layer, name)) {
    s.a_num = s.b_num = *tried;
  } else {
    const core::Property* p = doc_committed_prop(d, layer, name, coreLayer);
    s = doc_eval_held_sample(d, layer, name, p, ctx.time, otherwise);
  }
  if (const auto pipes = doc_pipes_ref(d, layer, name, coreLayer)) {
    EvalCtx pipeCtx = ctx;
    pipeCtx.time = doc_layer_time(d, layer, ctx.time);
    apply_pipes_to_sample(d, layer, name, *pipes, pipeCtx, s);
  }
  apply_exposed_word_override(d, layer, name, ctx, otherwise, s);
  apply_each_group_word_pipes(d, layer, name, ctx, s);
  return s;
}

std::string doc_word_at(Doc& d, int layer, const char* name, double at) {
  const DocSample s = doc_sample(d, layer, name, doc_default_ctx(d, at), 0.0);
  if (s.is_word)
    return record_dep(d, layer, name, resolve_sample_word(name, s));
  return doc_word(d, layer, name);
}

double doc_number(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                  double otherwise) {
  const double at = ctx.time;
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](double v) { return record_dep(d, layer, name, v); };
  if (double barVal = 0.0; lookup_held_bar_num(d, layer, name, barVal))
    return record(barVal);
  double val = otherwise;
  if (const double* tried = held_tried(d, layer, name)) {
    val = *tried;
    if (const auto pipes = doc_pipes_ref(d, layer, name)) {
      EvalCtx pipeCtx = ctx;
      pipeCtx.time = doc_layer_time(d, layer, ctx.time);
      val = apply_pipes_num(d, layer, name, *pipes, pipeCtx, val);
    }
  } else {
    const core::Layer* coreLayer = nullptr;
    const core::Property* p = doc_committed_prop(d, layer, name, coreLayer);
    if (name && !std::strcmp(name, "target"))
      return record(doc_eval_held_target(d, layer, p, at, otherwise));
    val = doc_eval_held_prop(d, layer, name, p, at, otherwise);
    if (const auto pipes = doc_pipes_ref(d, layer, name, coreLayer)) {
      EvalCtx pipeCtx = ctx;
      pipeCtx.time = doc_layer_time(d, layer, ctx.time);
      val = apply_pipes_num(d, layer, name, *pipes, pipeCtx, val);
    }
  }
  // Let an ancestor group's published control drive this child before Each-group modulation.
  apply_exposed_num_override(d, layer, name, ctx, val);
  // Each-group signal passthrough for member properties (transform/opacity run in place.cpp).
  apply_each_group_num_pipes(d, layer, name, ctx, val);
  return record(val);
}

bool doc_audio_sample_time(Doc& d, int layer, double at, double* out_sec,
                           double* out_vol) {
  if (layer <= 0 || !out_sec) return false;
  if (!doc_layer_active_at(d, layer, at)) return false;
  const double vol = std::max(0.0, doc_number(d, layer, "volume", at, 1.0));
  if (out_vol) *out_vol = vol;
  const double localAt = doc_element_now(d, layer, at);
  const double start = doc_number(d, layer, "start", 0, 0.0);
  const double lasts = doc_lasts(d, layer);
  const double begin = doc_number(d, layer, "begin", 0, 0.0);
  const double speed = doc_number(d, layer, "speed", localAt, 1.0);
  double own = speed < 0.0 ? begin + (start + lasts - localAt) * (-speed)
                           : begin + (localAt - start) * speed;
  if (doc_prop_of(d, layer, "time_remap") != nullptr ||
      doc_pipes_ref(d, layer, "time_remap") != nullptr) {
    own = std::max(0.0, doc_number(d, layer, "time_remap", localAt, own));
  }
  if (!std::isfinite(own) || own < 0.0) return false;
  *out_sec = own;
  return true;
}

double doc_number(Doc& d, int layer, const char* name, double at,
                  double otherwise) {
  return doc_number(d, layer, name, doc_default_ctx(d, at), otherwise);
}

double doc_signal_own(Doc& d, int layer, const char* name, double at,
                      double shown) {
  if (layer < 0 || !name || !*name) return shown;
  const auto pipes = doc_pipes_ref(d, layer, name);
  if (!has_active_num_pipe(pipes)) return shown;
  // Numeric `+` / `*` pipe stacks are affine in Base: evaluate at 0 and 1 to invert.
  const EvalCtx ctx = doc_default_ctx(d, at);
  const double offset = apply_pipes_num(d, layer, name, *pipes, ctx, 0.0);
  const double slope =
      apply_pipes_num(d, layer, name, *pipes, ctx, 1.0) - offset;
  if (!std::isfinite(offset) || !std::isfinite(slope) ||
      std::abs(slope) < 1e-6)
    return shown;
  const double base = (shown - offset) / slope;
  return std::isfinite(base) ? base : shown;
}

const std::string& doc_word_ref(Doc& d, int layer, const char* name) {
  static const std::string kEmpty;
  static const std::string kStage = "stage";
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](const std::string& w) -> const std::string& {
    return record_dep(d, layer, name, w);
  };
  if (!name || !*name) return kEmpty;
  // Layer 0 is the stage; its properties apply to the whole image.
  if (layer == 0 && !std::strcmp(name, "kind")) return kStage;
  static thread_local bool in_exposed_word = false;
  if (!in_exposed_word && layer > 0 && std::strncmp(name, "pub_", 4) != 0 &&
      !value_is_one_of(name, {"exposed", "parent", "kind", "group_apply",
                              "group_links"})) {
    const std::string* exposed = nullptr;
    {
      BoolGuard guard(in_exposed_word);
      int expGroup = 0;
      std::string expSlot;
      if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
        const std::string& gw = doc_word_ref(d, expGroup, expSlot.c_str());
        if (!gw.empty()) exposed = &gw;
      }
    }
    if (exposed) return record(*exposed);
  }
  if (const std::string* said = held_said(d, layer, name))
    return record(*said);
  const auto num_word = [&](double v) -> const std::string& {
    static thread_local std::string numText;
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%.17g", v);
    return record(numText = buf);
  };
  if (const double* tried = held_tried(d, layer, name))
    return num_word(*tried);
  if (const core::Property* p =
          doc_core_prop(d, layer, std::string_view(name))) {
    if (p->hasWord) return record(p->word);
    if (p->hasNumeric)
      return num_word(p->keyframes.empty() ? p->number
                                           : p->keyframes.back().value);
  }
  return record(kEmpty);
}

std::string doc_word(Doc& d, int layer, const char* name) {
  return doc_word_ref(d, layer, name);
}

bool doc_needs_match_for(Doc& d, int layer, const std::string& name) {
  if (layer <= 0) return true;
  if (d.on_stage.shown.find(layer) == d.on_stage.shown.end()) return true;
  for (const auto& [id, shown] : d.on_stage.shown)
    if (shown.deps.touches(id, layer, name)) return true;
  return false;
}

}  // namespace motolii
