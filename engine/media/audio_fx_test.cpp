#include <gtest/gtest.h>

#include <filesystem>
#include <fstream>

#include "media/audio_fx.h"

namespace motolii {
namespace {

TEST(AudioFx, CompilesPortableChainToGStreamerAndFfmpeg) {
  const std::string spec = "highpass=300 lowpass=2800 echo=180:0.35 eq=3:-2:1";
  const std::string gst = audio_fx_gst(spec);
  const std::string ff = audio_fx_ffmpeg(spec);
  EXPECT_NE(gst.find("audiocheblimit mode=high-pass cutoff=300"),
            std::string::npos);
  EXPECT_NE(gst.find("audiocheblimit mode=low-pass cutoff=2800"),
            std::string::npos);
  EXPECT_NE(gst.find("audioecho"), std::string::npos);
  EXPECT_NE(gst.find("equalizer-3bands"), std::string::npos);

  EXPECT_NE(ff.find("highpass=f=300"), std::string::npos);
  EXPECT_NE(ff.find("lowpass=f=2800"), std::string::npos);
  EXPECT_NE(ff.find("aecho=0.8:0.88:180:0.35"), std::string::npos);
  EXPECT_NE(ff.find("equalizer=f=100"), std::string::npos);
}

TEST(AudioFx, SupportsRawEscapeHatchesAndAfPresetFiles) {
  EXPECT_EQ(audio_fx_gst("gst:freeverb room-size=0.9"),
            "freeverb room-size=0.9");
  EXPECT_EQ(audio_fx_ffmpeg("gst:freeverb room-size=0.9"), "");
  EXPECT_EQ(audio_fx_ffmpeg("af:aphaser=in_gain=0.4"), "aphaser=in_gain=0.4");
  EXPECT_EQ(audio_fx_gst("af:aphaser=in_gain=0.4"), "");

  const auto tmp =
      std::filesystem::temp_directory_path() / "motolii_test_radio.af";
  {
    std::ofstream out(tmp);
    out << "// Radio: lo-fi\n";
    out << "bandpass=400:2600\n";
    out << "comp=0.3\n";
  }
  EXPECT_NE(audio_fx_gst(tmp.generic_string()).find("audiochebband"),
            std::string::npos);
  EXPECT_NE(audio_fx_ffmpeg(tmp.generic_string()).find("acompressor"),
            std::string::npos);
  std::filesystem::remove(tmp);
}

}  // namespace
}  // namespace motolii
