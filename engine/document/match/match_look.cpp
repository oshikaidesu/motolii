// Reads layer fill, stroke, material, ramp, copy, and text look properties into LayerBuild.
#include "document/match/match_look.h"

#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <vector>

#include "base/color.h"
#include "document/card_table.h"
#include "document/cards.h"
#include "document/document.h"
#include "document/edit/stroke_put.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/shown.h"
#include "document/match.h"
#include "document/match/rebuild.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"

namespace motolii {

using filament::math::float3;
using filament::math::float4;

namespace {

constexpr const char* kHeadShapes =
    "arrow circle box chevron bar t_line square square_filled "
    "diamond diamond_filled arrow_hollow arrow_filled "
    "circle_hollow circle_filled teardrop_hollow teardrop_filled";

float3 rgb_of(long c) {
  return float3{(float)((c >> 16) & 255), (float)((c >> 8) & 255),
                (float)(c & 255)} /
         255.f;
}

int stroke_align_of(const std::string& sa) {
  return sa == "inside" ? -1 : sa == "outside" ? 1 : 0;
}

int which(Doc& d, int layer, const char* name, const char* words) {
  const std::string w = doc_word_at(d, layer, name, doc_stage_now(d));
  if (w.empty()) return -1;
  int n = 0;
  for (const char* at = words; *at; ++n) {
    const size_t len = strcspn(at, " ");
    if (w == std::string_view(at, len)) return n;
    at += len + (at[len] ? 1 : 0);
  }
  return -1;
}

void fill_colours(const std::string& fill, std::vector<float4>& ramp,
                  std::vector<float>& rampAt, long& rgb,
                  bool allowSingleAlpha = false) {
  std::istringstream said(fill);
  for (std::string word; said >> word;) {
    const size_t mark = word.find('@');
    rampAt.push_back(
        mark == std::string::npos
            ? -1.f
            : std::clamp(std::strtof(word.c_str() + mark + 1, nullptr), 0.f,
                         1.f));
    long c = -1;
    float there = 1.f;
    if (!parse_hex_rgb24(word.substr(0, mark), c, &there)) {
      ramp.clear(), rgb = -1;
      break;
    }
    if (ramp.empty()) rgb = c;
    ramp.push_back(float4{rgb_of(c), there});
  }
  // 8-digit RGBA is only allowed in multi-stop ramps unless explicitly opted in.
  if (!allowSingleAlpha && ramp.size() == 1 && ramp[0].w < 1.f)
    ramp.clear(), rgb = -1;
}

void normalize_ramp_at(const std::vector<float4>& ramp,
                       std::vector<float>& rampAt, std::vector<float>& outAt) {
  if (ramp.size() <= 1 || !std::any_of(rampAt.begin(), rampAt.end(),
                                       [](float a) { return a >= 0.f; }))
    return;
  for (size_t i = 0; i < rampAt.size(); ++i) {
    if (rampAt[i] < 0.f) rampAt[i] = (float)i / (float)(rampAt.size() - 1);
    if (i > 0) rampAt[i] = std::max(rampAt[i], rampAt[i - 1]);
  }
  outAt = rampAt;
}

void look_material(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const double units = build.units, at = build.s.now;
  Canvas2DFx& fx = build.fx;
  {
    // Extrusion & bevel transitions rebuild via doc_deps_stale instead of every scale_z keyframe step.
    DocBuildTrackPause pause(d.build_track);
    fx.thick = doc_extruded(d, layer, at);
    fx.bevel = doc_bevel(d, layer, at) > 0;
  }
  fx.lit = doc_lit(d, layer);
  fx.wear = doc_sheet_material(d, layer);
  // Sheet materials use lit flat.mat variants except glass, which refracts unlit.
  if (fx.wear == "glass")
    fx.lit = false;
  else if (!fx.wear.empty())
    fx.lit = true;
  // PBR-lit sheets blend add/multiply/screen in hardware after lighting (flat_lit_*).
  if (fx.lit && fx.wear.empty() &&
      doc_keys(d, layer, "blend") <= 1 && !doc_has_signals(d, layer) &&
      (build.laid == "add" || build.laid == "multiply" ||
       build.laid == "screen")) {
    build.lay = build.laid.c_str();
    if (d.build_track.deps) d.build_track.deps->words["blend"] = build.laid;
  }
  for (const std::string& entry : doc_stroke_list(d, layer)) {
    const std::string id = fx_entry_id(entry);
    if (id.empty()) continue;
    std::vector<float4> rimRamp;
    std::vector<float> rimRampAt;
    long hex = -1;
    fill_colours(doc_word_at(d, layer, (id + ":stroke").c_str(), at), rimRamp,
                 rimRampAt, hex);
    if (hex < 0) continue;
    double wide = 0.0;
    {
      // Extra stroke widths update live via stroke_at (overflow triggers rebuild).
      DocBuildTrackPause pause(d.build_track);
      wide = std::max(
                 0.0, doc_number(d, layer, (id + ":stroke_width").c_str(), at, 0)) /
             units;
    }
    auto rim_num = [&](const char* k) {
      return (float)(doc_number(d, layer, (id + k).c_str(), at, 0) / units);
    };
    Canvas2DFx::Rim rim;
    rim.color = float4{rgb_of(hex), (float)wide};
    if (rimRamp.size() > 1) {
      rim.ramp = rimRamp;
      normalize_ramp_at(rimRamp, rimRampAt, rim.rampAt);
    }
    rim.cap = which(d, layer, (id + ":cap").c_str(), "butt round square");
    rim.join = which(d, layer, (id + ":join").c_str(), "miter round bevel");
    rim.align =
        stroke_align_of(doc_word_at(d, layer, (id + ":stroke_align").c_str(), at));
    rim.dash = rim_num(":dash"), rim.gap = rim_num(":dash_gap"),
    rim.dashFrom = rim_num(":dash_offset");
    fx.rims.push_back(rim);
  }
}

void look_ramp(LayerBuild& build) {
  Canvas2DFx& fx = build.fx;
  if (build.ramp.size() > 1) fx.ramp = build.ramp;
  normalize_ramp_at(build.ramp, build.rampAt, fx.rampAt);
  fx.radial = build.word("gradient") == "radial";
  fx.rampAngle = (float)build.number("gradient_angle", 0);
  fx.rampScale = (float)build.number("gradient_scale", 1);
  const std::string spread = build.word("gradient_spread");
  fx.spread = spread == "reflect" ? 1 : spread == "repeat" ? 2 : 0;
}

void look_copies(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  Canvas2DFx& fx = build.fx;
  const std::vector<AbsentCopy>& repeated =
      doc_absent_copies(d, layer, d.stage->now);
  fx.copies =
      repeated.empty() ? (int)build.number("copies", 1) : (int)repeated.size();
  std::istringstream said(doc_word(d, layer, "copy_fill"));
  int colours = 0;
  for (std::string one; said >> one && one != "none";) ++colours;
  const DocScript* sc = doc_script_of(d, doc_word(d, layer, "script"));
  const bool connected =
      !doc_word(d, layer, "signals").empty() && doc_has_signals(d, layer);
  const bool faded =
      std::any_of(repeated.begin(), repeated.end(),
                  [](const AbsentCopy& c) { return c.alpha < 0.999; });
  const std::vector<DocScript*> laying = doc_expressions_fx(d, layer);
  const bool clears = (sc && sc->clears) ||
                      std::any_of(laying.begin(), laying.end(),
                                  [](const DocScript* e) { return e->clears; });
  const bool staggeredFade =
      doc_number(d, layer, "stagger", doc_stage_now(d), 0) > 0.0 &&
      (doc_key_times(d, layer, "opacity").size() > 1 || connected);
  // Single-pass instancing requires <= 8 ramp colors (flat.mat limit) and uniform alpha.
  fx.together = fx.copies > 1 &&
                (build.kind == "shape" || build.kind == "text") &&
                colours <= 8 && !clears && !connected && !faded &&
                !staggeredFade;
}

void look_text(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  Canvas2DFx& fx = build.fx;
  const double at = build.s.now;
  auto num = [&](const char* k, double def) {
    return (float)doc_number(d, layer, k, at, def);
  };
  fx.wrapWidth = num("wrap_at", 0);
  const std::string split = build.word("split"), script = build.word("script");
  fx.splitWords = split == "words", fx.splitLines = split == "lines";
  // Split per letter automatically when scripts/expressions drive per-copy placement.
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
  const std::string textClip = build.word("text_clip");
  const bool hasCopyOn = doc_literal(d, layer, "copy_on", 0, 0) > 0.5;
  build.made.used.insert("copy_on");
  // Placement-only params: register in `used` without adding frame-rebuild deps.
  for (const char* k :
       {"copy_on_fit", "copy_on_offset", "text_pivot",
        "stagger", "stagger_mode", "stagger_from"})
    build.made.used.insert(k);
  const bool defaultSplit = split.empty() || split == "none";
  if (defaultSplit && textClip == "line" &&
      (fx.wrapWidth > 0.f ||
       doc_word(d, layer, "text").find('\n') != std::string::npos))
    fx.splitLines = true;
  const bool wantsSplit =
      hasCopyOn || textClip == "line" || textClip == "letter";
  fx.split = split == "letters" || fx.splitWords || fx.splitLines ||
             (defaultSplit && (scriptSplits || exprSplits || wantsSplit));
  const std::string w = build.word("wrap");
  fx.wrap = w == "character" || w == "vertical" ? 1
            : w == "word"                       ? 2
            : w == "smart"                      ? 3
            : w == "ellipsis"                   ? 4
            : fx.wrapWidth > 0.f                ? 2
                                                : 0;
  if (w == "vertical" || build.word("writing") == "vertical") fx.column = true;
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
  fx.avoidPad = std::max(0.f, num("avoid_pad", 0.3));
  const std::string bgWord = build.word("text_bg");
  if (!bgWord.empty() && bgWord != "none") {
    const size_t first = bgWord.find_first_not_of(" \t\r\n");
    std::string clean =
        first == std::string::npos
            ? ""
            : bgWord.substr(first,
                            bgWord.find_last_not_of(" \t\r\n") - first + 1);
    if (!clean.empty() && clean[0] == '#') clean.erase(clean.begin());
    std::vector<float4> bgRamp;
    std::vector<float> bgAt;
    long bgRgb = -1;
    fill_colours(clean, bgRamp, bgAt, bgRgb, true);
    if (!bgRamp.empty() && bgRamp[0].w > 0.f)
      fx.hasTextBg = true, fx.textBgColor = bgRamp[0];
  }
  fx.textBgMode = build.word("text_bg_mode") == "line" ? 1 : 0;
  fx.textBgPadX = std::max(0.f, num("text_bg_pad_x", 0.35));
  fx.textBgPadY = std::max(0.f, num("text_bg_pad_y", 0.18));
  fx.textBgRadius = std::max(0.f, num("text_bg_radius", 0.20));
  // Append user `font_features` after metrics presets so explicit tags win.
  const std::string metrics = build.word("metrics");
  std::string feats = metrics == "proportional" ? "palt kern"
                      : metrics == "half_width" ? "halt"
                                                : "";
  if (const std::string userFeats = build.word("font_features");
      !userFeats.empty())
    feats += (feats.empty() ? "" : ", ") + userFeats;
  fx.fontFeatures = std::move(feats);
  fx.letters = num("letter_spacing", 0), fx.lines = num("line_spacing", 1.2),
  fx.italic = num("italic", 0);
}

void look_edge_ends(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const double units = build.units;
  Canvas2DFx& fx = build.fx;
  // Indices match ThorVG's StrokeCap / StrokeJoin enum order.
  fx.cap = which(d, layer, "cap", "butt round square"),
  fx.join = which(d, layer, "join", "miter round bevel");
  fx.edgeAlign = stroke_align_of(build.word("stroke_align"));
  fx.rampBlend =
      std::max(0, which(d, layer, "gradient_blend", "rgb oklab hue steps"));
  if (build.kind == "shape" &&
      (build.shape.empty() || doc_among("line path wave spiral", build.shape))) {
    fx.heads = std::max(0, which(d, layer, "heads", "none end start both"));
    fx.headSize = (float)build.number("head_size", 4);
    fx.headShape = std::max(0, which(d, layer, "head_shape", kHeadShapes));
    fx.headStart = which(d, layer, "head_start", kHeadShapes);
  }
  fx.dash = (float)(build.number("dash", 0) / units),
  fx.gap = (float)(build.number("dash_gap", 0) / units),
  fx.dashFrom = (float)(build.number("dash_offset", 0) / units);
}

}  // namespace

bool doc_lit(Doc& d, int layer) {
  if (doc_word_ref(d, layer, "shading") == "unlit") return false;
  const std::string space = doc_word(d, layer, "space");
  if (!doc_among("video text image shape",
                 doc_word(d, layer, "kind").c_str()) ||
      (space != "3d" && space != "2.5d"))
    return false;
  for (const int t : doc_layers(d))
    if (doc_word(d, t, "kind") == "light" &&
        doc_number(d, t, "visible", 0.0, 1.0) > 0.5)
      return true;
  return false;
}

bool doc_extruded(Doc& d, int layer, double now) {
  const std::string& kind = doc_word_ref(d, layer, "kind");
  if (!doc_among("shape text image", kind.c_str())) return false;
  if (kind == "shape" && doc_word_ref(d, layer, "shape") == "null")
    return false;
  return doc_literal(d, layer, "scale_z", now, 0.0) != 0.0;
}

int doc_bevel(Doc& d, int layer, double now) {
  if (!doc_extruded(d, layer, now)) return 0;
  const std::string way = doc_word_at(d, layer, "bevel", now);
  static constexpr const char* kWays[] = {"angular", "convex", "concave",
                                          "ogee", "step"};
  for (int k = 0; k < 5; ++k)
    if (way == kWays[k]) return k + 1;
  return 0;
}

void match_fill(LayerBuild& build) {
  build.fill = build.word("fill");
  fill_colours(build.fill, build.ramp, build.rampAt, build.rgb);
  build.colour = rgb_of(build.rgb);
}

void match_stroke(LayerBuild& build) {
  build.stroke = build.word("stroke");
  std::vector<float4> edgeRamp;
  std::vector<float> edgeRampAt;
  fill_colours(build.stroke, edgeRamp, edgeRampAt, build.edgeRgb);
  if (edgeRamp.size() > 1) {
    build.fx.edgeRamp = edgeRamp;
    normalize_ramp_at(edgeRamp, edgeRampAt, build.fx.edgeRampAt);
  }
  double primaryStrokeW = 0.0;
  {
    // Primary stroke width updates live via stroke_at / cut_at.
    DocBuildTrackPause pause(build.d.build_track);
    primaryStrokeW = std::max(
        0.0, doc_number(build.d, build.layer, "stroke_width", build.s.now, 0));
  }
  build.edge =
      build.edgeRgb < 0
          ? float4{0.f}
          : float4{rgb_of(build.edgeRgb), (float)(primaryStrokeW / build.units)};
  if (!build.stroke.empty() && build.edgeRgb < 0)
    build.why = "a stroke is six digits, as ff3366, or colours for a gradient";
}

void match_flat_look(LayerBuild& build) {
  look_material(build);
  if (build.kind == "text" || build.kind == "shape") look_ramp(build);
  look_copies(build);
  if (build.kind == "text") look_text(build);
  if (build.kind == "text" || build.kind == "shape" ||
      (build.kind == "image" && build.edgeRgb >= 0))
    look_edge_ends(build);
  build.fxOk =
      doc_fx(build.d, build.layer, build.s.now, true, build.fx, build.why);
}

}  // namespace motolii
