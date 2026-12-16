#ifndef MOTOLII_MEDIA_SOUND_LEVEL_H_
#define MOTOLII_MEDIA_SOUND_LEVEL_H_

// Audio loudness, onset strikes, and Web Audio / ISF spectrum analysis.

#include <string>
#include <vector>

namespace motolii {

std::vector<float> sound_loudness(const char* file, double rate);

std::vector<double> sound_strikes(const std::vector<float>& db, double rate,
                                  double rise, double minInterval = 0.12,
                                  double windowSec = 0.03,
                                  float minDb = -40.f);

struct SoundRead {
  std::vector<float> wave;
  std::vector<float> left, right;
};

inline constexpr int sound_rate = 48000, sound_size = 2048, sound_rows = 60,
                     sound_history = 64, sound_bands = 512;

// Decodes asynchronously once; returns null until ready unless wait is true.
const SoundRead* sound_of(const std::string& file, bool wait = false);

void analyser_asked(const float* latest, int size, double tau, double* smooth);

void sound_wave(const SoundRead* r, double at, float* to, int n);
// channel: 0 = mono mix, 1 = left, 2 = right.
void sound_wave_channel(const SoundRead* r, int channel, double at, float* to,
                        int n);

std::vector<float> sound_raw(const SoundRead* r, bool fft, double at);
std::vector<float> sound_at(const SoundRead* r, bool fft, int wide, double at);

struct SoundAudioBands {
  float bass = 0.f;
  float low_mid = 0.f;
  float high_mid = 0.f;
  float treble = 0.f;
  float energy = 0.f;
};
SoundAudioBands sound_audio_bands(const SoundRead* r, double at);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_SOUND_LEVEL_H_
