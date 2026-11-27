#ifndef MOTOLII_DOCUMENT_SCRIPTS_DATA_BIND_H_
#define MOTOLII_DOCUMENT_SCRIPTS_DATA_BIND_H_

// External data binding port: reads CSV (RFC-4180) and JSON files with mtime
// hot-reload caching and returns structured JSON for QuickJS scripts.

#include <string>

namespace motolii {

// Reads `file` (CSV or JSON) and serializes
// {"rows":[...],"headers":[...],"row":...,"index":N,"count":M,"file":"..."}
// with `rowIndex` clamped into [0, count-1]. Empty/unreadable files return
// {"rows":[],"headers":[],"row":null,"index":0,"count":0,"file":""}.
std::string data_bind_json(const std::string& file, int rowIndex);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SCRIPTS_DATA_BIND_H_
