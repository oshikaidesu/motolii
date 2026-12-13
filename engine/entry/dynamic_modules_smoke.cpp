// Verifies libmotolii.dylib loads mod_aviutl, mod_vision, and mod_media dynamically via dlopen.
#include <gtest/gtest.h>

#include <string>

#include "community/subtitles/subtitles.h"
#include "entry/motolii.h"
#include "stage/effects/fx_runtime.h"

namespace motolii {
namespace {

TEST(DynamicModules, LoadsAviUtlVisionAndMediaFromSharedCore) {
  EXPECT_NE(find_fx_runtime(FxKind::AviUtl), nullptr);
  EXPECT_NE(find_fx_runtime(FxKind::Vision), nullptr);
  // Exercises mod_media.dylib through subtitles_format (FFmpeg) + Subtitles (libass).
  const std::string srt = "1\n00:00:00,000 --> 00:00:01,000\nHello\n";
  EXPECT_EQ(subtitles_format(srt), "srt");
  Subtitles sub(srt);
  EXPECT_TRUE(sub.read());
  // Exercises mod_media.dylib probe path safely on nonexistent file.
  const char* info = motolii_media_info("/nonexistent/motolii_probe_check.mp4");
  ASSERT_NE(info, nullptr);
  EXPECT_STREQ(info, "");
  // Exercises mod_vision.dylib likeness path safely on nonexistent model.
  float out[4] = {};
  EXPECT_EQ(motolii_likeness("/nonexistent/model.onnx", nullptr, 0, 4, out), 0);
}

}  // namespace
}  // namespace motolii
