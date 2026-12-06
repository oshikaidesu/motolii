#include "document/edit/easings_put.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <sstream>
#include <string_view>
#include <vector>

#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/value_at.h"
#include "document/undo.h"
#include "motion/easing_curves.h"
#include "motion/easing_names.h"

namespace motolii {

namespace {

// Resolves `at` to the exact stored keyframe timestamp in SQLite, tolerating
// sub-half-frame float drift (e.g. JSON round-trip, doc_keys_by ±1e7 shift, or
// off-grid timestamps) so unkey/easing never miss and duplicate keyframes.
bool doc_resolve_key_at(Doc& d, int layer, const char* name, double at,
                        double* exact) {
  if (doc_keys(d, layer, name, at) > 0) {
    *exact = at;
    return true;
  }
  const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
  const double tol = 0.49 / fps;
  doc_core_refresh_store(d);
  const auto lit = d.dag_state.store.keys.find(layer);
  if (lit == d.dag_state.store.keys.end()) return false;
  const auto kit = lit->second.find(std::string_view(name));
  if (kit == lit->second.end()) return false;
  bool found = false;
  double bestDist = tol;
  for (const double t : kit->second.at) {
    const double dist = std::fabs(t - at);
    if (dist <= tol && (!found || dist < bestDist)) {
      bestDist = dist;
      *exact = t;
      found = true;
    }
  }
  return found;
}

}  // namespace

bool doc_unkey(Doc& d, int layer, const char* name, double at) {
  if (!doc_knows(d, layer, name)) return false;
  double exact = at;
  if (!doc_keys(d, layer, name) || !doc_resolve_key_at(d, layer, name, at, &exact))
    return d.error = std::string(name) + " has no key at that moment", false;
  // Last keyframe: the property stays at the value the keyframe held.
  if (doc_keys(d, layer, name) == 1)
    return doc_set(d, layer, name, doc_number(d, layer, name, exact, 0));
  return doc_change(
      d,
      sqlite3_mprintf(
          "delete from keyframe where layer = %d and name = %Q and at = %!.17g",
          layer, name, exact));
}

std::string doc_easings(Doc& d) {
  std::string all;
  for (const auto& kind : interp_kinds)
    all += std::string(all.empty() ? "" : ", ") + kind.name +
           (kind.numbers ? std::string(" (") + kind.names + ")" : "");
  all += "; by name:";
  for (const auto& one : named_ways) all += std::string(" ") + one.name;
  doc_core_refresh_store(d);
  std::vector<std::string> defined;
  defined.reserve(d.dag_state.store.easings.size());
  for (const auto& [name, _] : d.dag_state.store.easings)
    defined.push_back(name);
  std::sort(defined.begin(), defined.end());
  for (const std::string& name : defined)
    all += std::string("; defined here: ") + name;
  return all;
}

bool doc_easing(Doc& d, int layer, const char* name, double at,
                const char* easing) {
  if (!doc_knows(d, layer, name, nullptr, nullptr, true)) return false;
  double exact = at;
  if (!doc_resolve_key_at(d, layer, name, at, &exact))
    return d.error = std::string(name) +
                     " has no key at that moment: a stretch begins at a key",
           false;
  Interp kind;
  std::istringstream said(easing);
  std::string named, more;
  double p = 0;
  int numbers = 0;
  const int of_the_nine = interp_said(easing, &kind, &d.error);
  if (of_the_nine == 1) return false;
  said >> named;
  while (said >> p) ++numbers;
  said.clear();
  if (of_the_nine < 0 && !doc_easing_has_named(d, named))
    return d.error = "an easing is one of: " + doc_easings(d), false;
  if (of_the_nine < 0 && (said >> more || numbers > 4))
    return d.error =
               "an easing defined here is its name and up to four numbers",
           false;
  return doc_change(d,
                    sqlite3_mprintf("update keyframe set easing = %Q where "
                                    "layer = %d and name = %Q and at = %!.17g",
                                    easing, layer, name, exact));
}

bool doc_define(Doc& d, const char* name, const char* expression) {
  Interp kind;
  if (interp_said(name, &kind) >= 0)
    return d.error = std::string(name) + " is one of the nine kinds already",
           false;
  const double p[4] = {1, 1, 1, 1}, tried[2][3] = {{0, 1, 1}, {2, -5, 3}};
  // Each trial is {a, b, seconds}: a segment from value a to value b lasting
  // that long.
  for (const auto& s : tried) {
    double from = 0.0, to = 0.0;
    if (!doc_easing_eval(d, expression, 0, 0, s[2], s[0], s[1], p, from) ||
        !doc_easing_eval(d, expression, 1, s[2], s[2], s[0], s[1], p, to))
      return false;
    char why[160];
    if (std::isfinite(from) && std::isfinite(to) &&
        std::fabs(from - s[0]) < 1e-6 && std::fabs(to - s[1]) < 1e-6)
      continue;
    std::snprintf(why, sizeof why,
                  "an easing begins at the one key's value and ends at the "
                  "other's: from %g to %g this one begins at %g and ends at %g",
                  s[0], s[1], from, to);
    return d.error = why, false;
  }
  return doc_change(
      d, sqlite3_mprintf("insert into easing values(%Q, %Q) on conflict do "
                         "update set expression = excluded.expression",
                         name, expression));
}

}  // namespace motolii
