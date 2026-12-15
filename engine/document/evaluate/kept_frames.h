#ifndef MOTOLII_DOCUMENT_EVALUATE_KEPT_FRAMES_H_
#define MOTOLII_DOCUMENT_EVALUATE_KEPT_FRAMES_H_
// 60Hz incremental solver frame cache with 5ms live-slice yielding and rollback invalidation.

#include <sqlite3.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <functional>
#include <string>
#include <utility>
#include <vector>

#include "document/document.h"
#include "document/scripts/scripts.h"

namespace motolii {

// Yields live preview solves after 5ms; export/exact solves never yield.
inline bool doc_spent(const Doc& d) {
  return d.solver.live && !d.solver.exact && !d.video_export.writing &&
         std::chrono::steady_clock::now() - d.solver.slice >
             std::chrono::milliseconds(5);
}
struct DocKeptTells {
  Doc& d;
  DocSolver::RelatedKept& k;
  ~DocKeptTells() {
    if (d.solver.reading)
      d.solver.reading->insert(k.reads.begin(), k.reads.end());
  }
};
inline bool doc_kept_stands(Doc& d, DocSolver::RelatedKept& k, double t) {
  const long changes = d.file ? (long)sqlite3_total_changes(d.file) : 0;
  const bool same = k.changes == changes && k.made == doc_scripts_made(d) &&
                    k.seen == d.changes.touched.size();
  if (k.at == t && same && !d.held.active() && (!k.behind || doc_spent(d))) {
    d.solver.behind = d.solver.behind || k.behind;
    return true;
  }
  if (k.made != doc_scripts_made(d))
    k.frames.clear(), k.told.clear(), k.sure = k.fresh = 0;
  if (!same) k.solves = -1;
  for (; k.seen < d.changes.touched.size(); ++k.seen)
    if (d.changes.touched[k.seen] < 0 ||
        k.reads.count(d.changes.touched[k.seen]))
      k.sure = 0;
  k.at = t, k.changes = changes, k.made = doc_scripts_made(d), k.behind = false;
  return false;
}
template <class Tell, class Make>
bool doc_kept_walk(Doc& d, DocSolver::RelatedKept& k, double t, Tell tell,
                   Make make) {
  const size_t frame = (size_t)std::max(0.0, std::round(t * 60.0));
  while (k.sure <= frame) {
    if (doc_spent(d)) {
      k.behind = d.solver.behind = true;
      break;
    }
    const std::string js = tell(k.sure);
    const size_t heard = std::hash<std::string>{}(js);
    if (k.sure < k.fresh && k.told[k.sure] == heard) {
      ++k.sure;
      continue;
    }
    std::vector<double> next = make(js, k.sure);
    if (next.empty()) return false;
    k.frames.resize(std::max(k.frames.size(), k.sure + 1)),
        k.told.resize(k.frames.size());
    k.frames[k.sure] = std::move(next), k.told[k.sure] = heard;
    k.fresh = ++k.sure;
  }
  return !k.frames.empty();
}

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_KEPT_FRAMES_H_
