// Non-shape continuous vector layer builders and drawers (text, SVG, MIDI roll,
// Lottie).
#include "stage/canvas/canvas_vector_internal.h"

#include <SkSVGDOM.h>
#include <SkSVGRenderContext.h>
#include <SkShaper_factory.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkColor.h>
#include <include/core/SkMatrix.h>
#include <include/core/SkPaint.h>
#include <include/core/SkRRect.h>
#include <include/core/SkStream.h>

#include <algorithm>
#include <cstdint>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "community/css/svg.h"
#include "stage/canvas/canvas_renderables.h"

namespace motolii {

using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

sk_sp<SkSVGDOM> parse_svg_dom(Stage& s, const std::string& bytes) {
  if (bytes.empty()) return nullptr;
  SkMemoryStream stream(bytes.data(), bytes.size(), false);
  SkSVGDOM::Builder builder;
  if (SkiaGraphiteHost* skia = s.ensure_skia()) {
    if (auto fm = skia->font_mgr()) builder.setFontManager(fm);
  }
  builder.setTextShapingFactory(SkShapers::Primitive::Factory());
  return builder.make(stream);
}

SkSize measure_svg_dom(const SkSVGDOM& dom) {
  SkSVGSVG* root = dom.getRoot();
  if (!root) return {0.f, 0.f};
  SkSVGLengthContext lctx({0.f, 0.f});
  SkSize sz = root->intrinsicSize(lctx);
  if (sz.width() <= 0.f || sz.height() <= 0.f) {
    if (const auto& vb = root->getViewBox(); vb.has_value() && !vb->isEmpty()) {
      sz = {vb->width(), vb->height()};
    } else {
      sz = {512.f, 512.f};
    }
  }
  return sz;
}

}  // namespace

namespace vector_detail {

void draw_midi_roll_scene(SkCanvas& c, const VectorScene& v) {
  SkPaint bg;
  bg.setColor(SK_ColorBLACK);
  c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), bg);
  SkPaint np;
  np.setAntiAlias(true);
  np.setStyle(SkPaint::kFill_Style);
  for (size_t i = 0; i < v.midiNotes.size(); ++i) {
    const VectorMidiNote& n = v.midiNotes[i];
    const float halfIn = 0.5f * std::max(0.f, n.inset);
    const float rx0 = n.x + halfIn;
    const float ry0 = n.y + halfIn;
    const float rw = std::max(1.f, n.w - n.inset);
    const float rh = std::max(1.f, n.h - n.inset);
    const SkRect rect = SkRect::MakeXYWH(rx0, ry0, rw, rh);
    const bool hasMove = i < v.midiMoves.size();
    if (!hasMove && c.quickReject(rect)) continue;
    const float lit = i < v.midiLit.size() ? v.midiLit[i] : 0.f;
    const float3 col = min(v.midiBaseColour + 0.3f * lit, float3{1.f});
    np.setColor4f({std::clamp(col.x, 0.f, 1.f), std::clamp(col.y, 0.f, 1.f),
                   std::clamp(col.z, 0.f, 1.f), 1.f});
    const float rad = 0.5f * rh;
    if (hasMove) {
      const tvg::Matrix& tm = v.midiMoves[i];
      SkMatrix sm;
      sm.setAll(tm.e11, tm.e12, tm.e13, tm.e21, tm.e22, tm.e23, 0.f, 0.f, 1.f);
      c.save();
      c.concat(sm);
      if (!c.quickReject(rect))
        c.drawRRect(SkRRect::MakeRectXY(rect, rad, rad), np);
      c.restore();
    } else {
      c.drawRRect(SkRRect::MakeRectXY(rect, rad, rad), np);
    }
  }
}

void sync_css_svg_dom(Stage& s, VectorScene& v) {
  if (v.kind != VectorScene::Kind::Svg || !v.cssSvg ||
      v.svgFrame == v.lastParsedSvgFrame)
    return;
  if (const char* now = motolii_svg_at(v.cssSvg.get(), v.svgFrame / 60.0)) {
    if (auto dom = parse_svg_dom(s, std::string(now))) {
      dom->setContainerSize({v.logicalW, v.logicalH});
      v.svgDom = std::move(dom);
    }
  }
  v.lastParsedSvgFrame = v.svgFrame;
}

}  // namespace vector_detail

Canvas2D* vector_text(Stage& s, VectorTextSpec spec, const mat4f& place,
                      float high, float3 colour, const char* lay, float4 edge,
                      const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia() || spec.w <= 0.f || spec.h <= 0.f)
    return nullptr;
  Canvas2D* d = new Canvas2D;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Path;
  v->logicalW = spec.w;
  v->logicalH = spec.h;
  v->fillRgb = colour;
  v->edgeRgba = edge;
  v->fx = fx;
  v->hollow = fx.hollow;
  v->evenOdd = fx.evenOdd;
  v->defaultJoin = 1;  // Round join for text (matches canvas_type.cpp)
  v->strokeScale = spec.tall;
  v->livePrimaryW = spec.stroke;
  for (const Canvas2DFx::Rim& r : fx.rims)
    v->liveRimW.push_back(std::max(0.f, r.color.w * spec.tall));
  v->textColors = std::move(spec.colored);
  v->textBgRects = std::move(spec.bgRects);
  v->textBgColor = spec.bgColor;
  v->textDx = spec.dx;
  v->textDy = spec.dy;
  for (const VectorColorLayer& cl : spec.colorLayers) {
    if (cl.cmds.empty() || cl.pts.empty()) continue;
    VectorScene::SkColorLayer sl;
    sl.path = vector_detail::build_sk_path(
        cl.cmds.data(), (uint32_t)cl.cmds.size(), cl.pts.data(),
        (uint32_t)cl.pts.size(), false);
    sl.rgba = cl.rgba;
    sl.paintKind = cl.paintKind;
    sl.gradCoords = cl.gradCoords;
    sl.extend = cl.extend;
    sl.stops = cl.stops;
    v->textColorLayers.push_back(std::move(sl));
  }
  for (const VectorSvgGlyphSpec& sg : spec.svgGlyphs) {
    // OpenType SVG glyphs draw above the baseline (y < 0); ensure root `<svg>`
    // does not clip negative Y when no explicit `overflow` attribute exists.
    std::string xml = sg.xml;
    const size_t svgPos = xml.find("<svg");
    if (svgPos != std::string::npos) {
      const char after = svgPos + 4 < xml.size() ? xml[svgPos + 4] : '\0';
      const bool plainSvgTag =
          after == '>' || after == ' ' || after == '\t' || after == '\n' ||
          after == '\r';
      const size_t tagEnd = xml.find('>', svgPos);
      if (plainSvgTag && tagEnd != std::string::npos &&
          xml.find("overflow=", svgPos) > tagEnd) {
        xml.insert(svgPos + 4, " overflow=\"visible\"");
      }
    }
    if (auto dom = parse_svg_dom(s, xml)) {
      const float scale = sg.upem > 0.f ? sg.size / sg.upem : 1.f;
      dom->setContainerSize({sg.upem, sg.upem});
      v->textSvgGlyphs.push_back(
          VectorScene::SkSvgGlyph{std::move(dom), sg.x, sg.y, scale, sg.size});
    }
  }

  tvg::Initializer::init(0);
  tvg::Shape* shape = tvg::Shape::gen();
  d->shape = shape;
  d->plain = std::move(spec.cmds);
  d->plainAt = std::move(spec.pts);
  if (!d->plain.empty() && !d->plainAt.empty()) {
    shape->appendPath(d->plain.data(), (uint32_t)d->plain.size(),
                      d->plainAt.data(), (uint32_t)d->plainAt.size());
    v->path = vector_detail::build_sk_path(
        d->plain.data(), (uint32_t)d->plain.size(), d->plainAt.data(),
        (uint32_t)d->plainAt.size(), v->evenOdd);
  }
  ++d->outlineRev;

  d->tallBy = spec.tallBy;
  d->wideBy = spec.w / std::max(spec.h, 1e-6f);
  d->strokeScale = spec.tall;
  d->livePrimaryStroke = edge.w;
  for (const Canvas2DFx::Rim& r : fx.rims)
    d->liveRimStrokes.push_back(r.color.w);
  d->em = spec.em;
  d->plainHigh = spec.h;
  d->plainSide = std::min(spec.w, spec.h);
  d->fine = spec.fine;
  d->line = spec.line;
  d->letters = std::move(spec.letters);
  d->boxes = std::move(spec.boxes);
  d->contourOffsets = std::move(spec.contourOffsets);
  d->contourYBounds = std::move(spec.contourYBounds);
  d->layoutWideBy = spec.layoutWideBy;
  d->glyphBoxes = std::move(spec.glyphBoxes);
  d->lettersDown = spec.lettersDown;
  d->linePitch = spec.linePitch;
  d->bands = spec.bands;
  d->words = std::move(spec.words);
  d->textFont = std::move(spec.fontFile);
  d->textWide = spec.textWide;
  d->textAt = spec.textAt;
  if (spec.retype) {
    auto fn = std::move(spec.retype);
    d->retype = [d, fn = std::move(fn)](const std::string& now) {
      fn(d, now);
    };
  }
  Canvas2D* built = vector_detail::finish_vector_canvas(
      s, d, std::move(v), place, high * d->tallBy, true, lay, fx);
  if (built && built->layoutWideBy > 0.f) {
    built->ownHalf = {0.5f * built->sheetHigh * built->layoutWideBy,
                      0.5f * built->sheetHigh};
  }
  return built;
}

Canvas2D* vector_svg(Stage& s, const char* file, const std::string& svgText,
                     const mat4f& place, float high, float3 ground, bool shown,
                     const char* lay, const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia()) return nullptr;
  std::string text = svgText;
  if (text.empty() && file && *file) text = read_text(file);
  if (text.empty()) return nullptr;

  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Svg;
  v->ground = ground;
  v->fx = fx;

  Canvas2D* d = new Canvas2D;
  if (text.find("@keyframes") != std::string::npos) {
    std::shared_ptr<MotoliiSvg> css(motolii_svg_new(text.c_str()),
                                    motolii_svg_free);
    if (css) {
      const char* frame0 = motolii_svg_at(css.get(), 0.0);
      auto dom = parse_svg_dom(s, frame0 ? std::string(frame0) : text);
      if (dom) {
        const SkSize sz = measure_svg_dom(*dom);
        if (sz.width() > 0.f && sz.height() > 0.f) {
          dom->setContainerSize(sz);
          v->logicalW = sz.width();
          v->logicalH = sz.height();
          v->svgDom = std::move(dom);
          v->cssSvg = std::move(css);
          v->svgFrame = 0;
          v->lastParsedSvgFrame = 0;
          d->frames = 36000.f;
          d->seconds = 600.f;
          d->redraw = [d](int at) {
            if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Svg)
              return;
            VectorScene& vs = *d->vector;
            if (!vs.cssSvg || at == vs.svgFrame) return;
            vs.svgFrame = at;
            ++vs.contentVersion;
            vs.lastRenderHash = 0;
          };
          return vector_detail::finish_vector_canvas(
              s, d, std::move(v), place, high, shown, lay, fx);
        }
      }
    }
  }

  auto dom = parse_svg_dom(s, text);
  if (!dom) {
    delete d;
    return nullptr;
  }
  const SkSize sz = measure_svg_dom(*dom);
  if (sz.width() <= 0.f || sz.height() <= 0.f) {
    delete d;
    return nullptr;
  }
  dom->setContainerSize(sz);
  v->logicalW = sz.width();
  v->logicalH = sz.height();
  v->svgDom = std::move(dom);
  return vector_detail::finish_vector_canvas(s, d, std::move(v), place, high,
                                             shown, lay, fx);
}

Canvas2D* vector_midi_roll(Stage& s, float rollW, float rollH,
                           std::vector<VectorMidiNote> notes,
                           const mat4f& place, float high, const char* lay,
                           const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia() || rollW <= 0.f || rollH <= 0.f)
    return nullptr;
  Canvas2D* d = new Canvas2D;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::MidiRoll;
  v->logicalW = rollW;
  v->logicalH = rollH;
  v->fx = fx;
  v->midiNotes = std::move(notes);
  return vector_detail::finish_vector_canvas(s, d, std::move(v), place, high,
                                             true, lay, fx);
}

void vector_attach_lottie(Stage& s, Canvas2D* d, float srcW, float srcH,
                          float high, float3 ground, const Canvas2DFx& fx) {
  if (!d || !d->canvas || !d->film || srcW <= 0.f || srcH <= 0.f) return;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Lottie;
  v->logicalW = srcW;
  v->logicalH = srcH;
  v->lottieSrcW = srcW;
  v->lottieSrcH = srcH;
  v->sheetHigh = high;
  v->ground = ground;
  v->fx = fx;
  v->screenSpace = !fx.thick && !fx.bevel && !fx.split && fx.copies <= 1;
  v->quadMinX = 0.f;
  v->quadMinY = 0.f;
  v->quadMaxX = srcW;
  v->quadMaxY = srcH;
  v->allocW = (uint32_t)std::max(1.f, d->canvasWide);
  v->allocH = (uint32_t)std::max(1.f, d->canvasHigh);
  v->allocMips = canvas_mip_levels(v->allocW, v->allocH);
  v->lottiePaint = d->film->picture();
  d->vector = v;
  vector_detail::register_continuous(s, d);
}

void vector_sync_midi_lit(Canvas2D* d, const std::vector<float>& lit,
                          const std::vector<tvg::Matrix>& moves,
                          float3 baseColour) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::MidiRoll)
    return;
  VectorScene& v = *d->vector;
  v.midiLit = lit;
  v.midiMoves = moves;
  v.midiBaseColour = baseColour;
  ++v.contentVersion;
  v.lastRenderHash = 0;
}

float vector_svg_aspect(const char* file) {
  const std::string text = read_text(file);
  if (text.empty()) return 0.f;
  SkMemoryStream stream(text.data(), text.size(), false);
  auto dom = SkSVGDOM::Builder()
                 .setTextShapingFactory(SkShapers::Primitive::Factory())
                 .make(stream);
  if (!dom) return 0.f;
  const SkSize sz = measure_svg_dom(*dom);
  return sz.height() > 0.f ? sz.width() / sz.height() : 0.f;
}

}  // namespace motolii
