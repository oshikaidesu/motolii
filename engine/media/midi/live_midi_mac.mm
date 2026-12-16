// Apple CoreMIDI listener that auto-connects all live MIDI sources into
// Motolii's shared LiveMidiStore.
#import <CoreMIDI/CoreMIDI.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <atomic>
#include <cstdint>

#include "media/midi/live_input.h"

namespace motolii {

namespace {

std::atomic<bool> g_midi_started{false};
std::atomic<bool> g_midi_ok{false};
MIDIClientRef g_client = 0;
std::atomic<MIDIPortRef> g_inPort{0};

void handle_midi_packet(const MIDIPacket* pkt) {
  if (!pkt || pkt->length == 0) return;
  const uint8_t* p = pkt->data;
  const size_t n = pkt->length;
  size_t i = 0;
  uint8_t running = 0;
  while (i < n) {
    const uint8_t b = p[i];
    if (b >= 0xF8) {
      ++i;  // real-time status never alters running status
      continue;
    }
    if (b == 0xF0) {
      running = 0;
      ++i;
      while (i < n && p[i] != 0xF7) {
        // Real-time messages may be interleaved inside SysEx.
        if (p[i] >= 0xF8) {
          ++i;
          continue;
        }
        if (p[i] & 0x80) break;  // terminated by another non-RT status
        ++i;
      }
      if (i < n && p[i] == 0xF7) ++i;
      continue;
    }
    if (b >= 0xF1 && b <= 0xF7) {
      // System Common messages clear running status and carry fixed data bytes.
      running = 0;
      const size_t skip = (b == 0xF2) ? 3 : ((b == 0xF1 || b == 0xF3) ? 2 : 1);
      i += std::min(skip, n - i);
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
    if ((p[i] & 0x80) || (need == 2 && (p[i + 1] & 0x80))) {
      // Unexpected status byte in data position; resync on next iteration.
      continue;
    }
    const uint8_t d1 = p[i];
    const uint8_t d2 = need == 2 ? p[i + 1] : 0;
    i += need;
    live_midi_inject_message(running, d1, d2);
  }
}

void connect_all_sources() {
  const MIDIPortRef port = g_inPort.load(std::memory_order_acquire);
  if (!port) return;
  const ItemCount count = MIDIGetNumberOfSources();
  for (ItemCount i = 0; i < count; ++i) {
    MIDIEndpointRef src = MIDIGetSource(i);
    if (src) MIDIPortConnectSource(port, src, nullptr);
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
    MIDIPortRef port = 0;
    st = MIDIInputPortCreateWithBlock(
        g_client, CFSTR("MotoliiIn"), &port,
        ^(const MIDIPacketList* list, void*) {
          if (!list) return;
          const MIDIPacket* pkt = &list->packet[0];
          for (UInt32 i = 0; i < list->numPackets; ++i) {
            handle_midi_packet(pkt);
            pkt = MIDIPacketNext(pkt);
          }
        });
    if (st != noErr) return false;
    g_inPort.store(port, std::memory_order_release);
    connect_all_sources();
    g_midi_ok.store(true);
    return true;
  }
}

}  // namespace motolii
