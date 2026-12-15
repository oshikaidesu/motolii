#ifndef MOTOLII_MEDIA_MIDI_NOTES_H_
#define MOTOLII_MEDIA_MIDI_NOTES_H_

// Reads MIDI files via GStreamer midiparse into keyframes and note-burst copies.

#include <map>
#include <string>
#include <vector>

#include "community/quickjs/script.h"

namespace motolii {

// type: 0=note, 1=CC, 2=pitch bend, 3=pressure, 4=program.
struct MidiEvent {
  double at = 0;
  bool on = false;
  int channel = 0, pitch = 0, velocity = 0;
  int type = 0;
};
std::vector<MidiEvent> midi_events(const char* file);
// kind: "velocity" | "pitch" | "count" | "on" | "bool"; channel -1 = any.
std::map<double, double> midi_keys(const std::vector<MidiEvent>& events,
                                   const std::string& kind, int channel);
double midi_bpm(const char* file);
double midi_spacing(const std::vector<MidiEvent>& events);

struct MidiNote {
  double on = 0, off = 0;
  int pitch = 0, velocity = 0;
};
// Cached thread-safe note list per file.
const std::vector<MidiNote>& midi_of(const std::string& file);
std::vector<ScriptCopy> midi_copies(const std::vector<MidiNote>& notes, int n,
                                    double t, double unit, double roll = 0);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_MIDI_NOTES_H_
