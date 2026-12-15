// Dynamic module entry point compiled only into mod_media.dylib.
#include <dawn/dawn_proc.h>
#include <dawn/dawn_proc_table.h>

#include "base/dynamic_module.h"
#include "media/media_module_abi.h"

namespace motolii {
namespace {

void bind_dawn_procs_impl(const void* proc_table) {
  if (proc_table)
    dawnProcSetProcs(static_cast<const DawnProcTable*>(proc_table));
}

void tr_film_read_close(FilmRead* fr) { film_read_close_impl(fr); }
bool tr_film_read_open(FilmRead* fr, const std::string& file, int wide) {
  return fr ? fr->open(file, wide) : false;
}
bool tr_film_read_next(FilmRead* fr) { return fr ? fr->next() : false; }
bool tr_film_read_at(FilmRead* fr, double seconds) {
  return fr ? fr->at(seconds) : false;
}

void* tr_subtitles_new(const std::string& text) { return new Subtitles(text); }
void tr_subtitles_delete(void* p) { delete static_cast<Subtitles*>(p); }
bool tr_subtitles_read(const void* p) {
  return p && static_cast<const Subtitles*>(p)->read();
}
int tr_subtitles_width(const void* p) {
  return p ? static_cast<const Subtitles*>(p)->width() : 384;
}
int tr_subtitles_height(const void* p) {
  return p ? static_cast<const Subtitles*>(p)->height() : 288;
}
Subtitles::Frame tr_subtitles_at(const void* p, long long ms, double scale) {
  return p ? static_cast<const Subtitles*>(p)->at(ms, scale)
           : Subtitles::Frame{};
}

}  // namespace
}  // namespace motolii

extern "C" MOTOLII_MOD_EXPORT const motolii::MotoliiMediaOps*
motolii_mod_media_ops() {
  static const motolii::MotoliiMediaOps kOps = {
      .abi_version = motolii::kMotoliiMediaAbiVersion,
      .abi_size = sizeof(motolii::MotoliiMediaOps),
      .bind_dawn_procs = &motolii::bind_dawn_procs_impl,
      .video_prewarm_probes = &motolii::video_prewarm_probes,
      .video_probe_duration = &motolii::video_probe_duration,
      .video = &motolii::video,
      .video_off = &motolii::video_off,
      .key_own = &motolii::key_own,
      .video_at = &motolii::video_at,
      .film_read_close = &motolii::tr_film_read_close,
      .film_read_open = &motolii::tr_film_read_open,
      .film_read_next = &motolii::tr_film_read_next,
      .film_read_at = &motolii::tr_film_read_at,
      .sound_loudness = &motolii::sound_loudness,
      .sound_strikes = &motolii::sound_strikes,
      .sound_of = &motolii::sound_of,
      .analyser_asked = &motolii::analyser_asked,
      .sound_wave = &motolii::sound_wave,
      .sound_wave_channel = &motolii::sound_wave_channel,
      .sound_raw = &motolii::sound_raw,
      .sound_at = &motolii::sound_at,
      .sound_audio_bands = &motolii::sound_audio_bands,
      .heard_off = &motolii::heard_off,
      .heard_pause = &motolii::heard_pause,
      .heard_live_query = &motolii::heard_live_query,
      .heard_told = &motolii::heard_told,
      .heard = &motolii::heard,
      .audio_render_wav = &motolii::audio_render_wav,
      .audio_encode_mp3 = &motolii::audio_encode_mp3,
      .cv_track_frames = &motolii::cv_track_frames,
      .cv_trace_contours = &motolii::cv_trace_contours,
      .cv_motion_flow = &motolii::cv_motion_flow,
      .video_flash_check = &motolii::video_flash_check,
      .mosh_file = &motolii::mosh_file,
      .thumbnail_at = &motolii::thumbnail_at,
      .media_probe_info = &motolii::media_probe_info,
      .live_midi_ensure_started = &motolii::live_midi_ensure_started,
      .midi_events = &motolii::midi_events,
      .midi_keys = &motolii::midi_keys,
      .midi_bpm = &motolii::midi_bpm,
      .midi_spacing = &motolii::midi_spacing,
      .midi_of = &motolii::midi_of,
      .midi_copies = &motolii::midi_copies,
      .sound_lipsync_from_wave = &motolii::sound_lipsync_from_wave,
      .sound_lipsync = &motolii::sound_lipsync,
      .subtitles_format = &motolii::subtitles_format,
      .subtitles_as_ass = &motolii::subtitles_as_ass,
      .subtitles_new = &motolii::tr_subtitles_new,
      .subtitles_delete = &motolii::tr_subtitles_delete,
      .subtitles_read = &motolii::tr_subtitles_read,
      .subtitles_width = &motolii::tr_subtitles_width,
      .subtitles_height = &motolii::tr_subtitles_height,
      .subtitles_at = &motolii::tr_subtitles_at,
  };
  return &kOps;
}
