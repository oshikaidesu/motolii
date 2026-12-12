#include "stage/live.h"

#include <filament/Engine.h>
#include <filament/Fence.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>
#include <filament/View.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkColor.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkPathBuilder.h>
#include <include/core/SkRRect.h>
#include <include/effects/SkDashPathEffect.h>
#include <math/vec2.h>
#include <webgpu/webgpu.h>

#include <chrono>
#include <cmath>
#include <cstdint>
#include <initializer_list>
#include <thread>

#include "gpu/skia_graphite.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Engine;
using filament::Fence;
using filament::RenderTarget;
using filament::Texture;
using filament::math::float2;

namespace {

// Draws the pasteboard boundary and Google Slides-style clean vector gizmos
// (selection frame, white-filled accent handles, hover outline, Boxcam frames)
// directly into GPU buffer `i` via Skia Graphite in lockstep with the rendered
// frame—zero frame lag and no heavy black outlines.
void desk_marks(Stage& s, Live* l, int i) {
  if (!s.dawn || !l || !l->shared[i]) return;
  SkiaGraphiteHost* skia = s.ensure_skia();
  if (!skia) return;
  const auto& k = s.desk;
  const int s_w = s.w, s_h = s.h;
  const float pt = std::max(1.f, (float)k.point);
  const float x = (float)k.x;
  const float y = (float)k.y;
  const float sc = (float)k.scale;
  const float cw = (float)s_w * sc;
  const float ch = (float)s_h * sc;
  auto toDesk = [&](float cx, float cy) -> float2 {
    return float2{x + cx * sc, y + cy * sc};
  };
  skia->draw(l->shared[i], [&](SkCanvas& canvas) {
    // Soft pasteboard dim & composition boundary in Camera/Stage view only;
    // in Edit View (`!k.cameras.empty()`), the Boxcam frame itself marks output bounds.
    if (k.cameras.empty()) {
      {
        SkPathBuilder off;
        off.setFillType(SkPathFillType::kEvenOdd);
        off.addRect(SkRect::MakeWH((float)k.w, (float)k.h));
        off.addRect(SkRect::MakeXYWH(x, y, cw, ch));
        SkPaint p;
        p.setAntiAlias(false);
        p.setStyle(SkPaint::kFill_Style);
        p.setColor(SkColorSetARGB(76, 0x17, 0x17, 0x17));
        canvas.drawPath(off.detach(), p);
      }
      {
        SkPaint border;
        border.setAntiAlias(false);
        border.setStyle(SkPaint::kStroke_Style);
        border.setStrokeWidth(pt);
        border.setColor(SkColorSetARGB(255, 0x4A, 0x4A, 0x4A));
        canvas.drawRect(SkRect::MakeXYWH(std::floor(x) - 0.5f * pt,
                                         std::floor(y) - 0.5f * pt,
                                         std::ceil(cw) + pt, std::ceil(ch) + pt),
                        border);
      }
    }

    // Composition grid & title/action safe area (clipped to composition rect).
    if (k.grid || (k.safe && k.cameras.empty())) {
      canvas.save();
      canvas.clipRect(SkRect::MakeXYWH(x, y, cw, ch));
      if (k.grid) {
        SkPaint gp;
        gp.setAntiAlias(false);
        gp.setStyle(SkPaint::kStroke_Style);
        gp.setStrokeWidth(pt);
        gp.setColor(SkColorSetARGB(46, 0xFF, 0xFF, 0xFF));
        for (int gx = 1; gx < 12; ++gx) {
          const float px = x + cw * gx / 12.f;
          canvas.drawLine(px, y, px, y + ch, gp);
        }
        for (int gy = 1; gy < 7; ++gy) {
          const float py = y + ch * gy / 7.f;
          canvas.drawLine(x, py, x + cw, py, gp);
        }
      }
      if (k.safe && k.cameras.empty()) {
        SkPaint actionP;
        actionP.setAntiAlias(false);
        actionP.setStyle(SkPaint::kStroke_Style);
        actionP.setStrokeWidth(pt);
        actionP.setColor(SkColorSetARGB(46, 0xFF, 0xFF, 0xFF));
        canvas.drawRect(SkRect::MakeXYWH(x + cw * 0.05f, y + ch * 0.05f,
                                         cw * 0.9f, ch * 0.9f),
                        actionP);
        SkPaint safeP;
        safeP.setAntiAlias(false);
        safeP.setStyle(SkPaint::kStroke_Style);
        safeP.setStrokeWidth(pt);
        safeP.setColor(SkColorSetARGB(96, 0xFF, 0xFF, 0xFF));
        const float tx = x + cw * 0.1f, ty = y + ch * 0.1f, tw = cw * 0.8f,
                    th = ch * 0.8f, cl = cw * 0.03f;
        const float cx0[4] = {tx, tx + tw, tx + tw, tx};
        const float cy0[4] = {ty, ty, ty + th, ty + th};
        const float dx[4] = {1, -1, -1, 1};
        const float dy[4] = {1, 1, -1, -1};
        for (int ci = 0; ci < 4; ++ci) {
          SkPathBuilder pb;
          pb.moveTo(cx0[ci] + dx[ci] * cl, cy0[ci]);
          pb.lineTo(cx0[ci], cy0[ci]);
          pb.lineTo(cx0[ci], cy0[ci] + dy[ci] * cl);
          canvas.drawPath(pb.detach(), safeP);
        }
        const float mx = x + cw * 0.5f, my = y + ch * 0.5f;
        canvas.drawLine(mx - 8.f * pt, my, mx + 8.f * pt, my, safeP);
        canvas.drawLine(mx, my - 8.f * pt, mx, my + 8.f * pt, safeP);
      }
      canvas.restore();
    }

    // Document guides (cyan tone matching StageTokens.guide).
    if (!k.guidesX.empty() || !k.guidesY.empty()) {
      SkPaint gp;
      gp.setAntiAlias(false);
      gp.setStyle(SkPaint::kStroke_Style);
      gp.setStrokeWidth(pt);
      gp.setColor(SkColorSetARGB(190, 0x5C, 0xCF, 0xE6));
      for (float gx : k.guidesX) {
        const float px = std::floor(toDesk(gx, 0.f).x) + 0.5f * pt;
        canvas.drawLine(px, 0.f, px, (float)k.h, gp);
      }
      for (float gy : k.guidesY) {
        const float py = std::floor(toDesk(0.f, gy).y) + 0.5f * pt;
        canvas.drawLine(0.f, py, (float)k.w, py, gp);
      }
    }

    // Active magnetic snap lines.
    if (k.hasSnapX || k.hasSnapY) {
      SkPaint sp;
      sp.setAntiAlias(false);
      sp.setStyle(SkPaint::kStroke_Style);
      sp.setStrokeWidth(pt);
      sp.setColor(SkColorSetARGB(235, 0xB3, 0xC6, 0x6B));
      if (k.hasSnapX) {
        const float px = std::floor(toDesk(k.snapX, 0.f).x) + 0.5f * pt;
        canvas.drawLine(px, 0.f, px, (float)k.h, sp);
      }
      if (k.hasSnapY) {
        const float py = std::floor(toDesk(0.f, k.snapY).y) + 0.5f * pt;
        canvas.drawLine(0.f, py, (float)k.w, py, sp);
      }
    }

    auto strokePoly = [&](const float2* pts, int count, bool closed,
                          SkColor col, float widthPt) {
      SkPathBuilder pb;
      pb.moveTo(pts[0].x, pts[0].y);
      for (int idx = 1; idx < count; ++idx) pb.lineTo(pts[idx].x, pts[idx].y);
      if (closed) pb.close();
      SkPaint p;
      p.setAntiAlias(true);
      p.setStyle(SkPaint::kStroke_Style);
      p.setStrokeWidth(widthPt * pt);
      p.setStrokeJoin(SkPaint::kRound_Join);
      p.setColor(col);
      canvas.drawPath(pb.detach(), p);
    };

    auto slideHandleSquare = [&](float2 c, float sizePt, SkColor col) {
      const float half = 0.5f * sizePt * pt;
      const SkRRect rr = SkRRect::MakeRectXY(
          SkRect::MakeLTRB(c.x - half, c.y - half, c.x + half, c.y + half),
          1.5f * pt, 1.5f * pt);
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(255, 0xFF, 0xFF, 0xFF));
      canvas.drawRRect(rr, fill);
      SkPaint rim;
      rim.setAntiAlias(true);
      rim.setStyle(SkPaint::kStroke_Style);
      rim.setStrokeWidth(1.25f * pt);
      rim.setColor(col);
      canvas.drawRRect(rr, rim);
    };

    auto slideHandleCircle = [&](float2 c, float radiusPt, SkColor col) {
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(255, 0xFF, 0xFF, 0xFF));
      canvas.drawCircle(c.x, c.y, radiusPt * pt, fill);
      SkPaint rim;
      rim.setAntiAlias(true);
      rim.setStyle(SkPaint::kStroke_Style);
      rim.setStrokeWidth(1.25f * pt);
      rim.setColor(col);
      canvas.drawCircle(c.x, c.y, radiusPt * pt, rim);
    };

    // Camera (Boxcam) gizmos in Edit View (also stay visible during playback).
    for (const auto& cam : k.cameras) {
      if (cam.ghost) {
        if (cam.hasFrame) {
          float2 f[4];
          for (int idx = 0; idx < 4; ++idx) {
            f[idx] = toDesk(cam.frame[idx * 2], cam.frame[idx * 2 + 1]);
          }
          strokePoly(f, 4, true, SkColorSetARGB(96, 0xC1, 0xC1, 0xC1), 1.0f);
        }
        continue;
      }
      const SkColor ink = cam.blended
                              ? SkColorSetARGB(230, 0x7A, 0xD7, 0xFF)
                              : (cam.picked
                                     ? SkColorSetARGB(255, 0xB3, 0xC6, 0x6B)
                                     : SkColorSetARGB(210, 0xC1, 0xC1, 0xC1));
      if (cam.hasFrame) {
        float2 f[4];
        for (int idx = 0; idx < 4; ++idx) {
          f[idx] = toDesk(cam.frame[idx * 2], cam.frame[idx * 2 + 1]);
        }
        // Subtle non-interactive frustum hairlines showing direction and FOV.
        if (cam.hasEye && !cam.blended) {
          SkPaint hair;
          hair.setAntiAlias(true);
          hair.setStyle(SkPaint::kStroke_Style);
          hair.setStrokeWidth(0.9f * pt);
          hair.setColor(SkColorSetA(ink, cam.picked ? 88 : 52));
          if (cam.ortho) {
            for (int idx = 0; idx < 4; ++idx) {
              const float2 bp =
                  toDesk(cam.frustumBack[idx * 2], cam.frustumBack[idx * 2 + 1]);
              canvas.drawLine(f[idx].x, f[idx].y, bp.x, bp.y, hair);
            }
          } else {
            const float2 eyePt = toDesk(cam.eye[0], cam.eye[1]);
            for (int idx = 0; idx < 4; ++idx) {
              canvas.drawLine(f[idx].x, f[idx].y, eyePt.x, eyePt.y, hair);
            }
            SkPaint eyeDot;
            eyeDot.setAntiAlias(true);
            eyeDot.setStyle(SkPaint::kFill_Style);
            eyeDot.setColor(SkColorSetA(ink, cam.picked ? 160 : 96));
            canvas.drawCircle(eyePt.x, eyePt.y, 2.2f * pt, eyeDot);
          }
        }
        if (cam.blended) {
          SkPaint bp;
          bp.setAntiAlias(true);
          bp.setStyle(SkPaint::kStroke_Style);
          bp.setStrokeWidth(1.35f * pt);
          bp.setColor(ink);
          const SkScalar intervals[2] = {5.f * pt, 4.f * pt};
          bp.setPathEffect(SkDashPathEffect::Make(intervals, 0.f));
          SkPathBuilder pb;
          pb.moveTo(f[0].x, f[0].y);
          for (int idx = 1; idx < 4; ++idx) pb.lineTo(f[idx].x, f[idx].y);
          pb.close();
          canvas.drawPath(pb.detach(), bp);
        } else {
          strokePoly(f, 4, true, ink, cam.picked ? 1.5f : 1.0f);
        }
        SkPaint guide;
        guide.setAntiAlias(true);
        guide.setStyle(SkPaint::kStroke_Style);
        guide.setStrokeWidth(1.0f * pt);
        guide.setColor(SkColorSetA(ink, 56));
        for (float t : {1.f / 3.f, 2.f / 3.f}) {
          const float2 t0 = f[0] + (f[1] - f[0]) * t;
          const float2 b0 = f[3] + (f[2] - f[3]) * t;
          canvas.drawLine(t0.x, t0.y, b0.x, b0.y, guide);
          const float2 l0 = f[0] + (f[3] - f[0]) * t;
          const float2 r0 = f[1] + (f[2] - f[1]) * t;
          canvas.drawLine(l0.x, l0.y, r0.x, r0.y, guide);
        }
        if (cam.picked && cam.handles && !k.hideMarks) {
          for (int idx = 0; idx < 4; ++idx) slideHandleSquare(f[idx], 6.5f, ink);
          const float2 topMid = (f[0] + f[1]) * 0.5f;
          const float2 botMid = (f[3] + f[2]) * 0.5f;
          const float2 up = topMid - botMid;
          const float upLen = std::hypot(up.x, up.y);
          if (upLen >= 12.f * pt) {
            const float2 knob = topMid + (up / upLen) * (20.f * pt);
            const float2 stem[2] = {topMid, knob};
            strokePoly(stem, 2, false, ink, 1.0f);
            slideHandleCircle(knob, 3.5f, ink);
          }
        }
      }
      if (cam.hasTether) {
        const float2 a = toDesk(cam.tether[0], cam.tether[1]);
        const float2 b = toDesk(cam.tether[2], cam.tether[3]);
        SkPaint tp;
        tp.setAntiAlias(true);
        tp.setStyle(SkPaint::kStroke_Style);
        tp.setStrokeWidth(1.1f * pt);
        tp.setColor(SkColorSetA(ink, 175));
        const SkScalar intervals[2] = {4.f * pt, 3.f * pt};
        tp.setPathEffect(SkDashPathEffect::Make(intervals, 0.f));
        canvas.drawLine(a.x, a.y, b.x, b.y, tp);
      }
      if (cam.hasLook) {
        const float2 lk = toDesk(cam.look[0], cam.look[1]);
        SkPaint dot;
        dot.setAntiAlias(true);
        dot.setStyle(SkPaint::kStroke_Style);
        dot.setStrokeWidth(1.25f * pt);
        dot.setColor(ink);
        canvas.drawCircle(lk.x, lk.y, 3.2f * pt, dot);
      }
    }

    if (k.hideMarks) return;

    // All-layer pivot dots when Pivots overlay is active.
    if (k.pivots && k.pivotPts.size() >= 2) {
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(200, 0xFF, 0xFF, 0xFF));
      SkPaint rim;
      rim.setAntiAlias(true);
      rim.setStyle(SkPaint::kStroke_Style);
      rim.setStrokeWidth(1.1f * pt);
      rim.setColor(SkColorSetARGB(220, 0xC1, 0xC1, 0xC1));
      for (size_t pi = 0; pi + 1 < k.pivotPts.size(); pi += 2) {
        const float2 a = toDesk(k.pivotPts[pi], k.pivotPts[pi + 1]);
        canvas.drawCircle(a.x, a.y, 3.0f * pt, fill);
        canvas.drawCircle(a.x, a.y, 3.0f * pt, rim);
      }
    }

    // Selected layer's parent outline in quiet grey.
    if (k.parentBox.active) {
      float2 c[4];
      for (int idx = 0; idx < 4; ++idx) {
        c[idx] = toDesk(k.parentBox.corners[idx * 2],
                        k.parentBox.corners[idx * 2 + 1]);
      }
      strokePoly(c, 4, true, SkColorSetARGB(190, 0xA1, 0xA1, 0xA1), 1.0f);
    }

    // Z-target lock brackets and Camera Mode hover reticle.
    auto drawCornerBrackets = [&](const Stage::DeskBox& b, SkColor col,
                                  float widthPt, float maxLenPt,
                                  float frac) {
      float2 pts[4];
      for (int idx = 0; idx < 4; ++idx) {
        pts[idx] = toDesk(b.corners[idx * 2], b.corners[idx * 2 + 1]);
      }
      SkPathBuilder pb;
      for (int ci = 0; ci < 4; ++ci) {
        const float2 p = pts[ci];
        const float2 prev = pts[(ci + 3) % 4] - p;
        const float2 next = pts[(ci + 1) % 4] - p;
        const float pl = std::hypot(prev.x, prev.y);
        const float nl = std::hypot(next.x, next.y);
        if (pl < 1.f || nl < 1.f) continue;
        const float lp = std::min(maxLenPt * pt, pl * frac);
        const float ln = std::min(maxLenPt * pt, nl * frac);
        const float2 a = p + prev * (lp / pl);
        const float2 d = p + next * (ln / nl);
        pb.moveTo(a.x, a.y);
        pb.lineTo(p.x, p.y);
        pb.lineTo(d.x, d.y);
      }
      SkPaint bp;
      bp.setAntiAlias(true);
      bp.setStyle(SkPaint::kStroke_Style);
      bp.setStrokeWidth(widthPt * pt);
      bp.setStrokeJoin(SkPaint::kRound_Join);
      bp.setColor(col);
      canvas.drawPath(pb.detach(), bp);
    };
    if (k.lockBox.active) {
      drawCornerBrackets(k.lockBox, SkColorSetARGB(255, 0x8B, 0xC5, 0xFF), 1.6f,
                         12.f, 0.25f);
    }
    if (k.camHoverBox.active) {
      const SkColor camCol = SkColorSetARGB(184, 0x8B, 0xC5, 0xFF);
      drawCornerBrackets(k.camHoverBox, camCol, 1.15f, 8.f, 0.18f);
      const float2 ctr =
          toDesk(k.camHoverBox.center[0], k.camHoverBox.center[1]);
      SkPaint cp;
      cp.setAntiAlias(true);
      cp.setStyle(SkPaint::kStroke_Style);
      cp.setStrokeWidth(1.15f * pt);
      cp.setColor(camCol);
      canvas.drawCircle(ctr.x, ctr.y, 3.0f * pt, cp);
    }

    // Multi-selection outlines + union bounding box.
    if (k.multiBoxes.size() > 1) {
      float loX = 1e30f, loY = 1e30f, hiX = -1e30f, hiY = -1e30f;
      for (const auto& mb : k.multiBoxes) {
        float2 c[4];
        for (int idx = 0; idx < 4; ++idx) {
          c[idx] = toDesk(mb.corners[idx * 2], mb.corners[idx * 2 + 1]);
          loX = std::min(loX, c[idx].x);
          loY = std::min(loY, c[idx].y);
          hiX = std::max(hiX, c[idx].x);
          hiY = std::max(hiY, c[idx].y);
        }
        strokePoly(c, 4, true, SkColorSetARGB(165, 0xB3, 0xC6, 0x6B), 1.0f);
      }
      if (hiX > loX && hiY > loY) {
        SkPaint up;
        up.setAntiAlias(true);
        up.setStyle(SkPaint::kStroke_Style);
        up.setStrokeWidth(1.25f * pt);
        up.setColor(SkColorSetARGB(255, 0xB3, 0xC6, 0x6B));
        canvas.drawRect(SkRect::MakeLTRB(loX, loY, hiX, hiY), up);
      }
    }

    // Active marquee lasso selection rectangle.
    if (k.hasLasso) {
      const float2 p0 = toDesk(k.lasso[0], k.lasso[1]);
      const float2 p1 = toDesk(k.lasso[2], k.lasso[3]);
      const SkRect lr = SkRect::MakeLTRB(
          std::min(p0.x, p1.x), std::min(p0.y, p1.y), std::max(p0.x, p1.x),
          std::max(p0.y, p1.y));
      SkPaint lf;
      lf.setAntiAlias(false);
      lf.setStyle(SkPaint::kFill_Style);
      lf.setColor(SkColorSetARGB(36, 0xB3, 0xC6, 0x6B));
      canvas.drawRect(lr, lf);
      SkPaint ls;
      ls.setAntiAlias(false);
      ls.setStyle(SkPaint::kStroke_Style);
      ls.setStrokeWidth(pt);
      ls.setColor(SkColorSetARGB(255, 0xB3, 0xC6, 0x6B));
      canvas.drawRect(lr, ls);
    }

    // Hover outline: clean 1pt single stroke without black border.
    if (k.hover.active) {
      float2 c[4];
      for (int idx = 0; idx < 4; ++idx) {
        c[idx] = toDesk(k.hover.corners[idx * 2], k.hover.corners[idx * 2 + 1]);
      }
      strokePoly(c, 4, true, SkColorSetA((SkColor)k.hover.color, 215), 1.0f);
    }

    // Selected layer: Google Slides-style clean 1.25pt frame + crisp white-filled handles.
    if (k.picked.active) {
      const SkColor accent = (SkColor)k.picked.color;
      auto seenGrip = [&](const char* name) {
        return k.grip.empty() || k.grip == name;
      };
      float2 c[4];
      for (int idx = 0; idx < 4; ++idx) {
        c[idx] =
            toDesk(k.picked.corners[idx * 2], k.picked.corners[idx * 2 + 1]);
      }
      strokePoly(c, 4, true, accent, 1.25f);
      const float2 top = toDesk(k.picked.top[0], k.picked.top[1]);
      const float2 mid = toDesk(k.picked.center[0], k.picked.center[1]);
      if (k.picked.rotateHandle && seenGrip("turn")) {
        float2 n = top - mid;
        const float nLen = std::hypot(n.x, n.y);
        n = nLen < 1.f ? float2{0.f, -1.f} : n / nLen;
        const float2 knob = top + n * (18.f * pt);
        const float2 stem[2] = {top, knob};
        strokePoly(stem, 2, false, accent, 1.0f);
        slideHandleCircle(knob, k.grip == "turn" ? 4.8f : 3.6f, accent);
      }
      for (int idx = 0; idx < 4; ++idx) {
        const std::string key = "corner " + std::to_string(idx);
        if (!seenGrip(key.c_str())) continue;
        slideHandleSquare(c[idx], k.grip == key ? 9.0f : 7.0f, accent);
      }
      if (k.picked.rotateHandle && !k.hasCrop) {
        for (int idx = 0; idx < 4; ++idx) {
          const int sideIdx = (idx + 1) % 4;
          const std::string key = "side " + std::to_string(sideIdx);
          if (!seenGrip(key.c_str())) continue;
          const float2 a = c[idx];
          const float2 b = c[(idx + 1) % 4];
          const float2 edge = b - a;
          const float len = std::hypot(edge.x, edge.y);
          if (len < 28.f * pt) continue;
          const float2 m = (a + b) * 0.5f;
          const float angleDeg =
              std::atan2(edge.y, edge.x) * (180.f / 3.14159265f);
          canvas.save();
          canvas.translate(m.x, m.y);
          canvas.rotate(angleDeg);
          const bool lit = (k.grip == key);
          const float hw = (lit ? 5.25f : 4.25f) * pt;
          const float hh = (lit ? 2.0f : 1.75f) * pt;
          const SkRRect rr = SkRRect::MakeRectXY(
              SkRect::MakeLTRB(-hw, -hh, hw, hh), 1.6f * pt, 1.6f * pt);
          SkPaint fill;
          fill.setAntiAlias(true);
          fill.setStyle(SkPaint::kFill_Style);
          fill.setColor(lit ? accent : SkColorSetARGB(255, 0xFF, 0xFF, 0xFF));
          canvas.drawRRect(rr, fill);
          SkPaint rim;
          rim.setAntiAlias(true);
          rim.setStyle(SkPaint::kStroke_Style);
          rim.setStrokeWidth(1.25f * pt);
          rim.setColor(accent);
          canvas.drawRRect(rr, rim);
          canvas.restore();
        }
      }
      // Crop dim mask & clean Google Slides crop bars/corners.
      if (k.hasCrop) {
        const float2 ex = c[1] - c[0];
        const float2 ey = c[3] - c[0];
        const float2 cr[4] = {
            c[0] + ex * k.crop[0] + ey * k.crop[1],
            c[0] + ex * (1.f - k.crop[2]) + ey * k.crop[1],
            c[0] + ex * (1.f - k.crop[2]) + ey * (1.f - k.crop[3]),
            c[0] + ex * k.crop[0] + ey * (1.f - k.crop[3]),
        };
        SkPathBuilder mask;
        mask.setFillType(SkPathFillType::kEvenOdd);
        mask.moveTo(c[0].x, c[0].y);
        for (int ci = 1; ci < 4; ++ci) mask.lineTo(c[ci].x, c[ci].y);
        mask.close();
        mask.moveTo(cr[0].x, cr[0].y);
        for (int ci = 1; ci < 4; ++ci) mask.lineTo(cr[ci].x, cr[ci].y);
        mask.close();
        SkPaint mp;
        mp.setAntiAlias(true);
        mp.setStyle(SkPaint::kFill_Style);
        mp.setColor(SkColorSetARGB(90, 0x0A, 0x0A, 0x0A));
        canvas.drawPath(mask.detach(), mp);
        strokePoly(cr, 4, true, accent, 1.25f);
        for (int ci = 0; ci < 4; ++ci) {
          const std::string key = "crop c" + std::to_string(ci);
          if (seenGrip(key.c_str())) {
            slideHandleCircle(cr[ci], k.grip == key ? 5.0f : 3.6f, accent);
          }
        }
        const float2 mids[4] = {(cr[0] + cr[3]) * 0.5f, (cr[0] + cr[1]) * 0.5f,
                                (cr[1] + cr[2]) * 0.5f, (cr[3] + cr[2]) * 0.5f};
        for (int ci = 0; ci < 4; ++ci) {
          const std::string key = "crop " + std::to_string(ci);
          if (!seenGrip(key.c_str())) continue;
          const float big = (k.grip == key) ? 1.4f : 1.0f;
          const float2 along = (ci % 2 == 0) ? float2{0.f, 7.f * big * pt}
                                             : float2{7.f * big * pt, 0.f};
          const float2 seg[2] = {mids[ci] - along, mids[ci] + along};
          strokePoly(seg, 2, false, accent, 2.5f);
        }
      }
      // Quiet minimal pivot ring (expands to clean crosshair while dragging anchor).
      if (seenGrip("anchor")) {
        const float2 piv = toDesk(k.picked.pivot[0], k.picked.pivot[1]);
        if (k.grip == "anchor") {
          SkPaint ring;
          ring.setAntiAlias(true);
          ring.setStyle(SkPaint::kStroke_Style);
          ring.setStrokeWidth(1.25f * pt);
          ring.setColor(accent);
          canvas.drawCircle(piv.x, piv.y, 7.0f * pt, ring);
          for (float2 d :
               {float2{1, 0}, float2{-1, 0}, float2{0, 1}, float2{0, -1}}) {
            const float2 seg[2] = {piv + d * (3.f * pt), piv + d * (11.f * pt)};
            strokePoly(seg, 2, false, accent, 1.15f);
          }
        } else {
          SkPaint pivFill;
          pivFill.setAntiAlias(true);
          pivFill.setStyle(SkPaint::kFill_Style);
          pivFill.setColor(SkColorSetARGB(210, 0xFF, 0xFF, 0xFF));
          canvas.drawCircle(piv.x, piv.y, 3.2f * pt, pivFill);
          SkPaint pivRim;
          pivRim.setAntiAlias(true);
          pivRim.setStyle(SkPaint::kStroke_Style);
          pivRim.setStrokeWidth(1.15f * pt);
          pivRim.setColor(accent);
          canvas.drawCircle(piv.x, piv.y, 3.2f * pt, pivRim);
        }
      }
    }

    // Path edit mode: Bezier tangent stems + handles + anchor vertices (clean Google Slides style).
    if (!k.pathHandles.empty() || !k.pathPts.empty()) {
      const SkColor accent = SkColorSetARGB(255, 0xB3, 0xC6, 0x6B);
      const SkColor stemCol = SkColorSetARGB(190, 0xB3, 0xC6, 0x6B);
      for (size_t hi = 0; hi + 3 < k.pathHandles.size(); hi += 4) {
        const float2 hp = toDesk(k.pathHandles[hi], k.pathHandles[hi + 1]);
        const float2 op = toDesk(k.pathHandles[hi + 2], k.pathHandles[hi + 3]);
        const float2 seg[2] = {op, hp};
        strokePoly(seg, 2, false, stemCol, 1.0f);
        slideHandleCircle(hp, 2.8f, accent);
      }
      for (size_t pi = 0; pi + 1 < k.pathPts.size(); pi += 2) {
        const float2 pp = toDesk(k.pathPts[pi], k.pathPts[pi + 1]);
        slideHandleSquare(pp, 6.2f, accent);
      }
    }
  });
}

std::shared_ptr<std::atomic<bool>> queue_dawn_done(Stage& s) {
  auto done = std::make_shared<std::atomic<bool>>(false);
  if (!s.dawn_queue()) {
    done->store(true, std::memory_order_release);
    return done;
  }
  auto* holder = new std::shared_ptr<std::atomic<bool>>(done);
  WGPUQueueWorkDoneCallbackInfo info{};
  info.mode = WGPUCallbackMode_AllowProcessEvents;
  info.callback = [](WGPUQueueWorkDoneStatus, WGPUStringView, void* u1, void*) {
    auto* p = static_cast<std::shared_ptr<std::atomic<bool>>*>(u1);
    (*p)->store(true, std::memory_order_release);
    delete p;
  };
  info.userdata1 = holder;
  wgpuQueueOnSubmittedWorkDone(s.dawn_queue(), info);
  return done;
}

}  // namespace

Live* live_open(Stage& s, uint32_t w, uint32_t h) {
  if (!s.dawn) return nullptr;
  Live* l = new Live;
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  l->w = w, l->h = h;
  if (!live_buffers(l)) {
    live_unshare(l);
    delete l;
    return nullptr;
  }
  for (int i = 0; i < Live::N; ++i) {
    WGPUSharedTextureMemory mem = live_share(l, i, (void*)s.dawn_device());
    if (!mem) continue;
    auto img = SharedImage::wrap_shared_memory(
        *s.dawn, mem, w, h, SharedImageFormat::BGRA8, live_surface(l, i));
    if (!img) continue;
    WGPUTexture tex = img->begin_dawn(false);
    if (!tex) continue;
    l->sharedImg[i] = std::shared_ptr<SharedImage>(std::move(img));
    l->shared[i] = tex;
  }
  for (int i = 0; i < Live::N; ++i) {
    if (!l->shared[i]) {
      live_close(s, l);
      return nullptr;
    }
    l->seen[i] = stage_import_texture(
        s, l->shared[i], Texture::InternalFormat::RGBA8,
        Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
    l->target[i] = stage_make_rt(s, l->seen[i]);
  }
  return l;
}

void live_close(Stage& s, Live* l) {
  if (!l) return;
  if (s.engine) s.engine->flushAndWait();
  if (s.dawn) s.dawn->wait_idle();
  for (int i = 0; i < Live::N; ++i) {
    stage_destroy_rt(s, l->target[i]);
    stage_destroy_texture(s, l->seen[i]);
  }
  if (s.engine) s.engine->flushAndWait();
  for (int i = 0; i < Live::N; ++i) {
    l->sharedImg[i].reset();
    l->shared[i] = nullptr;
  }
  live_unshare(l);
  for (int i = 0; i < l->flightCount; ++i) {
    auto& f = l->flight[(l->flightHead + i) % Live::MAX_FLIGHT];
    if (f.fence) s.engine->destroy(f.fence), f.fence = nullptr;
    f.dawnDone.reset();
  }
  l->flightCount = 0;
  delete l;
}

void live_draw(Stage& s, Live* l) {
  Live* desk = l->desk && s.desk.w ? l->desk : nullptr;
  const bool hasOver = (s.vizOver != nullptr);
  const bool placed = desk && hasOver;
  s.out = desk && !placed ? desk->target[desk->next] : l->target[l->next];
  s.outShared = desk && !placed ? desk->sharedImg[desk->next].get()
                                : l->sharedImg[l->next].get();
  if (desk && !placed) desk_lay(s, true);
  Texture* const wasInto = s.drawTarget;
  if (!hasOver)
    s.drawTarget = desk && !placed ? desk->seen[desk->next] : l->seen[l->next];
  if (placed) {
    const int j = desk->next;
    const float rx = (float)s.desk.x;
    const float ry = (float)s.desk.y;
    const float rw = (float)(s.w * s.desk.scale);
    const float rh = (float)(s.h * s.desk.scale);
    // Render the full off-stage pasteboard workspace into `desk->target[j]`
    // via a standalone Filament pass (outside the main beginFrame/endFrame so
    // `s.view` never collides with itself), then place `vizOut` into the exact
    // composition sub-rect with UV cropping so zoom/pan never distorts it.
    s.vizLastly = [&s, desk, j, rx, ry, rw, rh] {
      RenderTarget* savedRt = s.view->getRenderTarget();
      const auto savedBlend = s.view->getBlendMode();
      desk_lay(s, true);
      if (s.continuousRasterize && s.scene && s.camera) {
        // Re-rasterize screen-space vector shapes/text against the widened desk
        // camera & viewport so artwork extending onto the pasteboard is not
        // cropped to the composition rect.
        s.continuousRasterize(s, s.scene, *s.camera, s.view->getViewport());
      }
      s.view->setBlendMode(filament::View::BlendMode::TRANSLUCENT);
      s.view->setRenderTarget(desk->target[j]);
      s.renderer->renderStandaloneView(s.view);
      if (s.hasOverlay && s.view_overlay) {
        const auto clearWas = s.renderer->getClearOptions();
        auto overlayClear = clearWas;
        overlayClear.clear = false;
        overlayClear.discard = false;
        s.renderer->setClearOptions(overlayClear);
        s.view_overlay->setRenderTarget(desk->target[j]);
        s.view_overlay->setViewport(s.view->getViewport());
        s.view_overlay->setCamera(&s.view->getCamera());
        s.renderer->renderStandaloneView(s.view_overlay);
        s.renderer->setClearOptions(clearWas);
      }
      filament_sync_submit(s);
      s.view->setRenderTarget(savedRt);
      s.view->setBlendMode(savedBlend);
      desk_lay(s, false);
      if (s.vizOut && desk->sharedImg[j]) {
        screen_place_shared(s, *s.vizOut, *desk->sharedImg[j],
                            SharedImageOrigin::TopLeft, rx, ry, rw, rh,
                            /*clearDst=*/false);
      }
    };
  }
  if (!hasOver) {
    s.view->setRenderTarget(s.out);
  }
  // When drawing directly into the desk pasteboard (`desk && !placed`), keep
  // the surround transparent so Flutter's StageTokens.surround / checkerboard
  // shows cleanly outside the composition instead of solid black.
  s.view->setBlendMode((s.transparentStage || (desk && !placed))
                           ? filament::View::BlendMode::TRANSLUCENT
                           : filament::View::BlendMode::OPAQUE);
  const bool drew = draw(s, nullptr, false);
  s.vizLastly = nullptr;
  s.drawTarget = wasInto;
  if (!drew) {
    if (desk && !placed) desk_lay(s, false);
    if (!hasOver) s.view->setRenderTarget(nullptr);
    s.out = nullptr;
    s.outShared = nullptr;
    return;
  }
  if (desk) {
    // Ensure Filament submitted the frame before Skia Graphite draws directly on Dawn.
    if (!hasOver) filament_sync_submit(s);
    desk_marks(s, desk, desk->next);
  }
  int deskSlot = -1;
  if (desk) {
    if (!placed) desk_lay(s, false);
    deskSlot = desk->next;
    desk->next = (desk->next + 1) % Live::N;
  }
  const int mainSlot = (desk && !placed) ? -1 : l->next;
  if (mainSlot >= 0) l->next = (l->next + 1) % Live::N;
  if (l->flightCount >= Live::MAX_FLIGHT) {
    auto& oldest = l->flight[l->flightHead];
    if (oldest.dawnDone) {
      const auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(2);
      while (!oldest.dawnDone->load(std::memory_order_acquire)) {
        if (!s.dawn_instance() || std::chrono::steady_clock::now() >= deadline)
          break;
        wgpuInstanceProcessEvents(s.dawn_instance());
        std::this_thread::yield();
      }
      oldest.dawnDone.reset();
    }
    if (oldest.fence) {
      oldest.fence->wait(Fence::Mode::FLUSH);
      s.engine->destroy(oldest.fence);
      oldest.fence = nullptr;
    }
    if (oldest.mainSlot >= 0) l->front = oldest.mainSlot, ++l->frames;
    if (Live* d = l->desk; d && oldest.deskSlot >= 0)
      d->front = oldest.deskSlot, ++d->frames;
    if (oldest.syncSeq > l->completedSyncSeq)
      l->completedSyncSeq = oldest.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  if (s.dawn) {
    if (!desk && !hasOver) filament_sync_submit(s);
    slot = {nullptr, queue_dawn_done(s), mainSlot, deskSlot, 0};
  } else {
    slot = {s.engine->createFence(), nullptr, mainSlot, deskSlot, 0};
    s.engine->flush();
  }
  ++l->flightCount;
  ++l->submitCount;
  if (!hasOver) {
    s.view->setRenderTarget(nullptr);
  }
  s.out = nullptr;
  s.outShared = nullptr;
}

void live_show(Stage& s, Live* l, WGPUTexture frameTexture) {
  if (!s.dawn || !frameTexture) return;
  Live* desk = l->desk && s.desk.w ? l->desk : nullptr;
  if (desk) {
    screen_place_texture(s, frameTexture, desk->shared[desk->next],
                         (float)s.desk.x, (float)s.desk.y,
                         (float)(s.w * s.desk.scale),
                         (float)(s.h * s.desk.scale), /*clearDst=*/true,
                         /*flipY=*/false);
  } else {
    DawnPass* copy = screen_shared_copy(s);
    if (!copy) return;
    copy->draw(*s.dawn, &frameTexture, 1, l->shared[l->next]);
  }
  int deskSlot = -1;
  if (desk) {
    desk_marks(s, desk, desk->next);
    deskSlot = desk->next;
    desk->next = (desk->next + 1) % Live::N;
  }
  const int mainSlot = desk ? -1 : l->next;
  if (mainSlot >= 0) l->next = (l->next + 1) % Live::N;
  if (l->flightCount >= Live::MAX_FLIGHT) {
    auto& oldest = l->flight[l->flightHead];
    if (oldest.dawnDone) {
      const auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(2);
      while (!oldest.dawnDone->load(std::memory_order_acquire)) {
        if (!s.dawn_instance() || std::chrono::steady_clock::now() >= deadline)
          break;
        wgpuInstanceProcessEvents(s.dawn_instance());
        std::this_thread::yield();
      }
      oldest.dawnDone.reset();
    }
    if (oldest.fence) {
      oldest.fence->wait(Fence::Mode::FLUSH);
      s.engine->destroy(oldest.fence);
      oldest.fence = nullptr;
    }
    if (oldest.mainSlot >= 0) l->front = oldest.mainSlot, ++l->frames;
    if (Live* d = l->desk; d && oldest.deskSlot >= 0)
      d->front = oldest.deskSlot, ++d->frames;
    if (oldest.syncSeq > l->completedSyncSeq)
      l->completedSyncSeq = oldest.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  if (s.dawn) {
    if (!desk) filament_sync_submit(s);
    slot = {nullptr, queue_dawn_done(s), mainSlot, deskSlot, 0};
  } else {
    slot = {s.engine->createFence(), nullptr, mainSlot, deskSlot, 0};
    s.engine->flush();
  }
  ++l->flightCount;
  ++l->submitCount;
}

void live_tag_latest(Live* l, uint64_t syncSeq) {
  if (!l || l->flightCount <= 0 || syncSeq == 0) return;
  const int idx = (l->flightHead + l->flightCount - 1) % Live::MAX_FLIGHT;
  if (syncSeq > l->flight[idx].syncSeq) l->flight[idx].syncSeq = syncSeq;
}

bool live_ready(Stage& s, Live* l) {
  if (s.dawn_instance()) wgpuInstanceProcessEvents(s.dawn_instance());
  while (l->flightCount > 0) {
    auto& f = l->flight[l->flightHead];
    if (f.dawnDone) {
      if (!f.dawnDone->load(std::memory_order_acquire)) break;
      f.dawnDone.reset();
    } else if (f.fence) {
      if (f.fence->wait(Fence::Mode::DONT_FLUSH, 0) !=
          Fence::FenceStatus::CONDITION_SATISFIED)
        break;
      s.engine->destroy(f.fence);
      f.fence = nullptr;
    }
    if (f.mainSlot >= 0) l->front = f.mainSlot, ++l->frames;
    if (Live* desk = l->desk; desk && f.deskSlot >= 0)
      desk->front = f.deskSlot, ++desk->frames;
    if (f.syncSeq > l->completedSyncSeq) l->completedSyncSeq = f.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  return l->flightCount < Live::N - 1;
}

bool live_idle(const Live* l) { return !l || l->flightCount == 0; }

}  // namespace motolii
