// Verifies libmotolii.dylib loads all dynamic modules (aviutl, vision, media, render_filament) via dlopen.
#include <gtest/gtest.h>

#include <cstdint>
#include <string>
#include <vector>

#include "community/subtitles/subtitles.h"
#include "entry/motolii.h"
#include "stage/effects/fx_runtime.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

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
  // Exercises mod_render_filament.dylib + shared Dawn proc table end-to-end.
  Stage s = open_stage(64, 64);
  ASSERT_NE(s.engine, nullptr);
  ASSERT_NE(s.dawn, nullptr);
  std::vector<uint8_t> pic;
  EXPECT_TRUE(draw(s, &pic));
  EXPECT_EQ(pic.size(), 64u * 64u * 4u);
  close_stage(s);
}

}  // namespace
}  // namespace motolii
