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

bool doc_carry(Doc& d, const char* by, double a, double b) {
  DocHeld& h = d.held;
  const bool even = !strncmp(by, "even_", 5);
  if (even) by += 5;
  if (h.layer < 0) return d.error = "nothing is held", false;
  const double now = d.stage ? d.stage->now : 0.0;
  const auto shown = d.on_stage.shown.find(h.layer);
  const DragAxes axes = layer_drag_axes(d, h.layer);
  const auto was = [&](const char* n) { return held_was(d, h.layer, h.from, now, n); };
  const auto was_base = [&](const char* n) {
    return held_was_base(d, h.layer, h.from, now, n);
  };
  const auto tries = [&](const char* n, double v) {
    return held_tries(d, h.layer, h.tried, n, v);
  };
  const auto peer_was = [&](DocHeld::Peer& p, const char* n) {
    return held_was(d, p.layer, p.from, now, n);
  };
  const auto peer_was_base = [&](DocHeld::Peer& p, const char* n) {
    return held_was_base(d, p.layer, p.from, now, n);
  };
  const auto peer_tries = [&](DocHeld::Peer& p, const char* n, double v) {
    return held_tries(d, p.layer, p.tried, n, v);
  };
  const bool leadHasAncestor =
      !h.peers.empty() && peer_has_held_ancestor(d, h, h.layer);
  bool ok = true, matched = false;

  if (!strcmp(by, "place")) {
    const auto place_one = [&](int lid, std::map<std::string, double>& from,
                               std::map<std::string, double>& tried,
                               const DragAxes& ax, bool apply, bool shortCircuit) {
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
      const double x = held_was_base(d, lid, from, now, "x") + from[" mp_x"],
                   y = held_was_base(d, lid, from, now, "y") + from[" mp_y"],
                   z = ax.moveZ ? held_was_base(d, lid, from, now, "z") + from[" mp_z"] : 0.0,
                   pt = std::max(1e-3, from[" point"]);
      const math::double3 delta =
          inverse(doc_above(d, lid, now).upperLeft()) *
          (ax.camWays * math::double3{a / pt, -b / pt, 0.0});
      if (!apply) return true;
      const bool ox = held_tries(d, lid, tried, "x", x + delta.x);
      const bool oy = (!shortCircuit || ox) && held_tries(d, lid, tried, "y", y + delta.y);
      const bool oz = !ax.moveZ || ((!shortCircuit || (ox && oy)) &&
                                    held_tries(d, lid, tried, "z", z + delta.z));
      return ox && oy && oz;
    };
    ok = place_one(h.layer, h.from, h.tried, axes, !leadHasAncestor, true);
    if (ok)
      for (auto& p : h.peers)
        if (!peer_has_held_ancestor(d, h, p.layer))
          place_one(p.layer, p.from, p.tried, layer_drag_axes(d, p.layer), true, false);
  } else if (!strcmp(by, "grip")) {
    double frame[8];
    if (!doc_frame(d, h.layer, now, frame))
      return d.error = "it has no frame on the picture", false;
    h.from[" grip x"] = a, h.from[" grip y"] = b, h.from[" pivot x"] = frame[5],
    h.from[" pivot y"] = frame[6], h.from[" turned"] = frame[4];
    h.from[" middle x"] = frame[0], h.from[" middle y"] = frame[1],
    h.from[" wide"] = frame[2], h.from[" high"] = frame[3];
    h.from[" point"] = doc_point(d, h.layer, now);
    // 3D/tilted screen bounds do not match local X/Y; scale uniformly across X/Y/Z.
    const bool uniform3d =
        (shown != d.on_stage.shown.end() &&
         (shown->second.solid != nullptr || shown->second.shape != nullptr)) ||
        doc_word(d, h.layer, "kind") == "solid" ||
        doc_number(d, h.layer, "rotate_x", now, 0) != 0.0 ||
        doc_number(d, h.layer, "rotate_y", now, 0) != 0.0;
    h.from[" uniform3d"] = uniform3d ? 1.0 : 0.0;
    for (const char* k : {"scale_x", "scale_y", "rotate", "rotate_x",
                          "rotate_y", "anchor_x", "anchor_y", "x", "y"})
      was(k);
    if (doc_knows(d, h.layer, "scale_z")) was("scale_z");
    if (doc_knows(d, h.layer, "anchor_z")) was("anchor_z");
    if (axes.moveZ) was("z");
  } else if (!strcmp(by, "scale") || !strcmp(by, "turn") || !strcmp(by, "pivot")) {
    if (!h.from.count(" grip x"))
      return d.error = "the hand has not said where it took hold (grip)", false;
    const double px = h.from[" pivot x"], py = h.from[" pivot y"],
                 gx = h.from[" grip x"] - px, gy = h.from[" grip y"] - py,
                 hx = gx + a, hy = gy + b;
    const double turned = h.from[" turned"] * (double)TAU / 360.0,
                 c = std::cos(-turned), s = std::sin(-turned);
    if (!strcmp(by, "scale")) {
      const double g0 = c * gx - s * gy, g1 = s * gx + c * gy,
                   n0 = c * hx - s * hy, n1 = s * hx + c * hy;
      bool on0 = std::fabs(g0) >= 2.0, on1 = std::fabs(g1) >= 2.0;
      double k0 = on0 ? n0 / g0 : 1.0, k1 = on1 ? n1 / g1 : 1.0;
      const bool uniform3d = h.from.count(" uniform3d") && h.from[" uniform3d"] > 0.5;
      if (even || uniform3d) unify_scale_axes(k0, k1, on0, on1, g0, g1, n0, n1);
      if (!leadHasAncestor) {
        ok = tries("scale_x", on0 ? was_base("scale_x") * k0 : was_base("scale_x")) &&
             tries("scale_y", on1 ? was_base("scale_y") * k1 : was_base("scale_y"));
        if (ok && doc_knows(d, h.layer, "scale_z") && was_base("scale_z") != 0.0 &&
            (uniform3d || h.tried.count("scale_z")))
          ok = tries("scale_z",
                     uniform3d && (on0 || on1) ? was_base("scale_z") * k0
                                               : was_base("scale_z"));
        // Reset position if switching from "side" to "scale" (Alt) mid-drag.
        for (const char* ax : {"x", "y", "z"})
          if (ok && h.tried.count(ax)) ok = tries(ax, was_base(ax));
      }
      if (ok) {
        for (auto& p : h.peers) {
          if (peer_has_held_ancestor(d, h, p.layer)) continue;
          if (on0) peer_tries(p, "scale_x", peer_was_base(p, "scale_x") * k0);
          if (on1) peer_tries(p, "scale_y", peer_was_base(p, "scale_y") * k1);
          if (doc_knows(d, p.layer, "scale_z") &&
              (uniform3d || p.tried.count("scale_z")))
            peer_tries(p, "scale_z",
                       uniform3d && (on0 || on1) ? peer_was_base(p, "scale_z") * k0
                                                 : peer_was_base(p, "scale_z"));
          for (const char* ax : {"x", "y", "z"})
            if (p.tried.count(ax)) peer_tries(p, ax, peer_was_base(p, ax));
        }
      }
    } else if (!strcmp(by, "turn")) {
      const double sweep = std::atan2(hy, hx) - std::atan2(gy, gx),
                   rawTo = was_base("rotate") - sweep * 360.0 / (double)TAU,
                   to = even ? std::round(rawTo / 15.0) * 15.0 : rawTo;
      if (!leadHasAncestor) ok = tries("rotate", to);
      if (ok) {
        const double delta = to - was_base("rotate");
        for (auto& p : h.peers)
          if (!peer_has_held_ancestor(d, h, p.layer))
            peer_tries(p, "rotate", peer_was_base(p, "rotate") + delta);
      }
    } else {
      float2 half{0.5f};
      float deep = 0.f;
      doc_anchor_half(d, h.layer, &half, &deep);
      const double pt = std::max(1e-3, h.from[" point"]),
                   size = was("size") == 0.0 ? 1.0 : doc_number(d, h.layer, "size", now, 1);
      const math::double3 move =
          inverse(doc_above(d, h.layer, now).upperLeft()) *
          (axes.camWays * math::double3{a / pt, -b / pt, 0.0});
      const auto rad = [](double deg) { return deg * (double)TAU / 360.0; };
      const math::mat3 rot =
          (math::mat4::rotation(rad(was("rotate")), math::double3{0, 0, 1}) *
           math::mat4::rotation(rad(was("rotate_y")), math::double3{0, 1, 0}) *
           math::mat4::rotation(rad(was("rotate_x")), math::double3{1, 0, 0}))
              .upperLeft();
      const math::double3 local = transpose(rot) * move;
      const auto nz = [](double v) { return v == 0.0 ? 1.0 : v; };
      const double fx = size * nz(was("scale_x")) * std::max(half.x, 1e-6f),
                   fy = size * nz(was("scale_y")) * std::max(half.y, 1e-6f);
      const bool useZ = deep > 1e-6f && doc_knows(d, h.layer, "anchor_z");
      const double sz = doc_knows(d, h.layer, "scale_z") ? was("scale_z") : 1.0;
      const double fz = useZ ? size * nz(sz) * deep : 1.0;
      const double dax = local.x / fx, day = local.y / fy,
                   daz = useZ ? local.z / fz : 0.0;
      ok = tries("anchor_x", was("anchor_x") + dax) &&
           tries("anchor_y", was("anchor_y") + day) &&
           (!useZ || tries("anchor_z", was("anchor_z") + daz));
      const math::double3 shift = rot * math::double3{dax * fx, day * fy, useZ ? daz * fz : 0.0};
      ok = ok && tries("x", was("x") + shift.x) && tries("y", was("y") + shift.y) &&
           (!(!axes.is2d && (axes.moveZ || std::fabs(shift.z) > 1e-9)) ||
            tries("z", was("z") + shift.z));
    }
  } else if (!strcmp(by, "side")) {
    if (!h.from.count(" grip x"))
      return d.error = "the hand has not said where it took hold (grip)", false;
    const double turned = h.from[" turned"] * (double)TAU / 360.0,
                 c = std::cos(-turned), s = std::sin(-turned);
    const auto own = [&](double x, double y) {
      return math::double2{c * x - s * y, s * x + c * y};
    };
    const double mx = h.from[" middle x"], my = h.from[" middle y"],
                 w = h.from[" wide"], hi = h.from[" high"];
    const math::double2 grip = own(h.from[" grip x"] - mx, h.from[" grip y"] - my);
    const math::double2 o{
        std::fabs(grip.x) > w / 4.0 ? -std::copysign(w / 2.0, grip.x) : 0.0,
        std::fabs(grip.y) > hi / 4.0 ? -std::copysign(hi / 2.0, grip.y) : 0.0};
    const math::double2 pivot = own(h.from[" pivot x"] - mx, h.from[" pivot y"] - my),
                        g = grip - o,
                        n = own(h.from[" grip x"] + a - mx,
                                h.from[" grip y"] + b - my) - o;
    bool on0 = o.x != 0.0 && std::fabs(g.x) >= 2.0,
         on1 = o.y != 0.0 && std::fabs(g.y) >= 2.0;
    double k0 = on0 ? n.x / g.x : 1.0, k1 = on1 ? n.y / g.y : 1.0;
    const bool uniform3d = h.from.count(" uniform3d") && h.from[" uniform3d"] > 0.5;
    if (even || uniform3d) unify_scale_axes(k0, k1, on0, on1, g.x, g.y, n.x, n.y);
    double kApplied0 = k0, kApplied1 = k1;
    if (!leadHasAncestor) {
      ok = tries("scale_x", on0 ? was_base("scale_x") * k0 : was_base("scale_x")) &&
           tries("scale_y", on1 ? was_base("scale_y") * k1 : was_base("scale_y"));
      if (ok && doc_knows(d, h.layer, "scale_z") && was_base("scale_z") != 0.0 &&
          (uniform3d || h.tried.count("scale_z")))
        ok = tries("scale_z",
                   uniform3d && (on0 || on1) ? was_base("scale_z") * k0
                                             : was_base("scale_z"));
      const math::double2 back{(1.0 - k0) * (o.x - pivot.x),
                               (1.0 - k1) * (o.y - pivot.y)};
      const double dx = c * back.x + s * back.y, dy = -s * back.x + c * back.y,
                   pt = std::max(1e-3, h.from[" point"]);
      const math::mat3 invAbove = inverse(doc_above(d, h.layer, now).upperLeft());
      const math::double3 move =
          invAbove * (axes.camWays * math::double3{dx / pt, -dy / pt, 0.0});
      double posX = was_base("x") + move.x, posY = was_base("y") + move.y,
             posZ = axes.moveZ ? was_base("z") + move.z : 0.0;
      ok = ok && tries("x", posX) && tries("y", posY) &&
           (!axes.moveZ || tries("z", posZ));
      // Refine scale/position against doc_frame for nonlinear perspective/parent AABBs.
      const bool hasParent = doc_number(d, h.layer, "parent", 0, 0) != 0.0;
      if (ok && (uniform3d || hasParent) && d.stage && d.stage->camera &&
          (on0 || on1) && std::fabs(k0) > 1e-4 && std::fabs(k1) > 1e-4) {
        const math::double2 targetO{mx + c * o.x + s * o.y, my - s * o.x + c * o.y};
        const double targetW = on0 ? std::fabs(k0) * w : w,
                     targetH = on1 ? std::fabs(k1) * hi : hi;
        const auto span_of = [&](double sw, double sh) {
          return (on0 && on1) ? std::hypot(sw, sh) : (on0 ? sw : sh);
        };
        const double targetSpan = std::fabs(k0) * span_of(w, hi);
        const bool lockUniform = even || uniform3d;
        const double oxSign = o.x == 0.0 ? 0.0 : (o.x > 0.0 ? 1.0 : -1.0) * (k0 < 0.0 ? -1.0 : 1.0);
        const double oySign = o.y == 0.0 ? 0.0 : (o.y > 0.0 ? 1.0 : -1.0) * (k1 < 0.0 ? -1.0 : 1.0);
        const auto corner_of = [&](const double f[8]) -> math::double2 {
          const double ct = std::cos(f[4] * (double)TAU / 360.0),
                       st = std::sin(f[4] * (double)TAU / 360.0);
          const double ox = oxSign * 0.5 * f[2], oy = oySign * 0.5 * f[3];
          return {f[0] + ct * ox - st * oy, f[1] + st * ox + ct * oy};
        };
        double kCur0 = k0, kCur1 = k1;
        for (int iter = 0; iter < 5; ++iter) {
          double cur[8];
          if (!doc_frame(d, h.layer, now, cur)) break;
          const math::double2 errO = targetO - corner_of(cur);
          const double sizeErr =
              lockUniform
                  ? std::fabs(targetSpan - span_of(cur[2], cur[3]))
                  : std::hypot(on0 ? (targetW - cur[2]) : 0.0,
                               on1 ? (targetH - cur[3]) : 0.0);
          if (std::hypot(errO.x, errO.y) < 0.05 && sizeErr < 0.05) break;
          if (sizeErr >= 0.05) {
            if (lockUniform) {
              const double curSpan = span_of(cur[2], cur[3]);
              if (curSpan > 1e-3 && targetSpan > 1e-3) {
                const double ratio = std::clamp(targetSpan / curSpan, 0.25, 4.0);
                kCur0 *= ratio, kCur1 *= ratio;
                if (on0) tries("scale_x", was("scale_x") * kCur0);
                if (on1) tries("scale_y", was("scale_y") * kCur1);
                if (doc_knows(d, h.layer, "scale_z") && was("scale_z") != 0.0)
                  tries("scale_z", was("scale_z") * kCur0);
              }
            } else {
              if (on0 && cur[2] > 1e-3 && targetW > 1e-3) {
                kCur0 *= std::clamp(targetW / cur[2], 0.25, 4.0);
                tries("scale_x", was("scale_x") * kCur0);
              }
              if (on1 && cur[3] > 1e-3 && targetH > 1e-3) {
                kCur1 *= std::clamp(targetH / cur[3], 0.25, 4.0);
                tries("scale_y", was("scale_y") * kCur1);
              }
            }
            if (!doc_frame(d, h.layer, now, cur)) break;
          }
          const math::double2 fixO = targetO - corner_of(cur);
          if (std::hypot(fixO.x, fixO.y) >= 0.05) {
            const double curPt = std::max(1e-3, doc_point(d, h.layer, now));
            const math::double3 fix =
                invAbove *
                (axes.camWays * math::double3{fixO.x / curPt, -fixO.y / curPt, 0.0});
            posX += fix.x, posY += fix.y;
            if (axes.moveZ) posZ += fix.z;
            tries("x", posX), tries("y", posY);
            if (axes.moveZ) tries("z", posZ);
          }
        }
        kApplied0 = kCur0, kApplied1 = kCur1;
      }
    }
    if (ok) {
      for (auto& p : h.peers) {
        if (peer_has_held_ancestor(d, h, p.layer)) continue;
        if (on0) peer_tries(p, "scale_x", peer_was(p, "scale_x") * kApplied0);
        if (on1) peer_tries(p, "scale_y", peer_was(p, "scale_y") * kApplied1);
        if (doc_knows(d, p.layer, "scale_z") && peer_was(p, "scale_z") != 0.0 &&
            (uniform3d || p.tried.count("scale_z")))
          peer_tries(p, "scale_z",
                     uniform3d && (on0 || on1) ? peer_was(p, "scale_z") * kApplied0
                                               : peer_was(p, "scale_z"));
      }
    }
  } else if (!strcmp(by, "point")) {
    if (!h.from.count(" grip x"))
      return d.error = "the hand has not said where it took hold (grip)", false;
    if (!h.said.count(" path")) {
      int nearest = -1;
      double near = 12.0;
      for (const bool handles : {false, true}) {
        std::vector<double> xy(2048);
        int n = doc_points(d, h.layer, now, xy.data(), (int)(xy.size() / 2), handles);
        if (n > (int)(xy.size() / 2)) {
          xy.resize((size_t)n * 2);
          n = doc_points(d, h.layer, now, xy.data(), n, handles);
        }
        for (int i = 0; i < n; ++i)
          if (const double far = std::hypot(xy[2 * i] - h.from[" grip x"],
                                            xy[2 * i + 1] - h.from[" grip y"]);
              far < near - 0.5)
            near = far, nearest = i, h.from[" handle"] = handles;
      }
      if (nearest < 0)
        return d.error = "no point of its path where the hand took hold", false;
      h.from[" point"] = nearest;
      h.said[" path"] = doc_word(d, h.layer, "path");
    }
    const DocPlane plane(d, h.layer, now);
    const math::double2 from = plane.own(h.from[" grip x"], h.from[" grip y"]),
                        to = plane.own(h.from[" grip x"] + a, h.from[" grip y"] + b);
    std::string moved;
    const float falloff = (float)doc_number(d, h.layer, "path_falloff", now, 0.35);
    const bool didMove =
        plane.seen &&
        (h.from[" handle"] != 0.0
             ? sk_svg_move_handle(h.said[" path"].c_str(), (int)h.from[" point"],
                                  (float)(to.x - from.x), (float)(to.y - from.y), moved)
             : sk_svg_move(h.said[" path"].c_str(), (int)h.from[" point"],
                           (float)(to.x - from.x), (float)(to.y - from.y), moved, falloff));
    if (!didMove) return d.error = "its point could not be moved", false;
    h.said["path"] = moved;
    // Update plain SVG in place during vertex drags to avoid GPU pipeline rebuilds.
    Canvas2D* drawn =
        d.stage && shown != d.on_stage.shown.end() ? shown->second.drawn : nullptr;
    const bool inPlaceOk =
        d.stage && drawn &&
        (drawn->cut ||
         (drawn->vector && drawn->fx.ramp.size() <= 1 &&
          drawn->fx.edgeRamp.size() <= 1 && drawn->fx.media.empty())) &&
        canvas_update_plain_svg(*d.stage, drawn, moved.c_str());
    if (!inPlaceOk) ok = doc_match(d), matched = true;
  } else if (!strcmp(by, "cam_pan")) {
    if (!d.stage || !d.stage->camera) return d.error = "no stage camera", false;
    if (!h.from.count(" point")) {
      h.from[" point"] = doc_point(d, h.layer, now);
      const math::double3 mp = doc_motion_path_offset(d, h.layer, now);
      const auto keyedAxis = [&](const char* name) {
        return d.keying.on || doc_keys_of(d, h.layer, name).at.size() > 1;
      };
      h.from[" mp_x"] = keyedAxis("x") ? mp.x : 0.0;
      h.from[" mp_y"] = keyedAxis("y") ? mp.y : 0.0;
      h.from[" mp_z"] = keyedAxis("z") ? mp.z : 0.0;
    }
    const double pt = std::max(1e-3, h.from[" point"]);
    const DocCameraFrame frame = doc_camera_frame_world(
        d, h.layer, now, (int)d.stage->w, (int)d.stage->h);
    const math::double3 worldDelta =
        frame.round.upperLeft() * math::double3{-a / pt, b / pt, 0.0};
    const math::mat3 above = doc_above(d, h.layer, now).upperLeft();
    const double det = dot(above[0], cross(above[1], above[2]));
    const math::double3 delta =
        std::fabs(det) > 1e-9 ? (inverse(above) * worldDelta) : worldDelta;
    ok = tries("x", was_base("x") + h.from[" mp_x"] + delta.x) &&
         tries("y", was_base("y") + h.from[" mp_y"] + delta.y) &&
         tries("z", was_base("z") + h.from[" mp_z"] + delta.z);
  } else if (!strcmp(by, "cam_frame") || !strcmp(by, "cam_roll")) {
    if (!d.stage || !d.stage->camera || d.stage->w == 0 || d.stage->h == 0)
      return d.error = "no stage camera", false;
    const Stage& st = *d.stage;
    if (!h.from.count(" cf_nx")) {
      const DocCameraFrame f0 =
          doc_camera_frame_world(d, h.layer, now, (int)st.w, (int)st.h);
      const math::double3 normal =
          normalize((f0.round * math::double4{0, 0, 1, 0}).xyz);
      const double hw = std::max(1e-5, length(f0.rightVec)),
                   hh = std::max(1e-5, length(f0.upVec));
      store_vec3(h.from, " cf_c", f0.frameCenter);
      store_vec3(h.from, " cf_n", normal);
      store_vec3(h.from, " cf_r", f0.rightVec / hw);
      store_vec3(h.from, " cf_u", f0.upVec / hh);
      h.from[" cf_hw"] = hw, h.from[" cf_hh"] = hh;
      (void)was_base("distance");
      (void)was_base("rotate");
    }
    const math::double3 center = load_vec3(h.from, " cf_c"),
                        normal = load_vec3(h.from, " cf_n"),
                        rAxis = load_vec3(h.from, " cf_r"),
                        uAxis = load_vec3(h.from, " cf_u");
    const double hw = h.from[" cf_hw"], hh = h.from[" cf_hh"];
    // Use ndcZ=0 (not +1) because Filament's infinite far plane has w=0 at +1.
    const double ndcX = (2.0 * a / double(st.w)) - 1.0,
                 ndcY = 1.0 - (2.0 * b / double(st.h));
    const math::mat4 P = st.desk.active ? st.desk.was : stage_cam_proj(st.camera);
    const math::mat4 invVP = inverse(P * stage_cam_view(st.camera));
    const math::double4 pNear = invVP * math::double4{ndcX, ndcY, -1.0, 1.0};
    const math::double4 pFar = invVP * math::double4{ndcX, ndcY, 0.0, 1.0};
    if (std::fabs(pNear.w) > 1e-9 && std::fabs(pFar.w) > 1e-9) {
      const math::double3 o = pNear.xyz / pNear.w, dir = (pFar.xyz / pFar.w) - o;
      if (const double denom = dot(dir, normal); std::fabs(denom) > 1e-6) {
        const math::double3 rel = o + dir * (dot(center - o, normal) / denom) - center;
        const double lx = dot(rel, rAxis), ly = dot(rel, uAxis);
        if (!strcmp(by, "cam_frame")) {
          const double rNow = std::hypot(lx / hw, ly / hh);
          if (!h.from.count(" cf_r0")) h.from[" cf_r0"] = std::max(0.15, rNow);
          const double ratio =
              std::clamp(rNow / std::max(0.15, h.from[" cf_r0"]), 0.05, 50.0);
          ok = tries("distance", std::clamp(was_base("distance") * ratio, 0.05, 100.0));
        } else {
          const double ang = std::atan2(ly, lx);
          if (!h.from.count(" cf_last")) h.from[" cf_last"] = ang, h.from[" cf_acc"] = 0.0;
          const double last = h.from[" cf_last"];
          const double acc = h.from[" cf_acc"] +
                             std::atan2(std::sin(ang - last), std::cos(ang - last));
          h.from[" cf_last"] = ang, h.from[" cf_acc"] = acc;
          const double rawTo = was_base("rotate") + acc * 360.0 / (double)TAU;
          ok = tries("rotate", even ? std::round(rawTo / 15.0) * 15.0 : rawTo);
        }
      }
    }
  } else if (!strcmp(by, "bar")) {
    h.from[" bar"] = 1.0;
    if (h.bar_from_start.empty()) {
      h.bar_from_start[h.layer] = was("start");
      record_bar_children(d, h.layer, h.bar_from_start);
    }
    double min_start = 1e18;
    for (const auto& [id, s0] : h.bar_from_start)
      min_start = std::min(min_start, s0);
    h.bar_shift = min_start < 1e17 ? std::max(-min_start, a) : a;
    if (const auto lead = h.bar_from_start.find(h.layer);
        lead != h.bar_from_start.end())
      ok = tries("start", std::max(0.0, lead->second + h.bar_shift));
  } else if (!strcmp(by, "head")) {
    const double start = was("start"),
                 base_end = start + std::max(core::kMinLayerDuration, was("duration")),
                 to = std::clamp(start + a, 0.0,
                                 std::max(0.0, base_end - core::kMinLayerDuration));
    ok = tries("start", to) &&
         tries("duration", std::max(core::kMinLayerDuration, base_end - to));
    if (const double on = doc_own_clock(d, h.layer, to - start); ok && on != 0.0)
      ok = tries("begin", std::max(0.0, was("begin") + on));
  } else if (!strcmp(by, "tail")) {
    const double lasts = std::max(core::kMinLayerDuration, was("duration")),
                 nextLasts = std::max(core::kMinLayerDuration, lasts + a);
    ok = tries("duration", nextLasts);
    if (const double tailOn = doc_own_clock_tail(d, h.layer, lasts - nextLasts);
        ok && (tailOn != 0.0 || h.from.count("begin")))
      ok = tries("begin", std::max(0.0, was("begin") + tailOn));
  } else if (!strcmp(by, "span")) {
    h.bar_spans.clear();
    const double start0 = was("start"),
                 lasts0 = std::max(core::kMinLayerDuration, was("duration")),
                 nextStart = std::max(0.0, a),
                 nextDur = std::max(core::kMinLayerDuration, b);
    ok = tries("start", nextStart) && tries("duration", nextDur);
    const double cutTail = (start0 + lasts0) - (nextStart + nextDur);
    if (const double on = doc_own_clock(d, h.layer, nextStart - start0) +
                          doc_own_clock_tail(d, h.layer, cutTail);
        ok && (on != 0.0 || h.from.count("begin")))
      ok = tries("begin", std::max(0.0, was("begin") + on));
  } else {
    // Subtract macro/signal offsets so dragging edits Base(t) directly.
    const double beforeBase = was_base(by);
    const double nextVal = doc_signal_own(
        d, h.layer, by, now, doc_macro_own(d, h.layer, by, now, a));
    const bool inherited = is_inherited_prop(by);
    const bool skipLead = inherited && leadHasAncestor;
    ok = skipLead ? true : tries(by, nextVal);
    const auto needsStrokeToggle = [&](int lid, double prev, double next) {
      const auto it = d.on_stage.shown.find(lid);
      return doc_prop_base(by) == "stroke_width" && ((prev > 0.0) != (next > 0.0)) &&
             it != d.on_stage.shown.end() && it->second.drawn && it->second.drawn->cut;
    };
    bool needsMatch = ok && !skipLead && d.stage &&
                      (doc_needs_match_for(d, h.layer, by) ||
                       needsStrokeToggle(h.layer, beforeBase, nextVal));
    if (ok && !h.peers.empty()) {
      const double delta = nextVal - beforeBase;
      for (auto& p : h.peers) {
        if (inherited && peer_has_held_ancestor(d, h, p.layer)) continue;
        const double pBefore = peer_was_base(p, by), pNext = pBefore + delta;
        if (peer_tries(p, by, pNext) && d.stage && !needsMatch &&
            (doc_needs_match_for(d, p.layer, by) ||
             needsStrokeToggle(p.layer, pBefore, pNext)))
          needsMatch = true;
      }
    }
    if (needsMatch) ok = doc_match(d), matched = true;
  }
  if (d.stage && !matched) eval_or_defer(d, now);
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
