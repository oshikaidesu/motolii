#ifndef MOTOLII_ENTRY_ON_RENDER_THREAD_H_
#define MOTOLII_ENTRY_ON_RENDER_THREAD_H_
// The two ways a call of the C API reaches the project and waits for its
// result: on_render_thread runs it on the render thread, and by_look runs it on
// the caller's own thread while it holds the document. posted, in
// render_thread.h, queues a call without waiting.
#include <sqlite3.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <exception>
#include <future>
#include <mutex>
#include <string>

#include "base/posix.h"
#include "document/document.h"
#include "entry/calls_time.h"
#include "entry/motolii.h"
#include "entry/motolii_handle.h"
#include "entry/render_thread.h"
#include "entry/snapshot.h"
#include "entry/window.h"

namespace motolii {

// Runs does() on the render thread and returns its result. The calling thread
// waits. changes says whether the call may change what is seen, in which case
// the stage is drawn again afterwards. who names the call in the timing
// statistics.
template <class Does>
auto asked(Motolii* m, Does does, bool changes, const char* who)
    -> decltype(does()) {
  if (!m) return decltype(does()){};
  auto why = std::make_shared<std::string>();
  // Heap-own packaged_task and error text so the render thread finishing
  // packaged_task::operator() can never race with stack unwinding after get().
  auto task = std::make_shared<std::packaged_task<decltype(does())()>>(
      [why, m, does] {
        try {
          auto out = does();
          *why = motolii_why(m);
          return out;
        } catch (const std::exception& e) {
          if (m->d) m->d->error = e.what();
          *why = e.what();
          return decltype(does()){};
        } catch (...) {
          if (m->d) m->d->error = "internal error";
          *why = "internal error";
          return decltype(does()){};
        }
      });
  auto done = task->get_future();
  {
    std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
    if (m->render_thread.closing) return decltype(does()){};
    m->render_thread.lastPosted.clear();
    m->render_thread.asked.push_back([task, m, changes] {
      (*task)();
      if (changes) m->render_thread.changed = true;
    });
  }
  m->render_thread.asked_now.notify_one();
  const auto sent = std::chrono::steady_clock::now();
  decltype(does()) out{};
  try {
    out = done.get();
  } catch (const std::exception& e) {
    *why = e.what();
  } catch (...) {
    *why = "internal error";
  }
  why_asked = *why;
  if (pthread_main_np() && m->watch.watching) {
    const double round =
        std::chrono::duration<double>(std::chrono::steady_clock::now() - sent)
            .count();
    char msg[160];
    std::snprintf(msg, sizeof msg,
                  "%s waited %.1f ms for the hand (a change the window may "
                  "only send: motolii_later)",
                  who, 1e3 * round);
    std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
    broke_one(m, msg);
  }
  return out;
}
// Runs does() on the render thread. Use on_render_thread for calls that may
// change what is seen: the stage is drawn again afterwards. Use by_look for
// calls that only read: nothing is drawn again, so an app that reads its cards
// a hundred times per frame never waits on a hundred frames.
template <class Does>
auto on_render_thread(Motolii* m, Does does,
                      const char* who = __builtin_FUNCTION())
    -> decltype(does()) {
  // Count the document revision before the caller gets its answer, so a copy
  // the caller keeps is never read stale.
  return asked(
      m,
      [m, does] {
        const auto now = [m] {
          return m->d ? (long)sqlite3_total_changes(m->d->file) : 0L;
        };
        const long rows = now();
        auto out = does();
        // Update the snapshots before the caller gets its answer. They then
        // leave the reason a call was refused as it was. See snapshot.h.
        if (now() != rows) {
          m->revision.fetch_add(1, std::memory_order_release);
          // Inside a motolii_together act, the snapshots are made once when the
          // act ends, as the stage is.
          if (!m->d->act.depth) {
            try {
              snapshot_update(m), snapshot_time(m);
            } catch (...) {
              // A snapshot failure must not propagate through the future into
              // the FFI caller (undefined behaviour). The change itself landed.
            }
          }
        }
        return out;
      },
      true, who);
}
// Runs does() on the caller's own thread while it holds the document lock,
// instead of queuing it behind the render thread. The render thread holds the
// lock only while it changes the document or evaluates a time, never while a
// frame is drawn, so the hundreds of reads an app makes during a build never
// wait on a frame. Used by the render thread itself to make the window's
// snapshots (snapshot.h), by questions asked on another isolate, and by checks.
// The window's thread asks none. See docs/app/BRIDGE.md.
template <class Does>
auto by_look(Motolii* m, Does does, const char* who = __builtin_FUNCTION())
    -> decltype(does()) {
  if (!m || !m->d) return decltype(does()){};
  const bool checkMain = pthread_main_np() && m->watch.watching;
  const auto asked = checkMain ? std::chrono::steady_clock::now()
                               : std::chrono::steady_clock::time_point{};
  std::unique_lock<std::recursive_timed_mutex> hold(m->d->lock);
  const double waited =
      checkMain
          ? std::chrono::duration<double>(std::chrono::steady_clock::now() -
                                          asked)
                .count()
          : 0.0;
  decltype(does()) out{};
  try {
    out = does();
  } catch (const std::exception& e) {
    if (m->d) m->d->error = e.what();
  } catch (...) {
    if (m->d) m->d->error = "internal error";
  }
  why_asked = motolii_why(m);
  if (checkMain && waited > 0.002) {
    std::lock_guard<std::mutex> h(m->render_thread.asked_lock);
    char msg[160];
    std::snprintf(msg, sizeof msg, "%s waited %.1f ms for the document", who,
                  1e3 * waited);
    broke_one(m, msg);
  }
  return out;
}

}  // namespace motolii

#endif  // MOTOLII_ENTRY_ON_RENDER_THREAD_H_
