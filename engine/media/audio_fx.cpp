// Portable audio DSP filter compiler targeting GStreamer playbin audio-filter
// and ffmpeg filter_complex audio chains.
#include "media/audio_fx.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "community/quickjs/script.h"

namespace motolii {

namespace {

std::string trim(std::string s) {
  while (!s.empty() && std::isspace((unsigned char)s.front())) s.erase(0, 1);
  while (!s.empty() && std::isspace((unsigned char)s.back())) s.pop_back();
  return s;
}

std::string expand_preset(const std::string& spec) {
  const std::string clean = trim(spec);
  if (clean.empty()) return "";
  std::string path = clean;
  if (std::filesystem::path(path).extension() == ".af") {
    std::error_code ec;
    if (!std::filesystem::exists(path, ec)) path = script_shelf_file(path);
    std::ifstream in(path);
    if (in) {
      std::string joined;
      for (std::string line; std::getline(in, line);) {
        line = trim(line);
        if (line.empty() || line.rfind("//", 0) == 0 || line[0] == '#')
          continue;
        if (!joined.empty()) joined += " ";
        joined += line;
      }
      return joined;
    }
  }
  return clean;
}

std::vector<double> parse_nums(const std::string& s) {
  std::vector<double> out;
  std::stringstream ss(s);
  for (std::string tok; std::getline(ss, tok, ':');) {
    tok = trim(tok);
    if (!tok.empty()) out.push_back(std::atof(tok.c_str()));
  }
  return out;
}

std::vector<std::string> split_tokens(const std::string& raw) {
  std::vector<std::string> out;
  std::string cur;
  for (char c : raw) {
    if (c == ',' || c == ';' || std::isspace((unsigned char)c)) {
      if (!cur.empty()) out.push_back(cur), cur.clear();
    } else {
      cur.push_back(c);
    }
  }
  if (!cur.empty()) out.push_back(cur);
  return out;
}

std::string fmt(double v) {
  char buf[48];
  std::snprintf(buf, sizeof buf, "%.4g", v);
  return buf;
}

}  // namespace

std::string audio_fx_gst(const std::string& spec) {
  const std::string raw = expand_preset(spec);
  if (raw.empty()) return "";
  if (raw.rfind("gst:", 0) == 0) return trim(raw.substr(4));
  if (raw.rfind("af:", 0) == 0) return "";

  std::vector<std::string> elems;
  for (const std::string& tok : split_tokens(raw)) {
    const size_t eq = tok.find('=');
    std::string key = eq == std::string::npos ? tok : tok.substr(0, eq);
    for (char& c : key) c = (char)std::tolower((unsigned char)c);
    const std::string val = eq == std::string::npos ? "" : tok.substr(eq + 1);
    const std::vector<double> nums = parse_nums(val);

    if (key == "lowpass" || key == "lpf") {
      const double hz = std::clamp(nums.empty() ? 1200.0 : nums[0], 20.0, 20000.0);
      elems.push_back("audiocheblimit mode=low-pass cutoff=" + fmt(hz));
    } else if (key == "highpass" || key == "hpf") {
      const double hz = std::clamp(nums.empty() ? 250.0 : nums[0], 20.0, 20000.0);
      elems.push_back("audiocheblimit mode=high-pass cutoff=" + fmt(hz));
    } else if (key == "bandpass" || key == "bpf") {
      const double lo = std::clamp(nums.size() > 0 ? nums[0] : 300.0, 20.0, 19000.0);
      const double hi = std::clamp(nums.size() > 1 ? nums[1] : 3000.0, lo + 20.0, 20000.0);
      elems.push_back("audiochebband lower-frequency=" + fmt(lo) +
                      " upper-frequency=" + fmt(hi));
    } else if (key == "echo") {
      const double ms = std::clamp(nums.size() > 0 ? nums[0] : 220.0, 10.0, 2000.0);
      const double decay = std::clamp(nums.size() > 1 ? nums[1] : 0.4, 0.0, 0.95);
      const long long ns = (long long)std::llround(ms * 1000000.0);
      elems.push_back("audioecho max-delay=2000000000 delay=" +
                      std::to_string(ns) + " intensity=" + fmt(decay) +
                      " feedback=" + fmt(decay * 0.5));
    } else if (key == "reverb") {
      const double room = std::clamp(nums.size() > 0 ? nums[0] : 0.65, 0.0, 1.0);
      const double damp = std::clamp(nums.size() > 1 ? nums[1] : 0.4, 0.0, 1.0);
      elems.push_back("freeverb room-size=" + fmt(room) +
                      " damping=" + fmt(damp) + " level=" +
                      fmt(0.25 + 0.55 * room));
    } else if (key == "eq") {
      const double lo = std::clamp(nums.size() > 0 ? nums[0] : 0.0, -24.0, 12.0);
      const double mid = std::clamp(nums.size() > 1 ? nums[1] : 0.0, -24.0, 12.0);
      const double hi = std::clamp(nums.size() > 2 ? nums[2] : 0.0, -24.0, 12.0);
      elems.push_back("equalizer-3bands band0=" + fmt(lo) +
                      " band1=" + fmt(mid) + " band2=" + fmt(hi));
    } else if (key == "comp" || key == "compress") {
      const double thresh = std::clamp(nums.size() > 0 ? nums[0] : 0.4, 0.05, 1.0);
      const double ratio = std::clamp(nums.size() > 1 ? nums[1] : 4.0, 1.0, 20.0);
      // GStreamer audiodynamic compressor uses slope (1/ratio: 0.25 = 4:1 compression).
      elems.push_back("audiodynamic characteristics=soft-knee mode=compressor "
                      "threshold=" + fmt(thresh) + " ratio=" + fmt(1.0 / ratio));
    } else if (key == "pan") {
      const double p = std::clamp(nums.size() > 0 ? nums[0] : 0.0, -1.0, 1.0);
      elems.push_back("audiopanorama panorama=" + fmt(p));
    } else if (key == "gain") {
      const double g = std::clamp(nums.size() > 0 ? nums[0] : 1.0, 0.0, 10.0);
      elems.push_back("audioamplify amplification=" + fmt(g));
    }
  }
  if (elems.empty()) return "";
  std::string out = "audioconvert";
  for (const auto& e : elems) out += " ! " + e + " ! audioconvert";
  return out;
}

std::string audio_fx_ffmpeg(const std::string& spec) {
  const std::string raw = expand_preset(spec);
  if (raw.empty()) return "";
  if (raw.rfind("af:", 0) == 0) {
    // Reject shell metacharacters since ffmpeg filter_complex runs in double quotes.
    std::string pass = trim(raw.substr(3));
    if (pass.find_first_of("\"`$\n\r\\") != std::string::npos) return "";
    return pass;
  }
  if (raw.rfind("gst:", 0) == 0) return "";

  std::vector<std::string> filters;
  for (const std::string& tok : split_tokens(raw)) {
    const size_t eq = tok.find('=');
    std::string key = eq == std::string::npos ? tok : tok.substr(0, eq);
    for (char& c : key) c = (char)std::tolower((unsigned char)c);
    const std::string val = eq == std::string::npos ? "" : tok.substr(eq + 1);
    const std::vector<double> nums = parse_nums(val);

    if (key == "lowpass" || key == "lpf") {
      const double hz = std::clamp(nums.empty() ? 1200.0 : nums[0], 20.0, 20000.0);
      filters.push_back("lowpass=f=" + fmt(hz));
    } else if (key == "highpass" || key == "hpf") {
      const double hz = std::clamp(nums.empty() ? 250.0 : nums[0], 20.0, 20000.0);
      filters.push_back("highpass=f=" + fmt(hz));
    } else if (key == "bandpass" || key == "bpf") {
      const double lo = std::clamp(nums.size() > 0 ? nums[0] : 300.0, 20.0, 19000.0);
      const double hi = std::clamp(nums.size() > 1 ? nums[1] : 3000.0, lo + 20.0, 20000.0);
      filters.push_back("highpass=f=" + fmt(lo) + ",lowpass=f=" + fmt(hi));
    } else if (key == "echo") {
      const double ms = std::clamp(nums.size() > 0 ? nums[0] : 220.0, 10.0, 2000.0);
      const double decay = std::clamp(nums.size() > 1 ? nums[1] : 0.4, 0.01, 0.95);
      filters.push_back("aecho=0.8:0.88:" + fmt(ms) + ":" + fmt(decay));
    } else if (key == "reverb") {
      const double room = std::clamp(nums.size() > 0 ? nums[0] : 0.65, 0.05, 1.0);
      const double damp = std::clamp(nums.size() > 1 ? nums[1] : 0.4, 0.0, 1.0);
      const double d1 = 25.0 + 45.0 * room;
      const double d2 = 55.0 + 95.0 * room;
      const double d3 = 90.0 + 160.0 * room;
      const double g1 = std::clamp(0.55 * room * (1.0 - 0.3 * damp), 0.05, 0.9);
      const double g2 = std::clamp(g1 * 0.7, 0.05, 0.85);
      const double g3 = std::clamp(g1 * 0.45, 0.05, 0.8);
      filters.push_back("aecho=0.8:0.88:" + fmt(d1) + "|" + fmt(d2) + "|" +
                        fmt(d3) + ":" + fmt(g1) + "|" + fmt(g2) + "|" +
                        fmt(g3));
    } else if (key == "eq") {
      const double lo = std::clamp(nums.size() > 0 ? nums[0] : 0.0, -24.0, 12.0);
      const double mid = std::clamp(nums.size() > 1 ? nums[1] : 0.0, -24.0, 12.0);
      const double hi = std::clamp(nums.size() > 2 ? nums[2] : 0.0, -24.0, 12.0);
      if (std::fabs(lo) > 0.01)
        filters.push_back("equalizer=f=100:t=q:w=1:g=" + fmt(lo));
      if (std::fabs(mid) > 0.01)
        filters.push_back("equalizer=f=1100:t=q:w=1:g=" + fmt(mid));
      if (std::fabs(hi) > 0.01)
        filters.push_back("equalizer=f=6000:t=q:w=1:g=" + fmt(hi));
    } else if (key == "comp" || key == "compress") {
      const double thresh = std::clamp(nums.size() > 0 ? nums[0] : 0.4, 0.05, 1.0);
      const double ratio = std::clamp(nums.size() > 1 ? nums[1] : 4.0, 1.0, 20.0);
      filters.push_back("acompressor=threshold=" + fmt(thresh) +
                        ":ratio=" + fmt(ratio));
    } else if (key == "pan") {
      const double p = std::clamp(nums.size() > 0 ? nums[0] : 0.0, -1.0, 1.0);
      filters.push_back("stereotools=balance_out=" + fmt(p));
    } else if (key == "gain") {
      const double g = std::clamp(nums.size() > 0 ? nums[0] : 1.0, 0.0, 10.0);
      filters.push_back("volume=" + fmt(g));
    }
  }
  std::string out;
  for (size_t i = 0; i < filters.size(); ++i) {
    if (i > 0) out += ",";
    out += filters[i];
  }
  return out;
}

}  // namespace motolii
