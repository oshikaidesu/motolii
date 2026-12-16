#include "document/edit/layer_edit.h"

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <sstream>
#include <string>
#include <vector>

#include "base/color.h"
#include "core/layer_traits.h"
#include "document/card_table.h"
#include "document/cards.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/fx_put.h"
#include "document/edit/keys_put.h"
#include "document/edit/parent.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/scripts/expressions.h"
#include "document/scripts/recipes.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"
#include "media/video/video_layer.h"
#include "stage/render/render_stage.h"

namespace motolii {

bool doc_is_word_prop(Doc& d, int layer, const char* name) {
  if (!name || !*name) return false;
  const std::string kind = doc_word(d, layer, "kind");
  if (kind.empty()) return false;
  const char* const base = fx_entry_id(name).empty() ? name : name + 7;
  for (const DocValue& one : doc_values)
    if (!strcmp(one.name, base) && doc_among(one.kinds, kind))
      return one.words != nullptr;
  const size_t len = strlen(name);
  if (len > 5 && !strcmp(name + len - 5, "_loop")) return true;
  static thread_local int pub_depth = 0;
  if (!strncmp(name, "pub_", 4) && kind == "shape" && pub_depth < 8) {
    for (const DocExposedSlot& slot : doc_exposed_slots(d, layer)) {
      if (slot.slot_key == name) {
        ++pub_depth;
        const bool isWord =
            doc_is_word_prop(d, slot.child_layer, slot.child_prop.c_str());
        --pub_depth;
        return isWord;
      }
    }
  }
  if (!strncmp(base, "js_", 3) && core::layer_traits(kind).canScriptParams)
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        if (!strcmp(one.name, base)) return one.words != nullptr;
  return false;
}

namespace {

const DocValue* resolve_doc_value(Doc& d, int layer, const std::string& kind,
                                  const char* name, const char* base) {
  for (const DocValue& one : doc_values)
    if (!strcmp(one.name, base) && doc_among(one.kinds, kind)) return &one;
  // The keys of a value gone through again past the last one: `<name>_loop`.
  static const DocValue looped{
      "_loop", "video image text solid shape camera light environment stage",
      0,       0,
      false,   "none cycle pingpong offset"};
  const size_t nameLen = strlen(name);
  if (nameLen > 5 && !strcmp(name + nameLen - 5, "_loop")) {
    const std::string target(name, nameLen - 5);
    const bool ok = doc_knows(d, layer, target.c_str());
    d.error.clear();
    if (ok) return &looped;
  }
  // Keyframeable signal modulator parameters (`<prop>_mod_{amount,min,phase}`).
  static const DocValue mod_num{
      "_mod", "video image text solid shape camera light environment stage",
      -1e9,   1e9,
      true,   nullptr};
  const std::string_view sv(name);
  std::string_view prefix;
  if (sv.size() > 11 && sv.substr(sv.size() - 11) == "_mod_amount")
    prefix = sv.substr(0, sv.size() - 11);
  else if (sv.size() > 8 && sv.substr(sv.size() - 8) == "_mod_min")
    prefix = sv.substr(0, sv.size() - 8);
  else if (sv.size() > 10 && sv.substr(sv.size() - 10) == "_mod_phase")
    prefix = sv.substr(0, sv.size() - 10);
  if (!prefix.empty()) {
    const std::string pfx(prefix);
    const bool is_group =
        kind == "shape" && doc_word(d, layer, "shape") == "null";
    const bool ok = is_group || pfx == "position" || pfx == "scale" ||
                    pfx == "rotation" || doc_knows(d, layer, pfx.c_str());
    d.error.clear();
    if (ok) return &mod_num;
  }
  if (!strncmp(base, "js_", 3) && core::layer_traits(kind).canScriptParams) {
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        if (!strcmp(one.name, base)) return &one;
  }
  return nullptr;
}

std::string format_allowed_props(Doc& d, int layer, const std::string& kind,
                                 bool moves) {
  std::string all;
  for (const DocValue& one : doc_values)
    if (doc_among(one.kinds, kind) && (!moves || one.moves))
      all += std::string(all.empty() ? "" : ", ") + one.name;
  if (core::layer_traits(kind).canScriptParams)
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        if (!moves || one.moves)
          all += std::string(all.empty() ? "" : ", ") + one.name;
  return all;
}

bool validate_word_value(Doc& d, int layer, const std::string& kind,
                         const char* name, const DocValue& v,
                         const char* word) {
  if (!v.words)
    return d.error = std::string(name) + " is a number, told by set", false;
  if (*v.words && !doc_among(v.words, word))
    return d.error = std::string(name) + " is one of: " + v.words, false;
  if (!*word) return true;
  if (!strcmp(name, "marker") || !strcmp(name, "animation")) {
    const std::string has = doc_words(d, layer, name);
    if (has.empty())
      return d.error =
                 std::string("its file has no ") +
                 (!strcmp(name, "marker") ? "markers" : "movements of its own"),
             false;
    if (!doc_among(has.c_str(), word))
      return d.error = std::string(name) + " is one of: " + has, false;
  }
  if (!strcmp(name, "group_links")) {
    std::istringstream all(word);
    for (std::string tok; all >> tok;) {
      char* end = nullptr;
      const long id = std::strtol(tok.c_str(), &end, 10);
      if (*end || id <= 0 || id == layer ||
          doc_word(d, (int)id, "kind").empty())
        return d.error =
                   "group_links must list existing layer ids other than itself",
               false;
    }
  }
  if (!strcmp(name, "copy_tall") && strcmp(word, "none")) {
    std::istringstream all(word);
    for (std::string one; all >> one;) {
      char* end = nullptr;
      const double is = std::strtod(one.c_str(), &end);
      if (*end || !std::isfinite(is))
        return d.error =
                   "copy_tall is numbers, one for each copy, as 1 2.5 0.8",
               false;
    }
  }
  if (!strcmp(name, "copy_fill") && strcmp(word, "none")) {
    std::istringstream all(word);
    int n = 0;
    for (std::string one; all >> one; ++n)
      if (!is_hex_color(one, /*allow_alpha=*/false))
        return d.error = "copy_fill is colours of six digits, as ff3366 1b2fd8",
               false;
    if (n < 1)
      return d.error =
                 "copy_fill is colours of six digits, as ff3366 1b2fd8, or "
                 "none",
             false;
  }
  if (!strcmp(name, "background")) {
    std::istringstream all(word);
    for (std::string tok; all >> tok;) {
      const size_t at = tok.find('@');
      const std::string_view hex =
          at == std::string::npos ? std::string_view(tok)
                                  : std::string_view(tok).substr(0, at);
      if (!is_hex_color(hex))
        return d.error =
                   "background is one or more hex colours, as 0b1018 or "
                   "0b1018 1e3a5f",
               false;
    }
  }
  const std::string_view nameSv(name);
  const bool is_extra_stroke =
      nameSv.size() > 7 && nameSv.substr(nameSv.size() - 7) == ":stroke";
  if (doc_among("bevel_color side_color back_color", name) || is_extra_stroke ||
      (!strcmp(name, "fill") && kind == "light")) {
    if (!is_hex_color(word, /*allow_alpha=*/false))
      return d.error = std::string(name) + " is six digits, as ff3366", false;
  }
  return true;
}

bool validate_number_value(Doc& d, int layer, const char* name,
                           const DocValue& v, double num) {
  if (v.words)
    return d.error = std::string(name) + " is a word, told by say" +
                     (*v.words ? std::string(": ") + v.words : ""),
           false;
  if (!strcmp(name, "start") && (!std::isfinite(num) || num < 0.0))
    return d.error = "start must be >= 0", false;
  if (!strcmp(name, "duration") &&
      (!std::isfinite(num) || num < core::kMinLayerDuration))
    return d.error = "duration must be strictly positive", false;
  // low/high define slider bounds; only switches and alpha/opacity hard-clamp.
  const bool flag = doc_among(
      "keyed clip visible solo lock shadows clip_invert", name);
  const bool held = doc_among("opacity copy_opacity_end", name);
  if (!std::isfinite(num) || (flag && num != 0.0 && num != 1.0) ||
      (held && (num < v.low || num > v.high))) {
    char range[120];
    std::snprintf(range, sizeof range,
                  flag                  ? " is 0 or 1"
                  : !std::isfinite(num) ? " is a number"
                                        : " is from %g to %g",
                  v.low, v.high);
    return d.error = name + std::string(range), false;
  }
  if ((!strcmp(name, "connect") || !strcmp(name, "connect_to") ||
       !strcmp(name, "target")) &&
      num != 0.0 &&
      (num != std::floor(num) || (int)num == layer ||
       doc_word(d, (int)num, "kind").empty()))
    return d.error = std::string(name) + " is another layer that is there",
           false;
  if (!strcmp(name, "parent") && num != 0.0) {
    const int to = (int)num;
    if (to != num || doc_word(d, to, "kind").empty())
      return d.error = "a parent is a layer that is there", false;
    for (int up = to, n = 0; up && n < 1000;
         up = (int)doc_number(d, up, "parent", 0, 0), ++n)
      if (up == layer)
        return d.error =
                   "a layer cannot go with itself, nor with one that goes with "
                   "it",
               false;
  }
  return true;
}

}  // namespace

bool doc_knows(Doc& d, int layer, const char* name, const double* number,
               const char* word, bool key) {
  const std::string kind = doc_word(d, layer, "kind");
  if (kind.empty())
    return d.error = "there is no layer " + std::to_string(layer), false;
  if (!name) return true;
  // Exposed precomp controls (`pub_*` on a group) delegate schema validation.
  static thread_local int pub_depth = 0;
  const char* const base = fx_entry_id(name).empty() ? name : name + 7;
  const DocValue* v = resolve_doc_value(d, layer, kind, name, base);
  if (!v && !strncmp(name, "pub_", 4) && kind == "shape" && pub_depth < 8) {
    for (const DocExposedSlot& slot : doc_exposed_slots(d, layer)) {
      if (slot.slot_key == name) {
        ++pub_depth;
        const bool ok = doc_knows(d, slot.child_layer, slot.child_prop.c_str(),
                                  number, word, key);
        --pub_depth;
        return ok;
      }
    }
  }
  if (!v)
    return d.error = "a " + kind + " has no " + name + ": it has " +
                     format_allowed_props(d, layer, kind, false),
           false;
  if (number && !validate_number_value(d, layer, name, *v, *number))
    return false;
  if (word && !validate_word_value(d, layer, kind, name, *v, word))
    return false;
  if (key && !v->moves) {
    const std::string moving = format_allowed_props(d, layer, kind, true);
    return d.error = std::string(name) + " does not move: " +
                     (moving.empty() ? std::string("nothing of it does")
                                     : "keys go on " + moving),
           false;
  }
  if ((number || word || key) && strcmp(name, "lock") &&
      doc_effectively_locked(d, layer))
    return d.error = "it is locked", false;
  return true;
}

const char* doc_kind_of(const char* file) {
  static const struct {
    const char* kind;
    const char* ends;
  } made[] = {
      {"video", "mp4 mov m4v webm mkv avi gif apng"},
      {"sound", "mp3 wav m4a aac flac ogg opus"},
      {"image", "png jpg jpeg webp avif bmp tga tif tiff psd psb svg json lot mid js srt ass lrc"},
      {"solid", "glb gltf ply splat sog"},
      {"text", "ttf otf ttc"},
      {"environment", "hdr exr"}};
  std::string end = std::filesystem::path(file).extension().generic_string();
  for (char& c : end) c = (char)std::tolower((unsigned char)c);
  if (doc_among(doc_shapes, file)) return "solid";
  if (doc_among(doc_flat_shapes, file)) return "shape";
  for (const auto& one : made)
    if (end.size() > 1 && doc_among(one.ends, end.substr(1))) return one.kind;
  return "";
}
int doc_add(Doc& d, const char* kind, const char* file) {
  // No kind was given, so the file decides.
  if (!*kind) kind = doc_kind_of(file);
  if (!*kind)
    return d.error = std::string("no kind of layer is made from ") + file, 0;
  // A sound is added as a hidden video that is heard.
  // layer has no image, only its wave on the timeline
  // (docs/design/alight_motion_ui.md line 177), and Extract Sound's copy
  // (doc_extract_sound) is likewise a hidden video that is heard. Its
  // visibility switch shows its wave (video_layer.h).
  const bool sound = !strcmp(kind, "sound");
  if (sound) kind = "video";
  if (!doc_among(doc_kinds, kind))
    return d.error = std::string("a layer is one of: ") + doc_kinds, 0;
  if (!strcmp(kind, "light") && !doc_among("sun point spot", file))
    return d.error = "a light is a sun, a point or a spot", 0;
  if (!strcmp(kind, "environment") && (!file || !*file)) file = "lightroom";
  // Every layer gets an explicit finite positive duration on creation (no -1
  // open-ended sentinel exists in the model).
  double defaultLen = core::kDefaultLayerDuration;
  if (const core::Property* lp = doc_core_prop(d, 0, "layer_length");
      lp && lp->hasNumeric) {
    if (lp->keyframes.empty()) {
      if (lp->number >= core::kMinLayerDuration) defaultLen = lp->number;
    } else {
      for (const core::Keyframe& kf : lp->keyframes)
        if (kf.time == 0.0 && kf.value >= core::kMinLayerDuration)
          defaultLen = kf.value;
    }
  }
  if (!strcmp(kind, "video") && file && *file) {
    // Media clips initialize to their actual probed length (falling back to
    // defaultLen only when the file cannot be probed).
    const double probed = video_probe_duration(file);
    if (probed >= core::kMinLayerDuration) defaultLen = probed;
  }
  // The layer comes on at the stage's present time, the playhead, as in
  // AbsentMotion's addAudio and addText: startTime is frameStart(frame).
  doc_act(d);
  const int layer = doc_create_layer(d);
  bool ok = layer != 0;
  if (ok) ok = doc_write_word(d, layer, "kind", kind);
  const char* fileProp =
      ((!strcmp(kind, "solid") && doc_among(doc_shapes, file)) ||
       !strcmp(kind, "shape"))
          ? "shape"
          : "file";
  if (ok) ok = doc_write_word(d, layer, fileProp, file);
  if (ok && d.stage && d.stage->now > 0.0)
    ok = doc_write_number(d, layer, "start", d.stage->now);
  // A new text comes with a word to read, at a size that fits a stage, in the
  // gray that AbsentMotion's addText fills one with: TextActions.kt 0xFF7F7F7F.
  if (ok && !strcmp(kind, "text")) {
    ok = doc_write_word(d, layer, "text", "Text") &&
         doc_write_number(d, layer, "size", 0.5) &&
         doc_write_word(d, layer, "fill", "7f7f7f");
  }
  // Solids default to true 3D; flat layers default to 2.5D billboard space.
  if (ok && core::layer_traits(kind).hasSpace) {
    ok = doc_write_word(d, layer, "space",
                        core::layer_traits(kind).default_space_word());
  } else if (ok && !strcmp(kind, "environment")) {
    std::string ext = std::filesystem::path(file).extension().generic_string();
    for (char& c : ext) c = (char)std::tolower((unsigned char)c);
    if (ext == ".hdr" || ext == ".exr") {
      ok = doc_write_word(d, layer, "hdr_file", file) &&
           doc_write_word(d, layer, "behind", "hdr");
    } else {
      ok = doc_write_word(d, layer, "room", file);
    }
  }
  if (ok) ok = doc_write_number(d, layer, "duration", defaultLen);
  if (ok && sound) ok = doc_write_number(d, layer, "visible", 0.0);
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? layer : 0;
}
bool doc_effectively_locked(Doc& d, int layer) {
  if (layer <= 0) return false;
  int cur = layer;
  for (int hop = 0; cur > 0 && hop < 64; ++hop) {
    if (doc_number(d, cur, "lock", 0, 0) > 0.5) return true;
    cur = (int)doc_number(d, cur, "parent", 0, 0);
  }
  return false;
}
int doc_duplicate(Doc& d, int layer) {
  if (!doc_knows(d, layer)) return d.error = "that is no layer", 0;
  return doc_duplicate_layer(d, layer);
}
bool doc_remove(Doc& d, int layer) {
  if (doc_knows(d, layer) && doc_effectively_locked(d, layer))
    return d.error = "it is locked", false;
  return doc_knows(d, layer) && doc_erase_layer(d, layer);
}
bool doc_set(Doc& d, int layer, const char* name, double is) {
  if (!strcmp(name, "parent")) return doc_parent(d, layer, is);
  return doc_knows(d, layer, name, &is) && doc_write_number(d, layer, name, is);
}
namespace {

// Returns true if handled (writes result into `handledOk`).
bool try_say_space_converted(Doc& d, int layer, const char* word,
                             bool& handledOk) {
  if (!word || layer <= 0 || !d.stage || !d.stage->film ||
      !doc_knows(d, layer, "space", nullptr, word))
    return false;
  const bool was2d = doc_literal_word(d, layer, "space") == "2d";
  const bool next2d = !strcmp(word, "2d");
  if (was2d == next2d) return false;
  namespace math = filament::math;
  const double now = d.stage->now;
  const int cam = doc_active_camera(d, now);
  const DocViewCamera seen = doc_view_camera_of(d, cam, now);
  const bool ortho = seen.ortho;
  const double rigScale = doc_camera_rig_scale(d, cam, seen, false);
  const math::mat4 filmModel = stage_cam_model(d.stage->film);
  const math::mat4 above = doc_above(d, layer, now);
  const math::mat4 aboveInv = inverse(above);
  const double x = doc_number(d, layer, "x", now, 0);
  const double y = doc_number(d, layer, "y", now, 0);
  const double z = doc_number(d, layer, "z", now, 0);
  const double sx = doc_number(d, layer, "scale_x", now, 1);
  const double sy = doc_number(d, layer, "scale_y", now, 1);
  const double rot = doc_number(d, layer, "rotate", now, 0);
  const double camRoll = cam ? doc_number(d, cam, "rotate", now, 0) : 0.0;
  double nx = x, ny = y, nz = z, nsx = sx, nsy = sy, nrot = rot;
  bool convert = false;
  double scaleRatio = 1.0;
  if (!was2d && next2d) {
    const math::double3 worldPos = (above * math::double4{x, y, z, 1.0}).xyz;
    const math::double3 camLocal =
        (inverse(filmModel) * math::double4{worldPos, 1.0}).xyz;
    if (camLocal.z < -1e-4 && rigScale > 1e-6) {
      const double ratio = (ortho ? 1.0 : -kStageBack / camLocal.z) / rigScale;
      const math::double3 local =
          (aboveInv * math::double4{camLocal.x * ratio, camLocal.y * ratio, 0.0,
                                    1.0})
              .xyz;
      nx = local.x, ny = local.y, nsx = sx * ratio, nsy = sy * ratio;
      nrot = rot - camRoll;
      scaleRatio = ratio;
      convert = true;
    }
  } else if (was2d && !next2d && rigScale > 1e-6) {
    const math::double3 screenPt = (above * math::double4{x, y, 0.0, 1.0}).xyz;
    const double ratio = rigScale * (ortho ? 1.0 : seen.far);
    const math::double3 camLocal{screenPt.x * ratio, screenPt.y * ratio,
                                 -kStageBack * seen.far};
    const math::double3 local =
        (aboveInv * (filmModel * math::double4{camLocal, 1.0})).xyz;
    nx = local.x, ny = local.y, nz = local.z;
    nsx = sx * ratio, nsy = sy * ratio, nrot = rot + camRoll;
    scaleRatio = ratio;
    convert = true;
  }
  const struct {
    const char* prop;
    double cur;
    double next;
    bool active;
    bool multiplicative;
  } updates[] = {
      {"x", x, nx, true, false},         {"y", y, ny, true, false},
      {"z", z, nz, !next2d, false},      {"scale_x", sx, nsx, true, true},
      {"scale_y", sy, nsy, true, true},  {"rotate", rot, nrot, true, false},
  };
  bool moved = false;
  if (convert) {
    for (const auto& u : updates) {
      if (!u.active) continue;
      if (u.multiplicative ? std::fabs(scaleRatio - 1.0) > 1e-5
                           : std::fabs(u.next - u.cur) > 1e-5)
        moved = true;
    }
  }
  if (!moved) return false;
  doc_act(d);
  bool ok = doc_write_word(d, layer, "space", word);
  for (const auto& u : updates) {
    if (!ok || !u.active) continue;
    const core::Property* prop = doc_core_prop(d, layer, std::string_view(u.prop));
    const bool keyed = prop && prop->is_keyed();
    if (u.multiplicative) {
      if (std::fabs(scaleRatio - 1.0) <= 1e-5) continue;
      ok = keyed ? doc_transform_prop(d, layer, u.prop, scaleRatio, 0.0)
                 : doc_set(d, layer, u.prop, u.next);
    } else {
      if (std::fabs(u.next - u.cur) <= 1e-5) continue;
      ok = keyed ? doc_transform_prop(d, layer, u.prop, 1.0, u.next - u.cur)
                 : doc_set(d, layer, u.prop, u.next);
    }
  }
  if (!ok) d.act.ok = false;
  handledOk = doc_acted(d) && ok;
  return true;
}

// Composite -> Each transfers group centroid offset to direct children so they
// stay put and subsequent group_links never jump.
bool try_say_group_apply_each(Doc& d, int layer, const char* word,
                              bool& handledOk) {
  if (!word || layer <= 0 || strcmp(word, "each") ||
      !doc_knows(d, layer, "group_apply", nullptr, word) ||
      doc_literal_word(d, layer, "group_apply") == "each")
    return false;
  const double now = d.stage ? d.stage->now : 0.0;
  const double deltas[3] = {doc_number(d, layer, "x", now, 0.0),
                            doc_number(d, layer, "y", now, 0.0),
                            doc_number(d, layer, "z", now, 0.0)};
  const bool hasShift = std::fabs(deltas[0]) > 1e-6 ||
                        std::fabs(deltas[1]) > 1e-6 ||
                        std::fabs(deltas[2]) > 1e-6;
  if (!hasShift || doc_keys(d, layer, "x") || doc_keys(d, layer, "y") ||
      doc_keys(d, layer, "z"))
    return false;
  doc_core_refresh(d);
  std::vector<int> directKids;
  for (const auto& [cid, cl] : d.core.layers())
    if (cid > 0 && cl.parent == layer && !doc_effectively_locked(d, cid))
      directKids.push_back(cid);
  doc_act(d);
  bool ok = doc_write_word(d, layer, "group_apply", word);
  const char* const axes[3] = {"x", "y", "z"};
  for (int cid : directKids) {
    for (int a = 0; ok && a < 3; ++a) {
      if (std::fabs(deltas[a]) <= 1e-6) continue;
      ok = doc_keys(d, cid, axes[a])
               ? doc_transform_prop(d, cid, axes[a], 1.0, deltas[a])
               : doc_set(d, cid, axes[a],
                         doc_number(d, cid, axes[a], now, 0.0) + deltas[a]);
    }
  }
  for (int a = 0; ok && a < 3; ++a)
    if (std::fabs(deltas[a]) > 1e-6) ok = doc_set(d, layer, axes[a], 0.0);
  if (!ok) d.act.ok = false;
  handledOk = doc_acted(d) && ok;
  return true;
}

bool say_known_word(Doc& d, int layer, const char* name, const char* word) {
  // Keyable word properties (e.g. `text`) respect keyframes and Animate-all.
  const std::string prevErr = d.error;
  const bool keyable = doc_knows(d, layer, name, nullptr, word, true);
  d.error = prevErr;
  if (keyable && (doc_keys(d, layer, name) > 0 || d.keying.on)) {
    const double at = d.stage ? d.stage->now : 0.0;
    if (doc_keys(d, layer, name) > 0 || at <= d.keying.from) {
      const char* easing = doc_keys(d, layer, name, at) > 0 ? nullptr : "step";
      return doc_key_word(d, layer, name, at, word, easing);
    }
    const std::string was = doc_word_at(d, layer, name, d.keying.from);
    doc_act(d);
    const bool ok =
        doc_key_word(d, layer, name, d.keying.from, was.c_str(), "step") &&
        doc_key_word(d, layer, name, at, word, "step");
    if (!ok) d.act.ok = false;
    return doc_acted(d) && ok;
  }
  DocScript* sc =
      !strcmp(name, "script") && doc_word(d, layer, "kind") == "solid"
          ? doc_script_of(d, word)
          : nullptr;
  if (!sc || !sc->run || !sc->run->sketch() || !sc->run->ok())
    return doc_write_word(d, layer, name, word);
  doc_act(d);
  doc_write_word(d, layer, name, word);
  if (const std::string shape = sc->run->shape(); !shape.empty()) {
    doc_say(d, layer, "shape", shape.c_str());
    doc_set(d, layer, "copies", shape == "sketch" ? 1 : sc->run->most());
  }
  return doc_acted(d);
}

bool say_effect_color_hex(Doc& d, int layer, const char* name,
                          const char* word) {
  // ISF effect color is stored as _x/_y/_z (+ _w alpha); preserve alpha.
  if (!name || !word) return false;
  const std::string base(name), why = d.error;
  double rgba[4];
  if (!parse_hex_rgba(word, rgba, /*allow_alpha=*/false) ||
      !doc_knows(d, layer, (base + "_x").c_str()))
    return d.error = why, false;
  doc_act(d);
  for (int i = 0; i < 3; ++i)
    doc_put(d, layer, (base + "_" + "xyz"[i]).c_str(),
            d.stage ? d.stage->now : 0.0, rgba[i]);
  return doc_acted(d);
}

}  // namespace

bool doc_say(Doc& d, int layer, const char* name, const char* word) {
  if (!strcmp(name, "script") && word && *word && !strchr(word, '/')) {
    if (const std::string file = doc_recipe_code_path(word); !file.empty())
      return doc_say(d, layer, name, file.c_str());
  }
  if (!strcmp(name, "script") && word && layer != 0 &&
      doc_knows(d, layer, "fx") && doc_word(d, layer, "kind") != "camera" &&
      doc_word(d, layer, "kind") != "environment" &&
      doc_expression(d, word)) {
    std::vector<std::string> list = doc_fx_entries(d, layer, true);
    if (std::any_of(list.begin(), list.end(), [&](const std::string& w) {
          return fx_entry_path(w) == word;
        }))
      return true;
    list.push_back(word);
    return doc_fx_say(d, layer, list);
  }
  if (!strcmp(name, "fill") && !doc_word(d, layer, "fill_media").empty()) {
    doc_act(d);
    if (!doc_say(d, layer, "fill_media", "") || !doc_say(d, layer, name, word))
      d.act.ok = false;
    return doc_acted(d);
  }
  if (bool ok = false; !strcmp(name, "space") &&
                       try_say_space_converted(d, layer, word, ok))
    return ok;
  if (bool ok = false; !strcmp(name, "group_apply") &&
                       try_say_group_apply_each(d, layer, word, ok))
    return ok;
  if (doc_knows(d, layer, name, nullptr, word))
    return say_known_word(d, layer, name, word);
  return say_effect_color_hex(d, layer, name, word);
}

int doc_extract_sound(Doc& d, int layer) {
  if (!doc_knows(d, layer) || doc_word(d, layer, "kind") != "video")
    return d.error = "only a video's sound is taken out", 0;
  doc_act(d);
  const int made = doc_duplicate(d, layer);
  const bool ok =
      made && doc_set(d, made, "visible", 0) &&
      doc_say(d, made, "name", (doc_name(d, layer) + " (sound)").c_str()) &&
      doc_set(d, layer, "volume", 0);
  if (!ok) d.act.ok = false;
  return (doc_acted(d) && ok) ? made : 0;
}

}  // namespace motolii
