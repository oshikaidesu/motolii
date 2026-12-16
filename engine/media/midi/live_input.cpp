// UDP OSC 1.0 receiver and shared live MIDI state store.
#include "media/midi/live_input.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#ifndef _WIN32
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

namespace motolii {

namespace {

struct OscEntry {
  std::vector<double> numbers;
  std::string text;
};

std::mutex& osc_mutex() {
  static auto* m = new std::mutex;
  return *m;
}

std::map<std::string, OscEntry>& osc_store() {
  static auto* s = new std::map<std::string, OscEntry>;
  return *s;
}

std::atomic<int> g_osc_port{0};
std::atomic<bool> g_osc_started{false};
std::atomic<bool> g_osc_listening{false};

uint32_t read_be32(const uint8_t* p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
         ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

uint64_t read_be64(const uint8_t* p) {
  return ((uint64_t)read_be32(p) << 32) | (uint64_t)read_be32(p + 4);
}

// Reads a 4-byte padded NUL-terminated OSC string and advances `pos`.
bool read_osc_string(const uint8_t* data, size_t len, size_t& pos,
                     std::string& out) {
  if (pos >= len) return false;
  size_t end = pos;
  while (end < len && data[end] != 0) ++end;
  if (end >= len) return false;
  out.assign((const char*)data + pos, end - pos);
  pos = (end + 4) & ~(size_t)3;
  return pos <= len;
}

bool parse_osc_impl(const uint8_t* data, size_t len, int depth) {
  if (!data || len < 4 || depth > 8) return false;
  if (len >= 16 && std::memcmp(data, "#bundle\0", 8) == 0) {
    size_t pos = 16;  // skip "#bundle\0" + 8-byte timetag
    bool any = false;
    while (pos + 4 <= len) {
      const uint32_t elemLen = read_be32(data + pos);
      pos += 4;
      if (elemLen == 0 || pos + elemLen > len) break;
      any = parse_osc_impl(data + pos, elemLen, depth + 1) || any;
      pos += elemLen;
    }
    return any;
  }
  if (data[0] != '/') return false;
  size_t pos = 0;
  std::string addr, tags;
  if (!read_osc_string(data, len, pos, addr)) return false;
  if (pos >= len || data[pos] != ',') return false;
  if (!read_osc_string(data, len, pos, tags)) return false;

  std::vector<double> nums;
  std::string text;
  for (size_t i = 1; i < tags.size(); ++i) {
    switch (tags[i]) {
      case 'f': {
        if (pos + 4 > len) return false;
        const uint32_t bits = read_be32(data + pos);
        pos += 4;
        float f = 0.f;
        std::memcpy(&f, &bits, sizeof(float));
        nums.push_back((double)f);
        break;
      }
      case 'i': {
        if (pos + 4 > len) return false;
        const int32_t v = (int32_t)read_be32(data + pos);
        pos += 4;
        nums.push_back((double)v);
        break;
      }
      case 'd': {
        if (pos + 8 > len) return false;
        const uint64_t bits = read_be64(data + pos);
        pos += 8;
        double d = 0.0;
        std::memcpy(&d, &bits, sizeof(double));
        nums.push_back(d);
        break;
      }
      case 'h': {
        if (pos + 8 > len) return false;
        const int64_t v = (int64_t)read_be64(data + pos);
        pos += 8;
        nums.push_back((double)v);
        break;
      }
      case 's':
      case 'S': {
        std::string s;
        if (!read_osc_string(data, len, pos, s)) return false;
        if (text.empty()) text = std::move(s);
        break;
      }
      case 'T':
        nums.push_back(1.0);
        break;
      case 'F':
      case 'N':
      case 'I':
        nums.push_back(0.0);
        break;
      case 'b': {
        if (pos + 4 > len) return false;
        const uint32_t blen = read_be32(data + pos);
        pos += 4;
        const size_t padded = ((size_t)blen + 3u) & ~(size_t)3;
        if (pos + padded > len) return false;
        pos += padded;
        break;
      }
      case 't': {
        if (pos + 8 > len) return false;
        pos += 8;
        break;
      }
      case 'c':
      case 'r':
      case 'm': {
        if (pos + 4 > len) return false;
        pos += 4;
        break;
      }
      case '[':
      case ']':
        break;
      default:
        // Unknown argument width; stop decoding so subsequent offsets never misalign.
        i = tags.size();
        break;
    }
  }
  osc_inject(addr, nums, text);
  return true;
}

// Per-channel live MIDI state protected by a global mutex.
struct LiveMidiChannel {
  std::map<int, double> notes;  // pitch -> vel 0..1
  std::map<int, double> cc;     // cc# -> 0..1
  int lastPitch = 0;
  double lastVel = 0.0;
  double bend = 0.0;
  uint64_t seq = 0;
};

struct LiveMidiStore {
  std::mutex lock;
  LiveMidiChannel ch[16];
  uint64_t nextSeq = 1;
};

LiveMidiStore& midi_store() {
  static auto* s = new LiveMidiStore;
  return *s;
}

const char* osc_bind_env() {
  if (const char* env = std::getenv("MOTOLII_OSC_BIND"); env && *env)
    return env;
  if (const char* env = std::getenv("MOTOLII_LIVE_BIND"); env && *env)
    return env;
  return nullptr;
}

int osc_bind_port_from_env() {
  const char* env = osc_bind_env();
  if (!env) return 0;
  std::string spec(env);
  const size_t colon = spec.rfind(':');
  if (colon == std::string::npos) return 0;
  const int p = std::atoi(spec.c_str() + colon + 1);
  return (p > 0 && p < 65536) ? p : 0;
}

#ifndef _WIN32
// Defaults to loopback so unauthenticated UDP OSC is never exposed to the LAN
// unless the user opts in via MOTOLII_OSC_BIND / MOTOLII_LIVE_BIND.
in_addr parse_osc_bind_addr() {
  in_addr out{};
  out.s_addr = htonl(INADDR_LOOPBACK);
  const char* env = osc_bind_env();
  if (!env) return out;
  std::string host(env);
  if (const size_t colon = host.rfind(':'); colon != std::string::npos)
    host.resize(colon);
  if (host.empty() || host == "localhost") {
    out.s_addr = htonl(INADDR_LOOPBACK);
  } else if (host == "*") {
    out.s_addr = htonl(INADDR_ANY);
  } else {
    in_addr parsed{};
    if (::inet_pton(AF_INET, host.c_str(), &parsed) == 1) out = parsed;
  }
  return out;
}

void set_fd_nonblock_cloexec(int fd) {
  if (fd < 0) return;
  const int fl = ::fcntl(fd, F_GETFL, 0);
  if (fl >= 0) ::fcntl(fd, F_SETFL, fl | O_NONBLOCK);
  const int fdfl = ::fcntl(fd, F_GETFD, 0);
  if (fdfl >= 0) ::fcntl(fd, F_SETFD, fdfl | FD_CLOEXEC);
}

// Owns the UDP OSC receiver thread and joins it cleanly at process shutdown.
struct OscReceiver {
  std::mutex mu;
  std::atomic<bool> stop{false};
  bool destroyed = false;
  int fd = -1;
  int wakePipe[2] = {-1, -1};
  std::thread worker;

  bool start(int port) {
    std::lock_guard<std::mutex> guard(mu);
    if (destroyed) return false;
    if (g_osc_listening.load(std::memory_order_acquire)) return true;
    const int target = port > 0 ? port : osc_port();
    const int sock = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (sock < 0) return false;
    int reuse = 1;
    ::setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
#ifdef SO_REUSEPORT
    ::setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &reuse, sizeof(reuse));
#endif
    set_fd_nonblock_cloexec(sock);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr = parse_osc_bind_addr();
    addr.sin_port = htons((uint16_t)target);
    if (::bind(sock, (const sockaddr*)&addr, sizeof(addr)) != 0) {
      ::close(sock);
      return false;
    }
    int pipes[2] = {-1, -1};
    if (::pipe(pipes) == 0) {
      set_fd_nonblock_cloexec(pipes[0]);
      set_fd_nonblock_cloexec(pipes[1]);
    }
    // Ensure global OSC store exists before the worker thread starts writing.
    (void)osc_mutex();
    (void)osc_store();
    fd = sock;
    wakePipe[0] = pipes[0];
    wakePipe[1] = pipes[1];
    stop.store(false, std::memory_order_release);
    g_osc_port.store(target, std::memory_order_relaxed);
    g_osc_started.store(true, std::memory_order_relaxed);
    g_osc_listening.store(true, std::memory_order_release);
    worker = std::thread([this, sockFd = sock, wakeRead = pipes[0]]() {
      uint8_t buf[65536];
      struct pollfd pfds[2]{};
      pfds[0].fd = sockFd;
      pfds[0].events = POLLIN;
      pfds[1].fd = wakeRead;
      pfds[1].events = POLLIN;
      const nfds_t nfds = wakeRead >= 0 ? 2 : 1;
      while (!stop.load(std::memory_order_acquire)) {
        const int rc = ::poll(pfds, nfds, 100);
        if (rc <= 0) continue;
        if (wakeRead >= 0 && (pfds[1].revents & (POLLIN | POLLHUP | POLLERR)))
          break;
        if (pfds[0].revents & POLLIN) {
          for (;;) {
            const ssize_t n = ::recv(sockFd, buf, sizeof(buf), MSG_DONTWAIT);
            if (n <= 0) break;
            osc_parse_packet(buf, (size_t)n);
          }
        } else if (pfds[0].revents & (POLLERR | POLLHUP | POLLNVAL)) {
          break;
        }
      }
    });
    return true;
  }

  ~OscReceiver() {
    std::thread toJoin;
    int closeSock = -1;
    int closeRead = -1;
    int closeWrite = -1;
    {
      std::lock_guard<std::mutex> guard(mu);
      destroyed = true;
      stop.store(true, std::memory_order_release);
      if (wakePipe[1] >= 0) {
        const uint8_t byte = 1;
        (void)::write(wakePipe[1], &byte, 1);
      }
      toJoin = std::move(worker);
      closeSock = fd;
      fd = -1;
      closeRead = wakePipe[0];
      closeWrite = wakePipe[1];
      wakePipe[0] = -1;
      wakePipe[1] = -1;
      g_osc_listening.store(false, std::memory_order_release);
    }
    if (toJoin.joinable()) toJoin.join();
    if (closeSock >= 0) ::close(closeSock);
    if (closeRead >= 0) ::close(closeRead);
    if (closeWrite >= 0) ::close(closeWrite);
  }
};

OscReceiver& osc_receiver() {
  static OscReceiver rx;
  return rx;
}
#endif

}  // namespace

int osc_port() {
  const int cur = g_osc_port.load(std::memory_order_relaxed);
  if (cur > 0) return cur;
  if (const char* env = std::getenv("MOTOLII_OSC_PORT"); env && *env) {
    const int p = std::atoi(env);
    if (p > 0 && p < 65536) return p;
  }
  if (const int bindPort = osc_bind_port_from_env(); bindPort > 0)
    return bindPort;
  return 9000;
}

bool osc_ensure_started(int port) {
#ifdef _WIN32
  (void)port;
  return false;
#else
  return osc_receiver().start(port);
#endif
}

bool osc_parse_packet(const uint8_t* data, size_t len) {
  return parse_osc_impl(data, len, 0);
}

void osc_inject(const std::string& address, const std::vector<double>& numbers,
                const std::string& text) {
  if (address.empty()) return;
  std::lock_guard<std::mutex> guard(osc_mutex());
  auto& store = osc_store();
  if (store.size() >= 4096 && store.find(address) == store.end()) return;
  auto& e = store[address];
  e.numbers = numbers;
  e.text = text;
}

void osc_clear() {
  std::lock_guard<std::mutex> guard(osc_mutex());
  osc_store().clear();
}

double osc_get(const std::string& address, double fallback) {
  std::lock_guard<std::mutex> guard(osc_mutex());
  const auto it = osc_store().find(address);
  if (it == osc_store().end() || it->second.numbers.empty()) return fallback;
  return it->second.numbers[0];
}

std::vector<double> osc_vec(const std::string& address) {
  std::lock_guard<std::mutex> guard(osc_mutex());
  const auto it = osc_store().find(address);
  return it == osc_store().end() ? std::vector<double>{} : it->second.numbers;
}

std::string osc_text(const std::string& address) {
  std::lock_guard<std::mutex> guard(osc_mutex());
  const auto it = osc_store().find(address);
  return it == osc_store().end() ? std::string{} : it->second.text;
}

std::vector<std::string> osc_keys() {
  std::lock_guard<std::mutex> guard(osc_mutex());
  std::vector<std::string> out;
  out.reserve(osc_store().size());
  for (const auto& [k, _] : osc_store()) out.push_back(k);
  return out;
}

void live_midi_inject_message(uint8_t status, uint8_t data1, uint8_t data2) {
  const uint8_t kind = status & 0xF0;
  const int channel = status & 0x0F;
  LiveMidiStore& s = midi_store();
  std::lock_guard<std::mutex> guard(s.lock);
  LiveMidiChannel& c = s.ch[channel];
  if (kind == 0x90 && data2 > 0) {
    const double vel = std::clamp((double)data2 / 127.0, 0.0, 1.0);
    c.notes[data1] = vel;
    c.lastPitch = data1;
    c.lastVel = vel;
    c.seq = s.nextSeq++;
  } else if (kind == 0x80 || (kind == 0x90 && data2 == 0)) {
    c.notes.erase(data1);
    if (c.notes.empty()) {
      c.lastVel = 0.0;
    } else {
      const auto last = std::prev(c.notes.end());
      c.lastPitch = last->first;
      c.lastVel = last->second;
    }
  } else if (kind == 0xB0) {
    c.cc[data1] = std::clamp((double)data2 / 127.0, 0.0, 1.0);
  } else if (kind == 0xE0) {
    const int val = ((int)data2 << 7) | (int)data1;
    c.bend = std::clamp(((double)val - 8192.0) / 8192.0, -1.0, 1.0);
  }
}

void live_midi_clear() {
  LiveMidiStore& s = midi_store();
  std::lock_guard<std::mutex> guard(s.lock);
  for (auto& c : s.ch) c = {};
  s.nextSeq = 1;
}

LiveMidiSnapshot live_midi_read(int channel) {
  LiveMidiSnapshot out;
  LiveMidiStore& s = midi_store();
  std::lock_guard<std::mutex> guard(s.lock);
  const int lo = (channel >= 0 && channel < 16) ? channel : 0;
  const int hi = (channel >= 0 && channel < 16) ? channel : 15;
  uint64_t bestSeq = 0;
  for (int i = lo; i <= hi; ++i) {
    const LiveMidiChannel& c = s.ch[i];
    for (const auto& [p, v] : c.notes) out.notes.push_back({p, v});
    for (const auto& [num, val] : c.cc) out.cc[num] = val;
    if (!c.notes.empty() && c.seq >= bestSeq) {
      bestSeq = c.seq;
      out.pitch = c.lastPitch;
      out.velocity = c.lastVel;
      out.gate = 1.0;
    }
    if (c.bend != 0.0) out.bend = c.bend;
  }
  return out;
}

}  // namespace motolii
