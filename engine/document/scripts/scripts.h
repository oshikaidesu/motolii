#ifndef MOTOLII_DOCUMENT_SCRIPTS_SCRIPTS_H_
#define MOTOLII_DOCUMENT_SCRIPTS_SCRIPTS_H_
// A layer's scripts and the parameters they declare as properties of the layer.

#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "community/absent_motion/absent_motion.h"
#include "community/quickjs/script.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/kinds.h"
#include "document/values.h"

struct MotoliiCss;
struct MotoliiCssGroup;

namespace motolii {

struct DocScript {
  long long stamp = -1;
  int seen = -1;
  bool viewer = false;
  std::string absent;
  std::vector<ScriptParameter> parameters;
  std::vector<std::string> names;
  std::vector<DocValue> values;
  std::vector<DocShown> shown;
  std::unique_ptr<Script> run;
  // Mentions "opacity"; copies draw individually instead of instanced.
  bool clears = false;
  std::string css, html;
  struct Page {
    std::shared_ptr<MotoliiCss> page;
    std::string made_for;
  };
  std::map<int, Page> pages;
  struct GroupPage {
    std::shared_ptr<MotoliiCssGroup> page;
    std::string made_for;
  };
  std::map<int, GroupPage> groupPages;
};
// QuickJS runtimes are single-threaded, so each Doc owns its own scripts under its lock.
struct DocSketch {
  long long seen = 0, whole = 0, saved = 0;
  std::shared_ptr<Script> ready;
};
struct DocScripts {
  std::map<std::string, DocScript> all;
  int made = 0, told = 0;
  std::map<std::string, DocSketch> sketches;
  std::map<std::string, std::string> why;
};
inline DocScripts& doc_scripts_kept(Doc& d) {
  if (!d.scripts) d.scripts = std::make_shared<DocScripts>();
  return *d.scripts;
}
inline std::map<std::string, DocScript>& doc_scripts(Doc& d) {
  return doc_scripts_kept(d).all;
}
inline int& doc_scripts_made(Doc& d) { return doc_scripts_kept(d).made; }
const DocShown* doc_shown_of(Doc& d, const char* name);
// Layer-scoped so pub_* slots resolve against their owning group.
const DocShown* doc_shown_of(Doc& d, int layer, const char* name);
// Prefixes with stem (and optional "id:") so duplicate effects store values independently.
std::string doc_screen_parameter(const std::string& file,
                                 const std::string& parameter,
                                 const std::string& instance_id = "");
// Reloads on mtime change; runs=false skips JS compilation.
DocScript* doc_script_of(Doc& d, const std::string& file, bool runs = true);
std::string doc_script_asked(Doc& d, const std::string& file,
                             const std::string& js);
struct DocExact {
  Doc& d;
  bool was;
  explicit DocExact(Doc& d) : d(d), was(std::exchange(d.solver.exact, true)) {}
  ~DocExact() { d.solver.exact = was; }
};
std::vector<DocScript*> doc_scripts_on(Doc& d, int layer);
std::string doc_script_default_word(Doc& d, int layer, const char* name);
bool doc_word_stored(Doc& d, int layer, const char* name, std::string& out);
std::vector<AbsentEffect> doc_absent_on(Doc& d, int layer, double now);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SCRIPTS_SCRIPTS_H_
