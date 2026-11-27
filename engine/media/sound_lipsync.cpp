// Formant-band vowel & mouth openness estimator using Goertzel probes across
// F1/F2 vocal frequency ranges (250 Hz .. 3200 Hz).
#include "media/sound_lipsync.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace motolii {

namespace {

constexpr double kTwoPi = 6.28318530717958647692;

// Measures spectral magnitude at target frequency `hz` over Hann-windowed PCM.
double goertzel_mag(const float* x, int n, int sr, double hz) {
  if (!x || n <= 0 || sr <= 0 || hz <= 0.0 || hz >= 0.5 * (double)sr)
    return 0.0;
  const double omega = kTwoPi * hz / (double)sr;
  const double coeff = 2.0 * std::cos(omega);
  double q0 = 0.0, q1 = 0.0, q2 = 0.0;
  const double invN = 1.0 / (double)std::max(1, n - 1);
  for (int i = 0; i < n; ++i) {
    const double w = 0.5 * (1.0 - std::cos(kTwoPi * (double)i * invN));
    q0 = coeff * q1 - q2 + (double)x[i] * w;
    q2 = q1;
    q1 = q0;
  }
  const double power = std::max(0.0, q1 * q1 + q2 * q2 - coeff * q1 * q2);
  return std::sqrt(power) / (double)n;
}

double band_energy(const float* x, int n, int sr, double f0, double f1) {
  const double fm = 0.5 * (f0 + f1);
  return (goertzel_mag(x, n, sr, f0) + goertzel_mag(x, n, sr, fm) +
          goertzel_mag(x, n, sr, f1)) /
         3.0;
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

  // Classic F1 / F2 formant regions:
  //   /a/: F1 ~750-1000 Hz, F2 ~1150-1500 Hz
  //   /i/: F1 ~250-400 Hz,  F2 ~2100-2900 Hz
  //   /u/: F1 ~280-420 Hz,  F2 ~650-1000 Hz
  //   /e/: F1 ~450-650 Hz,  F2 ~1750-2350 Hz
  //   /o/: F1 ~450-650 Hz,  F2 ~750-1150 Hz
  const double f1Low = band_energy(samples, count, sampleRate, 260.0, 420.0);
  const double f1Mid = band_energy(samples, count, sampleRate, 450.0, 680.0);
  const double f1High = band_energy(samples, count, sampleRate, 720.0, 1080.0);
  const double f2Mid = band_energy(samples, count, sampleRate, 1150.0, 1650.0);
  const double f2High = band_energy(samples, count, sampleRate, 1800.0, 2900.0);
  const double total = f1Low + f1Mid + f1High + f2Mid + f2High + 1e-9;

  const double n1L = f1Low / total;
  const double n1M = f1Mid / total;
  const double n1H = f1High / total;
  const double n2M = f2Mid / total;
  const double n2H = f2High / total;

  // Raw affinities combining expected F1 and F2 band presence.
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
  // Openness increases for wide-jaw vowels (/a/, /e/, /o/) and overall energy.
  const double jawFactor =
      0.55 + 0.45 * std::clamp((wa + 0.75 * wo + 0.65 * we) / wSum * 2.0, 0.0, 1.0);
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
  // ~42 ms analysis window at 48 kHz gives crisp frame-accurate formant capture.
  constexpr int kWindow = 2048;
  float buf[kWindow] = {};
  sound_wave(r, at, buf, kWindow);
  return sound_lipsync_from_wave(buf, kWindow, sound_rate);
}

}  // namespace motolii
