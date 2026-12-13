#ifndef MOTOLII_DOCUMENT_UNDO_H_
#define MOTOLII_DOCUMENT_UNDO_H_

// Project opening, schema versioning, and SQLite session-based undo/redo.

#include <set>
#include <string>
#include <utility>
#include <vector>

struct sqlite3;
struct sqlite3_session;

namespace motolii {

struct Doc;
struct Stage;

// Active nested undo transaction state.
struct DocAct {
  int depth = 0;
  bool ok = true;
  // Deferred stage sync; flushed once when outermost act ends.
  bool unmatched = false;
  bool together = false;
  sqlite3_session* session = nullptr;
  bool write_ahead = false;
  // sqlite3_total_changes at last WAL checkpoint.
  int settled = 0;
};

struct DocChanges {
  std::set<std::pair<int, std::string>> changed;
  // Touched layer IDs in order; -1 means any layer may have changed.
  std::vector<int> touched;
  bool layers_changed = false;
  // Layers with structural/text changes needing full snapshot rebuild (not just numbers).
  std::set<int> reshaped;
};

bool doc_upgrade(sqlite3* file, const std::string& schema, std::string& why);
Doc* doc_open(Stage& s, const char* path);

// Begins a nested undo act; switches main DB to WAL on first write.
void doc_act(Doc& d);
// Checkpoints WAL back into the main file so external copies see a complete project.
void doc_settle(Doc& d);
// Restores rollback journal mode before closing so the resting project is a single file.
void doc_close_file(Doc& d);
bool doc_acted(Doc& d);
// Executes and frees SQLite-allocated SQL `change` inside an undo act.
bool doc_change(Doc& d, char* change, bool later = false);

// Active edit time in seconds from undo timestamps (gaps >= 15 min excluded).
double doc_edited(Doc& d);
bool doc_undo_step(Doc& d, bool back);
std::string doc_history_json(Doc& d);
bool doc_jump_history(Doc& d, int target_n);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_UNDO_H_
