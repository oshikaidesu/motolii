#ifndef MOTOLII_DOCUMENT_EDIT_HOLD_H_
#define MOTOLII_DOCUMENT_EDIT_HOLD_H_

// Dragging a layer, or a value of a layer.
// 詳細: docs/design/live_updates.md
// A drag has three steps: doc_hold starts it, doc_carry updates it, and the end
// of the drag either keeps or discards it. This is the one form of every
// pointer drag: a layer on the stage, its bar on the timeline, a number. While
// the drag lasts, the dragged state is shown at once but is not part of the
// document. When the drag ends and is kept, it becomes one undo step. When it
// is discarded, nothing happened. All the arithmetic of a drag lives here,
// once. The app reports where the pointer is and never works out what the
// document should hold.
// doc_carry takes a mode `by` and two numbers a and b. The modes are:
//   "place"   Move the layer on the stage. a, b are how far the pointer has
//   moved since it took
//             hold, in canvas points (right, down). The layer stays under the
//             pointer at its own depth.
//   "bar"     Slide the layer's bar on the timeline. a is how many seconds
//   later the layer comes
//             on.
//   "head", "tail"
//             Cut the layer's bar at one end. a is how many seconds later that
//             end is. A video cut at its head goes on showing at each time what
//             it showed there.
//   "grip"    Record where on the canvas the pointer took hold, as a, b in
//   points from the top
//             left. It must be called before "scale", "side", "turn", "pivot"
//             and "point".
//   "point"   Move the point of a path shape that is nearest the grip, or its
//   handle. a, b are
//             how far the pointer has moved, in canvas points. The handles of a
//             moved point move with it.
//   "scale"   Resize the layer about its pivot as far as the pointer has moved
//   from the grip. "side"    The same, but the side or corner opposite the grip
//   stays where it is. "even_scale", "even_side"
//             The same, with width and height scaled alike. Held by a corner,
//             the scale follows the pointer's travel along the line from that
//             corner to the opposite corner or the pivot. Held by the middle of
//             a side, the other axis is scaled as much.
//   "turn"    Rotate the layer about its pivot as far as the pointer has moved
//   round it. "even_turn"
//             The same, snapped to the nearest 15 degrees.
//   "pivot"   Move the pivot to follow the pointer while the layer stays where
//   it appears. A property name
//             Drag that number. a is its new value.

#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace motolii {

struct Doc;

// A layer (or set of layers / keyframes) being dragged (see doc_hold,
// doc_hold_bars, doc_carry_keys). What is carried shows at once in memory
// without writing to SQLite until drag_end commits everything in one undo step.
// layer is -1 when nothing is held; 0 is the stage.
struct DocHeld {
  struct KeyMove {
    std::string property;  // empty = every animated property on the layer
    double from = 0.0;
    double to = 0.0;
  };

  // Additional selected layer dragged in lockstep with `layer`.
  struct Peer {
    int layer = -1;
    std::map<std::string, double> from, tried;
    std::map<std::string, std::string> said;
  };

  int layer = -1;
  std::map<std::string, double> from, tried;
  std::map<std::string, std::string> said;
  std::vector<Peer> peers;

  // In-memory time shift (seconds) applied to a set of layers during a bar drag
  // (single bar with keyframes, group + descendants, or multi-selected bars).
  std::unordered_map<int, double> bar_from_start;
  double bar_shift = 0.0;

  // In-memory absolute `(start, duration)` spans for multi-bar or Option+group
  // bulk trims (single SSOT for both stage preview and atomic doc_let_go commit).
  struct BarSpan {
    double start = 0.0;
    double duration = 5.0;
    bool hasBegin = false;
    double begin = 0.0;
    bool updateElementLength = false;
  };
  std::unordered_map<int, BarSpan> bar_spans;

  // In-memory keyframe time remap for live keyframe slide/stretch drags.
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

// Starts a drag on `layer`. Returns false if the layer does not exist, or if
// the project is being exported, because nothing can be dragged until the
// export is done. If a drag is already on this layer it simply continues.
bool doc_hold(Doc& d, int layer);
// Starts a live multi-layer drag with primary `lead` and companion `peers`.
// All carried updates apply to every held layer in memory until doc_let_go
// commits everything as one undo step.
bool doc_hold_layers(Doc& d, int lead, const std::vector<int>& peers);
// Starts a multi-layer bar time-shift drag on `layers` (automatically expanding
// group descendants) purely in memory until doc_let_go commits one undo step.
bool doc_hold_bars(Doc& d, const std::vector<int>& layers);
// Updates the in-memory keyframe time remap from space-separated tokens
// "<layer>|<prop>|<from>:<to>" (empty spec clears the overlay) and evaluates
// the stage immediately without touching SQLite.
bool doc_carry_keys(Doc& d, const std::string& spec);
// Updates in-memory absolute `(start, duration)` spans for one or more layers
// from space-separated tokens "<layer>:<start>:<duration>[:g]" (":g" also
// updates `element_length` on bulk-trimmed groups) so stage preview and
// doc_let_go commit share one absolute SSOT.
bool doc_carry_spans(Doc& d, const std::string& spec);
// Returns how far the layer's own clock advances when `by` seconds of its
// beginning are cut away. A video's clock runs at its speed. A layer with a
// script runs at the stage's rate. Returns 0 for a layer without a clock of its
// own. After Effects' Split Layer and in-point leave the layer's keyframes
// where they are, so what the layer was doing goes on.
double doc_own_clock(Doc& d, int t, double by);
// Returns how far `begin` advances when trimming `cut_tail` seconds off the
// layer's end (positive when shortening, negative when extending). Non-zero
// only for reversed (`speed < 0`) video clips.
double doc_own_clock_tail(Doc& d, int t, double cut_tail);
// Updates the current drag according to mode `by` and the numbers a and b; see
// the table at the top of this file. Returns false and sets d.error when
// nothing is being dragged, when a mode that needs "grip" did not get one, or
// when a property rejects the new value. Evaluates the stage at the end.
bool doc_carry_defer_set(bool on);
bool doc_carry_defer_take();
bool doc_carry(Doc& d, const char* by, double a, double b);
// Updates a word property (colour, gradient, enum, text...) purely in memory
// on the held layer (DocHeld::said) without writing to SQLite until doc_let_go.
// Automatically rebuilds via doc_match only when recorded build deps touch it.
bool doc_carry_word(Doc& d, const char* name, const char* word);
// Shows an effect file on the dragged layer as a preview. The effect is drawn
// last of the layer's effects, as doc_fx_file would put it at the end. It is
// not part of the document and does not appear on the layer's cards, and it
// disappears when the drag ends. Final Cut Pro's effects browser does the same
// by skimming an effect over the clip selected in the viewer, and DaVinci
// Resolve's Live Preview does it for the clip the pointer is over. To put the
// effect on for good, the app ends the drag first and then puts it on as a
// press does, see doc_fx_file, which also handles the keyframes of a
// transition.
bool doc_carry_effect(Doc& d, const char* file);
// Sets a layer's normalized anchor (`anchor_x`, `anchor_y` in -1..1) while
// compensating `x`/`y` so the layer stays at the exact same visual position.
bool doc_pivot(Doc& d, int layer, double ax, double ay);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_HOLD_H_
