#ifndef MOTOLII_DOCUMENT_UNDO_H_
#define MOTOLII_DOCUMENT_UNDO_H_

// Opens a project file, upgrades older files, and records each change to the
// project as one undo step that can be undone and redone.

#include <set>
#include <string>
#include <utility>
#include <vector>

struct sqlite3;
struct sqlite3_session;

namespace motolii {

struct Doc;
struct Stage;

// The open act. An act groups changes: the changes made from its beginning to
// its end are one undo step, and if one of them is refused none is applied.
// Acts can nest, and the outermost one is the undo step.
struct DocAct {
  // How many acts are open, nested one within another.
  int depth = 0;
  // True while no change of the open act has been refused.
  bool ok = true;
  // A change inside a larger act has not been shown yet. The stage is matched
  // to the project once, when the act ends.
  bool unmatched = false;
  // True when the outermost act is motolii_together's. Every change inside it
  // is matched once, when it ends, as a keyframe is.
  bool together = false;
  // SQLite's own record of what the open act changes.
  sqlite3_session* session = nullptr;
  // True once this opening's steps go to SQLite's write-ahead log (doc_act).
  bool write_ahead = false;
  // sqlite3_total_changes when the log was last emptied into the file
  // (doc_settle).
  int settled = 0;
};

// What the undo steps changed, kept for the app and for the relations that
// cache their results. Filled from each undo step's changeset.
struct DocChanges {
  // The values changed since the app last asked (motolii_changes), as (layer,
  // name) pairs taken from each undo step's changeset.
  std::set<std::pair<int, std::string>> changed;
  // Every layer changed by an undo step, in order. -1 means that any layer may
  // have changed. A relation that caches its result checks this to see whether
  // a layer it reads has changed.
  std::vector<int> touched;
  // Whether a layer was added or removed since the app last asked.
  bool layers_changed = false;
  // The layers of `changed` that had more done to them than a number of theirs
  // set anew: a row put or taken (a value first set or cleared, a keyframe), or
  // a word written. Only those can have other cards, names or words than
  // before; the app's snapshot of any other is made again in its numbers alone
  // (snapshot_update).
  std::set<int> reshaped;
};

// Upgrades the database `schema` of `file` from the old table names to the
// current ones (layer, keyframe, easing, undo_step), as described in section 3
// of docs/design/renamed_words.md. It uses SQLite's ALTER TABLE ... RENAME
// (https://sqlite.org/lang_altertable.html) and records the version in the file
// header with PRAGMA user_version
// (https://sqlite.org/pragma.html#pragma_user_version).
// The undo steps stored in the file are cut off. Their changesets name the old
// tables, and SQLite applies a changeset for a table that no longer exists to
// nothing and still reports success
// (https://sqlite.org/session/sqlite3changeset_apply.html). Only their
// changesets are cleared. Their times are kept for doc_edited. `schema` is
// "main", or "preset" for an attached preset file. A file with user_version 0
// and no `fact` table is new and is only given version 1. A file with a newer
// version is refused. Returns false with the reason in `why` on failure.
bool doc_upgrade(sqlite3* file, const std::string& schema, std::string& why);
// Opens the project file at `path`, creating it if it is not there, upgrades it
// if needed, and attaches it to the stage `s`. Returns nullptr if the file
// cannot be opened or is not a project.
Doc* doc_open(Stage& s, const char* path);

// Begins an undo step. Calls nest. Only the outermost call opens the SQLite
// transaction and starts recording changes to the keyframe and easing tables.
// Every call must be matched by doc_acted. All changes made in between become
// one undo step.
//
// From its first step a project's commits go to SQLite's write-ahead log: a
// commit is then an append, where the rollback journal is a file made, synced
// and deleted beside the project at every step. A project only looked at is
// left untouched, and doc_close_file puts the journal back, so the file at rest
// is the one file it was. While it is being changed, doc_settle keeps that file
// whole, and the log lies beside it as two files of SQLite's own (-wal, -shm).
void doc_act(Doc& d);
// Empties the write-ahead log into the project's own file, so that the file
// alone is the whole project (a copy made of it, a service that syncs it).
// Does nothing while a step is open or when none was made since the last call.
void doc_settle(Doc& d);
// Puts the project's file back to the rollback journal it is kept with at rest
// and closes it.
void doc_close_file(Doc& d);
// Ends an undo step begun by doc_act. When the outermost call ends, the
// recorded changes are stored as one undo step and the transaction is
// committed, or rolled back if any change failed. Returns false if the step was
// rolled back.
bool doc_acted(Doc& d);
// Applies one SQL change `change` to the project. The string was allocated by
// SQLite and is freed here. It is an undo step by itself unless it is made
// within another step. The stage shows the result at once. If the stage cannot
// show it, the change is not made, and neither is any other change of the same
// step. Returns true on success. On failure d.error says why. later: a
// keyframe, whose act need not show it before the act ends.
bool doc_change(Doc& d, char* change, bool later = false);

// Returns how long the project has been worked on, in seconds, like Alight
// Motion's Total Edit Time. It is computed from the times at which the undo
// steps were made. The gap from one step to the next counts if it is under 15
// minutes, and a longer gap is a break. This follows WakaTime's way of counting
// time at work from its heartbeats, whose keystroke timeout is 15 minutes by
// default.
double doc_edited(Doc& d);
// Undoes the last undo step if `back` is true, otherwise redoes the last undone
// step. Returns false with d.error set if there is none or if the step no
// longer fits the project.
bool doc_undo_step(Doc& d, bool back);
// Returns structured persistent edit history (for spreadsheet / timeline history
// UIs) as JSON: {"current":N,"steps":[{"n":...,"undone":bool,"made":...,
// "summary":"...","changes":[{"op":...,"table":...,"layer":...,"name":...,
// "at":...,"old":...,"new":...}]}]}.
std::string doc_history_json(Doc& d);
// Jumps directly to history step `target_n` (0 = initial state before step 1)
// by stepping undo/redo cleanly through persistent history.
bool doc_jump_history(Doc& d, int target_n);
// Returns the easing that runs from the keyframe at time `at` to the next
// keyframe, in one form: the name of a built-in kind as the table writes it,
// with all its numbers, however the easing was written. Returns "" if the
// property has no keyframe at that time.
std::string doc_easing_of(Doc& d, int layer, const char* name, double at);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_UNDO_H_
