// Effects, strokes, paths/drawing, and script/adapter commands for motolii_later.
#include "entry/calls_later_internal.h"

#include <atomic>
#include <cmath>
#include <cstdio>
#include <string>

#include "document/cards.h"
#include "document/document.h"
#include "document/edit/fx_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/paths.h"
#include "document/edit/stroke_put.h"
#include "document/scripts/import_adapter.h"
#include "document/scripts/scripts.h"
#include "entry/motolii_handle.h"
#include "entry/snapshot.h"
#include "entry/window.h"

namespace motolii {
namespace {

int handle_effect(LaterContext& ctx) {
  return changes(
      ctx.m, (int)doc_effect(doc(ctx.m), ctx.layer, ctx.name.c_str(), ctx.number));
}

// Toggles an effect. A transition runs from now.
int handle_fx_file(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_fx_file(doc(ctx.m), ctx.layer,
                                         ctx.word.c_str(), ctx.m->playback.now));
}

int handle_fx_out(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)doc_fx_out(doc(ctx.m), ctx.layer, ctx.word.c_str()));
}

int handle_fx_visible(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)doc_fx_eye(doc(ctx.m), ctx.layer, ctx.word.c_str()));
}

// number: places to move (positive = up).
int handle_fx_move(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_fx_move(doc(ctx.m), ctx.layer, ctx.word.c_str(),
                                         (int)std::lround(ctx.number)));
}

int handle_fx_duplicate(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)!doc_fx_duplicate(doc(ctx.m), ctx.layer, ctx.word).empty());
}

// Each slot is keyed by a 6-hex id so a layer can have several strokes.
int handle_stroke_add(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_stroke_add(doc(ctx.m), ctx.layer));
}

int handle_stroke_out(LaterContext& ctx) {
  return changes(ctx.m,
                 (int)doc_stroke_out(doc(ctx.m), ctx.layer, ctx.word.c_str()));
}

// SVG as editable path shapes, falling back to a picture.
int handle_vector(LaterContext& ctx) {
  int on = doc_svg_paths(doc(ctx.m), ctx.word.c_str());
  if (!on) on = doc_add(doc(ctx.m), "", ctx.word.c_str());
  return ctx.m->later.last_added = changes(ctx.m, on);
}

int handle_freehand(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_freehand(doc(ctx.m), ctx.word.c_str()));
}

int handle_outline(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_to_path(doc(ctx.m), ctx.layer));
}

int handle_text_explode(LaterContext& ctx) {
  return ctx.m->later.last_added = changes(
             ctx.m, doc_text_explode(doc(ctx.m), ctx.layer, ctx.word.c_str()));
}

// word: "tolerance x y x y ..."
int handle_curve(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_curve(doc(ctx.m), ctx.word.c_str()));
}

// word: "tool width x y pressure ..." (tools: 0 pen, 1 brush, 2 fill, 3 eraser).
int handle_brush(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_brush(doc(ctx.m), ctx.word.c_str(), ctx.layer));
}

// word: "x y hx hy" in image points.
int handle_pen(LaterContext& ctx) {
  double x = 0.0, y = 0.0, hx = 0.0, hy = 0.0;
  std::sscanf(ctx.word.c_str(), "%lf %lf %lf %lf", &x, &y, &hx, &hy);
  return ctx.m->later.last_added =
             changes(ctx.m, doc_pen(doc(ctx.m), ctx.layer, x, y, hx, hy));
}

int handle_adapter(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_door(doc(ctx.m), ctx.word, ctx.layer));
}

int handle_code(LaterContext& ctx) {
  const std::string why = doc_code_saved(doc(ctx.m), ctx.word);
  const int ok = why.empty();
  ctx.m->render_thread.changed = true;
  doc(ctx.m).changes.layers_changed = true;
  if (!ok) ctx.m->error = why;
  ctx.m->revision.fetch_add(1, std::memory_order_release),
      snapshot_update(ctx.m), snapshot_time(ctx.m);
  return ok;
}

// Evaluates JS in a running script. Answer is returned via motolii_answer_why.
int handle_ask(LaterContext& ctx) {
  ctx.said = doc_script_asked(doc(ctx.m), ctx.name, ctx.word);
  return 1;
}

constexpr LaterEntry kFxPathHandlers[] = {
    {"effect", handle_effect},
    {"fx_file", handle_fx_file},
    {"fx_out", handle_fx_out},
    {"fx_visible", handle_fx_visible},
    {"fx_move", handle_fx_move},
    {"fx_duplicate", handle_fx_duplicate},
    {"stroke_add", handle_stroke_add},
    {"stroke_out", handle_stroke_out},
    {"vector", handle_vector},
    {"freehand", handle_freehand},
    {"outline", handle_outline},
    {"text_explode", handle_text_explode},
    {"curve", handle_curve},
    {"brush", handle_brush},
    {"pen", handle_pen},
    {"adapter", handle_adapter},
    {"code", handle_code},
    {"ask", handle_ask, false},
};

}  // namespace

std::span<const LaterEntry> later_fx_path_handlers() { return kFxPathHandlers; }

}  // namespace motolii
