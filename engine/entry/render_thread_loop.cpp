#include "entry/render_thread_loop.h"

#include <sqlite3.h>
#ifdef __APPLE__
#include <pthread.h>
#include <sys/qos.h>
#endif

#include <cmath>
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

#include "base/runtime_errors.h"
#include "community/css/css.h"
#include "document/document.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/scripts/recipes.h"
#include "document/undo.h"
#include "entry/calls/calls_time.h"
#include "entry/crash_report.h"
#include "entry/motolii_handle.h"
#include "entry/render_thread.h"
#include "entry/snapshot.h"
#include "media/audio/sound_playback.h"
#include "media/video/video_datamosh.h"
#include "media/video/video_layer.h"
#include "preview/playback_cache.h"
#include "rendering/FrameScheduler.hpp"
#include "shelf/shelf_folders.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

bool doc_carry_defer_take();

namespace {

void surface_runtime_errors(Motolii* m, uint64_t& seen_runtime_errors,
                            bool publish_snapshot) {
  const uint64_t now_err = runtime_error_count();
  if (now_err <= seen_runtime_errors) return;
  seen_runtime_errors = now_err;
  const RuntimeErrorEntry last_err = last_runtime_error();
  if (last_err.message.empty() || !m->d) return;
  {
    std::lock_guard<std::recursive_timed_mutex> hold(m->d->lock);
    m->error = "[" + last_err.runtime + "] " + last_err.message;
    m->runtime_error = m->error;
    m->runtime_error_seq = now_err;
    if (publish_snapshot) snapshot_update(m);
  }
  if (publish_snapshot) snapshot_notify(m);
}

bool open_render_session(Motolii* m, const std::string& document, int wide,
                         int high, uint64_t& seen_runtime_errors,
                         std::promise<bool>* opened) {
  bool ok = false;
  try {
    // A document that stores its own size is opened at that size.
    const bool says = doc_size(document.c_str(), &wide, &high);
    m->s = new Stage(open_stage(wide, high));
    stage_init_default_view(*m->s, wide, high);
    // Load IBL, then open the document.
    ok = room(*m->s, "out/lightroom/lightroom_ibl.ktx", 60000.f) &&
         (m->d = doc_open(*m->s, document.c_str()));
    // A new document takes the size it was first opened at.
    if (ok && !says) doc_size_is(m->d->file, wide, high), doc_forget(*m->d);
    if (ok) {
      surface_runtime_errors(m, seen_runtime_errors, false);
      std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
      snapshot_update(m), snapshot_time(m);
      m->snapshots.easings = doc_own_easings_made();
    }
  } catch (const std::exception& e) {
    report_runtime_error("open", e.what());
    ok = false;
  } catch (...) {
    report_runtime_error("open", "unexpected error while opening project");
    ok = false;
  }
  opened->set_value(ok);
  if (!ok) {
    if (m->d) {
      doc_teardown(*m->d);
      doc_close_file(*m->d);
      delete m->d;
      m->d = nullptr;
    }
    if (m->s && m->s->engine) close_stage(*m->s);
    delete m->s;
    m->s = nullptr;
  }
  return ok;
}

bool wait_for_render_wake(Motolii* m, std::deque<std::function<void()>>& todo,
                          uint64_t& beat) {
  m->render_thread.status = "waiting for a change or a beat";
  breadcrumb("waiting");
  std::unique_lock<std::mutex> hold(m->render_thread.asked_lock);
  const bool running =
      m->live && (m->playback.playing || m->render_thread.changed);
  const bool pending = m->live && !live_idle(m->live);
  const bool canDraw = !m->live || m->live->flightCount < Live::N - 1;
  // Running with a free slot: wake directly on call/beat (or publish completed
  // fences within 1 ms). Pipeline full or final idle frame: 500 us poll.
  if (running && canDraw) {
    const auto wake = [m] {
      return !m->render_thread.asked.empty() || m->render_thread.closing ||
             m->display.beats != m->display.drew_at;
    };
    if (pending)
      m->render_thread.asked_now.wait_for(hold, std::chrono::milliseconds(1),
                                          wake);
    else
      m->render_thread.asked_now.wait(hold, wake);
  } else if (pending) {
    m->render_thread.asked_now.wait_for(
        hold, std::chrono::microseconds(500), [m] {
          return !m->render_thread.asked.empty() || m->render_thread.closing;
        });
  } else if (!m->render_thread.ahead) {
    m->render_thread.asked_now.wait_for(
        hold, std::chrono::milliseconds(500), [m] {
          return !m->render_thread.asked.empty() || m->render_thread.closing ||
                 (m->live &&
                  (m->playback.playing || m->render_thread.changed));
        });
  }
  if (m->render_thread.closing) return false;
  todo.swap(m->render_thread.asked);
  beat = m->display.beats;
  return true;
}

bool drain_render_commands(Motolii* m,
                           std::deque<std::function<void()>>& todo) {
  // Check for changed shader/script files; during playback, only on notification.
  if (todo.empty() && m->live &&
      ((!m->playback.playing && !m->render_thread.changed) ||
       m->render_thread.files_seen != files_changed())) {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    m->render_thread.files_seen = files_changed();
    if (doc_files_moved(*m->d))
      doc_match(*m->d), m->render_thread.changed = true;
  }
  m->render_thread.status = "doing the changes asked";
  breadcrumb("changes");
  bool hadDocWrite = false;
  {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    const long rows = sqlite3_total_changes(m->d->file);
    for (auto& does : todo) does();
    if (doc_carry_defer_take() && !m->live)
      doc_evaluate(*m->d, m->playback.now);
    if (doc_own_easings(), doc_own_easings_made() != m->snapshots.easings)
      m->snapshots.easings = doc_own_easings_made(), snapshot_update(m);
    else if (sqlite3_total_changes(m->d->file) != m->snapshots.rows ||
             (!m->d->act.depth && (!m->d->changes.changed.empty() ||
                                   m->d->changes.layers_changed)))
      snapshot_update(m);
    if (sqlite3_total_changes(m->d->file) != rows) {
      hadDocWrite = true;
      m->revision.fetch_add(1, std::memory_order_release);
    }
  }
  if (mosh_done.exchange(false)) {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    doc_match(*m->d);
    m->render_thread.changed = true;
  }
  m->render_thread.status = "telling the window";
  breadcrumb("notify");
  snapshot_notify(m);
  if (!m->playback.playing && m->s) heard_pause(*m->s, m->playback.heard);
  return hadDocWrite;
}

bool present_completed_frames(Motolii* m) {
  const auto finished = [m] {
    return m->live ? m->live->frames.load() +
                         (m->live->desk ? m->live->desk->frames.load() : 0)
                   : 0ull;
  };
  const auto had = finished();
  const bool ready = !m->live || live_ready(*m->s, m->live);
  // Release standby previous desk buffer cleanly outside live_lock once ready.
  if (m->live && m->live->desk && m->live->desk->front.load() >= 0 &&
      m->live->deskPrev) {
    Live* retiredDesk = nullptr;
    {
      std::lock_guard<std::mutex> hold(m->live_lock);
      if (m->live->desk && m->live->desk->front.load() >= 0) {
        retiredDesk = m->live->deskPrev;
        m->live->deskPrev = nullptr;
      }
    }
    if (retiredDesk) live_close(*m->s, retiredDesk);
  }
  // Publish deferred Stage overlay bounds in lockstep with GPU completion.
  if (m->live) snapshot_commit_through(m, m->live->completedSyncSeq);
  if (finished() != had) {
    snapshot_notify(m);
    void (*listener)(void*) = nullptr;
    void* with = nullptr;
    {
      std::lock_guard<std::mutex> hold(m->window.shown_lock);
      listener = m->window.shown;
      with = m->window.shown_with;
    }
    if (listener) listener(with);
  }
  return ready;
}

void run_idle_cache_step(Motolii* m, bool todoEmpty,
                         std::chrono::steady_clock::time_point t) {
  m->render_thread.ahead = false;
  if (!m->live || !live_idle(m->live) || !todoEmpty || m->playback.playing ||
      m->render_thread.changed ||
      t - m->render_thread.stirred <= std::chrono::milliseconds(300))
    return;
  int cacheRateInt = 0;
  {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    doc_settle(*m->d);
    if (t - m->render_thread.stirred > std::chrono::milliseconds(1500) &&
        !std::getenv("MOTOLII_KEEP_NONE")) {
      const double cacheRate =
          std::max(1.0, doc_number(*m->d, 0, "frame_rate", 0, (double)RATE));
      cacheRateInt = (int)std::lround(cacheRate);
      stage_cache_fresh(m->playback.cache, *m->d, *m->s, m->revision.load(),
                        cacheRateInt);
    }
  }
  // Yield immediately if new UI input arrived; run readback outside m->d->lock.
  if (cacheRateInt <= 0) return;
  bool inputQueued = false;
  {
    std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
    inputQueued = !m->render_thread.asked.empty();
  }
  if (!inputQueued && !m->playback.playing.load(std::memory_order_acquire)) {
    m->render_thread.ahead = stage_cache_one(
        m->playback.cache, *m->d, *m->s, cacheRateInt, m->resolution.budget);
  }
}

void advance_playback_clock(Motolii* m, std::chrono::steady_clock::time_point t,
                            std::chrono::steady_clock::time_point last,
                            double playRate) {
  if (!m->playback.playing) return;
  std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
  const bool looping = m->playback.loop.load(std::memory_order_acquire);
  double from = 0.0, to = 0.0;
  if (looping) doc_work(*m->d, &from, &to);
  if (m->playback.fresh) {
    // Never add stale idle wall time on the first frame after play starts.
    m->playback.fresh = false;
    const double now = m->playback.now;
    if (looping && (now >= to - 1e-4 || now < from)) m->playback.now = from;
    return;
  }
  const double dt = std::clamp(
      std::chrono::duration<double>(t - last).count(), 0.0, 0.25);
  const double on = std::min(1e6, m->playback.now + dt * playRate);
  if (!looping) {
    m->playback.now = on;
  } else if (on >= to || on < from) {
    const double span = to - from;
    m->playback.now =
        span > 1e-6 && on >= to ? from + std::fmod(on - from, span) : from;
  } else {
    m->playback.now = on;
  }
}

bool evaluate_frame_scene(Motolii* m, uint64_t frameSyncSeq, double playRate,
                          uint64_t& bent_seen) {
  // Keep live preview non-blocking even while paused/scrubbing.
  m->s->by_clock = true;
  std::vector<std::function<void()>> videos;
  std::map<const void*, Stage::Sound> sounds;
  bool behind = false;
  {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    m->render_thread.evaluating = true;
    m->d->solver.live = true;
    m->d->solver.slice = std::chrono::steady_clock::now();
    struct LaterGuard {
      Stage* s;
      ~LaterGuard() {
        if (s) s->later = nullptr;
      }
    } laterGuard{m->s};
    m->s->later = &videos;
    time_is(*m->s, m->playback.now);
    m->s->later = nullptr;
    m->playback.cache.dirty_scene = false;
    snapshot_time(m, frameSyncSeq);
    bent_seen = m->s->bent
                    ? m->s->bent->changes.load(std::memory_order_acquire)
                    : 0;
    m->render_thread.evaluating = false;
    behind = std::exchange(m->d->solver.behind, false);
    if (m->playback.playing) sounds = heard_told(*m->s, m->playback.now);
  }
  if (!frameSyncSeq) snapshot_notify(m);
  const long late_before = video_late.load(std::memory_order_relaxed);
  m->render_thread.status = "putting the films at the moment";
  breadcrumb("films");
  for (const auto& now : videos) now();
  const bool again =
      (!m->playback.playing &&
       video_late.load(std::memory_order_relaxed) != late_before) ||
      behind;
  if (m->playback.playing) {
    m->render_thread.status = "putting the sounds at the moment";
    breadcrumb("sounds");
    heard(sounds, m->playback.heard, m->playback.now, true, playRate);
  } else if (m->s) {
    heard_pause(*m->s, m->playback.heard);
  }
  return again;
}

void sync_playback_cache_state(Motolii* m, double& cacheRate,
                               int& cacheWorkStart, int& cacheWorkEnd) {
  cacheRate = (double)RATE;
  cacheWorkStart = 0;
  cacheWorkEnd = -1;
  if (m->playback.playing) {
    std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
    cacheRate =
        std::max(1.0, doc_number(*m->d, 0, "frame_rate", 0, (double)RATE));
    const int rateInt = (int)std::lround(cacheRate);
    double wFrom = 0.0, wTo = 0.0;
    doc_work(*m->d, &wFrom, &wTo);
    cacheWorkStart = std::max(0, (int)std::floor(wFrom * rateInt));
    cacheWorkEnd = (int)std::ceil(wTo * rateInt);
    stage_cache_fresh(m->playback.cache, *m->d, *m->s, m->revision.load(),
                      rateInt);
    return;
  }
  // Defer full SQLite hash + directory scan while editing/scrubbing.
  auto& k = m->playback.cache;
  if (!k.state.empty() &&
      (k.revision != m->revision.load() || k.seen != files_changed() ||
       k.w != m->s->w || k.h != m->s->h)) {
    k.state.clear();
    k.ram.clear();
    k.ramBytes = 0;
    k.shown_at = -1;
    k.needed = false;
    k.heavy_streak = 0;
    k.light_probes = 0;
    {
      std::lock_guard<std::mutex> hold(k.runsLock);
      k.runs.clear();
    }
    k.told.fetch_add(1, std::memory_order_release);
  }
}

void submit_frame_and_measure(Motolii* m, uint64_t frameSyncSeq,
                              double cacheRate, int cacheWorkStart,
                              int cacheWorkEnd,
                              std::chrono::steady_clock::time_point round_at) {
  m->render_thread.status = "drawing";
  breadcrumb("draw");
  sync_desk_marks(m);
  const uint64_t submitsBefore = m->live ? m->live->submitCount : 0;
  bool usedCache = false;
  if (m->playback.playing && !m->d->working_camera.asked &&
      m->d->isolated_group <= 0 && !m->window.second &&
      !m->s->transparentStage && !m->d->held.active() &&
      m->d->act.depth == 0) {
    const bool loopOn = m->playback.loop.load(std::memory_order_acquire);
    usedCache = stage_cache_show(
        m->playback.cache, *m->s, m->live, m->playback.now,
        (int)std::lround(cacheRate), loopOn ? cacheWorkStart : 0,
        loopOn ? cacheWorkEnd : -1, loopOn);
  }
  if (!usedCache) {
    if (m->playback.cache.dirty_scene) {
      std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
      time_is(*m->s, m->playback.now);
      m->playback.cache.dirty_scene = false;
    }
    live_camera(m);
  }
  if (frameSyncSeq && m->live) {
    if (m->live->submitCount != submitsBefore)
      live_tag_latest(m->live, frameSyncSeq);
    else
      snapshot_commit_through(m, frameSyncSeq), snapshot_notify(m);
  }
  const auto rendered = std::chrono::steady_clock::now();
  if (const double ms = stage_renderer_last_gpu_ms(*m->s, 8); ms > 0.0) {
    m->resolution.gpu_ms = ms;
    m->resolution.gpu_most = std::max(m->resolution.gpu_most, ms);
  }
  if (++m->resolution.judged % 30 == 0) stage_scale(m);
  m->resolution.frame_ms =
      1e3 * std::chrono::duration<double>(rendered - round_at).count();
  if (m->playback.playing && !usedCache &&
      (m->resolution.frame_ms > m->resolution.budget ||
       m->resolution.gpu_ms > m->resolution.budget)) {
    if (++m->playback.cache.heavy_streak >= 2)
      stage_cache_mark_needed(m->playback.cache);
  }
}

void shutdown_render_session(Motolii* m) {
  for (auto& [who, h] : m->playback.heard) heard_off(h);
  if (m->display.beat) m->display.beat->stop();
  for (auto& job : m->playback.cache.prefetch) {
    if (job.fut.valid()) delete job.fut.get();
  }
  m->playback.cache.prefetch.clear();
  if (m->d) {
    // Drain synchronous tasks queued right before closing so future::get() never deadlocks.
    std::deque<std::function<void()>> pending;
    {
      std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
      pending.swap(m->render_thread.asked);
    }
    if (!pending.empty()) {
      std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
      for (auto& does : pending) does();
    }
  }
  // Release every Live, StageCache, Doc layer/effect, and interop resource
  // while Filament Engine is still alive so zero MaterialInstances remain.
  if (m->s && m->s->engine) {
    stage_flush_and_wait(*m->s);
    {
      std::lock_guard<std::mutex> hold(m->window.shown_lock);
      m->window.shown = nullptr;
      m->window.shown_with = nullptr;
    }
    Live* live = nullptr;
    Live* desk = nullptr;
    Live* deskPrev = nullptr;
    {
      std::lock_guard<std::mutex> hold(m->live_lock);
      live = m->live;
      m->live = nullptr;
      if (live) {
        desk = live->desk;
        deskPrev = live->deskPrev;
        live->desk = nullptr;
        live->deskPrev = nullptr;
      }
    }
    if (deskPrev) live_close(*m->s, deskPrev);
    if (desk) live_close(*m->s, desk);
    if (live) live_close(*m->s, live);
    stage_destroy_rt(*m->s, m->playback.cache.target);
    stage_destroy_texture(*m->s, m->playback.cache.into);
    if (m->d) doc_teardown(*m->d);
    if (m->s->fxCacheDrop) {
      m->s->fxCacheDrop(*m->s);
      m->s->fxCacheDrop = nullptr;
      m->s->fxCache = nullptr;
    }
    if (m->s->edgeDrop) m->s->edgeDrop(*m->s), m->s->edgeDrop = nullptr;
    points_programs_drop(m->s->engine);
    stage_flush_and_wait(*m->s);
    release_wgpu_texture(m->s->dawn.get(), m->playback.cache.intoWgpu);
    release_wgpu_texture(m->s->dawn.get(), m->playback.cache.shown);
  }
  if (m->d) doc_close_file(*m->d);
  delete m->d;
  m->d = nullptr;
  if (m->s && m->s->engine) close_stage(*m->s);
  delete m->s;
  m->s = nullptr;
}

}  // namespace

void render_thread_run(Motolii* m, std::string document, int wide, int high,
                       std::promise<bool>* opened) {
  // Run at user-interactive priority so macOS schedules on performance cores.
#ifdef __APPLE__
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
  motolii_css_set_error_reporter(motolii_report_runtime_error);
  uint64_t seen_runtime_errors = runtime_error_count();
  if (!open_render_session(m, document, wide, high, seen_runtime_errors,
                           opened))
    return;

  auto last = std::chrono::steady_clock::now();
  uint64_t bent_seen = 0;
  // Drive live preview at native display VSync (0 = uncapped).
  m->display.beat.reset(thermion::FrameScheduler::create(0));
  m->display.beat->setTargetFps(0);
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
      uint64_t beat = 0;
      if (!wait_for_render_wake(m, todo, beat)) break;
      const auto round_at = std::chrono::steady_clock::now();
      const bool hadDocWrite = drain_render_commands(m, todo);
      const bool ready = present_completed_frames(m);
      m->render_thread.status = "keeping pictures ahead";
      breadcrumb("cache");
      const auto t = std::chrono::steady_clock::now();
      if (hadDocWrite || m->playback.playing || m->render_thread.changed)
        m->render_thread.stirred = t;
      run_idle_cache_step(m, todo.empty(), t);
      surface_runtime_errors(m, seen_runtime_errors, true);
      if (m->live && !m->playback.playing && m->resolution.scale != 1.0 &&
          !std::getenv("MOTOLII_SCALE"))
        stage_scale(m), m->render_thread.changed = true;
      if (!m->live || beat == m->display.drew_at ||
          !(m->playback.playing || m->render_thread.changed) || !ready) {
        last = m->playback.playing || !ready ? last : t;
        continue;
      }
      const double playRate = std::clamp(
          m->playback.rate.load(std::memory_order_acquire), 0.1, 4.0);
      advance_playback_clock(m, t, last, playRate);
      last = t;
      {
        std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
        m->display.drew_at = beat;
      }
      const uint64_t frameSyncSeq = m->live ? ++m->snapshots.nextSyncSeq : 0;
      const bool again =
          evaluate_frame_scene(m, frameSyncSeq, playRate, bent_seen);
      double cacheRate = (double)RATE;
      int cacheWorkStart = 0, cacheWorkEnd = -1;
      sync_playback_cache_state(m, cacheRate, cacheWorkStart, cacheWorkEnd);
      submit_frame_and_measure(m, frameSyncSeq, cacheRate, cacheWorkStart,
                               cacheWorkEnd, round_at);
      surface_runtime_errors(m, seen_runtime_errors, true);
      m->render_thread.changed =
          again || (m->s->bent &&
                    m->s->bent->changes.load(std::memory_order_acquire) !=
                        bent_seen);
    } catch (const std::exception& e) {
      std::fprintf(stderr, "motolii: the hand's round threw while %s: %s\n",
                   m->render_thread.status.load(), e.what());
      if (m->d) {
        std::lock_guard<std::recursive_timed_mutex> hold(m->d->lock);
        m->error = std::string("the hand's round threw: ") + e.what();
      }
      m->render_thread.evaluating = false;
      m->render_thread.changed = false;
      m->playback.playing = false;
    } catch (...) {
      std::fprintf(stderr,
                   "motolii: the hand's round threw (unknown) while %s\n",
                   m->render_thread.status.load());
      if (m->d) {
        std::lock_guard<std::recursive_timed_mutex> hold(m->d->lock);
        m->error = "the hand's round threw (unknown)";
      }
      m->render_thread.evaluating = false;
      m->render_thread.changed = false;
      m->playback.playing = false;
    }
  }
  shutdown_render_session(m);
}

}  // namespace motolii
