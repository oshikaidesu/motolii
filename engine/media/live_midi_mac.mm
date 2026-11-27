// Apple CoreMIDI listener that auto-connects all live MIDI sources into
// Motolii's shared LiveMidiStore.
#import <CoreMIDI/CoreMIDI.h>
#import <Foundation/Foundation.h>

#include <atomic>
#include <cstdint>

#include "media/live_input.h"

namespace motolii {

namespace {

std::atomic<bool> g_midi_started{false};
std::atomic<bool> g_midi_ok{false};
MIDIClientRef g_client = 0;
MIDIPortRef g_inPort = 0;

void handle_midi_packet(const MIDIPacket* pkt) {
  if (!pkt || pkt->length == 0) return;
  const uint8_t* p = pkt->data;
  const size_t n = pkt->length;
  size_t i = 0;
  uint8_t running = 0;
  while (i < n) {
    uint8_t b = p[i];
    if (b >= 0xF8) {
      ++i;  // real-time clock/active sensing
      continue;
    }
    if (b == 0xF0) {
      while (i < n && p[i] != 0xF7) ++i;
      if (i < n) ++i;
      continue;
    }
    if (b & 0x80) {
      running = b;
      ++i;
    }
    if (running < 0x80 || running >= 0xF0) {
      ++i;
      continue;
    }
    const uint8_t kind = running & 0xF0;
    const size_t need = (kind == 0xC0 || kind == 0xD0) ? 1 : 2;
    if (i + need > n) break;
    const uint8_t d1 = p[i];
    const uint8_t d2 = need == 2 ? p[i + 1] : 0;
    i += need;
    live_midi_inject_message(running, d1, d2);
  }
}

void connect_all_sources() {
  if (!g_inPort) return;
  const ItemCount count = MIDIGetNumberOfSources();
  for (ItemCount i = 0; i < count; ++i) {
    MIDIEndpointRef src = MIDIGetSource(i);
    if (src) MIDIPortConnectSource(g_inPort, src, nullptr);
  }
}

}  // namespace

bool live_midi_ensure_started() {
  if (g_midi_started.exchange(true)) return g_midi_ok.load();
  @autoreleasepool {
    OSStatus st = MIDIClientCreateWithBlock(
        CFSTR("MotoliiLiveMIDI"), &g_client,
        ^(const MIDINotification* msg) {
          if (msg && (msg->messageID == kMIDIMsgObjectAdded ||
                      msg->messageID == kMIDIMsgSetupChanged)) {
            connect_all_sources();
          }
        });
    if (st != noErr) return false;
    st = MIDIInputPortCreateWithBlock(
        g_client, CFSTR("MotoliiIn"), &g_inPort,
        ^(const MIDIPacketList* list, void*) {
          if (!list) return;
          const MIDIPacket* pkt = &list->packet[0];
          for (UInt32 i = 0; i < list->numPackets; ++i) {
            handle_midi_packet(pkt);
            pkt = MIDIPacketNext(pkt);
          }
        });
    if (st != noErr) return false;
    connect_all_sources();
    g_midi_ok.store(true);
    return true;
  }
}

}  // namespace motolii
