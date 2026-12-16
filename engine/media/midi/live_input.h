#ifndef MOTOLII_MEDIA_LIVE_INPUT_H_
#define MOTOLII_MEDIA_LIVE_INPUT_H_

// Live external control ports: UDP OSC receiver (default port 9000 /
// MOTOLII_OSC_PORT) and live CoreMIDI input listener (macOS).

#include <cstddef>
#include <cstdint>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

// Returns the active UDP port for OSC reception (default 9000 or MOTOLII_OSC_PORT).
int osc_port();

// Lazily starts the background UDP OSC receiver thread on `port` (0 = default).
// Safe to call repeatedly; returns true when listening.
bool osc_ensure_started(int port = 0);

// Parses one raw OSC 1.0 message or #bundle packet into the thread-safe store.
bool osc_parse_packet(const uint8_t* data, size_t len);

// Injects an OSC address value programmatically (used by tests and bridges).
void osc_inject(const std::string& address, const std::vector<double>& numbers,
                const std::string& text = "");

// Clears all stored OSC values (for deterministic tests).
void osc_clear();

// Reads the first numeric argument at `address`, or `fallback` if absent.
double osc_get(const std::string& address, double fallback = 0.0);

// Reads all numeric arguments at `address`.
std::vector<double> osc_vec(const std::string& address);

// Reads the string argument at `address`, or empty string if absent.
std::string osc_text(const std::string& address);

// Lists all OSC addresses received so far.
std::vector<std::string> osc_keys();

// Snapshot of live hardware/virtual MIDI input state.
struct LiveMidiSnapshot {
  double velocity = 0.0;  // 0..1 latest active note
  int pitch = 0;          // 0..127 latest active note
  double gate = 0.0;      // 1 while any note is held
  double bend = 0.0;      // -1..1
  std::vector<std::pair<int, double>> notes;  // active (pitch, vel 0..1)
  std::map<int, double> cc;                   // cc# -> 0..1
};

// Lazily attaches to all live MIDI input sources on the host OS.
bool live_midi_ensure_started();

// Feeds a 3-byte MIDI channel voice message into the live MIDI state.
void live_midi_inject_message(uint8_t status, uint8_t data1, uint8_t data2);

// Clears live MIDI state (for tests).
void live_midi_clear();

// Reads live MIDI snapshot filtered by `channel` (0..15, or -1 for any channel).
LiveMidiSnapshot live_midi_read(int channel = -1);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_LIVE_INPUT_H_
