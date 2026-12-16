#ifndef MOTOLII_MEDIA_SOUND_PLAYBACK_H_
#define MOTOLII_MEDIA_SOUND_PLAYBACK_H_

// Plays the sound of layers while the canvas plays.
// The layers that have sound are listed in Stage::sounding, the same sounds
// that an exported video mixes. Each one gets a GStreamer playbin that plays
// only the audio of its file. The playbin is sought to the position that the
// current time gives inside the layer's cut and plays at the layer's speed. It
// is paused when the canvas is stopped or the layer is not on. It is sought
// again when it strays from the position it should have, because the cut
// looped, the playhead was moved, or the clocks drifted apart. If the
// environment variable MOTOLII_MUTE is set, everything runs as usual but at
// zero volume, so that checks can run on a desktop machine without noise.

#include <gst/gst.h>

#include <chrono>
#include <map>
#include <string>
#include <vector>

#include "stage/render/render_stage.h"

namespace motolii {

// The player of one layer's sound.
struct Heard {
  GstElement* bin = nullptr;
  std::string file;
  std::string audio_fx;
  // True while the player is playing.
  bool on = false;
  // True once this player has started playing or been sought past initial preroll.
  bool started = false;
  // True once an async seek was issued; guards against re-seeking every frame
  // while GStreamer finishes flushing the previous seek.
  bool has_seeked = false;
  // True once GStreamer reported EOS for the current playback pass.
  bool eos = false;
  bool fake_sink = false;
  double eos_at = -1.0;
  // Backoff state for automatic recovery after a transient GStreamer/CoreAudio error.
  int retries = 0;
  std::chrono::steady_clock::time_point retry_after{};
  std::chrono::steady_clock::time_point seeked_at{};
  // Timestamp when an ASYNC state transition was first observed (watchdog for wedged pipelines).
  std::chrono::steady_clock::time_point async_since{};
  // Last time gst_element_query_position was polled to throttle per-frame IPC.
  std::chrono::steady_clock::time_point queried_at{};
  // Last volume applied to playbin via g_object_set; negative means unset.
  double last_volume = -1.0;
  // Last speed applied to playbin so live speed changes trigger an immediate re-seek.
  double last_speed = 0.0;
  // Previous timeline time `now` for render-hitch-immune jump detection.
  double last_now = -1.0;
  // The position in the file, in seconds, that the current time gives. It is -1
  // when the sound is not to be heard.
  double wanted = -1.0;
};

// Stops and releases the player of `h`, if it has one.
void heard_off(Heard& h);

// Pauses all active players, drains bus errors, and releases players for layers
// that are no longer registered in `s.sounding`.
void heard_pause(const Stage& s, std::map<const void*, Heard>& all);

// True only on the calling thread while heard_told() is collecting live-playback
// sound descriptors (so video_sound can skip full-duration export sampling).
bool heard_live_query(double* now = nullptr);

// Reads from the document how every layer with sound should sound now. The
// document is held only while it is read.
std::map<const void*, Stage::Sound> heard_told(Stage& s, double now = -1.0);

// Updates the players once for each frame of the live canvas. Every layer with
// sound is played at the position that the current time `now` gives, or not at
// all. `told` is the result of heard_told and `all` holds the players.
// `playing` is false when the canvas is stopped. The players are sought and
// played without holding the document, which heard_told has already read.
void heard(const std::map<const void*, Stage::Sound>& told,
           std::map<const void*, Heard>& all, double now, bool playing,
           double playback_rate = 1.0);

// Renders all active sounds offline through the same GStreamer DSP
// (`audio_fx_gst`) and clip/loop/reverse/volume math as live preview, mixing
// into a stereo 16-bit PCM WAV at `out_wav_path`. Returns false when no layer
// produces audio or writing fails.
bool audio_render_wav(const std::vector<Stage::Sound>& sounds,
                      double duration_seconds,
                      const std::string& out_wav_path,
                      int sample_rate = 48000);
// Encodes a WAV file to MP3 using GStreamer lamemp3enc via C API (no shell).
bool audio_encode_mp3(const std::string& wav_path, const std::string& mp3_path);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_SOUND_PLAYBACK_H_
