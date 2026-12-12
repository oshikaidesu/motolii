// Text on the stage: finding which characters a font lacks, choosing a
// fallback font, and setting the words into a canvas: Blitz and Parley lay the
// letters out, with CSS on ranges of them (community/css/text.h), and ThorVG
// draws their outlines.

#include <filament/Color.h>
#include <filament/TextureSampler.h>
#include <thorvg.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <list>
#include <memory>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <system_error>
#include <unordered_map>
#include <utility>
#include <vector>

#include "community/css/text.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_layers.h"
#include "shelf/shelf_folders.h"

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
  bool dirValid[2] = {false, false};
  std::vector<std::filesystem::path> fonts[2];
  struct Key {
    std::string fontFile;
    std::string lacks;
    bool allowTtc = true;
    bool operator==(const Key& o) const {
      return allowTtc == o.allowTtc && fontFile == o.fontFile &&
             lacks == o.lacks;
    }
  };
  struct KeyHash {
    size_t operator()(const Key& k) const noexcept {
      size_t h = std::hash<std::string>{}(k.fontFile);
      h ^= std::hash<std::string>{}(k.lacks) + 0x9e3779b97f4a7c15ull +
           (h << 6) + (h >> 2);
      return h ^ (k.allowTtc ? 1ull : 0ull);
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

bool measure_text_bounds(const std::vector<std::array<float, 5>>& lined,
                         const float* points, int32_t pointCount,
                         const MotoliiText* text, TextBounds& out) {
  if (lined.empty()) return false;
  float x0 = lined[0][3], x1 = x0;
  float y0 = lined[0][0] - lined[0][1];
  float y1 = lined[0][0] + lined[0][2];
  for (const auto& l : lined) {
    x0 = std::min(x0, l[3]), x1 = std::max(x1, l[3] + l[4]);
    y0 = std::min(y0, l[0] - l[1]), y1 = std::max(y1, l[0] + l[2]);
  }
  for (int32_t i = 0; i < pointCount; ++i) {
    const float px = points[2 * i], py = points[2 * i + 1];
    x0 = std::min(x0, px), x1 = std::max(x1, px);
    y0 = std::min(y0, py), y1 = std::max(y1, py);
  }
  if (text) {
    const int32_t clCount = motolii_text_color_layer_count(text);
    for (int32_t ci = 0; ci < clCount; ++ci) {
      const uint8_t* lv = nullptr;
      const float* lp = nullptr;
      const float* lstops = nullptr;
      int32_t lvc = 0, lpc = 0, lkind = 0, lext = 0, lsc = 0;
      float rgba[4] = {}, gcoords[6] = {};
      if (motolii_text_color_layer_get(text, ci, &lv, &lvc, &lp, &lpc, rgba,
                                       &lkind, gcoords, &lext, &lstops, &lsc) &&
          lp && lpc > 0) {
        for (int32_t i = 0; i < lpc; ++i) {
          x0 = std::min(x0, lp[2 * i]), x1 = std::max(x1, lp[2 * i]);
          y0 = std::min(y0, lp[2 * i + 1]), y1 = std::max(y1, lp[2 * i + 1]);
        }
      }
    }
    const int32_t svgCount = motolii_text_svg_glyph_count(text);
    for (int32_t si = 0; si < svgCount; ++si) {
      const uint8_t* xml = nullptr;
      int32_t xmlLen = 0;
      float gx = 0.f, gy = 0.f, gsz = 0.f, upem = 1000.f;
      if (motolii_text_svg_glyph_get(text, si, &xml, &xmlLen, &gx, &gy, &gsz,
                                     &upem) &&
          gsz > 0.f) {
        x0 = std::min(x0, gx), x1 = std::max(x1, gx + gsz);
        y0 = std::min(y0, gy - gsz), y1 = std::max(y1, gy + 0.25f * gsz);
      }
    }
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
                                    const std::string& lacks, bool allowTtc) {
  if (fontFile.empty() || lacks.empty()) return "";
  const int curGen = files_changed().load(std::memory_order_acquire);
  const int slot = allowTtc ? 1 : 0;
  const FontFallbackCache::Key key{fontFile, lacks, allowTtc};
  FontFallbackCache& cache = font_fallback_cache();
  std::vector<std::filesystem::path> candidates;
  bool haveDir = false;
  {
    std::lock_guard<std::mutex> hold(cache.lock);
    if (cache.gen != curGen) {
      cache.gen = curGen;
      cache.dirValid[0] = cache.dirValid[1] = false;
      cache.fonts[0].clear();
      cache.fonts[1].clear();
      cache.fallback.clear();
    } else {
      if (const auto it = cache.fallback.find(key); it != cache.fallback.end())
        return it->second;
      if (cache.dirValid[slot]) {
        candidates = cache.fonts[slot];
        haveDir = true;
      }
    }
  }
  if (!haveDir) {
    for (const std::filesystem::path& dir : doc_folders("fonts")) {
      // Per-folder listing errors are ignored.
      std::error_code wrong;
      std::vector<std::filesystem::path> dirFonts;
      for (const auto& e : std::filesystem::directory_iterator(dir, wrong))
        if (const std::string x = e.path().extension().generic_string();
            x == ".otf" || x == ".ttf" || x == ".OTF" || x == ".TTF" ||
            (allowTtc && (x == ".ttc" || x == ".TTC")))
          dirFonts.push_back(e.path());
      std::sort(dirFonts.begin(), dirFonts.end());
      candidates.insert(candidates.end(), dirFonts.begin(), dirFonts.end());
    }
    std::lock_guard<std::mutex> hold(cache.lock);
    if (cache.gen == curGen) {
      cache.fonts[slot] = candidates;
      cache.dirValid[slot] = true;
    }
  }
  std::string found;
  const std::filesystem::path skipPath(fontFile);
  for (const auto& f : candidates) {
    if (f != skipPath && type_lacks(f.generic_string(), lacks).empty()) {
      found = f.generic_string();
      break;
    }
  }
  {
    std::lock_guard<std::mutex> hold(cache.lock);
    if (cache.gen == curGen) {
      if (cache.fallback.size() >= 512) cache.fallback.clear();
      cache.fallback.emplace(key, found);
    }
  }
  return found;
}

std::string type_fallback(const std::string& fontFile, const std::string& words,
                          bool allowTtc) {
  const std::string lacks = type_lacks(fontFile, words);
  if (lacks.empty()) return "";
  return type_fallback_for_lacks(fontFile, lacks, allowTtc);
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
  // Letters the font lacks are set in the fallback font, letter by letter. The
  // inspector reports them (motolii_font_lacks).
  std::string fonts = fontFile;
  if (const std::string fell = type_fallback(fontFile, words); !fell.empty())
    fonts += "\n" + fell;
  // Letter height in points, about an eighth of the stage's longer side.
  const float fine = 0.12f * (float)std::max(s.w, s.h);
  const std::string ranges = styles ? styles : "";
  // wrap 1 = break-all (character), wrap 2 = keep-all (word/eojeol), else UAX #14 normal.
  const auto set =
      [fonts, ranges, fine, align, lines = fx.lines, tracking = fx.letters,
       slant = fx.italic, wrap = fx.wrapWidth,
       breakMode = fx.wrap == 1 ? 1 : (fx.wrap == 2 ? 2 : 0),
       vertical = fx.column, kinsoku = fx.kinsoku, hanging = fx.hanging,
       hyphens = fx.hyphens, autoFit = fx.autoFit,
       textLocale = fx.textLocale, palette = fx.fontPalette,
       features = fx.fontFeatures, tabStops = fx.tabStops,
       boxShape = fx.boxShape, avoidShape = fx.avoidShape,
       avoidPad = fx.avoidPad](const char* some, float sized) {
        const MotoliiTextExtras extras{
            hyphens ? 1 : 0, palette,           tabStops.c_str(),
            boxShape.c_str(), avoidShape.c_str(), avoidPad,
            autoFit ? 1 : 0, textLocale.c_str(),
        };
        return motolii_text_new_ex(
            some, ranges.c_str(), fonts.c_str(), sized * kPixelsPerPoint, lines,
            tracking, slant, wrap > 0.f ? wrap * fine : 0.f, breakMode, align,
            vertical ? 1 : 0, kinsoku.empty() ? "normal" : kinsoku.c_str(),
            hanging ? 1 : 0, features.c_str(), &extras);
      };
  // Plain single-color/stroked text uses libtess2 triangle meshes (same path as
  // flat_mesh shapes) so glyphs stay resolution-independent without bitmap blur
  // and keep cut-mesh path/edge continuity (`paths_test.cpp`).
  // Animated words (`fx.wordsMove`) bypass static cut meshes so `vector_text`
  // can update glyph paths in place via `retype` without full `doc_match`.
  const bool tryMesh = !fx.wordsMove && !fx.thick && !fx.bevel && !fx.split &&
                       !fx.hasTextBg && fx.media.empty() &&
                       fx.ramp.size() < 2 && fx.edgeRamp.size() < 2 &&
                       fx.rims.empty() && fx.edgeAlign == 0 && ranges.empty();
  std::unique_ptr<Set> layout;
  if (tryMesh) {
    layout = std::make_unique<Set>(set(words, fine));
    if (!layout->t) return nullptr;
    const bool hasColorGlyphs =
        motolii_text_color_layer_count(layout->t) > 0 ||
        motolii_text_svg_glyph_count(layout->t) > 0;
    if (!hasColorGlyphs && layout->get<8>(motolii_text_colors).empty()) {
      const auto lined = layout->get<5>(motolii_text_lines);
      const uint8_t* verbs = nullptr;
      const float* points = nullptr;
      int32_t verbCount = 0, pointCount = 0;
      motolii_text_path(layout->t, &verbs, &verbCount, &points, &pointCount);
      TextBounds tb;
      if (verbCount > 0 && pointCount > 0 &&
          measure_text_bounds(lined, points, pointCount, nullptr, tb)) {
        float ascent = 0.f, descent = 0.f;
        motolii_text_font(layout->t, &ascent, &descent);
        const float tallBy =
            ascent + descent > 0.f ? tb.tall / (ascent + descent) : 1.f;
        const float stroke = std::max(0.f, edge.w * tb.tall);
        const float dx = -tb.x0 + 0.5f * stroke, dy = -tb.y0 + 0.5f * stroke;
        const float w = tb.wide + stroke, h = tb.tall + stroke;

        Canvas2D* d = new Canvas2D;
        d->fx = fx;
        d->tallBy = tallBy;
        d->sheetHigh = high * tallBy;
        d->cutW = w;
        d->plainHigh = h;
        d->plainSide = std::min(w, h);
        d->hollow = fx.hollow;
        d->edgeWide = stroke;
        d->strokeScale = tb.tall;
        d->livePrimaryStroke = edge.w;
        d->em = fine * kPixelsPerPoint / h;
        const float base = lined[0][0] + dy;
        d->line = {(base - ascent) / h, (base + descent) / h};
        d->fine = -std::max(fine * kPixelsPerPoint / 48.f, 0.5f);
        copy_text_path(verbs, verbCount, points, pointCount, dx, dy, d->plain,
                       d->plainAt);

        d->outline = tvg::Shape::gen();
        tvg_finalize_path(d->outline, d->plain.data(),
                          (uint32_t)d->plain.size(), d->plainAt.data(),
                          (uint32_t)d->plainAt.size(), d->fine);
        d->sheet = new Mesh;
        const std::vector<uint32_t> ends = shape_cut(d, 0.f, 1.f, true);
        d->cut = true;
        d->wideBy = w / h;
        d->ownHalf = {0.5f * d->sheetHigh * d->wideBy, 0.5f * d->sheetHigh};
        d->wash = float4{
            filament::Color::toLinear<filament::ACCURATE>(
                filament::sRGBColor{colour}),
            1.f};
        d->inLight = fx.lit;
        const std::vector<filament::MaterialInstance*> looks = add_parts(
            s, d->sheet, flat_laid(lay, fx.lit, fx.wear).c_str(),
            std::vector<mat4f>((size_t)std::max(1, fx.copies), place), ends,
            1, fx.lit, 1, 4, fx.together);
        if (looks.empty()) {
          delete d->sheet;
          d->sheet = nullptr;
          delete d;
          return nullptr;
        }
        d->look = looks[0];
        d->edgeLook = looks.size() > 1 ? looks[1] : nullptr;
        for (filament::MaterialInstance* look : looks)
          look->setParameter("picture", white_point(s),
                             filament::TextureSampler());
        d->look->setParameter("wash", d->wash);
        if (d->edgeLook)
          d->edgeLook->setParameter(
              "wash", float4{filament::Color::toLinear<filament::ACCURATE>(
                                 filament::sRGBColor{edge.xyz}),
                             1.f});
        return d;
      }
    }
  }
  // Continuous Skia Graphite rasterization for all decorated, multi-color,
  // rimmed, split, and bevelled text (layout still by Blitz + Parley).
  if (s.dawn_device() && s.ensure_skia()) {
    const float sized = fine;
    if (!layout) layout = std::make_unique<Set>(set(words, sized));
    if (!layout->t) return nullptr;
    const uint8_t* verbs = nullptr;
    const float* points = nullptr;
    int32_t verbCount = 0, pointCount = 0;
    motolii_text_path(layout->t, &verbs, &verbCount, &points, &pointCount);
    const auto lined = layout->get<5>(motolii_text_lines);
    TextBounds tb;
    if (measure_text_bounds(lined, points, pointCount, layout->t, tb)) {
      VectorTextSpec spec;
      float ascent = 0.f, descent = 0.f;
      motolii_text_font(layout->t, &ascent, &descent);
      const float emPx = sized * kPixelsPerPoint;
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
          // Per-line backdrop (each non-empty line wrapped tightly with independent X/Y pad).
          for (const auto& l : lined) {
            if (l[4] <= 0.f) continue;
            const float lx = l[3] + spec.dx - bgPadX;
            const float ly = (l[0] - l[1]) + spec.dy - bgPadY;
            const float lw = std::max(2.f, l[4] + 2.f * bgPadX);
            const float lh = std::max(2.f, (l[1] + l[2]) + 2.f * bgPadY);
            spec.bgRects.push_back({lx, ly, lw, lh, bgRad});
          }
        } else {
          // Unified optical-bounds block backdrop.
          spec.bgRects.push_back({0.f, 0.f, spec.w, spec.h, bgRad});
        }
      }
      copy_text_path(verbs, verbCount, points, pointCount, spec.dx, spec.dy,
                     spec.cmds, spec.pts);
      spec.em = sized * kPixelsPerPoint / spec.h;
      spec.fine = -spec.h / 64.f;
      const float base = lined[0][0] + spec.dy;
      spec.line = {(base - ascent) / spec.h, (base + descent) / spec.h};
      spec.colored = layout->get<8>(motolii_text_colors);
      const int32_t colorLayerCount = motolii_text_color_layer_count(layout->t);
      spec.colorLayers.reserve((size_t)std::max(0, colorLayerCount));
      for (int32_t ci = 0; ci < colorLayerCount; ++ci) {
        const uint8_t* lv = nullptr;
        const float* lp = nullptr;
        const float* lstops = nullptr;
        int32_t lvc = 0, lpc = 0, lkind = 0, lext = 0, lsc = 0;
        std::array<float, 4> rgba{1.f, 1.f, 1.f, 1.f};
        std::array<float, 6> gcoords{0.f, 0.f, 0.f, 0.f, 0.f, 0.f};
        if (motolii_text_color_layer_get(layout->t, ci, &lv, &lvc, &lp, &lpc,
                                         rgba.data(), &lkind, gcoords.data(),
                                         &lext, &lstops, &lsc) &&
            lvc > 0 && lpc > 0) {
          VectorColorLayer cl;
          copy_text_path(lv, lvc, lp, lpc, spec.dx, spec.dy, cl.cmds, cl.pts);
          cl.rgba = rgba;
          cl.paintKind = lkind;
          cl.gradCoords = gcoords;
          if (lkind == 1) {
            cl.gradCoords[0] += spec.dx;
            cl.gradCoords[1] += spec.dy;
            cl.gradCoords[2] += spec.dx;
            cl.gradCoords[3] += spec.dy;
          } else if (lkind == 2) {
            cl.gradCoords[0] += spec.dx;
            cl.gradCoords[1] += spec.dy;
            cl.gradCoords[3] += spec.dx;
            cl.gradCoords[4] += spec.dy;
          }
          cl.extend = lext;
          if (lstops && lsc > 0) {
            cl.stops.reserve((size_t)lsc);
            for (int32_t si = 0; si < lsc; ++si) {
              cl.stops.push_back({lstops[si * 5 + 0], lstops[si * 5 + 1],
                                  lstops[si * 5 + 2], lstops[si * 5 + 3],
                                  lstops[si * 5 + 4]});
            }
          }
          spec.colorLayers.push_back(std::move(cl));
        }
      }
      const int32_t svgGlyphCount = motolii_text_svg_glyph_count(layout->t);
      spec.svgGlyphs.reserve((size_t)std::max(0, svgGlyphCount));
      for (int32_t si = 0; si < svgGlyphCount; ++si) {
        const uint8_t* xml = nullptr;
        int32_t xmlLen = 0;
        float gx = 0.f, gy = 0.f, gsz = 0.f, upem = 1000.f;
        if (motolii_text_svg_glyph_get(layout->t, si, &xml, &xmlLen, &gx, &gy,
                                       &gsz, &upem) &&
            xml && xmlLen > 0) {
          spec.svgGlyphs.push_back(VectorSvgGlyphSpec{
              std::string(reinterpret_cast<const char*>(xml), (size_t)xmlLen),
              gx + spec.dx, gy + spec.dy, gsz, upem});
        }
      }

      if (!fx.split && !fx.hasTextBg && fx.wrapWidth <= 0.f && fx.rims.empty() &&
          ranges.empty() && spec.colorLayers.empty() &&
          spec.svgGlyphs.empty()) {
        spec.words = words;
        spec.fontFile = fontFile;
        spec.textWide = spec.w;
        spec.textAt = spec.dy;
        const float halfOutline = 0.5f * outline;
        const float alignRatio =
            (!fx.column && align > 0.f) ? std::clamp(align, 0.f, 1.f) : 0.5f;
        spec.retype = [&s, set, sized, halfOutline, alignRatio](
                          Canvas2D* d, const std::string& now) {
          const Set again(set(now.c_str(), sized));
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
            minX = std::min(minX, rp[2 * i]);
            maxX = std::max(maxX, rp[2 * i]);
            minY = std::min(minY, rp[2 * i + 1]);
            maxY = std::max(maxY, rp[2 * i + 1]);
          }
          const float iw = rpc > 0 ? (maxX - minX) : 0.f;
          const float ih = rpc > 0 ? (maxY - minY) : 0.f;
          d->outgrown = (iw + 2.f * halfOutline) > d->textWide + 0.5f ||
                        (ih + 2.f * halfOutline) > d->plainHigh + 0.5f;
          const float innerWide = std::max(0.f, d->textWide - 2.f * halfOutline);
          const float shiftX =
              rpc > 0 ? (halfOutline + alignRatio * (innerWide - iw) - minX)
                      : 0.f;
          copy_text_path(rv, rvc, rp, rpc, shiftX, d->textAt, d->plain,
                         d->plainAt);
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
      const int32_t cleanLen =
          motolii_text_clean_words(layout->t, nullptr, 0);
      if (cleanLen > 0) {
        lineStr.resize((size_t)cleanLen);
        motolii_text_clean_words(layout->t, lineStr.data(), cleanLen + 1);
      } else {
        lineStr = words;
      }
      while (!lineStr.empty() &&
             (lineStr.back() == '\n' || lineStr.back() == '\r'))
        lineStr.pop_back();
      if (fx.split && fx.splitLines && !lined.empty()) {
        const size_t many = lined.size();
        if (fx.column) {
          // Vertical-rl columns lie horizontally: slice along X per column.
          for (size_t k = 0; k < many; ++k) {
            const float x0 =
                std::clamp((lined[k][3] + spec.dx - 0.5f * outline) / spec.w,
                           0.f, 1.f);
            const float x1 = std::clamp(
                (lined[k][3] + lined[k][4] + spec.dx + 0.5f * outline) / spec.w,
                x0, 1.f);
            spec.letters.push_back(float2{x0, x1});
            spec.boxes.push_back(float2{x0, std::max(0.f, x1 - x0)});
          }
          spec.lettersDown = false;
          spec.linePitch =
              (lined.size() > 1 ? std::fabs(lined[0][3] - lined[1][3])
                                : sized * kPixelsPerPoint * fx.lines) /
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
            spec.letters.push_back(float2{was, cut});
            spec.boxes.push_back(float2{
                std::max(0.f, (lined[k][3] + spec.dx - 0.5f * outline) / spec.w),
                std::min(1.f, (lined[k][4] + outline) / spec.w)});
            was = cut;
          }
          spec.lettersDown = true;
          spec.linePitch =
              (lined.size() > 1 ? lined[1][0] - lined[0][0]
                                : sized * kPixelsPerPoint * fx.lines) /
              spec.h;
        }
      }
      if (fx.split && !fx.splitLines &&
          lineStr.find('\n') == std::string::npos && fx.wrapWidth <= 0.f) {
        if (fx.column) {
          // Single-column vertical text: slice along Y per letter/word.
          const auto eachY = layout->get<4>(motolii_text_letter_ys);
          std::vector<float2> inks;
          float reach = 0.f;
          size_t i = 0;
          for (const char* at = lineStr.c_str(); *at && i < eachY.size();) {
            const auto one = [&] {
              const char* next = at + 1;
              while (*next && ((unsigned char)*next & 0xC0) == 0x80) ++next;
              at = next;
              return eachY[i++];
            };
            const auto first = one();
            auto last = first;
            float from = first[2], to = first[3];
            if (fx.splitWords)
              while (*at && *at != ' ' && i < eachY.size())
                if (last = one(); last[3] > last[2])
                  from = to > from ? std::min(from, last[2]) : last[2],
                  to = std::max(to, last[3]);
            if (to > from) reach = std::max(reach, to);
            inks.push_back(
                float2{(reach + spec.dy + 0.5f * outline) / spec.h,
                       to > from ? (to - from + outline) / spec.h : 0.f});
            spec.boxes.push_back(float2{0.f, 1.f});
            if (fx.splitWords)
              while (*at == ' ') ++at, ++i;
          }
          float was = 0.f;
          for (size_t k = 0; k < inks.size(); ++k) {
            const float end = std::max(was, inks[k].x);
            const float cut =
                k + 1 < inks.size()
                    ? std::max(end,
                               0.5f * (end + std::max(end, inks[k + 1].x -
                                                               inks[k + 1].y)))
                    : 1.f;
            spec.letters.push_back(float2{was, cut});
            was = cut;
          }
          spec.lettersDown = true;
          spec.linePitch =
              inks.empty() ? 1.f : 1.f / (float)std::max<size_t>(1, inks.size());
        } else {
          const auto each = layout->get<5>(motolii_text_letters);
          std::vector<float2> inks;
          float reach = 0.f;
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
            if (fx.splitWords)
              while (*at && *at != ' ' && i < each.size())
                if (last = one(); last[3] > last[2])
                  from = to > from ? std::min(from, last[2]) : last[2],
                  to = std::max(to, last[3]);
            if (to > from) reach = std::max(reach, to);
            inks.push_back(
                float2{(reach + spec.dx + 0.5f * outline) / spec.w,
                       to > from ? (to - from + outline) / spec.w : 0.f});
            spec.boxes.push_back(
                float2{(first[0] + spec.dx) / spec.w,
                       (last[0] + last[1] - first[0]) / spec.w});
            if (fx.splitWords)
              while (*at == ' ') ++at, ++i;
          }
          float was = 0.f;
          for (size_t k = 0; k < inks.size(); ++k) {
            const float end = std::max(was, inks[k].x);
            const float cut =
                k + 1 < inks.size()
                    ? std::max(end,
                               0.5f * (end + std::max(end, inks[k + 1].x -
                                                               inks[k + 1].y)))
                    : 1.f;
            spec.letters.push_back(float2{was, cut});
            was = cut;
          }
        }
      }
      std::vector<float> ends;
      for (auto rim = fx.rims.rbegin(); rim != fx.rims.rend(); ++rim)
        ends.push_back((ends.empty() ? 0.f : ends.back()) +
                       rim->color.w * tb.tall);
      if (spec.stroke > 0.f)
        ends.push_back((ends.empty() ? 0.f : ends.back()) + spec.stroke);
      for (size_t k = 0; k < ends.size() && k < 3; ++k) spec.bands[k] = ends[k];
      spec.bands.w = (float)std::min<size_t>(ends.size(), 3);

      if (Canvas2D* built =
              vector_text(s, std::move(spec), place, high, colour, lay, edge, fx))
        return built;
    }
  }
  return nullptr;
}

}  // namespace motolii
