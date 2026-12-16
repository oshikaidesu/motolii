#ifndef MOTOLII_MEDIA_SOUND_LIPSYNC_H_
#define MOTOLII_MEDIA_SOUND_LIPSYNC_H_

// Offline formant-band audio lip-sync analyzer returning mouth openness and
// Japanese/universal 5-vowel (a/i/u/e/o) weights at any playback timestamp.

#include "media/audio/sound_level.h"

namespace motolii {

struct LipSyncState {
  double open = 0.0;    // overall mouth openness (0..1)
  double a = 0.0;       // /a/ weight (0..1)
  double i = 0.0;       // /i/ weight (0..1)
  double u = 0.0;       // /u/ weight (0..1)
  double e = 0.0;       // /e/ weight (0..1)
  double o = 0.0;       // /o/ weight (0..1)
  double energy = 0.0;  // normalized RMS energy (0..1)
};

// Analyzes mono PCM samples in [-1, 1] at `sampleRate` Hz.
LipSyncState sound_lipsync_from_wave(const float* samples, int count,
                                     int sampleRate = sound_rate);

// Evaluates lip-sync vowel weights for decoded SoundRead `r` at second `at`.
LipSyncState sound_lipsync(const SoundRead* r, double at);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_SOUND_LIPSYNC_H_
