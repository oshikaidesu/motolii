#ifndef MOTOLII_DOCUMENT_EVALUATE_PASSES_EVALUATE_DAWN_H_
#define MOTOLII_DOCUMENT_EVALUATE_PASSES_EVALUATE_DAWN_H_

// Pure Dawn 2D/2.5D compositor eligibility and composition pass.

namespace motolii {

struct Evaluation;

// Populates `s.dawnCompose` (full-frame pure Dawn) or `s.dawnOverlay` (hybrid
// 3D + 2D overlay bypassing Filament's `view_overlay`).
void prepare_dawn_compose(const Evaluation& evaluation);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_PASSES_EVALUATE_DAWN_H_
