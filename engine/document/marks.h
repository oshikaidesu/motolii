#ifndef MOTOLII_DOCUMENT_MARKS_H_
#define MOTOLII_DOCUMENT_MARKS_H_

// Project duration, independent work area, markers, guides, settings, and stage size.

#include <sqlite3.h>

#include <string>

namespace motolii {

struct Doc;

double doc_seconds(Doc& d);
double doc_comp_wide(Doc& d);
double doc_comp_high(Doc& d);
double doc_layer_ends(Doc& d, int layer);
void doc_work(Doc& d, double* from, double* to);
bool doc_work_is(Doc& d, double from, double to);
bool doc_work_clear(Doc& d);
bool doc_mark(Doc& d, double at, const char* word);
bool doc_mark_colour(Doc& d, double at, int colour);
bool doc_guide(Doc& d, const char* axis, double at, bool on);
std::string doc_guides(Doc& d);
std::string doc_mark_colours(Doc& d);
bool doc_setting(Doc& d, const char* name, const char* word);
std::string doc_settings(Doc& d);
std::string doc_marks(Doc& d);
bool doc_size(const char* path, int* wide, int* high);
char* doc_size_words(int wide, int high);
bool doc_size_is(sqlite3* file, int wide, int high);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_MARKS_H_
