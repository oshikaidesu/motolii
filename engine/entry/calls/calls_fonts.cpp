// Font metadata calls via Rust skrifa (community/css/text.h): variable axes,
// OpenType feature tags, script classes, and classification/script tags for the
// Fonts shelf (cross-platform without CoreText or DirectWrite branching).

#include <string>

#include "community/css/text.h"
#include "entry/motolii.h"

namespace {
const char* read_css_string(int32_t (*fn)(const char*, char*, int32_t),
                            const char* arg) {
  static thread_local std::string out;
  out.clear();
  if (!arg || !*arg) return "";
  char buf[256];
  const int32_t need = fn(arg, buf, (int32_t)sizeof(buf));
  if (need <= 0) return "";
  if (need < (int32_t)sizeof(buf)) {
    out.assign(buf, (size_t)need);
    return out.c_str();
  }
  out.resize((size_t)need);
  fn(arg, out.data(), need + 1);
  return out.c_str();
}
}  // namespace

const char* motolii_font_meta(const char* path) {
  return read_css_string(motolii_font_meta_read, path);
}

const char* motolii_font_alternates(const char* path, const char* words) {
  static thread_local std::string out;
  out.clear();
  if (!path || !*path || !words || !*words) return "";
  char buf[1024];
  const int32_t need =
      motolii_font_alternates_read(path, words, buf, (int32_t)sizeof(buf));
  if (need <= 0) return "";
  if (need < (int32_t)sizeof(buf)) {
    out.assign(buf, (size_t)need);
    return out.c_str();
  }
  out.resize((size_t)need);
  motolii_font_alternates_read(path, words, out.data(), need + 1);
  return out.c_str();
}

const char* motolii_font_glyphs(const char* path, int offset, int limit,
                                int unencoded_only) {
  static thread_local std::string out;
  out.clear();
  if (!path || !*path) return "";
  char buf[4096];
  const int32_t need = motolii_font_glyphs_read(
      path, offset, limit, unencoded_only, buf, (int32_t)sizeof(buf));
  if (need <= 0) return "";
  if (need < (int32_t)sizeof(buf)) {
    out.assign(buf, (size_t)need);
    return out.c_str();
  }
  out.resize((size_t)need);
  motolii_font_glyphs_read(path, offset, limit, unencoded_only, out.data(),
                           need + 1);
  return out.c_str();
}

const char* motolii_text_classes(const char* words) {
  return read_css_string(motolii_text_classes_read, words);
}

const char* motolii_font_tags(const char* path) {
  return read_css_string(motolii_font_tags_read, path);
}
