#include "document/cards.h"

#include <sstream>
#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <utility>
#include <vector>

#include "community/isf/isf.h"
#include "community/quickjs/script.h"
#include "community/script_runner/script_runner.h"
#include "community/three/solid_three.h"
#include "document/card_table.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/stroke_put.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"
#include "stage/layer_effects/fx_kind.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/gltf_model.h"

namespace motolii {

namespace {

// Returns the layer's script parameter called "name", or nullptr. Script
// parameter names start with "js_".
const DocValue* doc_script_value(Doc& d, int layer, const char* name) {
  // One use's own value ("a1b2c3:js_blur_size") is what the file declares
  // under the name without the ID.
  if (!fx_entry_id(name).empty()) name += 7;
  if (strncmp(name, "js_", 3) != 0) return nullptr;
  for (const DocScript* sc : doc_scripts_on(d, layer))
    for (const DocValue& one : sc->values)
      if (!strcmp(one.name, name)) return &one;
  return nullptr;
}

}  // namespace

bool doc_stay(Doc& d, int layer, const char* name, double at) {
  if (!doc_knows(d, layer, name)) return false;
  if (!doc_keys(d, layer, name)) return true;
  if (doc_is_word_prop(d, layer, name)) {
    const std::string cur = doc_word_at(d, layer, name, at);
    return doc_write_word(d, layer, name, cur.c_str());
  }
  return doc_set(d, layer, name,
                 doc_number(d, layer, name, at, doc_usual(d, name)));
}

namespace {

std::string doc_words_impl(Doc& d, int layer, const char* name, int depth) {
  if (!name || !*name || depth >= 8) return "";
  if (!strncmp(name, "pub_", 4)) {
    for (const DocExposedSlot& slot : doc_exposed_slots(d, layer))
      if (slot.slot_key == name)
        return doc_words_impl(d, slot.child_layer, slot.child_prop.c_str(),
                              depth + 1);
  }
  if (const DocValue* v = doc_script_value(d, layer, name))
    return v->words ? v->words : "";
  const std::string kind = doc_word(d, layer, "kind");
  if (!strcmp(name, "animation") && kind == "solid") {
    // The animations of the solid's file, as gltfio reads them.
    std::string all;
    if (const auto t = d.on_stage.shown.find(layer);
        t != d.on_stage.shown.end() && t->second.solid)
      for (const std::string& m : t->second.solid->moves)
        all += (all.empty() ? "" : " ") + m;
    return all;
  }
  if (!strcmp(name, "marker") && kind == "image") {
    // The named segments of the image's file, as ThorVG reads them. "all" plays
    // the whole file.
    std::string all = "all";
    if (const auto t = d.on_stage.shown.find(layer);
        t != d.on_stage.shown.end() && t->second.drawn)
      for (const std::string& m : t->second.drawn->markers) all += " " + m;
    return all;
  }
  for (const DocValue& one : doc_values)
    if (!strcmp(one.name, name) && doc_among(one.kinds, kind))
      return one.words ? one.words : "";
  // Per-instance names carry an "id:" prefix; fall back to the base name.
  if (const std::string base = fx_entry_path(name);
      base != name && !base.empty())
    return doc_words_impl(d, layer, base.c_str(), depth + 1);
  return "";
}

}  // namespace

std::string doc_words(Doc& d, int layer, const char* name) {
  return doc_words_impl(d, layer, name, 0);
}

std::string doc_name(Doc& d, int layer) {
  if (const std::string said = doc_word(d, layer, "name"); !said.empty())
    return said;
  if (doc_word(d, layer, "kind") == "camera") return "Camera";
  std::string is = doc_word(d, layer, "text");
  if (is.empty()) is = doc_word(d, layer, "shape");
  // A light is named by its file, such as Sun, as the tile in the app shows it.
  if (is.empty() && doc_word(d, layer, "kind") == "light")
    is = doc_word(d, layer, "file");
  if (is.empty())
    return std::filesystem::path(doc_word(d, layer, "file"))
        .filename()
        .generic_string();
  if (doc_word(d, layer, "kind") != "text")
    is[0] = (char)std::toupper((unsigned char)is[0]);
  // A multi-line text is listed on one line.
  std::replace(is.begin(), is.end(), '\n', ' ');
  return is;
}

static void append_mod_props(Doc& d, int layer, std::string& names) {
  std::unordered_set<std::string> seen;
  const auto push = [&](const std::string& k) {
    if (k.empty() || !seen.insert(k).second) return;
    names += std::string(names.empty() ? "" : " ") + k;
  };
  doc_core_refresh(d);
  if (const core::Layer* cl = d.core.layer(layer)) {
    for (const auto& [k, prop] : cl->properties) {
      if (!prop.hasNumeric) continue;
      const bool is_mod =
          (k.size() > 11 && k.compare(k.size() - 11, 11, "_mod_amount") == 0) ||
          (k.size() > 8 && k.compare(k.size() - 8, 8, "_mod_min") == 0) ||
          (k.size() > 10 && k.compare(k.size() - 10, 10, "_mod_phase") == 0);
      if (is_mod) push(k);
    }
  }
  // Include modulator params referenced by `signals` (`amt=` / `phase=`) even before their first key/set.
  const std::string sig = doc_word(d, layer, "signals");
  if (!sig.empty()) {
    std::istringstream ss(sig);
    std::string tok;
    while (ss >> tok) {
      if (tok.size() > 4 && tok.compare(0, 4, "min=") == 0)
        push(tok.substr(4));
      else if (tok.size() > 4 && tok.compare(0, 4, "amt=") == 0)
        push(tok.substr(4));
      else if (tok.size() > 6 && tok.compare(0, 6, "phase=") == 0)
        push(tok.substr(6));
    }
  }
}

namespace {

std::string doc_moving_impl(Doc& d, int layer, int depth) {
  if (depth >= 8) return "";
  const std::string kind = doc_word(d, layer, "kind");
  const core::LayerKind lk = core::parse_layer_kind(kind);
  std::string names;
  for (const DocValue& one : doc_values)
    if (one.moves && doc_among(one.kinds, kind))
      names += std::string(names.empty() ? "" : " ") + one.name;
  if (core::layer_traits(lk).canScriptParams)
    // Also the script parameters that take keyframes, as doc_has lists them.
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        if (one.moves)
          names += std::string(names.empty() ? "" : " ") + one.name;
  append_mod_props(d, layer, names);
  for (const DocExposedSlot& slot : doc_exposed_slots(d, layer)) {
    const std::string cm = " " + doc_moving_impl(d, slot.child_layer, depth + 1) + " ";
    if (cm.find(" " + slot.child_prop + " ") != std::string::npos)
      names += std::string(names.empty() ? "" : " ") + slot.slot_key;
  }
  return names;
}

}  // namespace

std::string doc_moving(Doc& d, int layer) {
  return doc_moving_impl(d, layer, 0);
}

std::string doc_has(Doc& d, int layer) {
  const std::string kind = doc_word(d, layer, "kind");
  const core::LayerKind lk = core::parse_layer_kind(kind);
  std::string names;
  for (const DocValue& one : doc_values)
    if (doc_among(one.kinds, kind))
      names += std::string(names.empty() ? "" : " ") + one.name;
  if (core::layer_traits(lk).canScriptParams)
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        names += std::string(names.empty() ? "" : " ") + one.name;
  append_mod_props(d, layer, names);
  for (const DocExposedSlot& slot : doc_exposed_slots(d, layer))
    names += std::string(names.empty() ? "" : " ") + slot.slot_key;
  return names;
}

std::string doc_fx_title(const std::string& name) {
  // Strip instance-ID prefix before any path operations.
  const std::string path = fx_entry_path(name);
  if (path != name) return doc_fx_title(path);
  if (const std::string rt = fx_runtime_title(path); !rt.empty()) return rt;
  if (const auto pack = doc_vism_pack(path)) return pack->name;
  if (const std::string source = fx_source(name); source != name) {
    // An effect duplicated from another (`Glow~2.fs`): title of source + number.
    // A relocated path without `~N` keeps the source's own title.
    const std::string stem =
        std::filesystem::path(name).stem().generic_string();
    const size_t tilde = stem.rfind('~');
    if (tilde == std::string::npos) return doc_fx_title(source);
    return doc_fx_title(source) + " " + stem.substr(tilde + 1);
  }
  // Title as the shelf names it: the name in the file's first comment line,
  // written by the file's author (see doc_folder_names). Cached per effect and
  // read again when files change.
  static std::mutex namedLock;
  static std::map<std::string, std::pair<int, std::string>> named;
  {
    std::lock_guard<std::mutex> hold(namedLock);
    if (const auto it = named.find(name);
        it != named.end() && it->second.first == files_changed() &&
        !it->second.second.empty())
      return it->second.second;
  }
  if (std::ifstream in(isf_file(name)); in) {
    std::string first;
    if (std::getline(in, first) && first.rfind("// ", 0) == 0 &&
        first.find(':') != std::string::npos) {
      std::string title = first.substr(3, first.find(':') - 3);
      std::lock_guard<std::mutex> hold(namedLock);
      named[name] = {files_changed(), title};
      return title;
    }
  }
  std::string t = std::filesystem::path(name).stem().generic_string();
  for (char& c : t)
    if (c == '_') c = ' ';
  if (!t.empty()) t[0] = (char)std::toupper((unsigned char)t[0]);
  return t;
}

std::string doc_fx_duplicate(Doc& d, int layer, const std::string& title) {
  std::vector<std::string> list = doc_fx_entries(d, layer, true);
  const auto at = std::find_if(
      list.begin(), list.end(),
      [&](const std::string& w) { return doc_fx_title(w) == title; });
  if (at == list.end()) return d.error = "no effect of that name is on it", "";
  // The file, and the ID its values are kept under (doc_fx_values_id).
  const std::string word = fx_entry_path(*at), own = doc_fx_values_id(d, *at);
  const std::filesystem::path source(fx_source(word));
  if (source.extension().empty() && !doc_expression(d, word))
    return d.error = "this effect cannot be duplicated", "";
  std::string made;
  const auto there = [&] {
    return std::any_of(list.begin(), list.end(), [&](const std::string& w) {
      return fx_entry_path(w) == made;
    });
  };
  for (int n = 2; made.empty() || there(); ++n)
    made = (source.parent_path() /
            (source.stem().generic_string() + "~" + std::to_string(n) +
             source.extension().generic_string()))
               .generic_string();
  list.insert(at + 1, made);
  std::string fx;
  for (const std::string& w : list) fx += (fx.empty() ? "" : " ") + w;
  const DocScript* script = doc_script_of(d, word);
  doc_act(d);
  bool ok = doc_say(d, layer, "fx", fx.c_str());
  if (script)
    for (size_t i = 0; i < script->parameters.size(); ++i) {
      // The source parameters are looked up by name: an expression's first,
      // then js_<knob>.
      const std::string dst =
          doc_screen_parameter(made, script->parameters[i].name);
      const std::string src =
          own.empty() ? script->names[i] : own + ":" + script->names[i];
      ok = ok && doc_copy_prop(d, layer, src.c_str(), dst.c_str());
    }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? made : "";
}

std::string doc_fx_titles(Doc& d, int layer) {
  std::string all;
  for (const std::string& w : doc_fx_list(d, layer, true))
    all += (all.empty() ? "" : ";") + doc_fx_title(w);
  return all;
}

namespace {

// Returns the property as a card reads it. A layer that is lit with no
// material said (a solid, or a flat layer placed in depth) reads "lit" for
// shading, Filament's lit surface; one that is not lit reads "".
std::string card_word(Doc& d, int layer, const char* name) {
  if (strcmp(name, "shading")) return doc_word(d, layer, name);
  std::string m = doc_material(d, layer);
  const std::string sp = doc_word(d, layer, "space");
  if (m.empty() && (doc_word(d, layer, "kind") == "solid" || sp == "3d" ||
                    sp == "2.5d" || doc_on(d, layer, "scale_z")))
    m = "lit";
  return m;
}

// Returns true if the property a card is shown for reads one of the words of
// `is`, space separated. A leading "!" is not part of the words; the caller
// takes it as "none of them". With no word left, the property must be unset. A
// number reads as the word of its value, and an unset number as 0, for example
// a layer with no parent.
bool card_reads(Doc& d, int layer, const DocCard& card) {
  const std::string w = card_word(d, layer, card.when);
  const char* at = card.is + (card.is[0] == '!');
  if (!*at) return w.empty();
  char* end = nullptr;
  const double n = std::strtod(w.c_str(), &end);
  while (*at) {
    const size_t len = strcspn(at, " ");
    const std::string want(at, len);
    if (w == want || (w.empty() && want == "0") ||
        (!w.empty() && !*end && isdigit((unsigned char)want[0]) &&
         n == std::atof(want.c_str())))
      return true;
    at += len + (at[len] ? 1 : 0);
  }
  return false;
}

}  // namespace

std::string doc_cards_of(Doc& d, int layer, std::string* more) {
  const std::string has = " " + doc_has(d, layer) + " ";
  // The cards of the layer's effects come after the layer's own cards (Text,
  // Fill, Transform, Blending and so on) and before the cards for optional
  // features such as Copies. This matches Premiere Pro's Effect Controls, which
  // lists applied effects under Motion and Opacity. Otherwise the effect cards
  // sit below ten mostly unused cards.
  std::string all, besides;
  const std::string kind = doc_word(d, layer, "kind");
  const core::LayerKind lk = core::parse_layer_kind(kind);
  const bool isNullGroup =
      lk == core::LayerKind::Shape && doc_word(d, layer, "shape") == "null";
  // Once the engine has built and evaluated this layer, only expose properties
  // the renderer actually read (plus any already set/keyed on the layer), so
  // inapplicable cards/properties hide automatically with no manual table.
  const DocShownLayer* shown = nullptr;
  if (layer != 0) {
    if (const auto it = d.on_stage.shown.find(layer);
        it != d.on_stage.shown.end() && it->second.eval_used)
      shown = &it->second;
  }
  struct PathOpExtras {
    const char* op;
    const char* extra1;
    const char* extra2;
  };
  static constexpr PathOpExtras kPathOpExtras[] = {
      {"zigzag", "zigzag_ridges", "zigzag_smooth"},
      {"rough", "rough_detail", "rough_seed"},
      {"trim", "trim_begin", "trim_offset"},
      {"morph", "morph_to", "morph_steps"},
      {"trail", "trail_length", nullptr},
  };
  bool past = false;
  for (const DocCard& card : doc_cards) {
    past = past || card.later;
    if (card.kindsMask != 0 && !core::kind_in_mask(lk, card.kindsMask))
      continue;
    if (card.excludeNull && isNullGroup) continue;
    if (card.when && card_reads(d, layer, card) == (card.is[0] == '!'))
      continue;
    std::string names;
    const bool optional_for_kind =
        card.optionalForKinds != 0 &&
        core::kind_in_mask(lk, card.optionalForKinds);
    const bool stage_driven = shown != nullptr && card.stageDriven;
    bool said = (!card.added && !optional_for_kind) || layer == 0;
    for (const char* at = card.names; *at;) {
      const size_t len = strcspn(at, " ");
      const std::string n(at, len);
      const bool has_value =
          !doc_word(d, layer, n.c_str()).empty() || doc_keys(d, layer, n.c_str());
      const bool used = !stage_driven || has_value ||
                        shown->used.find(n) != shown->used.end();
      if (used) {
        said = said || has_value;
        // A solid with no animation of its own has nothing to play.
        const bool still = (n == "animation" || n == "speed") &&
                           lk == core::LayerKind::Solid &&
                           doc_words(d, layer, "animation").empty();
        if (has.find(" " + n + " ") != std::string::npos && !still)
          names += (names.empty() ? "" : " ") + n;
      }
      at += len + (at[len] ? 1 : 0);
    }
    // Expand per-instance path operators listed in `path_ops` ("id:kind") so
    // duplicate operators carry independent parameters and keyframes.
    if (!strcmp(card.title, "Paths") && layer != 0) {
      std::istringstream ops(doc_word(d, layer, "path_ops"));
      for (std::string entry; ops >> entry;) {
        const std::string id = fx_entry_id(entry);
        const std::string op = fx_entry_path(entry);
        if (id.empty() || op.empty()) continue;
        const auto add_prop = [&](const std::string& p) {
          if (has.find(" " + p + " ") != std::string::npos)
            names += (names.empty() ? "" : " ") + id + ":" + p;
        };
        add_prop(op);
        for (const auto& ex : kPathOpExtras) {
          if (op == ex.op) {
            if (ex.extra1) add_prop(ex.extra1);
            if (ex.extra2) add_prop(ex.extra2);
            break;
          }
        }
      }
    }
    if (!names.empty() && !said && more)
      *more +=
          (more->empty() ? "" : "; ") + std::string(card.title) + ": " + names;
    if (names.empty() || !said) continue;
    (past ? besides : all) += ((past ? besides : all).empty() ? "" : "; ") +
                              std::string(card.title) + ": " + names;
  }
  // The number of copies goes on the card of the first expression, as After
  // Effects' Repeater has Copies and Cavalry's Duplicator has Count. It is the
  // n of each(i, n, t, k).
  bool copies = has.find(" copies ") == std::string::npos;
  // The copies' own properties, appended at the end of the card, as doc_shown's
  // "Copies" does.
  std::string copied;
  for (const char* n : {"stagger", "stagger_from", "copy_fill", "copy_fill_way",
                        "copy_opacity_end", "tall", "copy_tall"})
    if (has.find(" " + std::string(n) + " ") != std::string::npos)
      copied += std::string(" ") + n;
  // One card per effect, in effect order. Effects that are turned off are
  // included because their values are kept.
  if (layer != 0)
    for (const std::string& entry : doc_fx_entries(d, layer, true)) {
      // A file effect, with or without parameters. Its card is where the user
      // reaches its visibility toggle, its bin and its code. Its values are
      // named as what draws it reads them (doc_fx_values_id).
      const std::string id = doc_fx_values_id(d, entry);
      const std::string w = fx_entry_path(entry);
      std::string card;
      if (const auto pack = doc_vism_pack(w)) {
        bool hasExpr = false;
        for (const std::string& step : pack->steps) {
          const bool expr = doc_expression(d, step);
          hasExpr = hasExpr || expr;
          if (const DocScript* sc = doc_script_of(d, step))
            for (const DocValue& one : sc->values) {
              const std::string key =
                  (expr || id.empty()) ? std::string(one.name)
                                       : id + ":" + one.name;
              if ((" " + card + " ").find(" " + key + " ") == std::string::npos)
                card += (card.empty() ? "" : " ") + key;
            }
        }
        if (!copies && hasExpr)
          card = "copies" + std::string(card.empty() ? "" : " ") + card + copied,
          copies = true;
      } else {
        if (const DocScript* sc = doc_script_of(d, w))
          for (const DocValue& one : sc->values)
            card += (card.empty() ? "" : " ") +
                    (id.empty() ? std::string(one.name) : id + ":" + one.name);
        if (!copies && doc_expression(d, w))
          card = "copies" + std::string(card.empty() ? "" : " ") + card + copied,
          copies = true;
      }
      // Pixel image effects get a shared Composite fold (mask, output mode,
      // background colour, blend, opacity) so any shelf shader works cleanly on
      // objects without modifying its source.
      const bool pixelFx = core::layer_traits(lk).isVisual &&
                           doc_fx_files({w}) && !doc_expression(d, w) &&
                           !solid_is(w) && !points_is(w);
      if (pixelFx) {
        const auto addComp = [&](const char* prop) {
          const std::string key = id.empty() ? std::string(prop) : id + ":" + prop;
          if ((" " + card + " ").find(" " + key + " ") == std::string::npos)
            card += (card.empty() ? "" : " ") + key;
        };
        const std::string maskKey =
            id.empty() ? std::string("effect_mask") : id + ":effect_mask";
        const std::string maskMode = doc_word(d, layer, maskKey.c_str());
        addComp("effect_mask");
        if (maskMode == "layer") addComp("effect_mask_layer");
        if (maskMode == "below" || maskMode == "layer")
          addComp("effect_mask_mode");
        addComp("effect_mask_invert");
        addComp("effect_output");
        addComp("effect_output_invert");
        addComp("effect_background");
        addComp("effect_background_opacity");
        addComp("effect_blend");
        addComp("effect_opacity");
      }
      card = doc_fx_title(w) + ": " + card;
      all += (all.empty() ? "" : "; ") + card;
    }
  // Per-instance Stroke cards: one for each entry in the "strokes" word
  // property. Each card carries the colour and width keyed by the instance id.
  if (layer != 0)
    for (const std::string& entry : doc_stroke_list(d, layer)) {
      const std::string id = fx_entry_id(entry);
      if (id.empty()) continue;
      all += (all.empty() ? "" : "; ") + std::string("Stroke: ") + id +
             ":stroke " + id + ":stroke_width " + id + ":cap " + id + ":join " +
             id + ":dash " + id + ":dash_offset " + id + ":stroke_align";
    }
  if (!besides.empty()) all += (all.empty() ? "" : "; ") + besides;
  if (core::kind_in_mask(lk, core::kMaskScriptCard))
    // The script's own card, holding the parameters its header declares.
    if (const std::vector<DocScript*> scs = doc_scripts_on(d, layer);
        !scs.empty()) {
      std::string names = layer == 0 ? "script follow" : "script";
      bool script_copied = false;
      // A script that lays copies, with each() or a Cavalry distribution or a
      // name such as "Repeater", gets the copy count on its card. A sketch only
      // paints and lays none.
      if (const DocScript* own = doc_script_of(d, doc_word(d, layer, "script"));
          !copies && own && own->run && !own->run->sketch())
        names += " copies", copies = true, script_copied = true;
      for (const DocScript* sc : scs)
        // Effect files have cards of their own, above. The lines of a sketch
        // that draw belong to its image.
        if (layer == 0 ||
            sc == doc_script_of(d, doc_word(d, layer, "script")) ||
            (std::filesystem::path(doc_word(d, layer, "file")).extension() ==
                 ".js" &&
             sc == doc_script_of(d, doc_word(d, layer, "file"), false)))
          // A parameter shared by two effects is listed once.
          for (const DocValue& one : sc->values)
            if ((" " + names + " ").find(" " + std::string(one.name) + " ") ==
                std::string::npos)
              names += std::string(" ") + one.name;
      // The copies' properties come last, after the script's own parameters.
      if (script_copied) names += copied;
      // No card if no script has parameters.
      if (names != "script")
        all += (all.empty() ? "" : "; ") + std::string("Script: ") + names;
    }
  if (isNullGroup) {
    const std::vector<DocExposedSlot> slots = doc_exposed_slots(d, layer);
    if (!slots.empty()) {
      std::string controls = "Controls:";
      for (const DocExposedSlot& slot : slots) controls += " " + slot.slot_key;
      all = controls + (all.empty() ? "" : "; " + all);
    }
  }
  return all;
}

namespace {

bool doc_range_impl(Doc& d, int layer, const char* name, double* low,
                    double* high, int depth) {
  if (!name || !*name || depth >= 8) return false;
  if (!strncmp(name, "pub_", 4)) {
    for (const DocExposedSlot& slot : doc_exposed_slots(d, layer))
      if (slot.slot_key == name)
        return doc_range_impl(d, slot.child_layer, slot.child_prop.c_str(), low,
                              high, depth + 1);
  }
  const std::string kind = doc_word(d, layer, "kind");
  for (const DocValue& one : doc_values)
    if (!strcmp(one.name, name) && doc_among(one.kinds, kind) && !one.words)
      return *low = one.low, *high = one.high, true;
  if (const DocValue* v = doc_script_value(d, layer, name); v && !v->words)
    return *low = v->low, *high = v->high, true;
  // Per-instance names carry an "id:" prefix; all instances share the same
  // range. See doc_shown_of for the same fall-through.
  if (const std::string base = fx_entry_path(name);
      base != name && !base.empty())
    return doc_range_impl(d, layer, base.c_str(), low, high, depth + 1);
  return false;
}

}  // namespace

bool doc_range(Doc& d, int layer, const char* name, double* low, double* high) {
  return doc_range_impl(d, layer, name, low, high, 0);
}

bool doc_on(Doc& d, int layer, const char* name) {
  if (doc_keys(d, layer, name)) return true;
  const std::string w = doc_word(d, layer, name);
  double low = 0, high = 0;
  return !w.empty() &&
         (!doc_range(d, layer, name, &low, &high) || std::atof(w.c_str()) != 0);
}

}  // namespace motolii
