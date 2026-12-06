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

// Puts the outlines of all the letters of `t` into `shape`.
void draw_letters(const MotoliiText* t, tvg::Shape* shape) {
  const uint8_t* verbs = nullptr;
  const float* points = nullptr;
  int32_t verbCount = 0, pointCount = 0;
  motolii_text_path(t, &verbs, &verbCount, &points, &pointCount);
  static constexpr tvg::PathCommand kinds[] = {
      tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
      tvg::PathCommand::CubicTo, tvg::PathCommand::Close};
  std::vector<tvg::PathCommand> cmds;
  for (int32_t i = 0; i < verbCount; ++i) cmds.push_back(kinds[verbs[i] & 3]);
  shape->appendPath(cmds.data(), (uint32_t)cmds.size(),
                    reinterpret_cast<const tvg::Point*>(points),
                    (uint32_t)pointCount);
}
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
       features = fx.fontFeatures](const char* some, float sized) {
        return motolii_text_new(
            some, ranges.c_str(), fonts.c_str(), sized * kPixelsPerPoint, lines,
            tracking, slant, wrap > 0.f ? wrap * fine : 0.f, breakMode, align,
            vertical ? 1 : 0, kinsoku.empty() ? "normal" : kinsoku.c_str(),
            hanging ? 1 : 0, features.c_str());
      };
  // Plain single-color/stroked text uses libtess2 triangle meshes (same path as
  // flat_mesh shapes) so glyphs stay resolution-independent without bitmap blur.
  // Animated words (`fx.wordsMove`) bypass static cut meshes so `vector_text`
  // can update glyph paths in place via `retype` without full `doc_match`.
  const bool tryMesh = !fx.wordsMove && !fx.thick && !fx.bevel && !fx.split &&
                       fx.media.empty() && fx.ramp.size() < 2 &&
                       fx.edgeRamp.size() < 2 && fx.rims.empty() &&
                       fx.edgeAlign == 0 && ranges.empty();
  if (tryMesh) {
    auto t = std::make_unique<Set>(set(words, fine));
    if (!t->t) return nullptr;
    if (t->get<8>(motolii_text_colors).empty()) {
      const auto lined = t->get<5>(motolii_text_lines);
      const uint8_t* verbs = nullptr;
      const float* points = nullptr;
      int32_t verbCount = 0, pointCount = 0;
      motolii_text_path(t->t, &verbs, &verbCount, &points, &pointCount);
      if (!lined.empty() && verbCount > 0 && pointCount > 0) {
        float x0 = lined[0][3], x1 = x0;
        float y0 = lined[0][0] - lined[0][1];
        float y1 = lined.back()[0] + lined.back()[2];
        for (const auto& l : lined)
          x0 = std::min(x0, l[3]), x1 = std::max(x1, l[3] + l[4]);
        for (int32_t i = 0; i < pointCount; ++i) {
          const float px = points[2 * i], py = points[2 * i + 1];
          x0 = std::min(x0, px), x1 = std::max(x1, px);
          y0 = std::min(y0, py), y1 = std::max(y1, py);
        }
        const float wide = x1 - x0, tall = y1 - y0;
        if (wide > 0.f && tall > 0.f) {
          float ascent = 0.f, descent = 0.f;
          motolii_text_font(t->t, &ascent, &descent);
          const float tallBy =
              ascent + descent > 0.f ? tall / (ascent + descent) : 1.f;
          const float stroke = std::max(0.f, edge.w * tall);
          const float dx = -x0 + 0.5f * stroke, dy = -y0 + 0.5f * stroke;
          const float w = wide + stroke, h = tall + stroke;

          Canvas2D* d = new Canvas2D;
          d->fx = fx;
          d->tallBy = tallBy;
          d->sheetHigh = high * tallBy;
          d->cutW = w;
          d->plainHigh = h;
          d->plainSide = std::min(w, h);
          d->hollow = fx.hollow;
          d->edgeWide = stroke;
          d->strokeScale = tall;
          d->livePrimaryStroke = edge.w;
          d->em = fine * kPixelsPerPoint / h;
          const float base = lined[0][0] + dy;
          d->line = {(base - ascent) / h, (base + descent) / h};
          d->fine = -std::max(fine * kPixelsPerPoint / 48.f, 0.5f);

          static constexpr tvg::PathCommand kinds[] = {
              tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
              tvg::PathCommand::CubicTo, tvg::PathCommand::Close};
          d->plain.reserve((size_t)verbCount);
          for (int32_t i = 0; i < verbCount; ++i)
            d->plain.push_back(kinds[verbs[i] & 3]);
          d->plainAt.reserve((size_t)pointCount);
          for (int32_t i = 0; i < pointCount; ++i)
            d->plainAt.push_back({points[2 * i] + dx, points[2 * i + 1] + dy});

          d->outline = tvg::Shape::gen();
          tvg_bend(d->outline, d->plain.data(), (uint32_t)d->plain.size(),
                   d->plainAt.data(), (uint32_t)d->plainAt.size(), 0.f, 0.f,
                   0.f, 0, false, 0.f, d->fine);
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
  }
  // Continuous Skia Graphite rasterization for all decorated, multi-color,
  // rimmed, split, and bevelled text (layout still by Blitz + Parley).
  if (s.dawn_device() && s.ensure_skia()) {
    float sized = fine;
    auto t = std::make_unique<Set>(set(words, sized));
    if (!t->t) return nullptr;
    const uint8_t* verbs = nullptr;
    const float* points = nullptr;
    int32_t verbCount = 0, pointCount = 0;
    motolii_text_path(t->t, &verbs, &verbCount, &points, &pointCount);
    auto lined = t->get<5>(motolii_text_lines);
    float x = 0.f, y = 0.f, wide = 0.f, tall = 0.f;
    const auto measure_raw = [&] {
      if (lined.empty()) return false;
      float x0 = lined[0][3], x1 = x0;
      float y0 = lined[0][0] - lined[0][1];
      float y1 = lined.back()[0] + lined.back()[2];
      for (const auto& l : lined)
        x0 = std::min(x0, l[3]), x1 = std::max(x1, l[3] + l[4]);
      for (int32_t i = 0; i < pointCount; ++i) {
        const float px = points[2 * i], py = points[2 * i + 1];
        x0 = std::min(x0, px), x1 = std::max(x1, px);
        y0 = std::min(y0, py), y1 = std::max(y1, py);
      }
      x = x0, y = y0, wide = x1 - x0, tall = y1 - y0;
      return wide > 0.f && tall > 0.f;
    };
    if (measure_raw()) {
      VectorTextSpec spec;
      float ascent = 0.f, descent = 0.f;
      motolii_text_font(t->t, &ascent, &descent);
      if (ascent + descent > 0.f) spec.tallBy = tall / (ascent + descent);
      spec.tall = tall;
      spec.stroke = std::max(0.f, edge.w * tall);
      float outline = fx.edgeAlign > 0   ? 2.f * spec.stroke
                      : fx.edgeAlign < 0 ? 0.f
                                         : spec.stroke;
      for (const Canvas2DFx::Rim& rim : fx.rims)
        if (rim.align >= 0) outline += 2.f * std::max(0.f, rim.color.w) * tall;
      spec.dx = -x + 0.5f * outline;
      spec.dy = -y + 0.5f * outline;
      spec.w = std::max(2.f, wide + outline);
      spec.h = std::max(2.f, tall + outline);
      static constexpr tvg::PathCommand kinds[] = {
          tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
          tvg::PathCommand::CubicTo, tvg::PathCommand::Close};
      spec.cmds.reserve((size_t)verbCount);
      for (int32_t i = 0; i < verbCount; ++i)
        spec.cmds.push_back(kinds[verbs[i] & 3]);
      spec.pts.reserve((size_t)pointCount);
      for (int32_t i = 0; i < pointCount; ++i)
        spec.pts.push_back({points[2 * i] + spec.dx, points[2 * i + 1] + spec.dy});
      spec.em = sized * kPixelsPerPoint / spec.h;
      spec.fine = -spec.h / 64.f;
      const float base = lined[0][0] + spec.dy;
      spec.line = {(base - ascent) / spec.h, (base + descent) / spec.h};
      spec.colored = t->get<8>(motolii_text_colors);

      if (!fx.split && fx.wrapWidth <= 0.f && fx.rims.empty() &&
          ranges.empty()) {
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
          d->outgrown = iw > d->textWide + 0.5f || ih > d->plainHigh + 0.5f;
          const float innerWide = std::max(0.f, d->textWide - 2.f * halfOutline);
          const float shiftX =
              rpc > 0 ? (halfOutline + alignRatio * (innerWide - iw) - minX)
                      : 0.f;
          static constexpr tvg::PathCommand kKinds[] = {
              tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
              tvg::PathCommand::CubicTo, tvg::PathCommand::Close};
          d->plain.clear();
          d->plain.reserve((size_t)rvc);
          for (int32_t i = 0; i < rvc; ++i) d->plain.push_back(kKinds[rv[i] & 3]);
          d->plainAt.clear();
          d->plainAt.reserve((size_t)rpc);
          for (int32_t i = 0; i < rpc; ++i)
            d->plainAt.push_back({rp[2 * i] + shiftX, rp[2 * i + 1] + d->textAt});
          d->shape->reset();
          if (!d->plain.empty() && !d->plainAt.empty())
            d->shape->appendPath(d->plain.data(), (uint32_t)d->plain.size(),
                                 d->plainAt.data(), (uint32_t)d->plainAt.size());
          vector_sync_path(s, d, d->plain.data(), (uint32_t)d->plain.size(),
                           d->plainAt.data(), (uint32_t)d->plainAt.size());
        };
      }

      std::string lineStr(words);
      while (!lineStr.empty() &&
             (lineStr.back() == '\n' || lineStr.back() == '\r'))
        lineStr.pop_back();
      if (fx.split && fx.splitLines && !lined.empty()) {
        const size_t many = lined.size();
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
      if (fx.split && !fx.splitLines &&
          lineStr.find('\n') == std::string::npos && fx.wrapWidth <= 0.f) {
        const auto each = t->get<5>(motolii_text_letters);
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
      std::vector<float> ends;
      for (auto rim = fx.rims.rbegin(); rim != fx.rims.rend(); ++rim)
        ends.push_back((ends.empty() ? 0.f : ends.back()) + rim->color.w * tall);
      if (spec.stroke > 0.f)
        ends.push_back((ends.empty() ? 0.f : ends.back()) + spec.stroke);
      for (size_t k = 0; k < ends.size() && k < 3; ++k) spec.bands[k] = ends[k];
      spec.bands.w = (float)std::min<size_t>(ends.size(), 3);

      if (Canvas2D* built =
              vector_text(s, std::move(spec), place, high, colour, lay, edge, fx))
        return built;
    }
  }
  return place_canvas(
      s,
      [&](Canvas2D* d, int* w, int* h) -> tvg::Paint* {
        // The size as set.
        float sized = fine;
        auto t = std::make_unique<Set>(set(words, sized));
        if (!t->t) return nullptr;
        tvg::Shape* shape = tvg::Shape::gen();
        draw_letters(t->t, shape);
        // The text's box: from the first line's top to the last line's bottom
        // and across the widest line, and wherever its ink reaches past them.
        float x = 0.f, y = 0.f, wide = 0.f, tall = 0.f;
        auto lined = t->get<5>(motolii_text_lines);
        const auto measure = [&] {
          if (lined.empty()) return false;
          float x0 = 0.f, y0 = 0.f, x1 = 0.f, y1 = 0.f, ix = 0.f, iy = 0.f,
                iw = 0.f, ih = 0.f;
          x0 = lined[0][3], x1 = x0, y0 = lined[0][0] - lined[0][1];
          y1 = lined.back()[0] + lined.back()[2];
          for (const auto& l : lined)
            x0 = std::min(x0, l[3]), x1 = std::max(x1, l[3] + l[4]);
          if (shape->bounds(&ix, &iy, &iw, &ih) == tvg::Result::Success &&
              iw > 0.f && ih > 0.f)
            x0 = std::min(x0, ix), y0 = std::min(y0, iy),
            x1 = std::max(x1, ix + iw), y1 = std::max(y1, iy + ih);
          x = x0, y = y0, wide = x1 - x0, tall = y1 - y0;
          return wide > 0.f && tall > 0.f;
        };
        bool measured = measure();
        // Keep short display glyphs crisp when enlarged on stage while capping
        // both dimensions to the 4096px texture limit.
        const float minDisplay =
            std::clamp(0.45f * (float)std::max(s.w, s.h), 320.f, 768.f);
        float rescale = 1.f;
        if (measured && (wide > 4096.f || tall > 4096.f)) {
          rescale = std::min(4096.f / wide, 4096.f / tall);
        } else if (measured && std::max(wide, tall) < minDisplay) {
          rescale = std::min({minDisplay / std::max(wide, tall),
                              4096.f / wide, 4096.f / tall});
        }
        if (measured && std::fabs(rescale - 1.f) > 0.02f) {
          t = std::make_unique<Set>(set(words, sized = fine * rescale));
          if (!t->t) return tvg::Paint::rel(shape), nullptr;
          shape->reset();
          draw_letters(t->t, shape);
          lined = t->get<5>(motolii_text_lines);
          measured = measure();
        }
        if (!measured) return tvg::Paint::rel(shape), nullptr;
        // A size means one line's height in the layer's font, as a font size
        // does in After Effects and Alight Motion (Font Size), whatever the
        // ranges set: more lines, or larger letters, make the sheet taller.
        float ascent = 0.f, descent = 0.f;
        motolii_text_font(t->t, &ascent, &descent);
        if (ascent + descent > 0.f) d->tallBy = tall / (ascent + descent);
        // The shape the letters are drawn from: trim_at trims it as it trims
        // a shape's, and with no fill only the letters' edge shows.
        d->shape = shape, d->letterEdge = nullptr;
        const float stroke = std::max(0.f, edge.w * tall);
        d->strokeScale = tall;
        d->livePrimaryStroke = edge.w;
        d->liveRimStrokes.clear();
        for (const Canvas2DFx::Rim& r : fx.rims)
          d->liveRimStrokes.push_back(r.color.w);
        // Outside alignment extends the full stroke width beyond the glyphs,
        // center half, inside none.
        float outline = fx.edgeAlign > 0   ? 2.f * stroke
                        : fx.edgeAlign < 0 ? 0.f
                                           : stroke;
        for (const Canvas2DFx::Rim& rim : fx.rims)
          if (rim.align >= 0) outline += 2.f * std::max(0.f, rim.color.w) * tall;
        const float dx = -x + 0.5f * outline, dy = -y + 0.5f * outline;
        // Bake (dx, dy) into both d->plainAt and `shape` so place_canvas probe,
        // room padding, bend_at, and stroke followers share the exact [0..w, 0..h]
        // coordinate frame without asymmetric translation drift.
        {
          const tvg::PathCommand* cmds = nullptr;
          const tvg::Point* pts = nullptr;
          uint32_t nc = 0, np = 0;
          shape->path(&cmds, &nc, &pts, &np);
          d->plain.assign(cmds, cmds + nc);
          d->plainAt.resize(np);
          for (uint32_t i = 0; i < np; ++i)
            d->plainAt[i] = {pts[i].x + dx, pts[i].y + dy};
          shape->reset();
          if (!d->plain.empty() && !d->plainAt.empty())
            shape->appendPath(d->plain.data(), (uint32_t)d->plain.size(),
                              d->plainAt.data(), (uint32_t)d->plainAt.size());
        }
        shape->fill(byte_of(colour.x), byte_of(colour.y), byte_of(colour.z),
                    fx.hollow ? 0 : 255);
        *w = 2 * (int)std::ceil(0.5f * (wide + outline));
        *h = 2 * (int)std::ceil(0.5f * (tall + outline));
        const bool separateEdge = fx.edgeAlign != 0;
        if (!separateEdge) {
          shape->strokeWidth(stroke);
          stroke_paint(shape, edge.xyz, fx.edgeRamp, fx.edgeRampAt, (float)*w,
                       (float)*h, fx);
          if (fx.cap >= 0) shape->strokeCap((tvg::StrokeCap)fx.cap);
          shape->strokeJoin(fx.join >= 0 ? (tvg::StrokeJoin)fx.join
                                         : tvg::StrokeJoin::Round);
          if (fx.dash > 0.f) {
            const float dashGap[2] = {fx.dash * tall,
                                      (fx.gap > 0.f ? fx.gap : fx.dash) * tall};
            shape->strokeDash(dashGap, 2, fx.dashFrom * tall);
          }
        }
        d->em = sized * kPixelsPerPoint / (float)*h;
        d->plainHigh = (float)*h;
        d->plainSide = (float)std::min(*w, *h);
        d->fine = -(float)*h / 64.f;
        const float base = lined[0][0] + dy;
        d->line = {(base - ascent) / (float)*h, (base + descent) / (float)*h};
        const auto colored = t->get<8>(motolii_text_colors);
        // Keep a way to set other words in place (see words_at). This works
        // only for plain text without splitting, wrapping, alignment, rims or
        // ranges.
        if (!fx.split && fx.wrapWidth <= 0.f && align <= 0.f &&
            fx.rims.empty() && ranges.empty()) {
          d->words = words, d->textFont = fontFile, d->textWide = (float)*w,
          d->textAt = dy;
          d->retype = [d, set, sized](const std::string& now) {
            const Set again(set(now.c_str(), sized));
            if (!again.t) return;
            d->shape->translate(0.f, 0.f);
            d->shape->reset();
            draw_letters(again.t, d->shape);
            float ix = 0.f, iy = 0.f, iw = 0.f, ih = 0.f;
            if (d->shape->bounds(&ix, &iy, &iw, &ih) != tvg::Result::Success)
              return;
            d->outgrown = iw > d->textWide + 0.5f;
            d->shape->translate(0.5f * (d->textWide - iw) - ix, d->textAt);
          };
        }
        // A trailing newline after the words does not make an empty last line.
        std::string line(words);
        while (!line.empty() && (line.back() == '\n' || line.back() == '\r'))
          line.pop_back();
        // Split into lines (including wrapped paragraphs): each line is cut
        // halfway between where its letters reach down and the next reaches up.
        if (fx.split && fx.splitLines && !lined.empty()) {
          const size_t many = lined.size();
          float was = 0.f;
          for (size_t k = 0; k < many; ++k) {
            const float cut =
                k + 1 < many
                    ? std::clamp((0.5f * (lined[k][0] + lined[k][2] +
                                          lined[k + 1][0] - lined[k + 1][1]) +
                                  dy) /
                                     (float)*h,
                                 was, 1.f)
                    : 1.f;
            d->letters.push_back(float2{was, cut});
            // Its box across: where the line is set and how wide it is.
            d->boxes.push_back(float2{
                std::max(0.f, (lined[k][3] + dx - 0.5f * outline) / (float)*w),
                std::min(1.f, (lined[k][4] + outline) / (float)*w)});
            was = cut;
          }
          d->lettersDown = true,
          d->linePitch =
              (lined.size() > 1 ? lined[1][0] - lined[0][0]
                                : sized * kPixelsPerPoint * fx.lines) /
              (float)*h;
        }
        // One line split into letters, or words: each is cut halfway across
        // the gap between its ink and the next one's, so that neither holds
        // an edge of its neighbor; its box is where it is set and its advance.
        if (fx.split && !fx.splitLines &&
            line.find('\n') == std::string::npos && fx.wrapWidth <= 0.f) {
          const auto each = t->get<5>(motolii_text_letters);
          // For each letter, x is where the ink of the words up to and
          // including it ends, and y how wide its own ink is.
          std::vector<float2> inks;
          float reach = 0.f;
          size_t i = 0;
          for (const char* at = line.c_str(); *at && i < each.size();) {
            const auto one = [&] {
              const char* next = at + 1;
              // Over one UTF-8 character, however many bytes it has.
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
                float2{(reach + dx + 0.5f * outline) / (float)*w,
                       to > from ? (to - from + outline) / (float)*w : 0.f});
            d->boxes.push_back(
                float2{(first[0] + dx) / (float)*w,
                       (last[0] + last[1] - first[0]) / (float)*w});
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
            d->letters.push_back(float2{was, cut});
            was = cut;
          }
        }
        std::vector<float> ends;
        for (auto rim = fx.rims.rbegin(); rim != fx.rims.rend(); ++rim)
          ends.push_back((ends.empty() ? 0.f : ends.back()) +
                         rim->color.w * tall);
        if (stroke > 0.f)
          ends.push_back((ends.empty() ? 0.f : ends.back()) + stroke);
        for (size_t k = 0; k < ends.size() && k < 3; ++k) d->bands[k] = ends[k];
        d->bands.w = (float)std::min<size_t>(ends.size(), 3);
        const float baseOut = stroke <= 0.f       ? 0.f
                              : fx.edgeAlign > 0  ? stroke
                              : fx.edgeAlign == 0 ? 0.5f * stroke
                                                  : 0.f;
        const float baseIn = stroke <= 0.f       ? 0.f
                             : fx.edgeAlign < 0  ? stroke
                             : fx.edgeAlign == 0 ? 0.5f * stroke
                                                 : 0.f;
        const auto over_rims = [&](tvg::Paint* top) -> tvg::Paint* {
          return stroke_with_rims(top, shape, baseOut, baseIn, tall, (float)*w,
                                  (float)*h, fx, d);
        };
        const auto make_primary_edge = [&]() -> tvg::Shape* {
          return stroke_layer(shape, stroke, fx.edgeAlign, edge.xyz,
                              fx.edgeRamp, fx.edgeRampAt, fx.cap,
                              fx.join >= 0 ? fx.join : (int)tvg::StrokeJoin::Round,
                              fx.dash * tall, fx.gap * tall, fx.dashFrom * tall,
                              (float)*w, (float)*h, fx, d);
        };
        if (fx.ramp.size() < 2 && colored.empty()) {
          if (!separateEdge) {
            d->primaryOnShape = true;
            return over_rims(shape);
          }
          tvg::Shape* edged = make_primary_edge();
          d->letterEdge = d->primaryEdge = edged;
          tvg::Scene* top = tvg::Scene::gen();
          top->add(shape), top->add(edged);
          return over_rims(top);
        }
        // With a color ramp, or ranges of their own color, draw a sheet as
        // large as the text in the fill, the ramp and the ranges' colors, and
        // show it only where the letters are, using ThorVG's alpha mask.
        tvg::Scene* sheet = tvg::Scene::gen();
        tvg::Shape* ground = tvg::Shape::gen();
        ground->appendRect(0.f, 0.f, (float)*w, (float)*h);
        if (fx.ramp.size() >= 2)
          ground->fill(ramp_of(fx.ramp, (float)*w, (float)*h, fx.radial,
                               fx.rampAngle, fx.rampScale, fx.spread, fx.rampAt,
                               fx.rampBlend));
        else
          ground->fill(byte_of(colour.x), byte_of(colour.y), byte_of(colour.z));
        sheet->add(ground);
        for (const auto& c : colored) {
          tvg::Shape* piece = tvg::Shape::gen();
          piece->appendRect(c[0] + dx, c[1] + dy, c[2], c[3]);
          piece->fill(byte_of(c[4]), byte_of(c[5]), byte_of(c[6]),
                      byte_of(c[7]));
          sheet->add(piece);
        }
        // Build primary edge and extra rims before transferring `shape` to
        // `sheet->mask` so `shape` stays intact as the glyph outline source.
        tvg::Shape* edged = make_primary_edge();
        if (edged) d->letterEdge = d->primaryEdge = edged;
        tvg::Shape* baseCopy =
            fx.rims.empty() ? nullptr
                            : static_cast<tvg::Shape*>(shape->duplicate());
        if (baseCopy) baseCopy->strokeWidth(0.f);
        shape->strokeWidth(0.f);
        shape->fill(255, 255, 255, 255);
        sheet->mask(shape, tvg::MaskMethod::Alpha);
        tvg::Paint* result = sheet;
        if (edged) {
          tvg::Scene* top = tvg::Scene::gen();
          top->add(sheet), top->add(edged);
          result = top;
        }
        if (baseCopy) {
          result = stroke_with_rims(result, baseCopy, baseOut, baseIn, tall,
                                    (float)*w, (float)*h, fx, d);
          tvg::Paint::rel(baseCopy);
        }
        return result;
      },
      place, high, float3{-1.f}, true, lay, fx);
}

}  // namespace motolii
