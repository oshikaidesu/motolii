// Runtime dlopen shim compiled into libmotolii to forward media calls to mod_media.
#include <algorithm>
#include <atomic>
#include <cstddef>
#include <iterator>
#include <memory>
#include <mutex>
#include <string>

#include "base/dynamic_module.h"
#include "base/runtime_errors.h"
#include "gpu/dawn_host.h"
#include "media/media_module_abi.h"

namespace motolii {
namespace {

bool all_media_ops_present(const MotoliiMediaOps& o) {
  const bool ok[] = {
      o.bind_dawn_procs != nullptr,
      o.video_prewarm_probes != nullptr,
      o.video_probe_duration != nullptr,
      o.video != nullptr,
      o.video_off != nullptr,
      o.key_own != nullptr,
      o.video_at != nullptr,
      o.film_read_close != nullptr,
      o.film_read_open != nullptr,
      o.film_read_next != nullptr,
      o.film_read_at != nullptr,
      o.sound_loudness != nullptr,
      o.sound_strikes != nullptr,
      o.sound_of != nullptr,
      o.analyser_asked != nullptr,
      o.sound_wave != nullptr,
      o.sound_wave_channel != nullptr,
      o.sound_raw != nullptr,
      o.sound_at != nullptr,
      o.sound_audio_bands != nullptr,
      o.heard_off != nullptr,
      o.heard_pause != nullptr,
      o.heard_live_query != nullptr,
      o.heard_told != nullptr,
      o.heard != nullptr,
      o.audio_render_wav != nullptr,
      o.audio_encode_mp3 != nullptr,
      o.cv_track_frames != nullptr,
      o.cv_trace_contours != nullptr,
      o.cv_motion_flow != nullptr,
      o.video_flash_check != nullptr,
      o.mosh_file != nullptr,
      o.thumbnail_at != nullptr,
      o.media_probe_info != nullptr,
      o.live_midi_ensure_started != nullptr,
      o.midi_events != nullptr,
      o.midi_keys != nullptr,
      o.midi_bpm != nullptr,
      o.midi_spacing != nullptr,
      o.midi_of != nullptr,
      o.midi_copies != nullptr,
      o.sound_lipsync_from_wave != nullptr,
      o.sound_lipsync != nullptr,
      o.subtitles_format != nullptr,
      o.subtitles_as_ass != nullptr,
      o.subtitles_new != nullptr,
      o.subtitles_delete != nullptr,
      o.subtitles_read != nullptr,
      o.subtitles_width != nullptr,
      o.subtitles_height != nullptr,
      o.subtitles_at != nullptr,
  };
  constexpr size_t kOpSlots =
      (sizeof(MotoliiMediaOps) -
       offsetof(MotoliiMediaOps, bind_dawn_procs)) /
      sizeof(void (*)());
  static_assert(std::size(ok) == kOpSlots,
                "all_media_ops_present must cover every MotoliiMediaOps slot");
  return std::all_of(std::begin(ok), std::end(ok), [](bool v) { return v; });
}

const MotoliiMediaOps* media_ops() {
  static std::atomic<const MotoliiMediaOps*> cached{nullptr};
  if (const MotoliiMediaOps* ops = cached.load(std::memory_order_acquire))
    return ops;
  static std::mutex mu;
  std::lock_guard<std::mutex> hold(mu);
  if (const MotoliiMediaOps* ops = cached.load(std::memory_order_relaxed))
    return ops;
  std::string err;
  void* sym =
      load_dynamic_module_symbol("media", "motolii_mod_media_ops", &err);
  if (!sym) {
    report_runtime_error("mod_media", err.empty() ? "symbol missing" : err);
    return nullptr;
  }
  auto fn = reinterpret_cast<MotoliiModMediaOpsFn>(sym);
  const MotoliiMediaOps* loaded = fn ? fn() : nullptr;
  if (!loaded || loaded->abi_version != kMotoliiMediaAbiVersion ||
      loaded->abi_size != sizeof(MotoliiMediaOps) ||
      !all_media_ops_present(*loaded)) {
    report_runtime_error("mod_media", "ABI version or table mismatch");
    return nullptr;
  }
  loaded->bind_dawn_procs(motolii_dawn_proc_table());
  cached.store(loaded, std::memory_order_release);
  return loaded;
}

}  // namespace

// Video layer
void video_prewarm_probes(const std::vector<std::string>& files) {
  if (const auto* o = media_ops()) o->video_prewarm_probes(files);
}
double video_probe_duration(const char* file) {
  const auto* o = media_ops();
  return o ? o->video_probe_duration(file) : 0.0;
}
Video* video(Stage& s, const char* file, const filament::math::mat4f& place,
             float high, float from, float to, float speed, const char* lay,
             bool lit, const std::string& wear) {
  const auto* o = media_ops();
  if (!o) {
    video_trouble.store("media module unavailable", std::memory_order_relaxed);
    return nullptr;
  }
  return o->video(s, file, place, high, from, to, speed, lay, lit, wear);
}
void video_off(Stage& s, Video* v) {
  if (const auto* o = media_ops()) o->video_off(s, v);
}
void key_own(Video* v, bool always) {
  if (const auto* o = media_ops()) o->key_own(v, always);
}
void video_at(Stage& s, Video* v, float seconds) {
  if (const auto* o = media_ops()) o->video_at(s, v, seconds);
}

// FilmRead
FilmRead::~FilmRead() {
  if (!reader && !out) return;
  if (const auto* o = media_ops()) o->film_read_close(this);
}
bool FilmRead::open(const std::string& file, int wide) {
  const auto* o = media_ops();
  return o ? o->film_read_open(this, file, wide) : false;
}
bool FilmRead::next() {
  const auto* o = media_ops();
  return o ? o->film_read_next(this) : false;
}
bool FilmRead::at(double seconds) {
  const auto* o = media_ops();
  return o ? o->film_read_at(this, seconds) : false;
}

// Sound level
std::vector<float> sound_loudness(const char* file, double rate) {
  const auto* o = media_ops();
  return o ? o->sound_loudness(file, rate) : std::vector<float>{};
}
std::vector<double> sound_strikes(const std::vector<float>& db, double rate,
                                  double rise, double minInterval,
                                  double windowSec, float minDb) {
  const auto* o = media_ops();
  return o ? o->sound_strikes(db, rate, rise, minInterval, windowSec, minDb)
           : std::vector<double>{};
}
const SoundRead* sound_of(const std::string& file, bool wait) {
  const auto* o = media_ops();
  return o ? o->sound_of(file, wait) : nullptr;
}
void analyser_asked(const float* latest, int size, double tau, double* smooth) {
  if (const auto* o = media_ops()) o->analyser_asked(latest, size, tau, smooth);
}
void sound_wave(const SoundRead* r, double at, float* to, int n) {
  if (const auto* o = media_ops())
    o->sound_wave(r, at, to, n);
  else if (to && n > 0)
    std::fill_n(to, n, 0.f);
}
void sound_wave_channel(const SoundRead* r, int channel, double at, float* to,
                        int n) {
  if (const auto* o = media_ops())
    o->sound_wave_channel(r, channel, at, to, n);
  else if (to && n > 0)
    std::fill_n(to, n, 0.f);
}
std::vector<float> sound_raw(const SoundRead* r, bool fft, double at) {
  const auto* o = media_ops();
  return o ? o->sound_raw(r, fft, at) : std::vector<float>{};
}
std::vector<float> sound_at(const SoundRead* r, bool fft, int wide, double at) {
  const auto* o = media_ops();
  return o ? o->sound_at(r, fft, wide, at) : std::vector<float>{};
}
SoundAudioBands sound_audio_bands(const SoundRead* r, double at) {
  const auto* o = media_ops();
  return o ? o->sound_audio_bands(r, at) : SoundAudioBands{};
}

// Sound playback
void heard_off(Heard& h) {
  if (const auto* o = media_ops()) o->heard_off(h);
}
void heard_pause(const Stage& s, std::map<const void*, Heard>& all) {
  if (all.empty()) return;
  if (const auto* o = media_ops()) o->heard_pause(s, all);
}
bool heard_live_query(double* now) {
  const auto* o = media_ops();
  return o ? o->heard_live_query(now) : false;
}
std::map<const void*, Stage::Sound> heard_told(Stage& s, double now) {
  const auto* o = media_ops();
  return o ? o->heard_told(s, now) : std::map<const void*, Stage::Sound>{};
}
void heard(const std::map<const void*, Stage::Sound>& told,
           std::map<const void*, Heard>& all, double now, bool playing,
           double playback_rate) {
  if (const auto* o = media_ops())
    o->heard(told, all, now, playing, playback_rate);
}
bool audio_render_wav(const std::vector<Stage::Sound>& sounds,
                      double duration_seconds, const std::string& out_wav_path,
                      int sample_rate) {
  const auto* o = media_ops();
  return o ? o->audio_render_wav(sounds, duration_seconds, out_wav_path,
                                 sample_rate)
           : false;
}
bool audio_encode_mp3(const std::string& wav_path,
                      const std::string& mp3_path) {
  const auto* o = media_ops();
  return o ? o->audio_encode_mp3(wav_path, mp3_path) : false;
}

// Video CV / Flash / Datamosh / Probe
CvTrackResult cv_track_frames(const uint8_t* rgbaRef, const uint8_t* rgbaCur,
                              int w, int h) {
  const auto* o = media_ops();
  return o ? o->cv_track_frames(rgbaRef, rgbaCur, w, h) : CvTrackResult{};
}
CvContoursResult cv_trace_contours(const uint8_t* rgba, int w, int h,
                                   double threshold, double epsilon) {
  const auto* o = media_ops();
  return o ? o->cv_trace_contours(rgba, w, h, threshold, epsilon)
           : CvContoursResult{};
}
CvFlowGrid cv_motion_flow(const uint8_t* rgbaPrev, const uint8_t* rgbaCur,
                          int w, int h, int cols, int rows) {
  const auto* o = media_ops();
  return o ? o->cv_motion_flow(rgbaPrev, rgbaCur, w, h, cols, rows)
           : CvFlowGrid{};
}
const char* video_flash_check(const char* film, const char* folder) {
  const auto* o = media_ops();
  return o ? o->video_flash_check(film, folder) : "";
}
std::string mosh_file(const std::string& film, double at,
                      const std::string& with) {
  const auto* o = media_ops();
  return o ? o->mosh_file(film, at, with) : std::string{};
}
int thumbnail_at(const char* video, const char* png, int wide, double fraction,
                 double seconds) {
  const auto* o = media_ops();
  return o ? o->thumbnail_at(video, png, wide, fraction, seconds) : 0;
}
std::string media_probe_info(const char* file) {
  const auto* o = media_ops();
  return o ? o->media_probe_info(file) : std::string{};
}

// Live MIDI
bool live_midi_ensure_started() {
  const auto* o = media_ops();
  return o ? o->live_midi_ensure_started() : false;
}

// MIDI notes & lip-sync
std::vector<MidiEvent> midi_events(const char* file) {
  const auto* o = media_ops();
  return o ? o->midi_events(file) : std::vector<MidiEvent>{};
}
std::map<double, double> midi_keys(const std::vector<MidiEvent>& events,
                                   const std::string& kind, int channel) {
  const auto* o = media_ops();
  return o ? o->midi_keys(events, kind, channel) : std::map<double, double>{};
}
double midi_bpm(const char* file) {
  const auto* o = media_ops();
  return o ? o->midi_bpm(file) : 120.0;
}
double midi_spacing(const std::vector<MidiEvent>& events) {
  const auto* o = media_ops();
  return o ? o->midi_spacing(events) : 0.0;
}
const std::vector<MidiNote>& midi_of(const std::string& file) {
  static const std::vector<MidiNote> kEmpty;
  const auto* o = media_ops();
  return o ? o->midi_of(file) : kEmpty;
}
std::vector<ScriptCopy> midi_copies(const std::vector<MidiNote>& notes, int n,
                                    double t, double unit, double roll) {
  const auto* o = media_ops();
  return o ? o->midi_copies(notes, n, t, unit, roll)
           : std::vector<ScriptCopy>{};
}
LipSyncState sound_lipsync_from_wave(const float* samples, int count,
                                     int sampleRate) {
  const auto* o = media_ops();
  return o ? o->sound_lipsync_from_wave(samples, count, sampleRate)
           : LipSyncState{};
}
LipSyncState sound_lipsync(const SoundRead* r, double at) {
  const auto* o = media_ops();
  return o ? o->sound_lipsync(r, at) : LipSyncState{};
}

// Subtitles
std::string subtitles_format(const std::string& text) {
  const auto* o = media_ops();
  return o ? o->subtitles_format(text) : std::string{};
}
std::string subtitles_as_ass(const std::string& text) {
  const auto* o = media_ops();
  return o ? o->subtitles_as_ass(text) : std::string{};
}

struct Subtitles::Own {
  void* impl = nullptr;
  void (*del)(void*) = nullptr;
  ~Own() {
    if (impl && del) del(impl);
  }
};

Subtitles::Subtitles(const std::string& text) : own(std::make_unique<Own>()) {
  if (const auto* o = media_ops()) {
    own->impl = o->subtitles_new(text);
    own->del = o->subtitles_delete;
  }
}
Subtitles::~Subtitles() = default;
bool Subtitles::read() const {
  const auto* o = media_ops();
  return o && own->impl ? o->subtitles_read(own->impl) : false;
}
int Subtitles::width() const {
  const auto* o = media_ops();
  return o && own->impl ? o->subtitles_width(own->impl) : 384;
}
int Subtitles::height() const {
  const auto* o = media_ops();
  return o && own->impl ? o->subtitles_height(own->impl) : 288;
}
Subtitles::Frame Subtitles::at(long long ms, double scale) const {
  const auto* o = media_ops();
  return o && own->impl ? o->subtitles_at(own->impl, ms, scale)
                        : Subtitles::Frame{};
}

}  // namespace motolii
