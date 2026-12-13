#ifndef MOTOLII_BASE_DYNAMIC_MODULE_H_
#define MOTOLII_BASE_DYNAMIC_MODULE_H_
// Safe runtime loader for swappable Motolii dynamic modules (mod_<name>.dylib/.so/.dll).

#include <string>

#if defined(_WIN32)
#define MOTOLII_MOD_EXPORT __declspec(dllexport)
#else
#define MOTOLII_MOD_EXPORT __attribute__((visibility("default")))
#endif

namespace motolii {

// Loads `mod_<name>.dylib` (or `.so`/`.dll`) from MOTOLII_MODULES_DIR,
// `<lib_dir>/modules/`, or `<lib_dir>/`, verifying canonical containment,
// and resolves `symbol`. Cached per module name; returns nullptr on failure.
void* load_dynamic_module_symbol(const char* name, const char* symbol,
                                 std::string* error = nullptr);

}  // namespace motolii

#endif  // MOTOLII_BASE_DYNAMIC_MODULE_H_
