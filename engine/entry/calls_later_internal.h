#ifndef MOTOLII_ENTRY_CALLS_LATER_INTERNAL_H_
#define MOTOLII_ENTRY_CALLS_LATER_INTERNAL_H_
// Internal dispatch contract shared by calls_later.cpp and its domain modules.
#include <span>
#include <string>
#include <string_view>

#include "entry/motolii.h"

namespace motolii {

struct LaterContext {
  Motolii* m;
  int layer;
  const std::string& name;
  const std::string& word;
  double number;
  std::string& said;
};

using LaterHandler = int (*)(LaterContext&);

struct LaterEntry {
  std::string_view cmd;
  LaterHandler fn;
  // False for read-only / selection / watch / drag-start commands that never
  // change rendered pixels, avoiding unnecessary GPU redraws or cache resets.
  bool marksChanged = true;
};

std::span<const LaterEntry> later_layer_handlers();
std::span<const LaterEntry> later_animation_handlers();
std::span<const LaterEntry> later_fx_path_handlers();

}  // namespace motolii

#endif  // MOTOLII_ENTRY_CALLS_LATER_INTERNAL_H_
