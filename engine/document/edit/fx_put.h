#ifndef MOTOLII_DOCUMENT_EDIT_FX_PUT_H_
#define MOTOLII_DOCUMENT_EDIT_FX_PUT_H_

// Effect list edits: add, reorder, toggle visibility, and remove effects.

#include <cmath>
#include <string>
#include <vector>

namespace motolii {

struct Doc;

std::string doc_effect_names();
bool doc_fx_say(Doc& d, int layer, const std::vector<std::string>& list);
bool doc_fx_file(Doc& d, int layer, const char* file, double now = NAN);
bool doc_fx_move(Doc& d, int layer, const char* name, int by);
bool doc_effect(Doc& d, int layer, const char* name, double at);
bool doc_fx_eye(Doc& d, int layer, const char* title);
bool doc_fx_out(Doc& d, int layer, const char* name);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_FX_PUT_H_
