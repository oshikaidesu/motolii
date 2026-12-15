// In-memory pointer drag overlay (hold / carry / commit as one undo step).
#include "document/edit/hold.h"

#include <math/mat3.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>

#include "base/color.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/paths.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/scripts/expressions.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::math::float2;
using filament::math::mat3;
namespace math = filament::math;

namespace {

thread_local bool g_defer_carry_eval = false;
thread_local bool g_carry_eval_deferred = false;

bool reject_if_writing(Doc& d) {
  if (!d.video_export.writing) return false;
  d.error = "the document is being written as a film: nothing is held until that is done";
  return true;
}

void eval_or_defer(Doc& d, double now) {
  if (g_defer_carry_eval)
    g_carry_eval_deferred = true;
  else
    doc_evaluate(d, now);
}

// Skip descendants when an ancestor is held to avoid double-applying deltas.
bool peer_has_held_ancestor(Doc& d, const DocHeld& h, int id) {
  int up = (int)doc_number(d, id, "parent", 0, 0);
  for (int hop = 0; up > 0 && hop < 64; ++hop) {
    if (h.holds_layer(up)) return true;
    up = (int)doc_number(d, up, "parent", 0, 0);
  }
  for (int g : doc_each_groups_for(d, id))
    if (g != id && h.holds_layer(g)) return true;
  return false;
}

bool is_inherited_prop(std::string_view name) {
  for (const std::string_view k :
       {"x", "y", "z", "scale_x", "scale_y", "scale_z", "size", "rotate",
        "rotate_x", "rotate_y", "opacity"})
    if (name == k) return true;
  return false;
}

void record_bar_children(Doc& d, int id, std::unordered_map<int, double>& out) {
  for (const int child : doc_under(d, id))
    if (!doc_effectively_locked(d, child) && !out.count(child))
      out[child] = doc_number(d, child, "start", 0, 0);
}

double committed_prop0(const core::Layer* committed, const char* name) {
  if (!committed) return 0.0;
  const auto it = committed->properties.find(name);
  return (it != committed->properties.end() && it->second.hasNumeric)
             ? it->second.key_value(0)
             : 0.0;
}

struct DragAxes {
  bool is2d = false;
  bool moveZ = false;
  math::mat3 camWays{};
};

DragAxes layer_drag_axes(Doc& d, int layer) {
  const auto it = d.on_stage.shown.find(layer);
  const bool is2d = it != d.on_stage.shown.end()
                        ? it->second.space == 2
                        : doc_literal_word(d, layer, "space") == "2d";
  const math::mat3 camWays = (is2d || !d.stage || !d.stage->camera)
                                 ? math::mat3{}
                                 : stage_cam_model(d.stage->camera).upperLeft();
  const bool moveZ =
      !is2d && (d.working_camera.on || std::fabs(camWays[0].z) > 1e-6 ||
                std::fabs(camWays[1].z) > 1e-6);
  return {is2d, moveZ, camWays};
}

double held_was(Doc& d, int layer, std::map<std::string, double>& from,
                double now, const char* name) {
  if (auto it = from.find(name); it != from.end()) return it->second;
  return from.emplace(name, doc_number(d, layer, name, now,
                                       doc_usual_on(d, layer, name)))
      .first->second;
}

// Capture pre-signal Base(t) so multi-layer drags do not double-apply signal offsets.
double held_was_base(Doc& d, int layer, std::map<std::string, double>& from,
                     double now, const char* name) {
  const std::string key = std::string(" base:") + name;
  if (auto it = from.find(key); it != from.end()) return it->second;
  const double usual = doc_usual_on(d, layer, name);
  double base = 0.0;
  const double v = doc_signal_base(d, layer, name, now, usual, &base)
                       ? base
                       : doc_number(d, layer, name, now, usual);
  return from.emplace(key, v).first->second;
}

bool held_tries(Doc& d, int layer, std::map<std::string, double>& tried,
                const char* name, double is) {
  return doc_knows(d, layer, name, &is) && (tried[name] = is, true);
}

void unify_scale_axes(double& k0, double& k1, bool& on0, bool& on1,
                      double g0, double g1, double n0, double n1) {
  if (on0 && on1) {
    const double denom = g0 * g0 + g1 * g1;
    k0 = k1 = denom >= 4.0 ? (n0 * g0 + n1 * g1) / denom : 1.0;
  } else if (on0)
    k1 = k0;
  else if (on1)
    k0 = k1;
  on0 = on1 = on0 || on1;
}

void store_vec3(std::map<std::string, double>& m, const char* p,
                const math::double3& v) {
  m[std::string(p) + 'x'] = v.x;
  m[std::string(p) + 'y'] = v.y;
  m[std::string(p) + 'z'] = v.z;
}

math::double3 load_vec3(std::map<std::string, double>& m, const char* p) {
  return {m[std::string(p) + 'x'], m[std::string(p) + 'y'],
          m[std::string(p) + 'z']};
}

}  // namespace

bool doc_hold(Doc& d, int layer) {
  if (!doc_knows(d, layer)) return false;
  if (doc_effectively_locked(d, layer))
    return d.error = "layer is locked", false;
  if (reject_if_writing(d)) return false;
  if (d.held.layer != layer || !d.held.peers.empty() ||
      !d.held.bar_from_start.empty() || !d.held.bar_spans.empty() ||
      !d.held.key_moves.empty()) {
    d.held = DocHeld{};
    d.held.layer = layer;
  }
  return true;
}

bool doc_hold_layers(Doc& d, int lead, const std::vector<int>& peers) {
  if (!doc_knows(d, lead) || reject_if_writing(d)) return false;
  std::vector<int> clean;
  clean.reserve(peers.size());
  for (const int id : peers) {
    if (id == lead || !doc_knows(d, id) || doc_effectively_locked(d, id))
      continue;
    if (std::find(clean.begin(), clean.end(), id) == clean.end())
      clean.push_back(id);
  }
  if (clean.empty()) return doc_hold(d, lead);
  bool same = d.held.layer == lead && d.held.bar_from_start.empty() &&
              d.held.bar_spans.empty() && d.held.key_moves.empty() &&
              d.held.peers.size() == clean.size();
  for (size_t i = 0; same && i < clean.size(); ++i)
    same = d.held.peers[i].layer == clean[i];
  if (same) return true;
  d.held = DocHeld{};
  d.held.layer = lead;
  d.held.peers.reserve(clean.size());
  for (const int id : clean) d.held.peers.push_back(DocHeld::Peer{id, {}, {}, {}});
  return true;
}

bool doc_carry_defer_set(bool on) {
  const bool prev = g_defer_carry_eval;
  g_defer_carry_eval = on;
  if (on) g_carry_eval_deferred = false;
  return prev;
}

bool doc_carry_defer_take() {
  const bool was = g_carry_eval_deferred;
  g_carry_eval_deferred = false;
  return was;
}

bool doc_hold_bars(Doc& d, const std::vector<int>& layers) {
  if (reject_if_writing(d)) return false;
  DocHeld next;
  next.from[" bar"] = 1.0;
  for (const int id : layers) {
    if (!doc_knows(d, id) || doc_effectively_locked(d, id)) continue;
    if (next.layer < 0) next.layer = id;
    if (!next.bar_from_start.count(id))
      next.bar_from_start[id] = doc_number(d, id, "start", 0, 0);
    record_bar_children(d, id, next.bar_from_start);
  }
  if (next.bar_from_start.empty())
    return d.error = "no valid layers to hold", false;
  d.held = std::move(next);
  return true;
}

bool doc_carry_keys(Doc& d, const std::string& spec) {
  if (d.video_export.writing) return false;
  d.held.key_moves.clear();
  if (!spec.empty()) {
    std::istringstream in(spec);
    for (std::string tok; in >> tok;) {
      const size_t p1 = tok.find('|'),
                   p2 = p1 == std::string::npos ? p1 : tok.find('|', p1 + 1),
                   colon = p2 == std::string::npos ? p2 : tok.find(':', p2 + 1);
      if (colon == std::string::npos) continue;
      try {
        const int layer = std::stoi(tok.substr(0, p1));
        std::string prop = tok.substr(p1 + 1, p2 - p1 - 1);
        const double from = std::stod(tok.substr(p2 + 1, colon - p2 - 1));
        const double to = std::stod(tok.substr(colon + 1));
        if (layer > 0 && std::isfinite(from) && std::isfinite(to) && to >= 0.0)
          d.held.key_moves[layer].push_back({std::move(prop), from, to});
      } catch (...) {
      }
    }
  }
  if (d.stage) eval_or_defer(d, d.stage->now);
  return true;
}

bool doc_carry_spans(Doc& d, const std::string& spec) {
  if (d.video_export.writing) return false;
  d.held.bar_spans.clear();
  if (!spec.empty()) {
    doc_core_refresh(d);
    std::istringstream in(spec);
    for (std::string tok; in >> tok;) {
      const size_t c1 = tok.find(':'),
                   c2 = c1 == std::string::npos ? c1 : tok.find(':', c1 + 1);
      if (c2 == std::string::npos) continue;
      const size_t c3 = tok.find(':', c2 + 1);
      try {
        const int lid = std::stoi(tok.substr(0, c1));
        const double rawStart = std::stod(tok.substr(c1 + 1, c2 - c1 - 1));
        const double rawDur = std::stod(
            c3 == std::string::npos ? tok.substr(c2 + 1)
                                    : tok.substr(c2 + 1, c3 - c2 - 1));
        const bool isGroup = c3 != std::string::npos && tok.substr(c3 + 1) == "g";
        if (lid <= 0 || !std::isfinite(rawStart) || !std::isfinite(rawDur) ||
            !doc_knows(d, lid) || doc_effectively_locked(d, lid))
          continue;
        const double nextStart = std::max(0.0, rawStart);
        const double nextDur = std::max(core::kMinLayerDuration, rawDur);
        const core::Layer* committed = d.core.committed_layer(lid);
        const double origStart = committed ? committed->start : 0.0;
        const double origDur = committed && committed->duration > 0.0
                                   ? committed->duration
                                   : core::kDefaultLayerDuration;
        const double origBegin = committed_prop0(committed, "begin");
        const double origElemLen = committed_prop0(committed, "element_length");
        const double cutTail = (origStart + origDur) - (nextStart + nextDur);
        const double on = doc_own_clock(d, lid, nextStart - origStart) +
                          doc_own_clock_tail(d, lid, cutTail);
        d.held.bar_spans[lid] = {nextStart, nextDur, on != 0.0,
                                 std::max(0.0, origBegin + on),
                                 isGroup && origElemLen > 0.0};
      } catch (...) {
      }
    }
  }
  if (d.stage) eval_or_defer(d, d.stage->now);
  return true;
}

double doc_own_clock(Doc& d, int t, double by) {
  if (!doc_knows(d, t, "begin")) return 0.0;
  if (doc_word(d, t, "kind") == "video") {
    // Reversed clips trim from the top end without advancing begin.
    const double spd = doc_number(d, t, "speed", doc_stage_now(d), 1);
    return spd > 0.0 ? by * spd : 0.0;
  }
  return doc_word(d, t, "script").empty() ? 0.0 : by;
}

double doc_own_clock_tail(Doc& d, int t, double cut_tail) {
  if (!doc_knows(d, t, "begin") || doc_word(d, t, "kind") != "video") return 0.0;
  const double spd = doc_number(d, t, "speed", doc_stage_now(d), 1);
  return spd < 0.0 ? cut_tail * (-spd) : 0.0;
}

namespace {

struct CarryCtx {
  Doc& d;
  DocHeld& h;
  double now = 0.0;
  DragAxes axes;
  bool even = false;
  bool leadHasAncestor = false;
  bool matched = false;

  double was(const char* n) { return held_was(d, h.layer, h.from, now, n); }
  double was_base(const char* n) {
    return held_was_base(d, h.layer, h.from, now, n);
  }
  bool tries(const char* n, double v) {
    return held_tries(d, h.layer, h.tried, n, v);
  }
  double peer_was(DocHeld::Peer& p, const char* n) {
    return held_was(d, p.layer, p.from, now, n);
  }
  double peer_was_base(DocHeld::Peer& p, const char* n) {
    return held_was_base(d, p.layer, p.from, now, n);
  }
  bool peer_tries(DocHeld::Peer& p, const char* n, double v) {
    return held_tries(d, p.layer, p.tried, n, v);
  }
};

bool carry_place_one(Doc& d, double now, int lid,
                     std::map<std::string, double>& from,
                     std::map<std::string, double>& tried, const DragAxes& ax,
                     double a, double b, bool apply, bool shortCircuit) {
  if (!from.count(" point")) {
    from[" point"] = doc_point(d, lid, now);
    const math::double3 mp = doc_motion_path_offset(d, lid, now);
    const auto keyedAxis = [&](const char* name) {
      return d.keying.on || doc_keys_of(d, lid, name).at.size() > 1;
    };
    from[" mp_x"] = keyedAxis("x") ? mp.x : 0.0;
    from[" mp_y"] = keyedAxis("y") ? mp.y : 0.0;
    from[" mp_z"] = keyedAxis("z") ? mp.z : 0.0;
  }
  const double x = held_was_base(d, lid, from, now, "x") + from[" mp_x"];
  const double y = held_was_base(d, lid, from, now, "y") + from[" mp_y"];
  const double z =
      ax.moveZ ? held_was_base(d, lid, from, now, "z") + from[" mp_z"] : 0.0;
  const double pt = std::max(1e-3, from[" point"]);
  const math::double3 delta =
      inverse(doc_above(d, lid, now).upperLeft()) *
      (ax.camWays * math::double3{a / pt, -b / pt, 0.0});
  if (!apply) return true;
  const bool ox = held_tries(d, lid, tried, "x", x + delta.x);
  const bool oy =
      (!shortCircuit || ox) && held_tries(d, lid, tried, "y", y + delta.y);
  const bool oz =
      !ax.moveZ || ((!shortCircuit || (ox && oy)) &&
                    held_tries(d, lid, tried, "z", z + delta.z));
  return ox && oy && oz;
}

bool carry_place(CarryCtx& cx, double a, double b) {
  bool ok = carry_place_one(cx.d, cx.now, cx.h.layer, cx.h.from, cx.h.tried,
                            cx.axes, a, b, !cx.leadHasAncestor, true);
  if (ok) {
    for (auto& p : cx.h.peers) {
      if (!peer_has_held_ancestor(cx.d, cx.h, p.layer)) {
        carry_place_one(cx.d, cx.now, p.layer, p.from, p.tried,
                        layer_drag_axes(cx.d, p.layer), a, b, true, false);
      }
    }
  }
  return ok;
}

bool carry_grip(CarryCtx& cx, double a, double b) {
  double frame[8];
  if (!doc_frame(cx.d, cx.h.layer, cx.now, frame)) {
    cx.d.error = "it has no frame on the picture";
    return false;
  }
  const auto shown = cx.d.on_stage.shown.find(cx.h.layer);
  cx.h.from[" grip x"] = a;
  cx.h.from[" grip y"] = b;
  cx.h.from[" pivot x"] = frame[5];
  cx.h.from[" pivot y"] = frame[6];
  cx.h.from[" turned"] = frame[4];
  cx.h.from[" middle x"] = frame[0];
  cx.h.from[" middle y"] = frame[1];
  cx.h.from[" wide"] = frame[2];
  cx.h.from[" high"] = frame[3];
  cx.h.from[" point"] = doc_point(cx.d, cx.h.layer, cx.now);
  // 3D/tilted screen bounds do not match local X/Y; scale uniformly across X/Y/Z.
  const bool uniform3d =
      (shown != cx.d.on_stage.shown.end() &&
       (shown->second.solid != nullptr || shown->second.shape != nullptr)) ||
      doc_word(cx.d, cx.h.layer, "kind") == "solid" ||
      doc_number(cx.d, cx.h.layer, "rotate_x", cx.now, 0) != 0.0 ||
      doc_number(cx.d, cx.h.layer, "rotate_y", cx.now, 0) != 0.0;
  cx.h.from[" uniform3d"] = uniform3d ? 1.0 : 0.0;
  for (const char* k : {"scale_x", "scale_y", "rotate", "rotate_x", "rotate_y",
                        "anchor_x", "anchor_y", "x", "y"})
    cx.was(k);
  if (doc_knows(cx.d, cx.h.layer, "scale_z")) cx.was("scale_z");
  if (doc_knows(cx.d, cx.h.layer, "anchor_z")) cx.was("anchor_z");
  if (cx.axes.moveZ) cx.was("z");
  return true;
}

bool carry_scale(CarryCtx& cx, double a, double b) {
  if (!cx.h.from.count(" grip x")) {
    cx.d.error = "the hand has not said where it took hold (grip)";
    return false;
  }
  const double px = cx.h.from[" pivot x"];
  const double py = cx.h.from[" pivot y"];
  const double gx = cx.h.from[" grip x"] - px;
  const double gy = cx.h.from[" grip y"] - py;
  const double hx = gx + a;
  const double hy = gy + b;
  const double turned = cx.h.from[" turned"] * (double)TAU / 360.0;
  const double c = std::cos(-turned);
  const double s = std::sin(-turned);
  const double g0 = c * gx - s * gy;
  const double g1 = s * gx + c * gy;
  const double n0 = c * hx - s * hy;
  const double n1 = s * hx + c * hy;
  bool on0 = std::fabs(g0) >= 2.0;
  bool on1 = std::fabs(g1) >= 2.0;
  double k0 = on0 ? n0 / g0 : 1.0;
  double k1 = on1 ? n1 / g1 : 1.0;
  const bool uniform3d =
      cx.h.from.count(" uniform3d") && cx.h.from[" uniform3d"] > 0.5;
  if (cx.even || uniform3d) unify_scale_axes(k0, k1, on0, on1, g0, g1, n0, n1);
  bool ok = true;
  if (!cx.leadHasAncestor) {
    ok = cx.tries("scale_x",
                  on0 ? cx.was_base("scale_x") * k0 : cx.was_base("scale_x")) &&
         cx.tries("scale_y",
                  on1 ? cx.was_base("scale_y") * k1 : cx.was_base("scale_y"));
    if (ok && doc_knows(cx.d, cx.h.layer, "scale_z") &&
        cx.was_base("scale_z") != 0.0 &&
        (uniform3d || cx.h.tried.count("scale_z"))) {
      ok = cx.tries("scale_z", uniform3d && (on0 || on1)
                                   ? cx.was_base("scale_z") * k0
                                   : cx.was_base("scale_z"));
    }
    // Reset position if switching from "side" to "scale" (Alt) mid-drag.
    for (const char* ax : {"x", "y", "z"})
      if (ok && cx.h.tried.count(ax)) ok = cx.tries(ax, cx.was_base(ax));
  }
  if (ok) {
    for (auto& p : cx.h.peers) {
      if (peer_has_held_ancestor(cx.d, cx.h, p.layer)) continue;
      if (on0) cx.peer_tries(p, "scale_x", cx.peer_was_base(p, "scale_x") * k0);
      if (on1) cx.peer_tries(p, "scale_y", cx.peer_was_base(p, "scale_y") * k1);
      if (doc_knows(cx.d, p.layer, "scale_z") &&
          (uniform3d || p.tried.count("scale_z"))) {
        cx.peer_tries(p, "scale_z",
                      uniform3d && (on0 || on1)
                          ? cx.peer_was_base(p, "scale_z") * k0
                          : cx.peer_was_base(p, "scale_z"));
      }
      for (const char* ax : {"x", "y", "z"})
        if (p.tried.count(ax)) cx.peer_tries(p, ax, cx.peer_was_base(p, ax));
    }
  }
  return ok;
}

bool carry_turn(CarryCtx& cx, double a, double b) {
  if (!cx.h.from.count(" grip x")) {
    cx.d.error = "the hand has not said where it took hold (grip)";
    return false;
  }
  const double gx = cx.h.from[" grip x"] - cx.h.from[" pivot x"];
  const double gy = cx.h.from[" grip y"] - cx.h.from[" pivot y"];
  const double sweep = std::atan2(gy + b, gx + a) - std::atan2(gy, gx);
  const double rawTo = cx.was_base("rotate") - sweep * 360.0 / (double)TAU;
  const double to = cx.even ? std::round(rawTo / 15.0) * 15.0 : rawTo;
  bool ok = cx.leadHasAncestor ? true : cx.tries("rotate", to);
  if (ok) {
    const double delta = to - cx.was_base("rotate");
    for (auto& p : cx.h.peers) {
      if (!peer_has_held_ancestor(cx.d, cx.h, p.layer))
        cx.peer_tries(p, "rotate", cx.peer_was_base(p, "rotate") + delta);
    }
  }
  return ok;
}

bool carry_pivot(CarryCtx& cx, double a, double b) {
  if (!cx.h.from.count(" grip x")) {
    cx.d.error = "the hand has not said where it took hold (grip)";
    return false;
  }
  float2 half{0.5f};
  float deep = 0.f;
  doc_anchor_half(cx.d, cx.h.layer, &half, &deep);
  const double pt = std::max(1e-3, cx.h.from[" point"]);
  const double size = cx.was("size") == 0.0
                          ? 1.0
                          : doc_number(cx.d, cx.h.layer, "size", cx.now, 1);
  const math::double3 move =
      inverse(doc_above(cx.d, cx.h.layer, cx.now).upperLeft()) *
      (cx.axes.camWays * math::double3{a / pt, -b / pt, 0.0});
  const auto rad = [](double deg) { return deg * (double)TAU / 360.0; };
  const math::mat3 rot =
      (math::mat4::rotation(rad(cx.was("rotate")), math::double3{0, 0, 1}) *
       math::mat4::rotation(rad(cx.was("rotate_y")), math::double3{0, 1, 0}) *
       math::mat4::rotation(rad(cx.was("rotate_x")), math::double3{1, 0, 0}))
          .upperLeft();
  const math::double3 local = transpose(rot) * move;
  const auto nz = [](double v) { return v == 0.0 ? 1.0 : v; };
  const double fx = size * nz(cx.was("scale_x")) * std::max(half.x, 1e-6f);
  const double fy = size * nz(cx.was("scale_y")) * std::max(half.y, 1e-6f);
  const bool useZ = deep > 1e-6f && doc_knows(cx.d, cx.h.layer, "anchor_z");
  const double sz =
      doc_knows(cx.d, cx.h.layer, "scale_z") ? cx.was("scale_z") : 1.0;
  const double fz = useZ ? size * nz(sz) * deep : 1.0;
  const double dax = local.x / fx;
  const double day = local.y / fy;
  const double daz = useZ ? local.z / fz : 0.0;
  bool ok = cx.tries("anchor_x", cx.was("anchor_x") + dax) &&
            cx.tries("anchor_y", cx.was("anchor_y") + day) &&
            (!useZ || cx.tries("anchor_z", cx.was("anchor_z") + daz));
  const math::double3 shift =
      rot * math::double3{dax * fx, day * fy, useZ ? daz * fz : 0.0};
  return ok && cx.tries("x", cx.was("x") + shift.x) &&
         cx.tries("y", cx.was("y") + shift.y) &&
         (!(!cx.axes.is2d && (cx.axes.moveZ || std::fabs(shift.z) > 1e-9)) ||
          cx.tries("z", cx.was("z") + shift.z));
}

void refine_side_scale_frame(CarryCtx& cx, double mx, double my, double w,
                             double hi, double c, double s,
                             const math::double2& o, bool on0, bool on1,
                             bool lockUniform, const math::mat3& invAbove,
                             double& kCur0, double& kCur1, double& posX,
                             double& posY, double& posZ) {
  const math::double2 targetO{mx + c * o.x + s * o.y, my - s * o.x + c * o.y};
  const double targetW = on0 ? std::fabs(kCur0) * w : w;
  const double targetH = on1 ? std::fabs(kCur1) * hi : hi;
  const auto span_of = [&](double sw, double sh) {
    return (on0 && on1) ? std::hypot(sw, sh) : (on0 ? sw : sh);
  };
  const double targetSpan = std::fabs(kCur0) * span_of(w, hi);
  const double oxSign =
      o.x == 0.0 ? 0.0 : (o.x > 0.0 ? 1.0 : -1.0) * (kCur0 < 0.0 ? -1.0 : 1.0);
  const double oySign =
      o.y == 0.0 ? 0.0 : (o.y > 0.0 ? 1.0 : -1.0) * (kCur1 < 0.0 ? -1.0 : 1.0);
  const auto corner_of = [&](const double f[8]) -> math::double2 {
    const double ct = std::cos(f[4] * (double)TAU / 360.0);
    const double st = std::sin(f[4] * (double)TAU / 360.0);
    const double ox = oxSign * 0.5 * f[2];
    const double oy = oySign * 0.5 * f[3];
    return {f[0] + ct * ox - st * oy, f[1] + st * ox + ct * oy};
  };
  for (int iter = 0; iter < 5; ++iter) {
    double cur[8];
    if (!doc_frame(cx.d, cx.h.layer, cx.now, cur)) break;
    const math::double2 errO = targetO - corner_of(cur);
    const double sizeErr =
        lockUniform ? std::fabs(targetSpan - span_of(cur[2], cur[3]))
                    : std::hypot(on0 ? (targetW - cur[2]) : 0.0,
                                 on1 ? (targetH - cur[3]) : 0.0);
    if (std::hypot(errO.x, errO.y) < 0.05 && sizeErr < 0.05) break;
    if (sizeErr >= 0.05) {
      if (lockUniform) {
        const double curSpan = span_of(cur[2], cur[3]);
        if (curSpan > 1e-3 && targetSpan > 1e-3) {
          const double ratio = std::clamp(targetSpan / curSpan, 0.25, 4.0);
          kCur0 *= ratio;
          kCur1 *= ratio;
          if (on0) cx.tries("scale_x", cx.was("scale_x") * kCur0);
          if (on1) cx.tries("scale_y", cx.was("scale_y") * kCur1);
          if (doc_knows(cx.d, cx.h.layer, "scale_z") && cx.was("scale_z") != 0.0)
            cx.tries("scale_z", cx.was("scale_z") * kCur0);
        }
      } else {
        if (on0 && cur[2] > 1e-3 && targetW > 1e-3) {
          kCur0 *= std::clamp(targetW / cur[2], 0.25, 4.0);
          cx.tries("scale_x", cx.was("scale_x") * kCur0);
        }
        if (on1 && cur[3] > 1e-3 && targetH > 1e-3) {
          kCur1 *= std::clamp(targetH / cur[3], 0.25, 4.0);
          cx.tries("scale_y", cx.was("scale_y") * kCur1);
        }
      }
      if (!doc_frame(cx.d, cx.h.layer, cx.now, cur)) break;
    }
    const math::double2 fixO = targetO - corner_of(cur);
    if (std::hypot(fixO.x, fixO.y) >= 0.05) {
      const double curPt = std::max(1e-3, doc_point(cx.d, cx.h.layer, cx.now));
      const math::double3 fix =
          invAbove *
          (cx.axes.camWays * math::double3{fixO.x / curPt, -fixO.y / curPt, 0.0});
      posX += fix.x;
      posY += fix.y;
      if (cx.axes.moveZ) posZ += fix.z;
      cx.tries("x", posX);
      cx.tries("y", posY);
      if (cx.axes.moveZ) cx.tries("z", posZ);
    }
  }
}

void apply_side_scale_peers(CarryCtx& cx, bool on0, bool on1, bool uniform3d,
                            double kApplied0, double kApplied1) {
  for (auto& p : cx.h.peers) {
    if (peer_has_held_ancestor(cx.d, cx.h, p.layer)) continue;
    if (on0) cx.peer_tries(p, "scale_x", cx.peer_was(p, "scale_x") * kApplied0);
    if (on1) cx.peer_tries(p, "scale_y", cx.peer_was(p, "scale_y") * kApplied1);
    if (doc_knows(cx.d, p.layer, "scale_z") &&
        cx.peer_was(p, "scale_z") != 0.0 &&
        (uniform3d || p.tried.count("scale_z"))) {
      cx.peer_tries(p, "scale_z",
                    uniform3d && (on0 || on1)
                        ? cx.peer_was(p, "scale_z") * kApplied0
                        : cx.peer_was(p, "scale_z"));
    }
  }
}

bool carry_side_lead(CarryCtx& cx, double mx, double my, double w, double hi,
                     double c, double s, const math::double2& o,
                     const math::double2& pivot, bool on0, bool on1,
                     bool uniform3d, double k0, double k1, double& kApplied0,
                     double& kApplied1) {
  bool ok =
      cx.tries("scale_x",
               on0 ? cx.was_base("scale_x") * k0 : cx.was_base("scale_x")) &&
      cx.tries("scale_y",
               on1 ? cx.was_base("scale_y") * k1 : cx.was_base("scale_y"));
  if (ok && doc_knows(cx.d, cx.h.layer, "scale_z") &&
      cx.was_base("scale_z") != 0.0 &&
      (uniform3d || cx.h.tried.count("scale_z"))) {
    ok = cx.tries("scale_z", uniform3d && (on0 || on1)
                                 ? cx.was_base("scale_z") * k0
                                 : cx.was_base("scale_z"));
  }
  const math::double2 back{(1.0 - k0) * (o.x - pivot.x),
                           (1.0 - k1) * (o.y - pivot.y)};
  const double dx = c * back.x + s * back.y;
  const double dy = -s * back.x + c * back.y;
  const double pt = std::max(1e-3, cx.h.from[" point"]);
  const math::mat3 invAbove =
      inverse(doc_above(cx.d, cx.h.layer, cx.now).upperLeft());
  const math::double3 move =
      invAbove * (cx.axes.camWays * math::double3{dx / pt, -dy / pt, 0.0});
  double posX = cx.was_base("x") + move.x;
  double posY = cx.was_base("y") + move.y;
  double posZ = cx.axes.moveZ ? cx.was_base("z") + move.z : 0.0;
  ok = ok && cx.tries("x", posX) && cx.tries("y", posY) &&
       (!cx.axes.moveZ || cx.tries("z", posZ));
  // Refine scale/position against doc_frame for nonlinear perspective/parent
  // AABBs.
  const bool hasParent = doc_number(cx.d, cx.h.layer, "parent", 0, 0) != 0.0;
  if (ok && (uniform3d || hasParent) && cx.d.stage && cx.d.stage->camera &&
      (on0 || on1) && std::fabs(k0) > 1e-4 && std::fabs(k1) > 1e-4) {
    refine_side_scale_frame(cx, mx, my, w, hi, c, s, o, on0, on1,
                            cx.even || uniform3d, invAbove, kApplied0,
                            kApplied1, posX, posY, posZ);
  }
  return ok;
}

bool carry_side(CarryCtx& cx, double a, double b) {
  if (!cx.h.from.count(" grip x")) {
    cx.d.error = "the hand has not said where it took hold (grip)";
    return false;
  }
  const double turned = cx.h.from[" turned"] * (double)TAU / 360.0;
  const double c = std::cos(-turned);
  const double s = std::sin(-turned);
  const auto own = [&](double x, double y) {
    return math::double2{c * x - s * y, s * x + c * y};
  };
  const double mx = cx.h.from[" middle x"];
  const double my = cx.h.from[" middle y"];
  const double w = cx.h.from[" wide"];
  const double hi = cx.h.from[" high"];
  const math::double2 grip =
      own(cx.h.from[" grip x"] - mx, cx.h.from[" grip y"] - my);
  const math::double2 o{
      std::fabs(grip.x) > w / 4.0 ? -std::copysign(w / 2.0, grip.x) : 0.0,
      std::fabs(grip.y) > hi / 4.0 ? -std::copysign(hi / 2.0, grip.y) : 0.0};
  const math::double2 pivot =
      own(cx.h.from[" pivot x"] - mx, cx.h.from[" pivot y"] - my);
  const math::double2 g = grip - o;
  const math::double2 n =
      own(cx.h.from[" grip x"] + a - mx, cx.h.from[" grip y"] + b - my) - o;
  bool on0 = o.x != 0.0 && std::fabs(g.x) >= 2.0;
  bool on1 = o.y != 0.0 && std::fabs(g.y) >= 2.0;
  double k0 = on0 ? n.x / g.x : 1.0;
  double k1 = on1 ? n.y / g.y : 1.0;
  const bool uniform3d =
      cx.h.from.count(" uniform3d") && cx.h.from[" uniform3d"] > 0.5;
  if (cx.even || uniform3d)
    unify_scale_axes(k0, k1, on0, on1, g.x, g.y, n.x, n.y);
  double kApplied0 = k0;
  double kApplied1 = k1;
  bool ok = true;
  if (!cx.leadHasAncestor) {
    ok = carry_side_lead(cx, mx, my, w, hi, c, s, o, pivot, on0, on1, uniform3d,
                         k0, k1, kApplied0, kApplied1);
  }
  if (ok)
    apply_side_scale_peers(cx, on0, on1, uniform3d, kApplied0, kApplied1);
  return ok;
}

bool carry_point(CarryCtx& cx, double a, double b) {
  if (!cx.h.from.count(" grip x")) {
    cx.d.error = "the hand has not said where it took hold (grip)";
    return false;
  }
  if (!cx.h.said.count(" path")) {
    int nearest = -1;
    double near = 12.0;
    for (const bool handles : {false, true}) {
      std::vector<double> xy(2048);
      int n = doc_points(cx.d, cx.h.layer, cx.now, xy.data(),
                         (int)(xy.size() / 2), handles);
      if (n > (int)(xy.size() / 2)) {
        xy.resize((size_t)n * 2);
        n = doc_points(cx.d, cx.h.layer, cx.now, xy.data(), n, handles);
      }
      for (int i = 0; i < n; ++i) {
        const double far = std::hypot(xy[2 * i] - cx.h.from[" grip x"],
                                      xy[2 * i + 1] - cx.h.from[" grip y"]);
        if (far < near - 0.5) {
          near = far;
          nearest = i;
          cx.h.from[" handle"] = handles;
        }
      }
    }
    if (nearest < 0) {
      cx.d.error = "no point of its path where the hand took hold";
      return false;
    }
    cx.h.from[" point"] = nearest;
    cx.h.said[" path"] = doc_word(cx.d, cx.h.layer, "path");
  }
  const DocPlane plane(cx.d, cx.h.layer, cx.now);
  const math::double2 from =
      plane.own(cx.h.from[" grip x"], cx.h.from[" grip y"]);
  const math::double2 to =
      plane.own(cx.h.from[" grip x"] + a, cx.h.from[" grip y"] + b);
  std::string moved;
  const float falloff =
      (float)doc_number(cx.d, cx.h.layer, "path_falloff", cx.now, 0.35);
  const bool didMove =
      plane.seen &&
      (cx.h.from[" handle"] != 0.0
           ? sk_svg_move_handle(cx.h.said[" path"].c_str(),
                                (int)cx.h.from[" point"], (float)(to.x - from.x),
                                (float)(to.y - from.y), moved)
           : sk_svg_move(cx.h.said[" path"].c_str(), (int)cx.h.from[" point"],
                         (float)(to.x - from.x), (float)(to.y - from.y), moved,
                         falloff));
  if (!didMove) {
    cx.d.error = "its point could not be moved";
    return false;
  }
  cx.h.said["path"] = moved;
  const auto shown = cx.d.on_stage.shown.find(cx.h.layer);
  Canvas2D* drawn = cx.d.stage && shown != cx.d.on_stage.shown.end()
                        ? shown->second.drawn
                        : nullptr;
  const bool inPlaceOk =
      cx.d.stage && drawn &&
      (drawn->cut ||
       (drawn->vector && drawn->fx.ramp.size() <= 1 &&
        drawn->fx.edgeRamp.size() <= 1 && drawn->fx.media.empty())) &&
      canvas_update_plain_svg(*cx.d.stage, drawn, moved.c_str());
  if (!inPlaceOk) {
    cx.matched = true;
    return doc_match(cx.d);
  }
  return true;
}

bool carry_cam_pan(CarryCtx& cx, double a, double b) {
  if (!cx.d.stage || !cx.d.stage->camera) {
    cx.d.error = "no stage camera";
    return false;
  }
  if (!cx.h.from.count(" point")) {
    cx.h.from[" point"] = doc_point(cx.d, cx.h.layer, cx.now);
    const math::double3 mp = doc_motion_path_offset(cx.d, cx.h.layer, cx.now);
    const auto keyedAxis = [&](const char* name) {
      return cx.d.keying.on || doc_keys_of(cx.d, cx.h.layer, name).at.size() > 1;
    };
    cx.h.from[" mp_x"] = keyedAxis("x") ? mp.x : 0.0;
    cx.h.from[" mp_y"] = keyedAxis("y") ? mp.y : 0.0;
    cx.h.from[" mp_z"] = keyedAxis("z") ? mp.z : 0.0;
  }
  const double pt = std::max(1e-3, cx.h.from[" point"]);
  const DocCameraFrame frame = doc_camera_frame_world(
      cx.d, cx.h.layer, cx.now, (int)cx.d.stage->w, (int)cx.d.stage->h);
  const math::double3 worldDelta =
      frame.round.upperLeft() * math::double3{-a / pt, b / pt, 0.0};
  const math::mat3 above = doc_above(cx.d, cx.h.layer, cx.now).upperLeft();
  const double det = dot(above[0], cross(above[1], above[2]));
  const math::double3 delta =
      std::fabs(det) > 1e-9 ? (inverse(above) * worldDelta) : worldDelta;
  return cx.tries("x", cx.was_base("x") + cx.h.from[" mp_x"] + delta.x) &&
         cx.tries("y", cx.was_base("y") + cx.h.from[" mp_y"] + delta.y) &&
         cx.tries("z", cx.was_base("z") + cx.h.from[" mp_z"] + delta.z);
}

bool carry_cam_frame_roll(CarryCtx& cx, bool isFrame, double a, double b) {
  const Stage* stp = cx.d.stage;
  if (!stp || !stp->camera || stp->w == 0 || stp->h == 0) {
    cx.d.error = "no stage camera";
    return false;
  }
  const Stage& st = *stp;
  if (!cx.h.from.count(" cf_nx")) {
    const DocCameraFrame f0 =
        doc_camera_frame_world(cx.d, cx.h.layer, cx.now, (int)st.w, (int)st.h);
    const math::double3 normal =
        normalize((f0.round * math::double4{0, 0, 1, 0}).xyz);
    const double hw = std::max(1e-5, length(f0.rightVec));
    const double hh = std::max(1e-5, length(f0.upVec));
    store_vec3(cx.h.from, " cf_c", f0.frameCenter);
    store_vec3(cx.h.from, " cf_n", normal);
    store_vec3(cx.h.from, " cf_r", f0.rightVec / hw);
    store_vec3(cx.h.from, " cf_u", f0.upVec / hh);
    cx.h.from[" cf_hw"] = hw;
    cx.h.from[" cf_hh"] = hh;
    (void)cx.was_base("distance");
    (void)cx.was_base("rotate");
  }
  const math::double3 center = load_vec3(cx.h.from, " cf_c");
  const math::double3 normal = load_vec3(cx.h.from, " cf_n");
  const math::double3 rAxis = load_vec3(cx.h.from, " cf_r");
  const math::double3 uAxis = load_vec3(cx.h.from, " cf_u");
  const double hw = cx.h.from[" cf_hw"];
  const double hh = cx.h.from[" cf_hh"];
  // Use ndcZ=0 (not +1) because Filament's infinite far plane has w=0 at +1.
  const double ndcX = (2.0 * a / double(st.w)) - 1.0;
  const double ndcY = 1.0 - (2.0 * b / double(st.h));
  const math::mat4 P = st.desk.active ? st.desk.was : stage_cam_proj(st.camera);
  const math::mat4 invVP = inverse(P * stage_cam_view(st.camera));
  const math::double4 pNear = invVP * math::double4{ndcX, ndcY, -1.0, 1.0};
  const math::double4 pFar = invVP * math::double4{ndcX, ndcY, 0.0, 1.0};
  if (std::fabs(pNear.w) <= 1e-9 || std::fabs(pFar.w) <= 1e-9) return true;
  const math::double3 o = pNear.xyz / pNear.w;
  const math::double3 dir = (pFar.xyz / pFar.w) - o;
  const double denom = dot(dir, normal);
  if (std::fabs(denom) <= 1e-6) return true;
  const math::double3 rel = o + dir * (dot(center - o, normal) / denom) - center;
  const double lx = dot(rel, rAxis);
  const double ly = dot(rel, uAxis);
  if (isFrame) {
    const double rNow = std::hypot(lx / hw, ly / hh);
    if (!cx.h.from.count(" cf_r0")) cx.h.from[" cf_r0"] = std::max(0.15, rNow);
    const double ratio =
        std::clamp(rNow / std::max(0.15, cx.h.from[" cf_r0"]), 0.05, 50.0);
    return cx.tries("distance",
                    std::clamp(cx.was_base("distance") * ratio, 0.05, 100.0));
  }
  const double ang = std::atan2(ly, lx);
  if (!cx.h.from.count(" cf_last")) {
    cx.h.from[" cf_last"] = ang;
    cx.h.from[" cf_acc"] = 0.0;
  }
  const double last = cx.h.from[" cf_last"];
  const double acc =
      cx.h.from[" cf_acc"] +
      std::atan2(std::sin(ang - last), std::cos(ang - last));
  cx.h.from[" cf_last"] = ang;
  cx.h.from[" cf_acc"] = acc;
  const double rawTo = cx.was_base("rotate") + acc * 360.0 / (double)TAU;
  return cx.tries("rotate", cx.even ? std::round(rawTo / 15.0) * 15.0 : rawTo);
}

bool carry_timeline_bar(CarryCtx& cx, const char* by, double a, double b) {
  if (!strcmp(by, "bar")) {
    cx.h.from[" bar"] = 1.0;
    if (cx.h.bar_from_start.empty()) {
      cx.h.bar_from_start[cx.h.layer] = cx.was("start");
      record_bar_children(cx.d, cx.h.layer, cx.h.bar_from_start);
    }
    double min_start = 1e18;
    for (const auto& [id, s0] : cx.h.bar_from_start)
      min_start = std::min(min_start, s0);
    cx.h.bar_shift = min_start < 1e17 ? std::max(-min_start, a) : a;
    if (const auto lead = cx.h.bar_from_start.find(cx.h.layer);
        lead != cx.h.bar_from_start.end())
      return cx.tries("start", std::max(0.0, lead->second + cx.h.bar_shift));
    return true;
  }
  if (!strcmp(by, "head")) {
    const double start = cx.was("start");
    const double base_end =
        start + std::max(core::kMinLayerDuration, cx.was("duration"));
    const double to = std::clamp(
        start + a, 0.0, std::max(0.0, base_end - core::kMinLayerDuration));
    bool ok = cx.tries("start", to) &&
              cx.tries("duration",
                       std::max(core::kMinLayerDuration, base_end - to));
    if (const double on = doc_own_clock(cx.d, cx.h.layer, to - start);
        ok && on != 0.0)
      ok = cx.tries("begin", std::max(0.0, cx.was("begin") + on));
    return ok;
  }
  if (!strcmp(by, "tail")) {
    const double lasts = std::max(core::kMinLayerDuration, cx.was("duration"));
    const double nextLasts = std::max(core::kMinLayerDuration, lasts + a);
    bool ok = cx.tries("duration", nextLasts);
    if (const double tailOn =
            doc_own_clock_tail(cx.d, cx.h.layer, lasts - nextLasts);
        ok && (tailOn != 0.0 || cx.h.from.count("begin")))
      ok = cx.tries("begin", std::max(0.0, cx.was("begin") + tailOn));
    return ok;
  }
  cx.h.bar_spans.clear();
  const double start0 = cx.was("start");
  const double lasts0 = std::max(core::kMinLayerDuration, cx.was("duration"));
  const double nextStart = std::max(0.0, a);
  const double nextDur = std::max(core::kMinLayerDuration, b);
  bool ok = cx.tries("start", nextStart) && cx.tries("duration", nextDur);
  const double cutTail = (start0 + lasts0) - (nextStart + nextDur);
  if (const double on = doc_own_clock(cx.d, cx.h.layer, nextStart - start0) +
                        doc_own_clock_tail(cx.d, cx.h.layer, cutTail);
      ok && (on != 0.0 || cx.h.from.count("begin")))
    ok = cx.tries("begin", std::max(0.0, cx.was("begin") + on));
  return ok;
}

bool carry_property(CarryCtx& cx, const char* by, double a) {
  // Subtract macro/signal offsets so dragging edits Base(t) directly.
  const double beforeBase = cx.was_base(by);
  const double nextVal = doc_signal_own(
      cx.d, cx.h.layer, by, cx.now, doc_macro_own(cx.d, cx.h.layer, by, cx.now, a));
  const bool inherited = is_inherited_prop(by);
  const bool skipLead = inherited && cx.leadHasAncestor;
  bool ok = skipLead ? true : cx.tries(by, nextVal);
  const auto needsStrokeToggle = [&](int lid, double prev, double next) {
    const auto it = cx.d.on_stage.shown.find(lid);
    return doc_prop_base(by) == "stroke_width" &&
           ((prev > 0.0) != (next > 0.0)) && it != cx.d.on_stage.shown.end() &&
           it->second.drawn && it->second.drawn->cut;
  };
  bool needsMatch = ok && !skipLead && cx.d.stage &&
                    (doc_needs_match_for(cx.d, cx.h.layer, by) ||
                     needsStrokeToggle(cx.h.layer, beforeBase, nextVal));
  if (ok && !cx.h.peers.empty()) {
    const double delta = nextVal - beforeBase;
    for (auto& p : cx.h.peers) {
      if (inherited && peer_has_held_ancestor(cx.d, cx.h, p.layer)) continue;
      const double pBefore = cx.peer_was_base(p, by);
      const double pNext = pBefore + delta;
      if (cx.peer_tries(p, by, pNext) && cx.d.stage && !needsMatch &&
          (doc_needs_match_for(cx.d, p.layer, by) ||
           needsStrokeToggle(p.layer, pBefore, pNext)))
        needsMatch = true;
    }
  }
  if (needsMatch) {
    cx.matched = true;
    ok = doc_match(cx.d);
  }
  return ok;
}

}  // namespace

bool doc_carry(Doc& d, const char* by, double a, double b) {
  DocHeld& h = d.held;
  const bool even = !strncmp(by, "even_", 5);
  if (even) by += 5;
  if (h.layer < 0) return d.error = "nothing is held", false;
  const double now = d.stage ? d.stage->now : 0.0;
  CarryCtx cx{
      d,
      h,
      now,
      layer_drag_axes(d, h.layer),
      even,
      !h.peers.empty() && peer_has_held_ancestor(d, h, h.layer),
      false,
  };
  bool ok = true;
  if (!strcmp(by, "place"))
    ok = carry_place(cx, a, b);
  else if (!strcmp(by, "grip"))
    ok = carry_grip(cx, a, b);
  else if (!strcmp(by, "scale"))
    ok = carry_scale(cx, a, b);
  else if (!strcmp(by, "turn"))
    ok = carry_turn(cx, a, b);
  else if (!strcmp(by, "pivot"))
    ok = carry_pivot(cx, a, b);
  else if (!strcmp(by, "side"))
    ok = carry_side(cx, a, b);
  else if (!strcmp(by, "point"))
    ok = carry_point(cx, a, b);
  else if (!strcmp(by, "cam_pan"))
    ok = carry_cam_pan(cx, a, b);
  else if (!strcmp(by, "cam_frame") || !strcmp(by, "cam_roll"))
    ok = carry_cam_frame_roll(cx, !strcmp(by, "cam_frame"), a, b);
  else if (!strcmp(by, "bar") || !strcmp(by, "head") || !strcmp(by, "tail") ||
           !strcmp(by, "span"))
    ok = carry_timeline_bar(cx, by, a, b);
  else
    ok = carry_property(cx, by, a);
  if (d.stage && !cx.matched) eval_or_defer(d, now);
  return ok;
}

bool doc_carry_word(Doc& d, const char* name, const char* word) {
  DocHeld& h = d.held;
  if (h.layer < 0) return d.error = "nothing is held", false;
  if (!name || !*name) return d.error = "missing property name", false;
  const char* safe = word ? word : "";
  if (!doc_knows(d, h.layer, name, nullptr, safe)) return false;
  const bool isFill = !strcmp(name, "fill"), isStroke = !strcmp(name, "stroke");
  const auto applyWord = [&](int lid, std::map<std::string, std::string>& said) {
    said[name] = safe;
    if (isFill && !doc_word(d, lid, "fill_media").empty()) said["fill_media"] = "";
  };
  applyWord(h.layer, h.said);
  for (auto& p : h.peers)
    if (doc_knows(d, p.layer, name, nullptr, safe)) applyWord(p.layer, p.said);
  if (d.stage) {
    float rgba[4];
    const bool isHex6 =
        (isFill || isStroke) && parse_hex_rgba(safe, rgba, /*allow_alpha=*/false);
    const filament::math::float3 colour =
        isHex6 ? filament::math::float3{rgba[0], rgba[1], rgba[2]}
               : filament::math::float3{0.f};
    const auto needsMatchFor = [&](int lid) {
      if (isHex6) {
        const auto it = d.on_stage.shown.find(lid);
        if (it != d.on_stage.shown.end() && it->second.drawn &&
            flat_recolor(it->second.drawn, isStroke, colour))
          return false;
      }
      return doc_needs_match_for(d, lid, name);
    };
    bool needsMatch = needsMatchFor(h.layer);
    for (const auto& p : h.peers)
      if (p.said.count(name) && needsMatchFor(p.layer)) needsMatch = true;
    if (needsMatch)
      doc_match(d);
    else
      eval_or_defer(d, d.stage->now);
  }
  return true;
}

bool doc_carry_effect(Doc& d, const char* file) {
  DocHeld& h = d.held;
  if (h.layer < 0) return d.error = "nothing is held", false;
  if (doc_word(d, h.layer, "kind") == "camera" &&
      std::filesystem::path(file).extension() != ".am")
    return d.error = "a camera takes motions only (it has no picture of its own)",
           false;
  // Leading space marks drag-internal keys excluded from document commits.
  h.said[" effect"] = file;
  return doc_match(d), true;
}

bool doc_pivot(Doc& d, int layer, double ax, double ay) {
  if (!doc_knows(d, layer)) return d.error = "no such layer", false;
  doc_act(d);
  const double now = d.stage ? d.stage->now : 0.0;
  float2 half{0.5f};
  doc_anchor_half(d, layer, &half);
  const auto lit = [&](const char* k, double def) {
    return doc_literal(d, layer, k, now, def);
  };
  const auto rot = [&](const char* nm, math::double3 axis) {
    return math::mat4::rotation(lit(nm, 0.0) * (double)TAU / 360.0, axis);
  };
  const double sx = lit("scale_x", 1.0), sy = lit("scale_y", 1.0),
               sz = lit("size", 1.0);
  const math::mat4 L = rot("rotate", {0, 0, 1}) * rot("rotate_y", {0, 1, 0}) *
                       rot("rotate_x", {1, 0, 0}) *
                       math::mat4::scaling(math::double3{sz * sx, sz * sy, sz});
  const math::double3 dp =
      L.upperLeft() * math::double3{(ax - lit("anchor_x", 0.0)) * half.x,
                                    (ay - lit("anchor_y", 0.0)) * half.y, 0.0};
  const double x0 = lit("x", 0.0), y0 = lit("y", 0.0), z0 = lit("z", 0.0);
  const bool ok =
      doc_set(d, layer, "anchor_x", ax) && doc_set(d, layer, "anchor_y", ay) &&
      doc_set(d, layer, "x", x0 + dp.x) && doc_set(d, layer, "y", y0 + dp.y) &&
      (std::fabs(dp.z) <= 1e-9 || doc_set(d, layer, "z", z0 + dp.z));
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

}  // namespace motolii
