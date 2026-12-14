// Path shape coordinate planes, pen/curve/brush tools, and SVG/PSD/text converters.
#include "document/edit/paths.h"

#include <math/mat4.h>
#include <math/vec4.h>
#include <thorvg.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

extern "C" {
// Fits cubic Bezier curves to points; used by doc_curve to convert a drag path.
#include "curve_fit_nd.h"
}

#include "base/color.h"
#include "base/hash.h"
#include "community/absent_motion/absent_motion.h"
#include "community/css/text.h"
#include "community/psd/psd_layers.h"
#include "document/cards.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/stroke_put.h"
#include "document/evaluate/evaluate_shape.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/undo.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;

namespace {

constexpr float kPixelsPerPoint = 96.f / 72.f;

double stage_now(const Doc& d) { return d.stage ? d.stage->now : 0.0; }

bool finish_act(Doc& d, bool ok) {
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

int parse_stroke_align(const std::string& sa) {
  return sa == "inside" ? -1 : sa == "outside" ? 1 : 0;
}

std::string rgb_hex(uint8_t r, uint8_t g, uint8_t b) {
  char hex[8];
  std::snprintf(hex, sizeof hex, "%02x%02x%02x", r, g, b);
  return hex;
}

struct Rect2f {
  float x0 = 1e30f, y0 = 1e30f, x1 = -1e30f, y1 = -1e30f;
  void add(float x, float y) {
    x0 = std::min(x0, x), x1 = std::max(x1, x);
    y0 = std::min(y0, y), y1 = std::max(y1, y);
  }
  void add(const Rect2f& r) {
    x0 = std::min(x0, r.x0), x1 = std::max(x1, r.x1);
    y0 = std::min(y0, r.y0), y1 = std::max(y1, r.y1);
  }
  bool valid() const { return x1 > x0 && y1 > y0; }
  float cx() const { return 0.5f * (x0 + x1); }
  float cy() const { return 0.5f * (y0 + y1); }
  float w() const { return x1 - x0; }
  float h() const { return y1 - y0; }
};

struct SvgPathBuilder {
  std::string out;
  double ox = 0.0, oy = 0.0, scale = 1.0;
  void pt(const char* pre, double x, double y) {
    char b[64];
    std::snprintf(b, sizeof b, "%s%.5f %.5f", pre, (x - ox) * scale,
                  (y - oy) * scale);
    out += b;
  }
  void move(double x, double y) { pt(out.empty() ? "M" : " M", x, y); }
  void line(double x, double y) { pt(" L", x, y); }
  void cubic(double x1, double y1, double x2, double y2, double x3, double y3) {
    pt(" C", x1, y1);
    pt(" ", x2, y2);
    pt(" ", x3, y3);
  }
  void close() { out += " Z"; }
};

template <typename Vec, typename Fn>
void fetch_text_array(MotoliiText* t, Vec& out, Fn fn) {
  const int32_t n = fn(t, nullptr);
  out.resize((size_t)std::max(0, n));
  if (n > 0) fn(t, out[0].data());
}

}  // namespace

DocPlane::DocPlane(Doc& d, int layer, double now) {
  const math::mat4 at = doc_shown_at(d, layer, now);
  o = doc_seen(d, (at * math::double4{0, 0, 0, 1}).xyz);
  ex = doc_seen(d, (at * math::double4{1, 0, 0, 1}).xyz) - o;
  ey = doc_seen(d, (at * math::double4{0, 1, 0, 1}).xyz) - o;
  det = ex.x * ey.y - ex.y * ey.x;
  seen = std::fabs(det) > 1e-9;
}

int doc_points(Doc& d, int layer, double now, double* xy, int room,
               bool handles, double* of) {
  if (!doc_knows(d, layer) || doc_word(d, layer, "shape") != "path") return 0;
  std::vector<float> own, owner;
  const std::string path = doc_word(d, layer, "path");
  const int n = handles ? sk_svg_handles(path.c_str(), own, &owner)
                        : sk_svg_anchors(path.c_str(), own);
  if (!xy || room <= 0) return n;
  const DocPlane plane(d, layer, now);
  for (int i = 0; i < n && i < room && 2 * i + 1 < (int)own.size(); ++i) {
    const math::double2 p = plane.at(own[2 * i], own[2 * i + 1]);
    xy[2 * i] = p.x, xy[2 * i + 1] = p.y;
    if (handles && of && 2 * i + 1 < (int)owner.size()) {
      const math::double2 o = plane.at(owner[2 * i], owner[2 * i + 1]);
      of[2 * i] = o.x, of[2 * i + 1] = o.y;
    }
  }
  return n;
}

int doc_pen(Doc& d, int layer, double x, double y, double hx, double hy) {
  const double now = stage_now(d);
  doc_act(d);
  if (layer && (!doc_knows(d, layer) || doc_word(d, layer, "shape") != "path"))
    layer = 0;
  // On a closed path, clicking a point deletes it and clicking the edge inserts
  // one; clicking elsewhere starts a new path.
  if (layer) {
    const std::string was = doc_word(d, layer, "path");
    float fx = 0.f, fy = 0.f;
    int stretches = 0;
    if (sk_svg_ends(was.c_str(), fx, fy, stretches) == 4) {
      const DocPlane plane(d, layer, now);
      const math::double2 p = plane.own(x, y);
      std::string edited;
      if (plane.seen &&
          sk_svg_edit(was.c_str(), (float)p.x, (float)p.y,
                      (float)(8.0 / std::max(1e-9, length(plane.ex))),
                      edited)) {
        return finish_act(d, doc_say(d, layer, "path", edited.c_str())) ? layer
                                                                        : 0;
      }
      layer = 0;
    }
  }
  if (!layer) layer = doc_add(d, "shape", "path");
  const std::string path = layer ? doc_word(d, layer, "path") : "";
  const DocPlane plane(d, layer, now);
  if (layer && !plane.seen) d.error = "the shape is seen edge on", layer = 0;
  if (layer) {
    const math::double2 p = plane.own(x, y), in = plane.own(x - hx, y - hy);
    float first_x = 0.f, first_y = 0.f;
    int stretches = 0;
    const int last = sk_svg_ends(path.c_str(), first_x, first_y, stretches);
    const double fx = first_x, fy = first_y;
    const math::double2 first = plane.at(fx, fy);
    const bool smooth = last == 3, handle = hx != 0.0 || hy != 0.0;
    const bool closes =
        stretches > 0 && last != 4 && length(first - math::double2{x, y}) < 8.0;
    char said[200] = "";
    if (path.empty()) {
      std::snprintf(said, sizeof said, "M%.4f %.4f", p.x, p.y);
    } else if (closes && (smooth || handle)) {
      const math::double2 c = handle ? plane.own(first.x - hx, first.y - hy)
                                     : math::double2{fx, fy};
      std::snprintf(said, sizeof said, " S%.4f %.4f %.4f %.4f Z", c.x, c.y, fx,
                    fy);
    } else if (closes) {
      std::snprintf(said, sizeof said, " Z");
    } else if (!smooth && !handle) {
      std::snprintf(said, sizeof said, " L%.4f %.4f", p.x, p.y);
    } else {
      std::snprintf(said, sizeof said, " S%.4f %.4f %.4f %.4f", in.x, in.y, p.x,
                    p.y);
    }
    if (!doc_say(d, layer, "path", (path + said).c_str())) layer = 0;
  }
  return finish_act(d, layer != 0) ? layer : 0;
}

int doc_extract_sound(Doc& d, int layer) {
  if (!doc_knows(d, layer) || doc_word(d, layer, "kind") != "video")
    return d.error = "only a video's sound is taken out", 0;
  doc_act(d);
  const int made = doc_duplicate(d, layer);
  const bool ok =
      made && doc_set(d, made, "visible", 0) &&
      doc_say(d, made, "name", (doc_name(d, layer) + " (sound)").c_str()) &&
      doc_set(d, layer, "volume", 0);
  return finish_act(d, ok) ? made : 0;
}

int doc_curve(Doc& d, const char* said) {
  if (!said) return d.error = "a stroke of fewer than three points", 0;
  std::istringstream in(said);
  double error = 0.0;
  in >> error;
  std::vector<double> xy;
  // curve-fit-nd rejects zero-length segments.
  for (double x, y; in >> x >> y;)
    if (xy.empty() ||
        std::hypot(x - xy[xy.size() - 2], y - xy.back()) > 0.01 * error)
      xy.push_back(x), xy.push_back(y);
  const unsigned n = (unsigned)(xy.size() / 2);
  if (!(error > 0.0) || n < 3)
    return d.error = "a stroke of fewer than three points", 0;
  const bool closed =
      std::hypot(xy[0] - xy[2 * n - 2], xy[1] - xy[2 * n - 1]) < 4 * error;
  struct FitOut {
    double* cubic = nullptr;
    unsigned *orig = nullptr, *corners = nullptr;
    ~FitOut() { free(cubic), free(orig), free(corners); }
  } fit;
  unsigned cubics = 0, cornersLen = 0;
  if (curve_fit_cubic_to_points_refit_db(
          xy.data(), closed ? n - 1 : n, 2, error,
          CURVE_FIT_CALC_HIGH_QUALITY | (closed ? CURVE_FIT_CALC_CYCLIC : 0),
          nullptr, 0, 70.0 * M_PI / 180.0, &fit.cubic, &cubics, &fit.orig,
          &fit.corners, &cornersLen) ||
      cubics < 2)
    return d.error = "the stroke made no curve", 0;
  doc_act(d);
  int layer = doc_add(d, "shape", "path");
  const DocPlane plane(d, layer, stage_now(d));
  if (layer && !plane.seen) d.error = "its plane is seen edge on", layer = 0;
  if (layer) {
    // part: 0 incoming handle, 1 anchor, 2 outgoing handle.
    const auto at = [&](unsigned k, int part) {
      const double* c = fit.cubic + (k * 3 + part) * 2;
      const math::double2 p = plane.own(c[0], c[1]);
      char one[64];
      std::snprintf(one, sizeof one, "%.4f %.4f", p.x, p.y);
      return std::string(one);
    };
    std::string path = "M" + at(0, 1);
    for (unsigned k = 1; k < cubics + (closed ? 1 : 0); ++k)
      path += " C" + at(k - 1, 2) + " " + at(k % cubics, 0) + " " +
              at(k % cubics, 1);
    if (closed) path += " Z";
    if (!doc_say(d, layer, "path", path.c_str())) layer = 0;
  }
  return finish_act(d, layer != 0) ? layer : 0;
}

int doc_brush(Doc& d, const char* said, int into) {
  if (!said) return d.error = "a stroke of fewer than two points", 0;
  std::istringstream in(said);
  int tool = 1;
  double size = 0.0;
  in >> tool >> size;
  tool = std::clamp(tool, 0, 3);
  std::vector<double> xyp;
  for (double v; in >> v;) xyp.push_back(v);
  if (!(size > 0.0) || xyp.size() < 6)
    return d.error = "a stroke of fewer than two points", 0;
  const std::string was =
      tool == 3 ? doc_word(d, into, "drawing") : std::string();
  if (tool == 3 && was.empty())
    return d.error = "an eraser takes from a drawing: pick one", 0;
  doc_act(d);
  int layer = tool == 3 ? into : doc_add(d, "shape", "path");
  const DocPlane plane(d, layer, stage_now(d));
  if (layer && !plane.seen) d.error = "its plane is seen edge on", layer = 0;
  if (layer) {
    const double wide =
        length(plane.own(xyp[0] + size, xyp[1]) - plane.own(xyp[0], xyp[1]));
    std::string kept = was.empty() ? "" : was + " ; ";
    char one[96];
    std::snprintf(one, sizeof one, "%d %.5f", tool, wide), kept += one;
    for (size_t i = 0; i + 2 < xyp.size(); i += 3) {
      const math::double2 p = plane.own(xyp[i], xyp[i + 1]);
      std::snprintf(one, sizeof one, " %.5f %.5f %.3f", p.x, p.y, xyp[i + 2]),
          kept += one;
    }
    const std::string outline =
        absent_drawing(kept, {}, layer, 0.0, 1000.0, 0.0, true);
    if ((outline.empty() && tool != 3) ||
        !doc_say(d, layer, "drawing", kept.c_str()) ||
        !doc_say(d, layer, "path", outline.c_str()))
      layer = 0;
  }
  return finish_act(d, layer != 0) ? layer : 0;
}

namespace {

struct TextOutlineLayout {
  MotoliiText* text = nullptr;
  std::string words, fontFile, fonts, features, kinsoku, cleanWords;
  float fine = 0.f, lineSpacing = 1.2f, slant = 0.f;
  std::vector<uint8_t> verbs;
  std::vector<float> points;
  std::vector<std::array<float, 5>> lines, letters;
  std::vector<std::array<float, 4>> letterYs;
  float x0 = 0.f, y0 = 0.f, wide = 0.f, tall = 0.f;
  float outline = 0.f, boxW = 0.f, boxH = 0.f;
  float ascent = 0.f, descent = 0.f, trackingPx = 0.f, effectiveSize = 0.f;
  bool vertical = false;
  double size = 1.0, tallBy = 1.0, pxToStage = 1.0;

  ~TextOutlineLayout() {
    if (text) motolii_text_free(text);
  }
};

// Matches fill_colours() in match_look.cpp so stroke padding matches rendering.
bool has_valid_hex_color(const std::string& word) {
  std::istringstream said(word);
  int count = 0;
  bool singleAlpha = false;
  for (std::string tok; said >> tok;) {
    const size_t mark = tok.find('@');
    const std::string_view one =
        mark == std::string::npos ? std::string_view(tok)
                                  : std::string_view(tok).substr(0, mark);
    float rgba[4];
    if (!parse_hex_rgba(one, rgba)) return false;
    if (count == 0 && one.size() == 8) singleAlpha = rgba[3] < 1.f;
    ++count;
  }
  return count > 0 && !(count == 1 && singleAlpha);
}

// Glyph center in layout pixels, matching canvas_type.cpp's single-char box.
void letter_box_center(const TextOutlineLayout& lay, size_t idx, float& lcx,
                       float& lcy) {
  const auto& lt = lay.letters[idx];
  const float adv = lay.vertical ? lt[1] : std::max(0.f, lt[1] - lay.trackingPx);
  const bool hasInkX = lt[3] > lt[2];
  lcx = 0.5f * ((hasInkX ? std::min(lt[0], lt[2]) : lt[0]) +
                (hasInkX ? std::max(lt[0] + adv, lt[3]) : lt[0] + adv));
  const bool hasY = idx < lay.letterYs.size();
  if (lay.vertical && hasY && lay.letterYs[idx][1] > 0.f) {
    const auto& ly = lay.letterYs[idx];
    const float bottom = ly[0] + std::max(0.f, ly[1] - lay.trackingPx);
    float by0 = bottom - lay.ascent, by1 = bottom + lay.descent;
    if (ly[3] > ly[2]) by0 = std::min(by0, ly[2]), by1 = std::max(by1, ly[3]);
    lcy = 0.5f * (by0 + by1);
    return;
  }
  const auto& ln = lay.lines[(size_t)std::clamp(
      (int)std::lround(lt[4]), 0, (int)lay.lines.size() - 1)];
  float by0 = ln[0] - ln[1], by1 = ln[0] + ln[2];
  if (!lay.vertical && hasY && lay.letterYs[idx][3] > lay.letterYs[idx][2]) {
    by0 = std::min(by0, lay.letterYs[idx][2]);
    by1 = std::max(by1, lay.letterYs[idx][3]);
  }
  lcy = 0.5f * (by0 + by1);
}

bool set_space_raw(Doc& d, int layer, const std::string& space) {
  if (space.empty()) return true;
  if (!doc_knows(d, layer, "space", nullptr, space.c_str())) return false;
  // Bypass doc_say's interactive 2.5D<->2D projection.
  return doc_write_word(d, layer, "space", space.c_str());
}

bool set_parent_raw(Doc& d, int layer, double parent) {
  if (!doc_knows(d, layer, "parent", &parent)) return false;
  // Local transforms are already in parent space.
  return doc_write_number(d, layer, "parent", parent);
}

std::vector<std::string> utf8_codepoints(const std::string& s) {
  std::vector<std::string> out;
  for (size_t i = 0; i < s.size();) {
    const unsigned char c = (unsigned char)s[i];
    size_t n = c < 0x80         ? 1
               : (c >> 5) == 6  ? 2
               : (c >> 4) == 14 ? 3
               : (c >> 3) == 30 ? 4
                                : 1;
    n = std::min(n, s.size() - i);
    out.push_back(s.substr(i, n));
    i += n;
  }
  return out;
}

struct TextBounds {
  Rect2f box, ink;
};

bool measure_text_bounds(const std::vector<std::array<float, 5>>& lines,
                         const float* pts, size_t ptCount, TextBounds& out) {
  if (lines.empty()) return false;
  out = TextBounds{};
  out.box = {lines[0][3], lines[0][0] - lines[0][1], lines[0][3],
             lines[0][0] + lines[0][2]};
  for (const auto& l : lines) {
    out.box.x0 = std::min(out.box.x0, l[3]);
    out.box.x1 = std::max(out.box.x1, l[3] + l[4]);
    out.box.y0 = std::min(out.box.y0, l[0] - l[1]);
    out.box.y1 = std::max(out.box.y1, l[0] + l[2]);
  }
  if (pts) {
    for (size_t p = 0; p < ptCount; ++p) {
      out.box.add(pts[2 * p], pts[2 * p + 1]);
      out.ink.add(pts[2 * p], pts[2 * p + 1]);
    }
  }
  return true;
}

std::string serialize_tvg_path(const tvg::PathCommand* cmds, uint32_t cmdCount,
                               const tvg::Point* pts, uint32_t ptCount,
                               double originX, double originY, double scale) {
  if (!cmds || !cmdCount) return {};
  SvgPathBuilder b{{}, originX, originY, scale};
  for (uint32_t c = 0, p = 0; c < cmdCount; ++c) {
    switch (cmds[c]) {
      case tvg::PathCommand::MoveTo:
        if (!pts || p >= ptCount) return b.out;
        b.move(pts[p].x, pts[p].y);
        ++p;
        break;
      case tvg::PathCommand::LineTo:
        if (!pts || p >= ptCount) return b.out;
        b.line(pts[p].x, pts[p].y);
        ++p;
        break;
      case tvg::PathCommand::CubicTo:
        if (!pts || ptCount < 3 || p > ptCount - 3) return b.out;
        b.cubic(pts[p].x, pts[p].y, pts[p + 1].x, pts[p + 1].y, pts[p + 2].x,
                pts[p + 2].y);
        p += 3;
        break;
      case tvg::PathCommand::Close:
        b.close();
        break;
    }
  }
  return b.out;
}

bool layout_text_for_paths(Doc& d, int layer, TextOutlineLayout& out) {
  if (doc_word(d, layer, "kind") != "text")
    return d.error = "only a text layer can be exploded", false;
  out.fontFile = doc_word(d, layer, "file");
  if (!std::filesystem::is_regular_file(out.fontFile))
    return d.error = "the text layer's font file is missing", false;
  const double now = stage_now(d);
  const auto num = [&](const char* k, double def) {
    return doc_number(d, layer, k, now, def);
  };
  const auto word = [&](const char* k) { return doc_word_at(d, layer, k, now); };

  out.words = doc_text_shown(d, layer, now);
  if (out.words.empty())
    out.words = std::filesystem::path(out.fontFile).stem().generic_string();
  out.fonts = out.fontFile;
  if (const std::string fell = type_fallback(out.fontFile, out.words);
      !fell.empty())
    out.fonts += "\n" + fell;

  const int sw = d.stage && d.stage->w > 0 ? d.stage->w : 1920;
  const int sh = d.stage && d.stage->h > 0 ? d.stage->h : 1080;
  const float fine = 0.12f * (float)std::max(sw, sh);
  const float emPx = fine * kPixelsPerPoint;
  const float tracking = (float)num("letter_spacing", 0.0);
  const float align = (float)num("align", 0.0);
  const std::string wrapWord = word("wrap");
  const float wrapAt = (float)num("wrap_at", 0.0);
  const int fxWrap =
      (wrapWord == "character" || wrapWord == "vertical") ? 1
      : wrapWord == "word"                                ? 2
      : wrapWord == "smart"                               ? 3
      : wrapWord == "ellipsis"                            ? 4
      : wrapAt > 0.f                                      ? 2
                                                          : 0;
  const int breakMode = fxWrap == 1 ? 1 : (fxWrap == 2 ? 2 : 0);
  const int vertical =
      (wrapWord == "vertical" || word("writing") == "vertical") ? 1 : 0;
  out.vertical = vertical != 0;
  out.fine = fine;
  out.lineSpacing = (float)num("line_spacing", 1.2);
  out.slant = (float)num("italic", 0.0);
  out.trackingPx = (tracking / 1000.f) * emPx;
  const std::string kinsoku = word("kinsoku");
  out.kinsoku = kinsoku.empty() ? "normal" : kinsoku;
  const std::string metrics = word("metrics");
  out.features = metrics == "proportional" ? "palt kern"
                 : metrics == "half_width" ? "halt"
                                           : "";
  if (const std::string userFeats = word("font_features"); !userFeats.empty()) {
    if (!out.features.empty()) out.features += ", ";
    out.features += userFeats;
  }
  const std::string styles = doc_text_styles_shown(d, layer, now);
  const std::string tabStops = word("tab_stops"), boxShape = word("box_shape");
  const std::string avoidShape = word("avoid_shape"),
                    textLocale = word("text_locale");
  const MotoliiTextExtras extras{
      num("hyphens", 0.0) > 0.5 ? 1 : 0,
      std::max(0, (int)std::lround(num("font_palette", 0.0))),
      tabStops.c_str(),
      boxShape.c_str(),
      avoidShape.c_str(),
      std::max(0.f, (float)num("avoid_pad", 0.3)),
      num("auto_fit", 0.0) > 0.5 ? 1 : 0,
      textLocale.c_str(),
  };

  out.text = motolii_text_new_ex(
      out.words.c_str(), styles.c_str(), out.fonts.c_str(), emPx,
      out.lineSpacing, tracking, out.slant, wrapAt > 0.f ? wrapAt * fine : 0.f,
      breakMode, align, vertical, out.kinsoku.c_str(),
      num("hanging", 0.0) > 0.5 ? 1 : 0, out.features.c_str(), &extras);
  if (!out.text) return d.error = "could not lay out text outlines", false;

  const uint8_t* vptr = nullptr;
  const float* pptr = nullptr;
  int32_t vc = 0, pc = 0;
  motolii_text_path(out.text, &vptr, &vc, &pptr, &pc);
  if (vc > 0 && vptr) out.verbs.assign(vptr, vptr + vc);
  if (pc > 0 && pptr) out.points.assign(pptr, pptr + pc * 2);

  fetch_text_array(out.text, out.lines, motolii_text_lines);
  fetch_text_array(out.text, out.letters, motolii_text_letters);
  fetch_text_array(out.text, out.letterYs, motolii_text_letter_ys);
  motolii_text_font(out.text, &out.ascent, &out.descent);

  const int32_t cleanLen = motolii_text_clean_words(out.text, nullptr, 0);
  if (cleanLen > 0) {
    out.cleanWords.resize((size_t)cleanLen);
    motolii_text_clean_words(out.text, out.cleanWords.data(), cleanLen + 1);
  } else {
    out.cleanWords = out.words;
  }
  const float effSz = motolii_text_effective_size(out.text);
  out.effectiveSize = effSz > 0.f ? effSz : emPx;

  TextBounds bounds;
  if (!measure_text_bounds(out.lines, out.points.data(),
                           out.points.size() / 2, bounds))
    return d.error = "the text has no lines to convert", false;
  out.x0 = bounds.box.x0, out.y0 = bounds.box.y0;
  out.wide = bounds.box.w(), out.tall = bounds.box.h();
  if (out.wide <= 0.f || out.tall <= 0.f)
    return d.error = "the text has no outline to convert", false;

  // Match stroke/rim and text_bg padding from canvas_type.cpp.
  out.outline = 0.f;
  if (d.stage && d.stage->h > 0) {
    constexpr double kStageUnitHigh = 2.0 * 6.0 * (12.0 / 45.0);
    const double units = (double)d.stage->h / kStageUnitHigh;
    if (units > 1e-6) {
      const auto strokePx = [&](const char* k) {
        return (float)((std::max(0.0, num(k, 0.0)) / units) * (double)out.tall);
      };
      if (has_valid_hex_color(word("stroke"))) {
        const float px = strokePx("stroke_width");
        const int edgeAlign = parse_stroke_align(word("stroke_align"));
        out.outline += edgeAlign > 0 ? 2.f * px : edgeAlign < 0 ? 0.f : px;
      }
      for (const std::string& entry : doc_stroke_list(d, layer)) {
        const std::string id = fx_entry_id(entry);
        if (id.empty() || !has_valid_hex_color(word((id + ":stroke").c_str())))
          continue;
        if (parse_stroke_align(word((id + ":stroke_align").c_str())) >= 0)
          out.outline += 2.f * strokePx((id + ":stroke_width").c_str());
      }
    }
  }
  const bool hasBg = has_valid_hex_color(word("text_bg"));
  const float bgPadX =
      hasBg ? std::max(0.f, (float)num("text_bg_pad_x", 0.35)) * emPx : 0.f;
  const float bgPadY =
      hasBg ? std::max(0.f, (float)num("text_bg_pad_y", 0.18)) * emPx : 0.f;
  out.boxW = out.wide + out.outline + 2.f * bgPadX;
  out.boxH = out.tall + out.outline + 2.f * bgPadY;
  out.size = std::max(1e-4, num("size", 1.0));
  const float lineH = out.ascent + out.descent;
  out.tallBy =
      lineH > 0.f ? (double)(out.tall + 2.f * bgPadY) / (double)lineH : 1.0;
  out.pxToStage = out.size * out.tallBy / std::max((double)out.boxH, 1e-6);
  return true;
}

struct SubLoop {
  std::vector<uint8_t> verbs;
  std::vector<float> pts;
  std::vector<std::pair<float, float>> poly;
  Rect2f bounds;
  double absArea = 0.0;
};

bool point_in_poly(float x, float y,
                   const std::vector<std::pair<float, float>>& poly) {
  bool inside = false;
  const size_t n = poly.size();
  for (size_t i = 0, j = n - 1; i < n; j = i++) {
    const float xi = poly[i].first, yi = poly[i].second;
    const float xj = poly[j].first, yj = poly[j].second;
    if (((yi > y) != (yj > y)) &&
        (x < (xj - xi) * (y - yi) / ((yj - yi) + 1e-12f) + xi))
      inside = !inside;
  }
  return inside;
}

std::vector<SubLoop> split_text_subloops(const std::vector<uint8_t>& verbs,
                                         const std::vector<float>& pts) {
  std::vector<SubLoop> loops;
  SubLoop cur;
  float cx = 0.f, cy = 0.f;
  size_t pi = 0;

  const auto finish = [&] {
    if (cur.verbs.empty() || cur.poly.size() < 2) {
      cur = SubLoop{};
      return;
    }
    double area2 = 0.0;
    for (size_t i = 0; i < cur.poly.size(); ++i) {
      const auto& a = cur.poly[i];
      const auto& b = cur.poly[(i + 1) % cur.poly.size()];
      area2 += (double)a.first * b.second - (double)b.first * a.second;
      cur.bounds.add(a.first, a.second);
    }
    cur.absArea = std::fabs(0.5 * area2);
    if (cur.absArea > 1e-4) loops.push_back(std::move(cur));
    cur = SubLoop{};
  };

  for (uint8_t v : verbs) {
    const uint8_t k = v & 3;
    if (k == 0 || k == 1) {
      if (k == 0 && !cur.verbs.empty()) finish();
      if (pi + 1 >= pts.size()) break;
      cx = pts[pi], cy = pts[pi + 1];
      pi += 2;
      cur.verbs.push_back(k);
      cur.pts.push_back(cx);
      cur.pts.push_back(cy);
      cur.poly.emplace_back(cx, cy);
    } else if (k == 2) {
      if (pi + 5 >= pts.size()) break;
      const float x1 = pts[pi], y1 = pts[pi + 1], x2 = pts[pi + 2],
                  y2 = pts[pi + 3], x3 = pts[pi + 4], y3 = pts[pi + 5];
      cur.verbs.push_back(2);
      cur.pts.insert(cur.pts.end(), pts.begin() + (ptrdiff_t)pi,
                     pts.begin() + (ptrdiff_t)(pi + 6));
      pi += 6;
      for (int s = 1; s <= 8; ++s) {
        const float t = (float)s / 8.f, u = 1.f - t;
        const float px = u * u * u * cx + 3.f * u * u * t * x1 +
                         3.f * u * t * t * x2 + t * t * t * x3;
        const float py = u * u * u * cy + 3.f * u * u * t * y1 +
                         3.f * u * t * t * y2 + t * t * t * y3;
        cur.poly.emplace_back(px, py);
      }
      cx = x3, cy = y3;
    } else {
      cur.verbs.push_back(3);
      finish();
    }
  }
  finish();
  return loops;
}

std::string serialize_loops_path(const std::vector<const SubLoop*>& group,
                                 float originX, float originY, double scale) {
  SvgPathBuilder b{{}, originX, originY, scale};
  for (const SubLoop* loop : group) {
    size_t pi = 0;
    for (uint8_t v : loop->verbs) {
      if (v == 0 && pi + 1 < loop->pts.size()) {
        b.move(loop->pts[pi], loop->pts[pi + 1]);
        pi += 2;
      } else if (v == 1 && pi + 1 < loop->pts.size()) {
        b.line(loop->pts[pi], loop->pts[pi + 1]);
        pi += 2;
      } else if (v == 2 && pi + 5 < loop->pts.size()) {
        b.cubic(loop->pts[pi], loop->pts[pi + 1], loop->pts[pi + 2],
                loop->pts[pi + 3], loop->pts[pi + 4], loop->pts[pi + 5]);
        pi += 6;
      } else if (v == 3) {
        b.close();
      }
    }
  }
  return b.out;
}

}  // namespace

std::string doc_shape_svg(Doc& d, int layer, bool scaleByHigh, bool textAsRect,
                          double* outWide, double* outHigh) {
  const double now = stage_now(d);
  const std::string kind = doc_word(d, layer, "kind");
  const bool text = textAsRect && kind == "text";
  const std::string form =
      text ? std::string("rect") : doc_word_at(d, layer, "shape", now);
  if (!text && (kind != "shape" || form.empty() || form == "path" ||
                form == "null" || form == "solid"))
    return "";
  const bool line = form == "line", wave = form == "wave";
  const double high = line ? 0.04 : wave ? 0.3 : 1.0;
  const double wide =
      doc_number(d, layer, "wide", now, shape_default_wide(form));
  if (outWide) *outWide = wide;
  if (outHigh) *outHigh = high;
  const int h = 1024, w = std::max(2, (int)std::lround(1024.0 * wide));
  Canvas2D made;
  tvg::Shape* shape = tvg::Shape::gen();
  if (!shape) return "";
  flat_path(&made, shape, form.c_str(), w, h, 0.f,
            (float)doc_number(d, layer, "points", now,
                              shape_default_points(form)),
            (float)doc_number(d, layer, "inner", now,
                              shape_default_inner(form)),
            0.f, 0.f);
  PathDeform deform = doc_path_deform(d, layer, now);
  if (line) {
    deform.steps.erase(
        std::remove_if(deform.steps.begin(), deform.steps.end(),
                       [](const PathOpStep& s) { return s.kind == 0; }),
        deform.steps.end());
  }
  apply_path_steps(shape, made.plain, made.plainAt, deform.steps,
                   made.plainSide, (float)h, 0.f);
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  std::string path =
      serialize_tvg_path(cmds, cmdsCnt, pts, ptsCnt, 0.5 * w, 0.5 * h,
                         (scaleByHigh ? high : 1.0) / (double)h);
  tvg::Paint::rel(shape);
  return path;
}

bool doc_to_path(Doc& d, int layer) {
  const double now = stage_now(d);
  if (doc_word(d, layer, "kind") == "text") {
    TextOutlineLayout lay;
    if (!layout_text_for_paths(d, layer, lay)) return false;
    const auto loops = split_text_subloops(lay.verbs, lay.points);
    if (loops.empty())
      return d.error = "the text has no outline to make a path of", false;
    std::vector<const SubLoop*> all;
    all.reserve(loops.size());
    for (const auto& l : loops) all.push_back(&l);
    const double boxH = std::max((double)lay.boxH, 1.0);
    const std::string path = serialize_loops_path(
        all, lay.x0 + 0.5f * lay.wide, lay.y0 + 0.5f * lay.tall, 1.0 / boxH);
    if (path.empty())
      return d.error = "it has no outline to make a path of", false;

    // Plain cut text/paths both scale live stroke by plainHigh; non-cut vector
    // text uses strokeScale = tall and scales by tall / boxH.
    const auto shownIt = d.on_stage.shown.find(layer);
    const bool isCutMesh =
        shownIt != d.on_stage.shown.end()
            ? (shownIt->second.drawn && shownIt->second.drawn->cut)
            : (doc_word(d, layer, "stroke_align").empty() ||
               doc_word(d, layer, "stroke_align") == "center");
    const double strokeRatio =
        (!isCutMesh && lay.outline > 0.f && lay.boxH > 0.f)
            ? (double)lay.tall / boxH
            : 1.0;

    // Keep `size` (and its keys) untouched; scaling `scale_x/y` by `tallBy`
    // preserves exact world size and anchor.
    struct PropScale {
      std::string name;
      bool keyed;
      double factor;
      double val;
    };
    std::vector<PropScale> scales;
    const auto addScale = [&](const std::string& prop, double factor,
                              double def, bool onlyIfSet) {
      const bool keyed = doc_keys(d, layer, prop.c_str()) > 0;
      const double v = doc_number(d, layer, prop.c_str(), now, def);
      if (!onlyIfSet || keyed || v > 0.0)
        scales.push_back({prop, keyed, factor, v * factor});
    };
    addScale("scale_x", lay.tallBy, 1.0, false);
    addScale("scale_y", lay.tallBy, 1.0, false);
    if (strokeRatio < 0.999999) {
      addScale("stroke_width", strokeRatio, 0.0, true);
      for (const std::string& entry : doc_stroke_list(d, layer)) {
        if (const std::string id = fx_entry_id(entry); !id.empty())
          addScale(id + ":stroke_width", strokeRatio, 0.0, true);
      }
    }
    doc_act(d);
    bool ok = doc_write_word(d, layer, "kind", "shape") &&
              doc_say(d, layer, "shape", "path") &&
              doc_say(d, layer, "path", path.c_str()) &&
              doc_set(d, layer, "wide", std::max((double)lay.boxW / boxH, 1e-3));
    for (const auto& sc : scales)
      if (ok)
        ok = sc.keyed
                 ? doc_transform_prop(d, layer, sc.name.c_str(), sc.factor, 0.0)
                 : doc_set(d, layer, sc.name.c_str(), sc.val);
    return finish_act(d, ok);
  }
  const std::string form = doc_word(d, layer, "shape");
  if (doc_word(d, layer, "kind") != "shape" || form.empty() || form == "path" ||
      form == "null" || form == "solid")
    return d.error =
               "only a shape of a kind of its own is made a path (not a path, "
               "a null or a solid)",
           false;
  double wide = 1.0, high = 1.0;
  const std::string path = doc_shape_svg(
      d, layer, /*scaleByHigh=*/true, /*textAsRect=*/false, &wide, &high);
  if (path.empty())
    return d.error = "it has no outline to make a path of", false;
  doc_act(d);
  bool ok = doc_say(d, layer, "shape", "path") &&
            doc_say(d, layer, "path", path.c_str()) &&
            doc_set(d, layer, "wide", wide * high);
  if (ok && !doc_word(d, layer, "path_ops").empty())
    ok = doc_say(d, layer, "path_ops", "");
  for (const char* name : {"round", "bloat", "zigzag", "offset", "rough",
                           "resample", "voxel", "path_smooth"})
    if (ok && (doc_keys(d, layer, name) > 0 ||
               doc_number(d, layer, name, now, 0) != 0.0))
      ok = doc_set(d, layer, name, 0.0);
  return finish_act(d, ok);
}

namespace {

struct TextExplodeStyle {
  std::string fill, stroke, space, metrics, fontFeatures;
  double strokeWidth = 0.0, start = 0.0, duration = -1.0, opacity = 1.0,
         italic = 0.0;
  float cx = 0.f, cy = 0.f;
};

bool apply_explode_child_common(Doc& d, int child, int grp,
                                const TextOutlineLayout& lay,
                                const TextExplodeStyle& style, const char* name,
                                float px, float py, bool defaultWhiteFill) {
  bool ok = set_space_raw(d, child, style.space) &&
            doc_say(d, child, "name", name) &&
            doc_set(d, child, "x", ((double)px - style.cx) * lay.pxToStage) &&
            doc_set(d, child, "y", -((double)py - style.cy) * lay.pxToStage) &&
            doc_set(d, child, "start", style.start) &&
            doc_set(d, child, "duration", style.duration) &&
            doc_set(d, child, "opacity", style.opacity) &&
            set_parent_raw(d, child, (double)grp);
  if (ok && (defaultWhiteFill || !style.fill.empty()))
    ok = doc_say(d, child, "fill",
                 style.fill.empty() ? "ffffff" : style.fill.c_str());
  if (ok && !style.stroke.empty())
    ok = doc_say(d, child, "stroke", style.stroke.c_str()) &&
         doc_set(d, child, "stroke_width", style.strokeWidth);
  return ok;
}

int explode_text_letters(Doc& d, const TextOutlineLayout& lay,
                         const std::vector<std::string>& cps, int grp,
                         const TextExplodeStyle& style, bool& ok) {
  const float basePx = lay.fine * kPixelsPerPoint;
  const double fitRatio = (basePx > 0.f && lay.effectiveSize > 0.f)
                              ? (double)lay.effectiveSize / (double)basePx
                              : 1.0;
  const double childSize = lay.size * fitRatio;
  int created = 0;
  for (size_t i = 0; i < cps.size() && i < lay.letters.size() && ok; ++i) {
    const std::string& ch = cps[i];
    if (ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "　")
      continue;
    float lcx = 0.f, lcy = 0.f;
    letter_box_center(lay, i, lcx, lcy);
    // Match standalone glyph ink-to-box offset so kerning/CJK align to 0px.
    const auto& lt = lay.letters[i];
    if (lt[3] > lt[2] && i < lay.letterYs.size() &&
        lay.letterYs[i][3] > lay.letterYs[i][2]) {
      if (MotoliiText* solo = motolii_text_new(
              ch.c_str(), "", lay.fonts.c_str(), lay.effectiveSize,
              lay.lineSpacing, 0.f, lay.slant, 0.f, 0, 0.f,
              lay.vertical ? 1 : 0, lay.kinsoku.c_str(), 0,
              lay.features.c_str())) {
        std::vector<std::array<float, 5>> slines;
        fetch_text_array(solo, slines, motolii_text_lines);
        const uint8_t* sv = nullptr;
        const float* sp = nullptr;
        int32_t svc = 0, spc = 0;
        motolii_text_path(solo, &sv, &svc, &sp, &spc);
        TextBounds sb;
        if (spc > 0 && sp && measure_text_bounds(slines, sp, (size_t)spc, sb) &&
            sb.ink.valid()) {
          lcx = 0.5f * (lt[2] + lt[3]) - (sb.ink.cx() - sb.box.cx());
          lcy = 0.5f * (lay.letterYs[i][2] + lay.letterYs[i][3]) -
                (sb.ink.cy() - sb.box.cy());
        }
        motolii_text_free(solo);
      }
    }
    const int child = doc_add(d, "text", lay.fontFile.c_str());
    if (!child) {
      ok = false;
      break;
    }
    ok = apply_explode_child_common(d, child, grp, lay, style, ch.c_str(), lcx,
                                    lcy, false) &&
         doc_say(d, child, "text", ch.c_str()) &&
         doc_set(d, child, "size", childSize);
    if (ok && lay.vertical) ok = doc_say(d, child, "writing", "vertical");
    if (ok && !style.metrics.empty())
      ok = doc_say(d, child, "metrics", style.metrics.c_str());
    if (ok && !style.fontFeatures.empty())
      ok = doc_say(d, child, "font_features", style.fontFeatures.c_str());
    if (ok && style.italic != 0.0)
      ok = doc_set(d, child, "italic", style.italic);
    if (ok) ++created;
  }
  return created;
}

int explode_text_strokes(Doc& d, const TextOutlineLayout& lay,
                         const std::vector<std::string>& cps, int grp,
                         const TextExplodeStyle& style, bool& ok) {
  // Pair inner holes with their enclosing outer contours by even-odd depth.
  auto loops = split_text_subloops(lay.verbs, lay.points);
  std::sort(loops.begin(), loops.end(),
            [](const SubLoop& a, const SubLoop& b) {
              return a.absArea > b.absArea;
            });

  struct GgPart {
    std::vector<const SubLoop*> loops;
    Rect2f bounds;
  };
  std::vector<GgPart> parts;
  std::vector<int> owner(loops.size(), -1);
  for (size_t i = 0; i < loops.size(); ++i) {
    const float px = loops[i].poly[0].first, py = loops[i].poly[0].second;
    int depth = 0, nearestOuter = -1;
    for (size_t j = 0; j < i; ++j) {
      const Rect2f& b = loops[j].bounds;
      if (px < b.x0 || px > b.x1 || py < b.y0 || py > b.y1) continue;
      if (point_in_poly(px, py, loops[j].poly)) ++depth, nearestOuter = (int)j;
    }
    int gi = -1;
    if ((depth % 2) == 1 && nearestOuter >= 0 &&
        owner[(size_t)nearestOuter] >= 0) {
      gi = owner[(size_t)nearestOuter];
    } else {
      gi = (int)parts.size();
      parts.emplace_back();
    }
    owner[i] = gi;
    parts[(size_t)gi].loops.push_back(&loops[i]);
    parts[(size_t)gi].bounds.add(loops[i].bounds);
  }

  // Quantize X into 8-px columns so the left-to-right comparator is transitive.
  std::sort(parts.begin(), parts.end(), [](const GgPart& a, const GgPart& b) {
    const float ax = a.bounds.cx(), bx = b.bounds.cx();
    const float ay = a.bounds.cy(), by = b.bounds.cy();
    const int colA = (int)std::floor(ax / 8.f), colB = (int)std::floor(bx / 8.f);
    if (colA != colB) return colA < colB;
    return ay != by ? ay < by : ax < bx;
  });

  int created = 0;
  std::vector<int> letterCounts(cps.size(), 0);
  for (size_t pi = 0; pi < parts.size() && ok; ++pi) {
    const auto& part = parts[pi];
    const float pcx = part.bounds.cx(), pcy = part.bounds.cy();
    const float pw = std::max(part.bounds.w(), 1.f);
    const float ph = std::max(part.bounds.h(), 1.f);
    const std::string path =
        serialize_loops_path(part.loops, pcx, pcy, 1.0 / (double)ph);
    if (path.empty()) continue;

    int bestChar = -1;
    float bestDist = 1e30f;
    if (!lay.lines.empty()) {
      for (size_t li = 0; li < lay.letters.size() && li < cps.size(); ++li) {
        float lcx = 0.f, lcy = 0.f;
        letter_box_center(lay, li, lcx, lcy);
        const float dist = std::hypot(pcx - lcx, pcy - lcy);
        if (dist < bestDist) bestDist = dist, bestChar = (int)li;
      }
    }
    const std::string partName =
        bestChar >= 0
            ? cps[(size_t)bestChar] + " #" +
                  std::to_string(++letterCounts[(size_t)bestChar])
            : "Part " + std::to_string(pi + 1);

    const int child = doc_add(d, "shape", "path");
    if (!child) {
      ok = false;
      break;
    }
    const double scale = (double)ph * lay.pxToStage;
    ok = apply_explode_child_common(d, child, grp, lay, style, partName.c_str(),
                                    pcx, pcy, true) &&
         doc_say(d, child, "path", path.c_str()) &&
         doc_set(d, child, "wide", std::max((double)pw / (double)ph, 1e-3)) &&
         doc_set(d, child, "scale_x", scale) &&
         doc_set(d, child, "scale_y", scale);
    if (ok) ++created;
  }
  return created;
}

}  // namespace

int doc_text_explode(Doc& d, int layer, const char* mode) {
  TextOutlineLayout lay;
  if (!layout_text_for_paths(d, layer, lay)) return 0;

  const bool strokesMode = mode && std::string(mode) == "strokes";
  const double now = stage_now(d);
  const auto num = [&](const char* k, double def) {
    return doc_number(d, layer, k, now, def);
  };
  const std::string origName = doc_word(d, layer, "name");
  const std::string baseName = origName.empty() ? lay.words : origName;
  TextExplodeStyle style{
      doc_word(d, layer, "fill"),       doc_word(d, layer, "stroke"),
      doc_word(d, layer, "space"),      doc_word(d, layer, "metrics"),
      doc_word(d, layer, "font_features"),
      num("stroke_width", 0.0),         doc_number(d, layer, "start", 0.0, 0.0),
      doc_lasts(d, layer),              num("opacity", 1.0),
      num("italic", 0.0),               lay.x0 + 0.5f * lay.wide,
      lay.y0 + 0.5f * lay.tall,
  };

  const double origParent = doc_number(d, layer, "parent", 0.0, 0.0);
  const double origSx = num("scale_x", 1.0), origSy = num("scale_y", 1.0),
               origSz = num("scale_z", 1.0);
  const double origRot = num("rotate", 0.0), origRotX = num("rotate_x", 0.0),
               origRotY = num("rotate_y", 0.0);
  // Shift grp origin to the text box center so non-zero anchor produces 0 shift.
  math::float2 ownHalf{
      (float)(0.5 * lay.tallBy * lay.boxW / std::max((double)lay.boxH, 1.0)),
      (float)(0.5 * lay.tallBy)};
  float ownDeep = 0.f;
  if (d.on_stage.shown.count(layer))
    doc_anchor_half(d, layer, &ownHalf, &ownDeep);
  const double rad = (double)TAU / 360.0;
  const math::mat4 rotMat =
      math::mat4::rotation(origRot * rad, math::double3{0, 0, 1}) *
      math::mat4::rotation(origRotY * rad, math::double3{0, 1, 0}) *
      math::mat4::rotation(origRotX * rad, math::double3{1, 0, 0});
  const double effSz = origSz == 0.0 ? 1e-3 : origSz;
  const math::double3 anchorShift =
      (rotMat * math::double4{
                    lay.size * origSx * num("anchor_x", 0.0) * (double)ownHalf.x,
                    lay.size * origSy * num("anchor_y", 0.0) * (double)ownHalf.y,
                    lay.size * effSz * num("anchor_z", 0.0) * (double)ownDeep,
                    0.0})
          .xyz;
  const math::double3 grpPos =
      math::double3{num("x", 0.0), num("y", 0.0), num("z", 0.0)} - anchorShift;

  doc_act(d);
  const int grp = doc_add(d, "shape", "null");
  bool ok = grp != 0;
  if (ok) {
    const std::string gname =
        baseName + (strokesMode ? " (Strokes)" : " (Letters)");
    ok = doc_say(d, grp, "name", gname.c_str()) &&
         doc_set(d, grp, "start", style.start) &&
         doc_set(d, grp, "duration", style.duration) &&
         set_space_raw(d, grp, style.space);
  }

  const auto cps = utf8_codepoints(lay.cleanWords);
  const int created =
      strokesMode ? explode_text_strokes(d, lay, cps, grp, style, ok)
                  : explode_text_letters(d, lay, cps, grp, style, ok);

  if (ok && created == 0) d.error = "the text produced no parts", ok = false;
  if (ok) {
    if (origParent > 0.5) ok = set_parent_raw(d, grp, origParent);
    if (ok)
      ok = doc_set(d, grp, "x", grpPos.x) && doc_set(d, grp, "y", grpPos.y) &&
           doc_set(d, grp, "z", grpPos.z) &&
           doc_set(d, grp, "scale_x", origSx) &&
           doc_set(d, grp, "scale_y", origSy) &&
           doc_set(d, grp, "rotate", origRot) &&
           doc_set(d, grp, "rotate_x", origRotX) &&
           doc_set(d, grp, "rotate_y", origRotY);
    if (ok && origSz > 0.0 && std::fabs(origSz - 1.0) > 1e-9)
      ok = doc_set(d, grp, "scale_z", origSz);
  }
  if (ok) ok = doc_set(d, layer, "visible", 0.0);
  return finish_act(d, ok) ? grp : 0;
}

namespace {

struct SvgPart {
  std::vector<tvg::PathCommand> cmds;
  std::vector<tvg::Point> pts;
  std::string fill;    // "rrggbb" or "none"
  std::string stroke;  // "rrggbb" or ""
  float strokeWidth = 0.f;
};

}  // namespace

int doc_svg_paths(Doc& d, const char* file) {
  if (!file || !*file) return 0;
  tvg::Initializer::init(0);
  tvg::Picture* pic = tvg::Picture::gen();
  if (!pic) return 0;
  if (pic->load(file) != tvg::Result::Success) {
    tvg::Paint::rel(pic);
    return 0;
  }
  std::vector<SvgPart> parts;
  bool faithless = false;
  Rect2f bounds;
  tvg::Accessor* walk = tvg::Accessor::gen();
  if (!walk) {
    tvg::Paint::rel(pic);
    return 0;
  }
  walk->set(
      pic,
      [&](const tvg::Paint* node, void*) {
        if (!node) return true;
        const tvg::Matrix m = const_cast<tvg::Paint*>(node)->transform();
        const bool plain = m.e11 == 1 && m.e12 == 0 && m.e13 == 0 &&
                           m.e21 == 0 && m.e22 == 1 && m.e23 == 0;
        if (node->type() == tvg::Type::Scene) {
          // Group transforms aren't folded into child shapes; fall back to picture.
          if (!plain) faithless = true;
          return true;
        }
        if (node->type() != tvg::Type::Shape) return true;
        const auto* sh = static_cast<const tvg::Shape*>(node);
        const tvg::PathCommand* cmds = nullptr;
        const tvg::Point* pts = nullptr;
        uint32_t cc = 0, pc = 0;
        sh->path(&cmds, &cc, &pts, &pc);
        if (cc == 0 || pc == 0 || !cmds || !pts) return true;
        SvgPart part;
        part.cmds.assign(cmds, cmds + cc);
        part.pts.reserve(pc);
        for (uint32_t i = 0; i < pc; ++i) {
          const float x = m.e11 * pts[i].x + m.e12 * pts[i].y + m.e13;
          const float y = m.e21 * pts[i].x + m.e22 * pts[i].y + m.e23;
          part.pts.push_back({x, y});
          bounds.add(x, y);
        }
        // Gradients can't be kept as plain path shapes; fall back to picture.
        uint8_t r = 0, g = 0, b = 0, a = 0;
        if (sh->fill() != nullptr)
          faithless = true;
        else if (sh->fill(&r, &g, &b, &a) == tvg::Result::Success && a > 0)
          part.fill = rgb_hex(r, g, b);
        else
          part.fill = "none";
        if (const float sw = sh->strokeWidth(); sw > 0.f) {
          if (sh->strokeFill() != nullptr)
            faithless = true;
          else if (sh->strokeFill(&r, &g, &b, &a) == tvg::Result::Success &&
                   a > 0)
            part.stroke = rgb_hex(r, g, b), part.strokeWidth = sw;
        }
        parts.push_back(std::move(part));
        return true;
      },
      nullptr);
  delete walk;
  tvg::Paint::rel(pic);
  if (parts.empty() || faithless || !bounds.valid()) return 0;

  const double s = 1.0 / bounds.h(), cx = bounds.cx(), cy = bounds.cy();
  const double stageH = d.stage && d.stage->h > 0 ? (double)d.stage->h : 1080.0;
  doc_act(d);
  const std::string stem = std::filesystem::path(file).stem().generic_string();
  const int grp = doc_add(d, "shape", "null");
  bool ok = grp != 0;
  if (ok) doc_say(d, grp, "name", (stem.empty() ? "SVG" : stem).c_str());
  for (const SvgPart& part : parts) {
    if (!ok) break;
    const std::string path = serialize_tvg_path(
        part.cmds.data(), (uint32_t)part.cmds.size(), part.pts.data(),
        (uint32_t)part.pts.size(), cx, cy, s);
    if (path.empty()) continue;
    const int lay = doc_add(d, "shape", "path");
    if (!lay) {
      ok = false;
      break;
    }
    ok = doc_say(d, lay, "path", path.c_str()) &&
         doc_say(d, lay, "fill", part.fill.c_str());
    if (ok && !part.stroke.empty())
      ok = doc_say(d, lay, "stroke", part.stroke.c_str()) &&
           doc_set(d, lay, "stroke_width", part.strokeWidth * s * 0.5 * stageH);
    if (ok) ok = doc_parent(d, lay, (double)grp);
  }
  return finish_act(d, ok) ? grp : 0;
}

int doc_psd_import(Doc& d, const char* file) {
  if (!file || !*file) return d.error = "no PSD path given", 0;
  const std::filesystem::path src(file);
  const std::string stem = src.stem().generic_string();
  char tag[32];
  std::snprintf(tag, sizeof tag, "%016llx",
                (unsigned long long)fnv1a64(file, std::strlen(file)));
  const std::filesystem::path outDir =
      src.parent_path() / ".motolii_psd" /
      ((stem.empty() ? "psd" : stem) + "_" + tag);

  PsdDocOut psd;
  std::string why;
  if (!psd_extract_layers(file, outDir.generic_string(), psd, why))
    return d.error = why, 0;
  const double ch = (double)std::max(1, psd.canvas_h);
  const double cw = (double)std::max(1, psd.canvas_w);

  doc_act(d);
  const int grp = doc_add(d, "shape", "null");
  bool ok = grp != 0;
  if (ok) doc_say(d, grp, "name", (stem.empty() ? "PSD" : stem).c_str());

  // psd.layers is bottom-to-top; doc_add puts newer layers in front.
  for (const PsdLayerOut& p : psd.layers) {
    if (!ok) break;
    const int lay = doc_add(d, "image", p.png_path.c_str());
    if (!lay) {
      ok = false;
      break;
    }
    const double cx = ((double)p.left + 0.5 * (double)p.width - 0.5 * cw) / ch;
    const double cy = (0.5 * ch - ((double)p.top + 0.5 * (double)p.height)) / ch;
    ok = doc_say(d, lay, "name", p.name.c_str()) &&
         doc_set(d, lay, "size", (double)p.height / ch) &&
         doc_set(d, lay, "x", cx) && doc_set(d, lay, "y", cy) &&
         doc_set(d, lay, "opacity", p.opacity) &&
         doc_parent(d, lay, (double)grp);
    if (ok && !p.visible) ok = doc_set(d, lay, "visible", 0.0);
    if (ok && p.clipping) ok = doc_set(d, lay, "clip", 1.0);
  }
  return finish_act(d, ok) ? grp : 0;
}

}  // namespace motolii
