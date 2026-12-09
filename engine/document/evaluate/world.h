#ifndef MOTOLII_DOCUMENT_EVALUATE_WORLD_H_
#define MOTOLII_DOCUMENT_EVALUATE_WORLD_H_
// Shared frame-cached solver state for Jolt rigid bodies (bodies.h).

#include <chrono>
#include <cstddef>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

struct Doc;
class RigidBodies;

// Solver state for frame-by-frame cached physics (Jolt rigid bodies).
struct DocSolver {
  // Where doc_keys_of records each layer read while a frame is evaluated.
  std::set<int>* reading = nullptr;
  // live: a window is drawing (gets a time slice starting at slice and sets
  // behind if unfinished). exact: result must be right rather than quick.
  bool live = false, exact = false, behind = false;
  std::chrono::steady_clock::time_point slice;
  // Cached frame sequence shared by kept_frames.h and bodies.cpp.
  struct RelatedKept {
    double at = -1;
    long changes = -1;
    int made = -1, solves = -1;
    size_t sure = 0, fresh = 0, seen = 0;
    bool behind = false;
    std::vector<double> values;
    std::vector<std::vector<double>> frames;
    std::vector<size_t> told;
    std::set<int> reads;
  };
  // Jolt rigid bodies of the project (bodies.h).
  struct Bodies {
    std::vector<std::pair<int, int>> layers;
    std::map<int, size_t> first;
    double metre = 1;
    std::shared_ptr<RigidBodies> jolt;
    long at = -1;
    std::vector<std::string> states;
    RelatedKept kept;
    bool walking = false;
  };
  Bodies bodies;
};

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_WORLD_H_
