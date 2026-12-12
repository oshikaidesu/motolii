#include "document/edit/hold.h"

#include <math/mat3.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <cstdlib>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <sstream>
#include <string>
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

bool doc_hold(Doc& d, int layer) {
  if (!doc_knows(d, layer)) return false;
  if (doc_effectively_locked(d, layer))
    return d.error = "layer is locked", false;
  if (d.video_export.writing)
    return d.error =
               "the document is being written as a film: nothing is held until "
               "that is done",
           false;
  if (d.held.layer != layer || !d.held.peers.empty() ||
      !d.held.bar_from_start.empty() || !d.held.bar_spans.empty() ||
      !d.held.key_moves.empty()) {
    d.held = DocHeld{};
    d.held.layer = layer;
  }
  return true;
}

bool doc_hold_layers(Doc& d, int lead, const std::vector<int>& peers) {
  if (!doc_knows(d, lead)) return false;
  if (d.video_export.writing)
    return d.error =
               "the document is being written as a film: nothing is held until "
               "that is done",
           false;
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

namespace {

thread_local bool g_defer_carry_eval = false;
thread_local bool g_carry_eval_deferred = false;

// True when any ancestor (parent or Each group link) of `id` is already held in
// the same multi-layer drag so transforms are never double-applied.
bool peer_has_held_ancestor(Doc& d, const DocHeld& h, int id) {
  int up = (int)doc_number(d, id, "parent", 0, 0);
  for (int hop = 0; up > 0 && hop < 64; ++hop) {
    if (h.holds_layer(up)) return true;
    up = (int)doc_number(d, up, "parent", 0, 0);
  }
  for (int g : doc_each_groups_for(d, id)) {
    if (g != id && h.holds_layer(g)) return true;
  }
  return false;
}

// Properties inherited along the parent transform/opacity chain; applying a
// delta to both an ancestor and its descendant would double-apply it.
bool is_inherited_prop(const char* name) {
  return !strcmp(name, "x") || !strcmp(name, "y") || !strcmp(name, "z") ||
         !strcmp(name, "scale_x") || !strcmp(name, "scale_y") ||
         !strcmp(name, "scale_z") || !strcmp(name, "size") ||
         !strcmp(name, "rotate") || !strcmp(name, "rotate_x") ||
         !strcmp(name, "rotate_y") || !strcmp(name, "opacity");
}

}  // namespace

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
  if (d.video_export.writing)
    return d.error =
               "the document is being written as a film: nothing is held until "
               "that is done",
           false;
  DocHeld next;
  next.from[" bar"] = 1.0;
  for (const int id : layers) {
    if (!doc_knows(d, id) || doc_effectively_locked(d, id)) continue;
    if (next.layer < 0) next.layer = id;
    if (!next.bar_from_start.count(id))
      next.bar_from_start[id] = doc_number(d, id, "start", 0, 0);
    for (const int child : doc_under(d, id)) {
      if (doc_effectively_locked(d, child)) continue;
      if (!next.bar_from_start.count(child))
        next.bar_from_start[child] = doc_number(d, child, "start", 0, 0);
    }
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
    std::string tok;
    while (in >> tok) {
      // Token format: "<layer>|<prop>|<from>:<to>"
      const size_t p1 = tok.find('|');
      if (p1 == std::string::npos) continue;
      const size_t p2 = tok.find('|', p1 + 1);
      if (p2 == std::string::npos) continue;
      const size_t colon = tok.find(':', p2 + 1);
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
  if (d.stage) {
    if (g_defer_carry_eval)
      g_carry_eval_deferred = true;
    else
      doc_evaluate(d, d.stage->now);
  }
  return true;
}

bool doc_carry_spans(Doc& d, const std::string& spec) {
  if (d.video_export.writing) return false;
  d.held.bar_spans.clear();
  if (!spec.empty()) {
    doc_core_refresh(d);
    std::istringstream in(spec);
    std::string tok;
    while (in >> tok) {
      // Token format: "<layer>:<start>:<duration>[:g]"
      const size_t c1 = tok.find(':');
      if (c1 == std::string::npos) continue;
      const size_t c2 = tok.find(':', c1 + 1);
      if (c2 == std::string::npos) continue;
      const size_t c3 = tok.find(':', c2 + 1);
      try {
        const int lid = std::stoi(tok.substr(0, c1));
        const double rawStart = std::stod(tok.substr(c1 + 1, c2 - c1 - 1));
        const double rawDur = std::stod(
            c3 == std::string::npos ? tok.substr(c2 + 1)
                                    : tok.substr(c2 + 1, c3 - c2 - 1));
        const bool isGroup =
            c3 != std::string::npos && tok.substr(c3 + 1) == "g";
        if (lid <= 0 || !std::isfinite(rawStart) || !std::isfinite(rawDur))
          continue;
        if (!doc_knows(d, lid) || doc_effectively_locked(d, lid)) continue;
        const double nextStart = std::max(0.0, rawStart);
        const double nextDur = std::max(core::kMinLayerDuration, rawDur);
        const core::Layer* committed = d.core.committed_layer(lid);
        const double origStart = committed ? committed->start : 0.0;
        const double origDur =
            committed && committed->duration > 0.0 ? committed->duration
                                                   : core::kDefaultLayerDuration;
        double origBegin = 0.0;
        double origElemLen = 0.0;
        if (committed) {
          if (const auto bit = committed->properties.find("begin");
              bit != committed->properties.end() && bit->second.hasNumeric)
            origBegin = bit->second.key_value(0);
          if (const auto eit = committed->properties.find("element_length");
              eit != committed->properties.end() && eit->second.hasNumeric)
            origElemLen = eit->second.key_value(0);
        }
        const double cutTail = (origStart + origDur) - (nextStart + nextDur);
        const double on = doc_own_clock(d, lid, nextStart - origStart) +
                          doc_own_clock_tail(d, lid, cutTail);
        DocHeld::BarSpan sp;
        sp.start = nextStart;
        sp.duration = nextDur;
        sp.hasBegin = (on != 0.0);
        sp.begin = std::max(0.0, origBegin + on);
        // Only update `element_length` for groups that are already retimed
        // elements so bulk-trimming a plain group never turns it into one.
        sp.updateElementLength = isGroup && origElemLen > 0.0;
        d.held.bar_spans[lid] = sp;
      } catch (...) {
      }
    }
  }
  if (d.stage) {
    if (g_defer_carry_eval)
      g_carry_eval_deferred = true;
    else
      doc_evaluate(d, d.stage->now);
  }
  return true;
}

double doc_own_clock(Doc& d, int t, double by) {
  if (!doc_knows(d, t, "begin")) return 0.0;
  const std::string kind = doc_word(d, t, "kind");
  if (kind == "video") {
    // Reversed clips play backward from `from + length * |speed|` down to `from`,
    // so trimming the head shortens the top end without advancing `begin`.
    const double spd = doc_number(d, t, "speed", doc_stage_now(d), 1);
    return spd > 0.0 ? by * spd : 0.0;
  }
  return doc_word(d, t, "script").empty() ? 0.0 : by;
}

double doc_own_clock_tail(Doc& d, int t, double cut_tail) {
  if (!doc_knows(d, t, "begin")) return 0.0;
  if (doc_word(d, t, "kind") != "video") return 0.0;
  const double spd = doc_number(d, t, "speed", doc_stage_now(d), 1);
  return spd < 0.0 ? cut_tail * (-spd) : 0.0;
}

bool doc_carry(Doc& d, const char* by, double a, double b) {
  DocHeld& h = d.held;
  // The "even_" modes keep the ratio of width to height, or turn in steps of 15
  // degrees, as Shift does in Figma: it "temporarily locks" the aspect ratio
  // and will "snap rotation values to increments of 15". A corner follows the
  // pointer's travel along the diagonal, so pulling a corner through the
  // opposite one flips the layer.
  const bool even = !strncmp(by, "even_", 5);
  if (even) by += 5;
  // Makes the two scale factors equal. With both axes active, the shared factor
  // is the projection of the new position n on the grip position g. With one
  // axis active, which is the middle of a side, the other axis gets the same
  // factor.
  const auto alike = [](double& k0, double& k1, bool& on0, bool& on1, double g0,
                        double g1, double n0, double n1) {
    if (on0 && on1) {
      const double denom = g0 * g0 + g1 * g1;
      k0 = k1 = denom >= 4.0 ? (n0 * g0 + n1 * g1) / denom : 1.0;
    } else if (on0)
      k1 = k0;
    else if (on1)
      k0 = k1;
    on0 = on1 = on0 || on1;
  };
  if (h.layer < 0) return d.error = "nothing is held", false;
  const double now = d.stage ? d.stage->now : 0.0;
  const auto shown = d.on_stage.shown.find(h.layer);
  const bool is2d = shown != d.on_stage.shown.end()
                        ? shown->second.space == 2
                        : doc_literal_word(d, h.layer, "space") == "2d";
  const math::mat3 cameraWays =
      (is2d || !d.stage || !d.stage->camera)
          ? math::mat3{}
          : d.stage->camera->getModelMatrix().upperLeft();
  const bool moveZ =
      !is2d && (d.working_camera.on || std::fabs(cameraWays[0].z) > 1e-6 ||
                std::fabs(cameraWays[1].z) > 1e-6);
  // Returns the value a property had when the drag first read it. The first
  // read is saved in h.from.
  const auto was = [&](const char* name) {
    auto found = h.from.find(name);
    if (found == h.from.end())
      found = h.from
                  .emplace(name, doc_number(d, h.layer, name, now,
                                            doc_usual_on(d, h.layer, name)))
                  .first;
    return found->second;
  };
  // Sets the dragged value of a property, `is`. Returns false if the property
  // is unknown or rejects the value.
  const auto tries = [&](const char* name, double is) {
    return doc_knows(d, h.layer, name, &is) && (h.tried[name] = is, true);
  };
  // Peer helpers: lazily capture initial values and write live overrides.
  const auto peer_was = [&](DocHeld::Peer& p, const char* name) {
    auto found = p.from.find(name);
    if (found == p.from.end())
      found = p.from
                  .emplace(name, doc_number(d, p.layer, name, now,
                                            doc_usual_on(d, p.layer, name)))
                  .first;
    return found->second;
  };
  const auto peer_tries = [&](DocHeld::Peer& p, const char* name, double is) {
    return doc_knows(d, p.layer, name, &is) && (p.tried[name] = is, true);
  };
  // Pre-signal Base(t) capture for multi-layer property drags so signal-driven
  // leads/peers exchange Base deltas without double-applying signal offsets.
  const auto was_base = [&](const char* name) {
    const std::string key = std::string(" base:") + name;
    auto found = h.from.find(key);
    if (found == h.from.end()) {
      const double usual = doc_usual_on(d, h.layer, name);
      double base = 0.0;
      const double v = doc_signal_base(d, h.layer, name, now, usual, &base)
                           ? base
                           : doc_number(d, h.layer, name, now, usual);
      found = h.from.emplace(key, v).first;
    }
    return found->second;
  };
  const auto peer_was_base = [&](DocHeld::Peer& p, const char* name) {
    const std::string key = std::string(" base:") + name;
    auto found = p.from.find(key);
    if (found == p.from.end()) {
      const double usual = doc_usual_on(d, p.layer, name);
      double base = 0.0;
      const double v = doc_signal_base(d, p.layer, name, now, usual, &base)
                           ? base
                           : doc_number(d, p.layer, name, now, usual);
      found = p.from.emplace(key, v).first;
    }
    return found->second;
  };
  const bool leadHasAncestor =
      !h.peers.empty() && peer_has_held_ancestor(d, h, h.layer);
  bool ok = true;
  bool matched = false;
  if (!strcmp(by, "place")) {
    // Saved with the drag: how many canvas points one stage unit is where the
    // layer stood, measured along the active camera's right vector.
    if (!h.from.count(" point"))
      h.from[" point"] = doc_point(d, h.layer, now);
    const double x = was_base("x"), y = was_base("y"),
                 z = moveZ ? was_base("z") : 0.0,
                 point = std::max(1e-3, h.from[" point"]);
    // The pointer's travel is in stage space. A layer that moves with another
    // layer, its parent, is moved in the parent's rotated and scaled space.
    const math::double3 delta =
        inverse(doc_above(d, h.layer, now).upperLeft()) *
        (cameraWays * math::double3{a / point, -b / point, 0.0});
    if (!leadHasAncestor) {
      ok = tries("x", x + delta.x) && tries("y", y + delta.y) &&
           (!moveZ || tries("z", z + delta.z));
    }
    if (ok) {
      for (auto& p : h.peers) {
        if (peer_has_held_ancestor(d, h, p.layer)) continue;
        if (!p.from.count(" point"))
          p.from[" point"] = doc_point(d, p.layer, now);
        const auto pshown = d.on_stage.shown.find(p.layer);
        const bool p2d = pshown != d.on_stage.shown.end()
                             ? pshown->second.space == 2
                             : doc_literal_word(d, p.layer, "space") == "2d";
        const math::mat3 pCamWays =
            (p2d || !d.stage || !d.stage->camera)
                ? math::mat3{}
                : d.stage->camera->getModelMatrix().upperLeft();
        const bool pMoveZ =
            !p2d &&
            (d.working_camera.on || std::fabs(pCamWays[0].z) > 1e-6 ||
             std::fabs(pCamWays[1].z) > 1e-6);
        const double px = peer_was_base(p, "x"), py = peer_was_base(p, "y"),
                     pz = pMoveZ ? peer_was_base(p, "z") : 0.0,
                     ppt = std::max(1e-3, p.from[" point"]);
        const math::double3 pdelta =
            inverse(doc_above(d, p.layer, now).upperLeft()) *
            (pCamWays * math::double3{a / ppt, -b / ppt, 0.0});
        peer_tries(p, "x", px + pdelta.x);
        peer_tries(p, "y", py + pdelta.y);
        if (pMoveZ) peer_tries(p, "z", pz + pdelta.z);
      }
    }
  } else if (!strcmp(by, "grip")) {
    // Records where on the canvas the pointer took hold, in points from the top
    // left. Scale, turn and pivot measure from it. frame[] is the layer's box
    // on the canvas: the middle x and y, the width, the height, the rotation,
    // and the pivot x and y.
    double frame[8];
    if (!doc_frame(d, h.layer, now, frame))
      return d.error = "it has no frame on the picture", false;
    h.from[" grip x"] = a, h.from[" grip y"] = b, h.from[" pivot x"] = frame[5],
    h.from[" pivot y"] = frame[6], h.from[" turned"] = frame[4];
    h.from[" middle x"] = frame[0], h.from[" middle y"] = frame[1],
    h.from[" wide"] = frame[2], h.from[" high"] = frame[3];
    h.from[" point"] = doc_point(d, h.layer, now);
    // 3D solids and 3D-tilted layers show an upright screen bounding box whose
    // axes do not match local X/Y, so handle drags scale uniformly across X/Y/Z.
    const bool uniform3d =
        (shown != d.on_stage.shown.end() &&
         (shown->second.solid != nullptr || shown->second.shape != nullptr)) ||
        doc_word(d, h.layer, "kind") == "solid" ||
        doc_number(d, h.layer, "rotate_x", now, 0) != 0.0 ||
        doc_number(d, h.layer, "rotate_y", now, 0) != 0.0;
    h.from[" uniform3d"] = uniform3d ? 1.0 : 0.0;
    was("scale_x"), was("scale_y"), was("rotate"), was("rotate_x"),
        was("rotate_y"), was("anchor_x"), was("anchor_y"), was("x"), was("y");
    if (doc_knows(d, h.layer, "scale_z")) was("scale_z");
    if (doc_knows(d, h.layer, "anchor_z")) was("anchor_z");
    if (moveZ) was("z");
  } else if (!strcmp(by, "scale") || !strcmp(by, "turn") ||
             !strcmp(by, "pivot")) {
    // Here a, b are how far the pointer has moved since it took hold.
    if (!h.from.count(" grip x"))
      return d.error = "the hand has not said where it took hold (grip)", false;
    const double px = h.from[" pivot x"], py = h.from[" pivot y"],
                 gx = h.from[" grip x"] - px, gy = h.from[" grip y"] - py,
                 hx = gx + a, hy = gy + b;
    // c and s rotate canvas vectors into the layer's own upright axes. The
    // canvas counts angles clockwise.
    const double turned = h.from[" turned"] * (double)TAU / 360.0,
                 c = std::cos(-turned), s = std::sin(-turned);
    if (!strcmp(by, "scale")) {
      // Each axis is scaled by the ratio of the pointer's distance from the
      // pivot now to its distance when it took hold. An axis where the grip
      // lies within 2 points of the pivot is not scaled.
      const double g0 = c * gx - s * gy, g1 = s * gx + c * gy,
                   n0 = c * hx - s * hy, n1 = s * hx + c * hy;
      bool on0 = std::fabs(g0) >= 2.0, on1 = std::fabs(g1) >= 2.0;
      double k0 = on0 ? n0 / g0 : 1.0, k1 = on1 ? n1 / g1 : 1.0;
      const bool uniform3d = h.from.count(" uniform3d") &&
                             h.from[" uniform3d"] > 0.5;
      if (even || uniform3d) alike(k0, k1, on0, on1, g0, g1, n0, n1);
      if (!leadHasAncestor) {
        ok = tries("scale_x",
                   on0 ? was_base("scale_x") * k0 : was_base("scale_x")) &&
             tries("scale_y",
                   on1 ? was_base("scale_y") * k1 : was_base("scale_y"));
        if (ok && doc_knows(d, h.layer, "scale_z") &&
            was_base("scale_z") != 0.0 &&
            (uniform3d || h.tried.count("scale_z")))
          ok = tries("scale_z", uniform3d && (on0 || on1)
                                    ? was_base("scale_z") * k0
                                    : was_base("scale_z"));
        // Reset position if switching from "side" to "scale" (Alt) mid-drag.
        if (ok && h.tried.count("x")) ok = tries("x", was_base("x"));
        if (ok && h.tried.count("y")) ok = tries("y", was_base("y"));
        if (ok && h.tried.count("z")) ok = tries("z", was_base("z"));
      }
      if (ok) {
        for (auto& p : h.peers) {
          if (peer_has_held_ancestor(d, h, p.layer)) continue;
          if (on0) peer_tries(p, "scale_x", peer_was_base(p, "scale_x") * k0);
          if (on1) peer_tries(p, "scale_y", peer_was_base(p, "scale_y") * k1);
          if (doc_knows(d, p.layer, "scale_z") &&
              (uniform3d || p.tried.count("scale_z")))
            peer_tries(p, "scale_z",
                       uniform3d && (on0 || on1)
                           ? peer_was_base(p, "scale_z") * k0
                           : peer_was_base(p, "scale_z"));
          if (p.tried.count("x")) peer_tries(p, "x", peer_was_base(p, "x"));
          if (p.tried.count("y")) peer_tries(p, "y", peer_was_base(p, "y"));
          if (p.tried.count("z")) peer_tries(p, "z", peer_was_base(p, "z"));
        }
      }
    } else if (!strcmp(by, "turn")) {
      // Rotates by the angle the pointer has swept round the pivot. The canvas
      // counts angles clockwise and the stage counts them the other way, hence
      // the minus sign.
      const double sweep = std::atan2(hy, hx) - std::atan2(gy, gx),
                   rawTo = was_base("rotate") - sweep * 360.0 / (double)TAU,
                   to = even ? std::round(rawTo / 15.0) * 15.0 : rawTo;
      if (!leadHasAncestor) ok = tries("rotate", to);
      if (ok) {
        const double delta = to - was_base("rotate");
        for (auto& p : h.peers) {
          if (peer_has_held_ancestor(d, h, p.layer)) continue;
          peer_tries(p, "rotate", peer_was_base(p, "rotate") + delta);
        }
      }
    } else {
      // Moves the pivot under the pointer while the layer stays where it
      // appears, like the Pan Behind tool of After Effects. Uses the full 3D
      // rotation matrix and doc_anchor_half (matching doc_place / doc_pivot) so
      // 3D-tilted and vertex-edited paths stay pinned in place.
      float2 half{0.5f};
      float deep = 0.f;
      doc_anchor_half(d, h.layer, &half, &deep);
      const double point = std::max(1e-3, h.from[" point"]),
                   size = was("size") == 0.0
                              ? 1.0
                              : doc_number(d, h.layer, "size", now, 1);
      const math::double3 move =
          inverse(doc_above(d, h.layer, now).upperLeft()) *
          (cameraWays * math::double3{a / point, -b / point, 0.0});
      const auto rad = [](double deg) { return deg * (double)TAU / 360.0; };
      const math::mat3 rot =
          (math::mat4::rotation(rad(was("rotate")), math::double3{0, 0, 1}) *
           math::mat4::rotation(rad(was("rotate_y")), math::double3{0, 1, 0}) *
           math::mat4::rotation(rad(was("rotate_x")), math::double3{1, 0, 0}))
              .upperLeft();
      const math::double3 local = transpose(rot) * move;
      const double sx = was("scale_x"), sy = was("scale_y"),
                   sz = doc_knows(d, h.layer, "scale_z") ? was("scale_z") : 1.0;
      const double dax =
          local.x / (size * (sx == 0.0 ? 1.0 : sx) * std::max(half.x, 1e-6f));
      const double day =
          local.y / (size * (sy == 0.0 ? 1.0 : sy) * std::max(half.y, 1e-6f));
      const bool useZ = deep > 1e-6f && doc_knows(d, h.layer, "anchor_z");
      const double daz =
          useZ ? local.z / (size * (sz == 0.0 ? 1.0 : sz) * deep) : 0.0;
      ok = tries("anchor_x", was("anchor_x") + dax) &&
           tries("anchor_y", was("anchor_y") + day) &&
           (!useZ || tries("anchor_z", was("anchor_z") + daz));
      // Shift position by the exact world offset introduced by anchor change so
      // the layer itself stays visually pinned.
      const math::double3 applied{
          dax * std::max(half.x, 1e-6f) * size * (sx == 0.0 ? 1.0 : sx),
          day * std::max(half.y, 1e-6f) * size * (sy == 0.0 ? 1.0 : sy),
          useZ ? daz * deep * size * (sz == 0.0 ? 1.0 : sz) : 0.0};
      const math::double3 shift = rot * applied;
      ok = ok && tries("x", was("x") + shift.x) &&
           tries("y", was("y") + shift.y) &&
           (!(!is2d && (moveZ || std::fabs(shift.z) > 1e-9)) ||
            tries("z", was("z") + shift.z));
    }
  } else if (!strcmp(by, "side")) {
    // Resizes the layer while the side or corner opposite the grip stays where
    // it is, like the handles of Figma and Keynote. "scale" resizes about the
    // pivot instead, as with Alt.
    if (!h.from.count(" grip x"))
      return d.error = "the hand has not said where it took hold (grip)", false;
    const double turned = h.from[" turned"] * (double)TAU / 360.0,
                 c = std::cos(-turned), s = std::sin(-turned);
    // Converts a canvas vector, taken from the layer's middle, into the layer's
    // own upright axes.
    const auto own = [&](double x, double y) {
      return math::double2{c * x - s * y, s * x + c * y};
    };
    const double mx = h.from[" middle x"], my = h.from[" middle y"],
                 w = h.from[" wide"], hi = h.from[" high"];
    const math::double2 grip =
        own(h.from[" grip x"] - mx, h.from[" grip y"] - my);
    // o is the opposite side or corner, relative to the middle. When the grip
    // is in the middle of an edge, o is 0 along that axis, so that axis is not
    // resized.
    const math::double2 o{
        std::fabs(grip.x) > w / 4.0 ? -std::copysign(w / 2.0, grip.x) : 0.0,
        std::fabs(grip.y) > hi / 4.0 ? -std::copysign(hi / 2.0, grip.y) : 0.0};
    const math::double2 pivot = own(h.from[" pivot x"] - mx,
                                    h.from[" pivot y"] - my),
                        g = grip - o,
                        n = own(h.from[" grip x"] + a - mx,
                                h.from[" grip y"] + b - my) -
                            o;
    bool on0 = o.x != 0.0 && std::fabs(g.x) >= 2.0,
         on1 = o.y != 0.0 && std::fabs(g.y) >= 2.0;
    double k0 = on0 ? n.x / g.x : 1.0, k1 = on1 ? n.y / g.y : 1.0;
    const bool uniform3d = h.from.count(" uniform3d") &&
                           h.from[" uniform3d"] > 0.5;
    // Held by the middle of a side, the other axis is scaled as much, about the
    // middle. 3D solids and tilted layers always scale uniformly across X/Y/Z
    // so the upright bounding box matches the rendered mesh.
    if (even || uniform3d) alike(k0, k1, on0, on1, g.x, g.y, n.x, n.y);
    double kApplied0 = k0, kApplied1 = k1;
    if (!leadHasAncestor) {
      ok = tries("scale_x",
                 on0 ? was_base("scale_x") * k0 : was_base("scale_x")) &&
           tries("scale_y",
                 on1 ? was_base("scale_y") * k1 : was_base("scale_y"));
      if (ok && doc_knows(d, h.layer, "scale_z") &&
          was_base("scale_z") != 0.0 &&
          (uniform3d || h.tried.count("scale_z")))
        ok = tries("scale_z", uniform3d && (on0 || on1)
                                  ? was_base("scale_z") * k0
                                  : was_base("scale_z"));
      // Scaling about the pivot moves the opposite side. `back` is how far to
      // move the layer to put that side back, in the layer's upright axes.
      const math::double2 back{(1.0 - k0) * (o.x - pivot.x),
                               (1.0 - k1) * (o.y - pivot.y)};
      const double dx = c * back.x + s * back.y, dy = -s * back.x + c * back.y,
                   point = std::max(1e-3, h.from[" point"]);
      const math::mat3 invAbove = inverse(doc_above(d, h.layer, now).upperLeft());
      const math::double3 move =
          invAbove * (cameraWays * math::double3{dx / point, -dy / point, 0.0});
      double posX = was_base("x") + move.x, posY = was_base("y") + move.y,
             posZ = moveZ ? was_base("z") + move.z : 0.0;
      ok = ok && tries("x", posX) && tries("y", posY) &&
           (!moveZ || tries("z", posZ));
      // Under perspective or non-uniform parent transforms, scaling shifts AABB
      // corners nonlinearly; refine scale and position against doc_frame so the
      // opposite corner stays pinned and the grabbed corner tracks drag.
      const bool hasParent = doc_number(d, h.layer, "parent", 0, 0) != 0.0;
      if (ok && (uniform3d || hasParent) && d.stage && d.stage->camera &&
          (on0 || on1) && std::fabs(k0) > 1e-4 && std::fabs(k1) > 1e-4) {
        const double targetOx = mx + c * o.x + s * o.y;
        const double targetOy = my - s * o.x + c * o.y;
        const double targetW = on0 ? std::fabs(k0) * w : w;
        const double targetH = on1 ? std::fabs(k1) * hi : hi;
        const double baseSpan = (on0 && on1) ? std::hypot(w, hi) : (on0 ? w : hi);
        const double targetSpan = std::fabs(k0) * baseSpan;
        const bool lockUniform = even || uniform3d;
        const double flipX = k0 < 0.0 ? -1.0 : 1.0;
        const double flipY = k1 < 0.0 ? -1.0 : 1.0;
        const double oxSign = o.x == 0.0 ? 0.0 : (o.x > 0.0 ? 1.0 : -1.0) * flipX;
        const double oySign = o.y == 0.0 ? 0.0 : (o.y > 0.0 ? 1.0 : -1.0) * flipY;
        double kCur0 = k0, kCur1 = k1;
        for (int iter = 0; iter < 5; ++iter) {
          double cur[8];
          if (!doc_frame(d, h.layer, now, cur)) break;
          const double ct = std::cos(cur[4] * (double)TAU / 360.0),
                       st = std::sin(cur[4] * (double)TAU / 360.0);
          const double oxLocal = oxSign * 0.5 * cur[2],
                       oyLocal = oySign * 0.5 * cur[3];
          const double curOx = cur[0] + ct * oxLocal - st * oyLocal;
          const double curOy = cur[1] + st * oxLocal + ct * oyLocal;
          const double errOx = targetOx - curOx, errOy = targetOy - curOy;
          const double sizeErr =
              lockUniform
                  ? std::fabs(targetSpan -
                              ((on0 && on1) ? std::hypot(cur[2], cur[3])
                                            : (on0 ? cur[2] : cur[3])))
                  : std::hypot(on0 ? (targetW - cur[2]) : 0.0,
                               on1 ? (targetH - cur[3]) : 0.0);
          if (std::hypot(errOx, errOy) < 0.05 && sizeErr < 0.05) break;
          if (sizeErr >= 0.05) {
            if (lockUniform) {
              const double curSpan = (on0 && on1) ? std::hypot(cur[2], cur[3])
                                                  : (on0 ? cur[2] : cur[3]);
              if (curSpan > 1e-3 && targetSpan > 1e-3) {
                const double ratio = std::clamp(targetSpan / curSpan, 0.25, 4.0);
                kCur0 *= ratio;
                kCur1 *= ratio;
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
          const double pct = std::cos(cur[4] * (double)TAU / 360.0),
                       pst = std::sin(cur[4] * (double)TAU / 360.0);
          const double poxLocal = oxSign * 0.5 * cur[2],
                       poyLocal = oySign * 0.5 * cur[3];
          const double postOx = cur[0] + pct * poxLocal - pst * poyLocal;
          const double postOy = cur[1] + pst * poxLocal + pct * poyLocal;
          const double fixX = targetOx - postOx, fixY = targetOy - postOy;
          if (std::hypot(fixX, fixY) >= 0.05) {
            const double curPoint = std::max(1e-3, doc_point(d, h.layer, now));
            const math::double3 fix =
                invAbove *
                (cameraWays *
                 math::double3{fixX / curPoint, -fixY / curPoint, 0.0});
            posX += fix.x;
            posY += fix.y;
            if (moveZ) posZ += fix.z;
            tries("x", posX);
            tries("y", posY);
            if (moveZ) tries("z", posZ);
          }
        }
        kApplied0 = kCur0;
        kApplied1 = kCur1;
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
                     uniform3d && (on0 || on1)
                         ? peer_was(p, "scale_z") * kApplied0
                         : peer_was(p, "scale_z"));
      }
    }
  } else if (!strcmp(by, "point")) {
    // Moves the point of a path shape that is nearest the grip, as far as the
    // pointer has moved. a, b are the pointer's travel.
    if (!h.from.count(" grip x"))
      return d.error = "the hand has not said where it took hold (grip)", false;
    // On the first call, choose the point and save the path as it was. Both are
    // kept with the drag.
    if (!h.said.count(" path")) {
      int nearest = -1;
      double near = 12.0;
      // Points are searched first, then handles. A handle that lies on its
      // point counts as the point.
      for (const bool handles : {false, true}) {
        std::vector<double> xy(2048);
        int n = doc_points(d, h.layer, now, xy.data(), (int)(xy.size() / 2),
                           handles);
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
      h.from[" point"] = nearest,
      h.said[" path"] = doc_word(d, h.layer, "path");
    }
    const DocPlane plane(d, h.layer, now);
    const math::double2 from = plane.own(h.from[" grip x"], h.from[" grip y"]),
                        to = plane.own(h.from[" grip x"] + a,
                                       h.from[" grip y"] + b);
    std::string moved;
    const float falloff = (float)doc_number(d, h.layer, "path_falloff", now, 0.35);
    const bool didMove =
        plane.seen &&
        (h.from[" handle"] != 0.0
             ? sk_svg_move_handle(h.said[" path"].c_str(), (int)h.from[" point"],
                                  (float)(to.x - from.x), (float)(to.y - from.y),
                                  moved)
             : sk_svg_move(h.said[" path"].c_str(), (int)h.from[" point"],
                           (float)(to.x - from.x), (float)(to.y - from.y), moved,
                           falloff));
    if (!didMove)
      return d.error = "its point could not be moved", false;
    h.said["path"] = moved;
    // Update the shape's plain SVG path in place during interactive vertex
    // drags so we avoid tearing down textures/GPU pipelines every pointer event;
    // fall back to doc_match when gradients/media/raster padding require it.
    const auto shownIt =
        d.stage ? d.on_stage.shown.find(h.layer) : d.on_stage.shown.end();
    Canvas2D* drawn =
        shownIt != d.on_stage.shown.end() ? shownIt->second.drawn : nullptr;
    const bool inPlaceOk =
        d.stage && drawn &&
        (drawn->cut ||
         (drawn->vector && drawn->fx.ramp.size() <= 1 &&
          drawn->fx.edgeRamp.size() <= 1 && drawn->fx.media.empty())) &&
        canvas_update_plain_svg(*d.stage, drawn, moved.c_str());
    if (!inPlaceOk) {
      ok = doc_match(d);
      matched = true;
    }
  } else if (!strcmp(by, "cam_pan")) {
    // Camera View pan: drags the world under the pointer by moving the camera's
    // look point opposite to pointer travel along the camera's own local XY.
    if (!d.stage || !d.stage->camera)
      return d.error = "no stage camera", false;
    if (!h.from.count(" point"))
      h.from[" point"] = doc_point(d, h.layer, now);
    const double point = std::max(1e-3, h.from[" point"]);
    const DocCameraFrame frame = doc_camera_frame_world(
        d, h.layer, now, (int)d.stage->w, (int)d.stage->h);
    const math::double3 worldDelta =
        frame.round.upperLeft() * math::double3{-a / point, b / point, 0.0};
    const math::mat3 above = doc_above(d, h.layer, now).upperLeft();
    const double det = dot(above[0], cross(above[1], above[2]));
    const math::double3 delta =
        std::fabs(det) > 1e-9 ? (inverse(above) * worldDelta) : worldDelta;
    const double x0 = was_base("x"), y0 = was_base("y"), z0 = was_base("z");
    ok = tries("x", x0 + delta.x) && tries("y", y0 + delta.y) &&
         tries("z", z0 + delta.z);
  } else if (!strcmp(by, "cam_frame") || !strcmp(by, "cam_roll")) {
    // Ray-plane intersection on the camera's Boxcam frame plane for exact
    // foreshortening-proof distance resize (`cam_frame`) and continuous
    // unwrapped roll (`cam_roll`) without behind-camera flips or 360 jumps.
    if (!d.stage || !d.stage->camera || d.stage->w == 0 || d.stage->h == 0)
      return d.error = "no stage camera", false;
    const Stage& st = *d.stage;
    if (!h.from.count(" cf_nx")) {
      const DocCameraFrame f0 =
          doc_camera_frame_world(d, h.layer, now, (int)st.w, (int)st.h);
      const math::double3 normal =
          normalize((f0.round * math::double4{0, 0, 1, 0}).xyz);
      const double hw = std::max(1e-5, length(f0.rightVec));
      const double hh = std::max(1e-5, length(f0.upVec));
      const math::double3 rx = f0.rightVec / hw;
      const math::double3 ry = f0.upVec / hh;
      h.from[" cf_cx"] = f0.frameCenter.x;
      h.from[" cf_cy"] = f0.frameCenter.y;
      h.from[" cf_cz"] = f0.frameCenter.z;
      h.from[" cf_nx"] = normal.x;
      h.from[" cf_ny"] = normal.y;
      h.from[" cf_nz"] = normal.z;
      h.from[" cf_rx"] = rx.x;
      h.from[" cf_ry"] = rx.y;
      h.from[" cf_rz"] = rx.z;
      h.from[" cf_ux"] = ry.x;
      h.from[" cf_uy"] = ry.y;
      h.from[" cf_uz"] = ry.z;
      h.from[" cf_hw"] = hw;
      h.from[" cf_hh"] = hh;
      (void)was_base("distance");
      (void)was_base("rotate");
    }
    const math::double3 center{h.from[" cf_cx"], h.from[" cf_cy"],
                               h.from[" cf_cz"]};
    const math::double3 normal{h.from[" cf_nx"], h.from[" cf_ny"],
                               h.from[" cf_nz"]};
    const math::double3 rAxis{h.from[" cf_rx"], h.from[" cf_ry"],
                              h.from[" cf_rz"]};
    const math::double3 uAxis{h.from[" cf_ux"], h.from[" cf_uy"],
                              h.from[" cf_uz"]};
    const double hw = h.from[" cf_hw"], hh = h.from[" cf_hh"];
    // Unproject composition pixel (a, b) through the active stage camera.
    // Use ndcZ = 0.0 (not +1.0) for the second point because Filament's
    // perspective projection uses an infinite far plane where ndcZ = +1 has w = 0.
    const double ndcX = (2.0 * a / double(st.w)) - 1.0;
    const double ndcY = 1.0 - (2.0 * b / double(st.h));
    const math::mat4 P =
        st.desk.active ? st.desk.was : st.camera->getProjectionMatrix();
    const math::mat4 invVP = inverse(P * st.camera->getViewMatrix());
    const math::double4 pNear = invVP * math::double4{ndcX, ndcY, -1.0, 1.0};
    const math::double4 pFar = invVP * math::double4{ndcX, ndcY, 0.0, 1.0};
    if (std::fabs(pNear.w) > 1e-9 && std::fabs(pFar.w) > 1e-9) {
      const math::double3 o = pNear.xyz / pNear.w;
      const math::double3 dir = (pFar.xyz / pFar.w) - o;
      const double denom = dot(dir, normal);
      if (std::fabs(denom) > 1e-6) {
        const double tHit = dot(center - o, normal) / denom;
        const math::double3 hit = o + dir * tHit;
        const math::double3 rel = hit - center;
        const double lx = dot(rel, rAxis);
        const double ly = dot(rel, uAxis);
        if (!strcmp(by, "cam_frame")) {
          const double rNow = std::hypot(lx / hw, ly / hh);
          if (!h.from.count(" cf_r0")) {
            h.from[" cf_r0"] = std::max(0.15, rNow);
          }
          const double ratio =
              std::clamp(rNow / std::max(0.15, h.from[" cf_r0"]), 0.05, 50.0);
          const double nextDist =
              std::clamp(was_base("distance") * ratio, 0.05, 100.0);
          ok = tries("distance", nextDist);
        } else {
          const double ang = std::atan2(ly, lx);
          if (!h.from.count(" cf_last")) {
            h.from[" cf_last"] = ang;
            h.from[" cf_acc"] = 0.0;
          }
          const double last = h.from[" cf_last"];
          const double dAng =
              std::atan2(std::sin(ang - last), std::cos(ang - last));
          const double acc = h.from[" cf_acc"] + dAng;
          h.from[" cf_last"] = ang;
          h.from[" cf_acc"] = acc;
          const double rawTo = was_base("rotate") + acc * 360.0 / (double)TAU;
          const double to = even ? std::round(rawTo / 15.0) * 15.0 : rawTo;
          ok = tries("rotate", to);
        }
      }
    }
  } else if (!strcmp(by, "bar")) {
    // Move the layer (plus any descendants or multi-selected bar members) and
    // all their animated keyframes in memory; one undo step commits on release.
    h.from[" bar"] = 1.0;
    if (h.bar_from_start.empty()) {
      h.bar_from_start[h.layer] = was("start");
      for (const int child : doc_under(d, h.layer)) {
        if (!doc_effectively_locked(d, child) && !h.bar_from_start.count(child))
          h.bar_from_start[child] = doc_number(d, child, "start", 0, 0);
      }
    }
    double min_start = 1e18;
    for (const auto& [id, s0] : h.bar_from_start)
      min_start = std::min(min_start, s0);
    h.bar_shift = min_start < 1e17 ? std::max(-min_start, a) : a;
    if (const auto lead = h.bar_from_start.find(h.layer);
        lead != h.bar_from_start.end()) {
      ok = tries("start", std::max(0.0, lead->second + h.bar_shift));
    }
  } else if (!strcmp(by, "head")) {
    const double start = was("start"), lasts = was("duration");
    const double base_end = start + std::max(core::kMinLayerDuration, lasts);
    const double max_start = std::max(0.0, base_end - core::kMinLayerDuration);
    const double to = std::clamp(start + a, 0.0, max_start);
    ok = tries("start", to) &&
         tries("duration", std::max(core::kMinLayerDuration, base_end - to));
    if (const double on = doc_own_clock(d, h.layer, to - start);
        ok && on != 0.0)
      ok = tries("begin", std::max(0.0, was("begin") + on));
  } else if (!strcmp(by, "tail")) {
    const double lasts = std::max(core::kMinLayerDuration, was("duration"));
    const double nextLasts = std::max(core::kMinLayerDuration, lasts + a);
    ok = tries("duration", nextLasts);
    if (const double tailOn = doc_own_clock_tail(d, h.layer, lasts - nextLasts);
        ok && (tailOn != 0.0 || h.from.count("begin")))
      ok = tries("begin", std::max(0.0, was("begin") + tailOn));
  } else if (!strcmp(by, "span")) {
    // Absolute (start, duration) from drag-start snapshot so Dart and C++ never drift.
    // Clear any prior multi-bar `bar_spans` (e.g. releasing Option mid-trim).
    h.bar_spans.clear();
    const double start0 = was("start");
    const double lasts0 = std::max(core::kMinLayerDuration, was("duration"));
    const double next_start = std::max(0.0, a);
    const double next_duration = std::max(core::kMinLayerDuration, b);
    ok = tries("start", next_start) && tries("duration", next_duration);
    const double cutTail = (start0 + lasts0) - (next_start + next_duration);
    if (const double on = doc_own_clock(d, h.layer, next_start - start0) +
                          doc_own_clock_tail(d, h.layer, cutTail);
        ok && (on != 0.0 || h.from.count("begin")))
      ok = tries("begin", std::max(0.0, was("begin") + on));
  } else {
    // `by` is the name of a property. Save its original Base(t) value first so
    // cancellation restores cleanly and multi-layer peers receive Base deltas.
    const double beforeBase = was_base(by);
    // `a` is the value the user sees. Subtract macro and signal pipe
    // contributions so dragging edits Base(t) without double-applying them.
    const double nextVal = doc_signal_own(
        d, h.layer, by, now, doc_macro_own(d, h.layer, by, now, a));
    const bool inherited = is_inherited_prop(by);
    const bool skipLead = inherited && leadHasAncestor;
    ok = skipLead ? true : tries(by, nextVal);
    // Rebuild automatically whenever the layer's recorded build dependencies
    // read this property (or when a mesh shape toggles stroke_width 0 <-> >0).
    const auto needsStrokeToggle = [&](int lid, double prev, double next) {
      const auto it = d.on_stage.shown.find(lid);
      return doc_prop_base(by) == "stroke_width" &&
             ((prev > 0.0) != (next > 0.0)) && it != d.on_stage.shown.end() &&
             it->second.drawn && it->second.drawn->cut;
    };
    bool needsMatch =
        ok && !skipLead && d.stage &&
        (doc_needs_match_for(d, h.layer, by) ||
         needsStrokeToggle(h.layer, beforeBase, nextVal));
    if (ok && !h.peers.empty()) {
      const double delta = nextVal - beforeBase;
      for (auto& p : h.peers) {
        if (inherited && peer_has_held_ancestor(d, h, p.layer)) continue;
        const double pBefore = peer_was_base(p, by);
        const double pNext = pBefore + delta;
        if (peer_tries(p, by, pNext) && d.stage && !needsMatch &&
            (doc_needs_match_for(d, p.layer, by) ||
             needsStrokeToggle(p.layer, pBefore, pNext)))
          needsMatch = true;
      }
    }
    if (needsMatch) ok = doc_match(d), matched = true;
  }
  if (d.stage && !matched) {
    if (g_defer_carry_eval)
      g_carry_eval_deferred = true;
    else
      doc_evaluate(d, now);
  }
  return ok;
}

bool doc_carry_word(Doc& d, const char* name, const char* word) {
  DocHeld& h = d.held;
  if (h.layer < 0) return d.error = "nothing is held", false;
  if (!name || !*name) return d.error = "missing property name", false;
  const char* safe = word ? word : "";
  if (!doc_knows(d, h.layer, name, nullptr, safe)) return false;
  h.said[name] = safe;
  // Match doc_say: setting a solid/gradient fill clears fill_media in preview.
  if (!strcmp(name, "fill") && !doc_word(d, h.layer, "fill_media").empty())
    h.said["fill_media"] = "";
  for (auto& p : h.peers) {
    if (!doc_knows(d, p.layer, name, nullptr, safe)) continue;
    p.said[name] = safe;
    if (!strcmp(name, "fill") && !doc_word(d, p.layer, "fill_media").empty())
      p.said["fill_media"] = "";
  }
  if (d.stage) {
    // Fast path: solid 6-hex fill/stroke on a cut flat_mesh only updates the GPU wash uniform.
    const bool isFill = !strcmp(name, "fill"), isStroke = !strcmp(name, "stroke");
    float rgba[4];
    const bool isHex6 =
        (isFill || isStroke) && parse_hex_rgba(safe, rgba, /*allow_alpha=*/false);
    const filament::math::float3 colour =
        isHex6 ? filament::math::float3{rgba[0], rgba[1], rgba[2]}
               : filament::math::float3{0.f};
    const auto tryRecolor = [&](int lid) {
      if (!isHex6) return false;
      const auto it = d.on_stage.shown.find(lid);
      return it != d.on_stage.shown.end() && it->second.drawn &&
             flat_recolor(it->second.drawn, isStroke, colour);
    };
    bool needsMatch = !tryRecolor(h.layer) && doc_needs_match_for(d, h.layer, name);
    for (const auto& p : h.peers) {
      if (!p.said.count(name)) continue;
      if (!tryRecolor(p.layer) && doc_needs_match_for(d, p.layer, name))
        needsMatch = true;
    }
    if (needsMatch)
      doc_match(d);
    else if (g_defer_carry_eval)
      g_carry_eval_deferred = true;
    else
      doc_evaluate(d, d.stage->now);
  }
  return true;
}

bool doc_carry_effect(Doc& d, const char* file) {
  DocHeld& h = d.held;
  if (h.layer < 0) return d.error = "nothing is held", false;
  // Same rule as doc_fx_say.
  if (doc_word(d, h.layer, "kind") == "camera" &&
      std::filesystem::path(file).extension() != ".am")
    return d.error =
               "a camera takes motions only (it has no picture of its own)",
           false;
  // The leading space marks a key that belongs to the drag itself. Such keys
  // are never written to the document when the drag ends.
  h.said[" effect"] = file;
  return doc_match(d), true;
}

bool doc_pivot(Doc& d, int layer, double ax, double ay) {
  if (!doc_knows(d, layer)) return d.error = "no such layer", false;
  doc_act(d);
  const double now = d.stage ? d.stage->now : 0.0;
  float2 half{0.5f};
  doc_anchor_half(d, layer, &half);
  const double ax0 = doc_literal(d, layer, "anchor_x", now, 0.0),
               ay0 = doc_literal(d, layer, "anchor_y", now, 0.0),
               sx = doc_literal(d, layer, "scale_x", now, 1.0),
               sy = doc_literal(d, layer, "scale_y", now, 1.0),
               sz = doc_literal(d, layer, "size", now, 1.0);
  const auto rot = [&](const char* nm, math::double3 axis) {
    return math::mat4::rotation(
        doc_literal(d, layer, nm, now, 0.0) * (double)TAU / 360.0, axis);
  };
  const math::mat4 L = rot("rotate", {0, 0, 1}) * rot("rotate_y", {0, 1, 0}) *
                       rot("rotate_x", {1, 0, 0}) *
                       math::mat4::scaling(math::double3{sz * sx, sz * sy, sz});
  const math::double3 da{(ax - ax0) * half.x, (ay - ay0) * half.y, 0.0},
      dp = L.upperLeft() * da;
  const double x0 = doc_literal(d, layer, "x", now, 0.0),
               y0 = doc_literal(d, layer, "y", now, 0.0),
               z0 = doc_literal(d, layer, "z", now, 0.0);
  const bool ok = doc_set(d, layer, "anchor_x", ax) &&
                  doc_set(d, layer, "anchor_y", ay) &&
                  doc_set(d, layer, "x", x0 + dp.x) &&
                  doc_set(d, layer, "y", y0 + dp.y) &&
                  (std::fabs(dp.z) <= 1e-9 || doc_set(d, layer, "z", z0 + dp.z));
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

}  // namespace motolii
