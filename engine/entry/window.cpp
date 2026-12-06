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
#include "community/css/sys_load.h"
#include "document/card_table.h"
#include "document/document.h"
#include "entry/motolii.h"
#include "entry/crash_report.h"
#include "entry/motolii_handle.h"
#include "entry/on_render_thread.h"
#include "entry/render_thread.h"
#include "entry/render_thread_loop.h"
#include "entry/snapshot.h"
#include "rendering/FrameScheduler.hpp"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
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
  // Selection/hover chrome is drawn by Flutter's ViewPainter, so changing pick
  // or hover never forces a full GPU scene redraw or resets idle cache timers.
  if (pickChanged && m->d) snapshot_time(m);
  return 1;
}
int desk_is(Motolii* m, int w, int h, double x, double y, double scale,
            double point) {
  if (!m->live) return 0;
  Stage& s = *m->s;
  if (w < 16 || h < 16 || scale <= 0.0)
    return s.desk.w = 0, m->render_thread.changed = true, 0;
  // Make the output again at its new size.
  if (!m->live->desk || s.desk.w != (uint32_t)w || s.desk.h != (uint32_t)h) {
    Live* was = nullptr;
    {
      std::lock_guard<std::mutex> hold(m->live_lock);
      was = m->live->desk;
      m->live->desk = nullptr;
      for (auto& f : m->live->flight) f.deskSlot = -1;
    }
    live_close(s, was);
    Live* opened = live_open(s, (uint32_t)w, (uint32_t)h);
    std::lock_guard<std::mutex> hold(m->live_lock);
    m->live->desk = opened;
  }
  if (!m->live->desk) {
    s.desk.w = 0, s.desk.h = 0;
    return 0;
  }
  s.desk.w = (uint32_t)w, s.desk.h = (uint32_t)h, s.desk.x = x, s.desk.y = y,
  s.desk.scale = scale, s.desk.point = point;
  m->render_thread.changed = true;
  return 1;
}
int view_camera_is(Motolii* m, const char* word) {
  Doc& d = doc(m);
  d.working_camera.asked =
      std::sscanf(word, "%lf %lf %lf", &d.working_camera.position[0],
                  &d.working_camera.position[1],
                  &d.working_camera.position[2]) == 3;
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
  return m->live && m->live->desk ? front_of(m->live->desk) : nullptr;
}
// Returns how many frames of the preview have been finished.
unsigned long long motolii_desk_frames(Motolii* m) {
  if (!m) return 0;
  std::lock_guard<std::mutex> hold(m->live_lock);
  return m->live && m->live->desk ? m->live->desk->frames.load() : 0;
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
// waits on the render thread, as in motolii_easing_numbers. The window asks
// this when it opens, and waiting for the render thread once cost 22 ms.
const char* motolii_shaping(Motolii*) {
  // name is included because the inspector shows it.
  std::string all = "kind script shape file split name";
  for (const DocCard& c : doc_cards)
    if (c.when && !doc_among(all, c.when)) all += std::string(" ") + c.when;
  return (said_word() = all).c_str();
}
// Returns a one-line text report of where the engine spent its time. It covers
// changes, reads, evaluations and draws, beat statistics, the parts of the
// render thread's loop, waits for the document, the calls made from the
// window's thread, and the 20 most expensive calls. It also resets the longest
// time of each part of the loop.
const char* motolii_spent(Motolii* m) {
  if (!m) return "";
  said_word() = asked(
      m,
      [=] {
        double liveWaitedMs = 0.0;
        {
          std::lock_guard<std::mutex> hold(m->live_lock);
          if (m->live) liveWaitedMs = 1e3 * m->live->waited;
        }
        char line[400];
        std::snprintf(
            line, sizeof line,
            "changes %ld %.0f ms, reads %ld %.0f ms, moments %ld %.0f "
            "ms, draws %ld %.0f ms (waiting for the GPU %.0f ms); beats "
            "drawn on %ld, the GPU not done at %ld, nothing new at %ld, "
            "two changes in one %ld, unseen %ld; films put %.0f ms (most "
            "%.1f); films' frames kept %ld, from disk %ld, drawn %ld",
            m->timing.many[0], 1e3 * m->timing.spent[0], m->timing.many[1],
            1e3 * m->timing.spent[1], m->timing.many[2],
            1e3 * m->timing.spent[2], m->timing.many[3],
            1e3 * m->timing.spent[3], liveWaitedMs, m->timing.beats_rendered,
            m->timing.beats_gpu_busy, m->timing.beats_still,
            m->timing.beats_two, m->timing.beats_unseen, m->timing.videos_ms,
            m->timing.videos_most, films_cached.load(), films_disk.load(),
            films_rendered.load());
        std::vector<std::pair<double, std::string>> calls;
        for (const auto& [name, cost] : m->timing.by_call) {
          char one[160];
          std::snprintf(one, sizeof one, "%s %ld %.0f ms (slowest %.1f)",
                        name.c_str(), cost.first, 1e3 * cost.second,
                        1e3 * m->timing.worst[name]);
          calls.push_back({cost.second, one});
        }
        std::sort(calls.rbegin(), calls.rend());
        std::string report = line;
        if (m->timing.rounds_threw)
          report += "; the hand's round threw " +
                    std::to_string(m->timing.rounds_threw) + " times";
        {
          char parts[300];
          std::snprintf(
              parts, sizeof parts,
              "; the hand's round: files %.0f ms (most %.1f), changes %.0f "
              "(%.1f) "
              "of which done %.0f (%.1f), telling %.0f (%.1f), GPU asked %.0f "
              "(%.1f), ahead %.0f (%.1f), moment and draw %.0f (%.1f)",
              m->timing.part_ms[0], m->timing.part_most[0],
              m->timing.part_ms[1], m->timing.part_most[1],
              m->timing.part_ms[6], m->timing.part_most[6],
              m->timing.part_ms[2], m->timing.part_most[2],
              m->timing.part_ms[3], m->timing.part_most[3],
              m->timing.part_ms[4], m->timing.part_most[4],
              m->timing.part_ms[5], m->timing.part_most[5]);
          report += parts;
          for (double& x : m->timing.part_most) x = 0;
        }
        char waits[260];
        std::snprintf(waits, sizeof waits,
                      "; reads waited for the document %.0f ms, the longest "
                      "%.1f "
                      "ms, %ld over 2 ms; the GPU took %.1f ms a picture, at "
                      "most "
                      "%.1f, of %.0f it may",
                      1e3 * m->timing.read_waited,
                      1e3 * m->timing.read_waited_most, m->timing.read_waits,
                      m->resolution.gpu_ms, m->resolution.gpu_most,
                      m->resolution.budget);
        report += waits;
        // What the window's own thread asked, with the most waited on first.
        {
          std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
          std::vector<std::pair<std::string, std::array<double, 4>>> all(
              m->timing.window.begin(), m->timing.window.end());
          std::sort(all.begin(), all.end(), [](const auto& a, const auto& b) {
            return a.second[1] + a.second[3] > b.second[1] + b.second[3];
          });
          report += "; FROM THE WINDOW";
          for (const auto& [name, w] : all) {
            char one[200];
            std::snprintf(
                one, sizeof one,
                "; %s %.0f calls, waited %.1f ms (most %.2f), took %.1f ms",
                name.c_str(), w[0], 1e3 * w[1], 1e3 * w[2], 1e3 * w[3]);
            report += one;
          }
          for (const auto& [name, r] : m->timing.rounds)
            if (r.second) {
              char one[160];
              std::snprintf(
                  one, sizeof one,
                  "; %s waited for the hand up to %.1f ms, %ld over 4 ms",
                  name.c_str(), 1e3 * r.first, r.second);
              report += one;
            }
        }
        // The most expensive calls.
        for (size_t i = 0; i < calls.size() && i < 20; ++i)
          report += "; " + calls[i].second;
        return report;
      },
      false, "motolii_spent");
  return said_word().c_str();
}
// Starts or stops playback. The call is queued and does not wait.
int motolii_play(Motolii* m, int playing) {
  if (!m) return 0;
  return posted(m, "play", [m, playing] {
    if (playing != 0 && !m->playback.playing) m->playback.fresh = true;
    m->playback.playing = playing != 0;
  });
}
// Returns the current time in seconds.
double motolii_now(Motolii* m) { return m ? m->playback.now.load() : 0.0; }
void motolii_sys_load(double* cpu_pct, double* peak_core_pct, double* ram_pct) {
  motolii_sys_load_raw(cpu_pct, peak_core_pct, ram_pct);
}
