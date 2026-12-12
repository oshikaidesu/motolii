#include "document/evaluate/place.h"

#include <filament/RenderableManager.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <set>
#include <sstream>

#include "community/script_runner/script_runner.h"
#include "core/layer_traits.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/bodies.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/shown.h"
#include "document/marks.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"
#include "media/midi_notes.h"
#include "media/midi_roll.h"
#include "media/sound_level.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

namespace math = filament::math;
using filament::MaterialInstance;
using filament::math::float2;

math::double3 doc_position(Doc& d, int layer, double at) {
  return math::double3{doc_literal(d, layer, "x", at, 0),
                       doc_literal(d, layer, "y", at, 0),
                       doc_literal(d, layer, "z", at, 0)};
}

double doc_stage_pixel(Doc& d, int layer, double at) {
  if (!d.stage || !d.stage->camera)
    return 2.0 / std::max(1.0, doc_comp_high(d));
  return (double)d.stage->h /
         std::max(1.0, doc_comp_high(d) * doc_point(d, layer, at));
}

math::double3 doc_anchor(Doc& d, int layer, double at, math::float2 half,
                         float deep) {
  return math::double3{doc_literal(d, layer, "anchor_x", at, 0) * half.x,
                       doc_literal(d, layer, "anchor_y", at, 0) * half.y,
                       doc_literal(d, layer, "anchor_z", at, 0) * deep};
}

namespace {
// Returns the depth scale of a layer at time `now`. A scale of exactly 0 would
// make the matrix singular, so a layer that is not a solid gets 1e-3 instead.
double doc_scale_z(Doc& d, int layer, double now) {
  const double z = doc_literal(d, layer, "scale_z", now, 1);
  return z == 0 && doc_word(d, layer, "kind") != "solid" ? 1e-3 : z;
}
// The layers whose copies are being laid right now (doc_laid,
// doc_copies_laid).
thread_local std::set<int> doc_laying;

struct LayingGuard {
  std::set<int>& set;
  int layer;
  LayingGuard(std::set<int>& s, int l) : set(s), layer(l) { set.insert(layer); }
  ~LayingGuard() { set.erase(layer); }
};
// Where a script, or the notes of a MIDI file, put one copy of a layer: its
// position, rotation and size. `by` says what produced it: 0 for neither, 1 for
// a MIDI file's note, 2 for a script's each().
struct DocLaid {
  ScriptCopy c;
  int by = 0;
};
// Returns the expressions that place the copies of `layer`. Returns an empty
// list for a sketch, whose mesh has no copies to place (see sketch.h). The
// result is the same for every copy, so while the document is being evaluated
// at one time (d.place_cache.evaluating, and the document cannot change
// meanwhile) it is computed once per layer and cached in d.place_cache.placing,
// like the copy_tall values.
std::vector<DocOwnedScript> doc_placing_scs(Doc& d, int layer) {
  const auto ask = [&] {
    return doc_literal_word(d, layer, "shape") != "sketch"
               ? doc_expressions_placed(d, layer)
               : std::vector<DocOwnedScript>{};
  };
  if (!d.place_cache.evaluating) return ask();
  DocPlaceCache::Placing& kept = d.place_cache.placing[layer];
  if (!kept.laid)
    kept.laid = true, kept.scs = ask(),
    kept.from = kept.scs.empty() ? "" : doc_expressions_said(d, layer);
  return kept.scs;
}
// Returns the AbsentEffect motions on `layer` at time `said`, cached per layer
// while the document is being evaluated, like doc_placing_scs.
std::vector<AbsentEffect> doc_placing_absent(Doc& d, int layer, double said) {
  if (!d.place_cache.evaluating) return doc_absent_on(d, layer, said);
  DocPlaceCache::Placing& kept = d.place_cache.placing[layer];
  if (kept.absentAt != said)
    kept.absentAt = said, kept.absent = doc_absent_on(d, layer, said);
  return kept.absent;
}
// Evaluates and caches scripted copy placement for `layer` at `said` in
// `d.place_cache.scripted` so `doc_laid` and `doc_copies_laid` share one run.
const std::vector<ScriptCopy>& doc_scripted_copies(
    Doc& d, int layer, const std::vector<DocOwnedScript>& scs, int n,
    double said) {
  DocPlaceCache::Scripted& kept = d.place_cache.scripted[layer];
  // `clock` is the layer's own time. A part after a cut continues from where
  // it was before the cut; see doc_own_clock.
  const double gone = doc_literal(d, layer, "begin", 0, 0),
               begins = doc_literal(d, layer, "start", 0, 0) - gone,
               clock = doc_own_time(d, layer, said, said - begins);
  // Recompute all copies at once, so that the parameters are read once.
  if (const std::string from = d.place_cache.evaluating
                                   ? d.place_cache.placing[layer].from
                                   : doc_expressions_said(d, layer);
      kept.at != said || kept.own != clock ||
      kept.made != doc_scripts_made(d) || (int)kept.copies.size() != n ||
      kept.from != from) {
    kept.at = said, kept.own = clock, kept.made = doc_scripts_made(d),
    kept.from = from;
    LayingGuard guard(doc_laying, layer);
    kept.copies = doc_expressions_lay(d, layer, scs, n, said, clock, gone);
  }
  return kept.copies;
}

// Returns the placement of copy `copy` of the `n` copies of `layer` at time
// `said`, as given by the layer's MIDI file or script. It is asked first, so
// that a falloff weighs each copy by the position where the copy lies.
DocLaid doc_laid(Doc& d, int layer, int copy, int n, double said) {
  DocLaid out;
  // If the layer's script is a MIDI file, each copy is one note of the file;
  // see midi_notes.h. Otherwise the script and the layer's expressions place
  // each copy, on top of what the copy's own values say.
  if (const std::string& notes = doc_literal_word(d, layer, "script");
      notes.size() >= 4 && notes.compare(notes.size() - 4, 4, ".mid") == 0) {
    DocPlaceCache::Scripted& kept = d.place_cache.scripted[layer];
    const double speed = doc_number(d, layer, "speed", said, 1);
    // Recompute only when the time, speed, or number of copies changed. The
    // speed scales the file's beats like the playback speed of a video.
    if (kept.at != said || kept.speed != speed || (int)kept.copies.size() != n) {
      // midi_roll_box returns the size of the piano roll of the same file at
      // the same speed (midi_roll.cpp). The copies' highest row is placed where
      // the roll has its top row, which is the file's highest note.
      std::string why;
      double w = 0, h = 0;
      midi_roll_box(
          midi_roll_file(
              notes, speed == 1.0 ? 0.0 : midi_bpm(notes.c_str()) * speed, why),
          w, h);
      kept.at = said, kept.speed = speed,
      kept.copies = midi_copies(
          midi_of(notes), n,
          (said - doc_literal(d, layer, "start", 0, 0)) * speed,
          doc_comp_high(d) / 1080.0 * doc_stage_pixel(d, layer, said), h);
    }
    const ScriptCopy c =
        copy >= 0 && (size_t)copy < kept.copies.size()
            ? kept.copies[(size_t)copy]
            : ScriptCopy{};
    out.c = c, out.by = 1;
  } else if (const std::vector<DocOwnedScript> scs = doc_placing_scs(d, layer);
             !scs.empty()) {
    // An expression may ask where its own layer's copies are while they are
    // being laid (layerValue with k.id and a copy:
    // document/scripts/script_reads.h). It is told where they lie without the
    // script and the expressions.
    if (doc_laying.count(layer)) return out;
    const std::vector<ScriptCopy>& copies =
        doc_scripted_copies(d, layer, scs, n, said);
    const ScriptCopy c = copy >= 0 && (size_t)copy < copies.size()
                             ? copies[(size_t)copy]
                             : ScriptCopy{};
    out.c = c, out.by = 2;
    // A copy with a mass is a rigid body: it lies where Jolt has it (bodies.h).
    if (out.c.mass >= 0) doc_body_over(d, layer, copy, said, out.c);
  }
  return out;
}

// Direct child layers of a group (`shape == "null"`) in layer stack order,
// cached per evaluation frame.
std::vector<int> doc_group_children(Doc& d, int group) {
  const auto collect = [&] {
    std::vector<int> kids;
    if (doc_literal_word(d, group, "shape") != "null") return kids;
    for (const int t : doc_laid(d))
      if (t != group && (int)doc_literal(d, t, "parent", 0, 0) == group)
        kids.push_back(t);
    return kids;
  };
  if (!d.place_cache.evaluating) return collect();
  DocPlaceCache::Placing& kept = d.place_cache.placing[group];
  if (!kept.childrenReady) kept.childrenReady = true, kept.children = collect();
  return kept.children;
}

math::mat4 script_copy_matrix(const ScriptCopy& c) {
  const double* m = c.matrix;
  return math::mat4::rotation(c.rotate * (double)TAU / 360.0,
                              math::double3{0, 0, 1}) *
         math::mat4::rotation(c.rotate_y * (double)TAU / 360.0,
                              math::double3{0, 1, 0}) *
         math::mat4::rotation(c.rotate_x * (double)TAU / 360.0,
                              math::double3{1, 0, 0}) *
         math::mat4::scaling(math::double3{c.size * c.scale_x,
                                           c.size * c.scale_y,
                                           c.size * c.scale_z}) *
         math::mat4(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9],
                    m[10], m[11], m[12], m[13], m[14], m[15]);
}
}  // namespace

bool doc_group_array_copy(Doc& d, int child, double said, ScriptCopy* out) {
  if (!out) return false;
  const int parent = (int)doc_literal(d, child, "parent", 0, 0);
  if (parent <= 0 || parent == child) return false;
  if (doc_literal_word(d, parent, "shape") != "null") return false;
  if (doc_placing_scs(d, parent).empty()) return false;
  const std::vector<int> kids = doc_group_children(d, parent);
  const auto it = std::find(kids.begin(), kids.end(), child);
  if (it == kids.end()) return false;
  const int idx = (int)(it - kids.begin());
  const DocLaid laid = doc_laid(d, parent, idx, (int)kids.size(), said);
  if (laid.by != 2) return false;
  *out = laid.c;
  return true;
}

std::vector<ScriptCopy> doc_copies_laid(Doc& d, int layer, int n, double said) {
  doc_register_eval_host();
  const std::vector<DocOwnedScript> scs = doc_placing_scs(d, layer);
  if (scs.empty() || doc_laying.count(layer)) return {};
  // Avoid colliding with the MIDI branch of `doc_laid` in `place_cache.scripted`.
  if (std::filesystem::path(doc_literal_word(d, layer, "script")).extension() ==
      ".mid") {
    const double gone = doc_literal(d, layer, "begin", 0, 0),
                 begins = doc_literal(d, layer, "start", 0, 0) - gone;
    LayingGuard guard(doc_laying, layer);
    return doc_expressions_lay(d, layer, scs, n, said,
                               doc_own_time(d, layer, said, said - begins),
                               gone);
  }
  return doc_scripted_copies(d, layer, scs, n, said);
}

math::mat4 doc_place(Doc& d, int layer, double now, int deeper, int copy,
                     bool member) {
  doc_register_eval_host();
  // While isolating a group (view-only, never during export), place that group
  // at local identity so it sits upright and centered like entering a pre-comp.
  if (d.isolated_group > 0 && !d.video_export.writing &&
      layer == d.isolated_group)
    return math::mat4{};
  // Camera layers use Y-X-Z rotation order and Z-target anchor in
  // doc_view_camera_of; return the exact same world frame so children parented
  // to a camera never detach.
  if (doc_literal_word(d, layer, "kind") == "camera") {
    const DocViewCamera v = doc_view_camera_of(d, layer, now);
    return math::mat4::translation(v.look) * v.round;
  }
  // The time itself, before the copy's delay is subtracted. What places the
  // copies is evaluated at this time.
  const double said = now;
  // Restores the copy context that was set before this call when the function
  // returns.
  struct Placing {
    Doc& d;
    int copy, n;
    bool hasAt;
    math::double3 at;
    ~Placing() {
      d.copy_context.copy = copy, d.copy_context.n = n,
      d.copy_context.has_at = hasAt, d.copy_context.at = at;
    }
  } was{d, d.copy_context.copy, d.copy_context.n, d.copy_context.has_at,
        d.copy_context.at};
  {
    const int many = member ? doc_members(d, layer) : 1;
    d.copy_context.copy = member ? copy : 0, d.copy_context.n = many,
    d.copy_context.has_at = false;
  }
  // A copy is shown with its delay: the layer as it was that much earlier.
  if (member) now -= doc_delay(d, layer, copy);
  const auto turned = [&](const char* name, math::double3 about) {
    return math::mat4::rotation(
        doc_literal(d, layer, name, now, 0) * (double)TAU / 360.0, about);
  };
  float2 half{0.5f};
  float deep = 0.f;
  doc_anchor_half(d, layer, &half, &deep);
  const math::double3 anchor = doc_anchor(d, layer, now, half, deep);
  // A copy is offset in stage units, so that a larger layer does not get larger
  // gaps. The script or the MIDI file places it (doc_laid) relative to the
  // layer's own position. Then it is rotated and scaled as they say, about its
  // anchor.
  // A group with children applies its expressions as an array over its child
  // layers (doc_group_array_copy) rather than offsetting the group hull itself.
  const bool groupDrivesChildren =
      doc_literal_word(d, layer, "shape") == "null" &&
      !doc_group_children(d, layer).empty();
  const int n = member ? doc_members(d, layer) : 1;
  const DocLaid laid = (member && !groupDrivesChildren)
                           ? doc_laid(d, layer, copy, n, said)
                           : DocLaid{};
  math::double3 shift{0.0};
  math::mat4 own;
  if (ScriptCopy grpCopy; doc_group_array_copy(d, layer, said, &grpCopy)) {
    shift += math::double3{grpCopy.x, grpCopy.y, grpCopy.z};
    own = own * script_copy_matrix(grpCopy);
  }
  if (member) {
    // Apply the scripted offset first, so that a falloff reads the position
    // where the copy lies.
    shift += math::double3{laid.c.x, laid.c.y, laid.c.z};
  }
  // Record the layer/copy's world position for spatial `field` signals.
  // Use literal/keyframe base x/y/z via doc_number only when not already inside
  // a position-signal evaluation to avoid self-recursion.
  static thread_local bool in_signal_at = false;
  if (!in_signal_at && doc_has_signals(d, layer)) {
    in_signal_at = true;
    d.copy_context.at =
        (doc_above(d, layer, now, deeper) *
         math::double4{doc_number(d, layer, "x", now, 0) + shift.x,
                       doc_number(d, layer, "y", now, 0) + shift.y,
                       doc_number(d, layer, "z", now, 0) + shift.z, 1.0})
            .xyz;
    d.copy_context.has_at = true;
    in_signal_at = false;
  }
  // A MIDI file shown as a piano roll scrolls past. At the layer's start time
  // its beginning is at the layer, and it moves 300 points per second, as in
  // ALMaMPlayer's track.gd.
  if (const std::string& file = doc_literal_word(d, layer, "file");
      file.size() >= 4 && file.compare(file.size() - 4, 4, ".mid") == 0) {
    const double speed = doc_number(d, layer, "speed", said, 1),
                 point = doc_point(d, layer, said);
    std::string why;
    double w = 0, h = 0;
    if (point > 0 &&
        midi_roll_box(
            midi_roll_file(
                file, speed == 1.0 ? 0.0 : midi_bpm(file.c_str()) * speed, why),
            w, h))
      shift.x +=
          (0.5 * w - 300.0 * (said - doc_literal(d, layer, "start", 0, 0))) /
          point;
  }
  // by == 1: a MIDI note, scaled to the size it was given. by == 2: a script's
  // copy, rotated and scaled as its script and expressions say.
  if (laid.by == 1)
    own = own * math::mat4::scaling(laid.c.size);
  else if (laid.by == 2)
    own = own *
          math::mat4::rotation(laid.c.rotate * (double)TAU / 360.0,
                               math::double3{0, 0, 1}) *
          math::mat4::rotation(laid.c.rotate_y * (double)TAU / 360.0,
                               math::double3{0, 1, 0}) *
          math::mat4::rotation(laid.c.rotate_x * (double)TAU / 360.0,
                               math::double3{1, 0, 0}) *
          math::mat4::scaling(math::double3{laid.c.size * laid.c.scale_x,
                                            laid.c.size * laid.c.scale_y,
                                            laid.c.size * laid.c.scale_z}) *
          [&] {
            const double* m = laid.c.matrix;
            return math::mat4(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7],
                              m[8], m[9], m[10], m[11], m[12], m[13], m[14],
                              m[15]);
          }();
  // Apply the motion of the layer's AbsentEffect list, in stack order, as
  // absent_motion.h does for Alight Motion.
  if (const std::vector<AbsentEffect> moving =
          doc_placing_absent(d, layer, said);
      !moving.empty()) {
    const double begins = doc_literal(d, layer, "start", 0, 0);
    const AbsentMoved m =
        absent_motion(moving, layer, 1000.0 * begins,
                      1000.0 * doc_layer_ends(d, layer), 1000.0 * said);
    // The size of one document pixel in stage units where the layer stands, as
    // for the copies of a script.
    const double pixel = doc_stage_pixel(d, layer, said);
    // Alight Motion's y axis points down; the stage's points up.
    shift += math::double3{m.x * pixel, -m.y * pixel, m.z * pixel};
    // Alight Motion rotates clockwise, so the angle is negated.
    own = own *
          math::mat4::rotation(-m.rotate * (double)TAU / 360.0,
                               math::double3{0, 0, 1}) *
          math::mat4::scaling(math::double3{m.scale_x, m.scale_y, 1.0});
    // Offset each copy as the repeat effect lays it out.
    if (const std::vector<AbsentCopy>& copies =
            doc_absent_copies(d, layer, said);
        member && copy < (int)copies.size()) {
      const AbsentCopy& c = copies[(size_t)copy];
      shift += math::double3{c.x * pixel, -c.y * pixel, 0.0};
      own = own *
            math::mat4::rotation(-c.rotate * (double)TAU / 360.0,
                                 math::double3{0, 0, 1}) *
            math::mat4::scaling(c.scale);
    }
  }
  // Vertical scale, with the anchor staying fixed. A copy is also scaled by its
  // entry in copy_tall.
  double tall = doc_literal(d, layer, "tall", now, 1);
  if (member) {
    auto found = d.place_cache.talls.find(layer);
    // Parse copy_tall once per time step and cache it in d.place_cache.talls.
    if (found == d.place_cache.talls.end()) {
      std::istringstream said(doc_literal_word(d, layer, "copy_tall"));
      std::vector<double> all;
      for (std::string one; said >> one && one != "none";)
        all.push_back(std::atof(one.c_str()));
      found = d.place_cache.talls.emplace(layer, std::move(all)).first;
    }
    const std::vector<double>& each = found->second;
    if (!each.empty()) tall *= each[(size_t)copy % each.size()];
  }
  own = own * math::mat4::scaling(math::double3{1.0, tall, 1.0});
  const math::mat4 above = doc_above(d, layer, now, deeper),
                   there = above *
                           math::mat4::translation(doc_position(d, layer, now));
  // Alight Motion's Parenting Helper, as bevy_alight_motion implements it
  // (MIT/Apache-2.0, src/animation/parenthelper.rs). The parent's rotation and
  // size are applied scaled by their weights, plus the rolling of a wheel.
  math::mat4 helped;
  if (const double wr = doc_literal(d, layer, "parent_rotate", now, 1),
      ws = doc_literal(d, layer, "parent_size", now, 1);
      doc_literal(d, layer, "parent", 0, 0) != 0.0 &&
      (wr != 1.0 || ws != 1.0)) {
    const math::double3 ax = above[0].xyz;
    const double turn = std::atan2(ax.y, ax.x),
                 size = std::max(1e-9, length(ax));
    helped = math::mat4::rotation(turn * (wr - 1.0), math::double3{0, 0, 1}) *
             math::mat4::scaling((1.0 + (size - 1.0) * ws) / size);
  }
  // Wheel roll: the distance travelled along the roll axis turns the layer by
  // distance divided by radius, in radians. Moving right along x turns it
  // clockwise.
  if (const std::string& roll = doc_literal_word(d, layer, "roll");
      roll == "x" || roll == "y") {
    float2 half{0.5f};
    float deep = 0.f;
    doc_half(d, layer, &half, &deep);
    const math::double3 at = (there * math::double4{0, 0, 0, 1}).xyz;
    const double r =
        std::min(half.x, half.y) * doc_literal(d, layer, "size", now, 1) +
        doc_literal(d, layer, "roll_radius", now, 0);
    if (std::fabs(r) > 1e-6)
      helped = helped * math::mat4::rotation(-(roll == "x" ? at.x : -at.y) / r,
                                             math::double3{0, 0, 1});
  }
  const math::double3 middle =
      member ? math::double3{doc_letter_middle(d, layer, copy),
                             doc_line_middle(d, layer, copy), 0.0}
             : math::double3{0.0};
  math::double3 eachShift{0.0};
  math::mat4 eachRot;
  math::double3 eachScale{1.0};
  if (doc_has_any_each_groups(d)) {
    const auto& gms = doc_each_group_members_ref(d, layer);
    if (!gms.empty()) {
      const math::double3 memberPos = (there * math::double4{0, 0, 0, 1}).xyz;
      for (const EachGroupMember& gm : gms) {
        EvalCtx gctx;
        gctx.time = now;
        gctx.index = gm.index;
        gctx.count = gm.count;
        gctx.x = memberPos.x;
        gctx.y = memberPos.y;
        gctx.z = memberPos.z;
        const int g = gm.group;
        eachShift += math::double3{doc_number(d, g, "x", gctx, 0),
                                   doc_number(d, g, "y", gctx, 0),
                                   doc_number(d, g, "z", gctx, 0)};
        eachRot =
            eachRot *
            math::mat4::rotation(
                doc_number(d, g, "rotate", gctx, 0) * (double)TAU / 360.0,
                math::double3{0, 0, 1}) *
            math::mat4::rotation(
                doc_number(d, g, "rotate_y", gctx, 0) * (double)TAU / 360.0,
                math::double3{0, 1, 0}) *
            math::mat4::rotation(
                doc_number(d, g, "rotate_x", gctx, 0) * (double)TAU / 360.0,
                math::double3{1, 0, 0});
        const double gs = doc_number(d, g, "size", gctx, 1);
        eachScale *= math::double3{
            gs * doc_number(d, g, "scale_x", gctx, 1),
            gs * doc_number(d, g, "scale_y", gctx, 1),
            gs * doc_number(d, g, "scale_z", gctx, 1)};
      }
    }
  }
  bool copiedOn = false;
  // Copies placed evenly along another shape's outline, each rotated to follow
  // the direction of the outline there
  if (member)
    if (const int on = (int)doc_literal(d, layer, "copy_on", 0, 0);
        on && on != layer && doc_number(d, on, "copy_on", 0, 0) == 0.0) {
      const auto found = d.on_stage.shown.find(on);
      const Canvas2D* b =
          found == d.on_stage.shown.end() ? nullptr : found->second.drawn;
      const tvg::PathCommand* cmds = nullptr;
      const tvg::Point* pts = nullptr;
      uint32_t cmdsCnt = 0, ptsCnt = 0;
      float bCutW = 0.f;
      if (canvas_outline_path(b, &cmds, &cmdsCnt, &pts, &ptsCnt, &bCutW)) {
        const double from = doc_literal(d, layer, "copy_on_offset", said, 0);
        DocPlaceCache::Along& kept = d.place_cache.along[layer];
        // Key by outlineRev + copy count + offset so static paths reuse
        // sk_along across frames in O(1) while any path mutation invalidates.
        uint64_t h = kFnv1aOffset;
        const auto mix = [&](uint64_t v) { fnv1a64_mix_u64(h, v); };
        const auto mix_f = [&](float v) {
          uint32_t bits = 0;
          std::memcpy(&bits, &v, sizeof(bits));
          mix(bits);
        };
        mix(b->outlineRev);
        mix((uint64_t)cmdsCnt);
        mix((uint64_t)ptsCnt);
        mix((uint64_t)(uint32_t)n);
        mix_f((float)from);
        const double hLo = (double)(h & 0xffffffffull);
        const double hHi = (double)(h >> 32);
        if (kept.of != b || kept.at != hLo || kept.key != hHi)
          kept.at = hLo, kept.key = hHi, kept.of = b,
          sk_along(cmds, cmdsCnt, pts, ptsCnt, n, (float)from, kept.each);
        if ((size_t)copy * 3 + 2 < kept.each.size()) {
          const float* e = &kept.each[(size_t)copy * 3];
          // The placement of the outline's layer on the stage, as shape_cut
          // computes it.
          const math::mat4 thereOn = doc_place(d, on, now);
          const math::double4 world =
              thereOn *
              math::double4{
                  (e[0] - 0.5 * bCutW) / b->plainHigh * b->sheetHigh,
                  (0.5 * b->plainHigh - e[1]) / b->plainHigh * b->sheetHigh,
                  0.0, 1.0};
          const math::double3 way =
              thereOn.upperLeft() *
              math::double3{std::cos(e[2]), -std::sin(e[2]), 0.0};
          const math::mat4 frame =
              there * math::mat4::translation(eachShift) * helped *
              turned("rotate", {0, 0, 1}) * turned("rotate_y", {0, 1, 0}) *
              turned("rotate_x", {1, 0, 0}) * eachRot;
          const math::mat4 back = inverse(frame);
          // The copy's position in the layer's own rotated frame, without the
          // offsets of rows and scatter.
          shift = (back * world).xyz;
          const math::double3 w = back.upperLeft() * way;
          own = math::mat4::rotation(std::atan2(w.y, w.x),
                                     math::double3{0, 0, 1}) *
                own;
          // Cancel the layer anchor and split-glyph local middle so each
          // letter/line centers directly on `world` and rotates around itself.
          const auto shSplit = d.on_stage.shown.find(layer);
          const bool isSplit = shSplit != d.on_stage.shown.end() &&
                               shSplit->second.drawn &&
                               !shSplit->second.drawn->letters.empty();
          if (isSplit)
            own = own * math::mat4::translation(anchor - middle);
          copiedOn = true;
        }
      }
    }
  // The letters of a split text rotate and scale about their own middle, not
  // the middle of the whole line; the lines of one split into lines about
  // their own middle, not the middle of the whole text.
  if (member && !copiedOn && (middle.x != 0.0 || middle.y != 0.0))
    own = math::mat4::translation(middle) * own *
          math::mat4::translation(-middle);
  math::mat4 place =
      there * math::mat4::translation(eachShift) * helped *
      turned("rotate", {0, 0, 1}) * turned("rotate_y", {0, 1, 0}) *
      turned("rotate_x", {1, 0, 0}) * eachRot *
      math::mat4::translation(shift) *
      math::mat4::scaling(doc_literal(d, layer, "size", now, 1)) *
      math::mat4::scaling(
          math::double3{doc_literal(d, layer, "scale_x", now, 1) * eachScale.x,
                        doc_literal(d, layer, "scale_y", now, 1) * eachScale.y,
                        doc_scale_z(d, layer, now) * eachScale.z}) *
      own * math::mat4::translation(-anchor);
  // Space set by the user: 2D sticks to the camera; 2.5D stays in the world and
  // is smaller when far, but keeps the angle it was given on the screen; 3D,
  // and a solid, is filmed as it is.
  const auto shown = d.on_stage.shown.find(layer);
  const bool is2d = shown != d.on_stage.shown.end()
                        ? shown->second.space == 2
                        : doc_literal_word(d, layer, "space") == "2d";
  if (is2d) {
    // 2D layers pin their translation Z to the screen plane (z = 0) so Z
    // offsets never change scale or clip, while keeping X/Y rotation intact so
    // spinning 3D frames and badges can live as strict timeline overlays.
    math::mat4 flat = place;
    flat[3].z = 0.0;
    return deeper ? flat : d.camera.rig * flat;
  }
  if (deeper || shown == d.on_stage.shown.end() || shown->second.space == 3)
    return place;
  const math::double3 at = (place * math::double4{anchor, 1.0}).xyz;
  return math::mat4::translation(at) * d.camera.facing *
         math::mat4::translation(-at) * place;
}

void doc_unshape(Stage& s,
                 const std::function<bool(const Stage::Renderable&)>& which) {
  auto& faces = s.engine->getRenderableManager();
  for (size_t i = s.renderables.size(); i-- > 0;) {
    if (!s.renderables[i].matte || !which(s.renderables[i])) continue;
    const utils::Entity e = s.renderables[i].thing;
    MaterialInstance* look =
        faces.getMaterialInstanceAt(faces.getInstance(e), 0);
    for (Stage::Matte& mt : s.mattes)
      if (mt.scene) mt.scene->remove(e);
    s.engine->destroy(e);
    s.engine->destroy(look);
    s.renderables.erase(s.renderables.begin() + (long)i);
  }
}

std::vector<float> doc_sound_now(Doc& d, int layer, const std::string& file,
                                 const std::string& name, bool fft, int wide) {
  // Called while a frame is being drawn.
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  const double now = d.stage->now;
  // The special name "aviutl.audiobuffer" selects the mix of all video layers
  // heard now, like AviUtl2's "audiobuffer", which is the mix of every item.
  // Each layer is read at its own time, as below. Waveforms are added.
  // bands take the maximum.
  const auto mixAll = [&]() {
    std::vector<float> all;
    for (const int t : doc_laid(d)) {
      if (!core::is_audio_kind(doc_word(d, t, "kind"))) continue;
      double sampleAt = 0.0, vol = 0.0;
      if (!doc_audio_sample_time(d, t, now, &sampleAt, &vol) || vol <= 0.0)
        continue;
      const std::string heard = doc_word(d, t, "file");
      const SoundRead* read = heard.empty() ? nullptr : sound_of(heard);
      if (!read) continue;
      const std::vector<float> one = sound_at(read, fft, wide, sampleAt);
      if (all.empty())
        all = one;
      else
        for (size_t i = 0; i < all.size() && i < one.size(); ++i)
          all[i] = fft ? std::max(all[i], one[i])
                       : std::clamp(all[i] + one[i] - 0.5f, 0.f, 1.f);
    }
    return all;
  };
  if (name == "aviutl.audiobuffer") return mixAll();
  const int t = (int)doc_number(
      d, layer, doc_screen_parameter(file, name).c_str(), now, 0);
  if (t <= 0 || !doc_knows(d, t, nullptr, nullptr, nullptr, false)) {
    // Unassigned audio inputs (AudioLink, ISF audio/audioFFT) fall back to the
    // stage's master audio mix so audio-reactive effects work out of the box.
    return mixAll();
  }
  const std::string heard = doc_word(d, t, "file");
  if (heard.empty()) return {};
  const SoundRead* read = sound_of(heard);
  if (!read) return {};
  double sampleAt = 0.0, vol = 0.0;
  if (!doc_audio_sample_time(d, t, now, &sampleAt, &vol) || vol <= 0.0)
    return sound_at(read, fft, wide, -1.0);
  return sound_at(read, fft, wide, sampleAt);
}

// -- place_joins: the lines that join copies of a layer to each other or to
// the copies of another layer. --

std::vector<math::mat4> doc_joins(Doc& d, int layer, double now) {
  const int one = (int)doc_number(d, layer, "connect", 0, 0),
            two = (int)doc_number(d, layer, "connect_to", 0, 0);
  if (!one || one == layer || !d.on_stage.shown.count(one) ||
      (two && (two == layer || !d.on_stage.shown.count(two))))
    return {};
  // Returns the position of the middle of each copy of `other`, before the
  // space is applied.
  const auto where = [&](int other) {
    std::vector<math::double3> at((size_t)doc_members(d, other));
    for (size_t i = 0; i < at.size(); ++i)
      at[i] = (doc_place(d, other, now, 1, (int)i, true) *
               math::double4{0.0, 0.0, 0.0, 1.0})
                  .xyz;
    return at;
  };
  const std::vector<math::double3> a = where(one), b = two ? where(two) : a;
  const double reach = doc_number(d, layer, "connect_reach", now, 0);
  std::vector<std::pair<size_t, size_t>> pairs;
  const size_t most = (size_t)doc_members(d, layer);
  if (two)
    for (size_t i = 0; i < std::min(a.size(), b.size()); ++i)
      pairs.push_back({i, i});
  else if (reach <= 0.0)
    for (size_t i = 0; i + 1 < a.size(); ++i) pairs.push_back({i, i + 1});
  else
    for (size_t i = 0; i < a.size() && pairs.size() < most; ++i)
      for (size_t j = i + 1; j < a.size() && pairs.size() < most; ++j)
        if (length(a[i] - a[j]) < reach) pairs.push_back({i, j});
  float2 half{0.5f};
  float deep = 0.f;
  doc_half(d, layer, &half, &deep);
  const auto shown = d.on_stage.shown.find(layer);
  const int space = shown == d.on_stage.shown.end() ? 3 : shown->second.space;
  std::vector<math::mat4> lines;
  for (size_t k = 0; k < pairs.size() && k < most; ++k) {
    const math::double3 from = a[pairs[k].first], to = b[pairs[k].second],
                        mid = (from + to) * 0.5, way = to - from;
    // The width factor never drops below about a third, because thinner lines
    // break up on the screen.
    const double far = length(way),
                 fine = reach > 0.0 && !two ? 0.35 + 0.65 * (1.0 - far / reach)
                                            : 1.0;
    // The line's axes: along the direction between the two copies, however deep
    // it goes; across it, as level as possible and facing the viewer.
    const math::double3 along = far > 1e-9 ? way / far : math::double3{1, 0, 0},
                        flat = cross(along, math::double3{0, 0, 1});
    const math::double3 across = length(flat) > 1e-6 ? normalize(flat)
                                                     : math::double3{0, 1, 0},
                        up = cross(along, across);
    const double wide = doc_number(d, layer, "size", now, 1) * fine;
    math::mat4 line;
    line[0] = math::double4{along * (far / std::max(1e-6, 2.0 * half.x)), 0.0};
    line[1] = math::double4{-across * wide, 0.0};
    line[2] = math::double4{up, 0.0};
    line[3] = math::double4{mid, 1.0};
    lines.push_back(space == 2 ? d.camera.rig * line : line);
  }
  return lines;
}

}  // namespace motolii
