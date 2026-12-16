#ifndef MOTOLII_DOCUMENT_EVALUATE_EVALUATE_CLIPPING_H_
#define MOTOLII_DOCUMENT_EVALUATE_EVALUATE_CLIPPING_H_

// Clipping/matte resolution shared by evaluate_clipping and evaluate.

#include <map>
#include <string>
#include <vector>

namespace motolii {

struct Doc;
struct Evaluation;

struct DocClipSpec {
  int by = 0;
  double invert = 0.0, feather = 0.0;
  std::string matteMode;
  bool active = false, isMaskSelf = false;
};

bool doc_is_null_group(Doc& d, int layer);
bool doc_is_descendant_of(Doc& d, int layer, int ancestor);
std::map<int, int> doc_mask_group_tops(Doc& d, const std::vector<int>& lie);
std::map<int, int> doc_compute_before_map(Doc& d, const std::vector<int>& lie,
                                          double now = 0.0);
std::vector<DocClipSpec> doc_resolve_clips(Doc& d, int layer,
                                           const std::map<int, int>& tops,
                                           const std::map<int, int>& beforeOf,
                                           double now);
DocClipSpec doc_resolve_clip(Doc& d, int layer, const std::map<int, int>& tops,
                             const std::map<int, int>& beforeOf, double now);

void evaluate_clipping(const Evaluation& evaluation);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_EVALUATE_CLIPPING_H_
