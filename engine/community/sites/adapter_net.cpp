#include "community/sites/adapter_net.h"

#include <glib.h>

#include <cctype>
#include <filesystem>
#include <fstream>
#include <string>
#include <system_error>
#include <vector>

#include "base/file_read.h"
#include "base/json.h"

namespace motolii {

bool adapter_fetch(const std::string& url, const std::filesystem::path& to) {
  const std::string file = to.generic_string();
  const char* line[] = {
      "curl",        "-fsSL",     "--proto", "=http,https", "--proto-redir",
      "=http,https", "-m",        "60",      "-o",          file.c_str(),
      "--url",       url.c_str(), nullptr};
  gint status = 1;
  return g_spawn_sync(
             nullptr, (gchar**)line, nullptr,
             (GSpawnFlags)(G_SPAWN_SEARCH_PATH | G_SPAWN_STDOUT_TO_DEV_NULL |
                           G_SPAWN_STDERR_TO_DEV_NULL),
             nullptr, nullptr, nullptr, nullptr, &status, nullptr) &&
         status == 0;
}

std::string adapter_site_work(const std::string& word) {
  if (word.size() >= 200) return "";
  size_t b = 0, e = word.size();
  while (b < e && std::isspace((unsigned char)word[b])) ++b;
  while (e > b && std::isspace((unsigned char)word[e - 1])) --e;
  std::string_view s(word.data() + b, e - b);
  if (s.find_first_of(" \t\r\n") != std::string_view::npos) return "";
  if (s.rfind("https://", 0) == 0) s.remove_prefix(8);
  else if (s.rfind("http://", 0) == 0) s.remove_prefix(7);
  if (s.rfind("www.", 0) == 0) s.remove_prefix(4);
  constexpr std::string_view kPrefix = "openprocessing.org/sketch/";
  if (s.rfind(kPrefix, 0) != 0) return "";
  s.remove_prefix(kPrefix.size());
  size_t n = 0;
  while (n < s.size() && std::isdigit((unsigned char)s[n])) ++n;
  return n > 0 ? std::string(s.substr(0, n)) : "";
}

std::string adapter_code_url(const std::string& word) {
  if (word.empty() || word.size() >= 1024) return "";
  size_t b = 0, e = word.size();
  while (b < e && std::isspace((unsigned char)word[b])) ++b;
  while (e > b && std::isspace((unsigned char)word[e - 1])) --e;
  std::string s(word.data() + b, e - b);
  if (s.find_first_of(" \t\r\n") != std::string::npos) return "";
  if (s.rfind("https://", 0) != 0 && s.rfind("http://", 0) != 0) return "";
  // Normalize github.com/<owner>/<repo>/blob/<ref>/<path> -> raw.githubusercontent.com.
  const std::string gh = "https://github.com/";
  if (s.rfind(gh, 0) == 0) {
    const size_t blob = s.find("/blob/", gh.size());
    if (blob != std::string::npos) {
      s = "https://raw.githubusercontent.com/" +
          s.substr(gh.size(), blob - gh.size()) + "/" + s.substr(blob + 6);
    }
  }
  const size_t q = s.find_first_of("?#");
  std::string path_part = q == std::string::npos ? s : s.substr(0, q);
  for (char& c : path_part) c = (char)std::tolower((unsigned char)c);
  for (const char* ext : {".js", ".mjs", ".ts", ".wgsl", ".glsl", ".fs",
                          ".frag", ".py", ".blend", ".css", ".svg"}) {
    const size_t elen = std::char_traits<char>::length(ext);
    if (path_part.size() >= elen &&
        path_part.compare(path_part.size() - elen, elen, ext) == 0)
      return s;
  }
  return "";
}

std::filesystem::path adapter_openprocessing(const std::string& id,
                                             const std::filesystem::path& at,
                                             std::string& why) {
  const std::string api = "https://openprocessing.org/api/sketch/" + id;
  std::error_code wrong;
  std::filesystem::create_directories(at, wrong);
  // Downloads `url` into the file `name` and parses it as JSON into `out`.
  // Returns false on failure.
  const auto asked = [&](const std::string& url, const char* name,
                         rapidjson::Document& out) {
    if (!adapter_fetch(url, at / name)) return false;
    return !out.Parse(read_text(at / name).c_str()).HasParseError();
  };
  // Returns member `k` of `v` as a string, or "" if it is missing or not a
  // string.
  const auto word = [](const rapidjson::Value& v, const char* k) {
    return v.IsObject() && v.HasMember(k) && v[k].IsString()
               ? std::string(v[k].GetString())
               : std::string();
  };
  rapidjson::Document about, tabs, files;
  if (!asked(api, "about.json", about) || !about.IsObject() ||
      !asked(api + "/code", "code.json", tabs) || !tabs.IsArray() ||
      !asked(api + "/files", "files.json", files) || !files.IsArray())
    return why = "OpenProcessing gave nothing for the work " + id +
                 ": it may be private, or asked too often (40 a minute)",
           std::filesystem::path{};
  const auto safe = [](std::string name) {
    for (char& c : name)
      if (!(std::isalnum((unsigned char)c) || c == '.' || c == '_' || c == '-'))
        c = '_';
    while (!name.empty() && name.front() == '.') name.erase(name.begin());
    if (name == "." || name == "..") name.clear();
    return name;
  };
  std::vector<std::string> scripts;
  bool page = false;
  // Write each tab as a file named after its title. A tab named index.html is
  // the page itself. The others are loaded by script tags, except the default
  // sketch file and style sheets.
  for (const auto& tab : tabs.GetArray()) {
    std::string name = safe(word(tab, "title"));
    if (name.empty()) continue;
    if (name.find('.') == std::string::npos) name += ".js";
    std::ofstream(at / name) << word(tab, "code");
    if (name == "index.html")
      page = true;
    else if (name != "mySketch.js" && name.find(".css") == std::string::npos)
      scripts.push_back(name);
  }
  // Download the work's images and other files.
  for (const auto& one : files.GetArray()) {
    const std::string url = word(one, "url"), name = safe(word(one, "name"));
    if (!url.empty() && !name.empty() && !adapter_fetch(url, at / name))
      return why = "OpenProcessing did not give the file " + name,
             std::filesystem::path{};
  }
  if (page) return at / "index.html";
  if (std::filesystem::exists(at / "mySketch.js", wrong))
    scripts.push_back("mySketch.js");
  std::string head = word(about, "title") + " by " + word(about, "username") +
                     ", " + word(about, "license") +
                     ", openprocessing.org/sketch/" + id;
  for (char& c : head)
    if (c == '<' || c == '>' || c == '\n' || c == '\r') c = ' ';
  std::ofstream out(at / "index.html");
  // The first line of the saved page says what the work is and whose it is.
  out << "<script>// " << head << "</script>\n";
  if (about.HasMember("libraries") && about["libraries"].IsArray())
    for (const auto& lib : about["libraries"].GetArray())
      if (const std::string url = word(lib, "url"); !url.empty())
        out << "<script src=\"" << url << "\"></script>\n";
  for (const std::string& name : scripts)
    out << "<script src=\"" << name << "\"></script>\n";
  return at / "index.html";
}

}  // namespace motolii
