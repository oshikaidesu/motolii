// Queued changes (motolii_later / motolii_answer) and undo.
#include "entry/calls/calls_later.h"

#include <sqlite3.h>

#include <algorithm>
#include <atomic>
#include <cassert>
#include <cstdio>
#include <exception>
#include <mutex>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "document/document.h"
#include "document/edit/time_edit.h"
#include "entry/calls/calls_later_internal.h"
#include "entry/crash_report.h"
#include "entry/motolii.h"
#include "entry/motolii_handle.h"
#include "entry/on_render_thread.h"
#include "entry/render_thread.h"
#include "entry/snapshot.h"
#include "entry/window.h"

using namespace motolii;

namespace {

const std::unordered_map<std::string_view, LaterEntry>&
later_dispatch_table() {
  static const auto table = [] {
    const auto layers = later_layer_handlers();
    const auto animation = later_animation_handlers();
    const auto fx_paths = later_fx_path_handlers();
    std::unordered_map<std::string_view, LaterEntry> map;
    map.reserve(layers.size() + animation.size() + fx_paths.size());
    for (const auto entries : {layers, animation, fx_paths}) {
      for (const auto& entry : entries) {
        const auto [it, inserted] = map.emplace(entry.cmd, entry);
        (void)it;
        assert(inserted && "duplicate motolii_later command name");
        (void)inserted;
      }
    }
    return map;
  }();
  return table;
}

const std::string& unknown_later_command_error() {
  static const std::string message = [] {
    const auto& table = later_dispatch_table();
    std::vector<std::string_view> names;
    names.reserve(table.size());
    for (const auto& [cmd, _] : table) names.push_back(cmd);
    std::sort(names.begin(), names.end());
    std::string out = "a change asked later is one of: ";
    for (size_t i = 0; i < names.size(); ++i) {
      if (i > 0) out += ", ";
      out += names[i];
    }
    return out;
  }();
  return message;
}

thread_local std::string g_answered_why;

}  // namespace

// Queues a change on the render thread and returns a ticket. The UI thread
// never waits. motolii_answer polls the result: -1 pending, 0 refused, >0 done.
// layer -1 = the layer that the last add/create made.
int motolii_later(Motolii* m, const char* call, int layer, const char* name,
                  const char* word, double number) {
  if (!m) return 0;
  const std::string c = call ? call : "", n = name ? name : "",
                    w = word ? word : "";
  int ticket = 0;
  {
    std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
    ticket = ++m->later.tickets;
    m->render_thread.lastPosted.clear();
    m->render_thread.asked.push_back([m, c, n, w, layer = layer, number,
                                      ticket]() mutable {
      if (layer == -1) layer = m->later.last_added;
      breadcrumb(c.c_str());
      const long rows = sqlite3_total_changes(m->d->file);
      int ok = 0;
      bool marks_changed = false;
      std::string said;
      // A throw is caught so one bad call does not end the render thread.
      try {
        const auto& table = later_dispatch_table();
        if (const auto it = table.find(c); it != table.end()) {
          marks_changed = it->second.marksChanged;
          LaterContext ctx{m, layer, n, w, number, said};
          ok = it->second.fn(ctx);
        } else {
          m->error = unknown_later_command_error();
        }
      } catch (const std::exception& e) {
        ok = 0;
        std::fprintf(stderr, "motolii: %s threw: %s\n", c.c_str(), e.what());
        m->error = std::string(c) + " threw: " + e.what();
      } catch (...) {
        ok = 0;
        std::fprintf(stderr, "motolii: %s threw (unknown)\n", c.c_str());
        m->error = std::string(c) + " threw (unknown)";
      }
      // Rebuild previews before answering so the app sees the new state.
      try {
        if (!m->d->act.depth && sqlite3_total_changes(m->d->file) != rows)
          m->revision.fetch_add(1, std::memory_order_release),
              snapshot_update(m), snapshot_time(m);
      } catch (const std::exception& e) {
        std::fprintf(stderr, "motolii: snapshot after %s threw: %s\n",
                     c.c_str(), e.what());
      } catch (...) {
        std::fprintf(stderr, "motolii: snapshot after %s threw (unknown)\n",
                     c.c_str());
      }
      // Selection/watch/query calls never change rendered pixels; avoid forcing
      // a full GPU redraw or resetting idle playback-cache timers.
      if (marks_changed) m->render_thread.changed = true;
      {
        std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
        m->later.answers[ticket] = {ok,
                                    ok ? said : std::string(motolii_why(m))};
        // Bound uncollected fire-and-forget answers (pick, desk, hover) so the
        // map cannot grow without limit over long sessions.
        while (m->later.answers.size() > 512)
          m->later.answers.erase(m->later.answers.begin());
      }
      // Notify the app that an answer is ready (motolii_add_listener).
      {
        std::lock_guard<std::mutex> hold(m->snapshots.lock);
        m->snapshots.pending |= 8;
      }
    });
  }
  m->render_thread.asked_now.notify_one();
  return ticket;
}

// 1 = done, 0 = refused (call motolii_answer_why), -1 = pending.
int motolii_answer(Motolii* m, int ticket) {
  if (!m) return -1;
  std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
  const auto found = m->later.answers.find(ticket);
  if (found == m->later.answers.end()) return -1;
  const int ok = found->second.first;
  g_answered_why = found->second.second;
  m->later.answers.erase(found);
  return ok;
}

// Reason for the last refusal on this thread.
const char* motolii_answer_why(Motolii*) { return g_answered_why.c_str(); }

// Returns nonzero on success.
int motolii_undo(Motolii* m) {
  return on_render_thread(m, [=] { return (int)(doc_undo(doc(m))); });
}
