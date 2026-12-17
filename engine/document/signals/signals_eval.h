#ifndef MOTOLII_DOCUMENT_SIGNALS_SIGNALS_EVAL_H_
#define MOTOLII_DOCUMENT_SIGNALS_SIGNALS_EVAL_H_
// Signal pipe parsing, caching, source evaluation (wave/audio/MIDI/OSC/field/
// beat/solved/vision), and sample modulation helpers. 詳細: docs/design/signals.md

#include <vector>

#include "document/evaluate/value_at.h"

namespace motolii {

// Returns cached parsed signal pipes for `layer` (honoring live DocHeld edits).
const DocValueCache::LayerPipesEntry& doc_layer_pipes_entry(
    Doc& d, int layer, const core::Layer* knownLayer = nullptr);

// Shared immutable pipe list for one property so recursive evaluations stay
// copy-free and safe.
DocValueCache::SignalPipeList doc_pipes_ref(
    Doc& d, int layer, const char* name,
    const core::Layer* knownLayer = nullptr);

void apply_pipes_to_sample(Doc& d, int layer, const char* prop_name,
                           const std::vector<DocValueCache::SignalPipe>& pipes,
                           const EvalCtx& ctx, DocSample& s);

double apply_pipes_num(Doc& d, int layer, const char* name,
                       const std::vector<DocValueCache::SignalPipe>& pipes,
                       const EvalCtx& ctx, double val);

bool has_active_num_pipe(const DocValueCache::SignalPipeList& pipes);

// Canonical Signal schema lists exposed via motolii_schema_json() so UI stays in sync.
std::vector<const char*> doc_signal_schema_sources();
std::vector<const char*> doc_signal_schema_ops();
std::vector<const char*> doc_signal_schema_audio_bands();
std::vector<const char*> doc_signal_schema_easings();

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SIGNALS_SIGNALS_EVAL_H_
