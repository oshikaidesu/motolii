#include <gtest/gtest.h>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <vector>

#include "media/audio_fx.h"
#include "media/sound_playback.h"

namespace motolii {
namespace {

void write_u16_le(uint8_t* p, uint16_t v) {
  p[0] = (uint8_t)(v & 0xFFu);
  p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

void write_u32_le(uint8_t* p, uint32_t v) {
  p[0] = (uint8_t)(v & 0xFFu);
  p[1] = (uint8_t)((v >> 8) & 0xFFu);
  p[2] = (uint8_t)((v >> 16) & 0xFFu);
  p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

uint16_t read_u16_le(const uint8_t* p) {
  return (uint16_t)p[0] | (uint16_t)((uint16_t)p[1] << 8);
}

uint32_t read_u32_le(const uint8_t* p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}

bool write_sine_wav(const std::filesystem::path& path, int sampleRate,
                    double seconds, double freqHz) {
  const uint32_t frames = (uint32_t)std::llround(seconds * sampleRate);
  const uint32_t dataBytes = frames * 4u;
  uint8_t hdr[44] = {};
  std::memcpy(hdr + 0, "RIFF", 4);
  write_u32_le(hdr + 4, 36u + dataBytes);
  std::memcpy(hdr + 8, "WAVE", 4);
  std::memcpy(hdr + 12, "fmt ", 4);
  write_u32_le(hdr + 16, 16u);
  write_u16_le(hdr + 20, 1u);
  write_u16_le(hdr + 22, 2u);
  write_u32_le(hdr + 24, (uint32_t)sampleRate);
  write_u32_le(hdr + 28, (uint32_t)sampleRate * 4u);
  write_u16_le(hdr + 32, 4u);
  write_u16_le(hdr + 34, 16u);
  std::memcpy(hdr + 36, "data", 4);
  write_u32_le(hdr + 40, dataBytes);

  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  if (!out) return false;
  out.write((const char*)hdr, sizeof hdr);
  std::vector<uint8_t> pcm(dataBytes);
  for (uint32_t i = 0; i < frames; ++i) {
    const double s =
        0.5 * std::sin(2.0 * 3.14159265358979323846 * freqHz * i / sampleRate);
    const int16_t v = (int16_t)std::lround(s * 32767.0);
    write_u16_le(pcm.data() + i * 4u, (uint16_t)v);
    write_u16_le(pcm.data() + i * 4u + 2u, (uint16_t)v);
  }
  out.write((const char*)pcm.data(), (std::streamsize)pcm.size());
  return out.good();
}

TEST(AudioFx, CompilesPortableChainToGStreamer) {
  const std::string spec =
      "highpass=300 lowpass=2800 echo=180:0.35 reverb=0.6:0.3 eq=3:-2:1";
  const std::string gst = audio_fx_gst(spec);
  EXPECT_NE(gst.find("audiocheblimit mode=high-pass cutoff=300"),
            std::string::npos);
  EXPECT_NE(gst.find("audiocheblimit mode=low-pass cutoff=2800"),
            std::string::npos);
  EXPECT_NE(gst.find("audioecho"), std::string::npos);
  EXPECT_NE(gst.find("freeverb"), std::string::npos);
  EXPECT_NE(gst.find("equalizer-3bands"), std::string::npos);
}

TEST(AudioFx, SupportsRawGstEscapeHatchAndAfPresetFiles) {
  EXPECT_EQ(audio_fx_gst("gst:freeverb room-size=0.9"),
            "freeverb room-size=0.9");
  EXPECT_EQ(audio_fx_gst(""), "");

  const auto tmp =
      std::filesystem::temp_directory_path() / "motolii_test_radio.af";
  struct RemoveGuard {
    std::filesystem::path p;
    ~RemoveGuard() {
      std::error_code ec;
      std::filesystem::remove(p, ec);
    }
  } guard{tmp};
  {
    std::ofstream out(tmp);
    out << "// Radio: lo-fi\n";
    out << "bandpass=400:2600\n";
    out << "comp=0.3\n";
  }
  const std::string compiled = audio_fx_gst(tmp.generic_string());
  EXPECT_NE(compiled.find("audiochebband"), std::string::npos);
  EXPECT_NE(compiled.find("audiodynamic"), std::string::npos);
}

TEST(AudioFx, RendersWavOfflineThroughGStreamerDspAndVolumeKeyframes) {
  const auto dir = std::filesystem::temp_directory_path();
  const auto srcWav = dir / "motolii_test_sine_src.wav";
  const auto outWav = dir / "motolii_test_sine_out.wav";
  struct Cleanup {
    std::filesystem::path a, b;
    ~Cleanup() {
      std::error_code ec;
      std::filesystem::remove(a, ec);
      std::filesystem::remove(b, ec);
    }
  } cleanup{srcWav, outWav};

  ASSERT_TRUE(write_sine_wav(srcWav, 48000, 1.0, 440.0));

  Stage::Sound s{srcWav.generic_string(), 0.0, 1.0, 1.0, 0.0, 0.0, 1.0};
  s.audio_fx = "highpass=200 echo=100:0.4 reverb=0.6:0.3";
  s.loud.resize(31);
  for (size_t i = 0; i < s.loud.size(); ++i)
    s.loud[i] = 0.25f + 0.65f * ((float)i / 30.0f);

  ASSERT_TRUE(audio_render_wav({s}, 1.0, outWav.generic_string(), 48000));

  std::ifstream in(outWav, std::ios::binary | std::ios::ate);
  ASSERT_TRUE(in.good());
  const std::streamsize size = in.tellg();
  ASSERT_EQ(size, 44 + 48000 * 4);
  in.seekg(0);
  std::vector<uint8_t> bytes((size_t)size);
  ASSERT_TRUE(in.read((char*)bytes.data(), size).good());

  EXPECT_EQ(std::memcmp(bytes.data() + 0, "RIFF", 4), 0);
  EXPECT_EQ(std::memcmp(bytes.data() + 8, "WAVE", 4), 0);
  EXPECT_EQ(std::memcmp(bytes.data() + 12, "fmt ", 4), 0);
  EXPECT_EQ(std::memcmp(bytes.data() + 36, "data", 4), 0);
  EXPECT_EQ(read_u16_le(bytes.data() + 20), 1u);
  EXPECT_EQ(read_u16_le(bytes.data() + 22), 2u);
  EXPECT_EQ(read_u32_le(bytes.data() + 24), 48000u);
  EXPECT_EQ(read_u16_le(bytes.data() + 34), 16u);
  EXPECT_EQ(read_u32_le(bytes.data() + 40), 48000u * 4u);

  int peak = 0;
  for (size_t i = 44; i + 1 < bytes.size(); i += 2) {
    const int16_t sample = (int16_t)read_u16_le(bytes.data() + i);
    peak = std::max(peak, std::abs((int)sample));
  }
  EXPECT_GT(peak, 500);

  // Frozen speed (0) or empty sound list returns false.
  Stage::Sound frozen = s;
  frozen.speed = 0.0;
  EXPECT_FALSE(audio_render_wav({frozen}, 1.0, outWav.generic_string(), 48000));
  EXPECT_FALSE(audio_render_wav({}, 1.0, outWav.generic_string(), 48000));
}

}  // namespace
}  // namespace motolii
