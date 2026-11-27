// External CSV/JSON data loader with mtime-based hot-reload cache.
#include "document/scripts/data_bind.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include <rapidjson/document.h>
#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>

#include "base/file_read.h"
#include "community/quickjs/script.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

std::string json_str(const std::string& s) {
  rapidjson::StringBuffer sb;
  rapidjson::Writer<rapidjson::StringBuffer> w(sb);
  w.String(s.data(), (rapidjson::SizeType)s.size());
  return sb.GetString();
}

std::string trim_cell(std::string s) {
  while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) s.erase(0, 1);
  while (!s.empty() && (s.back() == ' ' || s.back() == '\t')) s.pop_back();
  return s;
}

// Parses RFC-4180 CSV (supports quoted fields, embedded commas/newlines, ""
// escapes, and UTF-8 BOM).
std::vector<std::vector<std::string>> parse_csv(const std::string& raw) {
  std::vector<std::vector<std::string>> rows;
  size_t i = 0;
  if (raw.size() >= 3 && (unsigned char)raw[0] == 0xEF &&
      (unsigned char)raw[1] == 0xBB && (unsigned char)raw[2] == 0xBF) {
    i = 3;
  }
  std::vector<std::string> row;
  std::string cell;
  bool inQuotes = false;
  while (i < raw.size()) {
    const char c = raw[i];
    if (inQuotes) {
      if (c == '"') {
        if (i + 1 < raw.size() && raw[i + 1] == '"') {
          cell.push_back('"');
          i += 2;
        } else {
          inQuotes = false;
          ++i;
        }
      } else {
        cell.push_back(c);
        ++i;
      }
    } else {
      if (c == '"' && cell.empty()) {
        inQuotes = true;
        ++i;
      } else if (c == ',') {
        row.push_back(std::move(cell));
        cell.clear();
        ++i;
      } else if (c == '\r' || c == '\n') {
        row.push_back(std::move(cell));
        cell.clear();
        if (c == '\r' && i + 1 < raw.size() && raw[i + 1] == '\n') ++i;
        ++i;
        if (!(row.size() == 1 && row[0].empty())) rows.push_back(std::move(row));
        row.clear();
      } else {
        cell.push_back(c);
        ++i;
      }
    }
  }
  if (!cell.empty() || !row.empty()) {
    row.push_back(std::move(cell));
    if (!(row.size() == 1 && row[0].empty())) rows.push_back(std::move(row));
  }
  return rows;
}

bool parse_strict_number(const std::string& s, double& out) {
  const std::string t = trim_cell(s);
  if (t.empty()) return false;
  char* end = nullptr;
  const double v = std::strtod(t.c_str(), &end);
  if (!end || *end != '\0' || !std::isfinite(v)) return false;
  out = v;
  return true;
}

struct CachedTable {
  std::filesystem::file_time_type stamp{};
  std::vector<std::string> headers;
  std::vector<std::string> rowJson;  // serialized JSON per row
  std::string rawJson;               // full parsed JSON for JSON files
};

std::string resolve_data_path(const std::string& file) {
  if (file.empty()) return "";
  std::error_code ec;
  if (std::filesystem::exists(file, ec)) return file;
  const std::string shelf = script_shelf_file(file);
  if (!shelf.empty() && std::filesystem::exists(shelf, ec)) return shelf;
  for (const auto& dir : doc_folders("samples")) {
    const auto cand = dir / file;
    if (std::filesystem::exists(cand, ec)) return cand.generic_string();
  }
  return file;
}

CachedTable load_table(const std::string& path) {
  CachedTable tbl;
  const std::string text = read_text(path);
  if (text.empty()) return tbl;
  std::string ext = std::filesystem::path(path).extension().generic_string();
  for (char& c : ext) c = (char)std::tolower((unsigned char)c);

  if (ext == ".json") {
    rapidjson::Document doc;
    doc.Parse(text.c_str());
    if (doc.HasParseError()) return tbl;
    const auto stringify = [](const rapidjson::Value& v) {
      rapidjson::StringBuffer sb;
      rapidjson::Writer<rapidjson::StringBuffer> w(sb);
      v.Accept(w);
      return std::string(sb.GetString(), sb.GetSize());
    };
    tbl.rawJson = stringify(doc);
    if (doc.IsArray()) {
      for (const auto& el : doc.GetArray()) {
        if (tbl.headers.empty() && el.IsObject()) {
          for (auto it = el.MemberBegin(); it != el.MemberEnd(); ++it)
            tbl.headers.emplace_back(it->name.GetString(),
                                     it->name.GetStringLength());
        }
        tbl.rowJson.push_back(stringify(el));
      }
    } else if (doc.IsObject()) {
      for (auto it = doc.MemberBegin(); it != doc.MemberEnd(); ++it)
        tbl.headers.emplace_back(it->name.GetString(),
                                 it->name.GetStringLength());
      tbl.rowJson.push_back(tbl.rawJson);
    }
    return tbl;
  }

  // Default: CSV / TSV.
  const auto grid = parse_csv(text);
  if (grid.empty()) return tbl;
  tbl.headers = grid[0];
  for (auto& h : tbl.headers) h = trim_cell(h);
  for (size_t r = 1; r < grid.size(); ++r) {
    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> w(sb);
    w.StartObject();
    for (size_t c = 0; c < tbl.headers.size(); ++c) {
      const std::string& key = tbl.headers[c];
      const std::string val = c < grid[r].size() ? grid[r][c] : "";
      w.Key(key.data(), (rapidjson::SizeType)key.size());
      double num = 0.0;
      if (parse_strict_number(val, num)) {
        w.Double(num);
      } else {
        w.String(val.data(), (rapidjson::SizeType)val.size());
      }
    }
    w.EndObject();
    tbl.rowJson.emplace_back(sb.GetString(), sb.GetSize());
  }
  return tbl;
}

}  // namespace

std::string data_bind_json(const std::string& file, int rowIndex) {
  const std::string resolved = resolve_data_path(file);
  std::error_code ec;
  if (resolved.empty() || !std::filesystem::exists(resolved, ec)) {
    return "{\"rows\":[],\"headers\":[],\"row\":null,\"index\":0,\"count\":0,"
           "\"file\":\"\"}";
  }
  const auto stamp = std::filesystem::last_write_time(resolved, ec);

  static std::mutex lock;
  static std::map<std::string, CachedTable> cache;
  CachedTable tbl;
  {
    std::lock_guard<std::mutex> guard(lock);
    auto it = cache.find(resolved);
    if (it != cache.end() && it->second.stamp == stamp) {
      tbl = it->second;
    } else {
      tbl = load_table(resolved);
      tbl.stamp = stamp;
      if (cache.size() > 64) cache.clear();
      cache[resolved] = tbl;
    }
  }

  const int count = (int)tbl.rowJson.size();
  const int idx = count > 0 ? std::clamp(rowIndex, 0, count - 1) : 0;

  std::string out = "{\"file\":" + json_str(resolved) +
                    ",\"index\":" + std::to_string(idx) +
                    ",\"count\":" + std::to_string(count) + ",\"headers\":[";
  for (size_t i = 0; i < tbl.headers.size(); ++i) {
    if (i > 0) out += ",";
    out += json_str(tbl.headers[i]);
  }
  out += "],\"rows\":[";
  for (size_t i = 0; i < tbl.rowJson.size(); ++i) {
    if (i > 0) out += ",";
    out += tbl.rowJson[i];
  }
  out += "],\"row\":";
  out += count > 0 ? tbl.rowJson[(size_t)idx] : "null";
  if (!tbl.rawJson.empty()) out += ",\"raw\":" + tbl.rawJson;
  out += "}";
  return out;
}

}  // namespace motolii
