#ifndef MOTOLII_ENTRY_MOTOLII_INTERNAL_H_
#define MOTOLII_ENTRY_MOTOLII_INTERNAL_H_
// Entry-internal and CLI-only (snapshot.cpp / edit.cpp) C API declarations not
// exposed to Flutter FFI.
#include "entry/motolii.h"
#ifdef __cplusplus
extern "C" {
#endif
#if defined(_WIN32) && defined(MOTOLII_EXPORTS)
#pragma clang attribute push(__declspec(dllexport), apply_to = function)
#endif

// Snapshot & project state queries (aggregated into motolii_snapshot for
// Flutter).
int motolii_size_of(Motolii* m, int* wide, int* high);
int motolii_fits(Motolii* m);
int motolii_work_of(Motolii* m, double* from, double* to);
const char* motolii_marks(Motolii* m);
const char* motolii_mark_colours(Motolii* m);
const char* motolii_settings(Motolii* m);
const char* motolii_guides(Motolii* m);
double motolii_point(Motolii* m);
double motolii_now(Motolii* m);
const char* motolii_word(Motolii* m, int layer, const char* name);
const char* motolii_sample(Motolii* m, int layer, const char* name, double at);
const char* motolii_reading(Motolii* m, int layer, const char* name);
const char* motolii_moving(Motolii* m, int layer);
const char* motolii_values(Motolii* m, int layer);
int motolii_range(Motolii* m, int layer, const char* name, double* low,
                  double* high);
const char* motolii_cards(Motolii* m, int layer);
const char* motolii_cards_more(Motolii* m, int layer);
const char* motolii_fx_titles(Motolii* m, int layer);
const char* motolii_words(Motolii* m, int layer, const char* name);
double motolii_seconds(Motolii* m);
const char* motolii_effect_names(Motolii* m);
const char* motolii_easings(Motolii* m);
const char* motolii_easing_names(Motolii* m);
const char* motolii_list(Motolii* m);

// Synchronous CLI / internal edit & benchmark helpers (Flutter routes these
// through motolii_later).
int motolii_key_word(Motolii* m, int layer, const char* name, double at,
                     const char* word, const char* easing);
int motolii_midi(Motolii* m, int layer, const char* name, const char* file,
                 const char* kind, int channel, double bpm);
int motolii_easing(Motolii* m, int layer, const char* name, double at,
                   const char* easing);
int motolii_effect(Motolii* m, int layer, const char* name, double at);
int motolii_drag_start(Motolii* m, int layer);
int motolii_together(Motolii* m, int on);
int motolii_undo(Motolii* m);
int motolii_bench(Motolii* m, int frames, double* avg_ms_out);

#if defined(_WIN32) && defined(MOTOLII_EXPORTS)
#pragma clang attribute pop
#endif
#ifdef __cplusplus
}
#endif
#endif  // MOTOLII_ENTRY_MOTOLII_INTERNAL_H_
