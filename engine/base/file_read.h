#ifndef MOTOLII_BASE_FILE_READ_H_
#define MOTOLII_BASE_FILE_READ_H_

// Read a file's contents in one call. The one engine-wide copy of the
// "open ifstream, stringstream, rdbuf, str()" pattern so every effect
// dialect, every adapter and every cache spells the read the same way.
// read_text reads a text file into a std::string.
// read_bytes reads a binary blob (ktx, filamat, gltf, png, ttf) into a
// std::vector<uint8_t>. A file that cannot be opened returns an empty
// value. Callers that need to tell "empty file" from "missing" check
// std::filesystem::exists first, as they do today.

#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <sstream>
#include <string>
#include <vector>

namespace motolii {

inline std::string read_text(const std::filesystem::path& path) {
  std::ifstream in(path);
  if (!in) return {};
  std::stringstream text;
  text << in.rdbuf();
  std::string out = text.str();
  // Strip UTF-8 BOM so web/Windows-authored shaders and scripts parse cleanly.
  if (out.size() >= 3 && (unsigned char)out[0] == 0xEF &&
      (unsigned char)out[1] == 0xBB && (unsigned char)out[2] == 0xBF) {
    out.erase(0, 3);
  }
  return out;
}

inline std::string read_text(const std::string& path) {
  return read_text(std::filesystem::path(path));
}

inline std::string read_text(const char* path) {
  if (!path) return {};
  return read_text(std::filesystem::path(path));
}

inline std::vector<uint8_t> read_bytes(const std::filesystem::path& path) {
  std::ifstream in(path, std::ios::binary | std::ios::ate);
  if (!in) return {};
  const std::streampos end = in.tellg();
  if (end > 0) {
    std::vector<uint8_t> buf(static_cast<size_t>(end));
    in.seekg(0, std::ios::beg);
    if (in.read(reinterpret_cast<char*>(buf.data()), end)) return buf;
    return {};
  }
  if (end == 0) return {};
  in.clear();
  in.seekg(0, std::ios::beg);
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(in),
                              std::istreambuf_iterator<char>());
}

inline std::vector<uint8_t> read_bytes(const std::string& path) {
  return read_bytes(std::filesystem::path(path));
}

inline std::vector<uint8_t> read_bytes(const char* path) {
  if (!path) return {};
  return read_bytes(std::filesystem::path(path));
}

}  // namespace motolii

#endif  // MOTOLII_BASE_FILE_READ_H_
