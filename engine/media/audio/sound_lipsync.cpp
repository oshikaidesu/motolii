// Formant-band vowel & mouth openness estimator using GStreamer's cached
// GstFFTF32 across F1/F2 vocal frequency ranges (250 Hz .. 2900 Hz).
#include "media/audio/sound_lipsync.h"

#include <gst/fft/gstfftf32.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <mutex>
#include <vector>

namespace motolii {

namespace {

constexpr double kTwoPi = 6.28318530717958647692;

// Computes single-pass FFT magnitude spectrum using cached GstFFTF32 + Hann
// window (matches sound_level.cpp's transform cache).
void lipsync_fft(const float* x, int n, std::vector<double>& mags) {
  struct Made {
    GstFFTF32* transform = nullptr;
    std::vector<float> window, in;
    std::vector<GstFFTF32Complex> out;
  };
  static auto& made = *new std::map<int, Made>;
  static std::mutex one;
  std::lock_guard<std::mutex> hold(one);
  Made& m = made[n];
  if (!m.transform) {
    m.transform = gst_fft_f32_new(n, FALSE);
    m.window.resize((size_t)n);
    m.in.resize((size_t)n);
    m.out.resize((size_t)n / 2 + 1);
    const double invN = 1.0 / (double)std::max(1, n - 1);
    for (int i = 0; i < n; ++i)
      m.window[(size_t)i] =
          (float)(0.5 * (1.0 - std::cos(kTwoPi * (double)i * invN)));
  }
  for (int i = 0; i < n; ++i) m.in[(size_t)i] = x[i] * m.window[(size_t)i];
  gst_fft_f32_fft(m.transform, m.in.data(), m.out.data());
  const size_t bins = m.out.size();
  mags.resize(bins);
  const double inv = 1.0 / (double)n;
  for (size_t i = 0; i < bins; ++i)
    mags[i] = std::hypot((double)m.out[i].r, (double)m.out[i].i) * inv;
}

double band_energy(const std::vector<double>& mags, int n, int sr, double f0,
                   double f1) {
  const double df = (double)sr / (double)n;
  const int maxBin = (int)mags.size() - 1;
  const int lo = std::clamp((int)std::floor(f0 / df), 1, maxBin);
  const int hi = std::clamp((int)std::ceil(f1 / df), lo, maxBin);
  double sum = 0.0;
  for (int b = lo; b <= hi; ++b) sum += mags[(size_t)b];
  return sum / (double)(hi - lo + 1);
}

}  // namespace

LipSyncState sound_lipsync_from_wave(const float* samples, int count,
                                     int sampleRate) {
  LipSyncState st;
  if (!samples || count <= 16 || sampleRate <= 0) return st;

  double sq = 0.0;
  for (int i = 0; i < count; ++i) sq += (double)samples[i] * (double)samples[i];
  const double rms = std::sqrt(sq / (double)count);
  st.energy = std::clamp(rms * 3.2, 0.0, 1.0);
  if (rms < 0.008) return st;

  // GstFFTF32 requires an even length.
  const int n = count & ~1;
  std::vector<double> mags;
  lipsync_fft(samples, n, mags);

  // Classic F1 / F2 formant regions:
  //   /a/: F1 ~750-1000 Hz, F2 ~1150-1500 Hz
  //   /i/: F1 ~250-400 Hz,  F2 ~2100-2900 Hz
  //   /u/: F1 ~280-420 Hz,  F2 ~650-1000 Hz
  //   /e/: F1 ~450-650 Hz,  F2 ~1750-2350 Hz
  //   /o/: F1 ~450-650 Hz,  F2 ~750-1150 Hz
  const double f1Low = band_energy(mags, n, sampleRate, 260.0, 420.0);
  const double f1Mid = band_energy(mags, n, sampleRate, 450.0, 680.0);
  const double f1High = band_energy(mags, n, sampleRate, 720.0, 1080.0);
  const double f2Mid = band_energy(mags, n, sampleRate, 1150.0, 1650.0);
  const double f2High = band_energy(mags, n, sampleRate, 1800.0, 2900.0);
  const double total = f1Low + f1Mid + f1High + f2Mid + f2High + 1e-9;

  const double n1L = f1Low / total;
  const double n1M = f1Mid / total;
  const double n1H = f1High / total;
  const double n2M = f2Mid / total;
  const double n2H = f2High / total;

  double wa = (n1H * 1.4 + n2M * 1.0) * (1.0 - 0.35 * n1L);
  double wi = (n1L * 0.9 + n2H * 1.5) * (1.0 - 0.35 * n1H);
  double wu = (n1L * 1.4 + n1H * 0.45) * (1.0 - 0.65 * n2H);
  double we = (n1M * 1.0 + n2H * 1.1 + n2M * 0.4) * (1.0 - 0.3 * n1L);
  double wo = (n1M * 1.3 + n1H * 0.7) * (1.0 - 0.6 * n2H);

  wa = std::max(0.0, wa);
  wi = std::max(0.0, wi);
  wu = std::max(0.0, wu);
  we = std::max(0.0, we);
  wo = std::max(0.0, wo);

  const double wSum = wa + wi + wu + we + wo + 1e-9;
  const double gate = std::clamp((rms - 0.008) / 0.04, 0.0, 1.0);
  const double jawFactor =
      0.55 + 0.45 * std::clamp((wa + 0.75 * wo + 0.65 * we) / wSum * 2.0, 0.0,
                               1.0);
  st.open = std::clamp(st.energy * jawFactor * gate, 0.0, 1.0);

  const double amp = std::clamp(st.energy * 1.25 * gate, 0.0, 1.0);
  st.a = std::clamp((wa / wSum) * amp * 2.2, 0.0, 1.0);
  st.i = std::clamp((wi / wSum) * amp * 2.2, 0.0, 1.0);
  st.u = std::clamp((wu / wSum) * amp * 2.2, 0.0, 1.0);
  st.e = std::clamp((we / wSum) * amp * 2.2, 0.0, 1.0);
  st.o = std::clamp((wo / wSum) * amp * 2.2, 0.0, 1.0);
  return st;
}

LipSyncState sound_lipsync(const SoundRead* r, double at) {
  if (!r || at < 0.0) return {};
  constexpr int kWindow = 2048;
  float buf[kWindow] = {};
  sound_wave(r, at, buf, kWindow);
  return sound_lipsync_from_wave(buf, kWindow, sound_rate);
}

}  // namespace motolii
