// Changing a live canvas: trimming its path, bending it, choosing which slots
// of its sheet show, lighting its letters and changing its words in place. Each
// drops the frames cached for the canvas (cache_drop) because they no longer
// match.
#include <array>
#include <cstring>
#include <algorithm>
#include <cmath>

#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

using filament::Texture;
using filament::TextureSampler;
using filament::math::float3;
using filament::math::float4;

void canvas_measure_bent(Stage& s, Canvas2D* d) {
  if (!d->shape || d->canvasWide <= 0.f || d->canvasHigh <= 0.f) return;
  float x = 0.f, y = 0.f, w = 0.f, h = 0.f;
  // Evaluate actual cubic Bezier points instead of ThorVG's control-point box
  // so concave Bloat/Pucker stars never inflate bounds by 2x.
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  bool tight = false;
  if (d->shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt) == tvg::Result::Success &&
      cmds && pts && cmdsCnt > 0) {
    float minX = 1e30f, minY = 1e30f, maxX = -1e30f, maxY = -1e30f;
    auto grow = [&](float px, float py) {
      if (px < minX) minX = px;
      if (py < minY) minY = py;
      if (px > maxX) maxX = px;
      if (py > maxY) maxY = py;
    };
    tvg::Point cur{0.f, 0.f};
    uint32_t pi = 0;
    for (uint32_t ci = 0; ci < cmdsCnt; ++ci) {
      switch (cmds[ci]) {
        case tvg::PathCommand::MoveTo:
        case tvg::PathCommand::LineTo:
          if (pi < ptsCnt) {
            cur = pts[pi++];
            grow(cur.x, cur.y);
          }
          break;
        case tvg::PathCommand::CubicTo:
          if (pi + 2 < ptsCnt) {
            const tvg::Point a = cur, b = pts[pi], c = pts[pi + 1],
                             e = pts[pi + 2];
            pi += 3;
            for (int k = 1; k <= 8; ++k) {
              const float u = (float)k / 8.f, v = 1.f - u;
              grow(v * v * v * a.x + 3.f * v * v * u * b.x +
                       3.f * v * u * u * c.x + u * u * u * e.x,
                   v * v * v * a.y + 3.f * v * v * u * b.y +
                       3.f * v * u * u * c.y + u * u * u * e.y);
            }
            cur = e;
          }
          break;
        case tvg::PathCommand::Close:
          break;
      }
    }
    if (maxX > minX && maxY > minY) {
      // Map path coordinates through room padding and canvasScale to texture px.
      const float sc = d->canvasScale;
      const float pad = d->room;
      x = (minX + pad) * sc;
      y = (minY + pad) * sc;
      w = (maxX - minX) * sc;
      h = (maxY - minY) * sc;
      tight = true;
    }
  }
  if (!tight &&
      (d->shape->bounds(&x, &y, &w, &h) != tvg::Result::Success ||
       !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(w) ||
       !std::isfinite(h) || w <= 0.f || h <= 0.f))
    return;
  // The bend's bounds, 0..1 over the texture's width and height. The box
  // reaches past 0..1 when the bend overflows the texture, which is how a clip
  // is seen.
  const float4 box{x / d->canvasWide, y / d->canvasHigh,
                   (x + w) / d->canvasWide, (y + h) / d->canvasHigh};
  float4 was{};
  bool first = false;
  {
    std::lock_guard<std::mutex> hold(d->bentMutex);
    was = d->bentBox;
    first = !d->bentSeen;
    d->bentBox = box;
    d->bentSeen = true;
  }
  const float moved =
      std::max({std::fabs(box.x - was.x), std::fabs(box.y - was.y),
                std::fabs(box.z - was.z), std::fabs(box.w - was.w)});
  // Tell the render loop to snapshot the box again once it has actually moved.
  if ((first || moved > 1e-4f) && s.bent)
    s.bent->changes.fetch_add(1, std::memory_order_release);
  // Include outward stroke & miter reach when checking for texture-edge clip.
  const float strokePad =
      d->maxStrokeOut > 0.f
          ? d->maxStrokeOut * (d->hasMiterStroke ? 4.f : 1.f) * d->canvasScale
          : 0.f;
  const float padX = strokePad / d->canvasWide;
  const float padY = strokePad / d->canvasHigh;
  // The outline or its strokes reach past the texture, so the image clips it:
  // ask for one rebuild that grows the sheet.
  if ((box.x - padX < -0.01f || box.y - padY < -0.01f ||
       box.z + padX > 1.01f || box.w + padY > 1.01f) &&
      s.bent)
    s.bent->overflow.store(true, std::memory_order_release);
}

void trim_at(Stage& s, Canvas2D* d, float cut, float begin, float offset) {
  const float3 is{cut, begin, offset};
  if (!d->shape || (is == d->trimmed)) return;
  d->trimmed = is;
  if (d->vector) {
    vector_sync_trim(d, is);
    return;
  }
  cache_drop(s, d);
  {
    const float from = std::clamp(begin, 0.f, 1.f) + offset;
    const float to = 1.f - std::clamp(cut, 0.f, 1.f) + offset;
    d->shape->trimpath(from, to);
    for (tvg::Shape* stroke : d->strokeFollowers)
      if (stroke) stroke->trimpath(from, to);
    if (d->letterEdge &&
        std::find(d->strokeFollowers.begin(), d->strokeFollowers.end(),
                  d->letterEdge) == d->strokeFollowers.end())
      d->letterEdge->trimpath(from, to);
    canvas_redraw_now(d);
  }
  canvas_refresh_mips(s, d);
}

void bend_at(Stage& s, Canvas2D* d, float round, float bloat, float zigzag,
             float ridges, float smooth, float offset,
             const std::vector<PathOpStep>& steps) {
  const float normRidges = zigzag != 0.f ? ridges : 0.f;
  const float normSmooth = zigzag != 0.f ? smooth : 0.f;
  const std::array<float, 12> is{round,      bloat,      zigzag, normRidges,
                                 normSmooth, offset,     0.f,    0.f,
                                 0.f,        0.f,        0.f,    0.f};
  if (!d->shape || d->plain.empty() || (is == d->bent && steps == d->bentSteps))
    return;
  d->bent = is;
  d->bentSteps = steps;
  if (!d->vector) cache_drop(s, d);
  {
    const float high = d->plainHigh, side = d->plainSide;
    if (!steps.empty()) {
      apply_path_steps(d->shape, d->plain, d->plainAt, steps, side, high,
                       d->fine);
    } else {
      tvg_bend(d->shape, d->plain.data(), (uint32_t)d->plain.size(),
               d->plainAt.data(), (uint32_t)d->plainAt.size(),
               std::clamp(is[0], 0.f, 0.5f) * side,
               100.f * std::clamp(is[1], -4.f, 4.f),
               std::clamp(is[2], -4.f, 4.f) * high,
               (int)std::clamp(is[3], 0.f, 100.f), is[4] > 0.5f,
               std::clamp(is[5], -4.f, 4.f) * high, d->fine);
    }
    ++d->outlineRev;
    // A shape bent to more than 64 times the size of its image is not drawn.
    // None of it would be visible, and ThorVG can crash while measuring,
    // dashing and staging a path that large.
    float gx = 0.f, gy = 0.f, gw = 0.f, gh = 0.f;
    bool clipped64x = false;
    if (d->shape->bounds(&gx, &gy, &gw, &gh) == tvg::Result::Success &&
        std::isfinite(gw) && std::isfinite(gh) &&
        !(std::max(gw, gh) < 64.f * std::max(1.f, d->canvasHigh))) {
      canvas_measure_bent(s, d);
      d->shape->reset();
      clipped64x = true;
    }
    // Mirror the final bent path onto all derived strokes and clip masks so
    // inside/outside strokes, extra rims, and image-fill masks follow path ops.
    if (!d->strokeFollowers.empty() || !d->maskFollowers.empty() ||
        d->letterEdge) {
      const tvg::PathCommand* cmds = nullptr;
      const tvg::Point* pts = nullptr;
      uint32_t cmdsCnt = 0, ptsCnt = 0;
      d->shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
      const auto sync_path = [&](tvg::Shape* target) {
        if (!target) return;
        target->reset();
        if (cmdsCnt > 0 && ptsCnt > 0)
          target->appendPath(cmds, cmdsCnt, pts, ptsCnt);
      };
      for (tvg::Shape* stroke : d->strokeFollowers) sync_path(stroke);
      for (tvg::Shape* mask : d->maskFollowers) sync_path(mask);
      if (d->letterEdge &&
          std::find(d->strokeFollowers.begin(), d->strokeFollowers.end(),
                    d->letterEdge) == d->strokeFollowers.end())
        sync_path(d->letterEdge);
    }
    if (d->vector) {
      const tvg::PathCommand* cmds = nullptr;
      const tvg::Point* pts = nullptr;
      uint32_t cmdsCnt = 0, ptsCnt = 0;
      if (!clipped64x) d->shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
      vector_sync_path(s, d, cmds, cmdsCnt, pts, ptsCnt);
      return;
    }
    canvas_redraw_now(d);
    // Measure after canvas->update() so parent transforms (room translate /
    // 4096 downscale) are applied consistently with place_canvas.
    if (!clipped64x) canvas_measure_bent(s, d);
  }
  canvas_refresh_mips(s, d);
}

void stroke_at(Stage& s, Canvas2D* d, float primaryW,
               const std::vector<float>& rimW) {
  if (!d || !d->shape || d->strokeScale <= 0.f) return;
  if (d->livePrimaryStroke == primaryW && d->liveRimStrokes == rimW) return;
  d->livePrimaryStroke = primaryW;
  d->liveRimStrokes = rimW;
  if (d->vector) {
    vector_sync_strokes(s, d, primaryW, rimW);
    return;
  }
  cache_drop(s, d);
  {
    const float scale = d->strokeScale;
    const float drawW = std::max(0.f, primaryW * scale);
    if (d->primaryOnShape) {
      d->shape->strokeWidth(
          d->openLine ? (drawW > 0.f ? drawW : d->openDefaultThick) : drawW);
    } else if (d->primaryEdge) {
      d->primaryEdge->strokeWidth(
          drawW <= 0.f ? 0.f : (d->fx.edgeAlign == 0 ? drawW : 2.f * drawW));
    }
    const float baseOut = drawW <= 0.f          ? 0.f
                          : d->fx.edgeAlign > 0  ? drawW
                          : d->fx.edgeAlign == 0 ? 0.5f * drawW
                                                 : 0.f;
    const float baseIn = drawW <= 0.f          ? 0.f
                         : d->fx.edgeAlign < 0  ? drawW
                         : d->fx.edgeAlign == 0 ? 0.5f * drawW
                                                : 0.f;
    float widerOut = baseOut, widerIn = baseIn;
    float maxOut = baseOut;
    bool hasMiter =
        (baseOut > 0.f &&
         (d->fx.join < 0 || d->fx.join == (int)tvg::StrokeJoin::Miter));
    const size_t n = std::min(d->rimSlots.size(), rimW.size());
    for (size_t i = 0; i < n; ++i) {
      const Canvas2D::RimSlot& slot = d->rimSlots[i];
      if (!slot.shape) continue;
      const float rw = std::max(0.f, rimW[i] * scale);
      const int rJoin = i < d->fx.rims.size() ? d->fx.rims[i].join : -1;
      const bool rimMiter =
          rJoin < 0 || rJoin == (int)tvg::StrokeJoin::Miter;
      if (slot.align > 0) {
        if (rw > 0.f) {
          widerOut += rw;
          slot.shape->strokeWidth(2.f * widerOut);
          maxOut = std::max(maxOut, widerOut);
          if (rimMiter) hasMiter = true;
        } else {
          slot.shape->strokeWidth(0.f);
        }
      } else if (slot.align < 0) {
        if (rw > 0.f) {
          widerIn += rw;
          slot.shape->strokeWidth(2.f * widerIn);
        } else {
          slot.shape->strokeWidth(0.f);
        }
      } else {
        slot.shape->strokeWidth(rw);
        if (rw > 0.f) {
          maxOut = std::max(maxOut, 0.5f * rw);
          if (rimMiter) hasMiter = true;
        }
      }
    }
    d->maxStrokeOut = maxOut;
    d->hasMiterStroke = hasMiter;
    canvas_redraw_now(d);
    canvas_measure_bent(s, d);
  }
  canvas_refresh_mips(s, d);
}

void slots_at(Stage& s, Canvas2D* d, const std::string& slots) {
  if (!d->lottie || slots == d->slots) return;
  d->slots = slots;
  cache_drop(s, d);
  {
    if (d->slotsId) d->lottie->del(d->slotsId), d->slotsId = 0;
    if (!slots.empty() && (d->slotsId = d->lottie->gen(slots.c_str())))
      d->lottie->apply(d->slotsId);
    // Draw the current frame again.
    d->targetAt = -1;
    if (d->vector) vector_mark_dirty(d);
  }
}

void lit_at(Stage& s, Canvas2D* d, const std::vector<float>& lit,
            const std::vector<tvg::Matrix>& moves, float3 colour) {
  if ((!d->vector && !d->film) ||
      (lit == d->lit && moves.size() == d->moves.size() &&
       std::equal(moves.begin(), moves.end(), d->moves.begin(),
                  [](const tvg::Matrix& a, const tvg::Matrix& b) {
                    return !std::memcmp(&a, &b, sizeof a);
                  })))
    return;
  d->lit = lit, d->moves = moves;
  if (d->vector) {
    vector_sync_midi_lit(d, lit, moves, colour);
    return;
  }
  cache_drop(s, d);
  {
    for (size_t i = 0; i < lit.size(); ++i)
      if (auto* note = const_cast<tvg::Paint*>(d->film->picture()->paint(
              tvg::Accessor::id(("note" + std::to_string(i)).c_str())));
          note && note->type() == tvg::Type::Shape) {
        const float3 c = min(colour + 0.3f * lit[i], float3{1.f});
        static_cast<tvg::Shape*>(note)->fill((uint8_t)std::lround(c.x * 255.f),
                                             (uint8_t)std::lround(c.y * 255.f),
                                             (uint8_t)std::lround(c.z * 255.f));
        if (i < moves.size()) note->transform(moves[i]);
      }
    // ThorVG redraws a picture only if the picture itself is marked changed,
    // not its parts (see update in tvgPicture.h). Paint::opacity marks it.
    d->film->picture()->opacity(254), d->film->picture()->opacity(255);
    // Draws now even if the picture does not move.
    canvas_redraw_now(d);
  }
  canvas_refresh_mips(s, d);
}

namespace {
bool ignored_lacks_cp(uint32_t u) {
  return u <= 0x20 || (u >= 0x7fu && u <= 0xa0u) ||
         (u >= 0x200bu && u <= 0x200fu) || u == 0xfeffu ||
         (u >= 0xfe00u && u <= 0xfe0fu);
}

// Decodes next UTF-8 codepoint at `i`, advancing `i`. Returns false on invalid bytes.
bool next_utf8(const std::string& s, size_t& i, uint32_t& cp) {
  const unsigned char b0 = (unsigned char)s[i];
  if (b0 < 0x80u) {
    cp = b0;
    i += 1;
    return true;
  }
  if ((b0 & 0xe0u) == 0xc0u && i + 1 < s.size()) {
    const unsigned char b1 = (unsigned char)s[i + 1];
    if ((b1 & 0xc0u) != 0x80u) return false;
    cp = ((uint32_t)(b0 & 0x1fu) << 6) | (uint32_t)(b1 & 0x3fu);
    if (cp < 0x80u) return false;
    i += 2;
    return true;
  }
  if ((b0 & 0xf0u) == 0xe0u && i + 2 < s.size()) {
    const unsigned char b1 = (unsigned char)s[i + 1];
    const unsigned char b2 = (unsigned char)s[i + 2];
    if ((b1 & 0xc0u) != 0x80u || (b2 & 0xc0u) != 0x80u) return false;
    cp = ((uint32_t)(b0 & 0x0fu) << 12) | ((uint32_t)(b1 & 0x3fu) << 6) |
         (uint32_t)(b2 & 0x3fu);
    if (cp < 0x800u || (cp >= 0xd800u && cp <= 0xdfffu)) return false;
    i += 3;
    return true;
  }
  if ((b0 & 0xf8u) == 0xf0u && i + 3 < s.size()) {
    const unsigned char b1 = (unsigned char)s[i + 1];
    const unsigned char b2 = (unsigned char)s[i + 2];
    const unsigned char b3 = (unsigned char)s[i + 3];
    if ((b1 & 0xc0u) != 0x80u || (b2 & 0xc0u) != 0x80u ||
        (b3 & 0xc0u) != 0x80u)
      return false;
    cp = ((uint32_t)(b0 & 0x07u) << 18) | ((uint32_t)(b1 & 0x3fu) << 12) |
         ((uint32_t)(b2 & 0x3fu) << 6) | (uint32_t)(b3 & 0x3fu);
    if (cp < 0x10000u || cp > 0x10ffffu) return false;
    i += 4;
    return true;
  }
  return false;
}

bool all_known_in_font(const Canvas2D* d, const std::string& words) {
  for (size_t i = 0; i < words.size();) {
    uint32_t cp = 0;
    if (!next_utf8(words, i, cp)) return false;
    if (ignored_lacks_cp(cp)) continue;
    if (cp < 128u) {
      if ((d->textKnownAscii[cp >> 6] & (1ull << (cp & 63u))) == 0ull)
        return false;
    } else if (!std::binary_search(d->textKnownWide.begin(),
                                   d->textKnownWide.end(), cp)) {
      return false;
    }
  }
  return true;
}

void record_known_in_font(Canvas2D* d, const std::string& words) {
  for (size_t i = 0; i < words.size();) {
    uint32_t cp = 0;
    if (!next_utf8(words, i, cp)) return;
    if (ignored_lacks_cp(cp)) continue;
    if (cp < 128u) {
      d->textKnownAscii[cp >> 6] |= (1ull << (cp & 63u));
    } else if (d->textKnownWide.size() < 512u) {
      auto it = std::lower_bound(d->textKnownWide.begin(),
                                 d->textKnownWide.end(), cp);
      if (it == d->textKnownWide.end() || *it != cp)
        d->textKnownWide.insert(it, cp);
    }
  }
}
}  // namespace

bool words_at(Stage& s, Canvas2D* d, const std::string& words) {
  if (!d->retype || d->outgrown) return false;
  if (words == d->words) return true;
  const int curGen = files_changed().load(std::memory_order_acquire);
  if (d->textKnownGen != curGen) {
    d->textKnownAscii = {0, 0};
    d->textKnownWide.clear();
    d->textKnownGen = curGen;
  }
  // The font lacks a letter. The text is made again with the fallback font.
  if (!all_known_in_font(d, words)) {
    if (!type_lacks(d->textFont, words).empty()) return false;
    record_known_in_font(d, words);
  }
  d->words = words;
  if (d->vector) {
    d->retype(words);
    return true;
  }
  cache_drop(s, d);
  d->retype(words);
  canvas_redraw_now(d);
  canvas_refresh_mips(s, d);
  return true;
}

}  // namespace motolii
