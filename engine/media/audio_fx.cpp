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

struct AudioFxOp {
  enum Kind {
    Lowpass,
    Highpass,
    Bandpass,
    Echo,
    Reverb,
    Eq,
    Comp,
    Pan,
    Gain,
  } kind;
  double a = 0.0, b = 0.0, c = 0.0;
};

std::vector<AudioFxOp> parse_ops(const std::string& raw) {
  std::vector<AudioFxOp> ops;
  for (const std::string& tok : split_tokens(raw)) {
    const size_t eq = tok.find('=');
    std::string key = eq == std::string::npos ? tok : tok.substr(0, eq);
    for (char& ch : key) ch = (char)std::tolower((unsigned char)ch);
    const std::string val = eq == std::string::npos ? "" : tok.substr(eq + 1);
    const std::vector<double> nums = parse_nums(val);

    if (key == "lowpass" || key == "lpf") {
      ops.push_back({AudioFxOp::Lowpass,
                     std::clamp(nums.empty() ? 1200.0 : nums[0], 20.0, 20000.0)});
    } else if (key == "highpass" || key == "hpf") {
      ops.push_back({AudioFxOp::Highpass,
                     std::clamp(nums.empty() ? 250.0 : nums[0], 20.0, 20000.0)});
    } else if (key == "bandpass" || key == "bpf") {
      const double lo =
          std::clamp(nums.size() > 0 ? nums[0] : 300.0, 20.0, 19000.0);
      const double hi =
          std::clamp(nums.size() > 1 ? nums[1] : 3000.0, lo + 20.0, 20000.0);
      ops.push_back({AudioFxOp::Bandpass, lo, hi});
    } else if (key == "echo") {
      ops.push_back(
          {AudioFxOp::Echo,
           std::clamp(nums.size() > 0 ? nums[0] : 220.0, 10.0, 2000.0),
           std::clamp(nums.size() > 1 ? nums[1] : 0.4, 0.01, 0.95)});
    } else if (key == "reverb") {
      ops.push_back(
          {AudioFxOp::Reverb,
           std::clamp(nums.size() > 0 ? nums[0] : 0.65, 0.05, 1.0),
           std::clamp(nums.size() > 1 ? nums[1] : 0.4, 0.0, 1.0)});
    } else if (key == "eq") {
      ops.push_back(
          {AudioFxOp::Eq,
           std::clamp(nums.size() > 0 ? nums[0] : 0.0, -24.0, 12.0),
           std::clamp(nums.size() > 1 ? nums[1] : 0.0, -24.0, 12.0),
           std::clamp(nums.size() > 2 ? nums[2] : 0.0, -24.0, 12.0)});
    } else if (key == "comp" || key == "compress") {
      ops.push_back(
          {AudioFxOp::Comp,
           std::clamp(nums.size() > 0 ? nums[0] : 0.4, 0.05, 1.0),
           std::clamp(nums.size() > 1 ? nums[1] : 4.0, 1.0, 20.0)});
    } else if (key == "pan") {
      ops.push_back(
          {AudioFxOp::Pan,
           std::clamp(nums.size() > 0 ? nums[0] : 0.0, -1.0, 1.0)});
    } else if (key == "gain") {
      ops.push_back(
          {AudioFxOp::Gain,
           std::clamp(nums.size() > 0 ? nums[0] : 1.0, 0.0, 10.0)});
    }
  }
  return ops;
}

}  // namespace

std::string audio_fx_gst(const std::string& spec) {
  const std::string raw = expand_preset(spec);
  if (raw.empty()) return "";
  if (raw.rfind("gst:", 0) == 0) return trim(raw.substr(4));
  if (raw.rfind("af:", 0) == 0) return "";

  std::vector<std::string> elems;
  for (const AudioFxOp& op : parse_ops(raw)) {
    switch (op.kind) {
      case AudioFxOp::Lowpass:
        elems.push_back("audiocheblimit mode=low-pass cutoff=" + fmt(op.a));
        break;
      case AudioFxOp::Highpass:
        elems.push_back("audiocheblimit mode=high-pass cutoff=" + fmt(op.a));
        break;
      case AudioFxOp::Bandpass:
        elems.push_back("audiochebband lower-frequency=" + fmt(op.a) +
                        " upper-frequency=" + fmt(op.b));
        break;
      case AudioFxOp::Echo: {
        const long long ns = (long long)std::llround(op.a * 1000000.0);
        elems.push_back("audioecho max-delay=2000000000 delay=" +
                        std::to_string(ns) + " intensity=" + fmt(op.b) +
                        " feedback=" + fmt(op.b * 0.5));
        break;
      }
      case AudioFxOp::Reverb:
        elems.push_back("freeverb room-size=" + fmt(op.a) +
                        " damping=" + fmt(op.b) + " level=" +
                        fmt(0.25 + 0.55 * op.a));
        break;
      case AudioFxOp::Eq:
        elems.push_back("equalizer-3bands band0=" + fmt(op.a) +
                        " band1=" + fmt(op.b) + " band2=" + fmt(op.c));
        break;
      case AudioFxOp::Comp:
        // GStreamer audiodynamic compressor uses slope (1/ratio: 0.25 = 4:1).
        elems.push_back("audiodynamic characteristics=soft-knee mode=compressor "
                        "threshold=" + fmt(op.a) + " ratio=" + fmt(1.0 / op.b));
        break;
      case AudioFxOp::Pan:
        elems.push_back("audiopanorama panorama=" + fmt(op.a));
        break;
      case AudioFxOp::Gain:
        elems.push_back("audioamplify amplification=" + fmt(op.a));
        break;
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
  for (const AudioFxOp& op : parse_ops(raw)) {
    switch (op.kind) {
      case AudioFxOp::Lowpass:
        filters.push_back("lowpass=f=" + fmt(op.a));
        break;
      case AudioFxOp::Highpass:
        filters.push_back("highpass=f=" + fmt(op.a));
        break;
      case AudioFxOp::Bandpass:
        filters.push_back("highpass=f=" + fmt(op.a) + ",lowpass=f=" + fmt(op.b));
        break;
      case AudioFxOp::Echo:
        filters.push_back("aecho=0.8:0.88:" + fmt(op.a) + ":" + fmt(op.b));
        break;
      case AudioFxOp::Reverb: {
        const double d1 = 25.0 + 45.0 * op.a;
        const double d2 = 55.0 + 95.0 * op.a;
        const double d3 = 90.0 + 160.0 * op.a;
        const double g1 = std::clamp(0.55 * op.a * (1.0 - 0.3 * op.b), 0.05, 0.9);
        const double g2 = std::clamp(g1 * 0.7, 0.05, 0.85);
        const double g3 = std::clamp(g1 * 0.45, 0.05, 0.8);
        filters.push_back("aecho=0.8:0.88:" + fmt(d1) + "|" + fmt(d2) + "|" +
                          fmt(d3) + ":" + fmt(g1) + "|" + fmt(g2) + "|" +
                          fmt(g3));
        break;
      }
      case AudioFxOp::Eq:
        if (std::fabs(op.a) > 0.01)
          filters.push_back("equalizer=f=100:t=q:w=1:g=" + fmt(op.a));
        if (std::fabs(op.b) > 0.01)
          filters.push_back("equalizer=f=1100:t=q:w=1:g=" + fmt(op.b));
        if (std::fabs(op.c) > 0.01)
          filters.push_back("equalizer=f=6000:t=q:w=1:g=" + fmt(op.c));
        break;
      case AudioFxOp::Comp:
        filters.push_back("acompressor=threshold=" + fmt(op.a) +
                          ":ratio=" + fmt(op.b));
        break;
      case AudioFxOp::Pan:
        filters.push_back("stereotools=balance_out=" + fmt(op.a));
        break;
      case AudioFxOp::Gain:
        filters.push_back("volume=" + fmt(op.a));
        break;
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
