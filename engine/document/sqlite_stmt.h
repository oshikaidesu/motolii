#ifndef MOTOLII_DOCUMENT_SQLITE_STMT_H_
#define MOTOLII_DOCUMENT_SQLITE_STMT_H_
// RAII sqlite3_stmt guard and null-safe text column reader.

#include <sqlite3.h>

#include <string>

namespace motolii {

struct StmtGuard {
  sqlite3_stmt* st = nullptr;
  StmtGuard() = default;
  explicit StmtGuard(sqlite3_stmt* s) : st(s) {}
  ~StmtGuard() { reset(); }
  StmtGuard(const StmtGuard&) = delete;
  StmtGuard& operator=(const StmtGuard&) = delete;
  StmtGuard(StmtGuard&& o) noexcept : st(o.st) { o.st = nullptr; }
  StmtGuard& operator=(StmtGuard&& o) noexcept {
    if (this != &o) {
      reset();
      st = o.st;
      o.st = nullptr;
    }
    return *this;
  }
  void reset(sqlite3_stmt* next = nullptr) {
    if (st) sqlite3_finalize(st);
    st = next;
  }
  sqlite3_stmt** out() {
    reset();
    return &st;
  }
  bool prepare(sqlite3* db, const char* sql) {
    reset();
    return sqlite3_prepare_v2(db, sql, -1, &st, nullptr) == SQLITE_OK;
  }
  bool step_done() const { return sqlite3_step(st) == SQLITE_DONE; }
  bool step_row() const { return sqlite3_step(st) == SQLITE_ROW; }
  operator sqlite3_stmt*() const { return st; }
  explicit operator bool() const { return st != nullptr; }
};

inline std::string sqlite_col_text(sqlite3_stmt* st, int col) {
  const auto* p = reinterpret_cast<const char*>(sqlite3_column_text(st, col));
  return p ? std::string(p) : std::string{};
}

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SQLITE_STMT_H_
