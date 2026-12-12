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
#include "document/evaluate/camera.h"
#include "document/evaluate/shown.h"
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
  s.desk.picked = {};
  s.desk.hover = {};
  s.desk.cameras.clear();
  if (s.desk.w == 0) return;
  std::lock_guard<std::recursive_timed_mutex> holding(d.lock);
  const double now = m->playback.now;
  s.desk.hideMarks = m->playback.playing;
  const int pick = m->window.pick;
  const int hover = m->window.hover;
  if (!s.desk.hideMarks) {
    if (pick > 0 && doc_literal_word(d, pick, "kind") != "camera") {
      fill_desk_box(d, pick, now, s.desk.picked, 0xFFB3C66B);
    }
    if (hover > 0 && hover != pick &&
        doc_literal_word(d, hover, "kind") != "camera") {
      const uint32_t col =
          kLayerLabelPalette[(size_t)((hover * 5) & 15)];
      fill_desk_box(d, hover, now, s.desk.hover, col);
    }
  }
  if (d.working_camera.on) {
    for (int layer : doc_layers(d)) {
      if (doc_literal_word(d, layer, "kind") != "camera") continue;
      const DocViewCamera e = doc_view_camera_of(d, layer, now);
      const double high = 6.0 * e.far * std::tan(0.5 * e.fov);
      const double wide = high * double(s.w) / std::max(1.0, double(s.h));
      const math::double3 x = (e.round * math::double4{wide, 0, 0, 0}).xyz;
      const math::double3 y = (e.round * math::double4{0, high, 0, 0}).xyz;
      const math::double3 corners[4] = {e.look - x + y, e.look + x + y,
                                        e.look + x - y, e.look - x - y};
      const math::mat4 vp =
          s.camera->getProjectionMatrix() * s.camera->getViewMatrix();
      Stage::DeskCamera cam{};
      cam.picked = (layer == pick);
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
      if (cam.hasFrame || cam.hasLook) s.desk.cameras.push_back(cam);
    }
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
