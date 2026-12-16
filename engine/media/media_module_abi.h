#ifndef MOTOLII_MEDIA_MEDIA_MODULE_ABI_H_
#define MOTOLII_MEDIA_MEDIA_MODULE_ABI_H_
// Function table exported by mod_media.dylib for libmotolii dynamic loading.

#include <cstddef>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "community/subtitles/subtitles.h"
#include "media/midi/live_input.h"
#include "media/media_probe.h"
#include "media/midi/midi_notes.h"
#include "media/audio/sound_level.h"
#include "media/audio/sound_lipsync.h"
#include "media/audio/sound_playback.h"
#include "media/video/video_cv.h"
#include "media/video/video_datamosh.h"
#include "media/video/video_flash_check.h"
#include "media/video/video_frames_for_scripts.h"
#include "media/video/video_layer.h"

namespace motolii {

inline constexpr uint32_t kMotoliiMediaAbiVersion = 2;

struct MotoliiMediaOps {
  uint32_t abi_version;
  size_t abi_size;
  void (*bind_dawn_procs)(const void* proc_table);

  // Video layer
  void (*video_prewarm_probes)(const std::vector<std::string>& files);
  double (*video_probe_duration)(const char* file);
  Video* (*video)(Stage& s, const char* file, const filament::math::mat4f& place,
                  float high, float from, float to, float speed, const char* lay,
                  bool lit, const std::string& wear);
  void (*video_off)(Stage& s, Video* v);
  void (*key_own)(Video* v, bool always);
  void (*video_at)(Stage& s, Video* v, float seconds);

  // FilmRead
  void (*film_read_close)(FilmRead* fr);
  bool (*film_read_open)(FilmRead* fr, const std::string& file, int wide);
  bool (*film_read_next)(FilmRead* fr);
  bool (*film_read_at)(FilmRead* fr, double seconds);

  // Sound level
  std::vector<float> (*sound_loudness)(const char* file, double rate);
  std::vector<double> (*sound_strikes)(const std::vector<float>& db, double rate,
                                       double rise, double minInterval,
                                       double windowSec, float minDb);
  const SoundRead* (*sound_of)(const std::string& file, bool wait);
  void (*analyser_asked)(const float* latest, int size, double tau,
                         double* smooth);
  void (*sound_wave)(const SoundRead* r, double at, float* to, int n);
  void (*sound_wave_channel)(const SoundRead* r, int channel, double at,
                             float* to, int n);
  std::vector<float> (*sound_raw)(const SoundRead* r, bool fft, double at);
  std::vector<float> (*sound_at)(const SoundRead* r, bool fft, int wide,
                                 double at);
  SoundAudioBands (*sound_audio_bands)(const SoundRead* r, double at);

  // Sound playback
  void (*heard_off)(Heard& h);
  void (*heard_pause)(const Stage& s, std::map<const void*, Heard>& all);
  bool (*heard_live_query)(double* now);
  std::map<const void*, Stage::Sound> (*heard_told)(Stage& s, double now);
  void (*heard)(const std::map<const void*, Stage::Sound>& told,
                std::map<const void*, Heard>& all, double now, bool playing,
                double playback_rate);
  bool (*audio_render_wav)(const std::vector<Stage::Sound>& sounds,
                           double duration_seconds,
                           const std::string& out_wav_path, int sample_rate);
  bool (*audio_encode_mp3)(const std::string& wav_path,
                           const std::string& mp3_path);

  // Video CV / Flash / Datamosh / Probe
  CvTrackResult (*cv_track_frames)(const uint8_t* rgbaRef,
                                   const uint8_t* rgbaCur, int w, int h);
  CvContoursResult (*cv_trace_contours)(const uint8_t* rgba, int w, int h,
                                        double threshold, double epsilon);
  CvFlowGrid (*cv_motion_flow)(const uint8_t* rgbaPrev, const uint8_t* rgbaCur,
                               int w, int h, int cols, int rows);
  const char* (*video_flash_check)(const char* film, const char* folder);
  std::string (*mosh_file)(const std::string& film, double at,
                           const std::string& with);
  int (*thumbnail_at)(const char* video, const char* png, int wide,
                      double fraction, double seconds);
  std::string (*media_probe_info)(const char* file);

  // Live MIDI
  bool (*live_midi_ensure_started)();

  // MIDI notes & lip-sync
  std::vector<MidiEvent> (*midi_events)(const char* file);
  std::map<double, double> (*midi_keys)(const std::vector<MidiEvent>& events,
                                        const std::string& kind, int channel);
  double (*midi_bpm)(const char* file);
  double (*midi_spacing)(const std::vector<MidiEvent>& events);
  const std::vector<MidiNote>& (*midi_of)(const std::string& file);
  std::vector<ScriptCopy> (*midi_copies)(const std::vector<MidiNote>& notes,
                                         int n, double t, double unit,
                                         double roll);
  LipSyncState (*sound_lipsync_from_wave)(const float* samples, int count,
                                          int sampleRate);
  LipSyncState (*sound_lipsync)(const SoundRead* r, double at);

  // Subtitles (FFmpeg + libass)
  std::string (*subtitles_format)(const std::string& text);
  std::string (*subtitles_as_ass)(const std::string& text);
  void* (*subtitles_new)(const std::string& text);
  void (*subtitles_delete)(void* p);
  bool (*subtitles_read)(const void* p);
  int (*subtitles_width)(const void* p);
  int (*subtitles_height)(const void* p);
  Subtitles::Frame (*subtitles_at)(const void* p, long long ms, double scale);
};

using MotoliiModMediaOpsFn = const MotoliiMediaOps* (*)();

}  // namespace motolii

#endif  // MOTOLII_MEDIA_MEDIA_MODULE_ABI_H_
