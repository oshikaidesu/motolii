#ifndef MOTOLII_ENTRY_RENDER_THREAD_H_
#define MOTOLII_ENTRY_RENDER_THREAD_H_
// Render thread queue, coalesced `posted` dispatch, and dynamic resolution state.
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "entry/motolii.h"

namespace motolii {

inline constexpr int RATE = 60;

// Owns all engine/GPU work; callers enqueue synchronous or coalesced posted jobs.
struct RenderThread {
  std::thread thread;
  std::atomic<const char*> status{"opening"};
  std::mutex asked_lock;
  std::condition_variable asked_now;
  std::deque<std::function<void()>> asked;
  // Coalesced posted calls by kind (only the back entry may be replaced).
  std::map<std::string, std::shared_ptr<std::function<void()>>> latest;
  std::string lastPosted;
  bool closing = false, changed = true;
  int files_seen = -1;
  std::chrono::steady_clock::time_point stirred{};
  bool ahead = false;
  std::atomic<bool> evaluating{false};
};

// Dynamic playback resolution scaling driven by measured GPU frame times.
struct DynamicResolution {
  double budget = std::getenv("MOTOLII_BUDGET")
                      ? std::atof(std::getenv("MOTOLII_BUDGET"))
                      : 12.0;
  long judged = 0;
  double gpu_ms = 0.0, gpu_most = 0.0;
  double frame_ms = 0.0;
  double scale = 1.0;
};

void sync_desk_marks(Motolii* m);
void live_camera(Motolii* m);
void stage_scale(Motolii* m);
extern thread_local std::string why_asked;
// Posts a fire-and-forget call; coalesces only if the queue tail has the same kind.
int posted(Motolii* m, const std::string& kind, std::function<void()> does);

}  // namespace motolii

#endif  // MOTOLII_ENTRY_RENDER_THREAD_H_
