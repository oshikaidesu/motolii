#include "entry/render_thread.h"

#include <filament/Engine.h>
#include <filament/Options.h>
#include <filament/View.h>
#include <math/vec2.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <utility>

#include "document/document.h"
#include "document/edit/paths.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/shown.h"
#include "document/marks.h"
#include "entry/motolii_handle.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Engine;
using filament::View;
namespace math = filament::math;

thread_local std::string why_asked;

namespace {

constexpr uint32_t kLayerLabelPalette[16] = {
    0xFFFF94A6, 0xFFFFA529, 0xFFF7F47C, 0xFFBFFB00, 0xFF1AFF2F, 0xFF25FFA8,
    0xFF5CFFE8, 0xFF8BC5FF, 0xFF5480E4, 0xFF92A7FF, 0xFFD86CE4, 0xFFE553A0,
    0xFFFF3636, 0xFFF66C03, 0xFF10A4EE, 0xFF00BFAF,
};

bool fill_desk_box(Doc& d, int layer, double now, Stage::DeskBox& out,
                   uint32_t color) {
  out = {};
  if (layer <= 0) return false;
  double f[8] = {};
  if (!doc_frame(d, layer, now, f)) return false;
  const double cx = f[0], cy = f[1], hw = 0.5 * f[2], hh = 0.5 * f[3];
  const double rad = f[4] * (M_PI / 180.0);
  const double cs = std::cos(rad), sn = std::sin(rad);
  auto put = [&](int idx, double sx, double sy) {
    const double lx = sx * hw, ly = sy * hh;
    out.corners[idx * 2] = (float)(cx + lx * cs - ly * sn);
    out.corners[idx * 2 + 1] = (float)(cy + lx * sn + ly * cs);
  };
  put(0, -1.0, -1.0);
  put(1, 1.0, -1.0);
  put(2, 1.0, 1.0);
  put(3, -1.0, 1.0);
  out.top[0] = (float)(cx + hh * sn);
  out.top[1] = (float)(cy - hh * cs);
  out.center[0] = (float)cx;
  out.center[1] = (float)cy;
  out.pivot[0] = (float)f[5];
  out.pivot[1] = (float)f[6];
  out.rotateHandle = doc_literal_word(d, layer, "kind") != "camera";
  out.color = color;
  out.active = true;
  return true;
}

}  // namespace

void sync_desk_marks(Motolii* m) {
  if (!m || !m->s || !m->d) return;
  Stage& s = *m->s;
  Doc& d = *m->d;
  auto& dk = s.desk;
  dk.picked = {};
  dk.hover = {};
  dk.parentBox = {};
  dk.lockBox = {};
  dk.camHoverBox = {};
  dk.multiBoxes.clear();
  dk.cameras.clear();
  dk.guidesX.clear();
  dk.guidesY.clear();
  dk.pivotPts.clear();
  dk.pathPts.clear();
  dk.pathHandles.clear();
  if (dk.w == 0) return;
  std::lock_guard<std::recursive_timed_mutex> holding(d.lock);
  const double now = m->playback.now;
  const auto& ov = m->window.overlay;
  dk.hideMarks = m->playback.playing;
  dk.grid = ov.grid;
  dk.safe = ov.safe;
  dk.pivots = ov.pivots;
  dk.hasCrop = ov.hasCrop;
  for (int i = 0; i < 4; ++i) dk.crop[i] = ov.crop[i];
  dk.hasLasso = ov.hasLasso;
  for (int i = 0; i < 4; ++i) dk.lasso[i] = ov.lasso[i];
  dk.hasSnapX = ov.hasSnapX;
  dk.hasSnapY = ov.hasSnapY;
  dk.snapX = ov.snapX;
  dk.snapY = ov.snapY;
  dk.grip = ov.grip;

  // Document guides (x / y in composition px).
  {
    std::istringstream gs(doc_guides(d));
    std::string axis;
    double at = 0.0;
    while (gs >> axis >> at) {
      if (axis == "x")
        dk.guidesX.push_back((float)at);
      else if (axis == "y")
        dk.guidesY.push_back((float)at);
    }
  }

  const int pick = m->window.pick;
  const int hover = m->window.hover;
  const auto layers = doc_layers(d);
  if (!dk.hideMarks) {
    if (!ov.camMode && pick > 0 && !ov.editPath &&
        doc_literal_word(d, pick, "kind") != "camera") {
      fill_desk_box(d, pick, now, dk.picked, 0xFFB3C66B);
    }
    if (!ov.camMode && hover > 0 && hover != pick &&
        doc_literal_word(d, hover, "kind") != "camera") {
      const uint32_t col = kLayerLabelPalette[(size_t)((hover * 5) & 15)];
      fill_desk_box(d, hover, now, dk.hover, col);
    }
    if (ov.parent > 0) {
      fill_desk_box(d, ov.parent, now, dk.parentBox, 0xFFA1A1A1);
    }
    if (ov.lockTarget > 0) {
      fill_desk_box(d, ov.lockTarget, now, dk.lockBox, 0xFF8BC5FF);
    }
    if (ov.camHover > 0 && ov.camHover != ov.lockTarget) {
      fill_desk_box(d, ov.camHover, now, dk.camHoverBox, 0xFF8BC5FF);
    }
    if (ov.many.size() > 1) {
      for (int id : ov.many) {
        Stage::DeskBox mb{};
        if (fill_desk_box(d, id, now, mb, 0xFFB3C66B)) {
          dk.multiBoxes.push_back(mb);
        }
      }
    }
    if (ov.pivots) {
      for (int id : layers) {
        if (id == pick) continue;
        double f[8] = {};
        if (doc_frame(d, id, now, f)) {
          dk.pivotPts.push_back((float)f[5]);
          dk.pivotPts.push_back((float)f[6]);
        }
      }
    }
    if (ov.editPath && pick > 0) {
      std::vector<double> xy(512), of(512);
      int p = doc_points(d, pick, now, xy.data(), (int)(xy.size() / 2));
      if (p > (int)(xy.size() / 2)) {
        xy.resize((size_t)p * 2);
        p = doc_points(d, pick, now, xy.data(), p);
      }
      dk.pathPts.reserve((size_t)p * 2);
      for (int k = 0; k < p * 2; ++k) dk.pathPts.push_back((float)xy[(size_t)k]);
      int h = doc_points(d, pick, now, xy.data(),
                         (int)(std::min(xy.size(), of.size()) / 2), true,
                         of.data());
      if (h > (int)(xy.size() / 2) || h > (int)(of.size() / 2)) {
        xy.resize((size_t)h * 2);
        of.resize((size_t)h * 2);
        h = doc_points(d, pick, now, xy.data(), h, true, of.data());
      }
      dk.pathHandles.reserve((size_t)h * 4);
      for (int k = 0; k < h; ++k) {
        dk.pathHandles.push_back((float)xy[(size_t)k * 2]);
        dk.pathHandles.push_back((float)xy[(size_t)k * 2 + 1]);
        dk.pathHandles.push_back((float)of[(size_t)k * 2]);
        dk.pathHandles.push_back((float)of[(size_t)k * 2 + 1]);
      }
    }
  }
  if (d.working_camera.on) {
    auto pushCam = [&](int camId, bool pickedCam) {
      const DocViewCamera e = doc_view_camera_of(d, camId, now);
      const double high = 6.0 * e.far * std::tan(0.5 * e.fov);
      const double wide = high * double(s.w) / std::max(1.0, double(s.h));
      const math::double3 x = (e.round * math::double4{wide, 0, 0, 0}).xyz;
      const math::double3 y = (e.round * math::double4{0, high, 0, 0}).xyz;
      const math::double3 corners[4] = {e.look - x + y, e.look + x + y,
                                        e.look + x - y, e.look - x - y};
      const math::mat4 vp =
          s.camera->getProjectionMatrix() * s.camera->getViewMatrix();
      Stage::DeskCamera cam{};
      cam.picked = pickedCam;
      bool allFront = true;
      for (int i = 0; i < 4; ++i) {
        const math::double4 c = vp * math::double4{corners[i], 1.0};
        if (c.w <= 0.0) {
          allFront = false;
          break;
        }
        const math::double2 at = doc_seen(d, corners[i]);
        cam.frame[i * 2] = (float)at.x;
        cam.frame[i * 2 + 1] = (float)at.y;
      }
      cam.hasFrame = allFront;
      const math::double4 cl = vp * math::double4{e.look, 1.0};
      if (cl.w > 0.0) {
        const math::double2 at = doc_seen(d, e.look);
        cam.look[0] = (float)at.x;
        cam.look[1] = (float)at.y;
        cam.hasLook = true;
      }
      if (cam.hasFrame || cam.hasLook) dk.cameras.push_back(cam);
    };
    bool hadCam = false;
    for (int layer : layers) {
      if (doc_literal_word(d, layer, "kind") != "camera") continue;
      hadCam = true;
      pushCam(layer, layer == pick);
    }
    // When Edit View is opened without an explicit Camera layer, show the
    // default 1920x1080 output frame so the user always sees what gets exported.
    if (!hadCam) pushCam(0, false);
  } else if (ov.camMode && s.w > 0 && s.h > 0) {
    // Camera View with Camera mode active: draw the Boxcam frame and corner/roll
    // handles around the composition edges in the GPU desk pass.
    Stage::DeskCamera cam{};
    cam.picked = true;
    cam.hasFrame = true;
    cam.frame[0] = 0.f;
    cam.frame[1] = 0.f;
    cam.frame[2] = (float)s.w;
    cam.frame[3] = 0.f;
    cam.frame[4] = (float)s.w;
    cam.frame[5] = (float)s.h;
    cam.frame[6] = 0.f;
    cam.frame[7] = (float)s.h;
    dk.cameras.push_back(cam);
  }
}

void live_camera(Motolii* m) {
  Stage& s = *m->s;
  Doc& d = *m->d;
  if (!m->window.second) return live_draw(s, m->live);
  const bool desk = m->live->desk && s.desk.w, camera = d.working_camera.on;
  if (desk) live_draw(s, m->live);
  const uint32_t w = s.desk.w;
  if (camera) {
    std::lock_guard<std::recursive_timed_mutex> holding(d.lock);
    d.working_camera.asked = false;
    time_is(s, m->playback.now);
  }
  s.desk.w = 0;
  live_draw(s, m->live);
  s.desk.w = w;
  if (camera) {
    std::lock_guard<std::recursive_timed_mutex> holding(d.lock);
    d.working_camera.asked = true;
    time_is(s, m->playback.now);
  }
}
void stage_scale(Motolii* m) {
  static const double fixed = std::getenv("MOTOLII_SCALE")
                                  ? std::atof(std::getenv("MOTOLII_SCALE"))
                                  : 0.0;
  double want = 1.0;
  if (fixed > 0.0) want = fixed;
  // GPU time is proportional to the number of pixels drawn, so the pixel count
  // is cut by the factor by which the budget is exceeded. The linear scale is
  // the square root of that.
  else if (m->playback.playing && m->resolution.gpu_ms > 0.0)
    want = std::clamp(m->resolution.scale * std::sqrt(m->resolution.budget /
                                                      m->resolution.gpu_ms),
                      0.5, 1.0);
  if (std::fabs(want - m->resolution.scale) < 0.05 &&
      !(want == 1.0 && m->resolution.scale != 1.0))
    return;
  m->resolution.scale = want;
  View::DynamicResolutionOptions o;
  o.enabled = want < 1.0, o.minScale = o.maxScale = math::float2{(float)want},
  o.quality = filament::QualityLevel::MEDIUM;
  m->s->view->setDynamicResolutionOptions(o);
}
int posted(Motolii* m, const std::string& kind, std::function<void()> does) {
  if (!m) return 0;
  {
    std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
    if (m->render_thread.closing) return 0;
    const bool isCarry =
        kind.rfind("carry ", 0) == 0 && kind != "carry grip";
    const bool prevCarry =
        m->render_thread.lastPosted.rfind("carry ", 0) == 0;
    if (!prevCarry || kind == "carry grip") {
      // Clear carry slots across any ordering barrier (sync call, non-carry
      // post, or grip start) so coalescing never reorders across barriers.
      for (auto it = m->render_thread.latest.begin();
           it != m->render_thread.latest.end();) {
        if (it->first.rfind("carry ", 0) == 0)
          it = m->render_thread.latest.erase(it);
        else
          ++it;
      }
    }
    auto& waiting = m->render_thread.latest[kind];
    if (waiting && (m->render_thread.lastPosted == kind || isCarry))
      *waiting = std::move(does);
    else {
      auto mine = std::make_shared<std::function<void()>>(std::move(does));
      waiting = mine;
      m->render_thread.asked.push_back([m, kind, mine] {
        std::function<void()> now;
        {
          std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
          now = std::move(*mine);
          if (m->render_thread.latest[kind] == mine)
            m->render_thread.latest.erase(kind);
        }
        now();
        m->render_thread.changed = true;
      });
      m->render_thread.lastPosted = kind;
    }
  }
  m->render_thread.asked_now.notify_one();
  return 1;
}

}  // namespace motolii
