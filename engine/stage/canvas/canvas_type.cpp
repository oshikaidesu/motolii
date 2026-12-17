// Text layout (Blitz/Parley via community/css/text.h), font fallback, and outlines.

#include <thorvg.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <mutex>
#include <string>
#include <system_error>
#include <unordered_map>
#include <utility>
#include <vector>

#include "community/css/text.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_vector.h"

namespace motolii {

using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {
// ThorVG's size is in points, drawn at 96 / 72 pixels each
// (src/renderer/tvgLoader.h, FontLoader::DPI); a text's size keeps that sense.
constexpr float kPixelsPerPoint = 96.f / 72.f;

// The letters of a text as text.h sets them, freed when it goes.
struct Set {
  MotoliiText* t = nullptr;
  explicit Set(MotoliiText* t) : t(t) {}
  Set(const Set&) = delete;
  Set& operator=(const Set&) = delete;
  ~Set() {
    if (t) motolii_text_free(t);
  }
  template <int N>
  std::vector<std::array<float, N>> get(int32_t (*of)(const MotoliiText*,
                                                      float*)) const {
    std::vector<std::array<float, N>> all((size_t)of(t, nullptr));
    of(t, all.empty() ? nullptr : all[0].data());
    return all;
  }
};

struct FontFallbackCache {
  std::mutex lock;
  int gen = -1;
  bool dirValid = false;
  std::vector<std::filesystem::path> fonts;
  struct Key {
    std::string fontFile, lacks;
    bool operator==(const Key&) const = default;
  };
  struct KeyHash {
    size_t operator()(const Key& k) const noexcept {
      size_t h = std::hash<std::string>{}(k.fontFile);
      return h ^ (std::hash<std::string>{}(k.lacks) + 0x9e3779b97f4a7c15ull +
                  (h << 6) + (h >> 2));
    }
  };
  std::unordered_map<Key, std::string, KeyHash> fallback;
};

FontFallbackCache& font_fallback_cache() {
  static FontFallbackCache cache;
  return cache;
}

struct TextBounds {
  float x0 = 0.f, y0 = 0.f, wide = 0.f, tall = 0.f;
};

struct ColorLayerView {
  const uint8_t* verbs = nullptr;
  const float* points = nullptr;
  const float* stops = nullptr;
  int32_t verbCount = 0, pointCount = 0, kind = 0, extend = 0, stopCount = 0;
  std::array<float, 4> rgba{1.f, 1.f, 1.f, 1.f};
  std::array<float, 6> gradCoords{0.f, 0.f, 0.f, 0.f, 0.f, 0.f};
};

template <typename Fn>
void for_each_color_layer(const MotoliiText* text, Fn&& fn) {
  const int32_t n = motolii_text_color_layer_count(text);
  for (int32_t i = 0; i < n; ++i) {
    ColorLayerView cl;
    if (motolii_text_color_layer_get(
            text, i, &cl.verbs, &cl.verbCount, &cl.points, &cl.pointCount,
            cl.rgba.data(), &cl.kind, cl.gradCoords.data(), &cl.extend,
            &cl.stops, &cl.stopCount))
      fn(cl);
  }
}

template <typename Fn>
void for_each_svg_glyph(const MotoliiText* text, Fn&& fn) {
  const int32_t n = motolii_text_svg_glyph_count(text);
  for (int32_t i = 0; i < n; ++i) {
    const uint8_t* xml = nullptr;
    int32_t xmlLen = 0;
    float gx = 0.f, gy = 0.f, gsz = 0.f, upem = 1000.f;
    if (motolii_text_svg_glyph_get(text, i, &xml, &xmlLen, &gx, &gy, &gsz,
                                   &upem))
      fn(xml, xmlLen, gx, gy, gsz, upem);
  }
}

bool measure_text_bounds(const std::vector<std::array<float, 5>>& lined,
                         const float* points, int32_t pointCount,
                         const MotoliiText* text, bool symmetric,
                         TextBounds& out) {
  if (lined.empty()) return false;
  float lx0 = lined[0][3], lx1 = lx0;
  float ly0 = lined[0][0] - lined[0][1], ly1 = lined[0][0] + lined[0][2];
  for (const auto& l : lined) {
    lx0 = std::min(lx0, l[3]), lx1 = std::max(lx1, l[3] + l[4]);
    ly0 = std::min(ly0, l[0] - l[1]), ly1 = std::max(ly1, l[0] + l[2]);
  }
  float x0 = lx0, x1 = lx1, y0 = ly0, y1 = ly1;
  const auto growPts = [&](const float* pts, int32_t cnt) {
    for (int32_t i = 0; i < cnt; ++i) {
      x0 = std::min(x0, pts[2 * i]), x1 = std::max(x1, pts[2 * i]);
      y0 = std::min(y0, pts[2 * i + 1]), y1 = std::max(y1, pts[2 * i + 1]);
    }
  };
  growPts(points, pointCount);
  if (text) {
    for_each_color_layer(text, [&](const ColorLayerView& cl) {
      if (cl.points && cl.pointCount > 0) growPts(cl.points, cl.pointCount);
    });
    for_each_svg_glyph(text, [&](const uint8_t*, int32_t, float gx, float gy,
                                 float gsz, float) {
      if (gsz > 0.f) {
        x0 = std::min(x0, gx), x1 = std::max(x1, gx + gsz);
        y0 = std::min(y0, gy - gsz), y1 = std::max(y1, gy + 0.25f * gsz);
      }
    });
  }
  if (symmetric) {
    const float lcx = 0.5f * (lx0 + lx1), lcy = 0.5f * (ly0 + ly1);
    const float hw = std::max(lcx - x0, x1 - lcx);
    const float hh = std::max(lcy - y0, y1 - lcy);
    x0 = lcx - hw, x1 = lcx + hw, y0 = lcy - hh, y1 = lcy + hh;
  }
  out = {x0, y0, x1 - x0, y1 - y0};
  return out.wide > 0.f && out.tall > 0.f;
}

void copy_text_path(const uint8_t* verbs, int32_t verbCount,
                    const float* points, int32_t pointCount, float dx, float dy,
                    std::vector<tvg::PathCommand>& cmds,
                    std::vector<tvg::Point>& pts) {
  static constexpr tvg::PathCommand kKinds[] = {
      tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
      tvg::PathCommand::CubicTo, tvg::PathCommand::Close};
  cmds.clear();
  cmds.reserve((size_t)verbCount);
  for (int32_t i = 0; i < verbCount; ++i) cmds.push_back(kKinds[verbs[i] & 3]);
  pts.clear();
  pts.reserve((size_t)pointCount);
  for (int32_t i = 0; i < pointCount; ++i)
    pts.push_back({points[2 * i] + dx, points[2 * i + 1] + dy});
}

template <size_t N, typename MakeBox>
void slice_split_items(const std::string& lineStr,
                       const std::vector<std::array<float, N>>& each,
                       bool splitWords, float offset, float span, float outline,
                       VectorTextSpec& spec, MakeBox&& makeBox) {
  struct Item {
    float lo, hi;
    bool hasInk;
  };
  std::vector<Item> items;
  size_t i = 0;
  for (const char* at = lineStr.c_str(); *at && i < each.size();) {
    const auto one = [&] {
      const char* next = at + 1;
      while (*next && ((unsigned char)*next & 0xC0) == 0x80) ++next;
      at = next;
      return each[i++];
    };
    const auto first = one();
    auto last = first;
    float from = first[2], to = first[3];
    if (splitWords) {
      while (*at && *at != ' ' && i < each.size())
        if (last = one(); last[3] > last[2])
          from = to > from ? std::min(from, last[2]) : last[2],
          to = std::max(to, last[3]);
    } else if (first[1] <= 0.f && first[3] <= first[2] && !items.empty()) {
      // Skip non-initial codepoints of a grapheme cluster (ZWJ emoji, modifiers, ligatures).
      continue;
    }
    const bool hasInk = to > from;
    items.push_back({(from + offset - 0.5f * outline) / span,
                     (to + offset + 0.5f * outline) / span, hasInk});
    spec.boxes.push_back(makeBox(first, last));
    if (splitWords)
      while (*at == ' ') ++at, ++i;
  }
  const size_t n = items.size();
  spec.letters.assign(n, {0.f, 0.f});
  std::vector<size_t> order;
  order.reserve(n);
  for (size_t k = 0; k < n; ++k)
    if (items[k].hasInk) order.push_back(k);
  std::stable_sort(order.begin(), order.end(),
                   [&](size_t a, size_t b) { return items[a].lo < items[b].lo; });
  float was = 0.f;
  for (size_t m = 0; m < order.size(); ++m) {
    const size_t k = order[m];
    const float end = std::max(was, items[k].hi);
    const float cut =
        m + 1 < order.size()
            ? std::max(end, 0.5f * (end + std::max(end, items[order[m + 1]].lo)))
            : 1.f;
    spec.letters[k] = {was, cut};
    was = cut;
  }
}
struct ContourLoop {
  size_t cmdStart = 0, cmdEnd = 0, ptStart = 0, ptEnd = 0;
  float x0 = 1e30f, y0 = 1e30f, x1 = -1e30f, y1 = -1e30f;
  float absArea = 0.f;
  std::vector<std::pair<float, float>> poly;
};

bool contour_point_in_poly(float px, float py,
                           const std::vector<std::pair<float, float>>& poly) {
  bool inside = false;
  const size_t n = poly.size();
  for (size_t i = 0, j = n - 1; i < n; j = i++) {
    const float xi = poly[i].first, yi = poly[i].second;
    const float xj = poly[j].first, yj = poly[j].second;
    if (((yi > py) != (yj > py)) &&
        (px < (xj - xi) * (py - yi) / ((yj - yi) + 1e-12f) + xi))
      inside = !inside;
  }
  return inside;
}

std::vector<ContourLoop> extract_contour_loops(
    const std::vector<tvg::PathCommand>& cmds,
    const std::vector<tvg::Point>& pts) {
  std::vector<ContourLoop> loops;
  for (size_t c = 0, p = 0; c < cmds.size();) {
    if (cmds[c] != tvg::PathCommand::MoveTo) {
      ++c;
      continue;
    }
    ContourLoop lp;
    lp.cmdStart = c, lp.ptStart = p;
    float curX = 0.f, curY = 0.f;
    const auto pushPt = [&](float x, float y) {
      lp.x0 = std::min(lp.x0, x), lp.x1 = std::max(lp.x1, x);
      lp.y0 = std::min(lp.y0, y), lp.y1 = std::max(lp.y1, y);
      lp.poly.emplace_back(x, y);
    };
    for (bool first = true; c < cmds.size(); first = false) {
      const tvg::PathCommand cmd = cmds[c];
      if (!first && cmd == tvg::PathCommand::MoveTo) break;
      ++c;
      if (cmd == tvg::PathCommand::MoveTo || cmd == tvg::PathCommand::LineTo) {
        if (p < pts.size()) {
          curX = pts[p].x, curY = pts[p].y;
          pushPt(curX, curY);
          ++p;
        }
      } else if (cmd == tvg::PathCommand::CubicTo) {
        if (p + 2 < pts.size()) {
          const float x0 = curX, y0 = curY;
          const float x1 = pts[p].x, y1 = pts[p].y;
          const float x2 = pts[p + 1].x, y2 = pts[p + 1].y;
          const float x3 = pts[p + 2].x, y3 = pts[p + 2].y;
          for (int s = 1; s <= 4; ++s) {
            const float u = 0.25f * (float)s, v = 1.f - u;
            const float bx = v * v * v * x0 + 3.f * v * v * u * x1 +
                             3.f * v * u * u * x2 + u * u * u * x3;
            const float by = v * v * v * y0 + 3.f * v * v * u * y1 +
                             3.f * v * u * u * y2 + u * u * u * y3;
            pushPt(bx, by);
          }
          curX = x3, curY = y3;
          p += 3;
        }
      } else if (cmd == tvg::PathCommand::Close) {
        break;
      }
    }
    lp.cmdEnd = c, lp.ptEnd = p;
    if (lp.poly.size() >= 3 && lp.x1 > lp.x0 && lp.y1 > lp.y0) {
      double area2 = 0.0;
      for (size_t i = 0, n = lp.poly.size(); i < n; ++i) {
        const auto& a = lp.poly[i];
        const auto& b = lp.poly[(i + 1) % n];
        area2 += (double)a.first * b.second - (double)b.first * a.second;
      }
      lp.absArea = (float)std::fabs(0.5 * area2);
      if (lp.absArea > 1e-4f) loops.push_back(std::move(lp));
    }
  }
  return loops;
}

// Splits text outlines into independent contour parts (outer loop + inner
// holes) laid out onto a non-overlapping X strip so even vertically stacked or
// nested kanji radicals separate cleanly without modifying flat.mat.
void slice_text_contours(VectorTextSpec& spec, float outline) {
  auto loops = extract_contour_loops(spec.cmds, spec.pts);
  if (loops.empty()) return;
  std::sort(loops.begin(), loops.end(),
            [](const ContourLoop& a, const ContourLoop& b) {
              return a.absArea > b.absArea;
            });

  struct ContourPart {
    std::vector<const ContourLoop*> loops;
    float x0 = 1e30f, y0 = 1e30f, x1 = -1e30f, y1 = -1e30f;
  };
  std::vector<ContourPart> parts;
  std::vector<int> owner(loops.size(), -1);
  for (size_t i = 0; i < loops.size(); ++i) {
    const float px = loops[i].poly[0].first, py = loops[i].poly[0].second;
    int depth = 0, nearestOuter = -1;
    for (size_t j = 0; j < i; ++j) {
      if (px < loops[j].x0 || px > loops[j].x1 || py < loops[j].y0 ||
          py > loops[j].y1)
        continue;
      if (contour_point_in_poly(px, py, loops[j].poly))
        ++depth, nearestOuter = (int)j;
    }
    const int gi = ((depth % 2) == 1 && nearestOuter >= 0 &&
                    owner[(size_t)nearestOuter] >= 0)
                       ? owner[(size_t)nearestOuter]
                       : (int)parts.size();
    if (gi == (int)parts.size()) parts.emplace_back();
    owner[i] = gi;
    ContourPart& dst = parts[(size_t)gi];
    dst.loops.push_back(&loops[i]);
    dst.x0 = std::min(dst.x0, loops[i].x0);
    dst.y0 = std::min(dst.y0, loops[i].y0);
    dst.x1 = std::max(dst.x1, loops[i].x1);
    dst.y1 = std::max(dst.y1, loops[i].y1);
  }
  if (parts.empty()) return;

  // Left-to-right (8px quantized columns), top-to-bottom within each column.
  std::sort(parts.begin(), parts.end(),
            [](const ContourPart& a, const ContourPart& b) {
              const float ax = 0.5f * (a.x0 + a.x1), bx = 0.5f * (b.x0 + b.x1);
              const float ay = 0.5f * (a.y0 + a.y1), by = 0.5f * (b.y0 + b.y1);
              const int colA = (int)std::floor(ax / 8.f),
                        colB = (int)std::floor(bx / 8.f);
              if (colA != colB) return colA < colB;
              return ay != by ? ay < by : ax < bx;
            });
  constexpr size_t kMaxContourParts = 256;
  if (parts.size() > kMaxContourParts) {
    ContourPart& tail = parts[kMaxContourParts - 1];
    for (size_t i = kMaxContourParts; i < parts.size(); ++i) {
      tail.loops.insert(tail.loops.end(), parts[i].loops.begin(),
                        parts[i].loops.end());
      tail.x0 = std::min(tail.x0, parts[i].x0);
      tail.y0 = std::min(tail.y0, parts[i].y0);
      tail.x1 = std::max(tail.x1, parts[i].x1);
      tail.y1 = std::max(tail.y1, parts[i].y1);
    }
    parts.resize(kMaxContourParts);
  }

  const float origW = spec.w;
  const float origH = std::max(spec.h, 1e-6f);
  const float pad = 0.5f * std::max(0.f, outline) + 2.f;

  struct PlacedPart {
    float slotLeft = 0.f, slotRight = 0.f;
    float dstX0 = 0.f, pw = 0.f, origX0 = 0.f;
    float y0 = 0.f, y1 = 0.f;
  };
  std::vector<PlacedPart> placed;
  placed.reserve(parts.size());
  std::vector<tvg::PathCommand> newCmds;
  std::vector<tvg::Point> newPts;
  newCmds.reserve(spec.cmds.size());
  newPts.reserve(spec.pts.size());

  float cursor = 0.f;
  for (const ContourPart& part : parts) {
    const float pw = std::max(part.x1 - part.x0, 1.f);
    const float slotLeft = cursor;
    const float dstX0 = cursor + pad;
    const float slotRight = dstX0 + pw + pad;
    const float shiftX = dstX0 - part.x0;
    for (const ContourLoop* lp : part.loops) {
      newCmds.insert(newCmds.end(), spec.cmds.begin() + (ptrdiff_t)lp->cmdStart,
                     spec.cmds.begin() + (ptrdiff_t)lp->cmdEnd);
      for (size_t pi = lp->ptStart; pi < lp->ptEnd; ++pi)
        newPts.push_back({spec.pts[pi].x + shiftX, spec.pts[pi].y});
    }
    placed.push_back(
        {slotLeft, slotRight, dstX0, pw, part.x0, part.y0, part.y1});
    cursor = slotRight;
  }

  const float stripW = std::max(cursor, 2.f);
  spec.layoutWideBy = origW / origH;
  spec.w = stripW;
  spec.cmds = std::move(newCmds);
  spec.pts = std::move(newPts);
  spec.letters.clear();
  spec.boxes.clear();
  spec.contourOffsets.clear();
  spec.contourYBounds.clear();
  spec.letters.reserve(placed.size());
  spec.boxes.reserve(placed.size());
  spec.contourOffsets.reserve(placed.size());
  spec.contourYBounds.reserve(placed.size());
  for (const PlacedPart& pl : placed) {
    spec.letters.push_back({pl.slotLeft / stripW, pl.slotRight / stripW});
    spec.boxes.push_back({pl.dstX0 / stripW, pl.pw / stripW});
    const float dxOverH =
        ((pl.origX0 - pl.dstX0) + 0.5f * (stripW - origW)) / origH;
    spec.contourOffsets.push_back({dxOverH, 0.f});
    spec.contourYBounds.push_back(
        {std::clamp(pl.y0 / origH, 0.f, 1.f),
         std::clamp(pl.y1 / origH, 0.f, 1.f)});
  }
  spec.lettersDown = false;
}

void populate_text_splits(const Canvas2DFx& fx, const std::string& lineStr,
                          const std::vector<std::array<float, 5>>& lined,
                          const std::vector<std::array<float, 5>>& rawLetters,
                          const std::vector<std::array<float, 4>>& rawYs,
                          float emPx, float outline, VectorTextSpec& spec) {
  if (!fx.split) return;
  if (fx.splitContours && !spec.cmds.empty()) {
    slice_text_contours(spec, outline);
    return;
  }
  if (fx.splitLines && !lined.empty()) {
    const size_t many = lined.size();
    if (fx.column) {
      for (size_t k = 0; k < many; ++k) {
        const float x0 =
            std::clamp((lined[k][3] + spec.dx - 0.5f * outline) / spec.w, 0.f,
                       1.f);
        const float x1 = std::clamp(
            (lined[k][3] + lined[k][4] + spec.dx + 0.5f * outline) / spec.w, x0,
            1.f);
        spec.letters.push_back({x0, x1});
        spec.boxes.push_back({x0, std::max(0.f, x1 - x0)});
      }
      spec.lettersDown = false;
      spec.linePitch =
          (many > 1 ? std::fabs(lined[0][3] - lined[1][3]) : emPx * fx.lines) /
          spec.w;
    } else {
      float was = 0.f;
      for (size_t k = 0; k < many; ++k) {
        const float cut =
            k + 1 < many
                ? std::clamp((0.5f * (lined[k][0] + lined[k][2] +
                                      lined[k + 1][0] - lined[k + 1][1]) +
                              spec.dy) /
                                 spec.h,
                             was, 1.f)
                : 1.f;
        spec.letters.push_back({was, cut});
        spec.boxes.push_back(
            {std::max(0.f, (lined[k][3] + spec.dx - 0.5f * outline) / spec.w),
             std::min(1.f, (lined[k][4] + outline) / spec.w)});
        was = cut;
      }
      spec.lettersDown = true;
      spec.linePitch =
          (many > 1 ? lined[1][0] - lined[0][0] : emPx * fx.lines) / spec.h;
    }
    return;
  }
  if (!fx.splitLines && lineStr.find('\n') == std::string::npos &&
      fx.wrapWidth <= 0.f) {
    if (fx.column) {
      slice_split_items(lineStr, rawYs, fx.splitWords, spec.dy, spec.h,
                        outline, spec,
                        [](const auto&, const auto&) { return float2{0.f, 1.f}; });
      spec.lettersDown = true;
      spec.linePitch =
          spec.letters.empty()
              ? 1.f
              : 1.f / (float)std::max<size_t>(1, spec.letters.size());
    } else {
      slice_split_items(
          lineStr, rawLetters, fx.splitWords, spec.dx, spec.w, outline, spec,
          [&](const auto& first, const auto& last) {
            return float2{(first[0] + spec.dx) / spec.w,
                          (last[0] + last[1] - first[0]) / spec.w};
          });
    }
  }
}

}  // namespace

std::string type_lacks(const std::string& fontFile, const std::string& words) {
  if (fontFile.empty() || words.empty()) return "";
  char buf[256];
  const int32_t need = motolii_font_lacks_read(fontFile.c_str(), words.c_str(),
                                               buf, (int32_t)sizeof(buf));
  if (need <= 0) return "";
  if (need < (int32_t)sizeof(buf)) return std::string(buf, (size_t)need);
  std::string lacks((size_t)need, '\0');
  motolii_font_lacks_read(fontFile.c_str(), words.c_str(), lacks.data(),
                          need + 1);
  return lacks;
}

std::string type_fallback_for_lacks(const std::string& fontFile,
                                    const std::string& lacks) {
  if (fontFile.empty() || lacks.empty()) return "";
  const int curGen = files_changed().load(std::memory_order_acquire);
  const FontFallbackCache::Key key{fontFile, lacks};
  FontFallbackCache& cache = font_fallback_cache();
  std::vector<std::filesystem::path> candidates;
  bool haveDir = false;
  {
    std::lock_guard<std::mutex> hold(cache.lock);
    if (cache.gen != curGen) {
      cache.gen = curGen;
      cache.dirValid = false;
      cache.fonts.clear(), cache.fallback.clear();
    } else if (const auto it = cache.fallback.find(key);
               it != cache.fallback.end()) {
      return it->second;
    } else if (cache.dirValid) {
      candidates = cache.fonts, haveDir = true;
    }
  }
  if (!haveDir) {
    for (const std::filesystem::path& dir : doc_folders("fonts")) {
      std::error_code wrong;
      std::vector<std::filesystem::path> dirFonts;
      for (const auto& e : std::filesystem::directory_iterator(dir, wrong))
        if (const std::string x = e.path().extension().generic_string();
            x == ".otf" || x == ".ttf" || x == ".OTF" || x == ".TTF" ||
            x == ".ttc" || x == ".TTC")
          dirFonts.push_back(e.path());
      std::sort(dirFonts.begin(), dirFonts.end());
      candidates.insert(candidates.end(), dirFonts.begin(), dirFonts.end());
    }
    std::lock_guard<std::mutex> hold(cache.lock);
    if (cache.gen == curGen)
      cache.fonts = candidates, cache.dirValid = true;
  }
  std::string found;
  const std::filesystem::path skipPath(fontFile);
  for (const auto& f : candidates)
    if (f != skipPath && type_lacks(f.generic_string(), lacks).empty()) {
      found = f.generic_string();
      break;
    }
  std::lock_guard<std::mutex> hold(cache.lock);
  if (cache.gen == curGen) {
    if (cache.fallback.size() >= 512) cache.fallback.clear();
    cache.fallback.emplace(key, found);
  }
  return found;
}

std::string type_fallback(const std::string& fontFile,
                          const std::string& words) {
  const std::string lacks = type_lacks(fontFile, words);
  return lacks.empty() ? "" : type_fallback_for_lacks(fontFile, lacks);
}

bool type_sets(const char* fontFile, const char* words) {
  std::error_code ec;
  if (!fontFile || !words || !std::filesystem::is_regular_file(fontFile, ec) ||
      !type_lacks(fontFile, words).empty())
    return false;
  const Set set(motolii_text_new(words, nullptr, fontFile, 100.f, 1.2f, 0.f,
                                 0.f, 0.f, 0, 0.f, 0, "normal", 0, ""));
  if (!set.t) return false;
  const uint8_t* verbs = nullptr;
  const float* points = nullptr;
  int32_t verbCount = 0, pointCount = 0;
  motolii_text_path(set.t, &verbs, &verbCount, &points, &pointCount);
  return verbCount > 0;
}

Canvas2D* type(Stage& s, const char* words, const char* fontFile,
               const char* styles, const mat4f& place, float high,
               float3 colour, const char* lay, float4 edge, float align,
               const Canvas2DFx& fx) {
  std::error_code ec;
  if (!fontFile || !words || !std::filesystem::is_regular_file(fontFile, ec))
    return nullptr;
  std::string fonts = fontFile;
  if (const std::string fell = type_fallback(fontFile, words); !fell.empty())
    fonts += "\n" + fell;
  // Letter height in points, about an eighth of the stage's longer side.
  const float fine = 0.12f * (float)std::max(s.w, s.h);
  const std::string ranges = styles ? styles : "";
  // wrap 1 = break-all, wrap 2 = keep-all, else UAX #14 normal.
  const auto set =
      [fonts, ranges, fine, align, lines = fx.lines, tracking = fx.letters,
       slant = fx.italic, wrap = fx.wrapWidth,
       breakMode = fx.wrap == 1 ? 1 : (fx.wrap == 2 ? 2 : 0),
       vertical = fx.column, kinsoku = fx.kinsoku, hanging = fx.hanging,
       hyphens = fx.hyphens, autoFit = fx.autoFit, textLocale = fx.textLocale,
       palette = fx.fontPalette, features = fx.fontFeatures,
       tabStops = fx.tabStops, boxShape = fx.boxShape,
       avoidShape = fx.avoidShape, avoidPad = fx.avoidPad](const char* some,
                                                           float sized) {
        const MotoliiTextExtras extras{
            hyphens ? 1 : 0,  palette,          tabStops.c_str(),
            boxShape.c_str(), avoidShape.c_str(), avoidPad,
            autoFit ? 1 : 0,  textLocale.c_str()};
        return motolii_text_new_ex(
            some, ranges.c_str(), fonts.c_str(), sized * kPixelsPerPoint, lines,
            tracking, slant, wrap > 0.f ? wrap * fine : 0.f, breakMode, align,
            vertical ? 1 : 0, kinsoku.empty() ? "normal" : kinsoku.c_str(),
            hanging ? 1 : 0, features.c_str(), &extras);
      };
  if (!s.dawn_device() || !s.ensure_skia()) return nullptr;
  const Set layout(set(words, fine));
  if (!layout.t) return nullptr;

  const uint8_t* verbs = nullptr;
  const float* points = nullptr;
  int32_t verbCount = 0, pointCount = 0;
  motolii_text_path(layout.t, &verbs, &verbCount, &points, &pointCount);
  const auto lined = layout.get<5>(motolii_text_lines);
  float ascent = 0.f, descent = 0.f;
  motolii_text_font(layout.t, &ascent, &descent);
  const float emPx = fine * kPixelsPerPoint;

  TextBounds tb;
  if (!measure_text_bounds(lined, points, pointCount, layout.t,
                           !fx.column || !ranges.empty(), tb))
    return nullptr;

  VectorTextSpec spec;
  const float bgPadX = fx.hasTextBg ? fx.textBgPadX * emPx : 0.f;
  const float bgPadY = fx.hasTextBg ? fx.textBgPadY * emPx : 0.f;
  const float bgRad = fx.hasTextBg ? fx.textBgRadius * emPx : 0.f;
  if (ascent + descent > 0.f)
    spec.tallBy = (tb.tall + 2.f * bgPadY) / (ascent + descent);
  spec.tall = tb.tall;
  spec.stroke = std::max(0.f, edge.w * tb.tall);
  float outline = fx.edgeAlign > 0   ? 2.f * spec.stroke
                  : fx.edgeAlign < 0 ? 0.f
                                     : spec.stroke;
  for (const Canvas2DFx::Rim& rim : fx.rims)
    if (rim.align >= 0) outline += 2.f * std::max(0.f, rim.color.w) * tb.tall;
  spec.dx = -tb.x0 + 0.5f * outline + bgPadX;
  spec.dy = -tb.y0 + 0.5f * outline + bgPadY;
  spec.w = std::max(2.f, tb.wide + outline + 2.f * bgPadX);
  spec.h = std::max(2.f, tb.tall + outline + 2.f * bgPadY);
  if (fx.hasTextBg) {
    spec.bgColor = {fx.textBgColor.x, fx.textBgColor.y, fx.textBgColor.z,
                    fx.textBgColor.w};
    if (fx.textBgMode == 1 && !lined.empty() && !fx.column) {
      for (const auto& l : lined) {
        if (l[4] <= 0.f) continue;
        spec.bgRects.push_back({l[3] + spec.dx - bgPadX,
                                (l[0] - l[1]) + spec.dy - bgPadY,
                                std::max(2.f, l[4] + 2.f * bgPadX),
                                std::max(2.f, (l[1] + l[2]) + 2.f * bgPadY),
                                bgRad});
      }
    } else {
      spec.bgRects.push_back({0.f, 0.f, spec.w, spec.h, bgRad});
    }
  }
  copy_text_path(verbs, verbCount, points, pointCount, spec.dx, spec.dy,
                 spec.cmds, spec.pts);
  spec.em = emPx / spec.h;
  spec.fine = -spec.h / 64.f;
  const float base = lined[0][0] + spec.dy;
  spec.line = {(base - ascent) / spec.h, (base + descent) / spec.h};
  spec.colored = layout.get<8>(motolii_text_colors);
  spec.colorLayers.reserve(
      (size_t)std::max(0, motolii_text_color_layer_count(layout.t)));
  for_each_color_layer(layout.t, [&](const ColorLayerView& src) {
    if (src.verbCount <= 0 || src.pointCount <= 0) return;
    VectorColorLayer cl;
    copy_text_path(src.verbs, src.verbCount, src.points, src.pointCount,
                   spec.dx, spec.dy, cl.cmds, cl.pts);
    cl.rgba = src.rgba;
    cl.paintKind = src.kind;
    cl.gradCoords = src.gradCoords;
    if (src.kind == 1 || src.kind == 2) {
      cl.gradCoords[0] += spec.dx, cl.gradCoords[1] += spec.dy;
      cl.gradCoords[src.kind + 1] += spec.dx;
      cl.gradCoords[src.kind + 2] += spec.dy;
    }
    cl.extend = src.extend;
    if (src.stops && src.stopCount > 0) {
      cl.stops.reserve((size_t)src.stopCount);
      for (int32_t si = 0; si < src.stopCount; ++si)
        cl.stops.push_back({src.stops[si * 5 + 0], src.stops[si * 5 + 1],
                            src.stops[si * 5 + 2], src.stops[si * 5 + 3],
                            src.stops[si * 5 + 4]});
    }
    spec.colorLayers.push_back(std::move(cl));
  });
  spec.svgGlyphs.reserve(
      (size_t)std::max(0, motolii_text_svg_glyph_count(layout.t)));
  for_each_svg_glyph(
      layout.t, [&](const uint8_t* xml, int32_t xmlLen, float gx, float gy,
                    float gsz, float upem) {
        if (xml && xmlLen > 0)
          spec.svgGlyphs.push_back(VectorSvgGlyphSpec{
              std::string(reinterpret_cast<const char*>(xml), (size_t)xmlLen),
              gx + spec.dx, gy + spec.dy, gsz, upem});
      });

  if (!fx.split && !fx.hasTextBg && fx.wrapWidth <= 0.f && fx.rims.empty() &&
      ranges.empty() && spec.colorLayers.empty() && spec.svgGlyphs.empty()) {
    spec.words = words;
    spec.fontFile = fontFile;
    spec.textWide = spec.w;
    spec.textAt = spec.dy;
    const float halfOutline = 0.5f * outline;
    const float alignRatio = fx.column ? 0.5f : std::clamp(align, 0.f, 1.f);
    spec.retype = [&s, set, fine, halfOutline, alignRatio](
                      Canvas2D* d, const std::string& now) {
      const Set again(set(now.c_str(), fine));
      if (!again.t || !d->shape) return;
      if (motolii_text_color_layer_count(again.t) > 0 ||
          motolii_text_svg_glyph_count(again.t) > 0) {
        d->outgrown = true;
        return;
      }
      const uint8_t* rv = nullptr;
      const float* rp = nullptr;
      int32_t rvc = 0, rpc = 0;
      motolii_text_path(again.t, &rv, &rvc, &rp, &rpc);
      float minX = 1e30f, maxX = -1e30f, minY = 1e30f, maxY = -1e30f;
      for (int32_t i = 0; i < rpc; ++i) {
        minX = std::min(minX, rp[2 * i]), maxX = std::max(maxX, rp[2 * i]);
        minY = std::min(minY, rp[2 * i + 1]);
        maxY = std::max(maxY, rp[2 * i + 1]);
      }
      const float iw = rpc > 0 ? (maxX - minX) : 0.f;
      const float ih = rpc > 0 ? (maxY - minY) : 0.f;
      d->outgrown =
          (iw + 2.f * halfOutline) > d->textWide + 0.5f ||
          (ih + 2.f * halfOutline) > d->plainHigh + 0.5f ||
          (rpc > 0 && (minY + d->textAt < halfOutline - 0.5f ||
                       maxY + d->textAt > d->plainHigh - halfOutline + 0.5f));
      const float innerWide = std::max(0.f, d->textWide - 2.f * halfOutline);
      const float shiftX =
          rpc > 0 ? (halfOutline + alignRatio * (innerWide - iw) - minX) : 0.f;
      copy_text_path(rv, rvc, rp, rpc, shiftX, d->textAt, d->plain, d->plainAt);
      const auto rLetters = again.get<5>(motolii_text_letters);
      const auto rYs = again.get<4>(motolii_text_letter_ys);
      const size_t rn = std::min(rLetters.size(), rYs.size());
      d->glyphBoxes.clear();
      d->glyphBoxes.reserve(rn);
      for (size_t gi = 0; gi < rn; ++gi) {
        const auto &lx = rLetters[gi];
        const auto &ly = rYs[gi];
        const float gx0 = lx[3] > lx[2] ? lx[2] : lx[0];
        const float gx1 = lx[3] > lx[2] ? lx[3] : lx[0] + lx[1];
        const float gy0 = ly[3] > ly[2] ? ly[2] : ly[0];
        const float gy1 = ly[3] > ly[2] ? ly[3] : ly[0] + ly[1];
        d->glyphBoxes.push_back({(gx0 + shiftX) / d->textWide,
                                 (gy0 + d->textAt) / d->plainHigh,
                                 (gx1 + shiftX) / d->textWide,
                                 (gy1 + d->textAt) / d->plainHigh});
      }
      // Force bend_at to re-apply active path deformations on the new glyphs.
      d->bent[0] = -1.f;
      d->shape->reset();
      if (!d->plain.empty() && !d->plainAt.empty())
        d->shape->appendPath(d->plain.data(), (uint32_t)d->plain.size(),
                             d->plainAt.data(), (uint32_t)d->plainAt.size());
      vector_sync_path(s, d, d->plain.data(), (uint32_t)d->plain.size(),
                       d->plainAt.data(), (uint32_t)d->plainAt.size());
    };
  }

  std::string lineStr;
  if (const int32_t cleanLen = motolii_text_clean_words(layout.t, nullptr, 0);
      cleanLen > 0) {
    lineStr.resize((size_t)cleanLen);
    motolii_text_clean_words(layout.t, lineStr.data(), cleanLen + 1);
  } else {
    lineStr = words;
  }
  while (!lineStr.empty() && (lineStr.back() == '\n' || lineStr.back() == '\r'))
    lineStr.pop_back();
  const auto rawLetters = layout.get<5>(motolii_text_letters);
  const auto rawYs = layout.get<4>(motolii_text_letter_ys);
  const size_t glyphN = std::min(rawLetters.size(), rawYs.size());
  spec.glyphBoxes.reserve(glyphN);
  for (size_t gi = 0; gi < glyphN; ++gi) {
    const auto& lx = rawLetters[gi];
    const auto& ly = rawYs[gi];
    const float gx0 = lx[3] > lx[2] ? lx[2] : lx[0];
    const float gx1 = lx[3] > lx[2] ? lx[3] : lx[0] + lx[1];
    const float gy0 = ly[3] > ly[2] ? ly[2] : ly[0];
    const float gy1 = ly[3] > ly[2] ? ly[3] : ly[0] + ly[1];
    spec.glyphBoxes.push_back({(gx0 + spec.dx) / spec.w,
                               (gy0 + spec.dy) / spec.h,
                               (gx1 + spec.dx) / spec.w,
                               (gy1 + spec.dy) / spec.h});
  }
  populate_text_splits(fx, lineStr, lined, rawLetters, rawYs, emPx, outline,
                       spec);
  float bandAcc = 0.f;
  int bandCnt = 0;
  const auto pushBand = [&](float w) {
    bandAcc += w;
    if (bandCnt < 3) spec.bands[bandCnt++] = bandAcc;
  };
  for (auto rim = fx.rims.rbegin(); rim != fx.rims.rend(); ++rim)
    pushBand(rim->color.w * tb.tall);
  if (spec.stroke > 0.f) pushBand(spec.stroke);
  spec.bands.w = (float)bandCnt;
  return vector_text(s, std::move(spec), place, high, colour, lay, edge, fx);
}

}  // namespace motolii
