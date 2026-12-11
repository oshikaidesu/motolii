// Layer, document, preset, mark, history, and stage/window commands for motolii_later.
#include "entry/calls_later_internal.h"

#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <sstream>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/elements.h"
#include "document/edit/hold.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/paths.h"
#include "document/edit/presets.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/evaluate.h"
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

int handle_history(LaterContext& ctx) {
  ctx.said = doc_history_json(doc(ctx.m));
  return 1;
}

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

int handle_psd(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_psd_import(doc(ctx.m), ctx.word.c_str()));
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
  std::sscanf(ctx.word.c_str(), "%d %d", &wide, &high);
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
  std::sscanf(ctx.word.c_str(), "%d %d %lf %lf %lf %lf", &dw, &dh, &x, &y, &sc,
              &pt);
  return desk_is(ctx.m, dw, dh, x, y, sc, pt);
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

constexpr LaterEntry kLayerHandlers[] = {
    {"say", handle_say},
    {"set", handle_set},
    {"undo", handle_undo},
    {"redo", handle_redo},
    {"history", handle_history, false},
    {"jump_history", handle_jump_history},
    {"together", handle_together},
    {"add", handle_add},
    {"psd", handle_psd},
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
    {"camera_view", handle_camera_view},
    {"view_camera", handle_view_camera},
    {"stage_alpha", handle_stage_alpha},
};

}  // namespace

std::span<const LaterEntry> later_layer_handlers() { return kLayerHandlers; }

}  // namespace motolii
