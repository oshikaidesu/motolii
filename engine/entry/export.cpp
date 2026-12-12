// Implements export, packing, listing and the snapshot calls of motolii.h.
#include <sqlite3.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <functional>
#include <mutex>
#include <string>

#include "document/document.h"
#include "document/edit/presets.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "entry/calls_time.h"
#include "entry/motolii.h"
#include "entry/motolii_handle.h"
#include "entry/on_render_thread.h"
#include "entry/render_thread.h"
#include "entry/window.h"
#include "media/sound_playback.h"
#include "preview/playback_cache.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

using namespace motolii;

// Writes the work area of the project to a video file: .mp4, .mov (HEVC /
// ProRes 4444 alpha), .webm (VP9 / alpha), .webp, .gif, or .png / .jpg with one
// image per frame. Calls from other threads are answered while it runs, but
// they only read the project. Returns 1 on success, or 0 on failure with the
// reason set as the error.
int motolii_export(Motolii* m, const char* mp4) {
  return on_render_thread(m, [m, mp4] {
    doc(m);
    const bool audioOnly =
        ends(mp4, ".wav") || ends(mp4, ".m4a") || ends(mp4, ".mp3");
    if (!checked(m,
                 audioOnly || ends(mp4, ".mp4") || ends(mp4, ".mov") ||
                     ends(mp4, ".webm") || ends(mp4, ".webp") ||
                     ends(mp4, ".apng") || ends(mp4, ".gif") ||
                     ends(mp4, ".png") || ends(mp4, ".jpg"),
                 "a film is written as an .mp4, .mov, .webm, .webp, .apng, "
                 ".gif, .png, .jpg, .wav, .m4a or .mp3") ||
        !checked(m, placed(mp4), "there is no such folder") ||
        !checked(m, !m->d->video_export.writing, "it is being written already"))
      return 0;
    double from = 0.0, to = 0.0;
    // Only the work area is written.
    doc_work(*m->d, &from, &to);
    const int wantedRate =
        (int)(doc_number(*m->d, 0, "render_rate", 0, 0) > 0
                  ? doc_number(*m->d, 0, "render_rate", 0, 0)
                  : doc_number(*m->d, 0, "frame_rate", 0, 0));
    const double exportRate = wantedRate > 0 ? (double)wantedRate : (double)RATE;
    const int frames = std::max(1, (int)std::lround((to - from) * exportRate));
    m->d->video_export.writing = true;
    m->d->video_export.written_from = from;
    m->d->video_export.written_fraction.store(0.0, std::memory_order_relaxed);
    m->d->video_export.cancelled.store(false, std::memory_order_relaxed);
    // RAII guard ensures video_export state resets even if film() throws.
    struct ExportStateGuard {
      Motolii* m;
      bool* wasCancelled;
      ~ExportStateGuard() {
        *wasCancelled =
            m->d->video_export.cancelled.load(std::memory_order_relaxed);
        m->d->video_export.writing = false;
        m->d->video_export.written_from = 0.0;
        m->d->video_export.written_fraction.store(0.0,
                                                  std::memory_order_relaxed);
        m->d->video_export.cancelled.store(false, std::memory_order_relaxed);
      }
    };
    bool was_cancelled = false;
    bool wrote = false;
    {
      ExportStateGuard stateGuard{m, &was_cancelled};
      // Read render settings and sound descriptors while holding the project lock.
      FilmWay way{(int)doc_number(*m->d, 0, "render_height", 0, 0),
                  wantedRate,
                  doc_number(*m->d, 0, "render_mbps", 0, 0),
                  (int)doc_number(*m->d, 0, "render_blur", 0, 0),
                  doc_number(*m->d, 0, "render_alpha", 0, 0) > 0.5};
      way.hasSounds = true;
      for (const auto& [who, tells] : m->s->sounding)
        way.sounds.push_back(tells());
      // Audio-only export (.wav / .m4a / .mp3) skips the GPU render loop completely.
      if (audioOnly) {
        const double durationSec = std::max(0.01, to - from);
        if (ends(mp4, ".wav")) {
          wrote = audio_render_wav(way.sounds, durationSec, mp4);
        } else {
          const std::string tmpWav =
              (std::filesystem::temp_directory_path() /
               ("motolii_audio_only_" +
                std::to_string(
                    std::chrono::steady_clock::now().time_since_epoch().count()) +
                ".wav"))
                  .generic_string();
          if (audio_render_wav(way.sounds, durationSec, tmpWav)) {
            auto shellQuote = [](const std::string& p) {
              std::string q = "'";
              for (char c : p) q += c == '\'' ? "'\\''" : std::string(1, c);
              return q + "'";
            };
            const std::string codec =
                ends(mp4, ".mp3") ? " -c:a libmp3lame -q:a 2 "
                                  : " -c:a aac -b:a 256k ";
            const std::string cmd = "ffmpeg -loglevel error -y -i " +
                                    shellQuote(tmpWav) + codec +
                                    shellQuote(mp4);
            wrote = std::system(cmd.c_str()) == 0;
          }
          std::error_code ec;
          std::filesystem::remove(tmpWav, ec);
        }
        m->d->video_export.written_fraction.store(1.0,
                                                  std::memory_order_relaxed);
      } else {
        way.render_audio = [](const std::vector<Stage::Sound>& sounds,
                              double dur, const std::string& wav) {
          return audio_render_wav(sounds, dur, wav);
        };
        // Smart-render reuse: when export matches full-res opaque composition
        // cache frames (no motion blur, no alpha, matching frame rate, integer
        // start frame), reuse cached RAM/SSD frames and backfill newly rendered
        // frames back into the cache asynchronously.
        const double compRate =
            std::max(1.0, doc_number(*m->d, 0, "frame_rate", 0, (double)RATE));
        const bool canSmartRender =
            way.blur <= 1 && !way.alpha && !std::getenv("MOTOLII_KEEP_NONE") &&
            std::fabs(exportRate - compRate) < 1e-3 &&
            std::fabs(from * exportRate - std::round(from * exportRate)) < 1e-4;
        if (canSmartRender) {
          const int rateInt = (int)std::lround(compRate);
          const int startFrame = (int)std::lround(from * exportRate);
          stage_cache_fresh(m->playback.cache, *m->d, *m->s, m->revision.load(),
                            rateInt);
          way.readCached = [m, startFrame](int i, std::vector<uint8_t>& out) {
            return stage_cache_read_frame(m->playback.cache, startFrame + i,
                                          out);
          };
          way.storeCached = [m, startFrame](int i,
                                            const std::vector<uint8_t>& pic) {
            stage_cache_store_frame(m->playback.cache, startFrame + i, pic);
          };
          way.tickOnly = [m](double done) {
            m->d->video_export.written_fraction.store(
                done, std::memory_order_relaxed);
            bool closing = false;
            {
              std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
              closing = m->render_thread.closing;
            }
            return closing ||
                   m->d->video_export.cancelled.load(std::memory_order_relaxed);
          };
        }
        // Isolate export from live Stage editor state (desk preview, dynamic
        // resolution, transparent checkerboard, 3D orbital camera, solo group,
        // and real-time clock video stepping) so export matches comp 1:1.
        struct ExportRenderGuard {
          Stage& s;
          Doc& d;
          uint32_t deskW;
          bool byClock;
          bool transparentStage;
          int isolatedGroup;
          bool workCamAsked;
          bool workCamOn;
          filament::View::DynamicResolutionOptions dynRes;
          filament::View::BlendMode blend;
          ~ExportRenderGuard() {
            s.desk.w = deskW;
            s.by_clock = byClock;
            s.transparentStage = transparentStage;
            d.isolated_group = isolatedGroup;
            d.working_camera.asked = workCamAsked;
            d.working_camera.on = workCamOn;
            god_view(s, workCamOn);
            if (s.view) {
              s.view->setDynamicResolutionOptions(dynRes);
              s.view->setBlendMode(blend);
            }
          }
        } renderGuard{
            *m->s,
            *m->d,
            m->s->desk.w,
            m->s->by_clock,
            m->s->transparentStage,
            m->d->isolated_group,
            m->d->working_camera.asked,
            m->d->working_camera.on,
            m->s->view ? m->s->view->getDynamicResolutionOptions()
                       : filament::View::DynamicResolutionOptions{},
            m->s->view ? m->s->view->getBlendMode()
                       : filament::View::BlendMode::OPAQUE,
        };
        m->s->desk.w = 0;
        m->s->by_clock = false;
        m->s->transparentStage = false;
        m->d->isolated_group = 0;
        m->d->working_camera.asked = false;
        m->d->working_camera.on = false;
        god_view(*m->s, false);
        if (m->s->view) {
          filament::View::DynamicResolutionOptions full{};
          full.enabled = false;
          m->s->view->setDynamicResolutionOptions(full);
          m->s->view->setBlendMode(way.alpha
                                       ? filament::View::BlendMode::TRANSLUCENT
                                       : filament::View::BlendMode::OPAQUE);
        }
        // RAII unlock guard guarantees the lock is re-acquired even if film() throws.
        struct UnlockGuard {
          std::recursive_timed_mutex& mtx;
          explicit UnlockGuard(std::recursive_timed_mutex& l) : mtx(l) {
            mtx.unlock();
          }
          ~UnlockGuard() { mtx.lock(); }
        };
        {
          UnlockGuard unlocked(m->d->lock);
          wrote = film(
              *m->s, mp4, frames,
              [m, frames, from, exportRate](double done) {
                // Do not drain render_thread.asked mid-export: queued mutators
                // must wait until export finishes so Stage/Camera stay invariant.
                std::lock_guard<std::recursive_timed_mutex> holding(m->d->lock);
                const double at = done * frames;
                time_is(*m->s, from + (std::fabs(at - std::round(at)) < 1e-6
                                           ? std::round(at)
                                           : at) /
                                          exportRate);
                m->d->video_export.written_fraction.store(
                    done, std::memory_order_relaxed);
                bool closing = false;
                {
                  std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
                  closing = m->render_thread.closing;
                }
                return closing || m->d->video_export.cancelled.load(
                                      std::memory_order_relaxed);
              },
              way);
        }
      }
    }
    const int ok = checked(m, wrote, "the file could not be written");
    // Restore the time the preview was at before the export.
    time_is(*m->s, m->playback.now);
    // Set the message the app reads when the export returns 0, so that it can
    // tell cancellation apart from a real failure.
    if (was_cancelled) m->d->error = "cancelled";
    return ok;
  });
}

// Asks the running export to bail out at the next frame boundary. Safe to call
// from another thread: writes the flag without the lock, which film() reads
// between frames.
void motolii_export_cancel(Motolii* m) {
  if (m && m->d)
    m->d->video_export.cancelled.store(true, std::memory_order_relaxed);
}
double motolii_export_fraction(Motolii* m) {
  return m && m->d
             ? m->d->video_export.written_fraction.load(
                   std::memory_order_relaxed)
             : 0.0;
}

int motolii_pack(Motolii* m, const char* folder, const char* name) {
  return by_look(m, [=] { return doc_pack(*m->d, folder, name); });
}
const char* motolii_list(Motolii* m) {
  return by_look(m, [m] {
    std::string& out = said_word();
    out.clear();
    doc_rows(
        *m->d,
        sqlite3_mprintf("select layer || ' ' || name || ' at ' || cast(at as "
                        "real) || ': ' || value || coalesce(', then ' || "
                        "easing, '') from keyframe order by layer, name, at"),
        [&out](sqlite3_stmt* row) {
          out += std::string("  ") +
                 (const char*)sqlite3_column_text(row, 0) + "\n";
        });
    return out.c_str();
  });
}
char* motolii_snapshot(Motolii* m, int which, long since, long* version) {
  if (!m) return nullptr;
  std::lock_guard<std::mutex> hold(m->snapshots.lock);
  if (which == 2) {
    if (version) *version = m->snapshots.timeVersion;
    return strdup(m->snapshots.timeDetailVersion > since
                      ? m->snapshots.time.c_str()
                      : "");
  }
  std::string all = "{\"document\":{" +
                    json_parts_newer(m->snapshots.document, since) +
                    "},\"layer\":{";
  bool first = true;
  for (const auto& [layer, parts] : m->snapshots.layers)
    if (const std::string said = json_parts_newer(parts, since); !said.empty())
      all +=
          (first ? "\"" : ",\"") + std::to_string(layer) + "\":{" + said + "}",
          first = false;
  if (version) *version = m->snapshots.version;
  return strdup((all + "}}").c_str());
}
const double* motolii_time_numbers(Motolii* m, int* count) {
  if (!m) {
    if (count) *count = 0;
    return nullptr;
  }
  const std::vector<double>& layout = m->snapshots.timeLayout.front();
  if (count) *count = (int)layout.size();
  return layout.data();
}
void motolii_add_listener(Motolii* m, bool (*post)(int64_t port, void* message),
                          int64_t port) {
  if (!m) return;
  std::lock_guard<std::mutex> hold(m->snapshots.lock);
  m->snapshots.post = post, m->snapshots.port = port;
}
