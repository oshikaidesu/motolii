#ifndef MOTOLII_DOCUMENT_DOCUMENT_H_
#define MOTOLII_DOCUMENT_DOCUMENT_H_
// Defines Doc, an open project. Each part of its state is a struct of its own,
// defined in the header of the code that owns it.

#include <filesystem>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>

#include "core/dag.h"
#include "core/document.h"
#include "document/core_bridge.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/evaluate/world.h"
#include "document/undo.h"

struct sqlite3;

namespace motolii {

struct DocScripts;
struct Stage;

struct DocExport {
  bool writing = false;
  double written_from = 0.0;
  std::atomic<double> written_fraction{0.0};
  std::atomic<bool> cancelled{false};
};

struct Doc {
  std::recursive_timed_mutex lock;
  sqlite3* file = nullptr;
  Stage* stage = nullptr;
  std::string error;
  std::filesystem::path dir;
  // Layers missing their media file on open so unrelated edits stay unblocked.
  std::unordered_map<int, std::string> missing_files;
  bool opening = false;

  // Member order controls construction and reverse destruction order.
  DocExport video_export;
  DocValueCache value_cache;
  DocLook look;
  DocChanges changes;
  DocSolver solver;
  DocCopyMaterials copy_materials;
  DocRelations relations;
  DocCopyContext copy_context;
  DocKeying keying;
  DocAct act;
  DocPlaceCache place_cache;
  std::shared_ptr<DocScripts> scripts;
  DocEffects effects;
  DocWorkingCamera working_camera;
  int isolated_group = 0;
  DocCamera camera;
  DocHeld held;
  struct { int layer = 0; double ox = 0, oy = 0; bool has = false; } pen_out;
  DocBuildTrack build_track;
  core::CoreDocument core;
  core::DagGraph dag;
  DocDagState dag_state;
  DocOnStage on_stage;
};

inline bool doc_is_group(Doc& d, int layer) {
  return layer > 0 && doc_word_ref(d, layer, "kind") == "shape" &&
         doc_word_ref(d, layer, "shape") == "null";
}

inline std::string doc_resolve_file(const Doc& d, const std::string& raw) {
  if (raw.empty() || d.dir.empty()) return raw;
  std::error_code ec;
  const std::filesystem::path p(raw);
  if (p.is_relative()) {
    const std::filesystem::path cand = d.dir / p;
    if (std::filesystem::is_regular_file(cand, ec)) return cand.generic_string();
  }
  return raw;
}

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_DOCUMENT_H_
