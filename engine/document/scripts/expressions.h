#ifndef MOTOLII_DOCUMENT_SCRIPTS_EXPRESSIONS_H_
#define MOTOLII_DOCUMENT_SCRIPTS_EXPRESSIONS_H_
// Layer copy expressions (`each(i, n, t, k)`) and macro parameter modulation.
// 詳細: docs/design/create_and_program_shelves.md

#include <string>
#include <vector>

#include "community/quickjs/script.h"
#include "document/scripts/scripts.h"

namespace motolii {

struct Doc;

bool doc_expression(Doc& d, const std::string& file);
// Strips copy-only expressions so they are not treated as draw effects.
std::vector<std::string> doc_fx_drawn(Doc& d, std::vector<std::string> list);
std::vector<DocScript*> doc_expressions_fx(Doc& d, int layer);
std::vector<DocScript*> doc_expressions_on(Doc& d, int layer);
std::string doc_macro_adds(Doc& d, int layer, const char* name, double at,
                           double* adds);
std::string doc_macro_over(Doc& d, int layer, const char* name, double at,
                           double* is);
double doc_macro_own(Doc& d, int layer, const char* name, double at, double is);
// Includes inherited `Each`-group expressions; empty for an `Each` group itself.
std::vector<DocOwnedScript> doc_expressions_placed(Doc& d, int layer);
std::vector<ScriptCopy> doc_expressions_lay(
    Doc& d, int layer, const std::vector<DocOwnedScript>& scs, int n,
    double said, double clock, double gone);
std::string doc_expressions_said(Doc& d, int layer);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SCRIPTS_EXPRESSIONS_H_
