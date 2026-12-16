#include "document/edit/parent.h"

#include <math/mat4.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstring>
#include <map>
#include <sstream>

#include "base/text_util.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/undo.h"

namespace motolii {

using filament::math::mat4;
namespace math = filament::math;

bool doc_parent(Doc& d, int layer, double to) {
  if (!doc_knows(d, layer, "parent", &to)) return false;
  // A ring of layers that each have the next as parent would have no end, so
  // refuse a parent that already has this layer above it. The walk stops after
  // 64 levels.
  for (int up = (int)to, n = 0; up && n < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++n)
    if (up == layer)
      return d.error =
                 "it would go with itself (that one goes with it already)",
             false;
  const double now = d.stage ? d.stage->now : 0.0;
  // Sums how far non-each parents turn the layer and multiply its size,
  // matching doc_above() so `each` groups never cause asymmetric jumps.
  struct ChainScale {
    double turn = 0.0;
    double size = 1.0;
    double sx = 1.0;
    double sy = 1.0;
    double sz = 1.0;
  };
  const auto chain = [&](int up) {
    ChainScale cs;
    for (int n = 0;
         up && n < 64 &&
         (d.on_stage.shown.count(up) || !doc_literal_word(d, up, "kind").empty());
         up = (int)doc_number(d, up, "parent", 0, 0), ++n) {
      if (doc_group_is_each(d, up)) continue;
      cs.turn += doc_number(d, up, "rotate", now, 0);
      cs.size *= doc_number(d, up, "size", now, 1);
      cs.sx *= doc_number(d, up, "scale_x", now, 1);
      cs.sy *= doc_number(d, up, "scale_y", now, 1);
      cs.sz *= doc_number(d, up, "scale_z", now, 1);
    }
    return cs;
  };
  const int oldParent = (int)doc_number(d, layer, "parent", 0, 0);
  const int newParent = (int)to;
  const ChainScale wasChain = chain(oldParent);
  const ChainScale toChain = chain(newParent);

  // Capture total additive `each` shift affecting `layer` at timestamp `t`
  // (covers direct parents, ancestor Each groups, and linked Each groups),
  // matching doc_place() where `world = above * T(pos + eachShift)`.
  const auto eachOffset = [&](double t) -> math::double3 {
    math::double3 sum{0.0, 0.0, 0.0};
    for (const EachGroupMember& gm : doc_each_group_members_ref(d, layer)) {
      const EvalCtx gctx = doc_each_eval_ctx(d, gm.group, layer, t);
      sum.x += doc_number(d, gm.group, "x", gctx, 0.0);
      sum.y += doc_number(d, gm.group, "y", gctx, 0.0);
      sum.z += doc_number(d, gm.group, "z", gctx, 0.0);
    }
    return sum;
  };

  // Record where the layer stands and its parent transform at every position
  // keyframe time and at `now` so animated parents keep every keyframe exact.
  const char* const xyz[] = {"x", "y", "z"};
  std::map<double, math::double4> stood;
  std::map<double, math::mat4> wasAbove;
  const auto sampleAt = [&](double at) {
    if (stood.count(at)) return;
    const math::double3 oldEach = eachOffset(at);
    stood[at] = {doc_number(d, layer, "x", at, 0) + oldEach.x,
                 doc_number(d, layer, "y", at, 0) + oldEach.y,
                 doc_number(d, layer, "z", at, 0) + oldEach.z, 1.0};
    wasAbove[at] = doc_above(d, layer, at);
  };
  sampleAt(now);
  for (const char* name : xyz)
    for (const double at : doc_key_times(d, layer, name)) sampleAt(at);
  const double size = doc_number(d, layer, "size", now, 1);
  doc_act(d);
  bool ok = doc_write_number(d, layer, "parent", to);
  const auto compensated = [&](double at) -> math::double3 {
    const math::mat4 into = inverse(doc_above(d, layer, at)) * wasAbove[at];
    return (into * stood[at]).xyz - eachOffset(at);
  };
  const math::double3 atNow = compensated(now);
  for (int k = 0; ok && k < 3; ++k) {
    const std::vector<double> keys = doc_key_times(d, layer, xyz[k]);
    if (keys.empty()) ok = doc_set(d, layer, xyz[k], atNow[k]);
    for (const double at : keys)
      ok = ok && doc_write_key_value(d, layer, xyz[k], at, compensated(at)[k]);
  }
  const double turnBy = wasChain.turn - toChain.turn;
  if (ok && turnBy != 0.0)
    ok = doc_keys(d, layer, "rotate")
             ? doc_transform_prop(d, layer, "rotate", 1.0, turnBy)
             : doc_set(d, layer, "rotate",
                       doc_number(d, layer, "rotate", now, 0) + turnBy);
  // Transfer `size` and per-axis `scale_x`/`scale_y`/`scale_z` independently
  // so ungrouping or reparenting preserves visual size under both uniform
  // `size` and stage/inspector axis scales.
  const auto transferScale = [&](const char* prop, double wasS, double toS,
                                 double minVal, double maxVal) {
    if (!ok || !doc_knows(d, layer, prop) || std::fabs(toS) <= 1e-6 ||
        std::fabs(wasS - toS) <= 1e-6)
      return;
    const double ratio = std::clamp(wasS / toS, -1e4, 1e4);
    if (std::fabs(ratio) < 1e-4) return;
    if (doc_keys(d, layer, prop)) {
      ok = doc_transform_prop(d, layer, prop, ratio, 0.0);
    } else {
      const double cur = doc_number(d, layer, prop, now, 1.0);
      ok = doc_set(d, layer, prop, std::clamp(cur * ratio, minVal, maxVal));
    }
  };
  transferScale("size", wasChain.size, toChain.size, 1e-3, 1e4);
  transferScale("scale_x", wasChain.sx, toChain.sx, -1e4, 1e4);
  transferScale("scale_y", wasChain.sy, toChain.sy, -1e4, 1e4);
  double sz = 0.0;
  if ((doc_value(d, layer, "scale_z", now, &sz) && sz != 0.0) ||
      doc_keys(d, layer, "scale_z"))
    transferScale("scale_z", wasChain.sz, toChain.sz, -1e4, 1e4);
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}
bool doc_key_here(Doc& d, int layer, const char* name, double at) {
  if (!doc_knows(d, layer, name, nullptr, nullptr, true)) return false;
  // Enable Time Remapping: add a keyframe at the layer's
  // start and one at its end, each holding the layer's own time there. All of
  // it is one undo step.
  if (!strcmp(name, "time_remap") && !doc_keys(d, layer, name)) {
    const double gone = doc_number(d, layer, "begin", 0, 0),
                 start = doc_number(d, layer, "start", 0, 0),
                 lasts = doc_lasts(d, layer);
    doc_act(d);
    const bool ok = doc_key(d, layer, name, start, gone) &&
                    doc_key(d, layer, name, start + lasts, gone + lasts) &&
                    (at <= start || at >= start + lasts ||
                     doc_key(d, layer, name, at, gone + at - start));
    if (!ok) d.act.ok = false;
    return doc_acted(d) && ok;
  }
  if (doc_keys(d, layer, name, at) && doc_keys(d, layer, name)) return true;
  if (doc_is_word_prop(d, layer, name)) {
    const std::string cur = doc_word_at(d, layer, name, at);
    return doc_key_word(d, layer, name, at, cur.c_str(), "step");
  }
  return doc_key(d, layer, name, at,
                 doc_base_number(d, layer, name, at,
                                 doc_usual_on(d, layer, name)));
}
std::vector<int> doc_under(Doc& d, int group) {
  std::vector<int> all;
  if (doc_word(d, group, "shape") != "null") return all;
  for (const int t : doc_laid(d)) {
    int up = (int)doc_number(d, t, "parent", 0, 0);
    for (int n = 0; up > 0 && up != group && n < 64; ++n)
      up = (int)doc_number(d, up, "parent", 0, 0);
    if (up == group) all.push_back(t);
  }
  return all;
}
bool doc_raise(Doc& d, int layer, int places) {
  if (!doc_knows(d, layer)) return false;
  std::vector<int> lie = doc_laid(d), going = doc_under(d, layer);
  going.push_back(layer);
  const long from =
      std::find(lie.begin(), lie.end(), going.front()) - lie.begin();
  lie.erase(std::remove_if(lie.begin(), lie.end(),
                           [&](int t) {
                             return std::find(going.begin(), going.end(), t) !=
                                    going.end();
                           }),
            lie.end());
  const long to = std::clamp(from + (long)places, 0L, (long)lie.size());
  if (to == from) return true;
  lie.insert(lie.begin() + to, going.begin(), going.end());
  doc_act(d);
  bool ok = true;
  for (size_t i = 0; i < lie.size() && ok; ++i)
    ok = doc_write_number(d, lie[i], "order", (double)(i + 1));
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

std::vector<DocExposedSlot> doc_exposed_slots(Doc& d, int group) {
  std::vector<DocExposedSlot> out;
  if (group <= 0) return out;
  const std::string& raw = doc_word_ref(d, group, "exposed");
  if (raw.empty()) return out;
  std::istringstream lines(raw);
  for (std::string line; std::getline(lines, line);) {
    std::istringstream in(line);
    DocExposedSlot s;
    if (!(in >> s.slot_key >> s.child_layer >> s.child_prop)) continue;
    if (s.slot_key.rfind("pub_", 0) != 0 || s.child_layer <= 0 ||
        s.child_layer == group || s.child_prop.empty())
      continue;
    std::getline(in, s.label);
    s.label = trim_ascii(s.label);
    if (s.label.empty()) s.label = s.child_prop;
    out.push_back(std::move(s));
  }
  return out;
}

bool doc_exposed_source(Doc& d, int child, const char* prop, int* out_group,
                        std::string* out_slot_key) {
  if (child <= 0 || !prop || !*prop) return false;
  doc_core_refresh(d);
  int cur = child;
  for (int depth = 0; depth < 16; ++depth) {
    const core::Layer* cl = d.core.committed_layer(cur);
    if (!cl) break;
    const auto pit = cl->properties.find(std::string_view("parent"));
    if (pit == cl->properties.end() || !pit->second.hasNumeric) break;
    const int p = (int)std::lround(pit->second.key_value(0));
    if (p <= 0 || p == cur || p == child) break;
    cur = p;
    if (doc_word_ref(d, p, "exposed").empty()) continue;
    for (const DocExposedSlot& slot : doc_exposed_slots(d, p)) {
      if (slot.child_layer == child && slot.child_prop == prop) {
        if (out_group) *out_group = p;
        if (out_slot_key) *out_slot_key = slot.slot_key;
        return true;
      }
    }
  }
  return false;
}

}  // namespace motolii
