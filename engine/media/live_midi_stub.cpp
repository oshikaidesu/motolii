// Non-Apple stub for live hardware MIDI input (live_midi_inject_message still works).
#include "media/live_input.h"

namespace motolii {

bool live_midi_ensure_started() { return false; }

}  // namespace motolii
