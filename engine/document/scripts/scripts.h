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

// A script attached to a layer, see
// engine/community/script_runner/script_runner.h. The
// parameters declared in the head of the file become properties of the layer,
// named js_ followed by the name of the parameter. The code is compiled once
// per file and again when the file changes, so that a script that is written
// and saved shows at once.
struct DocScript {
  // Modification time of the file when it was last loaded. -1 before the first
  // load.
  long long stamp = -1;
  // The value of files_changed() when the file was last checked. The file is
  // checked again only after that value has changed.
  int seen = -1;
  // True for Filament's own settings file. It is read and applied to the view
  // of the stage instead of being drawn, see
  // engine/stage/effects/viewer_settings.h.
  bool viewer = false;
  // The id of the AbsentMotion motion effect, for a layer that AbsentMotion's
  // C++ code moves, see engine/community/absent_motion/absent_motion.h. Empty
  // for other scripts.
  std::string absent;
  // The parameters declared by the file.
  std::vector<ScriptParameter> parameters;
  // The property name of each parameter, in the same order as `parameters`.
  std::vector<std::string> names;
  // The description of each property, in the same order.
  std::vector<DocValue> values;
  // How the app shows each property, in the same order.
  std::vector<DocShown> shown;
  // The compiled script. Null when the file is read but not run.
  std::unique_ptr<Script> run;
  // True when the text of the script mentions "opacity". Its copies may then
  // each have a different opacity, so they are drawn one by one rather than all
  // at once.
  bool clears = false;
  // A .css file: the pen's CSS, and the HTML of the .html file of the same
  // name beside it, if any. It is run by community/css on the letters of the
  // layers it is on, one page for each layer, kept with what it was opened
  // for: the words, how they are split and the size they are drawn at
  // (doc_expressions_lay).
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
// Each document has its own scripts. A script runs in a QuickJS runtime of its
// own, and "inside a given runtime, no multi-threading is supported", QuickJS
// documentation, 3.4.1 Runtime and contexts. Two documents, such as the app's
// and a preview of a shelf recipe, are used by different threads, and each runs
// its own scripts under its document's lock. State of the file of a flat
// sketch: `seen` is when it was last looked at, `whole` when it last ran, and
// `ready` is the result of that run.
struct DocSketch {
  long long seen = 0, whole = 0, saved = 0;
  std::shared_ptr<Script> ready;
};
// All the script state of one document. `all` maps file names to scripts.
// `made` counts how many times a script was loaded again. `why` maps a file to
// the error of its new code when that code does not run and the earlier version
// is kept.
struct DocScripts {
  std::map<std::string, DocScript> all;
  int made = 0, told = 0;
  std::map<std::string, DocSketch> sketches;
  std::map<std::string, std::string> why;
};
// Returns the script state of the document, creating it on first use.
inline DocScripts& doc_scripts_kept(Doc& d) {
  if (!d.scripts) d.scripts = std::make_shared<DocScripts>();
  return *d.scripts;
}
// Returns the scripts of the document by file name.
inline std::map<std::string, DocScript>& doc_scripts(Doc& d) {
  return doc_scripts_kept(d).all;
}
// Returns the counter of script loads. Values derived from scripts are worked
// out again when it changes.
inline int& doc_scripts_made(Doc& d) { return doc_scripts_kept(d).made; }
// Returns how the app shows the property `name`, looking at the built-in
// properties first and then at the parameters declared by scripts. Returns null
// for an unknown name.
const DocShown* doc_shown_of(Doc& d, const char* name);
// Layer-scoped overload so `pub_*` slots resolve against their owning group
// rather than colliding across multiple Elements.
const DocShown* doc_shown_of(Doc& d, int layer, const char* name);
// Returns the property name for a parameter of a full-screen effect. The name
// of the file comes before the name of the parameter, because several such
// effects can lie on one stage and two can have a parameter of the same name.
// The gamma of Posterize and the gamma of Boxinator are not one value. A
// property name is one word, so an ISF file named "Frosted Glass" gives
// Frosted_Glass. When `instance_id` is non-empty (a 6-hex-char instance ID),
// the returned name is prefixed "id:js_Stem_param" so each instance stores its
// parameters independently.
std::string doc_screen_parameter(const std::string& file,
                                 const std::string& parameter,
                                 const std::string& instance_id = "");
// Returns the script loaded from `file`, loading it again when the file has
// changed. Returns null when `file` is empty, "none" or a MIDI file, or when it
// cannot be read. When `runs` is false the code is not compiled. The file is
// checked for changes only once for each value of files_changed().
DocScript* doc_script_of(Doc& d, const std::string& file, bool runs = true);
// Returns what the running script of `file` answers to the JavaScript `js`, as
// text (Script::answers): what the code of that file can name and what each
// name is now. The lists the app shows beside the code are asked this way, so
// that none is kept by hand. Returns "" if the file is not a script that runs.
std::string doc_script_asked(Doc& d, const std::string& file,
                             const std::string& js);
// Sets d.solver.exact for the lifetime of the object and restores the previous
// value afterwards.
struct DocExact {
  Doc& d;
  bool was;
  explicit DocExact(Doc& d) : d(d), was(std::exchange(d.solver.exact, true)) {}
  ~DocExact() { d.solver.exact = was; }
};
// Returns the scripts on a layer, in order. For a layer these are the file in
// its "script" value, which is one path and may contain spaces, then the files
// in its "fx" list. For an image layer they also
// include the slots of an After Effects file, or the lines of a sketch that
// draw. For layer 0, the stage, these are the files in its "script" value, one
// over another.
std::vector<DocScript*> doc_scripts_on(Doc& d, int layer);
// Returns the script-declared default word for a "text" or "select" parameter
// (stripping any 6-hex instance prefix), or "" if none.
std::string doc_script_default_word(Doc& d, int layer, const char* name);
// Returns true if `name` has an explicitly stored word on `layer` (including
// an explicit empty string) and writes it to `out`.
bool doc_word_stored(Doc& d, int layer, const char* name, std::string& out);
// Returns AbsentMotion's own motion effects on a layer, in order. They are the
// .am files in its fx list. Each has the value of its parameters at time `now`,
// under the names AbsentMotion reads them by. A point's x and y, and a colour's
// x to w, are separate properties and are joined into one parameter that holds
// numbers in turn. See shelves/effects/sources/from_absent.py.
std::vector<AbsentEffect> doc_absent_on(Doc& d, int layer, double now);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SCRIPTS_SCRIPTS_H_
