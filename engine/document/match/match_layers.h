#ifndef MOTOLII_DOCUMENT_MATCH_MATCH_LAYERS_H_
#define MOTOLII_DOCUMENT_MATCH_MATCH_LAYERS_H_

// The steps of doc_match that take layers off the stage and put layers on it.

namespace motolii {

struct Doc;
struct DocShownLayer;
struct Rebuild;

// Returns true when any build-time dependency (numeric or discrete/word) recorded
// for `shown` evaluates to a different value at time `now`.
bool doc_deps_stale(Doc& d, int layer, const DocShownLayer& shown, double now);

// Takes off the stage every layer that is gone from the project or whose text
// in `told` is no longer the one it was made of, with everything that was made
// for it.
void match_tear_down_changed(Rebuild& rebuild);

// Builds every layer of `told` that is not on the stage, each as its kind
// says, and puts it on the stage. A layer that cannot be built is left out:
// `all` of the rebuild becomes false and d.error holds the reason.
void match_build_layers(Rebuild& rebuild);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_MATCH_MATCH_LAYERS_H_
