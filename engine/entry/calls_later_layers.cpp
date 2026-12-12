// Layer, document, preset, mark, history, and stage/window commands for motolii_later.
#include "entry/calls_later_internal.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <sstream>
#include <string>
#include <vector>

#include "document/cards.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/elements.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/paths.h"
#include "document/edit/presets.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/expressions.h"
#include "document/scripts/recipes.h"
#include "document/undo.h"
#include "entry/motolii_handle.h"
#include "entry/render_thread.h"
#include "entry/snapshot.h"
#include "entry/window.h"

namespace motolii {
namespace {

int handle_say(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_say(doc(ctx.m), ctx.layer, ctx.name.c_str(),
                                     ctx.word.c_str()));
}

// word "last_added" resolves to the layer the last add made.
int handle_set(LaterContext& ctx) {
  return changes(
      ctx.m, (int)doc_set(
                 doc(ctx.m), ctx.layer, ctx.name.c_str(),
                 ctx.word == "last_added"
                     ? ctx.m->later.last_added
                     : doc_macro_own(doc(ctx.m), ctx.layer, ctx.name.c_str(),
                                     doc(ctx.m).stage ? doc(ctx.m).stage->now
                                                      : 0.0,
                                     ctx.number)));
}

int handle_undo(LaterContext& ctx) { return (int)doc_undo(doc(ctx.m)); }

int handle_redo(LaterContext& ctx) { return (int)doc_redo(doc(ctx.m)); }

int handle_jump_history(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)doc_jump_history(doc(ctx.m), (int)std::llround(ctx.number)));
}

// number: <0 rollback, 1 begin, 0 end.
int handle_together(LaterContext& ctx) {
  const int ok =
      ctx.number < 0.0
          ? (ctx.m->d->act.depth
                 ? (ctx.m->d->act.ok = false, (void)doc_acted(*ctx.m->d),
                    ctx.m->revision.fetch_add(1, std::memory_order_release),
                    snapshot_update(ctx.m), snapshot_time(ctx.m), 1)
                 : 0)
      : ctx.number != 0.0
          ? (doc_act(*ctx.m->d), ctx.m->d->act.together = true, 1)
          : (ctx.m->d->act.depth ? (int)doc_acted(*ctx.m->d) : 0);
  if (!ctx.m->d->act.depth) {
    ctx.m->d->act.together = false;
    if (ctx.number == 0.0 && ok)
      ctx.m->revision.fetch_add(1, std::memory_order_release),
          snapshot_update(ctx.m), snapshot_time(ctx.m);
  }
  return ok;
}

// .psd/.psb files expand into layered image groups.
int handle_add(LaterContext& ctx) {
  const std::string ext =
      std::filesystem::path(ctx.word).extension().generic_string();
  const bool isPsd = ctx.name.empty() &&
                     (ext == ".psd" || ext == ".PSD" ||
                      ext == ".psb" || ext == ".PSB");
  return ctx.m->later.last_added = changes(
             ctx.m, isPsd ? doc_psd_import(doc(ctx.m), ctx.word.c_str())
                          : doc_add(doc(ctx.m), ctx.name.c_str(),
                                    ctx.word.c_str()));
}

int handle_create(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_make(doc(ctx.m), ctx.word.c_str()));
}

int handle_duplicate(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_copy_above(doc(ctx.m), ctx.layer, ctx.number));
}

int handle_split(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_split(doc(ctx.m), ctx.layer, ctx.number));
}

int handle_extract(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_extract(doc(ctx.m)));
}

int handle_align(LaterContext& ctx) {
  std::istringstream in(ctx.word);
  std::string how;
  in >> how;
  std::vector<int> layers;
  for (int t; in >> t;) layers.push_back(t);
  return changes(ctx.m, (int)doc_align(doc(ctx.m), layers, how));
}

// Also flips keyframes.
int handle_flip(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_value_by(
                            doc(ctx.m), ctx.layer,
                            ctx.word == "y" ? "scale_y" : "scale_x", 0, -1));
}

int handle_reset(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_reset(doc(ctx.m), ctx.layer, ctx.word));
}

int handle_fit(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_fit(doc(ctx.m), ctx.layer, ctx.word));
}

// word: "ax ay" (in -1..1).
int handle_pivot(LaterContext& ctx) {
  double ax = 0.0, ay = 0.0;
  std::istringstream in(ctx.word);
  if (in >> ax >> ay)
    return changes(ctx.m, (int)doc_pivot(doc(ctx.m), ctx.layer, ax, ay));
  return 0;
}

// View-only pre-comp focus under the neutral front camera (layer <= 0 exits).
int handle_isolate(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  d.isolated_group =
      (ctx.layer > 0 && doc_knows(d, ctx.layer)) ? ctx.layer : 0;
  if (d.stage) doc_evaluate(d, d.stage->now);
  ctx.m->render_thread.changed = true;
  ctx.m->revision.fetch_add(1, std::memory_order_release);
  snapshot_update(ctx.m);
  snapshot_time(ctx.m);
  return 1;
}

int handle_copy(LaterContext& ctx) {
  return (int)doc_preset_save(doc(ctx.m), ctx.layer, ctx.word.c_str(), true);
}

int handle_paste(LaterContext& ctx) {
  return ctx.m->later.last_added = changes(
             ctx.m, doc_preset_paste(doc(ctx.m), ctx.word.c_str(), ctx.number));
}

int handle_copy_style(LaterContext& ctx) {
  return (int)doc_preset_save(doc(ctx.m), ctx.layer, ctx.word.c_str(), false,
                              ctx.name);
}

int handle_paste_style(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)doc_preset_put(doc(ctx.m), ctx.layer, ctx.word.c_str()));
}

int handle_keep_preset(LaterContext& ctx) {
  return (int)doc_preset_keep(doc(ctx.m), ctx.layer, ctx.word, ctx.name);
}

int handle_keep_element(LaterContext& ctx) {
  return (int)doc_element_keep(doc(ctx.m), ctx.layer, ctx.word);
}

int handle_element(LaterContext& ctx) {
  return ctx.m->later.last_added = changes(
             ctx.m, doc_element_add(doc(ctx.m), ctx.word.c_str(), ctx.number));
}

int handle_follow_elements(LaterContext& ctx) {
  return changes(ctx.m, doc_elements_follow(doc(ctx.m))) >= 0;
}

int handle_remove(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_remove(doc(ctx.m), ctx.layer));
}

int handle_mark(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)doc_mark(doc(ctx.m), ctx.number, ctx.word.c_str()));
}

// word: color 1-16 or 0 for none.
int handle_mark_colour(LaterContext& ctx) {
  return changes(
      ctx.m,
      (int)doc_mark_colour(doc(ctx.m), ctx.number, std::atoi(ctx.word.c_str())));
}

// word "off" removes the guide.
int handle_guide(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_guide(doc(ctx.m), ctx.name.c_str(), ctx.number,
                                       ctx.word != "off"));
}

// number: start, word: end (or "auto"/empty/<=0 to clear back to auto-end).
int handle_work(LaterContext& ctx) {
  if (ctx.word.empty() || ctx.word == "auto")
    return changes(ctx.m, (int)doc_work_clear(doc(ctx.m)));
  const double end = std::atof(ctx.word.c_str());
  if (end <= 0.0 && ctx.number <= 0.0)
    return changes(ctx.m, (int)doc_work_clear(doc(ctx.m)));
  return changes(ctx.m, (int)doc_work_is(doc(ctx.m), ctx.number, end));
}

// Not an undo step (see doc_setting).
int handle_setting(LaterContext& ctx) {
  return (int)doc_setting(doc(ctx.m), ctx.name.c_str(), ctx.word.c_str());
}

int handle_size(LaterContext& ctx) {
  int wide = 0, high = 0;
  if (std::sscanf(ctx.word.c_str(), "%d %d", &wide, &high) != 2) {
    ctx.m->d->error =
        "a stage is from 16 to 8192 points each way, an even number of them";
    return 0;
  }
  char* say = doc_size_words(wide, high);
  // 16–8192 points each way, even (see doc_size_words).
  return say ? changes(ctx.m, (int)doc_change(*ctx.m->d, say))
             : (ctx.m->d->error =
                    "a stage is from 16 to 8192 points each way, an even "
                    "number of them",
                0);
}

int handle_raise(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_raise(doc(ctx.m), ctx.layer, (int)ctx.number));
}

int handle_sequence(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_sequence(doc(ctx.m), ctx.number, RATE));
}

int handle_snapshot_check(LaterContext& ctx) {
  ctx.said = snapshot_stale(ctx.m);
  return 1;
}

int handle_live(LaterContext& ctx) { return live_is(ctx.m); }

// layer: picked, number: under pointer.
int handle_pick(LaterContext& ctx) {
  return pick_is(ctx.m, ctx.layer, (int)ctx.number);
}

// word: space-separated layer ids to track in previews.
int handle_watch(LaterContext& ctx) {
  ctx.m->window.watched.clear();
  std::istringstream in(ctx.word);
  for (int t; in >> t;) ctx.m->window.watched.insert(t);
  // Snapshot now, don't wait for the next preview cycle.
  snapshot_time(ctx.m);
  return 1;
}

// word: "w h x y scale point".
int handle_desk(LaterContext& ctx) {
  int dw = 0, dh = 0;
  double x = 0.0, y = 0.0, sc = 0.0, pt = 0.0;
  if (std::sscanf(ctx.word.c_str(), "%d %d %lf %lf %lf %lf", &dw, &dh, &x, &y,
                  &sc, &pt) < 2)
    return 0;
  return desk_is(ctx.m, dw, dh, x, y, sc, pt);
}

// word: space-separated `key=value` tokens for Skia Stage overlay state.
int handle_desk_overlay(LaterContext& ctx) {
  auto& ov = ctx.m->window.overlay;
  WindowState::DeskOverlay next{};
  std::istringstream in(ctx.word);
  std::string tok;
  while (in >> tok) {
    const size_t eq = tok.find('=');
    if (eq == std::string::npos) continue;
    const std::string k = tok.substr(0, eq);
    const std::string v = tok.substr(eq + 1);
    if (k == "grid") {
      next.grid = (v == "1");
    } else if (k == "safe") {
      next.safe = (v == "1");
    } else if (k == "pivots") {
      next.pivots = (v == "1");
    } else if (k == "edit") {
      next.editPath = (v == "1");
    } else if (k == "cammode") {
      next.camMode = (v == "1");
    } else if (k == "parent") {
      next.parent = std::atoi(v.c_str());
    } else if (k == "lock") {
      next.lockTarget = std::atoi(v.c_str());
    } else if (k == "camhover") {
      next.camHover = std::atoi(v.c_str());
    } else if (k == "many") {
      std::istringstream ms(v);
      std::string item;
      while (std::getline(ms, item, ',')) {
        if (!item.empty()) next.many.push_back(std::atoi(item.c_str()));
      }
    } else if (k == "crop") {
      if (std::sscanf(v.c_str(), "%f,%f,%f,%f", &next.crop[0], &next.crop[1],
                      &next.crop[2], &next.crop[3]) == 4) {
        next.hasCrop = true;
      }
    } else if (k == "lasso") {
      if (std::sscanf(v.c_str(), "%f,%f,%f,%f", &next.lasso[0], &next.lasso[1],
                      &next.lasso[2], &next.lasso[3]) == 4) {
        next.hasLasso = true;
      }
    } else if (k == "snapx") {
      next.hasSnapX = true;
      next.snapX = (float)std::atof(v.c_str());
    } else if (k == "snapy") {
      next.hasSnapY = true;
      next.snapY = (float)std::atof(v.c_str());
    } else if (k == "grip") {
      next.grip = v;
      for (char& ch : next.grip)
        if (ch == '_') ch = ' ';
    }
  }
  const bool same =
      ov.grid == next.grid && ov.safe == next.safe &&
      ov.pivots == next.pivots && ov.editPath == next.editPath &&
      ov.camMode == next.camMode &&
      ov.parent == next.parent && ov.lockTarget == next.lockTarget &&
      ov.camHover == next.camHover && ov.many == next.many &&
      ov.hasCrop == next.hasCrop &&
      (!ov.hasCrop || std::memcmp(ov.crop, next.crop, sizeof(ov.crop)) == 0) &&
      ov.hasLasso == next.hasLasso &&
      (!ov.hasLasso ||
       std::memcmp(ov.lasso, next.lasso, sizeof(ov.lasso)) == 0) &&
      ov.hasSnapX == next.hasSnapX &&
      (!ov.hasSnapX || ov.snapX == next.snapX) &&
      ov.hasSnapY == next.hasSnapY &&
      (!ov.hasSnapY || ov.snapY == next.snapY) && ov.grip == next.grip;
  if (!same) {
    ov = std::move(next);
    if (ctx.m->s && ctx.m->s->desk.w > 0) ctx.m->render_thread.changed = true;
  }
  return 1;
}

// word: non-empty when Camera View is open.
int handle_camera_view(LaterContext& ctx) {
  ctx.m->window.second = !ctx.word.empty();
  ctx.m->render_thread.changed = true;
  return 1;
}

// Empty word selects the project's camera.
int handle_view_camera(LaterContext& ctx) {
  return view_camera_is(ctx.m, ctx.word.c_str());
}

int handle_stage_alpha(LaterContext& ctx) {
  const bool on = ctx.number != 0.0;
  if (ctx.m->s) {
    ctx.m->s->transparentStage = on;
    ctx.m->s->view->setBlendMode(on ? filament::View::BlendMode::TRANSLUCENT
                                    : filament::View::BlendMode::OPAQUE);
    doc_evaluate(*ctx.m->d, ctx.m->s->now);
  }
  ctx.m->render_thread.changed = true;
  return 1;
}

constexpr const char* kEaseInOut = "Bezier 0.42 0 0.58 1";

bool camera_target_has_cycle(Doc& d, int cam, int targetId, double now) {
  int cur = targetId;
  for (int hop = 0; hop < 16 && cur > 0; ++hop) {
    if (cur == cam) return true;
    const int p = (int)std::llround(doc_number(d, cur, "parent", 0.0, 0.0));
    if (p == cam) return true;
    if (doc_word(d, cur, "kind") == "camera") {
      const int t = (int)std::llround(doc_number(d, cur, "target", now, 0.0));
      if (t == cam) return true;
      cur = t > 0 ? t : p;
    } else {
      cur = p;
    }
  }
  return false;
}

filament::math::double3 to_parent_delta(Doc& d, int layer, double now,
                                        filament::math::double3 worldDelta) {
  const filament::math::mat3 above = doc_above(d, layer, now).upperLeft();
  const double det = dot(above[0], cross(above[1], above[2]));
  return std::fabs(det) > 1e-9 ? (inverse(above) * worldDelta) : worldDelta;
}

filament::math::double3 to_parent_point(Doc& d, int layer, double now,
                                        filament::math::double3 worldPt) {
  const filament::math::mat4 above = doc_above(d, layer, now);
  const filament::math::mat3 up = above.upperLeft();
  const double det = dot(up[0], cross(up[1], up[2]));
  return std::fabs(det) > 1e-9
             ? (inverse(above) * filament::math::double4{worldPt, 1.0}).xyz
             : worldPt;
}

double to_base_prop(Doc& d, int layer, const char* prop, double now,
                    double desired) {
  return doc_signal_own(d, layer, prop, now,
                        doc_macro_own(d, layer, prop, now, desired));
}

bool put_preserve_t0(Doc& d, int layer, const char* prop, double now,
                     double val, bool forceKey,
                     const char* explicitEasing = nullptr) {
  const bool hadKeys = doc_keys(d, layer, prop) > 0;
  if (!hadKeys && !forceKey && !d.keying.on) {
    return doc_set(d, layer, prop, val);
  }
  if (!hadKeys && now > 1e-6) {
    const double prevStatic =
        doc_number(d, layer, prop, 0.0, doc_usual_on(d, layer, prop));
    if (!doc_write_key(d, layer, prop, 0.0, prevStatic, "Hold", false))
      return false;
  }
  return doc_write_key(d, layer, prop, now, val, explicitEasing, false);
}

bool prop_has_replace_signal(Doc& d, int layer, const char* prop) {
  const std::string sig = doc_word(d, layer, "signals");
  if (sig.empty()) return false;
  std::istringstream in(sig);
  std::string line;
  while (std::getline(in, line)) {
    std::istringstream ls(line);
    std::string p;
    if (!(ls >> p) || p != prop) continue;
    std::string tok;
    bool muted = false;
    bool replace = false;
    while (ls >> tok) {
      if (tok == "muted=1" || tok == "mute=1") muted = true;
      if (tok == "mode=replace" || tok == "replace") replace = true;
    }
    if (!muted && replace) return true;
  }
  return false;
}

void decompose_yxz(const filament::math::mat3& m, double& rxDeg, double& ryDeg,
                   double& rzDeg) {
  const double sinX = std::clamp(-m[2].y, -1.0, 1.0);
  const double rx = std::asin(sinX);
  const double cosX = std::cos(rx);
  double ry = 0.0, rz = 0.0;
  if (std::fabs(cosX) > 1e-5) {
    ry = std::atan2(m[2].x, m[2].z);
    rz = std::atan2(m[0].y, m[1].y);
  } else {
    ry = std::atan2(-m[0].z, m[0].x);
    rz = 0.0;
  }
  constexpr double kRadToDeg = 180.0 / 3.14159265358979323846;
  rxDeg = rx * kRadToDeg;
  ryDeg = ry * kRadToDeg;
  rzDeg = rz * kRadToDeg;
}

// Bakes a one-shot camera pan onto x/y/z toward `targetId`'s world position at
// `now`, using an ordinary `Ease In-Out` keyframe pair (`duration` sec, default
// 0.4 s; 0 = instant cut) so the camera stays free without locking onto the
// target. Word format: "<targetId> [durationSec]".
int handle_camera_frame_layer(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  const int cam = ctx.layer;
  if (cam <= 0 || doc_word(d, cam, "kind") != "camera") return 0;
  if (doc_effectively_locked(d, cam)) {
    d.error = "Camera layer is locked";
    return 0;
  }
  int targetId = 0;
  double duration = 0.4;
  std::istringstream in(ctx.word);
  if (!(in >> targetId) || targetId <= 0 || targetId == cam ||
      !doc_knows(d, targetId)) {
    d.error = "Invalid layer to frame";
    return 0;
  }
  in >> duration;
  duration = std::clamp(duration, 0.0, 10.0);
  if (doc_word(d, targetId, "space") == "2d") {
    d.error = "2D layers stay pinned to the screen and cannot be framed";
    return 0;
  }
  const double now = ctx.m->playback.now;
  const filament::math::double3 targetWorld =
      (doc_place(d, targetId, now) * filament::math::double4{0, 0, 0, 1}).xyz;
  const filament::math::double3 anchor = doc_camera_target_anchor(d, cam, now);
  const filament::math::double3 desiredLocal =
      to_parent_point(d, cam, now, targetWorld - anchor);
  const double tx = to_base_prop(d, cam, "x", now, desiredLocal.x);
  const double ty = to_base_prop(d, cam, "y", now, desiredLocal.y);
  const double tz = to_base_prop(d, cam, "z", now, desiredLocal.z);
  const bool anyKeyed = doc_keys(d, cam, "x") > 0 ||
                        doc_keys(d, cam, "y") > 0 ||
                        doc_keys(d, cam, "z") > 0;
  const bool doPan = duration > 1e-4 && (now > 1e-4 || anyKeyed);
  doc_act(d);
  bool ok = true;
  if (doPan) {
    const double t0 = std::max(0.0, now - duration);
    const double curVals[3] = {
        to_base_prop(d, cam, "x", t0, doc_number(d, cam, "x", t0, 0.0)),
        to_base_prop(d, cam, "y", t0, doc_number(d, cam, "y", t0, 0.0)),
        to_base_prop(d, cam, "z", t0, doc_number(d, cam, "z", t0, 0.0))};
    const double dstVals[3] = {tx, ty, tz};
    const char* props[3] = {"x", "y", "z"};
    for (int i = 0; i < 3 && ok; ++i) {
      if (doc_keys(d, cam, props[i]) == 0 && t0 > 1e-6) {
        const double st0 = doc_number(d, cam, props[i], 0.0, 0.0);
        ok = ok && doc_write_key(d, cam, props[i], 0.0, st0, "Hold", false);
      }
      if (now - t0 > 1e-4) {
        ok = ok &&
             doc_write_key(d, cam, props[i], t0, curVals[i], kEaseInOut, false);
      }
      ok = ok &&
           doc_write_key(d, cam, props[i], now, dstVals[i], nullptr, false);
    }
  } else {
    ok = put_preserve_t0(d, cam, "x", now, tx, anyKeyed) &&
         put_preserve_t0(d, cam, "y", now, ty, anyKeyed) &&
         put_preserve_t0(d, cam, "z", now, tz, anyKeyed);
  }
  if (!ok) d.act.ok = false;
  ok = doc_acted(d) && ok;
  return changes(ctx.m, (int)ok);
}

// Locks camera `cam` onto `targetId` (Z-target). Defaults to `keep_framing`
// (zero visual jump); pass `"<targetId> center"` to snap offset to (0,0,0).
int handle_camera_lock_target(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  const int cam = ctx.layer;
  if (cam <= 0 || doc_word(d, cam, "kind") != "camera") return 0;
  if (doc_effectively_locked(d, cam)) {
    d.error = "Camera layer is locked";
    return 0;
  }
  int targetId = 0;
  std::string mode;
  std::istringstream in(ctx.word);
  if (!(in >> targetId) || targetId <= 0 || !doc_knows(d, targetId)) {
    d.error = "Invalid target layer";
    return 0;
  }
  in >> mode;
  const double now = ctx.m->playback.now;
  if (targetId == cam || camera_target_has_cycle(d, cam, targetId, now)) {
    d.error = "Cannot track self or a circular camera target";
    return 0;
  }
  if (doc_word(d, targetId, "space") == "2d") {
    d.error = "2D layers stay pinned to the screen and cannot be tracked";
    return 0;
  }
  const bool keepFraming = (mode != "center");
  double nx = 0.0, ny = 0.0, nz = 0.0;
  if (keepFraming) {
    const DocViewCamera cur = doc_view_camera_of(d, cam, now);
    const filament::math::double3 newAnchor =
        (doc_place(d, targetId, now) * filament::math::double4{0, 0, 0, 1}).xyz;
    const filament::math::double3 local =
        to_parent_point(d, cam, now, cur.look - newAnchor);
    nx = to_base_prop(d, cam, "x", now, local.x);
    ny = to_base_prop(d, cam, "y", now, local.y);
    nz = to_base_prop(d, cam, "z", now, local.z);
  }
  const bool syncKeys = d.keying.on || doc_keys(d, cam, "target") > 0 ||
                        doc_keys(d, cam, "x") > 0 ||
                        doc_keys(d, cam, "y") > 0 ||
                        doc_keys(d, cam, "z") > 0;
  doc_act(d);
  bool ok =
      put_preserve_t0(d, cam, "target", now, (double)targetId, syncKeys,
                      "Hold") &&
      put_preserve_t0(d, cam, "x", now, nx, syncKeys) &&
      put_preserve_t0(d, cam, "y", now, ny, syncKeys) &&
      put_preserve_t0(d, cam, "z", now, nz, syncKeys);
  if (!ok) d.act.ok = false;
  ok = doc_acted(d) && ok;
  return changes(ctx.m, (int)ok);
}

// Releases a camera's Z-target without jumping by converting the target's exact
// world-space anchor into the camera's parent space and baking it into x/y/z.
int handle_camera_release_target(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  const int cam = ctx.layer;
  if (cam <= 0 || doc_word(d, cam, "kind") != "camera") return 0;
  if (doc_effectively_locked(d, cam)) {
    d.error = "Camera layer is locked";
    return 0;
  }
  const double now = ctx.m->playback.now;
  const filament::math::double3 anchor = doc_camera_target_anchor(d, cam, now);
  const filament::math::double3 delta = to_parent_delta(d, cam, now, anchor);
  const double cx = doc_number(d, cam, "x", now, 0.0);
  const double cy = doc_number(d, cam, "y", now, 0.0);
  const double cz = doc_number(d, cam, "z", now, 0.0);
  const double nx = to_base_prop(d, cam, "x", now, cx + delta.x);
  const double ny = to_base_prop(d, cam, "y", now, cy + delta.y);
  const double nz = to_base_prop(d, cam, "z", now, cz + delta.z);
  const bool syncKeys = d.keying.on || doc_keys(d, cam, "target") > 0 ||
                        doc_keys(d, cam, "x") > 0 ||
                        doc_keys(d, cam, "y") > 0 ||
                        doc_keys(d, cam, "z") > 0;
  doc_act(d);
  bool ok = put_preserve_t0(d, cam, "x", now, nx, syncKeys) &&
            put_preserve_t0(d, cam, "y", now, ny, syncKeys) &&
            put_preserve_t0(d, cam, "z", now, nz, syncKeys) &&
            put_preserve_t0(d, cam, "target", now, 0.0, syncKeys, "Hold");
  if (!ok) d.act.ok = false;
  ok = doc_acted(d) && ok;
  return changes(ctx.m, (int)ok);
}

// Aligns camera `cam` to match the current Edit View (working camera) angle,
// distance (adjusted for focal length), and focus point (preserving Z-target
// offset rather than zeroing it) with parent-rotation-aware Y-X-Z decomposition.
int handle_camera_align_to_view(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  const int cam = ctx.layer;
  if (cam <= 0 || doc_word(d, cam, "kind") != "camera") return 0;
  if (doc_effectively_locked(d, cam)) {
    d.error = "Camera layer is locked";
    return 0;
  }
  if (!d.working_camera.asked) {
    d.error = "Switch to Edit View first to Match View";
    return 0;
  }
  for (const char* prop :
       {"rotate_x", "rotate_y", "rotate", "distance", "x", "y", "z"}) {
    if (prop_has_replace_signal(d, cam, prop)) {
      d.error =
          std::string("Cannot Match View while a Replace signal drives ") +
          prop;
      return 0;
    }
  }
  const double now = ctx.m->playback.now;
  const filament::math::mat4 workRot =
      filament::math::mat4::rotation(
          d.working_camera.position[0] * (double)TAU / 360.0,
          filament::math::double3{0, 1, 0}) *
      filament::math::mat4::rotation(
          d.working_camera.position[1] * (double)TAU / 360.0,
          filament::math::double3{1, 0, 0});
  const filament::math::mat3 parentR =
      doc_camera_parent_rot(d, cam, now).upperLeft();
  const filament::math::mat3 localM = transpose(parentR) * workRot.upperLeft();
  double rx = 0.0, ry = 0.0, rz = 0.0;
  decompose_yxz(localM, rx, ry, rz);
  const double focal =
      std::max(1.0, doc_number(d, cam, "focal_length", now, 45.0));
  const double nextDist =
      std::clamp(d.working_camera.position[2] * (focal / 45.0), 0.05, 100.0);
  const filament::math::double3 workFocus{d.working_camera.focus[0],
                                          d.working_camera.focus[1],
                                          d.working_camera.focus[2]};
  const filament::math::double3 anchor = doc_camera_target_anchor(d, cam, now);
  const filament::math::double3 localPos =
      to_parent_point(d, cam, now, workFocus - anchor);
  doc_act(d);
  bool ok = doc_put(d, cam, "rotate_x", now,
                    to_base_prop(d, cam, "rotate_x", now, rx)) &&
            doc_put(d, cam, "rotate_y", now,
                    to_base_prop(d, cam, "rotate_y", now, ry)) &&
            doc_put(d, cam, "rotate", now,
                    to_base_prop(d, cam, "rotate", now, rz)) &&
            doc_put(d, cam, "distance", now,
                    to_base_prop(d, cam, "distance", now, nextDist)) &&
            doc_put(d, cam, "x", now,
                    to_base_prop(d, cam, "x", now, localPos.x)) &&
            doc_put(d, cam, "y", now,
                    to_base_prop(d, cam, "y", now, localPos.y)) &&
            doc_put(d, cam, "z", now,
                    to_base_prop(d, cam, "z", now, localPos.z));
  if (!ok) d.act.ok = false;
  ok = doc_acted(d) && ok;
  return changes(ctx.m, (int)ok);
}

// Adds a new camera stacked above existing cameras starting at `now` with the
// current production camera's framing and an automatic `opacity` fade-in
// (`duration` sec, default 0.4 s) for Cinemachine-style camera blending.
int handle_camera_add_follow(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  const int targetId = ctx.layer;
  if (targetId > 0) {
    if (!doc_knows(d, targetId)) {
      d.error = "Invalid target layer";
      return 0;
    }
    if (doc_word(d, targetId, "space") == "2d") {
      d.error = "2D layers stay pinned to the screen and cannot be tracked";
      return 0;
    }
  }
  const double now = ctx.m->playback.now;
  const double fadeDur =
      ctx.number > 0.0 ? std::clamp(ctx.number, 0.0, 10.0) : 0.4;
  const int w = ctx.m->s ? (int)ctx.m->s->w : 1920;
  const int h = ctx.m->s ? (int)ctx.m->s->h : 1080;
  const DocCameraFrame cur = doc_blended_camera_of(d, now, w, h);
  double rx = 0.0, ry = 0.0, rz = 0.0;
  decompose_yxz(cur.round.upperLeft(), rx, ry, rz);
  const double focal =
      std::clamp(12.0 / std::max(1e-4, std::tan(0.5 * cur.fov)), 1.0, 400.0);
  const bool centerTarget = (ctx.word == "center");
  filament::math::double3 pos = cur.look;
  if (targetId > 0) {
    if (centerTarget) {
      pos = filament::math::double3{0.0};
    } else {
      const filament::math::double3 targetWorld =
          (doc_place(d, targetId, now) * filament::math::double4{0, 0, 0, 1})
              .xyz;
      pos = cur.look - targetWorld;
    }
  }
  doc_act(d);
  const int made = doc_add(d, "camera", "camera");
  bool ok = made > 0;
  if (ok) {
    if (now > 1e-4) ok = ok && doc_set(d, made, "start", now);
    ok = ok && doc_set(d, made, "x", pos.x) && doc_set(d, made, "y", pos.y) &&
         doc_set(d, made, "z", pos.z) && doc_set(d, made, "rotate_x", rx) &&
         doc_set(d, made, "rotate_y", ry) && doc_set(d, made, "rotate", rz) &&
         doc_set(d, made, "distance", cur.far) &&
         doc_set(d, made, "focal_length", focal) &&
         doc_set(d, made, "shift_x", cur.shift.x) &&
         doc_set(d, made, "shift_y", cur.shift.y);
    if (cur.ortho) ok = ok && doc_say(d, made, "projection", "orthographic");
    if (cur.aperture > 0.0)
      ok = ok && doc_set(d, made, "aperture", cur.aperture);
    if (cur.focus > 0.0) ok = ok && doc_set(d, made, "focus", cur.focus);
    if (std::fabs(cur.blurLevel - 1.0) > 1e-6)
      ok = ok && doc_set(d, made, "blur_level", cur.blurLevel);
    if (targetId > 0) {
      ok = ok && doc_set(d, made, "target", (double)targetId);
      const std::string tName = doc_name(d, targetId);
      if (!tName.empty())
        ok = ok && doc_say(d, made, "name", ("Follow " + tName).c_str());
    }
    if (fadeDur > 1e-4) {
      ok = ok &&
           doc_write_key(d, made, "opacity", now, 0.0, kEaseInOut, false) &&
           doc_write_key(d, made, "opacity", now + fadeDur, 1.0, nullptr,
                         false);
    }
  }
  if (!ok) d.act.ok = false;
  ok = doc_acted(d) && ok;
  return ctx.m->later.last_added = changes(ctx.m, ok ? made : 0);
}

constexpr LaterEntry kLayerHandlers[] = {
    {"say", handle_say},
    {"set", handle_set},
    {"undo", handle_undo},
    {"redo", handle_redo},
    {"jump_history", handle_jump_history},
    {"together", handle_together},
    {"add", handle_add},
    {"create", handle_create},
    {"duplicate", handle_duplicate},
    {"split", handle_split},
    {"extract", handle_extract},
    {"align", handle_align},
    {"flip", handle_flip},
    {"reset", handle_reset},
    {"fit", handle_fit},
    {"pivot", handle_pivot},
    {"isolate", handle_isolate},
    {"copy", handle_copy},
    {"paste", handle_paste},
    {"copy_style", handle_copy_style},
    {"paste_style", handle_paste_style},
    {"keep_preset", handle_keep_preset},
    {"keep_element", handle_keep_element},
    {"element", handle_element},
    {"follow_elements", handle_follow_elements},
    {"remove", handle_remove},
    {"mark", handle_mark},
    {"mark_colour", handle_mark_colour},
    {"guide", handle_guide},
    {"work", handle_work},
    {"setting", handle_setting},
    {"size", handle_size},
    {"raise", handle_raise},
    {"sequence", handle_sequence},
    {"snapshot_check", handle_snapshot_check, false},
    {"live", handle_live},
    {"pick", handle_pick, false},
    {"watch", handle_watch, false},
    {"desk", handle_desk},
    {"desk_overlay", handle_desk_overlay, false},
    {"camera_view", handle_camera_view},
    {"view_camera", handle_view_camera},
    {"camera_frame_layer", handle_camera_frame_layer},
    {"camera_lock_target", handle_camera_lock_target},
    {"camera_release_target", handle_camera_release_target},
    {"camera_align_to_view", handle_camera_align_to_view},
    {"camera_add_follow", handle_camera_add_follow},
    {"stage_alpha", handle_stage_alpha},
};

}  // namespace

std::span<const LaterEntry> later_layer_handlers() { return kLayerHandlers; }

}  // namespace motolii
