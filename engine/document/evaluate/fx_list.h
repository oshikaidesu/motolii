#ifndef MOTOLII_DOCUMENT_EVALUATE_FX_LIST_H_
#define MOTOLII_DOCUMENT_EVALUATE_FX_LIST_H_

// Layer effect stack expansion, instance IDs, and dual-chain transitions.

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "community/quickjs/script.h"
#include "stage/canvas/canvas_cache.h"

namespace motolii {

struct Doc;

struct VismPack {
  std::string name;
  std::string about;
  std::string ui;
  std::vector<std::string> steps;
  long long stamp = -1;
  int seen = -1;
};

bool vism_pack_is(const std::string& file);
std::shared_ptr<const VismPack> doc_vism_pack(const std::string& file);
std::vector<std::string> doc_fx_expand(const std::vector<std::string>& list);
std::vector<std::string> doc_fx_list(Doc& d, int layer, bool off = false);
std::vector<std::string> doc_fx_entries(Doc& d, int layer, bool off = false);
std::string doc_fx_values_id(Doc& d, const std::string& entry);
bool doc_fx_files(const std::vector<std::string>& list);
std::vector<std::string> doc_fx_steps(Doc& d, int layer);
std::vector<std::string> doc_fx_steps_with_ids(Doc& d, int layer);

struct DocFxDual {
  bool active = false;
  bool cascade = false;
  std::vector<std::string> a;
  std::vector<std::string> b;
  std::vector<std::string> steps;
  std::vector<float> weights;
  double u = 0.0;
};
DocFxDual doc_fx_dual_steps(Doc& d, int layer, double now);
// True when any keyframe or active signal on `fx` contains a screen effect.
bool doc_fx_any_screen(Doc& d, int layer);
// Returns the effect names joined with single spaces.
std::string doc_fx_join(const std::vector<std::string>& list);
// Fills `fx` with how far a flat layer's shape reaches beyond its box, either
// at time `at` or, with `most` set, as far as it reaches at its largest. Also
// checks that the layer's effect files exist and can be run.
// Returns false when one cannot, and then `why` says which.
bool doc_fx(Doc& d, int layer, double at, bool most, Canvas2DFx& fx,
            std::string& why);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_FX_LIST_H_
