#include "community/sites/adapter_net.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>
#include <system_error>
#include <vector>

#ifdef _WIN32
#include <process.h>
#else
#include <unistd.h>
#endif

#include "base/file_read.h"
#include "base/json.h"
#include "base/subprocess.h"

namespace motolii {
namespace {

int current_pid() {
#ifdef _WIN32
  return _getpid();
#else
  return static_cast<int>(getpid());
#endif
}

bool extract_http_host(std::string_view url, std::string& host_out) {
  std::string_view rest;
  if (url.rfind("https://", 0) == 0) {
    rest = url.substr(8);
  } else if (url.rfind("http://", 0) == 0) {
    rest = url.substr(7);
  } else {
    return false;
  }
  const size_t end = rest.find_first_of("/?#\\");
  std::string_view auth =
      end == std::string_view::npos ? rest : rest.substr(0, end);
  if (const size_t at = auth.rfind('@'); at != std::string_view::npos)
    auth = auth.substr(at + 1);
  if (const size_t colon = auth.find(':'); colon != std::string_view::npos) {
    if (auth.find(':', colon + 1) != std::string_view::npos) return false;
    auth = auth.substr(0, colon);
  }
  while (!auth.empty() && auth.back() == '.') auth.remove_suffix(1);
  if (auth.empty()) return false;
  host_out.assign(auth.begin(), auth.end());
  for (char& c : host_out) c = (char)std::tolower((unsigned char)c);
  return true;
}

bool is_private_or_loopback_host(std::string_view host) {
  if (host == "localhost" || host == "::1" || host == "0.0.0.0") return true;
  constexpr std::string_view kLocalSuffix = ".localhost";
  if (host.size() > kLocalSuffix.size() &&
      host.compare(host.size() - kLocalSuffix.size(), kLocalSuffix.size(),
                   kLocalSuffix) == 0)
    return true;
  if (host.rfind("127.", 0) == 0 || host.rfind("0.", 0) == 0 ||
      host.rfind("10.", 0) == 0 || host.rfind("169.254.", 0) == 0 ||
      host.rfind("192.168.", 0) == 0)
    return true;
  if (host.rfind("172.", 0) == 0) {
    const size_t dot = host.find('.', 4);
    if (dot != std::string_view::npos && dot > 4 && dot <= 6) {
      int oct = 0;
      for (size_t i = 4; i < dot; ++i) {
        if (!std::isdigit((unsigned char)host[i])) return false;
        oct = oct * 10 + (host[i] - '0');
      }
      if (oct >= 16 && oct <= 31) return true;
    }
  }
  return false;
}

bool is_safe_http_url(std::string_view url) {
  for (unsigned char c : url) {
    if (c <= 0x1f || c == 0x7f || std::isspace(c) || c == '"' || c == '<' ||
        c == '>' || c == '{' || c == '}' || c == '[' || c == ']')
      return false;
  }
  std::string host;
  if (!extract_http_host(url, host)) return false;
  return !is_private_or_loopback_host(host);
}

bool is_windows_reserved_name(std::string_view name) {
  const size_t dot = name.find('.');
  std::string stem(dot == std::string_view::npos ? name : name.substr(0, dot));
  for (char& c : stem) c = (char)std::toupper((unsigned char)c);
  if (stem == "CON" || stem == "PRN" || stem == "AUX" || stem == "NUL")
    return true;
  return stem.size() == 4 &&
         (stem.rfind("COM", 0) == 0 || stem.rfind("LPT", 0) == 0) &&
         stem[3] >= '1' && stem[3] <= '9';
}

bool is_reserved_sketch_file(std::string_view name) {
  std::string low(name);
  for (char& c : low) c = (char)std::tolower((unsigned char)c);
  return low == "index.html" || low == "about.json" || low == "code.json" ||
         low == "files.json";
}

std::string safe_sketch_filename(std::string name) {
  for (char& c : name)
    if (!(std::isalnum((unsigned char)c) || c == '.' || c == '_' || c == '-'))
      c = '_';
  while (!name.empty() && name.front() == '.') name.erase(name.begin());
  while (!name.empty() && name.back() == '.') name.pop_back();
  if (name == "." || name == ".." || is_windows_reserved_name(name))
    name.clear();
  return name;
}

std::string json_word(const rapidjson::Value& v, const char* k) {
  return v.IsObject() && v.HasMember(k) && v[k].IsString()
             ? std::string(v[k].GetString())
             : std::string();
}

bool fetch_json_doc(const std::string& url, const std::filesystem::path& to,
                    rapidjson::Document& out) {
  if (!adapter_fetch(url, to)) return false;
  return !out.Parse(read_text(to).c_str()).HasParseError();
}

void write_openprocessing_index(const std::string& id,
                                const rapidjson::Document& about,
                                const std::vector<std::string>& scripts,
                                const std::filesystem::path& out_path) {
  std::string head = json_word(about, "title") + " by " +
                     json_word(about, "username") + ", " +
                     json_word(about, "license") +
                     ", openprocessing.org/sketch/" + id;
  for (char& c : head)
    if (c == '<' || c == '>' || c == '\n' || c == '\r') c = ' ';
  std::ofstream out(out_path);
  // The first line of the saved page says what the work is and whose it is.
  out << "<script>// " << head << "</script>\n";
  if (about.HasMember("libraries") && about["libraries"].IsArray())
    for (const auto& lib : about["libraries"].GetArray())
      if (const std::string url = json_word(lib, "url"); is_safe_http_url(url))
        out << "<script src=\"" << url << "\"></script>\n";
  for (const std::string& name : scripts)
    out << "<script src=\"" << name << "\"></script>\n";
}

}  // namespace

bool adapter_fetch(const std::string& url, const std::filesystem::path& to) {
  if (!is_safe_http_url(url)) return false;
  std::error_code ec;
  const std::filesystem::path abs_to = std::filesystem::absolute(to, ec);
  if (ec || abs_to.empty()) return false;
  std::filesystem::path tmp = abs_to;
  tmp += ".tmp." + std::to_string(current_pid());

  SubprocessOptions opts;
  opts.close_stdin_after_start = true;
  std::string curl_exe;
#if defined(__APPLE__)
  curl_exe = "/usr/bin/curl";
  opts.search_path = false;
#elif defined(_WIN32)
  const char* sysroot = std::getenv("SystemRoot");
  curl_exe = (sysroot && *sysroot ? std::string(sysroot) : "C:\\Windows") +
             "\\System32\\curl.exe";
  opts.search_path = false;
#else
  curl_exe = "curl";
  opts.search_path = true;
#endif
  Subprocess proc;
  const bool started = proc.start(
      curl_exe,
      {"-fsSL", "-g", "--proto", "=http,https", "--proto-redir", "=http,https",
       "--connect-timeout", "15", "-m", "60", "--max-filesize", "52428800",
       "-o", tmp.generic_string(), "--", url},
      opts);
  std::string ignored;
  int code = -1;
  const bool ok =
      started && proc.read_until_eof(ignored, 65000, code) && code == 0;
  if (!ok) {
    std::error_code rm_ec;
    std::filesystem::remove(tmp, rm_ec);
    return false;
  }
  std::filesystem::rename(tmp, abs_to, ec);
  if (ec) {
    std::error_code rm_ec;
    std::filesystem::remove(tmp, rm_ec);
    return false;
  }
  return true;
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
  for (unsigned char c : s) {
    if (c <= 0x1f || c == 0x7f || std::isspace(c)) return "";
  }
  std::string host;
  if (!extract_http_host(s, host)) return "";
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
  if (id.empty() ||
      !std::all_of(id.begin(), id.end(),
                   [](unsigned char c) { return std::isdigit(c) != 0; })) {
    why = "OpenProcessing sketch id must be digits";
    return {};
  }
  const std::string api = "https://openprocessing.org/api/sketch/" + id;
  std::error_code wrong;
  std::filesystem::create_directories(at, wrong);
  rapidjson::Document about, tabs, files;
  if (!fetch_json_doc(api, at / "about.json", about) || !about.IsObject() ||
      !fetch_json_doc(api + "/code", at / "code.json", tabs) ||
      !tabs.IsArray() ||
      !fetch_json_doc(api + "/files", at / "files.json", files) ||
      !files.IsArray())
    return why = "OpenProcessing gave nothing for the work " + id +
                 ": it may be private, or asked too often (40 a minute)",
           std::filesystem::path{};
  std::vector<std::string> scripts;
  bool page = false;
  // Write each tab as a file named after its title. A tab named index.html is
  // the page itself. The others are loaded by script tags, except the default
  // sketch file and style sheets.
  for (const auto& tab : tabs.GetArray()) {
    std::string name = safe_sketch_filename(json_word(tab, "title"));
    if (name.empty()) continue;
    if (name.find('.') == std::string::npos) name += ".js";
    std::ofstream(at / name) << json_word(tab, "code");
    if (name == "index.html")
      page = true;
    else if (name != "mySketch.js" && name.find(".css") == std::string::npos)
      scripts.push_back(name);
  }
  // Download the work's images and other files.
  for (const auto& one : files.GetArray()) {
    const std::string url = json_word(one, "url");
    const std::string name = safe_sketch_filename(json_word(one, "name"));
    if (url.empty() || name.empty() || is_reserved_sketch_file(name)) continue;
    if (!adapter_fetch(url, at / name))
      return why = "OpenProcessing did not give the file " + name,
             std::filesystem::path{};
  }
  if (page) return at / "index.html";
  if (std::filesystem::exists(at / "mySketch.js", wrong))
    scripts.push_back("mySketch.js");
  write_openprocessing_index(id, about, scripts, at / "index.html");
  return at / "index.html";
}

}  // namespace motolii
