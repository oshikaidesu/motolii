#ifndef MOTOLII_COMMUNITY_ISF_TINT_EDIT_H_
#define MOTOLII_COMMUNITY_ISF_TINT_EDIT_H_
// Source-span indexing and non-overlapping text edits over Dawn Tint WGSL ASTs.

#include <algorithm>
#include <cstddef>
#include <string>
#include <utility>
#include <vector>

#include "src/tint/lang/wgsl/ast/attribute.h"
#include "src/tint/utils/diagnostic/source.h"

namespace motolii::tint_edit {

struct LineIndex {
  std::vector<size_t> starts;
  size_t len = 0;

  explicit LineIndex(const std::string& s) : len(s.size()) {
    starts.push_back(0);
    for (size_t i = 0; i < s.size(); ++i)
      if (s[i] == '\n') starts.push_back(i + 1);
  }

  size_t offset(const tint::Source::Location& loc) const {
    if (loc.line == 0 || loc.line > starts.size()) return len;
    const size_t col = loc.column > 0 ? loc.column - 1 : 0;
    return std::min(len, starts[loc.line - 1] + col);
  }

  std::pair<size_t, size_t> span(const tint::Source::Range& r) const {
    return {offset(r.begin), offset(r.end)};
  }
};

struct Edit {
  size_t begin = 0;
  size_t end = 0;
  std::string text;
};

inline std::string apply_edits(const std::string& src,
                               std::vector<Edit> edits) {
  std::sort(edits.begin(), edits.end(), [](const Edit& a, const Edit& b) {
    if (a.begin != b.begin) return a.begin > b.begin;
    return a.end > b.end;
  });
  std::string out = src;
  size_t lastBegin = std::string::npos;
  for (const Edit& e : edits) {
    if (e.begin > out.size() || e.end > out.size() || e.begin > e.end) continue;
    if (lastBegin != std::string::npos && e.end > lastBegin) continue;
    out.replace(e.begin, e.end - e.begin, e.text);
    lastBegin = e.begin;
  }
  return out;
}

// Expands an attribute span backwards to include its leading `@` and forwards
// past its closing `)` plus trailing horizontal whitespace.
inline std::pair<size_t, size_t> attr_span(const std::string& src,
                                           const LineIndex& idx,
                                           const tint::ast::Attribute* attr) {
  auto [b, e] = idx.span(attr->source.range);
  while (b > 0 && src[b] != '@') --b;
  if (e < src.size() && src[e] != ')') {
    const size_t paren = src.find('(', b);
    if (paren != std::string::npos && paren <= e + 2) {
      int d = 0;
      for (size_t i = paren; i < src.size(); ++i) {
        if (src[i] == '(') ++d;
        else if (src[i] == ')' && --d == 0) {
          e = i + 1;
          break;
        }
      }
    }
  }
  while (e < src.size() && (src[e] == ' ' || src[e] == '\t')) ++e;
  return {b, e};
}

}  // namespace motolii::tint_edit

#endif  // MOTOLII_COMMUNITY_ISF_TINT_EDIT_H_
