#include "shelf/shelf_folders.h"

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#include <cstdlib>
#include <map>
#include <string>

namespace motolii {

std::atomic<int>& files_changed() {
  static std::atomic<int> n{0};
  return n;
}
// The file this library was loaded from.
static std::filesystem::path loaded_from() {
#ifdef _WIN32
  HMODULE self = nullptr;
  wchar_t name[MAX_PATH] = {};
  GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                         GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                     (LPCWSTR)&loaded_from, &self);
  return GetModuleFileNameW(self, name, MAX_PATH) ? std::filesystem::path(name)
                                                  : std::filesystem::path(".");
#else
  Dl_info lib{};
  dladdr((const void*)&loaded_from, &lib);
  return lib.dli_fname ? lib.dli_fname : ".";
#endif
}
std::filesystem::path doc_engine(const char* part) {
  std::error_code wrong;
  std::filesystem::path dir =
      std::filesystem::weakly_canonical(loaded_from(), wrong).parent_path();
  // macOS standalone Motolii.app/Contents/Frameworks/libmotolii.dylib -> Contents/Resources/engine
  if (const auto bundled = dir.parent_path() / "Resources" / "engine";
      std::filesystem::is_directory(bundled / "out", wrong)) {
    return bundled / part;
  }
  // Windows standalone <app>/libmotolii.dll -> <app>/engine
  if (const auto adjacent = dir / "engine";
      std::filesystem::is_directory(adjacent / "out", wrong)) {
    return adjacent / part;
  }
  // Dev checkout: <engine>/out/libmotolii.dylib (or <engine>/out/live/libmotolii-<time>.dylib).
  for (std::filesystem::path p = dir; !p.empty() && p != p.parent_path();
       p = p.parent_path())
    if (p.filename() == "out") {
      dir = p;
      break;
    }
  return dir.parent_path() / part;
}

std::string resolve_shelf_path(const std::string& raw) {
  std::error_code wrong;
  if (raw.empty() || std::filesystem::exists(raw, wrong)) return raw;
  std::string rel;
  if (raw.rfind("shelves/", 0) == 0) {
    rel = raw.substr(8);
  } else if (const size_t pos = raw.find("/shelves/");
             pos != std::string::npos) {
    rel = raw.substr(pos + 9);
  }
  if (!rel.empty()) {
    const auto root = (doc_engine("..") / "shelves").lexically_normal();
    const auto local = (root / rel).lexically_normal();
    const auto back = local.lexically_relative(root);
    if (!back.empty() && *back.begin() != ".." &&
        std::filesystem::exists(local, wrong))
      return local.generic_string();
  }
  return raw;
}
std::vector<std::filesystem::path> doc_folders(const char* folder) {
  static const std::map<std::string, const char*> before{
      {"create", "recipes"}, {"expressions", "animators"}, {"ease", "ways"}};
  static const std::map<std::string, const char*> engine_kept{
      {"words", "third_party/wordnet_ja"},
      {"fonts", "third_party/noto_sans_jp"}};
  const auto kept = engine_kept.find(folder);
  std::vector<std::filesystem::path> at{
      kept != engine_kept.end()
          ? doc_engine(kept->second)
          : (doc_engine("..") / "shelves" / folder).lexically_normal()};
  std::filesystem::path own;
  if (const char* o = std::getenv("MOTOLII_OWN"))
    own = o;
#ifdef _WIN32  // (the user's own folder: %APPDATA%/Motolii, the app's
               // engine_paths.dart)
  else if (const char* app = std::getenv("APPDATA"))
    own = std::filesystem::path(app) / "Motolii";
#elif defined(__linux__)
  else if (const char* xdg = std::getenv("XDG_DATA_HOME"); xdg && *xdg)
    own = std::filesystem::path(xdg) / "motolii";
  else if (const char* home = std::getenv("HOME"); home && *home)
    own = std::filesystem::path(home) / ".local" / "share" / "motolii";
#else
  else if (const char* home = std::getenv("HOME"))
    own = std::filesystem::path(home) / "Library" / "Application Support" /
          "Motolii";
#endif
  if (own.empty()) return at;
  if (const auto old = before.find(folder); old != before.end())
    at.push_back(own / old->second);
  at.push_back(own / folder);
  return at;
}
std::vector<std::filesystem::path> doc_folder_files(const char* folder,
                                                    const char* extension) {
  // `wrong` receives filesystem errors. A folder that does not exist yields no
  // files.
  std::map<std::string, std::filesystem::path> by;
  std::error_code wrong;
  const std::string extList = " " + std::string(extension) + " ";
  const bool wantsCode = extList.find(" .js ") != std::string::npos ||
                         extList.find(" .fs ") != std::string::npos ||
                         extList.find(" .wgsl ") != std::string::npos ||
                         extList.find(" .css ") != std::string::npos;
  const auto take = [&](const std::filesystem::path& p) {
    const std::string name = p.filename().generic_string();
    // Sidecar `.ui.js` files supply custom Inspector UI for their sibling
    // effect/expression and must never appear as standalone shelf items.
    if (name.size() > 6 && name.compare(name.size() - 6, 6, ".ui.js") == 0)
      return;
    if (extList.find(" " + p.extension().generic_string() + " ") !=
            std::string::npos &&
        p.has_extension())
      by[name] = p;
  };
  const std::string kind(folder);
  const bool recursive = kind == "effects" || kind == "create" ||
                         kind == "expressions" || kind == "relations";
  for (const auto& dir : doc_folders(folder)) {
    if (recursive) {
      for (auto it = std::filesystem::recursive_directory_iterator(dir, wrong);
           !wrong && it != std::filesystem::recursive_directory_iterator();
           it.increment(wrong)) {
        const auto& p = it->path();
        if (it->is_directory(wrong) && p.extension() == ".vism") {
          // A `.vism` directory is a single bundled item, not a category folder.
          it.disable_recursion_pending();
          if (wantsCode) {
            const auto manifest = p / "vism.json";
            by[p.filename().generic_string()] =
                std::filesystem::is_regular_file(manifest, wrong) ? manifest
                                                                  : p;
          }
          continue;
        }
        if (it->is_regular_file(wrong)) take(p);
      }
      wrong.clear();
    } else {
      for (const auto& e : std::filesystem::directory_iterator(dir, wrong))
        take(e.path());
      wrong.clear();
    }
  }
  std::vector<std::filesystem::path> files;
  for (const auto& [_, f] : by) files.push_back(f);
  return files;
}
bool doc_folder_moved(int& seen) {
  if (seen == files_changed()) return false;
  seen = files_changed();
  return true;
}

}  // namespace motolii
