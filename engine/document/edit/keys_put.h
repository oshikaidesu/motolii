#ifndef MOTOLII_DOCUMENT_EDIT_KEYS_PUT_H_
#define MOTOLII_DOCUMENT_EDIT_KEYS_PUT_H_

// Property keyframe writes (`doc_key`, `doc_put`) and auto-keyframe state.

namespace motolii {

struct Doc;

struct DocKeying {
  bool on = false;
  double from = 0.0;
};

bool doc_key(Doc& d, int layer, const char* name, double at, double is);
bool doc_key_word(Doc& d, int layer, const char* name, double at,
                  const char* word, const char* easing = nullptr);
bool doc_key_many(Doc& d, int layer, const char* name, int n, const double* at,
                  const double* is, const char* easing = nullptr);
// Snaps `at` within 0.49/fps to an existing keyframe timestamp to avoid duplicate keys.
bool doc_resolve_key_at(Doc& d, int layer, const char* name, double at,
                        double* exact);
int doc_keys(Doc& d, int layer, const char* name, double at = -1.0);
// Updates a property honoring auto-key (`d.keying`) and existing keyframes.
bool doc_put(Doc& d, int layer, const char* name, double at, double is);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_KEYS_PUT_H_
