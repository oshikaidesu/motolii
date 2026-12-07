#include "document/edit/keys_put.h"

#include <algorithm>
#include <string_view>

#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/value_at.h"
#include "document/undo.h"

namespace motolii {

bool doc_key(Doc& d, int layer, const char* name, double at, double is) {
  if (!(at >= 0.0 && at <= 1e6))
    return d.error =
               "a key is at a moment of the stage: from 0 to 1000000 seconds",
           false;
  if (!doc_knows(d, layer, name, &is, nullptr, true)) return false;
  // The value that stayed is deleted, since the keyframe now holds its place.
  const bool stayed = !doc_keys(d, layer, name, -1.0) && at != 0.0;
  return doc_write_key(d, layer, name, at, is, nullptr, stayed);
}
bool doc_key_word(Doc& d, int layer, const char* name, double at,
                  const char* word, const char* easing) {
  if (!(at >= 0.0 && at <= 1e6))
    return d.error =
               "a key is at a moment of the stage: from 0 to 1000000 seconds",
           false;
  const char* w = word ? word : "";
  if (!doc_knows(d, layer, name, nullptr, w, false)) return false;
  const bool stayed = !doc_keys(d, layer, name, -1.0) && at != 0.0;
  return doc_write_word_key(d, layer, name, at, w, easing, stayed);
}
bool doc_put_word(Doc& d, int layer, const char* name, double at,
                  const char* word) {
  const char* w = word ? word : "";
  if (!doc_knows(d, layer, name, nullptr, w)) return false;
  if (doc_keys(d, layer, name) > 0 || (d.keying.on && at <= d.keying.from))
    return doc_key_word(d, layer, name, at, w);
  if (!d.keying.on) return doc_say(d, layer, name, w);
  const std::string was = doc_word_at(d, layer, name, d.keying.from);
  doc_act(d);
  doc_key_word(d, layer, name, d.keying.from, was.c_str());
  doc_key_word(d, layer, name, at, w);
  return doc_acted(d);
}
bool doc_key_many(Doc& d, int layer, const char* name, int n, const double* at,
                  const double* is, const char* easing) {
  for (int i = 0; i < n; ++i) {
    double v = is[i];
    if (!(at[i] >= 0.0 && at[i] <= 1e6))
      return d.error =
                 "a key is at a moment of the stage: from 0 to 1000000 seconds",
             false;
    if (!doc_knows(d, layer, name, &v, nullptr, true)) return false;
  }
  if (n <= 0) return true;
  const bool stayed =
      !doc_keys(d, layer, name, -1.0) &&
      std::any_of(at, at + n, [](double a) { return a != 0.0; });
  return doc_write_keys_batch(d, layer, name, n, at, is, easing, stayed);
}
int doc_keys(Doc& d, int layer, const char* name, double at) {
  if (!name) return 0;
  const core::Property* p = doc_core_prop(d, layer, std::string_view(name));
  if (!p || (!p->hasNumeric && !p->hasWord)) return 0;
  const size_t count = p->key_count();
  if (at < 0.0) return doc_core_is_keyed(*p) ? (int)count : 0;
  int n = 0;
  for (size_t i = 0; i < count; ++i) {
    if (p->key_time(i) == at) ++n;
  }
  return n;
}
bool doc_put(Doc& d, int layer, const char* name, double at, double is) {
  if (!doc_knows(d, layer, name, &is)) return false;
  // A property with keyframes gets a keyframe there and only there. So does any
  // property changed while every change is keyed, at or before the time keying
  // began.
  // and so does the diamond of Alight Motion at the playhead.
  if (doc_keys(d, layer, name) > 0 || (d.keying.on && at <= d.keying.from))
    return doc_key(d, layer, name, at, is);
  if (!d.keying.on) return doc_set(d, layer, name, is);
  // This is the first change after keying began and it is later than the start.
  // The old value stays as a keyframe at the start, so that the property goes
  // from there to here in one step. Jitter does the same: an animation goes
  // from the state before it to its end value along its bar; see the Jitter
  // Help Center, "Understand operations vs keyframes". A bar runs forward only,
  // so a change earlier than the start was handled above and keys only itself.
  const double was =
      doc_number(d, layer, name, d.keying.from, doc_usual_on(d, layer, name));
  doc_act(d);
  doc_key(d, layer, name, d.keying.from, was);
  doc_key(d, layer, name, at, is);
  return doc_acted(d);
}

}  // namespace motolii
