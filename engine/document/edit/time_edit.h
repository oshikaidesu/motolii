#ifndef MOTOLII_DOCUMENT_EDIT_TIME_EDIT_H_
#define MOTOLII_DOCUMENT_EDIT_TIME_EDIT_H_

// Timing edits: split, ripple extract, sequence, align, time stretch, reset, undo/redo.

#include <string>
#include <vector>

namespace motolii {

struct Doc;

int doc_copy_above(Doc& d, int layer, double shift_seconds = 0.0);
int doc_split(Doc& d, int layer, double at, bool with_children = true);
bool doc_extract(Doc& d);
bool doc_let_go(Doc& d, bool keep);
bool doc_sequence(Doc& d, double overlap, double rate);
// how: start, end, playhead, playhead_end, stagger, extend, trim_end.
bool doc_time_align(Doc& d, const std::vector<int>& layers,
                    const std::string& how, double now);
// hold: start, now, end. Negative speed mirrors keyframes across the clip span.
bool doc_time_stretch(Doc& d, int layer, double speed, const std::string& hold,
                      double now);
bool doc_reset(Doc& d, int layer, const std::string& names);
bool doc_undo(Doc& d);
bool doc_redo(Doc& d);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_TIME_EDIT_H_
