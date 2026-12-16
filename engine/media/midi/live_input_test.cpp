#include <gtest/gtest.h>

#include <cmath>
#include <cstring>
#include <vector>

#include "media/midi/live_input.h"
#include "media/audio/sound_lipsync.h"

namespace motolii {
namespace {

void append_osc_str(std::vector<uint8_t>& buf, const std::string& s) {
  buf.insert(buf.end(), s.begin(), s.end());
  buf.push_back(0);
  while (buf.size() % 4 != 0) buf.push_back(0);
}

void append_be32(std::vector<uint8_t>& buf, uint32_t v) {
  buf.push_back((uint8_t)((v >> 24) & 0xFF));
  buf.push_back((uint8_t)((v >> 16) & 0xFF));
  buf.push_back((uint8_t)((v >> 8) & 0xFF));
  buf.push_back((uint8_t)(v & 0xFF));
}

void append_be_float(std::vector<uint8_t>& buf, float f) {
  uint32_t bits = 0;
  std::memcpy(&bits, &f, sizeof(float));
  append_be32(buf, bits);
}

TEST(LiveInput, ParsesOscMessageAndBundle) {
  osc_clear();
  std::vector<uint8_t> msg;
  append_osc_str(msg, "/vj/fader");
  append_osc_str(msg, ",fisT");
  append_be_float(msg, 0.75f);
  append_be32(msg, 42u);
  append_osc_str(msg, "hello");
  ASSERT_TRUE(osc_parse_packet(msg.data(), msg.size()));
  EXPECT_NEAR(osc_get("/vj/fader"), 0.75, 1e-5);
  const auto vec = osc_vec("/vj/fader");
  ASSERT_EQ(vec.size(), 3u);
  EXPECT_NEAR(vec[0], 0.75, 1e-5);
  EXPECT_DOUBLE_EQ(vec[1], 42.0);
  EXPECT_DOUBLE_EQ(vec[2], 1.0);
  EXPECT_EQ(osc_text("/vj/fader"), "hello");

  // Build an OSC #bundle containing two messages.
  std::vector<uint8_t> m1, m2;
  append_osc_str(m1, "/x");
  append_osc_str(m1, ",f");
  append_be_float(m1, 0.25f);
  append_osc_str(m2, "/y");
  append_osc_str(m2, ",f");
  append_be_float(m2, 0.9f);

  std::vector<uint8_t> bundle;
  append_osc_str(bundle, "#bundle");
  append_be32(bundle, 0);
  append_be32(bundle, 1);
  append_be32(bundle, (uint32_t)m1.size());
  bundle.insert(bundle.end(), m1.begin(), m1.end());
  append_be32(bundle, (uint32_t)m2.size());
  bundle.insert(bundle.end(), m2.begin(), m2.end());

  ASSERT_TRUE(osc_parse_packet(bundle.data(), bundle.size()));
  EXPECT_NEAR(osc_get("/x"), 0.25, 1e-5);
  EXPECT_NEAR(osc_get("/y"), 0.9, 1e-5);
  EXPECT_GE(osc_keys().size(), 3u);
}

TEST(LiveInput, TracksLiveMidiNotesCcAndBend) {
  live_midi_clear();
  // Channel 0 Note On C4 (60) vel 100
  live_midi_inject_message(0x90, 60, 100);
  // Channel 0 CC 1 (Mod Wheel) = 64
  live_midi_inject_message(0xB0, 1, 64);
  // Channel 0 Pitch Bend max (16383 => lsb=127, msb=127)
  live_midi_inject_message(0xE0, 127, 127);

  auto st = live_midi_read(0);
  EXPECT_EQ(st.pitch, 60);
  EXPECT_NEAR(st.velocity, 100.0 / 127.0, 1e-5);
  EXPECT_DOUBLE_EQ(st.gate, 1.0);
  EXPECT_NEAR(st.cc[1], 64.0 / 127.0, 1e-5);
  EXPECT_GT(st.bend, 0.99);
  EXPECT_EQ(st.notes.size(), 1u);

  // Other channel stays empty.
  EXPECT_DOUBLE_EQ(live_midi_read(1).gate, 0.0);

  // Note Off releases gate.
  live_midi_inject_message(0x80, 60, 0);
  st = live_midi_read(0);
  EXPECT_DOUBLE_EQ(st.gate, 0.0);
  EXPECT_TRUE(st.notes.empty());
}

TEST(LipSync, DistinguishesSilenceAndVowels) {
  constexpr int kN = 2048;
  constexpr int kSr = 48000;
  std::vector<float> silent(kN, 0.f);
  const LipSyncState s0 = sound_lipsync_from_wave(silent.data(), kN, kSr);
  EXPECT_DOUBLE_EQ(s0.open, 0.0);
  EXPECT_DOUBLE_EQ(s0.energy, 0.0);

  // Synthetic /a/ (F1=850 Hz + F2=1350 Hz) vs /i/ (F1=320 Hz + F2=2400 Hz).
  std::vector<float> waveA(kN), waveI(kN);
  constexpr double kTwoPi = 6.28318530717958647692;
  for (int i = 0; i < kN; ++i) {
    const double t = (double)i / (double)kSr;
    waveA[i] = (float)(0.45 * std::sin(kTwoPi * 850.0 * t) +
                       0.35 * std::sin(kTwoPi * 1350.0 * t));
    waveI[i] = (float)(0.45 * std::sin(kTwoPi * 320.0 * t) +
                       0.35 * std::sin(kTwoPi * 2400.0 * t));
  }
  const LipSyncState sa = sound_lipsync_from_wave(waveA.data(), kN, kSr);
  const LipSyncState si = sound_lipsync_from_wave(waveI.data(), kN, kSr);
  EXPECT_GT(sa.open, 0.3);
  EXPECT_GT(sa.a, sa.i);
  EXPECT_GT(si.i, si.a);
}

}  // namespace
}  // namespace motolii
