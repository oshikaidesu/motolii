#include "stage/canvas/canvas_sketch_graphite.h"

#include <include/core/SkBlendMode.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkFont.h>
#include <include/core/SkFontMetrics.h>
#include <include/core/SkFontMgr.h>
#include <include/core/SkFontStyle.h>
#include <include/core/SkImage.h>
#include <include/core/SkMatrix.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkPathBuilder.h>
#include <include/core/SkPixmap.h>
#include <include/core/SkSamplingOptions.h>
#include <include/core/SkSurface.h>
#include <include/core/SkTypeface.h>
#include <include/effects/SkDashPathEffect.h>
#include <include/effects/SkGradient.h>
#ifdef __APPLE__
#include <include/ports/SkFontMgr_mac_ct.h>
#endif

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "stage/canvas/canvas_renderables.h"

namespace motolii {
namespace {

struct RasterFontCache {
  std::mutex mu;
  sk_sp<SkFontMgr> fm;
  sk_sp<SkTypeface> defTf;
  std::map<std::string, sk_sp<SkTypeface>> byPath;
};

RasterFontCache& raster_font_cache() {
  static RasterFontCache cache;
  return cache;
}

sk_sp<SkFontMgr> resolve_font_mgr(SkiaGraphiteHost* skia) {
  if (skia) return skia->font_mgr();
  RasterFontCache& cache = raster_font_cache();
  std::lock_guard<std::mutex> lock(cache.mu);
#ifdef __APPLE__
  if (!cache.fm) {
    cache.fm = SkFontMgr_New_CoreText(nullptr);
    if (cache.fm) {
      cache.defTf =
          cache.fm->legacyMakeTypeface("Helvetica Neue", SkFontStyle());
      if (!cache.defTf)
        cache.defTf = cache.fm->legacyMakeTypeface(nullptr, SkFontStyle());
    }
  }
#endif
  return cache.fm;
}

sk_sp<SkTypeface> resolve_typeface(SkiaGraphiteHost* skia,
                                   const std::string& path) {
  if (skia) return skia->typeface(path);
  RasterFontCache& cache = raster_font_cache();
  std::lock_guard<std::mutex> lock(cache.mu);
#ifdef __APPLE__
  if (!cache.fm) {
    cache.fm = SkFontMgr_New_CoreText(nullptr);
    if (cache.fm) {
      cache.defTf =
          cache.fm->legacyMakeTypeface("Helvetica Neue", SkFontStyle());
      if (!cache.defTf)
        cache.defTf = cache.fm->legacyMakeTypeface(nullptr, SkFontStyle());
    }
  }
#endif
  if (path.empty()) return cache.defTf;
  if (auto it = cache.byPath.find(path); it != cache.byPath.end())
    return it->second ? it->second : cache.defTf;
  sk_sp<SkTypeface> tf = cache.fm ? cache.fm->makeFromFile(path.c_str())
                                  : nullptr;
  cache.byPath[path] = tf;
  return tf ? tf : cache.defTf;
}

SkBlendMode to_sk_blend(int m) {
  switch (m) {
    case 1: return SkBlendMode::kMultiply;
    case 2: return SkBlendMode::kScreen;
    case 3: return SkBlendMode::kOverlay;
    case 4: return SkBlendMode::kDarken;
    case 5: return SkBlendMode::kLighten;
    case 6: return SkBlendMode::kColorDodge;
    case 7: return SkBlendMode::kColorBurn;
    case 8: return SkBlendMode::kHardLight;
    case 9: return SkBlendMode::kSoftLight;
    case 10: return SkBlendMode::kDifference;
    case 11: return SkBlendMode::kExclusion;
    case 12: return SkBlendMode::kHue;
    case 13: return SkBlendMode::kSaturation;
    case 14: return SkBlendMode::kColor;
    case 15: return SkBlendMode::kLuminosity;
    case 16: return SkBlendMode::kPlus;
    case 17: return SkBlendMode::kDstOut;
    case 18: return SkBlendMode::kDstIn;
    default: return SkBlendMode::kSrcOver;
  }
}

SkPaint::Cap to_sk_cap(int cap) {
  if (cap == 1) return SkPaint::kRound_Cap;
  if (cap == 2) return SkPaint::kSquare_Cap;
  return SkPaint::kButt_Cap;
}

SkPaint::Join to_sk_join(int join) {
  if (join == 1) return SkPaint::kRound_Join;
  if (join == 2) return SkPaint::kBevel_Join;
  return SkPaint::kMiter_Join;
}

SkPath build_path(const double* q, const double* end,
                  SkPathFillType fill_type = SkPathFillType::kWinding) {
  SkPathBuilder pb(fill_type);
  while (q < end) {
    switch ((int)*q) {
      case 0:
        if (q + 3 > end) return pb.detach();
        pb.moveTo((float)q[1], (float)q[2]);
        q += 3;
        break;
      case 1:
        if (q + 3 > end) return pb.detach();
        pb.lineTo((float)q[1], (float)q[2]);
        q += 3;
        break;
      case 2:
        if (q + 7 > end) return pb.detach();
        pb.cubicTo((float)q[1], (float)q[2], (float)q[3], (float)q[4],
                   (float)q[5], (float)q[6]);
        q += 7;
        break;
      default:
        pb.close();
        q += 1;
        break;
    }
  }
  return pb.detach();
}

sk_sp<SkShader> build_gradient(const double* g, size_t many) {
  if (many < 12) return nullptr;
  std::vector<SkColor4f> cols;
  std::vector<float> pos;
  for (size_t i = 7; i + 5 <= many; i += 5) {
    pos.push_back((float)g[i]);
    cols.push_back({(float)g[i + 1] / 255.f, (float)g[i + 2] / 255.f,
                    (float)g[i + 3] / 255.f, (float)g[i + 4] / 255.f});
  }
  if (cols.size() < 2) return nullptr;
  const SkGradient grad(SkGradient::Colors(cols, pos, SkTileMode::kClamp), {});
  if (g[0] == 1.0) {
    const SkPoint pts[2] = {{(float)g[1], (float)g[2]},
                            {(float)g[4], (float)g[5]}};
    return SkShaders::LinearGradient(pts, grad);
  }
  if (g[0] == 3.0) {
    // Conic gradient: 2x2 matrix in g[1..4], center in g[5..6].
    SkMatrix lm;
    lm.setAll((float)g[1], (float)g[3], (float)g[5], (float)g[2], (float)g[4],
              (float)g[6], 0.f, 0.f, 1.f);
    return SkShaders::SweepGradient({0.f, 0.f}, 0.f, 360.f, grad, &lm);
  }
  return SkShaders::TwoPointConicalGradient(
      {(float)g[1], (float)g[2]}, std::max(0.f, (float)g[3]),
      {(float)g[4], (float)g[5]}, std::max(0.f, (float)g[6]), grad);
}

std::string decode_utf8(const double* c, const double* end) {
  std::string out;
  for (; c < end; ++c) {
    const uint32_t u = (uint32_t)*c;
    if (u < 0x80)
      out += (char)u;
    else if (u < 0x800)
      out += (char)(0xC0 | (u >> 6)), out += (char)(0x80 | (u & 63));
    else if (u < 0x10000)
      out += (char)(0xE0 | (u >> 12)), out += (char)(0x80 | ((u >> 6) & 63)),
          out += (char)(0x80 | (u & 63));
    else
      out += (char)(0xF0 | (u >> 18)), out += (char)(0x80 | ((u >> 12) & 63)),
          out += (char)(0x80 | ((u >> 6) & 63)), out += (char)(0x80 | (u & 63));
  }
  return out;
}

}  // namespace

static void sketch_replay_skia(SkCanvas& c, SkiaGraphiteHost* skia, Canvas2D* d,
                               const std::vector<double>& o, float scale,
                               bool forceWipe) {
  if (o.empty()) return;
  if (forceWipe || o[0] != 0.0) c.clear(SK_ColorTRANSPARENT);
  c.save();
  c.scale(scale, scale);

  struct SavedIso {
    int save_count = 0;
  };
  std::vector<int> clip_saves;
  std::vector<SavedIso> iso_stack;

  for (size_t i = 1; i + 12 <= o.size();) {
    const double* p = &o[i];
    const size_t n = (size_t)p[9], more = (size_t)p[10];
    const double *q = p + 12, *end = q + n;
    if (i + 12 + n + more > o.size()) break;

    const int kind = (int)p[0];
    if (kind == 5) {
      clip_saves.push_back(c.save());
      SkPath cp = build_path(
          q, end,
          p[6] != 0.0 ? SkPathFillType::kEvenOdd : SkPathFillType::kWinding);
      c.clipPath(cp, SkClipOp::kIntersect, true);
    } else if (kind == 6) {
      if (!clip_saves.empty()) {
        c.restoreToCount(clip_saves.back());
        clip_saves.pop_back();
      }
    } else if (kind == 7) {
      // Scan matching kind==8 for group opacity/blend before opening saveLayer.
      SkPaint lp;
      int depth = 1;
      for (size_t j = i + 12 + n + more; j + 12 <= o.size();) {
        const double* pj = &o[j];
        const size_t nj = (size_t)pj[9], mj = (size_t)pj[10];
        if ((int)pj[0] == 7)
          ++depth;
        else if ((int)pj[0] == 8 && --depth == 0) {
          lp.setAlphaf(std::clamp((float)pj[4] / 255.f, 0.f, 1.f));
          lp.setBlendMode(to_sk_blend((int)pj[5]));
          break;
        }
        j += 12 + nj + mj;
      }
      iso_stack.push_back({c.saveLayer(nullptr, &lp)});
    } else if (kind == 8) {
      if (!iso_stack.empty()) {
        c.restoreToCount(iso_stack.back().save_count);
        iso_stack.pop_back();
      }
    } else if (kind == 1 || kind == 2) {
      SkPaint paint;
      paint.setAntiAlias(true);
      paint.setBlendMode(to_sk_blend((int)p[5]));
      const SkColor col = SkColorSetARGB(
          (uint8_t)std::clamp((int)std::lround(p[4]), 0, 255),
          (uint8_t)std::clamp((int)std::lround(p[1]), 0, 255),
          (uint8_t)std::clamp((int)std::lround(p[2]), 0, 255),
          (uint8_t)std::clamp((int)std::lround(p[3]), 0, 255));
      paint.setColor(col);
      const bool dashed = more >= 3 && end[0] == 4.0;
      if (kind == 1) {
        paint.setStyle(SkPaint::kFill_Style);
        if (more && !dashed) {
          if (auto sh = build_gradient(end, more)) {
            paint.setShader(std::move(sh));
            // Gradient stops already carry alpha; avoid multiplying by p[4].
            paint.setAlpha(255);
          }
        }
      } else {
        paint.setStyle(SkPaint::kStroke_Style);
        paint.setStrokeWidth((float)p[6]);
        paint.setStrokeCap(to_sk_cap((int)p[7]));
        paint.setStrokeJoin(to_sk_join((int)p[8]));
        if (dashed) {
          const size_t cnt = std::min((size_t)end[2], more - 3);
          std::vector<float> segs(cnt);
          for (size_t k = 0; k < cnt; ++k) segs[k] = (float)end[3 + k];
          // Canvas2D duplicates odd-length dash patterns (including length 1).
          if (segs.size() % 2 == 1)
            segs.insert(segs.end(), segs.begin(), segs.end());
          if (segs.size() >= 2)
            paint.setPathEffect(SkDashPathEffect::Make(segs, (float)end[1]));
        } else if (more) {
          if (auto sh = build_gradient(end, more)) {
            paint.setShader(std::move(sh));
            paint.setAlpha(255);
          }
        }
      }
      c.drawPath(build_path(q, end), paint);
    } else if (kind == 3 && n >= 6) {
      const std::string words = decode_utf8(q + 6, end);
      if (!words.empty()) {
        const std::string fontPath = d ? d->sketchFontFile : std::string();
        sk_sp<SkTypeface> tf = resolve_typeface(skia, fontPath);
        bool needsFallback = false;
        SkUnichar firstMissing = 0;
        for (const double* cp = q + 6; cp < end; ++cp) {
          const SkUnichar u = (SkUnichar)*cp;
          if (!tf || tf->unicharToGlyph(u) == 0) {
            needsFallback = true;
            firstMissing = u;
            break;
          }
        }
        if (needsFallback) {
          bool resolved = false;
          if (!fontPath.empty()) {
            const std::string fb = type_fallback(fontPath, words);
            if (!fb.empty()) {
              if (auto fbtf = resolve_typeface(skia, fb)) {
                tf = std::move(fbtf);
                resolved = true;
              }
            }
          }
          if (!resolved) {
            if (auto fm = resolve_font_mgr(skia)) {
              if (auto sysTf = fm->matchFamilyStyleCharacter(
                      nullptr, SkFontStyle(), nullptr, 0, firstMissing)) {
                tf = std::move(sysTf);
              }
            }
          }
        }
        SkFont font(tf, (float)p[6]);
        font.setEdging(SkFont::Edging::kAntiAlias);
        SkFontMetrics fm{};
        font.getMetrics(&fm);
        const float w = font.measureText(words.data(), words.size(),
                                         SkTextEncoding::kUTF8);
        const float across =
            p[7] == 1.0 ? -0.5f * w : p[7] == 2.0 ? -w : 0.f;
        // Skia places text on its alphabetic baseline at y = 0.
        const float down = p[8] == 1.0   ? -fm.fAscent
                           : p[8] == 2.0 ? -0.5f * (fm.fAscent + fm.fDescent)
                           : p[8] == 3.0 ? -fm.fDescent
                                         : 0.f;
        SkPaint tp;
        tp.setAntiAlias(true);
        tp.setBlendMode(to_sk_blend((int)p[5]));
        tp.setColor(SkColorSetARGB(
            (uint8_t)std::clamp((int)std::lround(p[4]), 0, 255),
            (uint8_t)std::clamp((int)std::lround(p[1]), 0, 255),
            (uint8_t)std::clamp((int)std::lround(p[2]), 0, 255),
            (uint8_t)std::clamp((int)std::lround(p[3]), 0, 255)));
        c.save();
        SkMatrix m;
        m.setAll((float)q[0], (float)q[2], (float)q[4], (float)q[1],
                 (float)q[3], (float)q[5], 0.f, 0.f, 1.f);
        c.concat(m);
        c.drawString(words.c_str(), across, down, font, tp);
        c.restore();
      }
    } else if (kind == 4 && n >= 14 && d) {
      std::shared_ptr<std::vector<uint8_t>> pic;
      {
        std::lock_guard<std::mutex> hold(d->sketchPicsLock);
        auto it = d->sketchPics.find((int)q[6]);
        if (it != d->sketchPics.end()) pic = it->second;
      }
      const uint32_t bw = (uint32_t)q[7], bh = (uint32_t)q[8];
      if (pic && bw > 0 && bh > 0 && pic->size() == 4ull * bw * bh) {
        const SkImageInfo ii = SkImageInfo::Make(
            (int)bw, (int)bh, kRGBA_8888_SkColorType, kUnpremul_SkAlphaType);
        SkPixmap pm(ii, pic->data(), (size_t)bw * 4u);
        if (auto img = SkImages::RasterFromPixmapCopy(pm)) {
          SkPaint bp;
          bp.setAlphaf(std::clamp((float)p[4] / 255.f, 0.f, 1.f));
          bp.setBlendMode(to_sk_blend((int)p[5]));
          const SkSamplingOptions samp =
              q[13] != 0.0 ? SkSamplingOptions(SkFilterMode::kNearest)
                           : SkSamplingOptions(SkFilterMode::kLinear);
          c.save();
          SkMatrix m;
          m.setAll((float)q[0], (float)q[2], (float)q[4], (float)q[1],
                   (float)q[3], (float)q[5], 0.f, 0.f, 1.f);
          c.concat(m);
          const SkRect src = SkRect::MakeXYWH((float)q[9], (float)q[10],
                                              (float)q[11], (float)q[12]);
          c.drawImageRect(img, src, src, samp, &bp,
                          SkCanvas::kFast_SrcRectConstraint);
          c.restore();
        }
      }
    }

    i += 12 + n + more;
  }

  c.restore();
}

bool sketch_draw_graphite(Stage& s, Canvas2D* d, const std::vector<double>& o) {
  if (!d || !d->target || o.empty()) return false;
  SkiaGraphiteHost* skia = s.ensure_skia();
  if (!skia) return false;
  const float scale = d->sketchScale > 0.f ? d->sketchScale : 1.f;
  return skia->draw(d->target, [&](SkCanvas& c) {
    sketch_replay_skia(c, skia, d, o, scale, false);
  });
}

bool sketch_clear_graphite(Stage& s, WGPUTexture target) {
  if (!target) return false;
  SkiaGraphiteHost* skia = s.ensure_skia();
  if (!skia) return false;
  return skia->draw(target, [](SkCanvas& c) { c.clear(SK_ColorTRANSPARENT); });
}

std::shared_ptr<const ImagePixels> sketch_rasterize_skia(
    Canvas2D* d, int fw, int fh, float density, const std::vector<double>& o,
    int maxSide) {
  if (fw <= 0 || fh <= 0 || o.empty()) return nullptr;
  const int limit = std::max(1, maxSide);
  const float fit = std::min(1.f, (float)limit / (float)std::max(fw, fh));
  const int bw = std::max(1, (int)std::lround((float)fw * fit));
  const int bh = std::max(1, (int)std::lround((float)fh * fit));
  const float safeDensity = std::max(0.01f, density);
  const float scale = ((float)bw / (float)fw) / safeDensity;

  auto img = std::make_shared<ImagePixels>();
  img->w = fw;
  img->h = fh;
  img->bufW = bw;
  img->bufH = bh;
  img->rgba.assign((size_t)bw * (size_t)bh * 4u, 0);
  const SkImageInfo drawInfo =
      SkImageInfo::Make(bw, bh, kRGBA_8888_SkColorType, kPremul_SkAlphaType);
  sk_sp<SkSurface> surface =
      SkSurfaces::WrapPixels(drawInfo, img->rgba.data(), (size_t)bw * 4u);
  if (!surface || !surface->getCanvas()) return nullptr;
  sketch_replay_skia(*surface->getCanvas(), nullptr, d, o, scale, true);
  // Convert Skia's premultiplied CPU raster RGBA8 to unpremultiplied RGBA8 in place.
  for (size_t i = 0; i < img->rgba.size(); i += 4) {
    const uint8_t a = img->rgba[i + 3];
    if (a == 0) {
      img->rgba[i] = img->rgba[i + 1] = img->rgba[i + 2] = 0;
    } else if (a < 255) {
      for (int c = 0; c < 3; ++c)
        img->rgba[i + c] = (uint8_t)std::min(
            255u, ((uint32_t)img->rgba[i + c] * 255u + a / 2u) / a);
    }
  }
  return img;
}

}  // namespace motolii
