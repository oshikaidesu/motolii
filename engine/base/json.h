#ifndef MOTOLII_BASE_JSON_H_
#define MOTOLII_BASE_JSON_H_

// The one rapidjson. Every file that reads or writes JSON includes this header,
// so there is a single copy (the one Filament's assimp ships) and no file
// depends on another having included it first.

#include <rapidjson/document.h>
#include <rapidjson/pointer.h>
#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>

#include <string>
#include <string_view>

namespace motolii {

// Returns `s` as a valid JSON string literal including surrounding quotes.
inline std::string json_quote(std::string_view s) {
  rapidjson::StringBuffer buf;
  rapidjson::Writer<rapidjson::StringBuffer> w(buf);
  w.String(s.data(), static_cast<rapidjson::SizeType>(s.size()));
  return std::string(buf.GetString(), buf.GetSize());
}

}  // namespace motolii

#endif  // MOTOLII_BASE_JSON_H_
