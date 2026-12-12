#include "entry/window.h"

#include <sqlite3.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <future>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "base/posix.h"
#include "base/search_path.h"
#include "document/card_table.h"
#include "document/document.h"
#include "entry/motolii.h"
#include "entry/crash_report.h"
#include "entry/motolii_handle.h"
#include "entry/on_render_thread.h"
#include "entry/register_fx_runtimes.h"
#include "entry/render_thread.h"
#include "entry/render_thread_loop.h"
#include "entry/snapshot.h"
#include "rendering/FrameScheduler.hpp"
#include "shelf/shelf_folders.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

using namespace motolii;

// Changes the working directory to folder.
void motolii_home(const char* folder) {
  if (!folder || chdir(folder))
    std::printf("motolii_home: %s is not a folder\n", folder ? folder : "(null)");
}
// Opens the document on a new render thread and returns the engine, or nullptr
// if it could not be opened. wide and high are the frame size for a new
// document. A document that stores its own size keeps it.
Motolii* motolii_open(const char* document, int wide, int high) {
  if (!document || !*document) return nullptr;
  try {
    install_crash_handlers();
    register_builtin_fx_runtimes();
    // The engine uses Filament's WebGPU backend, wherever it is opened from.
    setenv("BACKEND", "webgpu", 0);
    // The ffmpeg this build made (deps/ffmpeg.sh: LGPL only) is found before any
    // other. Started from Finder, PATH is /usr/bin:/bin, and the shell that popen
    // and system start would find none: Homebrew's folders are added last.
    std::error_code ec;
    if (const auto lgpl = doc_engine("third_party/ffmpeg_lgpl/bin");
        (std::filesystem::exists(lgpl / "ffmpeg", ec) ||
         std::filesystem::exists(lgpl / "ffmpeg.exe", ec)))
      add_first_to_path(lgpl.generic_string());
    add_to_path();
    // A document being opened reads the folders as they are now. They are read
    // once as a window opens (docs/app/BRIDGE.md, rule 8).
    ++files_changed();
    Motolii* m = new Motolii;
    std::promise<bool> opened;
    auto ok = opened.get_future();
    m->render_thread.thread = std::thread(
        render_thread_run, m, std::string(document), wide, high, &opened);
    if (ok.get()) return m;
    m->render_thread.thread.join();
    delete m;
    return nullptr;
  } catch (...) {
    return nullptr;
  }
}
// Stops the render thread and closes the document.
void motolii_close(Motolii* m) {
  if (!m) return;
  // Abort any running export before joining the render thread.
  motolii_export_cancel(m);
  {
    std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
    m->render_thread.closing = true;
  }
  m->render_thread.asked_now.notify_one();
  if (m->render_thread.thread.joinable()) m->render_thread.thread.join();
  delete m;
}
void motolii_free(void* p) { std::free(p); }

namespace motolii {

std::string& said_word() {
  static thread_local std::string w;
  return w;
}

}  // namespace motolii

// Returns the error text of the calling thread's last call, or the current
// error text if that call left none.
const char* motolii_error(Motolii* m) {
  if (!why_asked.empty()) return why_asked.c_str();
  if (!m || !m->d) return "";
  std::lock_guard<std::recursive_timed_mutex> hold(m->d->lock);
  said_word() = motolii_why(m);
  return said_word().c_str();
}

namespace motolii {

const char* motolii_why(Motolii* m) {
  if (!m) return "";
  if (!m->error.empty()) return m->error.c_str();
  return m->d ? m->d->error.c_str() : "";
}
int checked(Motolii* m, bool ok, const char* otherwise) {
  if (!ok && otherwise) m->error = otherwise;
  return ok ? 1 : 0;
}
Doc& doc(Motolii* m) {
  m->error.clear();
  m->d->error.clear();
  return *m->d;
}
int changes(Motolii* m, int done) {
  if (!done && m->d->act.depth) m->d->act.ok = false;
  return done;
}

// The front frame of `l` as motolii_front returns it (motolii.h).
void* front_of(Live* l) {
  void* front = live_front(l);
#ifdef _WIN32
  if (!front) return nullptr;
  auto* frame =
      static_cast<MotoliiSharedFrame*>(std::malloc(sizeof(MotoliiSharedFrame)));
  *frame = {front, l->w, l->h};
  return frame;
#else
  return front;
#endif
}

int live_is(Motolii* m) {
  if (m->live) return 1;
  Live* opened = live_open(*m->s);
  if (!opened) return 0;
  std::lock_guard<std::mutex> hold(m->live_lock);
  m->live = opened;
  return 1;
}

}  // namespace motolii

// Returns the last finished frame of the stage, or nullptr.
void* motolii_front(Motolii* m) {
  if (!m) return nullptr;
  std::lock_guard<std::mutex> hold(m->live_lock);
  return m->live ? front_of(m->live) : nullptr;
}
// Returns how many frames of the stage have been finished. Callable from any
// thread.
unsigned long long motolii_frames(Motolii* m) {
  if (!m) return 0;
  std::lock_guard<std::mutex> hold(m->live_lock);
  return m->live ? m->live->frames.load() : 0;
}
// Sets the listener called, with the argument with, whenever a frame is
// finished.
void motolii_finished(Motolii* m, void (*listener)(void*), void* with) {
  if (!m) return;
  std::lock_guard<std::mutex> hold(m->window.shown_lock);
  m->window.shown = listener;
  m->window.shown_with = with;
}
// Returns text describing the runs of frames cached on disk.
const char* motolii_cache(Motolii* m) {
  // Each caller gets its own copy, because the render thread may change the
  // runs meanwhile.
  static thread_local std::string runs;
  if (!m) return (runs = "").c_str();
  std::lock_guard<std::mutex> hold(m->playback.cache.runsLock);
  return (runs = m->playback.cache.runs).c_str();
}

namespace motolii {

int pick_is(Motolii* m, int layer, int hover) {
  const bool pickChanged = m->window.pick != layer;
  const bool hoverChanged = m->window.hover != hover;
  if (!pickChanged && !hoverChanged) return 1;
  m->window.pick = layer, m->window.hover = hover;
  // Selection/hover chrome is drawn directly into the GPU desk texture by
  // Skia Graphite (desk_marks), so trigger a lightweight frame refresh.
  if (m->s && m->s->desk.w > 0) m->render_thread.changed = true;
  if (pickChanged && m->d) snapshot_time(m);
  return 1;
}
int desk_is(Motolii* m, int w, int h, double x, double y, double scale,
            double point) {
  if (!m->live) return 0;
  Stage& s = *m->s;
  if (w < 16 || h < 16 || scale <= 0.0)
    return s.desk.w = 0, m->render_thread.changed = true, 0;
  // Make the output again at its new size without blanking the live texture:
  // allocate the replacement first and keep the last completed buffer in
  // `deskPrev` until the new `desk` finishes its first frame (`front >= 0`).
  if (!m->live->desk || s.desk.w != (uint32_t)w || s.desk.h != (uint32_t)h) {
    Live* opened = live_open(s, (uint32_t)w, (uint32_t)h);
    if (!opened) return 0;
    Live* dropNow = nullptr;
    {
      std::lock_guard<std::mutex> hold(m->live_lock);
      Live* prev = m->live->desk;
      const uint64_t prevFrames =
          prev ? prev->frames.load()
               : (m->live->deskPrev ? m->live->deskPrev->frames.load() : 0ull);
      // Keep `frames` monotonic across resizes so Flutter's LiveTexture.check()
      // never fires a spurious frame notification while `opened->front == -1`.
      opened->frames.store(prevFrames);
      for (auto& f : m->live->flight) f.deskSlot = -1;
      if (prev && prev->front.load() >= 0) {
        dropNow = m->live->deskPrev;
        m->live->deskPrev = prev;
      } else {
        dropNow = prev;
      }
      m->live->desk = opened;
    }
    if (dropNow) live_close(s, dropNow);
  }
  if (!m->live->desk) {
    s.desk.w = 0, s.desk.h = 0;
    return 0;
  }
  s.desk.w = (uint32_t)w, s.desk.h = (uint32_t)h, s.desk.x = x, s.desk.y = y,
  s.desk.scale = scale, s.desk.point = std::clamp(point, 1.0, 4.0);
  m->render_thread.changed = true;
  return 1;
}
int view_camera_is(Motolii* m, const char* word) {
  Doc& d = doc(m);
  double fx = 0.0, fy = 0.0, fz = 0.0;
  const int n = std::sscanf(word, "%lf %lf %lf %lf %lf %lf",
                            &d.working_camera.position[0],
                            &d.working_camera.position[1],
                            &d.working_camera.position[2], &fx, &fy, &fz);
  d.working_camera.asked = (n >= 3);
  if (n >= 6) {
    d.working_camera.focus[0] = fx;
    d.working_camera.focus[1] = fy;
    d.working_camera.focus[2] = fz;
  } else {
    d.working_camera.focus[0] = 0.0;
    d.working_camera.focus[1] = 0.0;
    d.working_camera.focus[2] = 0.0;
  }
  time_is(*m->s, m->playback.now);
  snapshot_time(m);
  m->render_thread.changed = true;
  return 1;
}

}  // namespace motolii

// Returns the last finished frame of the preview, or nullptr.
void* motolii_desk_front(Motolii* m) {
  if (!m) return nullptr;
  std::lock_guard<std::mutex> hold(m->live_lock);
  if (!m->live) return nullptr;
  if (m->live->desk) {
    if (void* p = front_of(m->live->desk)) return p;
  }
  if (m->live->deskPrev) {
    if (void* p = front_of(m->live->deskPrev)) return p;
  }
  return nullptr;
}
// Returns how many frames of the preview have been finished.
unsigned long long motolii_desk_frames(Motolii* m) {
  if (!m) return 0;
  std::lock_guard<std::mutex> hold(m->live_lock);
  if (!m->live) return 0;
  if (m->live->desk) return m->live->desk->frames.load();
  if (m->live->deskPrev) return m->live->deskPrev->frames.load();
  return 0;
}
// Sets whether playback loops and returns the new state. A negative on only
// asks. The answer is given at once and not queued behind the render thread's
// frame.
int motolii_loop(Motolii* m, int on) {
  if (!m) return 0;
  if (on < 0) return (int)m->playback.loop.load();
  // Takes effect at once. The render thread reads it as it goes round.
  m->playback.loop = on != 0;
  return on != 0;
}
// Returns the names of the layer properties that decide which cards the
// inspector shows. The cards belong to the engine, not the document, so nothing
// waits on the render thread.
const char* motolii_shaping(Motolii*) {
  // name is included because the inspector shows it; signals and group
  // properties change dynamic modulator params and Group timeline rows.
  std::string all =
      "kind script shape file split name signals group_apply group_links";
  for (const DocCard& c : doc_cards)
    if (c.when && !doc_among(all, c.when)) all += std::string(" ") + c.when;
  return (said_word() = all).c_str();
}
// Starts or stops playback. Stop clears playback.playing immediately so cache
// or render passes never advance another frame before the queue drains.
int motolii_play(Motolii* m, int playing) {
  if (!m) return 0;
  const uint64_t seq =
      m->playback.playSeq.fetch_add(1, std::memory_order_acq_rel) + 1;
  if (playing == 0) {
    m->playback.playing.store(false, std::memory_order_release);
  }
  return posted(m, "play", [m, playing, seq] {
    if (m->playback.playSeq.load(std::memory_order_acquire) != seq) return;
    if (playing != 0 && !m->playback.playing) m->playback.fresh = true;
    m->playback.playing = playing != 0;
  });
}
// Sets or queries the preview playback rate multiplier immediately.
double motolii_play_rate(Motolii* m, double rate) {
  if (!m) return 1.0;
  if (!(rate > 0.0) || !std::isfinite(rate))
    return m->playback.rate.load(std::memory_order_acquire);
  const double clamped = std::clamp(rate, 0.1, 4.0);
  m->playback.rate.store(clamped, std::memory_order_release);
  return clamped;
}
// Returns the current time in seconds.
double motolii_now(Motolii* m) { return m ? m->playback.now.load() : 0.0; }
