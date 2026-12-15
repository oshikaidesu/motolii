#ifndef MOTOLII_COMMUNITY_SITES_SITE_ADAPTER_H_
#define MOTOLII_COMMUNITY_SITES_SITE_ADAPTER_H_

// Detects and wraps pasted external shaders, scripts, HTML pages, and subtitles without editing user code.

#include <filesystem>
#include <functional>
#include <string>
#include <vector>

namespace motolii {

inline bool adapter_has(const std::string& t, const char* word) {
  return t.find(word) != std::string::npos;
}
std::string adapter_name(const std::string& form);
std::string adapter_form(const std::string& t);
std::string adapter_library(const std::string& form);
// Extracts inline scripts from a copied HTML page and records external libs as `//! needs`.
std::string adapter_page(
    const std::string& t, const std::filesystem::path& beside = {},
    const std::function<std::string(const std::string&)>& fetched = {});
std::vector<std::string> adapter_needs(const std::string& text);
// Inlines p5.js loadShader files so saved single-file sketches stay self-contained.
std::string adapter_shader_files(const std::string& text,
                                 const std::filesystem::path& beside);
void adapter_files(const std::string& text, const std::filesystem::path& beside,
                   const std::filesystem::path& saved);
// Rewrites ESM library exports (e.g. three.js) into globalThis bindings.
std::string adapter_library_text(const std::string& form, std::string text);
std::string adapter_js(const std::string& src, const std::string& form);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_SITES_SITE_ADAPTER_H_
