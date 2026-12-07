#include "document/edit/paths.h"

#include <filament/Camera.h>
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
// See curve_fit_nd.sh.
#include "curve_fit_nd.h"
}

#include "community/absent_motion/absent_motion.h"
#include "community/css/text.h"
#include "community/psd/psd_layers.h"
#include "base/hash.h"
#include "document/cards.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/stroke_put.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/undo.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::math::mat4;
namespace math = filament::math;

DocPlane::DocPlane(Doc& d, int layer, double now) {
  const math::mat4 at = doc_shown_at(d, layer, now);
  o = doc_seen(d, (at * math::double4{0, 0, 0, 1}).xyz),
  ex = doc_seen(d, (at * math::double4{1, 0, 0, 1}).xyz) - o,
  ey = doc_seen(d, (at * math::double4{0, 1, 0, 1}).xyz) - o;
  det = ex.x * ey.y - ex.y * ey.x, seen = std::fabs(det) > 1e-9;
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
  const double now = d.stage ? d.stage->now : 0.0;
  doc_act(d);
  // The layer is not a path, so the pen begins one.
  if (layer && (!doc_knows(d, layer) || doc_word(d, layer, "shape") != "path"))
    layer = 0;
  // If the path is closed, a click on one of its points removes it, and a click
  // on its outline puts a point there. Otherwise the pen begins another path.
  if (const std::string was = layer ? doc_word(d, layer, "path") : ""; [&] {
        float fx, fy;
        int n;
        return sk_svg_ends(was.c_str(), fx, fy, n) == 4;
      }()) {
    const DocPlane plane(d, layer, now);
    const math::double2 p = plane.own(x, y);
    std::string edited;
    if (plane.seen &&
        sk_svg_edit(was.c_str(), (float)p.x, (float)p.y,
                    (float)(8.0 / std::max(1e-9, length(plane.ex))), edited)) {
      if (!doc_say(d, layer, "path", edited.c_str())) d.act.ok = false;
      return doc_acted(d) ? layer : 0;
    }
    layer = 0;
  }
  if (!layer) layer = doc_add(d, "shape", "path");
  std::string path = layer ? doc_word(d, layer, "path") : "";
  const DocPlane plane(d, layer, now);
  const math::double2 o = plane.o, ex = plane.ex, ey = plane.ey;
  if (layer && !plane.seen) d.error = "the shape is seen edge on", layer = 0;
  const auto own = [&](double px, double py) { return plane.own(px, py); };
  // The path data to append to the path.
  char said[200] = "";
  if (layer) {
    const math::double2 p = own(x, y), in = own(x - hx, y - hy);
    float first_x = 0.f, first_y = 0.f;
    int stretches = 0;
    // Skia's reading of the path (see
    // engine/stage/canvas/skia_path_operations.cpp).
    const int last = sk_svg_ends(path.c_str(), first_x, first_y, stretches);
    const double fx = first_x, fy = first_y;
    const bool smooth = last == 3, handle = hx != 0.0 || hy != 0.0;
    // The click is back on the first point if it is within 8 points of it.
    const bool closes =
        stretches > 0 && last != 4 &&
        length(o + ex * fx - ey * fy - math::double2{x, y}) < 8.0;
    if (path.empty())
      std::snprintf(said, sizeof said, "M%.4f %.4f", p.x, p.y);
    else if (closes)
      std::snprintf(said, sizeof said,
                    smooth || handle ? " S%.4f %.4f %.4f %.4f Z" : " Z",
                    handle ? own(o.x + ex.x * fx - ey.x * fy - hx,
                                 o.y + ex.y * fx - ey.y * fy - hy)
                                 .x
                           : fx,
                    handle ? own(o.x + ex.x * fx - ey.x * fy - hx,
                                 o.y + ex.y * fx - ey.y * fy - hy)
                                 .y
                           : fy,
                    fx, fy);
    else if (!smooth && !handle)
      std::snprintf(said, sizeof said, " L%.4f %.4f", p.x, p.y);
    else
      std::snprintf(said, sizeof said, " S%.4f %.4f %.4f %.4f", in.x, in.y, p.x,
                    p.y);
    if (!doc_say(d, layer, "path", (path + said).c_str())) layer = 0;
  }
  if (!layer) d.act.ok = false;
  return doc_acted(d) ? layer : 0;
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
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? made : 0;
}

int doc_freehand(Doc& d, const char* points) {
  if (!points) return d.error = "a stroke of fewer than three points", 0;
  std::vector<double> xy;
  std::istringstream said(points);
  for (double v; said >> v;) xy.push_back(v);
  if (xy.size() < 6) return d.error = "a stroke of fewer than three points", 0;
  doc_act(d);
  int layer = doc_add(d, "shape", "path");
  const DocPlane plane(d, layer, d.stage ? d.stage->now : 0.0);
  if (layer && !plane.seen) d.error = "its plane is seen edge on", layer = 0;
  if (layer) {
    std::string path;
    char one[160];
    const size_t n = xy.size() / 2;
    for (size_t i = 0; i < n; ++i) {
      const math::double2 p = plane.own(xy[2 * i], xy[2 * i + 1]),
                          q = plane.own(xy[2 * ((i + 1) % n)],
                                        xy[2 * ((i + 1) % n) + 1]);
      if (!i)
        std::snprintf(one, sizeof one, "M%.4f %.4f", p.x, p.y), path += one;
      std::snprintf(one, sizeof one, " Q%.4f %.4f %.4f %.4f", p.x, p.y,
                    (p.x + q.x) / 2, (p.y + q.y) / 2);
      path += one;
    }
    if (!doc_say(d, layer, "path", (path + " Z").c_str())) layer = 0;
  }
  if (!layer) d.act.ok = false;
  return doc_acted(d) ? layer : 0;
}

int doc_curve(Doc& d, const char* said) {
  if (!said) return d.error = "a stroke of fewer than three points", 0;
  std::istringstream in(said);
  double error = 0.0;
  in >> error;
  std::vector<double> xy;
  // Skip a point that is within 1% of `error` of the previous one, since
  // curve-fit-nd does not accept a stretch of no length.
  for (double x, y; in >> x >> y;)
    if (xy.empty() ||
        std::hypot(x - xy[xy.size() - 2], y - xy.back()) > 0.01 * error)
      xy.push_back(x), xy.push_back(y);
  const unsigned n = (unsigned)(xy.size() / 2);
  if (!(error > 0.0) || n < 3)
    return d.error = "a stroke of fewer than three points", 0;
  // The stroke is closed if it ends within four times `error` of where it
  // began.
  const bool closed =
      std::hypot(xy[0] - xy[2 * n - 2], xy[1] - xy[2 * n - 1]) < 4 * error;
  double* cubic = nullptr;
  unsigned cubics = 0, *orig = nullptr, *corners = nullptr, cornersLen = 0;
  if (curve_fit_cubic_to_points_refit_db(
          xy.data(), closed ? n - 1 : n, 2, error,
          CURVE_FIT_CALC_HIGH_QUALITY | (closed ? CURVE_FIT_CALC_CYCLIC : 0),
          nullptr, 0, 70.0 * M_PI / 180.0, &cubic, &cubics, &orig, &corners,
          &cornersLen) ||
      cubics < 2) {
    free(cubic), free(orig), free(corners);
    return d.error = "the stroke made no curve", 0;
  }
  doc_act(d);
  int layer = doc_add(d, "shape", "path");
  const DocPlane plane(d, layer, d.stage ? d.stage->now : 0.0);
  if (layer && !plane.seen) d.error = "its plane is seen edge on", layer = 0;
  if (layer) {
    // Formats one point of cubic k as text. part is 0 for its incoming handle,
    // 1 for the anchor, and 2 for its outgoing handle.
    const auto at = [&](unsigned k, int part) {
      const double* c = cubic + (k * 3 + part) * 2;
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
  free(cubic), free(orig), free(corners);
  if (!layer) d.act.ok = false;
  return doc_acted(d) ? layer : 0;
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
  const DocPlane plane(d, layer, d.stage ? d.stage->now : 0.0);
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
  if (!layer) d.act.ok = false;
  return doc_acted(d) ? layer : 0;
}

namespace {

struct TextOutlineLayout {
  MotoliiText* text = nullptr;
  std::string words;
  std::string fontFile;
  std::string fonts;
  std::string features;
  std::string kinsoku;
  float fine = 0.f;
  float lineSpacing = 1.2f;
  float slant = 0.f;
  std::vector<uint8_t> verbs;
  std::vector<float> points;
  std::vector<std::array<float, 5>> lines;
  std::vector<std::array<float, 5>> letters;
  std::vector<std::array<float, 4>> letterYs;
  float x0 = 0.f, y0 = 0.f, wide = 0.f, tall = 0.f;
  float outline = 0.f, boxW = 0.f, boxH = 0.f;
  float ascent = 0.f, descent = 0.f;
  float trackingPx = 0.f;
  bool vertical = false;
  double size = 1.0;
  double tallBy = 1.0;
  double pxToStage = 1.0;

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
    const std::string one = tok.substr(0, mark);
    if ((one.size() != 6 && one.size() != 8) ||
        one.find_first_not_of("0123456789abcdefABCDEF") != std::string::npos)
      return false;
    if (count == 0 && one.size() == 8)
      singleAlpha = std::strtol(one.substr(6).c_str(), nullptr, 16) < 255;
    ++count;
  }
  return count > 0 && !(count == 1 && singleAlpha);
}

// Computes a glyph's rendered center in layout pixels, matching canvas_type.cpp's
// single-character bounding box for both horizontal and vertical typesetting.
void letter_box_center(const TextOutlineLayout& lay, size_t idx, float& lcx,
                       float& lcy) {
  const auto& lt = lay.letters[idx];
  if (lay.vertical) {
    const float bx0 = lt[3] > lt[2] ? std::min(lt[0], lt[2]) : lt[0];
    const float bx1 =
        lt[3] > lt[2] ? std::max(lt[0] + lt[1], lt[3]) : (lt[0] + lt[1]);
    lcx = 0.5f * (bx0 + bx1);
    if (idx < lay.letterYs.size() && lay.letterYs[idx][1] > 0.f) {
      const auto& ly = lay.letterYs[idx];
      const float advY = std::max(0.f, ly[1] - lay.trackingPx);
      const float lineBottom = ly[0] + advY;
      float by0 = lineBottom - lay.ascent;
      float by1 = lineBottom + lay.descent;
      if (ly[3] > ly[2]) {
        by0 = std::min(by0, ly[2]);
        by1 = std::max(by1, ly[3]);
      }
      lcy = 0.5f * (by0 + by1);
      return;
    }
  } else {
    const float adv = std::max(0.f, lt[1] - lay.trackingPx);
    const float bx0 = lt[3] > lt[2] ? std::min(lt[0], lt[2]) : lt[0];
    const float bx1 =
        lt[3] > lt[2] ? std::max(lt[0] + adv, lt[3]) : (lt[0] + adv);
    lcx = 0.5f * (bx0 + bx1);
    const int lineIdx = std::clamp((int)std::lround(lt[4]), 0,
                                   (int)lay.lines.size() - 1);
    const auto& ln = lay.lines[(size_t)lineIdx];
    float by0 = ln[0] - ln[1], by1 = ln[0] + ln[2];
    if (idx < lay.letterYs.size() &&
        lay.letterYs[idx][3] > lay.letterYs[idx][2]) {
      by0 = std::min(by0, lay.letterYs[idx][2]);
      by1 = std::max(by1, lay.letterYs[idx][3]);
    }
    lcy = 0.5f * (by0 + by1);
    return;
  }
  const int lineIdx = std::clamp((int)std::lround(lt[4]), 0,
                                 (int)lay.lines.size() - 1);
  const auto& ln = lay.lines[(size_t)lineIdx];
  lcy = ln[0] - 0.5f * (ln[1] - ln[2]);
}

bool set_space_raw(Doc& d, int layer, const std::string& space) {
  if (space.empty()) return true;
  if (!doc_knows(d, layer, "space", nullptr, space.c_str())) return false;
  // Write `space` without invoking doc_say's interactive 2.5D<->2D projection.
  return doc_write_word(d, layer, "space", space.c_str());
}

bool set_parent_raw(Doc& d, int layer, double parent) {
  if (!doc_knows(d, layer, "parent", &parent)) return false;
  // Assign `parent` directly when local transforms are already in parent space.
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
    if (i + n > s.size()) n = s.size() - i;
    out.push_back(s.substr(i, n));
    i += n;
  }
  return out;
}

struct TextBounds {
  float boxX0 = 0.f, boxY0 = 0.f, boxX1 = 0.f, boxY1 = 0.f;
  float inkX0 = 1e30f, inkY0 = 1e30f, inkX1 = -1e30f, inkY1 = -1e30f;
  bool hasInk() const { return inkX1 > inkX0 && inkY1 > inkY0; }
};

bool measure_text_bounds(const std::vector<std::array<float, 5>>& lines,
                         const float* pts, size_t ptCount, TextBounds& out) {
  if (lines.empty()) return false;
  out = TextBounds{};
  out.boxX0 = lines[0][3];
  out.boxX1 = out.boxX0;
  out.boxY0 = lines[0][0] - lines[0][1];
  out.boxY1 = lines.back()[0] + lines.back()[2];
  for (const auto& l : lines) {
    out.boxX0 = std::min(out.boxX0, l[3]);
    out.boxX1 = std::max(out.boxX1, l[3] + l[4]);
  }
  if (pts) {
    for (size_t p = 0; p < ptCount; ++p) {
      const float px = pts[2 * p], py = pts[2 * p + 1];
      out.boxX0 = std::min(out.boxX0, px);
      out.boxX1 = std::max(out.boxX1, px);
      out.boxY0 = std::min(out.boxY0, py);
      out.boxY1 = std::max(out.boxY1, py);
      out.inkX0 = std::min(out.inkX0, px);
      out.inkX1 = std::max(out.inkX1, px);
      out.inkY0 = std::min(out.inkY0, py);
      out.inkY1 = std::max(out.inkY1, py);
    }
  }
  return true;
}

std::string serialize_tvg_path(const tvg::PathCommand* cmds, uint32_t cmdCount,
                               const tvg::Point* pts, uint32_t ptCount,
                               double originX, double originY, double scale) {
  if (!cmds || !cmdCount) return {};
  std::string path;
  char one[96];
  const auto fmt = [&](const tvg::Point& p) {
    std::snprintf(one, sizeof one, "%.5f %.5f", ((double)p.x - originX) * scale,
                  ((double)p.y - originY) * scale);
    return std::string(one);
  };
  for (uint32_t c = 0, p = 0; c < cmdCount; ++c) {
    switch (cmds[c]) {
      case tvg::PathCommand::MoveTo:
        if (!pts || p >= ptCount) return path;
        path += (path.empty() ? "M" : " M") + fmt(pts[p++]);
        break;
      case tvg::PathCommand::LineTo:
        if (!pts || p >= ptCount) return path;
        path += " L" + fmt(pts[p++]);
        break;
      case tvg::PathCommand::CubicTo:
        if (!pts || ptCount < 3 || p > ptCount - 3) return path;
        path += " C" + fmt(pts[p]) + " " + fmt(pts[p + 1]) + " " +
                fmt(pts[p + 2]);
        p += 3;
        break;
      case tvg::PathCommand::Close:
        path += " Z";
        break;
    }
  }
  return path;
}

bool layout_text_for_paths(Doc& d, int layer, TextOutlineLayout& out) {
  if (doc_word(d, layer, "kind") != "text") {
    d.error = "only a text layer can be exploded";
    return false;
  }
  out.fontFile = doc_word(d, layer, "file");
  if (!std::filesystem::is_regular_file(out.fontFile)) {
    d.error = "the text layer's font file is missing";
    return false;
  }
  const double now = d.stage ? d.stage->now : 0.0;
  out.words = doc_text_shown(d, layer, now);
  if (out.words.empty())
    out.words = std::filesystem::path(out.fontFile).stem().generic_string();
  std::string fonts = out.fontFile;
  if (const std::string fell = type_fallback(out.fontFile, out.words);
      !fell.empty())
    fonts += "\n" + fell;

  const int sw = d.stage && d.stage->w > 0 ? d.stage->w : 1920;
  const int sh = d.stage && d.stage->h > 0 ? d.stage->h : 1080;
  const float fine = 0.12f * (float)std::max(sw, sh);
  constexpr float kPixelsPerPoint = 96.f / 72.f;
  const float lineSpacing = (float)doc_number(d, layer, "line_spacing", now, 1.2);
  const float tracking = (float)doc_number(d, layer, "letter_spacing", now, 0.0);
  const float slant = (float)doc_number(d, layer, "italic", now, 0.0);
  const float align = (float)doc_number(d, layer, "align", now, 0.0);
  const std::string wrapWord = doc_word(d, layer, "wrap");
  const float wrapAt = (float)doc_number(d, layer, "wrap_at", now, 0.0);
  const int fxWrap =
      (wrapWord == "anywhere" || wrapWord == "character" ||
       wrapWord == "vertical")
          ? 1
      : wrapWord == "word"     ? 2
      : wrapWord == "smart"    ? 3
      : wrapWord == "ellipsis" ? 4
      : wrapAt > 0.f           ? 2
                               : 0;
  const int breakMode = fxWrap == 1 ? 1 : (fxWrap == 2 ? 2 : 0);
  const int vertical =
      (wrapWord == "vertical" || doc_word(d, layer, "writing") == "vertical")
          ? 1
          : 0;
  out.vertical = vertical != 0;
  out.fine = fine;
  out.lineSpacing = lineSpacing;
  out.slant = slant;
  out.trackingPx = (tracking / 1000.f) * fine * kPixelsPerPoint;
  const std::string kinsoku = doc_word(d, layer, "kinsoku");
  out.kinsoku = kinsoku.empty() ? "normal" : kinsoku;
  const int hanging = doc_number(d, layer, "hanging", now, 0.0) > 0.5 ? 1 : 0;
  const std::string metrics = doc_word(d, layer, "metrics");
  std::string features;
  if (metrics == "proportional")
    features = "palt kern";
  else if (metrics == "half_width")
    features = "halt";
  const std::string userFeats = doc_word(d, layer, "font_features");
  if (!userFeats.empty()) {
    if (!features.empty()) features += ", ";
    features += userFeats;
  }
  out.fonts = fonts;
  out.features = features;
  const std::string styles = doc_text_styles_shown(d, layer, now);
  const std::string tabStops = doc_word(d, layer, "tab_stops");
  const std::string boxShape = doc_word(d, layer, "box_shape");
  const std::string avoidShape = doc_word(d, layer, "avoid_shape");
  const std::string textLocale = doc_word(d, layer, "text_locale");
  const MotoliiTextExtras extras{
      doc_number(d, layer, "hyphens", now, 0.0) > 0.5 ? 1 : 0,
      std::max(0, (int)std::lround(doc_number(d, layer, "font_palette", now, 0.0))),
      tabStops.c_str(),
      boxShape.c_str(),
      avoidShape.c_str(),
      std::max(0.f, (float)doc_number(d, layer, "avoid_pad", now, 0.3)),
      doc_number(d, layer, "auto_fit", now, 0.0) > 0.5 ? 1 : 0,
      textLocale.c_str(),
  };

  out.text = motolii_text_new_ex(
      out.words.c_str(), styles.c_str(), fonts.c_str(),
      fine * kPixelsPerPoint, lineSpacing, tracking, slant,
      wrapAt > 0.f ? wrapAt * fine : 0.f, breakMode, align, vertical,
      out.kinsoku.c_str(), hanging, features.c_str(), &extras);
  if (!out.text) {
    d.error = "could not lay out text outlines";
    return false;
  }

  const uint8_t* vptr = nullptr;
  const float* pptr = nullptr;
  int32_t vc = 0, pc = 0;
  motolii_text_path(out.text, &vptr, &vc, &pptr, &pc);
  if (vc > 0 && vptr) out.verbs.assign(vptr, vptr + vc);
  if (pc > 0 && pptr) out.points.assign(pptr, pptr + pc * 2);

  const int32_t nl = motolii_text_lines(out.text, nullptr);
  out.lines.resize((size_t)std::max(0, nl));
  if (nl > 0) motolii_text_lines(out.text, out.lines[0].data());

  const int32_t nc = motolii_text_letters(out.text, nullptr);
  out.letters.resize((size_t)std::max(0, nc));
  if (nc > 0) motolii_text_letters(out.text, out.letters[0].data());

  const int32_t ny = motolii_text_letter_ys(out.text, nullptr);
  out.letterYs.resize((size_t)std::max(0, ny));
  if (ny > 0) motolii_text_letter_ys(out.text, out.letterYs[0].data());

  motolii_text_font(out.text, &out.ascent, &out.descent);

  TextBounds bounds;
  if (!measure_text_bounds(out.lines, out.points.data(),
                           out.points.size() / 2, bounds)) {
    d.error = "the text has no lines to convert";
    return false;
  }
  out.x0 = bounds.boxX0;
  out.y0 = bounds.boxY0;
  out.wide = bounds.boxX1 - bounds.boxX0;
  out.tall = bounds.boxY1 - bounds.boxY0;
  if (out.wide <= 0.f || out.tall <= 0.f) {
    d.error = "the text has no outline to convert";
    return false;
  }
  // Account for stroke/rim padding added by canvas_type.cpp so converted glyph
  // coordinates and ownHalf match the rendered text box.
  out.outline = 0.f;
  if (d.stage && d.stage->camera && d.stage->h > 0) {
    const math::double4 up = d.stage->camera->getProjectionMatrix() *
                             d.stage->camera->getViewMatrix() *
                             math::double4{0, 1, 0, 1};
    const double units =
        std::fabs(up.w) > 1e-9 ? 0.5 * (double)d.stage->h * up.y / up.w : 0.0;
    if (units > 1e-6) {
      if (has_valid_hex_color(doc_word(d, layer, "stroke"))) {
        const double sw =
            std::max(0.0, doc_number(d, layer, "stroke_width", now, 0.0));
        const float strokePx = (float)((sw / units) * (double)out.tall);
        const std::string sa = doc_word(d, layer, "stroke_align");
        const int edgeAlign = sa == "inside" ? -1 : sa == "outside" ? 1 : 0;
        out.outline += edgeAlign > 0   ? 2.f * strokePx
                       : edgeAlign < 0 ? 0.f
                                       : strokePx;
      }
      for (const std::string& entry : doc_stroke_list(d, layer)) {
        const std::string id = fx_entry_id(entry);
        if (id.empty()) continue;
        if (!has_valid_hex_color(doc_word(d, layer, (id + ":stroke").c_str())))
          continue;
        const std::string sa =
            doc_word(d, layer, (id + ":stroke_align").c_str());
        const int rimAlign = sa == "inside" ? -1 : sa == "outside" ? 1 : 0;
        if (rimAlign >= 0) {
          const double rw = std::max(
              0.0,
              doc_number(d, layer, (id + ":stroke_width").c_str(), now, 0.0));
          out.outline += 2.f * (float)((rw / units) * (double)out.tall);
        }
      }
    }
  }
  out.boxW = out.wide + out.outline;
  out.boxH = out.tall + out.outline;
  out.size = std::max(1e-4, doc_number(d, layer, "size", now, 1.0));
  const float lineH = out.ascent + out.descent;
  out.tallBy = lineH > 0.f ? (double)out.tall / (double)lineH : 1.0;
  out.pxToStage = out.size * out.tallBy / std::max((double)out.boxH, 1e-6);
  return true;
}

struct SubLoop {
  std::vector<uint8_t> verbs;
  std::vector<float> pts;
  std::vector<std::pair<float, float>> poly;
  float minX = 1e30f, minY = 1e30f, maxX = -1e30f, maxY = -1e30f;
  double absArea = 0.0;
};

bool point_in_poly(float x, float y,
                   const std::vector<std::pair<float, float>>& poly) {
  bool inside = false;
  const size_t n = poly.size();
  for (size_t i = 0, j = n - 1; i < n; j = i++) {
    const float xi = poly[i].first, yi = poly[i].second;
    const float xj = poly[j].first, yj = poly[j].second;
    const bool hit = ((yi > y) != (yj > y)) &&
                     (x < (xj - xi) * (y - yi) / ((yj - yi) + 1e-12f) + xi);
    if (hit) inside = !inside;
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
      cur.minX = std::min(cur.minX, a.first);
      cur.maxX = std::max(cur.maxX, a.first);
      cur.minY = std::min(cur.minY, a.second);
      cur.maxY = std::max(cur.maxY, a.second);
    }
    cur.absArea = std::fabs(0.5 * area2);
    if (cur.absArea > 1e-4) loops.push_back(std::move(cur));
    cur = SubLoop{};
  };

  for (uint8_t v : verbs) {
    const uint8_t k = v & 3;
    if (k == 0) {
      if (!cur.verbs.empty()) finish();
      if (pi + 1 >= pts.size()) break;
      cx = pts[pi];
      cy = pts[pi + 1];
      pi += 2;
      cur.verbs.push_back(0);
      cur.pts.push_back(cx);
      cur.pts.push_back(cy);
      cur.poly.emplace_back(cx, cy);
    } else if (k == 1) {
      if (pi + 1 >= pts.size()) break;
      cx = pts[pi];
      cy = pts[pi + 1];
      pi += 2;
      cur.verbs.push_back(1);
      cur.pts.push_back(cx);
      cur.pts.push_back(cy);
      cur.poly.emplace_back(cx, cy);
    } else if (k == 2) {
      if (pi + 5 >= pts.size()) break;
      const float x1 = pts[pi], y1 = pts[pi + 1];
      const float x2 = pts[pi + 2], y2 = pts[pi + 3];
      const float x3 = pts[pi + 4], y3 = pts[pi + 5];
      pi += 6;
      cur.verbs.push_back(2);
      for (int j = 0; j < 6; ++j) cur.pts.push_back(pts[pi - 6 + j]);
      for (int s = 1; s <= 8; ++s) {
        const float t = (float)s / 8.f, u = 1.f - t;
        const float px = u * u * u * cx + 3.f * u * u * t * x1 +
                         3.f * u * t * t * x2 + t * t * t * x3;
        const float py = u * u * u * cy + 3.f * u * u * t * y1 +
                         3.f * u * t * t * y2 + t * t * t * y3;
        cur.poly.emplace_back(px, py);
      }
      cx = x3;
      cy = y3;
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
  std::string path;
  char one[96];
  const auto fmt = [&](float x, float y) {
    std::snprintf(one, sizeof one, "%.5f %.5f", ((double)x - originX) * scale,
                  ((double)y - originY) * scale);
    return std::string(one);
  };
  for (const SubLoop* loop : group) {
    size_t pi = 0;
    for (uint8_t v : loop->verbs) {
      if (v == 0 && pi + 1 < loop->pts.size()) {
        path += (path.empty() ? "M" : " M") + fmt(loop->pts[pi], loop->pts[pi + 1]);
        pi += 2;
      } else if (v == 1 && pi + 1 < loop->pts.size()) {
        path += " L" + fmt(loop->pts[pi], loop->pts[pi + 1]);
        pi += 2;
      } else if (v == 2 && pi + 5 < loop->pts.size()) {
        path += " C" + fmt(loop->pts[pi], loop->pts[pi + 1]) + " " +
                fmt(loop->pts[pi + 2], loop->pts[pi + 3]) + " " +
                fmt(loop->pts[pi + 4], loop->pts[pi + 5]);
        pi += 6;
      } else if (v == 3) {
        path += " Z";
      }
    }
  }
  return path;
}

}  // namespace

std::string doc_shape_svg(Doc& d, int layer, bool scaleByHigh, bool textAsRect,
                          double* outWide, double* outHigh) {
  const std::string kind = doc_word(d, layer, "kind");
  const bool text = textAsRect && kind == "text";
  const std::string form =
      text ? std::string("rect") : doc_word(d, layer, "shape");
  if (!text && (kind != "shape" || form.empty() || form == "path" ||
                form == "null" || form == "solid"))
    return "";
  const bool line = form == "line", wave = form == "wave";
  const double high = line   ? 0.04
                      : wave ? 0.3
                             : 1.0,
               wide = doc_number(d, layer, "wide", 0,
                                 line   ? 25
                                 : wave ? 10
                                        : 1);
  if (outWide) *outWide = wide;
  if (outHigh) *outHigh = high;
  const int h = 1024, w = std::max(2, (int)std::lround(1024.0 * wide));
  Canvas2D made;
  tvg::Shape* shape = tvg::Shape::gen();
  if (!shape) return "";
  flat_path(&made, shape, form.c_str(), w, h, 0.f,
            (float)doc_number(d, layer, "points", 0,
                              form == "star"       ? 5
                              : form == "rect"     ? 4
                              : form == "arc"      ? 270
                              : form == "squircle" ? 4
                              : form == "cog"      ? 12
                              : form == "spiral"   ? 3
                              : wave               ? 4
                                                   : 6),
            (float)doc_number(d, layer, "inner", 0,
                              form == "cog"       ? 0.2
                              : form == "arc"     ? 0.3
                              : form == "spiral"  ? 0.1
                              : form == "chamfer" ? 0.3
                              : form == "rect"    ? 0.0
                                                  : 0.5),
            0.f, 0.f);
  const double now = d.stage ? d.stage->now : 0.0;
  const auto num = [&](const char* name, double usual) {
    return (float)doc_number(d, layer, name, now, usual);
  };
  std::vector<PathOpStep> steps;
  if (!line && num("round", 0) > 0.f)
    steps.push_back({0, num("round", 0), 0.f, 0.f});
  if (const float b = num("bloat", 0); b != 0.f)
    steps.push_back({1, b, 0.f, 0.f});
  if (const float z = num("zigzag", 0); z != 0.f)
    steps.push_back({2, z, num("zigzag_ridges", 5), num("zigzag_smooth", 0)});
  if (const float o = num("offset", 0); o != 0.f)
    steps.push_back({3, o, 0.f, 0.f});
  apply_path_steps(shape, made.plain, made.plainAt, steps, made.plainSide,
                   (float)h, 0.f);
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  const double scale = (scaleByHigh ? high : 1.0) / (double)h;
  std::string path =
      serialize_tvg_path(cmds, cmdsCnt, pts, ptsCnt, 0.5 * w, 0.5 * h, scale);
  tvg::Paint::rel(shape);
  return path;
}

bool doc_to_path(Doc& d, int layer) {
  if (doc_word(d, layer, "kind") == "text") {
    TextOutlineLayout lay;
    if (!layout_text_for_paths(d, layer, lay)) return false;
    const auto loops = split_text_subloops(lay.verbs, lay.points);
    if (loops.empty()) {
      d.error = "the text has no outline to make a path of";
      return false;
    }
    std::vector<const SubLoop*> all;
    all.reserve(loops.size());
    for (const auto& l : loops) all.push_back(&l);
    const float cx = lay.x0 + 0.5f * lay.wide, cy = lay.y0 + 0.5f * lay.tall;
    const double boxH = std::max((double)lay.boxH, 1.0);
    const std::string path = serialize_loops_path(all, cx, cy, 1.0 / boxH);
    if (path.empty()) return d.error = "it has no outline to make a path of", false;
    const double now = d.stage ? d.stage->now : 0.0;
    const double wideRatio = std::max((double)lay.boxW / boxH, 1e-3);
    // Keep `size` (and any `size` keyframes) untouched: `doc_place` multiplies
    // `size * scale`, and the text mesh height was `tallBy` (vs `1.0` for path),
    // so scaling `scale_x/y` by `tallBy` preserves exact world size & anchor.
    const bool sxKeyed = doc_keys(d, layer, "scale_x") > 0;
    const bool syKeyed = doc_keys(d, layer, "scale_y") > 0;
    const double sx = doc_number(d, layer, "scale_x", now, 1.0) * lay.tallBy;
    const double sy = doc_number(d, layer, "scale_y", now, 1.0) * lay.tallBy;
    // Plain cut text and cut paths both scale live stroke width by plainHigh
    // in evaluate_cut_shape, so stroke_width stays unchanged for cut meshes;
    // non-cut vector text uses strokeScale = tall and scales by tall / boxH.
    const auto shownIt = d.on_stage.shown.find(layer);
    const bool isCutMesh = shownIt != d.on_stage.shown.end()
                               ? (shownIt->second.drawn &&
                                  shownIt->second.drawn->cut)
                               : (doc_word(d, layer, "stroke_align").empty() ||
                                  doc_word(d, layer, "stroke_align") == "center");
    const double strokeRatio =
        (!isCutMesh && lay.outline > 0.f && lay.boxH > 0.f)
            ? (double)lay.tall / boxH
            : 1.0;
    const bool swKeyed = doc_keys(d, layer, "stroke_width") > 0;
    const double sw = doc_number(d, layer, "stroke_width", now, 0.0);
    struct RimScale {
      std::string prop;
      bool keyed;
      double val;
    };
    std::vector<RimScale> rimScales;
    if (strokeRatio < 0.999999) {
      for (const std::string& entry : doc_stroke_list(d, layer)) {
        const std::string id = fx_entry_id(entry);
        if (id.empty()) continue;
        const std::string prop = id + ":stroke_width";
        const bool k = doc_keys(d, layer, prop.c_str()) > 0;
        const double v = doc_number(d, layer, prop.c_str(), now, 0.0);
        if (k || v > 0.0) rimScales.push_back({prop, k, v});
      }
    }
    doc_act(d);
    const auto scaleProp = [&](const char* name, bool keyed, double factor,
                               double scaledStatic) {
      if (keyed) return doc_transform_prop(d, layer, name, factor, 0.0);
      return doc_set(d, layer, name, scaledStatic);
    };
    bool ok = doc_write_word(d, layer, "kind", "shape") &&
              doc_say(d, layer, "shape", "path") &&
              doc_say(d, layer, "path", path.c_str()) &&
              doc_set(d, layer, "wide", wideRatio) &&
              scaleProp("scale_x", sxKeyed, lay.tallBy, sx) &&
              scaleProp("scale_y", syKeyed, lay.tallBy, sy);
    if (ok && strokeRatio < 0.999999 && (swKeyed || sw > 0.0))
      ok = scaleProp("stroke_width", swKeyed, strokeRatio, sw * strokeRatio);
    for (const auto& r : rimScales)
      if (ok)
        ok = scaleProp(r.prop.c_str(), r.keyed, strokeRatio,
                       r.val * strokeRatio);
    if (!ok) d.act.ok = false;
    return doc_acted(d) && ok;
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
  for (const char* name : {"round", "bloat", "zigzag", "offset"})
    if (ok && doc_number(d, layer, name, 0, 0) != 0.0)
      ok = doc_set(d, layer, name, 0.0);
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

namespace {

struct TextExplodeStyle {
  std::string fill;
  std::string stroke;
  std::string space;
  std::string metrics;
  std::string fontFeatures;
  double strokeWidth = 0.0;
  double start = 0.0;
  double duration = -1.0;
  double opacity = 1.0;
  double italic = 0.0;
  float cx = 0.f;
  float cy = 0.f;
};

int explode_text_letters(Doc& d, const TextOutlineLayout& lay,
                         const std::vector<std::string>& cps, int grp,
                         const TextExplodeStyle& style, bool& ok) {
  constexpr float kPixelsPerPoint = 96.f / 72.f;
  int created = 0;
  for (size_t i = 0; i < cps.size() && i < lay.letters.size() && ok; ++i) {
    const std::string& ch = cps[i];
    if (ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "　")
      continue;
    float lcx = 0.f, lcy = 0.f;
    letter_box_center(lay, i, lcx, lcy);
    // Match the standalone single-glyph layer's ink-to-box offset so kerning
    // pairs (e.g. "Wo"), CJK punctuation, and vertical forms align to 0px.
    const auto& lt = lay.letters[i];
    if (lt[3] > lt[2] && i < lay.letterYs.size() &&
        lay.letterYs[i][3] > lay.letterYs[i][2]) {
      MotoliiText* solo = motolii_text_new(
          ch.c_str(), "", lay.fonts.c_str(), lay.fine * kPixelsPerPoint,
          lay.lineSpacing, 0.f, lay.slant, 0.f, 0, 0.f, lay.vertical ? 1 : 0,
          lay.kinsoku.c_str(), 0, lay.features.c_str());
      if (solo) {
        const int32_t snl = motolii_text_lines(solo, nullptr);
        std::vector<std::array<float, 5>> slines((size_t)std::max(0, snl));
        if (snl > 0) motolii_text_lines(solo, slines[0].data());
        const uint8_t* sv = nullptr;
        const float* sp = nullptr;
        int32_t svc = 0, spc = 0;
        motolii_text_path(solo, &sv, &svc, &sp, &spc);
        TextBounds soloBounds;
        if (spc > 0 && sp &&
            measure_text_bounds(slines, sp, (size_t)spc, soloBounds) &&
            soloBounds.hasInk()) {
          const float soloBoxCx = 0.5f * (soloBounds.boxX0 + soloBounds.boxX1);
          const float soloBoxCy = 0.5f * (soloBounds.boxY0 + soloBounds.boxY1);
          const float soloInkCx = 0.5f * (soloBounds.inkX0 + soloBounds.inkX1);
          const float soloInkCy = 0.5f * (soloBounds.inkY0 + soloBounds.inkY1);
          const float origInkCx = 0.5f * (lt[2] + lt[3]);
          const float origInkCy =
              0.5f * (lay.letterYs[i][2] + lay.letterYs[i][3]);
          lcx = origInkCx - (soloInkCx - soloBoxCx);
          lcy = origInkCy - (soloInkCy - soloBoxCy);
        }
        motolii_text_free(solo);
      }
    }
    const int child = doc_add(d, "text", lay.fontFile.c_str());
    if (!child) {
      ok = false;
      break;
    }
    ok = set_space_raw(d, child, style.space) &&
         doc_say(d, child, "text", ch.c_str()) &&
         doc_say(d, child, "name", ch.c_str()) &&
         doc_set(d, child, "size", lay.size) &&
         doc_set(d, child, "x", ((double)lcx - style.cx) * lay.pxToStage) &&
         doc_set(d, child, "y", -((double)lcy - style.cy) * lay.pxToStage) &&
         doc_set(d, child, "start", style.start) &&
         doc_set(d, child, "duration", style.duration) &&
         doc_set(d, child, "opacity", style.opacity) &&
         set_parent_raw(d, child, (double)grp);
    if (ok && lay.vertical) ok = doc_say(d, child, "writing", "vertical");
    if (ok && !style.metrics.empty())
      ok = doc_say(d, child, "metrics", style.metrics.c_str());
    if (ok && !style.fontFeatures.empty())
      ok = doc_say(d, child, "font_features", style.fontFeatures.c_str());
    if (ok && style.italic != 0.0)
      ok = doc_set(d, child, "italic", style.italic);
    if (ok && !style.fill.empty())
      ok = doc_say(d, child, "fill", style.fill.c_str());
    if (ok && !style.stroke.empty())
      ok = doc_say(d, child, "stroke", style.stroke.c_str()) &&
           doc_set(d, child, "stroke_width", style.strokeWidth);
    if (ok) ++created;
  }
  return created;
}

int explode_text_strokes(Doc& d, const TextOutlineLayout& lay,
                         const std::vector<std::string>& cps, int grp,
                         const TextExplodeStyle& style, bool& ok) {
  // Pair inner holes with their enclosing outer contours by even-odd depth.
  auto loops = split_text_subloops(lay.verbs, lay.points);
  std::sort(loops.begin(), loops.end(), [](const SubLoop& a, const SubLoop& b) {
    return a.absArea > b.absArea;
  });

  struct GgPart {
    std::vector<const SubLoop*> loops;
    float minX = 1e30f, minY = 1e30f, maxX = -1e30f, maxY = -1e30f;
  };
  std::vector<GgPart> parts;
  std::vector<int> owner(loops.size(), -1);
  for (size_t i = 0; i < loops.size(); ++i) {
    const float px = loops[i].poly[0].first, py = loops[i].poly[0].second;
    int depth = 0, nearestOuter = -1;
    for (size_t j = 0; j < i; ++j) {
      if (px < loops[j].minX || px > loops[j].maxX || py < loops[j].minY ||
          py > loops[j].maxY)
        continue;
      if (point_in_poly(px, py, loops[j].poly)) {
        ++depth;
        nearestOuter = (int)j;
      }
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
    auto& g = parts[(size_t)gi];
    g.loops.push_back(&loops[i]);
    g.minX = std::min(g.minX, loops[i].minX);
    g.minY = std::min(g.minY, loops[i].minY);
    g.maxX = std::max(g.maxX, loops[i].maxX);
    g.maxY = std::max(g.maxY, loops[i].maxY);
  }

  // Quantize X into 8-px columns so the left-to-right comparator is transitive.
  std::sort(parts.begin(), parts.end(), [](const GgPart& a, const GgPart& b) {
    const float ax = 0.5f * (a.minX + a.maxX), bx = 0.5f * (b.minX + b.maxX);
    const float ay = 0.5f * (a.minY + a.maxY), by = 0.5f * (b.minY + b.maxY);
    const int colA = (int)std::floor(ax / 8.f);
    const int colB = (int)std::floor(bx / 8.f);
    if (colA != colB) return colA < colB;
    if (ay != by) return ay < by;
    return ax < bx;
  });

  int created = 0;
  std::vector<int> letterCounts(cps.size(), 0);
  for (size_t pi = 0; pi < parts.size() && ok; ++pi) {
    const auto& part = parts[pi];
    const float pcx = 0.5f * (part.minX + part.maxX);
    const float pcy = 0.5f * (part.minY + part.maxY);
    const float pw = std::max(part.maxX - part.minX, 1.f);
    const float ph = std::max(part.maxY - part.minY, 1.f);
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
    std::string partName = "Part " + std::to_string(pi + 1);
    if (bestChar >= 0) {
      const int idx = ++letterCounts[(size_t)bestChar];
      partName = cps[(size_t)bestChar] + " #" + std::to_string(idx);
    }

    const int child = doc_add(d, "shape", "path");
    if (!child) {
      ok = false;
      break;
    }
    const double scale = (double)ph * lay.pxToStage;
    ok = set_space_raw(d, child, style.space) &&
         doc_say(d, child, "path", path.c_str()) &&
         doc_set(d, child, "wide", std::max((double)pw / (double)ph, 1e-3)) &&
         doc_say(d, child, "name", partName.c_str()) &&
         doc_set(d, child, "x", ((double)pcx - style.cx) * lay.pxToStage) &&
         doc_set(d, child, "y", -((double)pcy - style.cy) * lay.pxToStage) &&
         doc_set(d, child, "scale_x", scale) &&
         doc_set(d, child, "scale_y", scale) &&
         doc_set(d, child, "start", style.start) &&
         doc_set(d, child, "duration", style.duration) &&
         doc_set(d, child, "opacity", style.opacity) &&
         set_parent_raw(d, child, (double)grp);
    if (ok)
      ok = doc_say(d, child, "fill",
                   style.fill.empty() ? "ffffff" : style.fill.c_str());
    if (ok && !style.stroke.empty())
      ok = doc_say(d, child, "stroke", style.stroke.c_str()) &&
           doc_set(d, child, "stroke_width", style.strokeWidth);
    if (ok) ++created;
  }
  return created;
}

}  // namespace

int doc_text_explode(Doc& d, int layer, const char* mode) {
  TextOutlineLayout lay;
  if (!layout_text_for_paths(d, layer, lay)) return 0;

  const bool strokesMode = mode && std::string(mode) == "strokes";
  const double now = d.stage ? d.stage->now : 0.0;
  const std::string baseName = doc_word(d, layer, "name").empty()
                                   ? lay.words
                                   : doc_word(d, layer, "name");
  TextExplodeStyle style;
  style.fill = doc_word(d, layer, "fill");
  style.stroke = doc_word(d, layer, "stroke");
  style.space = doc_word(d, layer, "space");
  style.metrics = doc_word(d, layer, "metrics");
  style.fontFeatures = doc_word(d, layer, "font_features");
  style.strokeWidth = doc_number(d, layer, "stroke_width", now, 0.0);
  style.start = doc_number(d, layer, "start", 0.0, 0.0);
  style.duration = doc_number(d, layer, "duration", 0.0, -1.0);
  style.opacity = doc_number(d, layer, "opacity", now, 1.0);
  style.italic = doc_number(d, layer, "italic", now, 0.0);
  style.cx = lay.x0 + 0.5f * lay.wide;
  style.cy = lay.y0 + 0.5f * lay.tall;

  const double origParent = doc_number(d, layer, "parent", 0.0, 0.0);
  const double origX = doc_number(d, layer, "x", now, 0.0);
  const double origY = doc_number(d, layer, "y", now, 0.0);
  const double origZ = doc_number(d, layer, "z", now, 0.0);
  const double origSx = doc_number(d, layer, "scale_x", now, 1.0);
  const double origSy = doc_number(d, layer, "scale_y", now, 1.0);
  const double origSz = doc_number(d, layer, "scale_z", now, 1.0);
  const double origRot = doc_number(d, layer, "rotate", now, 0.0);
  const double origRotX = doc_number(d, layer, "rotate_x", now, 0.0);
  const double origRotY = doc_number(d, layer, "rotate_y", now, 0.0);
  const double origAx = doc_number(d, layer, "anchor_x", now, 0.0);
  const double origAy = doc_number(d, layer, "anchor_y", now, 0.0);
  const double origAz = doc_number(d, layer, "anchor_z", now, 0.0);
  // Shift grp's origin to the original text box center so non-zero anchor_x/y/z
  // produces zero visual displacement.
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
      (rotMat * math::double4{lay.size * origSx * origAx * (double)ownHalf.x,
                              lay.size * origSy * origAy * (double)ownHalf.y,
                              lay.size * effSz * origAz * (double)ownDeep, 0.0})
          .xyz;
  const math::double3 grpPos = math::double3{origX, origY, origZ} - anchorShift;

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

  const auto cps = utf8_codepoints(lay.words);
  const int created =
      strokesMode ? explode_text_strokes(d, lay, cps, grp, style, ok)
                  : explode_text_letters(d, lay, cps, grp, style, ok);

  if (ok && created == 0) {
    d.error = "the text produced no parts";
    ok = false;
  }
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
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? grp : 0;
}

namespace {

// One shape read out of an SVG: its outline, already in the drawing's own
// coordinates (the shape's own transform folded in), and the look it was drawn
// with. The outline is turned into a path string once the whole drawing's box
// is known, so every part shares one frame.
struct SvgPart {
  std::vector<tvg::PathCommand> cmds;
  std::vector<tvg::Point> pts;  // the shape's own transform applied
  std::string fill;             // "rrggbb", or "none" for a shape with no fill
  std::string stroke;           // "rrggbb", or "" for no stroke
  float strokeWidth =
      0.f;  // in the SVG's own units, before the drawing is framed
};

}  // namespace

int doc_svg_paths(Doc& d, const char* file) {
  if (!file || !*file) return 0;
  // ThorVG reads no file until it is started (image_pixels.cpp). Reading the
  // outlines needs no canvas: the Accessor walks the scene tree on the CPU.
  tvg::Initializer::init(0);
  tvg::Picture* pic = tvg::Picture::gen();
  if (!pic) return 0;
  if (pic->load(file) != tvg::Result::Success) {
    tvg::Paint::rel(pic);
    return 0;  // not a vector drawing ThorVG can read
  }
  std::vector<SvgPart> parts;
  bool faithless =
      false;  // a transform or gradient this cannot keep as a shape
  float minX = 1e30f, minY = 1e30f, maxX = -1e30f, maxY = -1e30f;
  tvg::Accessor* walk = tvg::Accessor::gen();
  if (!walk) {
    tvg::Paint::rel(pic);
    return 0;
  }
  walk->set(
      pic,
      [&](const tvg::Paint* node, void*) {
        if (!node) return true;
        // transform() is not const, but nothing is changed here.
        const tvg::Matrix m = const_cast<tvg::Paint*>(node)->transform();
        const bool plain = m.e11 == 1 && m.e12 == 0 && m.e13 == 0 &&
                           m.e21 == 0 && m.e22 == 1 && m.e23 == 0;
        if (node->type() == tvg::Type::Scene) {
          // A <g> transform moves all it holds. This folds in only each
          // shape's own transform, not the chain of its parents, so a moved
          // group is left to the picture path rather than placed wrong.
          if (!plain) faithless = true;
          return true;
        }
        if (node->type() != tvg::Type::Shape) return true;
        const tvg::Shape* sh = static_cast<const tvg::Shape*>(node);
        const tvg::PathCommand* cmds = nullptr;
        const tvg::Point* pts = nullptr;
        uint32_t cc = 0, pc = 0;
        sh->path(&cmds, &cc, &pts, &pc);
        if (cc == 0 || pc == 0 || !cmds || !pts) return true;
        SvgPart part;
        part.cmds.assign(cmds, cmds + cc);
        part.pts.reserve(pc);
        for (uint32_t i = 0; i < pc; ++i) {
          const float x = m.e11 * pts[i].x + m.e12 * pts[i].y + m.e13,
                      y = m.e21 * pts[i].x + m.e22 * pts[i].y + m.e23;
          part.pts.push_back({x, y});
          minX = std::min(minX, x), maxX = std::max(maxX, x);
          minY = std::min(minY, y), maxY = std::max(maxY, y);
        }
        // The fill. A gradient is a Fill a shape cannot hold, so the whole
        // drawing goes to the picture path rather than drop its look. A shape
        // with no solid fill is drawn hollow ("none").
        uint8_t r = 0, g = 0, b = 0, a = 0;
        char hex[8];
        if (sh->fill() != nullptr)
          faithless = true;
        else if (sh->fill(&r, &g, &b, &a) == tvg::Result::Success && a > 0) {
          std::snprintf(hex, sizeof hex, "%02x%02x%02x", r, g, b);
          part.fill = hex;
        } else
          part.fill = "none";
        // The stroke, if the shape has one.
        const float sw = sh->strokeWidth();
        if (sw > 0.f) {
          if (sh->strokeFill() != nullptr)
            faithless = true;
          else if (sh->strokeFill(&r, &g, &b, &a) == tvg::Result::Success &&
                   a > 0) {
            std::snprintf(hex, sizeof hex, "%02x%02x%02x", r, g, b);
            part.stroke = hex, part.strokeWidth = sw;
          }
        }
        parts.push_back(std::move(part));
        return true;
      },
      nullptr);
  delete walk;
  tvg::Paint::rel(pic);
  const float H = maxY - minY, W = maxX - minX;
  if (parts.empty() || faithless || H <= 0.f || W <= 0.f)
    return 0;  // leave it to the picture path
  // One drawing-height is one unit, framed to the whole drawing and centred, so
  // the outline sits in the same units a drawn shape uses (doc_to_path). y is
  // down, as in SVG.
  const double s = 1.0 / H, cx = 0.5 * (minX + maxX), cy = 0.5 * (minY + maxY);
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
      // stroke_width is in image points at the scale layers start at, so the
      // stroke's fraction of the drawing's height (strokeWidth * s) is taken
      // back to points of a layer one stage-height tall (match_look.cpp).
      ok = doc_say(d, lay, "stroke", part.stroke.c_str()) &&
           doc_set(d, lay, "stroke_width", part.strokeWidth * s * 0.5 * stageH);
    if (ok) ok = doc_parent(d, lay, (double)grp);
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? grp : 0;
}

int doc_psd_import(Doc& d, const char* file) {
  if (!file || !*file) return d.error = "no PSD path given", 0;
  const std::filesystem::path src(file);
  const std::string stem = src.stem().generic_string();
  const uint64_t h = fnv1a64(file, std::strlen(file));
  char tag[32];
  std::snprintf(tag, sizeof tag, "%016llx", (unsigned long long)h);
  const std::filesystem::path outDir =
      src.parent_path() / ".motolii_psd" /
      ((stem.empty() ? "psd" : stem) + "_" + tag);

  PsdDocOut psd;
  std::string why;
  if (!psd_extract_layers(file, outDir.generic_string(), psd, why)) {
    d.error = why;
    return 0;
  }
  const double ch = (double)std::max(1, psd.canvas_h);
  const double cw = (double)std::max(1, psd.canvas_w);

  doc_act(d);
  const int grp = doc_add(d, "shape", "null");
  bool ok = grp != 0;
  if (ok) doc_say(d, grp, "name", (stem.empty() ? "PSD" : stem).c_str());

  // psd.layers is bottom-to-top; doc_add appends newer layers in front, matching
  // Photoshop's native stacking order. Keep grp at identity while parenting.
  for (const PsdLayerOut& p : psd.layers) {
    if (!ok) break;
    const int lay = doc_add(d, "image", p.png_path.c_str());
    if (!lay) {
      ok = false;
      break;
    }
    const double sz = (double)p.height / ch;
    const double cx = ((double)p.left + 0.5 * (double)p.width - 0.5 * cw) / ch;
    const double cy = (0.5 * ch - ((double)p.top + 0.5 * (double)p.height)) / ch;
    ok = doc_say(d, lay, "name", p.name.c_str()) &&
         doc_set(d, lay, "size", sz) &&
         doc_set(d, lay, "x", cx) &&
         doc_set(d, lay, "y", cy) &&
         doc_set(d, lay, "opacity", p.opacity) &&
         doc_parent(d, lay, (double)grp);
    if (ok && !p.visible) ok = doc_set(d, lay, "visible", 0.0);
    if (ok && p.clipping) ok = doc_set(d, lay, "clip", 1.0);
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? grp : 0;
}

}  // namespace motolii
