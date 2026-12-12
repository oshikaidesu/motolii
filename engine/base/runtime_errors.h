#ifndef MOTOLII_BASE_RUNTIME_ERRORS_H_
#define MOTOLII_BASE_RUNTIME_ERRORS_H_
// Unified diagnostic sink for every borrowed runtime (Dawn, Skia, ANGLE,
// Filament, ThorVG, QuickJS, LuaJIT, GStreamer, Stylo/Blitz, libass, ONNX,
// workers, and AE plugins) so runtime failures never vanish silently.

#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace motolii {

struct RuntimeErrorEntry {
  uint64_t seq = 0;
  std::string runtime;
  std::string message;
};

// Records an error from a borrowed runtime and echoes it to stderr.
void report_runtime_error(const char* runtime, std::string_view message);

// Monotonic count of all reported runtime errors in this process.
uint64_t runtime_error_count();

// Returns the most recent runtime error, or empty entry if none.
RuntimeErrorEntry last_runtime_error();

// Returns all retained runtime errors whose sequence number is > `after_seq`.
std::vector<RuntimeErrorEntry> runtime_errors_since(uint64_t after_seq);

}  // namespace motolii

extern "C" {
// C/Rust FFI entry point for Stylo/Blitz and C workers.
void motolii_report_runtime_error(const char* runtime, const char* message);
}

#endif  // MOTOLII_BASE_RUNTIME_ERRORS_H_
