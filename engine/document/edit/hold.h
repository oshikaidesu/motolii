#ifndef MOTOLII_DOCUMENT_EDIT_HOLD_H_
#define MOTOLII_DOCUMENT_EDIT_HOLD_H_

// In-memory pointer drag overlay (hold / carry / commit as one undo step).
// 詳細: docs/design/live_updates.md

#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace motolii {

struct Doc;

// layer is -1 when idle; 0 is the stage.
struct DocHeld {
  struct KeyMove {
    std::string property;  // empty = every animated property on the layer
    double from = 0.0;
    double to = 0.0;
  };

  struct Peer {
    int layer = -1;
    std::map<std::string, double> from, tried;
    std::map<std::string, std::string> said;
  };

  int layer = -1;
  std::map<std::string, double> from, tried;
  std::map<std::string, std::string> said;
  std::vector<Peer> peers;

  std::unordered_map<int, double> bar_from_start;
  double bar_shift = 0.0;

  struct BarSpan {
    double start = 0.0;
    double duration = 5.0;
    bool hasBegin = false;
    double begin = 0.0;
    bool updateElementLength = false;
  };
  std::unordered_map<int, BarSpan> bar_spans;
  std::unordered_map<int, std::vector<KeyMove>> key_moves;

  bool active() const {
    return layer >= 0 || !bar_from_start.empty() || !bar_spans.empty() ||
           !key_moves.empty();
  }
  bool holds_layer(int id) const {
    if (layer == id) return true;
    for (const auto& p : peers)
      if (p.layer == id) return true;
    return false;
  }
  const std::map<std::string, double>* tried_for(int id) const {
    if (layer == id) return &tried;
    for (const auto& p : peers)
      if (p.layer == id) return &p.tried;
    return nullptr;
  }
  const std::map<std::string, std::string>* said_for(int id) const {
    if (layer == id) return &said;
    for (const auto& p : peers)
      if (p.layer == id) return &p.said;
    return nullptr;
  }
  bool touches(int id) const {
    return holds_layer(id) || bar_from_start.count(id) != 0 ||
           bar_spans.count(id) != 0 || key_moves.count(id) != 0;
  }
};

bool doc_hold(Doc& d, int layer);
bool doc_hold_layers(Doc& d, int lead, const std::vector<int>& peers);
bool doc_hold_bars(Doc& d, const std::vector<int>& layers);
// Tokens: "<layer>|<prop>|<from>:<to>" (empty clears overlay).
bool doc_carry_keys(Doc& d, const std::string& spec);
// Tokens: "<layer>:<start>:<duration>[:g]" (":g" also updates group element_length).
bool doc_carry_spans(Doc& d, const std::string& spec);
double doc_own_clock(Doc& d, int t, double by);
// Non-zero only for reversed (speed < 0) video clips.
double doc_own_clock_tail(Doc& d, int t, double cut_tail);
bool doc_carry_defer_set(bool on);
bool doc_carry_defer_take();
bool doc_carry(Doc& d, const char* by, double a, double b);
// Rebuilds via doc_match only when recorded build deps touch the property.
bool doc_carry_word(Doc& d, const char* name, const char* word);
// Non-destructive live preview at the end of the layer's fx chain (discarded on drag end).
bool doc_carry_effect(Doc& d, const char* file);
// Sets normalized anchor (-1..1) while compensating x/y to keep visual position.
bool doc_pivot(Doc& d, int layer, double ax, double ay);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_HOLD_H_
