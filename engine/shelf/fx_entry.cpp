// Runtime-agnostic shelf entry resolution, sketch marking, and header parsing.
#include "shelf/fx_entry.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <istream>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

std::vector<std::string> split_trimmed(const std::string& s, char by) {
  std::vector<std::string> out;
  std::stringstream in(s);
  for (std::string one; std::getline(in, one, by);) {
    const size_t a = one.find_first_not_of(' ');
    const size_t b = one.find_last_not_of(' ');
    out.push_back(a == std::string::npos ? "" : one.substr(a, b - a + 1));
  }
  return out;
}

bool has_known_effect_extension(const std::string& w) {
  for (const char* ae : {".anm2", ".obj2", ".anm", ".obj"}) {
    const size_t elen = std::strlen(ae);
    const size_t at = w.rfind(ae);
    if (at != std::string::npos &&
        (at + elen == w.size() || w[at + elen] == '#'))
      return true;
  }
  static const char* const kExts[] = {
      ".wgsl", ".fs",   ".glsl", ".frag", ".fsh", ".js",     ".mjs",
      ".json", ".am",   ".css",  ".plugin", ".aex", ".vision", ".onnx",
      ".vism", ".mat",  ".af",   ".py",   ".ts",  ".blend",
  };
  for (const char* e : kExts) {
    const size_t elen = std::strlen(e);
    if (w.size() >= elen && w.compare(w.size() - elen, std::string::npos, e) == 0)
      return true;
  }
  return false;
}

bool is_sketch_ident(char c) {
  return std::isalnum((unsigned char)c) || c == '_' || c == '$';
}

bool is_draw_call_to_mark(const std::string& src, size_t end,
                          const std::string& name, const std::string& last,
                          const std::string& out) {
  static const std::set<std::string> kDraws{
      "rect",  "square",     "ellipse",    "circle",    "arc", "line",
      "point", "triangle",   "quad",       "bezier",    "curve", "image",
      "text",  "background", "beginShape", "box",       "sphere", "plane",
      "cone",  "cylinder",   "torus",      "ellipsoid", "model",
  };
  size_t next = end;
  while (next < src.size() && (src[next] == ' ' || src[next] == '\t')) ++next;
  const size_t before = out.find_last_not_of(" \t\r\n");
  if (next >= src.size() || src[next] != '(' || !kDraws.count(name) ||
      last == "function" ||
      (before != std::string::npos && out[before] == '.'))
    return false;
  int deep = 0;
  size_t close = next;
  for (; close < src.size(); ++close) {
    if (src[close] == '(')
      ++deep;
    else if (src[close] == ')' && --deep == 0)
      break;
  }
  size_t after = close + 1;
  while (after < src.size() && std::isspace((unsigned char)src[after])) ++after;
  return after >= src.size() || src[after] != '{';
}

bool parse_group_directive(const std::string& line, std::string& group) {
  const size_t g = line.find_first_not_of(" \t", 2);
  if (g == std::string::npos || line.compare(g, 7, "--group") != 0)
    return false;
  if (g + 7 != line.size() && line[g + 7] != ':' && line[g + 7] != '\r')
    return false;
  const size_t colon = line.find(':', g);
  group = line.substr(colon == std::string::npos ? line.size() : colon + 1);
  group = group.substr(0, group.find(','));
  const size_t first = group.find_first_not_of(" \t");
  if (first == std::string::npos) {
    group.clear();
  } else {
    group.erase(0, first);
    group.erase(group.find_last_not_of(" \t\r") + 1);
  }
  return true;
}

bool parse_macro_param(const std::string& line, size_t colon,
                       ScriptParameter& k) {
  const size_t to = line.find("->", colon);
  const std::vector<std::string> head = split_trimmed(
      line.substr(colon + 1,
                  to == std::string::npos ? std::string::npos : to - colon - 1),
      ',');
  if (head.empty() || head[0].empty() || k.name.empty() ||
      to == std::string::npos)
    return false;
  for (const std::string& one : split_trimmed(line.substr(to + 2), ',')) {
    std::istringstream w(one);
    ScriptParameter::Turned t;
    if (w >> t.name >> t.low >> t.high) k.turns.push_back(t);
  }
  k.kind = "track";
  k.label = head[0];
  k.low = 0;
  k.high = 1;
  k.step = 0.01;
  k.usual = head.size() >= 2 ? std::atof(head[1].c_str()) : 0;
  return true;
}

bool parse_standard_param(const std::string& line, size_t colon,
                          ScriptParameter& k) {
  const std::vector<std::string> said =
      split_trimmed(line.substr(colon + 1), ',');
  if (said.empty() || k.name.empty()) return false;
  k.label = said[0];
  if (k.kind == "track" && said.size() >= 4) {
    k.low = std::atof(said[1].c_str());
    k.high = std::atof(said[2].c_str());
    k.usual = std::atof(said[3].c_str());
    k.step = said.size() >= 5 ? std::atof(said[4].c_str()) : 0;
    return true;
  }
  if (k.kind == "check") {
    k.low = 0;
    k.high = 1;
    k.usual = said.size() >= 2 ? std::atof(said[1].c_str()) : 0;
    k.step = 1;
    return true;
  }
  if (k.kind == "picture") {
    k.low = 0;
    k.high = 1e9;
    k.usual = 0;
    k.step = 1;
    return true;
  }
  if (k.kind == "sound" && said.size() >= 3) {
    k.low = 0;
    k.high = 1e9;
    k.usual = 0;
    k.step = 1;
    k.words = said[1] + " " + said[2];
    return true;
  }
  if (k.kind == "select" && said.size() >= 2) {
    for (size_t i = 1; i < said.size(); ++i)
      k.words += (i > 1 ? " " : "") + said[i];
    return true;
  }
  return false;
}

}  // namespace

std::string fx_entry_id(const std::string& entry) {
  if (entry.size() < 7 || entry[6] != ':') return "";
  for (int i = 0; i < 6; ++i) {
    const char c = entry[i];
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return "";
  }
  return entry.substr(0, 6);
}

std::string fx_entry_path(const std::string& entry) {
  return fx_entry_id(entry).empty() ? entry : entry.substr(7);
}

std::string fx_source(const std::string& f) {
  std::error_code wrong;
  if (std::filesystem::exists(f, wrong)) return f;
  // Strip duplicate suffix `~<digits>` before extension (e.g. `Glow~2.fs`).
  std::string base = f;
  const size_t slash = f.find_last_of("/\\");
  const size_t dot = f.rfind('.');
  if (dot != std::string::npos &&
      (slash == std::string::npos || dot > slash)) {
    const size_t tilde = f.rfind('~', dot);
    if (tilde != std::string::npos && tilde + 1 < dot &&
        (slash == std::string::npos || tilde > slash) &&
        std::all_of(f.begin() + (long)tilde + 1, f.begin() + (long)dot,
                    [](unsigned char c) { return std::isdigit(c); })) {
      base = f.substr(0, tilde) + f.substr(dot);
    }
  }
  return resolve_shelf_path(base);
}

std::string script_shelf_file(const std::string& file) {
  std::error_code wrong;
  if (file.find_first_of("/\\") == std::string::npos ||
      std::filesystem::exists(file, wrong))
    return file;
  static std::mutex one;
  std::lock_guard<std::mutex> hold(one);
  static std::map<std::string, std::map<std::string, std::string>> by;
  for (std::filesystem::path p = std::filesystem::path(file).parent_path();
       !p.empty() && p != p.parent_path(); p = p.parent_path()) {
    const std::string kind = p.filename().generic_string();
    if (kind != "effects" && kind != "create" && kind != "expressions" &&
        kind != "solids" && kind != "looks" && kind != "audio_fx" &&
        kind != "samples")
      continue;
    if (!by.count(kind)) {
      const auto shelf =
          (doc_engine("..") / "shelves" / kind).lexically_normal();
      auto& names = by[kind];
      for (const auto& e :
           std::filesystem::recursive_directory_iterator(shelf, wrong))
        names.emplace(e.path().filename().generic_string(),
                      e.path().generic_string());
    }
    const auto at =
        by[kind].find(std::filesystem::path(file).filename().generic_string());
    return at == by[kind].end() ? file : at->second;
  }
  return file;
}

std::vector<std::string> script_files(const std::string& word) {
  std::vector<std::string> all;
  std::istringstream each(word);
  for (std::string w; each >> w;) {
    if (!all.empty() && all.back().find_first_of("/\\") != std::string::npos &&
        !has_known_effect_extension(all.back()))
      all.back() += " " + w;
    else
      all.push_back(w);
  }
  for (std::string& f : all) {
    if (const std::string id = fx_entry_id(f); id.empty())
      f = script_shelf_file(f);
    else
      f = id + ":" + script_shelf_file(f.substr(id.size() + 1));
  }
  return all;
}

std::string sketch_marked(const std::string& src,
                          std::vector<SketchLine>* lines) {
  std::string out, last;
  int line = 1, seen = 0;
  for (size_t i = 0; i < src.size();) {
    const char c = src[i];
    if (c == '\n') ++line;
    if (c == '/' && i + 1 < src.size() && src[i + 1] == '/') {
      const size_t end = std::min(src.find('\n', i), src.size());
      out.append(src, i, end - i);
      i = end;
    } else if (c == '/' && i + 1 < src.size() && src[i + 1] == '*') {
      const size_t end = std::min(src.find("*/", i + 2), src.size() - 2) + 2;
      line += (int)std::count(src.begin() + (long)i, src.begin() + (long)end,
                              '\n');
      out.append(src, i, end - i);
      i = end;
    } else if (c == '"' || c == '\'' || c == '`') {
      size_t end = i + 1;
      while (end < src.size() && src[end] != c &&
             (c == '`' || src[end] != '\n'))
        end += src[end] == '\\' ? 2 : 1;
      end = std::min(end + 1, src.size());
      line += (int)std::count(src.begin() + (long)i, src.begin() + (long)end,
                              '\n');
      out.append(src, i, end - i);
      i = end;
    } else if (is_sketch_ident(c)) {
      size_t end = i;
      while (end < src.size() && is_sketch_ident(src[end])) ++end;
      const std::string name = src.substr(i, end - i);
      if (is_draw_call_to_mark(src, end, name, last, out)) {
        out += "__at(" + std::to_string(line) + "," + name + ")";
        if (lines && seen != line) {
          lines->push_back({line, name});
          seen = line;
        }
      } else {
        out += name;
      }
      last = name;
      i = end;
    } else {
      if (!std::isspace((unsigned char)c)) last.clear();
      out += c;
      ++i;
    }
  }
  return out;
}

std::vector<ScriptParameter> script_header_parameters(std::istream& from) {
  std::vector<ScriptParameter> parameters;
  std::string group;
  for (std::string line; std::getline(from, line);) {
    if (line.rfind("//", 0) != 0) {
      if (line.find_first_not_of(" \t\r") == std::string::npos) continue;
      break;
    }
    if (parse_group_directive(line, group)) continue;
    const size_t dash = line.find("--");
    const size_t at = line.find('@');
    const size_t colon = line.find(':');
    if (dash == std::string::npos || at == std::string::npos ||
        colon == std::string::npos || !(dash < at && at < colon))
      continue;
    ScriptParameter k;
    k.kind = line.substr(dash + 2, at - dash - 2);
    k.name = line.substr(at + 1, colon - at - 1);
    if (k.kind == "macro") {
      if (parse_macro_param(line, colon, k)) parameters.push_back(k);
      continue;
    }
    if (!parse_standard_param(line, colon, k)) continue;
    k.group = group;
    parameters.push_back(k);
  }
  std::stable_partition(
      parameters.begin(), parameters.end(),
      [](const ScriptParameter& k) { return !k.turns.empty(); });
  for (const ScriptParameter& m : parameters) {
    for (const ScriptParameter::Turned& t : m.turns) {
      for (ScriptParameter& k : parameters) {
        if (k.name == t.name && k.turns.empty() && k.by.empty()) {
          k.by = m.name;
          k.label += " ← " + m.label;
          if (k.group.empty()) k.group = "Advanced";
        }
      }
    }
  }
  return parameters;
}

void script_first(const std::string& file,
                  std::vector<ScriptParameter>& parameters) {
  static std::mutex hold;
  using FolderValues = std::map<std::string, std::map<std::string, double>>;
  static std::map<std::string, std::pair<long long, FolderValues>> read;
  const size_t slash = file.find_last_of("/\\");
  if (slash == std::string::npos) return;
  const std::string table = file.substr(0, slash) + "/first.tsv";
  const std::string name = file.substr(slash + 1);
  std::error_code missing;
  const auto written = std::filesystem::last_write_time(table, missing);
  const long long when =
      missing ? -1 : (long long)written.time_since_epoch().count();
  std::lock_guard<std::mutex> one(hold);
  auto& [stamp, values] = read[table];
  if (stamp != when) {
    stamp = when;
    values.clear();
    std::ifstream in(table);
    for (std::string line; std::getline(in, line);) {
      const std::vector<std::string> w = split_trimmed(line, '\t');
      if (w.size() >= 3 && !w[0].empty() && w[0][0] != '#')
        values[w[0]][w[1]] = std::atof(w[2].c_str());
    }
  }
  const auto own = values.find(name);
  if (own == values.end()) return;
  for (ScriptParameter& k : parameters) {
    if (const auto v = own->second.find(k.name); v != own->second.end())
      k.usual = v->second;
  }
}

}  // namespace motolii
