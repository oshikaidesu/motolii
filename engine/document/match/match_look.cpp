#include "document/match/match_look.h"

#include <filament/Camera.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>

#include <algorithm>
#include <cstddef>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <vector>

#include "community/absent_motion/absent_motion.h"
#include "document/card_table.h"
#include "document/cards.h"
#include "document/document.h"
#include "document/edit/stroke_put.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/match/rebuild.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::math::float3;
using filament::math::float4;
namespace math = filament::math;

namespace {

// Defined further down, but used by look_material above its definition.
int which(Doc& d, int layer, const char* name, const char* words);

// A fill is one colour of six hex digits. For text or a flat shape it can
// also be two or more colours that form a ramp. Each colour is six or eight
// hex digits, and the last two are the alpha, so a colour can fade to
// clear. Each colour may also carry a position, @ followed by a fraction of
// the way, as in CSS colour stop positions: ff3366@0.35.
void fill_colours(const std::string& fill, std::vector<float4>& ramp,
                  std::vector<float>& rampAt, long& rgb,
                  bool allowSingleAlpha = false) {
  std::istringstream said(fill);
  for (std::string word; said >> word;) {
    const size_t mark = word.find('@');
    const std::string one = word.substr(0, mark);
    rampAt.push_back(
        mark == std::string::npos
            ? -1.f
            : std::clamp(std::strtof(word.c_str() + mark + 1, nullptr), 0.f,
                         1.f));
    const bool hex =
        (one.size() == 6 || one.size() == 8) &&
        one.find_first_not_of("0123456789abcdefABCDEF") == std::string::npos;
    const long c =
        hex ? std::strtol(one.substr(0, 6).c_str(), nullptr, 16) : -1;
    if (c < 0) {
      ramp.clear(), rgb = -1;
      break;
    }
    if (ramp.empty()) rgb = c;
    const float there =
        one.size() == 8
            ? (float)std::strtol(one.substr(6).c_str(), nullptr, 16) / 255.f
            : 1.f;
    ramp.push_back(float4{(float)((c >> 16) & 255) / 255.f,
                          (float)((c >> 8) & 255) / 255.f,
                          (float)(c & 255) / 255.f, there});
  }
  // Eight digits (with alpha) are accepted only in a ramp of two colours or
  // more, unless the caller opts in (e.g. translucent text backdrops).
  if (!allowSingleAlpha && ramp.size() == 1 && ramp[0].w < 1.f)
    ramp.clear(), rgb = -1;
}

// Normalizes optional CSS-style stop positions onto [0, 1] in monotonic order.
void normalize_ramp_at(const std::vector<float4>& ramp,
                       std::vector<float>& rampAt, std::vector<float>& outAt) {
  if (ramp.size() > 1 && std::any_of(rampAt.begin(), rampAt.end(),
                                     [](float a) { return a >= 0.f; })) {
    for (size_t i = 0; i < rampAt.size(); ++i) {
      if (rampAt[i] < 0.f) rampAt[i] = (float)i / (float)(rampAt.size() - 1);
      if (i > 0) rampAt[i] = std::max(rampAt[i], rampAt[i - 1]);
    }
    outAt = rampAt;
  }
}

// Reads the layer's depth, light and material, and its extra outlines.
void look_material(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const double units = build.units;
  Canvas2DFx& fx = build.fx;
  fx.thick = doc_on(d, layer, "scale_z"), fx.lit = doc_lit(d, layer),
  fx.bevel = doc_bevel(d, layer) > 0;
  // The material the layer wears: its sheet uses the variant of flat.mat for
  // it, lit by Filament's lights. Glass reads what is behind it and is not
  // lit.
  fx.wear = doc_sheet_material(d, layer);
  if (!fx.wear.empty() && fx.wear != "glass") fx.lit = true;
  for (const std::string& entry : doc_stroke_list(d, layer)) {
    const std::string id = fx_entry_id(entry);
    if (id.empty()) continue;
    const std::string word =
        doc_word_at(d, layer, (id + ":stroke").c_str(), build.s.now);
    std::vector<float4> rimRamp;
    std::vector<float> rimRampAt;
    long hex = -1;
    fill_colours(word, rimRamp, rimRampAt, hex);
    if (hex < 0) continue;
    double wide = 0.0;
    {
      // Extra stroke widths update live via stroke_at (overflow triggers rebuild).
      DocBuildTrackPause pause(d.build_track);
      wide = std::max(0.0,
                      doc_number(d, layer, (id + ":stroke_width").c_str(),
                                 build.s.now, 0)) /
             units;
    }
    {
      Canvas2DFx::Rim rim;
      rim.color = float4{(float)((hex >> 16) & 255) / 255.f,
                         (float)((hex >> 8) & 255) / 255.f,
                         (float)(hex & 255) / 255.f, (float)wide};
      if (rimRamp.size() > 1) {
        rim.ramp = rimRamp;
        normalize_ramp_at(rimRamp, rimRampAt, rim.rampAt);
      }
      rim.cap = which(d, layer, (id + ":cap").c_str(), "butt round square");
      rim.join = which(d, layer, (id + ":join").c_str(), "miter round bevel");
      const std::string sa =
          doc_word_at(d, layer, (id + ":stroke_align").c_str(), build.s.now);
      rim.align = sa == "inside" ? -1 : sa == "outside" ? 1 : 0;
      rim.dash = (float)(doc_number(d, layer, (id + ":dash").c_str(),
                                    build.s.now, 0) /
                         units);
      rim.gap = (float)(doc_number(d, layer, (id + ":dash_gap").c_str(),
                                   build.s.now, 0) /
                        units);
      rim.dashFrom = (float)(doc_number(d, layer, (id + ":dash_offset").c_str(),
                                        build.s.now, 0) /
                             units);
      fx.rims.push_back(rim);
    }
  }
}

// Reads how the colours of the layer's ramp are laid out.
void look_ramp(LayerBuild& build) {
  const std::vector<float4>& ramp = build.ramp;
  std::vector<float>& rampAt = build.rampAt;
  Canvas2DFx& fx = build.fx;
  if (ramp.size() > 1) fx.ramp = ramp;
  normalize_ramp_at(ramp, rampAt, fx.rampAt);
  fx.radial = build.word("gradient") == "radial",
  fx.rampAngle = (float)build.number("gradient_angle", 0),
  fx.rampScale = (float)build.number("gradient_scale", 1);
  fx.spread = build.word("gradient_spread") == "reflect"  ? 1
              : build.word("gradient_spread") == "repeat" ? 2
                                                          : 0;
}

// Draw the copies in one pass when no copy is cleared on its own (no script
// sets opacity) and their colours form a ramp that flat.mat supports. The
// 3D layers inside an image do not qualify either.
void look_copies_together(LayerBuild& build,
                          const std::vector<AbsentCopy>& repeated) {
  Doc& d = build.d;
  const int layer = build.layer;
  const std::string& kind = build.kind;
  Canvas2DFx& fx = build.fx;
  const std::string fills = doc_word(d, layer, "copy_fill"),
                    script = doc_word(d, layer, "script");
  std::istringstream said(fills);
  int colours = 0;
  for (std::string one; said >> one && one != "none";) ++colours;
  const DocScript* sc = doc_script_of(d, script);
  // True when a behaviour or `signals` gives each copy its own value. Each copy
  // then has its own look and cannot be drawn in one pass.
  const bool hasSignals =
      !doc_word(d, layer, "signals").empty() && doc_has_signals(d, layer);
  const bool connected = doc_connects(d, layer) || hasSignals;
  // Copies that fade individually, such as those of the repeat effect or
  // the far ones of a scatter field, each need their own alpha.
  const bool faded =
      std::any_of(repeated.begin(), repeated.end(),
                  [](const AbsentCopy& c) { return c.alpha < 0.999; });
  // Expressions on the layer. Each may set opacity too.
  const std::vector<DocScript*> laying = doc_expressions_fx(d, layer);
  const bool clears = (sc && sc->clears) ||
                      std::any_of(laying.begin(), laying.end(),
                                  [](const DocScript* e) { return e->clears; });
  // At most eight colours, the size of the ramp in flat.mat.
  fx.together = fx.copies > 1 && (kind == "shape" || kind == "text") &&
                colours <= 8 && !clears && !connected && !faded;
}

// Reads how many copies the layer has and whether they can be drawn in one
// pass.
void look_copies(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  Canvas2DFx& fx = build.fx;
  const std::vector<AbsentCopy>& repeated =
      doc_absent_copies(d, layer, d.stage->now);
  // The number of copies is the number that the repeat effect lays down, if
  // there is one.
  fx.copies =
      repeated.empty() ? (int)build.number("copies", 1) : (int)repeated.size();
  look_copies_together(build, repeated);
}

// Reads how a text is set: how it is split, wrapped and spaced.
void look_text(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  Canvas2DFx& fx = build.fx;
  const double at = build.s.now;
  fx.wrapWidth = (float)doc_number(d, layer, "wrap_at", at, 0);
  const std::string split = build.word("split"), script = build.word("script");
  fx.splitWords = split == "words";
  fx.splitLines = split == "lines";
  // A text with a copy-laying script or expression moves letter by letter, as
  // in Cavalry, unless split is none. Expressions that only drive sourceText()
  // or textStyles() keep whole-text typesetting intact.
  const auto exprs = doc_expressions_fx(d, layer);
  const bool exprSplits = std::any_of(
      exprs.begin(), exprs.end(), [](const DocScript* e) {
        return e && (!e->css.empty() || (e->run && e->run->has_each()));
      });
  const DocScript* ownScript = (!script.empty() && script != "none")
                                   ? doc_script_of(d, script)
                                   : nullptr;
  const bool scriptSplits =
      !script.empty() && script != "none" &&
      (!ownScript || !ownScript->css.empty() ||
       (ownScript->run &&
        (ownScript->run->has_each() ||
         (!ownScript->run->says_text() && !ownScript->run->says_styles()))));
  fx.split = split == "letters" || fx.splitWords || fx.splitLines ||
             (split.empty() && (scriptSplits || exprSplits));
  // Maps to ThorVG's TextWrap. A wrap width without a wrap mode wraps by
  // words. Vertical wrapping makes a box one letter wide.
  {
    const std::string w = build.word("wrap");
    fx.wrap = w == "character" || w == "vertical" ? 1
              : w == "word"                       ? 2
              : w == "smart"                      ? 3
              : w == "ellipsis"                   ? 4
              : fx.wrapWidth > 0.f                ? 2
                                                  : 0;
    if (w == "vertical") fx.column = true;
  }
  if (build.word("writing") == "vertical") fx.column = true;
  fx.kinsoku = build.word("kinsoku");
  fx.hanging = build.number("hanging", 0) > 0.5;
  fx.hyphens = build.number("hyphens", 0) > 0.5;
  fx.autoFit = build.number("auto_fit", 0) > 0.5;
  fx.textLocale = build.word("text_locale");
  fx.fontPalette = (int)std::lround(
      std::clamp(build.number("font_palette", 0), 0.0, 65535.0));
  fx.tabStops = build.word("tab_stops");
  fx.boxShape = build.word("box_shape");
  fx.avoidShape = build.word("avoid_shape");
  fx.avoidPad = std::max(0.f, (float)doc_number(d, layer, "avoid_pad", at, 0.3));
  const std::string bgWord = build.word("text_bg");
  if (!bgWord.empty() && bgWord != "none") {
    std::string clean = bgWord;
    const size_t first = clean.find_first_not_of(" \t\r\n");
    const size_t last = clean.find_last_not_of(" \t\r\n");
    clean = first == std::string::npos ? "" : clean.substr(first, last - first + 1);
    if (!clean.empty() && clean[0] == '#') clean.erase(clean.begin());
    std::vector<float4> bgRamp;
    std::vector<float> bgAt;
    long bgRgb = -1;
    fill_colours(clean, bgRamp, bgAt, bgRgb, true);
    if (!bgRamp.empty() && bgRamp[0].w > 0.f) {
      fx.hasTextBg = true;
      fx.textBgColor = bgRamp[0];
    }
  }
  fx.textBgMode = build.word("text_bg_mode") == "line" ? 1 : 0;
  fx.textBgPadX =
      std::max(0.f, (float)doc_number(d, layer, "text_bg_pad_x", at, 0.35));
  fx.textBgPadY =
      std::max(0.f, (float)doc_number(d, layer, "text_bg_pad_y", at, 0.18));
  fx.textBgRadius =
      std::max(0.f, (float)doc_number(d, layer, "text_bg_radius", at, 0.20));
  const std::string metrics = build.word("metrics");
  // OpenType CJK metrics presets; user `font_features` appends after so any
  // explicit tag (e.g. `-kern`) overrides the preset cleanly.
  static constexpr struct {
    const char* name;
    const char* tags;
  } kMetricsFeatures[] = {
      {"proportional", "palt kern"},
      {"half_width", "halt"},
  };
  std::string feats;
  for (const auto& m : kMetricsFeatures) {
    if (metrics == m.name) {
      feats = m.tags;
      break;
    }
  }
  const std::string userFeats = build.word("font_features");
  if (!userFeats.empty()) {
    if (!feats.empty()) feats += ", ";
    feats += userFeats;
  }
  fx.fontFeatures = feats;
  fx.letters = (float)doc_number(d, layer, "letter_spacing", at, 0),
  fx.lines = (float)doc_number(d, layer, "line_spacing", at, 1.2),
  fx.italic = (float)doc_number(d, layer, "italic", at, 0);
  build.made.textMove = doc_text_metrics_moves(d, layer);
  if (build.made.textMove)
    build.made.textSig = doc_text_metrics_sig(d, layer, at);
}

// Returns which of the space-separated `words` the layer's property `name` is,
// counted from 0, or -1 when it is not set or is none of them.
int which(Doc& d, int layer, const char* name, const char* words) {
  const std::string w = doc_word_at(d, layer, name, doc_stage_now(d));
  if (w.empty()) return -1;
  int n = 0;
  for (const char* at = words; *at; ++n) {
    const size_t len = strcspn(at, " ");
    if (w == std::string(at, len)) return n;
    at += len + (at[len] ? 1 : 0);
  }
  return -1;
}

// Reads the ends and joins of the layer's edge, its heads and its dashes, and
// how the colours of its ramp are mixed.
void look_edge_ends(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const double units = build.units;
  Canvas2DFx& fx = build.fx;
  // Indices into ThorVG's StrokeCap and StrokeJoin, in its order.
  fx.cap = which(d, layer, "cap", "butt round square"),
  fx.join = which(d, layer, "join", "miter round bevel");
  const std::string sa = build.word("stroke_align");
  fx.edgeAlign = sa == "inside" ? -1 : sa == "outside" ? 1 : 0;
  fx.rampBlend =
      std::max(0, which(d, layer, "gradient_blend", "rgb oklab hue steps"));
  const bool open_shape =
      build.kind == "shape" &&
      (build.shape.empty() || doc_among("line path wave spiral", build.shape));
  if (open_shape) {
    fx.heads = std::max(0, which(d, layer, "heads", "none end start both"));
    fx.headSize = (float)build.number("head_size", 4);
    fx.headShape = std::max(
        0, which(d, layer, "head_shape",
                 "arrow circle box chevron bar t_line square square_filled "
                 "diamond diamond_filled arrow_hollow arrow_filled "
                 "circle_hollow circle_filled teardrop_hollow "
                 "teardrop_filled"));
    fx.headStart =
        which(d, layer, "head_start",
              "arrow circle box chevron bar t_line square square_filled "
              "diamond diamond_filled arrow_hollow arrow_filled circle_hollow "
              "circle_filled teardrop_hollow teardrop_filled");
  }
  fx.dash = (float)(build.number("dash", 0) / units),
  fx.gap = (float)(build.number("dash_gap", 0) / units),
  fx.dashFrom = (float)(build.number("dash_offset", 0) / units);
}

}  // namespace

bool doc_lit(Doc& d, int layer) {
  const std::string space = doc_word(d, layer, "space");
  if (!doc_among("video text image shape",
                 doc_word(d, layer, "kind").c_str()) ||
      (space != "3d" && space != "2.5d" && !doc_on(d, layer, "scale_z")))
    return false;
  if (doc_on(d, layer, "metallic")) return true;
  for (const int t : doc_layers(d))
    if (doc_word(d, t, "kind") == "light") return true;
  return false;
}

int doc_bevel(Doc& d, int layer) {
  if (!doc_on(d, layer, "scale_z")) return 0;
  const std::string way = doc_word(d, layer, "bevel");
  const char* const ways[] = {"angular", "convex", "concave", "ogee", "step"};
  for (int k = 0; k < 5; k++)
    if (way == ways[k]) return k + 1;
  return 0;
}

void match_fill(LayerBuild& build) {
  build.fill = build.word("fill");
  fill_colours(build.fill, build.ramp, build.rampAt, build.rgb);
  const long rgb = build.rgb;
  build.colour = float3{(float)((rgb >> 16) & 255), (float)((rgb >> 8) & 255),
                        (float)(rgb & 255)} /
                 255.f;
}

void match_stroke(LayerBuild& build) {
  Stage& s = build.s;
  const int layer = build.layer;
  // The edge is ThorVG's stroke. Its colour is written like a fill. Its width
  // is converted from points of the image to a fraction of the layer's own
  // height, at scale 1 where layers start.
  build.stroke = build.word("stroke");
  const std::string& stroke = build.stroke;
  std::vector<float4> edgeRamp;
  std::vector<float> edgeRampAt;
  fill_colours(stroke, edgeRamp, edgeRampAt, build.edgeRgb);
  if (edgeRamp.size() > 1) {
    build.fx.edgeRamp = edgeRamp;
    normalize_ramp_at(edgeRamp, edgeRampAt, build.fx.edgeRampAt);
  }
  const long edgeRgb = build.edgeRgb;
  build.up = s.camera->getProjectionMatrix() * s.camera->getViewMatrix() *
             math::double4{0, 1, 0, 1};
  const math::double4& up = build.up;
  double primaryStrokeW = 0.0;
  {
    // Primary stroke width updates live via stroke_at / cut_at.
    DocBuildTrackPause pause(build.d.build_track);
    primaryStrokeW =
        std::max(0.0, doc_number(build.d, layer, "stroke_width", s.now, 0));
  }
  build.edge = edgeRgb < 0
                   ? float4{0.f}
                   : float4{float3{(float)((edgeRgb >> 16) & 255),
                                   (float)((edgeRgb >> 8) & 255),
                                   (float)(edgeRgb & 255)} /
                                255.f,
                            (float)(primaryStrokeW / (0.5 * s.h * up.y / up.w))};
  if (!stroke.empty() && edgeRgb < 0)
    build.why = "a stroke is six digits, as ff3366, or colours for a gradient";
  // Image points per stage unit, where layers start.
  build.units = 0.5 * s.h * up.y / up.w;
}

void match_flat_look(LayerBuild& build) {
  look_material(build);
  if (build.kind == "text" || build.kind == "shape") look_ramp(build);
  look_copies(build);
  if (build.kind == "text") look_text(build);
  if (build.kind == "text" || build.kind == "shape" ||
      (build.kind == "image" && build.edgeRgb >= 0))
    look_edge_ends(build);
  // Build at the largest size the effects reach. Each time then evaluates
  // them as they are at that time.
  build.fxOk =
      doc_fx(build.d, build.layer, build.s.now, true, build.fx, build.why);
}

}  // namespace motolii
