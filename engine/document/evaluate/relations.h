#ifndef MOTOLII_DOCUMENT_EVALUATE_RELATIONS_H_
#define MOTOLII_DOCUMENT_EVALUATE_RELATIONS_H_
// Copy placement and Each-group topology for layers.

#include <math/mat4.h>
#include <math/vec3.h>

#include <map>
#include <memory>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "community/absent_motion/absent_motion.h"
#include "core/document.h"
#include "document/evaluate/value_at.h"

namespace filament {
class MaterialInstance;
}  // namespace filament

namespace motolii {

struct Doc;
struct Mesh;

using EachGroupMember = core::EachGroupMember;

struct DocRelations {
  struct AbsentKept {
    double at = -1;
    long changes = -1;
    int seen = -1;
    std::vector<AbsentCopy> copies;
  };
  std::map<int, AbsentKept> absentKept;
};

void doc_copy_looks_off(Doc& d, const Mesh* m,
                        filament::MaterialInstance* main);
inline const char* const doc_relate_names[] = {
    "x", "y", "z", "size", "rotate", "rotate_x", "rotate_y", "opacity"};
// `literal` must be a string literal (keyed by address); bypassed during drag.
double doc_literal(Doc& d, int layer, const char* literal, double at,
                   double otherwise);
const std::string& doc_literal_word(Doc& d, int layer, const char* literal);
const std::vector<AbsentCopy>& doc_absent_copies(Doc& d, int layer, double now);
std::string doc_text_shown(Doc& d, int layer, double now,
                           bool* moves = nullptr);
std::string doc_text_styles_shown(
    Doc& d, int layer, double now, bool* moves = nullptr,
    const std::string* precomputedWords = nullptr);
bool doc_shutter(Doc& d, int layer, double now, double* open, bool* moves);
bool doc_group_is_each(Doc& d, int group);
std::vector<int> doc_group_linked_ids(Doc& d, int group);
bool doc_has_any_each_groups(Doc& d);
// Valid until the next document mutation or `held.said` change.
const std::vector<EachGroupMember>& doc_each_group_members_ref(Doc& d,
                                                               int layer);
std::vector<int> doc_each_groups_for(Doc& d, int layer);
EvalCtx doc_each_eval_ctx(Doc& d, int owner, int member, double now);
double doc_group_opacity(Doc& d, int layer, double now);
double doc_absent_opacity(Doc& d, int layer, double now);
int doc_members(Doc& d, int layer);
double doc_delay(Doc& d, int layer, int nth);
double doc_each_group_member_delay(Doc& d, int group, int index, int count,
                                   double now);
double doc_each_group_delay(Doc& d, int layer, double now);
// Returns identity for 2D layers parented to a camera (doc_place already attaches them).
filament::math::mat4 doc_above(Doc& d, int layer, double now, int deeper = 0);
double doc_letter_middle(Doc& d, int layer, int copy);
double doc_line_middle(Doc& d, int layer, int copy, double now = -1.0);
filament::math::double3 doc_contour_shift(Doc& d, int layer, int copy);
bool doc_staggered(Doc& d, int layer, double now);
}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_RELATIONS_H_
