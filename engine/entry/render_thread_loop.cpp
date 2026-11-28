#include "entry/render_thread_loop.h"

#include <filament/Camera.h>
#include <filament/ColorGrading.h>
#include <filament/Engine.h>
#include <filament/Renderer.h>
#include <filament/ToneMapper.h>
#include <filament/View.h>
#include <filament/Viewport.h>
#include <utils/Entity.h>
#include <gst/gst.h>
#include <sqlite3.h>
#ifdef __APPLE__
#include <pthread.h>
#include <sys/qos.h>
#endif

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <exception>
#include <functional>
#include <future>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "document/document.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/scripts/recipes.h"
#include "document/undo.h"
#include "entry/calls_time.h"
#include "entry/crash_report.h"
#include "entry/motolii_handle.h"
#include "entry/render_thread.h"
#include "entry/snapshot.h"
#include "gpu/screen_interop.h"
#include "media/sound_playback.h"
#include "media/video_datamosh.h"
#include "media/video_layer.h"
#include "preview/playback_cache.h"
#include "rendering/FrameScheduler.hpp"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Camera;
using filament::ColorGrading;
using filament::Engine;
using filament::Renderer;
using filament::View;

void render_thread_run(Motolii* m, std::string document, int wide, int high,
                       std::promise<bool>* opened) {
  // Run at user-interactive priority. The thread makes the frames the window
  // shows, and macOS puts such threads on its performance cores.
#ifdef __APPLE__
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
  // A document that stores its own size is opened at that size.
  const bool says = doc_size(document.c_str(), &wide, &high);
  m->s = new Stage(open_stage(wide, high));
  m->s->camera->lookAt({0.f, 0.f, 6.f}, {0.f, 0.f, 0.f}, {0, 1, 0});
  m->s->camera->setProjection(30.0, double(wide) / double(high), 0.05, 60.0,
                              Camera::Fov::VERTICAL);
  // AO: so a plain solid reads as three-dimensional.
  m->s->view->setAmbientOcclusionOptions({.enabled = true});
  // Off: Filament's refraction pass draws sheets over transparent faces
  // regardless of depth. The built-in glass does not use that pass.
  m->s->view->setScreenSpaceRefractionEnabled(false);
  // Linear tone map: video/photo/text keeps its original colors.
  static filament::LinearToneMapper as_it_is;
  m->s->view->setColorGrading(
      ColorGrading::Builder().toneMapper(&as_it_is).build(*m->s->engine));
  // Load IBL, then open the document.
  const bool ok =
      room(*m->s, "out/lightroom/lightroom_ibl.ktx", 60000.f) &&
      (m->d = doc_open(*m->s, document.c_str()));
  // A new document takes the size it was first opened at.
  if (ok && !says) doc_size_is(m->d->file, wide, high), doc_forget(*m->d);
  if (ok) {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    snapshot_update(m), snapshot_time(m);
    m->snapshots.easings = doc_own_easings_made();
  }
  opened->set_value(ok);
  if (!ok) return;
  auto last = std::chrono::steady_clock::now();
  // Draw once more when a bend changes the outline after the snapshot, so the
  // window's box catches up without waiting for the drag to end.
  uint64_t bent_seen = 0;
  // Skip judging the first frames while materials compile.
  const auto opened_at = last;
  // True while something moves. False in the first 2 s (material compile).
  const auto moving = [m, opened_at](uint64_t drew_before, uint64_t beat) {
    return m->watch.watching &&
           std::chrono::steady_clock::now() - opened_at >
               std::chrono::seconds(2) &&
           (m->playback.playing || (drew_before && beat - drew_before <= 2));
  };
  m->display.beat.reset(thermion::FrameScheduler::create(RATE));
  m->display.beat->setTargetFps(RATE);
  m->display.beat->start(
      [](uint64_t, void* p) {
        auto* m = static_cast<Motolii*>(p);
        {
          std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
          ++m->display.beats;
        }
        m->render_thread.asked_now.notify_one();
      },
      m);
  for (;;) {
    // An exception abandons the iteration; the loop continues.
    try {
      std::deque<std::function<void()>> todo;
      uint64_t beat;
      {
        m->render_thread.status = "waiting for a change or a beat";
        breadcrumb("waiting");
        std::unique_lock<std::mutex> hold(m->render_thread.asked_lock);
        const bool running = m->live &&
                             (m->playback.playing || m->render_thread.changed),
                   pending = m->live && !live_idle(m->live),
                   canDraw = !m->live || m->live->flightCount < Live::N - 1;
        // Running with a free slot: wake directly on call/beat (or publish
        // completed fences within 1 ms). Pipeline full or final idle frame:
        // brief 500 us poll. Caching ahead: no artificial sleep. Idle: 500 ms.
        if (running && canDraw) {
          if (pending)
            m->render_thread.asked_now.wait_for(
                hold, std::chrono::milliseconds(1), [m] {
                  return !m->render_thread.asked.empty() ||
                         m->render_thread.closing ||
                         m->display.beats != m->display.drew_at;
                });
          else
            m->render_thread.asked_now.wait(hold, [m] {
              return !m->render_thread.asked.empty() ||
                     m->render_thread.closing ||
                     m->display.beats != m->display.drew_at;
            });
        } else if (pending) {
          m->render_thread.asked_now.wait_for(
              hold, std::chrono::microseconds(500), [m] {
                return !m->render_thread.asked.empty() ||
                       m->render_thread.closing;
              });
        } else if (!m->render_thread.ahead) {
          m->render_thread.asked_now.wait_for(
              hold, std::chrono::milliseconds(500), [m] {
                return !m->render_thread.asked.empty() ||
                       m->render_thread.closing ||
                       (m->live &&
                        (m->playback.playing || m->render_thread.changed));
              });
        }
        if (m->render_thread.closing) break;
        todo.swap(m->render_thread.asked);
        beat = m->display.beats;
        if (m->display.seen_beat && beat > m->display.seen_beat + 1)
          m->timing.beats_unseen += (long)(beat - m->display.seen_beat - 1);
        m->display.seen_beat = beat;
      }
      auto lap_at = std::chrono::steady_clock::now();
      const auto round_at = lap_at;
      const auto lap = [&](int i) {
        const auto n = std::chrono::steady_clock::now();
        const double ms =
            1e3 * std::chrono::duration<double>(n - lap_at).count();
        m->timing.part_ms[i] += ms;
        m->timing.part_most[i] = std::max(m->timing.part_most[i], ms);
        lap_at = n;
      };
      // Check for changed shader/script files. During playback, only when the
      // window reports a file change.
      if (todo.empty() && m->live &&
          ((!m->playback.playing && !m->render_thread.changed) ||
           m->render_thread.files_seen != files_changed())) {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        m->render_thread.files_seen = files_changed();
        if (doc_files_moved(*m->d))
          doc_match(*m->d), m->render_thread.changed = true;
      }
      lap(0);
      m->render_thread.status = "doing the changes asked";
      breadcrumb("changes");
      {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        const long rows = sqlite3_total_changes(m->d->file);
        for (auto& does : todo) does();
        if (!todo.empty()) ++m->display.writes_on_beat;
        lap(6);
        // User's own easings folder → tile appears at once. Otherwise
        // re-snapshot if the document changed.
        if (doc_own_easings(), doc_own_easings_made() != m->snapshots.easings)
          m->snapshots.easings = doc_own_easings_made(), snapshot_update(m);
        else if (sqlite3_total_changes(m->d->file) != m->snapshots.rows)
          snapshot_update(m);
        // Catch-all revision bump for posted() calls that skip
        // on_render_thread. Harmless if already bumped: stage_cache_fresh
        // compares for equality.
        if (sqlite3_total_changes(m->d->file) != rows)
          m->revision.fetch_add(1, std::memory_order_release);
      }
      lap(1);
      if (mosh_done.exchange(false)) {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        doc_match(*m->d);
        m->render_thread.changed = true;
      }
      // Path operator dragged past sheet edge. Grow once; place_canvas headroom
      // prevents this from firing every frame.
      if (m->s->bentOverflow) {
        m->s->bentOverflow = false;
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        doc_forget(*m->d), doc_match(*m->d);
        m->render_thread.changed = true;
      }
      m->render_thread.status = "telling the window";
      breadcrumb("notify");
      snapshot_notify(m);
      if (!m->playback.playing)
        for (auto& [who, h] : m->playback.heard)
          if (h.on)
            gst_element_set_state(h.bin, GST_STATE_PAUSED), h.on = false;
      lap(2);
      const auto finished = [m] {
        return m->live ? m->live->frames.load() +
                             (m->live->desk ? m->live->desk->frames.load() : 0)
                       : 0ull;
      };
      const auto had = finished();
      const bool ready = !m->live || live_ready(*m->s, m->live);
      // Tell Flutter that a frame is available.
      if (finished() != had)
        if (auto listener = m->window.shown.load())
          listener(m->window.shown_with.load());
      lap(3);
      m->render_thread.status = "keeping pictures ahead";
      breadcrumb("cache");
      const auto t = std::chrono::steady_clock::now();
      if (!todo.empty() || m->playback.playing || m->render_thread.changed)
        m->render_thread.stirred = t;
      m->render_thread.ahead = false;
      // Cache a few frames of each video ahead while idle (no live GPU frame in flight).
      if (m->live && live_idle(m->live) && todo.empty() && !m->playback.playing &&
          !m->render_thread.changed &&
          t - m->render_thread.stirred > std::chrono::milliseconds(300)) {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        doc_settle(*m->d);
        int begun = 0;
        for (auto& [layer, shown] : m->d->on_stage.shown)
          if (shown.drawn) begun += frames_ahead(*m->s, shown.drawn, 2);
        if (begun) m->s->engine->flush();
        m->render_thread.ahead = begun > 0;
        // After 5 s idle, write work-area frames that would be late to disk.
        if (t - m->render_thread.stirred > std::chrono::seconds(5) &&
            !std::getenv("MOTOLII_KEEP_NONE")) {
          stage_cache_fresh(m->playback.cache, *m->d, *m->s, m->revision.load(),
                            RATE);
          m->render_thread.ahead =
              stage_cache_one(m->playback.cache, *m->d, *m->s, RATE,
                              m->resolution.budget) ||
              m->render_thread.ahead;
        }
      }
      lap(4);
      // Redraw at full size after playback stops.
      if (m->live && !m->playback.playing && m->resolution.scale != 1.0 &&
          !std::getenv("MOTOLII_SCALE"))
        stage_scale(m), m->render_thread.changed = true;
      if (m->live && beat != m->display.drew_at &&
          (m->playback.playing || m->render_thread.changed) && !ready &&
          beat != m->display.busy_at) {
        m->display.busy_at = beat, ++m->timing.beats_gpu_busy;
        // GPU missed this beat: still finishing the previous frame.
        if (moving(m->display.drew_at, beat)) {
          const auto last = m->s->renderer->getFrameInfoHistory(1);
          const double gpu = !last.empty() && last[0].gpuFrameComplete > 0
                                 ? (double)(last[0].gpuFrameComplete -
                                            last[0].backendBeginFrame) /
                                       1e6
                                 : 0.0;
          char why[160];
          std::snprintf(why, sizeof why,
                        "the inside's picture on the GPU: not done at the beat "
                        "(its last took %.1f ms)",
                        gpu);
          std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
          broke_one(m, why);
        }
      }
      if (m->window.pickResult) {
        const uint64_t seq =
            m->window.pickResult->seq.load(std::memory_order_acquire);
        if (seq != m->window.pickSeenSeq) {
          m->window.pickSeenSeq = seq;
          const uint32_t eid =
              m->window.pickResult->entity.load(std::memory_order_relaxed);
          const int hx =
              m->window.pickResult->hitX.load(std::memory_order_relaxed);
          const int hy =
              m->window.pickResult->hitY.load(std::memory_order_relaxed);
          int hit = 0;
          {
            std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
            hit = doc_layer_at_entity(*m->d, *m->s, utils::Entity::import(eid));
          }
          if (!m->window.hasPickHit || hit != m->window.pickHit ||
              hx != m->window.pickHitX || hy != m->window.pickHitY) {
            m->window.hasPickHit = true;
            m->window.pickHit = hit;
            m->window.pickHitX = hx;
            m->window.pickHitY = hy;
            std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
            snapshot_time(m);
            snapshot_notify(m);
          }
        }
      }
      if (m->live && beat != m->display.drew_at && !m->playback.playing &&
          !m->render_thread.changed && beat != m->display.still_at)
        m->display.still_at = beat, ++m->timing.beats_still;
      if (!m->live || beat == m->display.drew_at ||
          !(m->playback.playing || m->render_thread.changed) || !ready) {
        last = m->playback.playing || !ready ? last : t;
        continue;
      }
      // Advance by wall clock; loop at the end of the work area.
      if (m->playback.playing) {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        const double runs = doc_seconds(*m->d);
        double from = 0.0, to = runs;
        doc_work(*m->d, &from, &to);
        if (m->playback.fresh) {
          // Never add stale idle wall time on the first frame after play starts.
          m->playback.fresh = false;
          const double now = m->playback.now;
          if (m->playback.loop) {
            m->playback.past_work = false;
            if (now >= to - 1e-4 || now < from) m->playback.now = from;
          } else if (now >= runs - 1e-4) {
            m->playback.past_work = false;
            m->playback.now = (to >= runs - 1e-4) ? from : 0.0;
          } else if (now > to + 1e-4) {
            m->playback.past_work = true;
          } else if (now >= to - 1e-4) {
            m->playback.past_work = false;
            m->playback.now = from;
          } else {
            m->playback.past_work = false;
          }
        } else {
          const double dt = std::clamp(
              std::chrono::duration<double>(t - last).count(), 0.0, 0.25);
          const double on = m->playback.now + dt;
          if (!m->playback.loop) {
            const double limit = m->playback.past_work ? runs : to;
            if (on >= limit)
              m->playback.now = limit, m->playback.playing = false;
            else
              m->playback.now = on;
          } else if (on >= to || on < from) {
            const double span = to - from;
            m->playback.now = span > 1e-6 && on >= to
                                  ? from + std::fmod(on - from, span)
                                  : from;
          } else
            m->playback.now = on;
        }
      }
      last = t;
      const uint64_t drew_before = m->display.drew_at;
      {
        std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
        m->display.drew_at = beat;
      }
      ++m->timing.beats_rendered;
      if (m->display.writes_on_beat > 1) ++m->timing.beats_two;
      m->display.writes_on_beat = 0;
      m->s->by_clock = m->playback.playing;
      // Video/sound work deferred until the document lock is released.
      std::vector<std::function<void()>> videos;
      std::map<const void*, Stage::Sound> sounds;
      // A relation that remembers has not caught up → redraw next beat.
      bool behind = false;
      {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        m->render_thread.evaluating = true;
        m->d->solver.live = true,
        m->d->solver.slice = std::chrono::steady_clock::now();
        m->s->later = &videos;
        time_is(*m->s, m->playback.now);
        m->s->later = nullptr;
        if (m->s->desk.w) {
          auto& k = m->s->desk;
          k.picked = m->window.pick > 0 &&
                     doc_frame(*m->d, m->window.pick, m->playback.now, k.pick);
          k.hovered =
              m->window.hover > 0 && m->window.hover != m->window.pick &&
              doc_frame(*m->d, m->window.hover, m->playback.now, k.hover);
          k.rotateHandle = doc_word(*m->d, m->window.pick, "kind") != "camera";
          doc_desk_cameras(*m->d, m->playback.now, m->window.pick, *m->s);
        }
        snapshot_time(m);
        bent_seen = m->s->bentChanges;
        m->render_thread.evaluating = false;
        behind = std::exchange(m->d->solver.behind, false);
        sounds = heard_told(*m->s);
      }
      snapshot_notify(m);
      const auto videos_from = std::chrono::steady_clock::now();
      const long late_before = video_late;
      m->render_thread.status = "putting the films at the moment";
      breadcrumb("films");
      for (const auto& now : videos) now();
      // No frame yet or seek in flight → redraw next beat.
      const bool again =
          (!m->playback.playing && video_late != late_before) || behind;

      {
        const double ms =
            1e3 * std::chrono::duration<double>(
                      std::chrono::steady_clock::now() - videos_from)
                      .count();
        m->timing.videos_ms += ms;
        m->timing.videos_most = std::max(m->timing.videos_most, ms);
      }
      m->render_thread.status = "putting the sounds at the moment";
      breadcrumb("sounds");
      heard(sounds, m->playback.heard, m->playback.now, m->playback.playing);
      const auto evaluated = std::chrono::steady_clock::now();
      {
        std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
        stage_cache_fresh(m->playback.cache, *m->d, *m->s, m->revision.load(),
                          RATE);
      }
      m->render_thread.status = "drawing";
      breadcrumb("draw");
      // During playback, use a cached frame if one exists.
      if (!m->playback.playing || m->d->working_camera.asked ||
          m->window.second || m->s->transparentStage ||
          m->window.pickRequested ||
          !stage_cache_show(m->playback.cache, *m->s, m->live, m->playback.now,
                            RATE)) {
        if (m->playback.cache.dirty_scene) {
          std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
          time_is(*m->s, m->playback.now);
          m->playback.cache.dirty_scene = false;
        }
        if (m->window.pickRequested) {
          m->window.pickRequested = false;
          // In editor desk mode (desk && !s.over), s.view renders directly into
          // the desk buffer at (s.desk.x, s.desk.y) scaled by s.desk.scale.
          const bool inDesk =
              m->live && m->live->desk && m->s->desk.w > 0 && !m->s->over;
          const auto vp = m->s->view->getViewport();
          const double vw = inDesk ? (double)m->s->desk.w : (double)vp.width;
          const double vh = inDesk ? (double)m->s->desk.h : (double)vp.height;
          if (vw > 0.0 && vh > 0.0 && m->s->w > 0 && m->s->h > 0) {
            const double fx =
                inDesk ? m->window.pickX * m->s->desk.scale + m->s->desk.x
                       : m->window.pickX * vw / m->s->w;
            const double fyTop =
                inDesk ? m->window.pickY * m->s->desk.scale + m->s->desk.y
                       : m->window.pickY * vh / m->s->h;
            // WebGPUDriver::readPixels reads top-down; Metal/GL read bottom-up.
            const bool flipY = m->s->engine->getBackend() !=
                               filament::Engine::Backend::WEBGPU;
            const double fy = flipY ? (vh - fyTop) : fyTop;
            const uint32_t px = (uint32_t)std::clamp(
                std::lround(fx), 0L, (long)vw - 1);
            const uint32_t py = (uint32_t)std::clamp(
                std::lround(fy), 0L, (long)vh - 1);
            const int compX = (int)std::lround(m->window.pickX);
            const int compY = (int)std::lround(m->window.pickY);
            auto slot = m->window.pickResult;
            m->s->view->pick(
                px, py,
                [slot = std::move(slot), compX, compY](
                    filament::View::PickingQueryResult const& res) {
                  slot->entity.store(res.renderable.getId(),
                                     std::memory_order_relaxed);
                  slot->hitX.store(compX, std::memory_order_relaxed);
                  slot->hitY.store(compY, std::memory_order_relaxed);
                  slot->seq.fetch_add(1, std::memory_order_release);
                });
          }
        }
        live_camera(m);
      }
      const auto rendered = std::chrono::steady_clock::now();
      lap(5);
      // Measure GPU time every frame (median of recent frames) so the meter tracks reality instead of holding stale spikes.
      {
        std::vector<int64_t> took;
        for (const auto& f : m->s->renderer->getFrameInfoHistory(8)) {
          if (f.gpuFrameDuration > 0)
            took.push_back(f.gpuFrameDuration);
          else if (f.gpuFrameComplete > 0 && f.backendBeginFrame > 0)
            took.push_back(f.gpuFrameComplete - f.backendBeginFrame);
        }
        if (!took.empty()) {
          std::nth_element(took.begin(), took.begin() + took.size() / 2,
                           took.end());
          const double ms = (double)took[took.size() / 2] / 1e6;
          m->resolution.gpu_ms = ms;
          m->resolution.gpu_most = std::max(m->resolution.gpu_most, ms);
        }
      }
      // Adjust dynamic resolution every 30 frames to avoid thrashing.
      if (++m->resolution.judged % 30 == 0) stage_scale(m);
      m->timing.spent[2] +=
          std::chrono::duration<double>(evaluated - t).count(),
          m->timing.many[2]++;
      m->timing.spent[3] +=
          std::chrono::duration<double>(rendered - evaluated).count(),
          m->timing.many[3]++;
      const auto ms = [](auto a, auto b) {
        return 1e3 * std::chrono::duration<double>(b - a).count();
      };
      m->resolution.frame_ms = ms(round_at, rendered);
      // A frame took the render thread longer than a beat to make, so the next
      // beat came while it was busy. That is a missed 60 fps. It is reported
      // with the time of each part.
      if (ms(round_at, rendered) > BEAT_MS && moving(drew_before, beat)) {
        char why[200];
        std::snprintf(why, sizeof why,
                      "the inside's picture %.1f ms (changes %.1f, the moment "
                      "%.1f, drawing %.1f)",
                      ms(round_at, rendered), ms(round_at, t), ms(t, evaluated),
                      ms(evaluated, rendered));
        std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
        broke_one(m, why);
      }
      // Redraw if a bend changed the outline after this frame's snapshot.
      m->render_thread.changed = again || m->s->bentChanges != bent_seen;
    } catch (const std::exception& e) {
      std::fprintf(stderr, "motolii: the hand's round threw while %s: %s\n",
                   m->render_thread.status.load(), e.what());
      m->error = std::string("the hand's round threw: ") + e.what();
      ++m->timing.rounds_threw;
      m->render_thread.evaluating = false;
      m->render_thread.changed = false;
      m->playback.playing = false;
    } catch (...) {
      std::fprintf(stderr,
                   "motolii: the hand's round threw (unknown) while %s\n",
                   m->render_thread.status.load());
      m->error = "the hand's round threw (unknown)";
      ++m->timing.rounds_threw;
      m->render_thread.evaluating = false;
      m->render_thread.changed = false;
      m->playback.playing = false;
    }
  }
  for (auto& [who, h] : m->playback.heard) heard_off(h);
  if (m->display.beat) m->display.beat->stop();
  if (m->playback.cache.next.valid()) delete m->playback.cache.next.get();
  // Release every Live, StageCache, Doc layer/effect, and interop resource
  // while the Engine is still alive so zero MaterialInstances remain when
  // FEngine::shutdown runs (it frees mMaterials before leftover instances).
  if (m->s && m->s->engine) {
    m->s->engine->flushAndWait();
    m->window.shown = nullptr;
    Live* live = nullptr;
    Live* desk = nullptr;
    {
      std::lock_guard<std::mutex> hold(m->live_lock);
      live = m->live;
      m->live = nullptr;
      if (live) desk = live->desk, live->desk = nullptr;
    }
    if (desk) live_close(*m->s, desk);
    if (live) live_close(*m->s, live);
    if (m->playback.cache.target)
      m->s->engine->destroy(m->playback.cache.target),
          m->playback.cache.target = nullptr;
    if (m->playback.cache.into)
      m->s->engine->destroy(m->playback.cache.into),
          m->playback.cache.into = nullptr;
    if (m->playback.cache.shown)
      m->s->engine->destroy(m->playback.cache.shown),
          m->playback.cache.shown = nullptr;
    if (m->d) doc_teardown(*m->d);
    if (m->s->fxCacheDrop)
      m->s->fxCacheDrop(*m->s), m->s->fxCacheDrop = nullptr,
                                m->s->fxCache = nullptr;
    points_programs_drop(m->s->engine);
    for (interop::Screen* sc : m->s->edge_screens)
      if (sc) interop::drop(m->s->engine, sc);
    for (int k = 0; k < 3; ++k) {
      if (m->s->edge_scratch.rt[k])
        m->s->engine->destroy(m->s->edge_scratch.rt[k]),
            m->s->edge_scratch.rt[k] = nullptr;
      if (m->s->edge_scratch.tex[k])
        m->s->engine->destroy(m->s->edge_scratch.tex[k]),
            m->s->edge_scratch.tex[k] = nullptr;
    }
    if (m->s->place_copy) interop::drop(m->s->engine, m->s->place_copy);
    for (int k = 0; k < 2; ++k) {
      if (m->s->place_tone[k]) interop::drop(m->s->engine, m->s->place_tone[k]);
      if (m->s->place_fsr[k]) interop::drop(m->s->engine, m->s->place_fsr[k]);
    }
    m->s->engine->flushAndWait();
  }
  if (m->d) doc_close_file(*m->d);
  if (m->s && m->s->engine) close_stage(*m->s);
}

}  // namespace motolii
