#ifndef MOTOLII_DOCUMENT_CARDS_H_
#define MOTOLII_DOCUMENT_CARDS_H_

// Layer property metadata: names, word choices, display ranges, and card layouts.

#include <string>

namespace motolii {

struct Doc;

bool doc_stay(Doc& d, int layer, const char* name, double at);
std::string doc_words(Doc& d, int layer, const char* name);
std::string doc_name(Doc& d, int layer);
std::string doc_moving(Doc& d, int layer);
std::string doc_has(Doc& d, int layer);
std::string doc_fx_title(const std::string& name);
std::string doc_fx_duplicate(Doc& d, int layer, const std::string& title);
std::string doc_fx_titles(Doc& d, int layer);
std::string doc_cards_of(Doc& d, int layer, std::string* more = nullptr);
bool doc_range(Doc& d, int layer, const char* name, double* low, double* high);
bool doc_on(Doc& d, int layer, const char* name);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_CARDS_H_
