#ifndef MOTOLII_ENTRY_MOTOLII_H_
#define MOTOLII_ENTRY_MOTOLII_H_
/* Public C FFI API between Flutter (dart:ffi / native runners) and the Motolii
   engine. Internal/CLI-only helpers live in entry/motolii_internal.h. Sections:
     1. Lifecycle, Snapshot & Project Files
     2. Document Editing & Async Command Queue
     3. Playback, Preview Surfaces & Export
     4. Shelves, Panels, Card UI & External Workers
     5. Media & Audio Analysis
     6. Fonts, Text & Embedding Utilities */
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#if defined(_WIN32) && defined(MOTOLII_EXPORTS)
#pragma clang attribute push(__declspec(dllexport), apply_to = function)
#endif
typedef struct Motolii Motolii;

/* --- 1. Lifecycle, Snapshot & Project Files --- */

/* Sets the folder that holds engine-owned assets (materials, shaders). Call
 * once before opening. */
void motolii_home(const char* folder);
Motolii* motolii_open(const char* document, int wide, int high);
void motolii_close(Motolii* m);
/* Frees heap buffers returned by the engine (e.g. motolii_snapshot). */
void motolii_free(void* p);
const char* motolii_error(Motolii* m);
/* Returns the engine layer/property schema JSON derived from document/kinds.h.
 */
const char* motolii_schema_json();
/* Lock-free JSON snapshot (which=1: project diff since `since`, which=2: time
 * detail). Caller frees with motolii_free. */
char* motolii_snapshot(Motolii* m, int which, long since, long* version);
/* Zero-copy flat double array of per-layer frame bounds/shows and frame/GPU ms.
 */
const double* motolii_time_numbers(Motolii* m, int* count);
/* Registers a Dart port listener notified with bitmask: 1=project, 2=time,
 * 4=cache, 8=later answer. */
void motolii_add_listener(Motolii* m, bool (*post)(int64_t port, void* message),
                          int64_t port);
/* Packs the project and referenced media into `folder` as `name.motolii`.
 * Returns copied file count or -1. */
int motolii_pack(Motolii* m, const char* folder, const char* name);
/* Writes a 256px poster PNG and stores project size/length metadata. */
int motolii_poster(Motolii* m, const char* png);
/* Reads project metadata ("width height seconds rate") without opening; writes
 * poster to `png` if non-null. Any thread. */
const char* motolii_doc_properties(const char* path, const char* png);

/* --- 2. Document Editing & Async Command Queue --- */

int motolii_add(Motolii* m, const char* kind, const char* file);
int motolii_remove(Motolii* m, int layer);
int motolii_set(Motolii* m, int layer, const char* name, double number);
int motolii_say(Motolii* m, int layer, const char* name, const char* word);
int motolii_key(Motolii* m, int layer, const char* name, double at,
                double number);
int motolii_key_word(Motolii* m, int layer, const char* name, double at,
                     const char* word, const char* easing);
/* Auto-keying mode (1=on, 0=off, <0=query). */
int motolii_keying(Motolii* m, int on);
/* Non-blocking command queue for UI edits, drags, undo/redo, markers, and JS
 * console eval (`ask`). Returns ticket. */
int motolii_later(Motolii* m, const char* call, int layer, const char* name,
                  const char* word, double number);
/* Ticket status: -1 pending, 0 refused (see motolii_answer_why), 1 done.
 * Consumed once. */
int motolii_answer(Motolii* m, int ticket);
const char* motolii_answer_why(Motolii* m);
int motolii_drag_update(Motolii* m, const char* by, double a, double b);
/* Runs a create script at current time as one undo step. Returns new layer id
 * or 0. */
int motolii_create(Motolii* m, const char* script);
/* Lists properties/layers changed by recent undo steps since last query. */
const char* motolii_shaping(Motolii* m);
const char* motolii_cards(Motolii* m, int layer);
/* Semicolon-separated effect card titles on `layer` in stack order. */
const char* motolii_fx_titles(Motolii* m, int layer);
/* Space-separated allowed enum words for a layer property, or "". */
const char* motolii_words(Motolii* m, int layer, const char* name);
/* Evaluates a built-in or project easing curve at progress u in [0, 1]. */
double motolii_easing_at(Motolii* m, const char* easing, double u);
/* Evaluates an arithmetic expression (+ - * / parentheses) typed in a number
 * field. */
int motolii_work_out(Motolii* m, const char* sum, double* is);
/* Centered unit-height SVG path of a shape layer's deformed outline at current
 * time. */
const char* motolii_shape_svg(Motolii* m, int layer);
/* Samples 2D motion path: n * 4 doubles (x, y, rotate_deg, scale). */
int motolii_path(Motolii* m, int layer, int copy, double from, double to, int n,
                 double* path);
/* Samples 3D motion path: n * 4 doubles (x, y, z, scale). */
int motolii_path3(Motolii* m, int layer, int copy, double from, double to,
                  int n, double* path);
/* Camera-projected hit test at composition px (x, y) with tolerance `slop`.
 * Writes up to `room` layer ids. */
int motolii_hits_at(Motolii* m, double x, double y, double slop, int* out,
                    int room);

/* --- 3. Playback, Preview Surfaces & Export --- */

/* Starts (nonzero) or stops (0) real-time playback. */
int motolii_play(Motolii* m, int playing);
/* Sets playback rate multiplier clamped to [0.1, 4.0] (<=0 queries current
 * rate). */
double motolii_play_rate(Motolii* m, double rate);
/* Work-area looping (1=on, 0=off, <0=query). */
int motolii_loop(Motolii* m, int on);
/* Non-blocking seek to `seconds` (coalesced on render thread). */
int motolii_at(Motolii* m, double seconds);
double motolii_seconds(Motolii* m);
int motolii_rate(Motolii* m);
/* Disk-cached playback frame spans ("from to from to"). */
const char* motolii_cache(Motolii* m);
/* Windows BGRA D3D12 shared handle returned by motolii_front /
 * motolii_desk_front. */
typedef struct MotoliiSharedFrame {
  void* handle;
  unsigned int width, height;
} MotoliiSharedFrame;
/* Returns latest finished preview frame (CVPixelBufferRef on macOS,
 * MotoliiSharedFrame* on Windows). Any thread. */
void* motolii_front(Motolii* m);
void* motolii_desk_front(Motolii* m);
unsigned long long motolii_frames(Motolii* m);
unsigned long long motolii_desk_frames(Motolii* m);
/* Render-thread frame-ready callback for zero-poll native texture runners. */
void motolii_finished(Motolii* m, void (*listener)(void*), void* with);
/* Writes current preview frame to a PNG file. */
int motolii_still(Motolii* m, const char* png);
/* Exports project to .mp4 / .mov / .gif / .png sequence with audio. */
int motolii_export(Motolii* m, const char* mp4);
double motolii_export_fraction(Motolii* m);
void motolii_export_cancel(Motolii* m);

/* --- 4. Shelves, Panels, Card UI & External Workers --- */

const char* motolii_effects(Motolii* m);
const char* motolii_create_scripts(Motolii* m);
const char* motolii_presets(Motolii* m);
const char* motolii_animators(Motolii* m);
/* Invalidates shelf/script caches after disk writes. */
void motolii_files_changed(void);
/* RapidFuzz fuzzy ranking of TSV shelf items against `query`. */
const char* motolii_find(Motolii* m, const char* query, const char* items,
                         int limit);
// Custom JS panels (shelves/panels/*.js).
const char* motolii_panels(void);
const char* motolii_panel_render(const char* file, const char* ctx_json);
const char* motolii_panel_action(const char* file, const char* action_json,
                                 const char* ctx_json);
/* Custom Inspector card UI (<effect>.ui.js or co-located renderCard). */
const char* motolii_card_ui_file(const char* effect_path);
const char* motolii_card_ui_render(const char* ui_file, const char* ctx_json);
const char* motolii_card_ui_action(const char* ui_file, const char* action_json,
                                   const char* ctx_json);
/* External worker runner status/lifecycle (Settings > Workers). */
const char* motolii_workers_status(void);
int motolii_worker_stop(const char* runner_id);
void motolii_worker_set_path(const char* runner_id, const char* path);

/* --- 5. Media & Audio Analysis --- */

const char* motolii_kind_of(const char* file);
/* GStreamer discoverer summary: "width height rate seconds format", or "". Any
 * thread. */
const char* motolii_media_info(const char* file);
int motolii_thumbnail_at(const char* video, const char* png, int wide,
                         double fraction);
int motolii_thumbnail_seconds(const char* video, const char* png, int wide,
                              double seconds);
int motolii_loudness(Motolii* m, int layer, float* db, int room);
int motolii_loudness_over(Motolii* m, int layer, double from, double to, int n,
                          float* db);
int motolii_strikes(Motolii* m, int layer, double rise, int own, double* at,
                    int room);
/* Non-blocking log-spaced audio FFT bands (20 Hz..12 kHz, 0..1). */
int motolii_sound_spectrum(Motolii* m, int layer, double at, float* out, int n);
/* Photosensitive flash analysis (EA IRIS); writes result.json under `folder`.
 * Any thread. */
const char* motolii_flashes(const char* video, const char* folder);

/* --- 6. Fonts, Text & Embedding Utilities --- */

int motolii_sets(const char* font, const char* words);
const char* motolii_font_lacks(const char* font, const char* words);
int motolii_type_frame(const char* font, const char* words, int w, int h,
                       float most, unsigned char* grey);
const char* motolii_font_tags(const char* path);
const char* motolii_font_meta(const char* path);
const char* motolii_font_alternates(const char* path, const char* words);
const char* motolii_font_glyphs(const char* path, int offset, int limit,
                                int unencoded_only);
const char* motolii_text_classes(const char* words);
/* 2D t-SNE projection of n vectors of `dims` floats into normalized [0,1] xy
 * pairs. Any thread. */
int motolii_map(const float* points, int n, int dims, double* xy);
/* CLIP ONNX image encoder embeddings (224x224 RGBA inputs -> unit vectors). Any
 * thread. */
int motolii_likeness(const char* model, const unsigned char* rgba, int n,
                     int dims, float* out);

#if defined(_WIN32) && defined(MOTOLII_EXPORTS)
#pragma clang attribute pop
#endif
#ifdef __cplusplus
}
#endif
#endif  // MOTOLII_ENTRY_MOTOLII_H_
