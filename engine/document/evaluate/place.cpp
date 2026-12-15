#include "document/evaluate/place.h"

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
#include "motion/easing_curves.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

namespace math = filament::math;
using filament::math::float2;

math::double3 doc_motion_path_offset(Doc& d, int layer, double at) {
  const std::string spec = doc_literal_word(d, layer, "motion_path");
  if (spec.empty()) return math::double3{0.0};
  std::vector<double> ts;
  static const char* kPosAxes[3] = {"x", "y", "z"};
  for (const char* ax : kPosAxes) {
    const DocKeys& k = doc_keys_of(d, layer, ax);
    if (k.at.size() > 1) ts.insert(ts.end(), k.at.begin(), k.at.end());
  }
  if (ts.size() < 2) return math::double3{0.0};
  std::sort(ts.begin(), ts.end());
  std::vector<double> uniq;
  for (double t : ts)
    if (uniq.empty() || t - uniq.back() > 1e-4) uniq.push_back(t);
  if (uniq.size() < 2) return math::double3{0.0};
  double localAt = doc_element_now(d, layer, at);
  const double firstT = uniq.front(), lastT = uniq.back();
  if (localAt > lastT && lastT > firstT) {
    std::string loop;
    for (const char* ax : kPosAxes)
      if (const DocKeys& k = doc_keys_of(d, layer, ax); !k.loop.empty()) {
        loop = k.loop;
        break;
      }
    const double span = lastT - firstT;
    if (loop == "cycle" || loop == "offset") {
      localAt = firstT + std::fmod(localAt - firstT, span);
    } else if (loop == "pingpong") {
      const double m = std::fmod(localAt - firstT, 2.0 * span);
      localAt = m <= span ? firstT + m : lastT - (m - span);
    }
  }
  if (localAt <= firstT || localAt >= lastT) return math::double3{0.0};
  int seg = 0;
  while (seg + 2 < (int)uniq.size() && localAt > uniq[(size_t)seg + 1]) ++seg;
  const double t0 = uniq[(size_t)seg], t1 = uniq[(size_t)seg + 1];
  if (t1 - t0 <= 1e-9) return math::double3{0.0};
  math::double3 d0{0.0}, d1{0.0};
  bool found = false;
  for (size_t pos = 0; pos < spec.size();) {
    size_t semi = spec.find(';', pos);
    if (semi == std::string::npos) semi = spec.size();
    const std::string entry = spec.substr(pos, semi - pos);
    pos = semi + 1;
    int idx = -1;
    double v[6] = {};
    if (std::sscanf(entry.c_str(), "%d:%lf,%lf,%lf,%lf,%lf,%lf", &idx, &v[0],
                    &v[1], &v[2], &v[3], &v[4], &v[5]) == 7 &&
        idx == seg &&
        std::isfinite(v[0]) && std::isfinite(v[1]) && std::isfinite(v[2]) &&
        std::isfinite(v[3]) && std::isfinite(v[4]) && std::isfinite(v[5])) {
      d0 = {v[0], v[1], v[2]}, d1 = {v[3], v[4], v[5]};
      found = true;
      break;
    }
  }
  if (!found || (d0.x == 0 && d0.y == 0 && d0.z == 0 && d1.x == 0 && d1.y == 0 &&
                 d1.z == 0))
    return math::double3{0.0};
  const double u = (localAt - t0) / (t1 - t0);
  double s = u;
  bool pickedRef = false, pickedMoving = false, pickedHold = false;
  for (const char* ax : kPosAxes) {
    const DocKeys& k = doc_keys_of(d, layer, ax);
    if (k.at.size() < 2) continue;
    for (size_t i = 0; i + 1 < k.at.size(); ++i) {
      if (std::fabs(k.at[i] - t0) < 1e-3 && std::fabs(k.at[i + 1] - t1) < 1e-3) {
        const bool moves = std::fabs(k.value[i + 1] - k.value[i]) > 1e-9;
        if (!pickedRef || (moves && !pickedMoving)) {
          pickedHold = k.interp[i].kind == Interp::Hold && k.own[i].empty();
          s = pickedHold
                  ? 0.0
                  : (k.own[i].empty()
                         ? interp_ease(k.interp[i], u)
                         : doc_went_by(d, k.own[i], u, localAt - t0, t1 - t0,
                                       0.0, 1.0));
          pickedRef = true;
          if (moves) {
            pickedMoving = true;
            break;
          }
        }
      }
    }
    if (pickedMoving) break;
  }
  if (pickedHold) return math::double3{0.0};
  const double om = 1.0 - s;
  return d0 * (3.0 * om * om * s) + d1 * (3.0 * om * s * s);
}

math::double3 doc_position(Doc& d, int layer, double at) {
  math::double3 p{doc_literal(d, layer, "x", at, 0),
                  doc_literal(d, layer, "y", at, 0),
                  doc_literal(d, layer, "z", at, 0)};
  const math::double3 mp = doc_motion_path_offset(d, layer, at);
  const auto* tr = d.held.tried_for(layer);
  const auto axisSuppressed = [&](const char* ax) {
    return tr && tr->count(ax) &&
           (d.keying.on || doc_keys_of(d, layer, ax).at.size() > 1);
  };
  if (!axisSuppressed("x")) p.x += mp.x;
  if (!axisSuppressed("y")) p.y += mp.y;
  if (!axisSuppressed("z")) p.z += mp.z;
  return p;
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
// Avoid singular matrix when non-solid scale_z is 0.
double doc_scale_z(Doc& d, int layer, double now) {
  const double z = doc_literal(d, layer, "scale_z", now, 1);
  return z == 0 && doc_word(d, layer, "kind") != "solid" ? 1e-3 : z;
}
thread_local std::set<int> doc_laying;

struct LayingGuard {
  std::set<int>& set;
  int layer;
  LayingGuard(std::set<int>& s, int l) : set(s), layer(l) { set.insert(layer); }
  ~LayingGuard() { set.erase(layer); }
};
// by: 0 = none, 1 = MIDI note, 2 = script.
struct DocLaid {
  ScriptCopy c;
  int by = 0;
};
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
std::vector<AbsentEffect> doc_placing_absent(Doc& d, int layer, double said) {
  if (!d.place_cache.evaluating) return doc_absent_on(d, layer, said);
  DocPlaceCache::Placing& kept = d.place_cache.placing[layer];
  if (kept.absentAt != said)
    kept.absentAt = said, kept.absent = doc_absent_on(d, layer, said);
  return kept.absent;
}
const std::vector<ScriptCopy>& doc_scripted_copies(
    Doc& d, int layer, const std::vector<DocOwnedScript>& scs, int n,
    double said) {
  DocPlaceCache::Scripted& kept = d.place_cache.scripted[layer];
  const double gone = doc_literal(d, layer, "begin", 0, 0),
               begins = doc_literal(d, layer, "start", 0, 0) - gone,
               clock = doc_own_time(d, layer, said, said - begins);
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

DocLaid doc_laid(Doc& d, int layer, int copy, int n, double said) {
  DocLaid out;
  if (const std::string& notes = doc_literal_word(d, layer, "script");
      notes.size() >= 4 && notes.compare(notes.size() - 4, 4, ".mid") == 0) {
    DocPlaceCache::Scripted& kept = d.place_cache.scripted[layer];
    const double speed = doc_number(d, layer, "speed", said, 1);
    if (kept.at != said || kept.speed != speed || (int)kept.copies.size() != n) {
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
    // Prevent re-entrancy if an expression queries its own layer's copies.
    if (doc_laying.count(layer)) return out;
    const std::vector<ScriptCopy>& copies =
        doc_scripted_copies(d, layer, scs, n, said);
    const ScriptCopy c = copy >= 0 && (size_t)copy < copies.size()
                             ? copies[(size_t)copy]
                             : ScriptCopy{};
    out.c = c, out.by = 2;
    if (out.c.mass >= 0) doc_body_over(d, layer, copy, said, out.c);
  }
  return out;
}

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

namespace {
math::mat4 doc_place_impl(Doc& d, int layer, double now, int deeper, int copy,
                          bool member, bool restOnly) {
  doc_register_eval_host();
  // Keep isolated group at identity in viewport (never during export).
  if (d.isolated_group > 0 && !d.video_export.writing &&
      layer == d.isolated_group)
    return math::mat4{};
  // Match doc_view_camera_of frame so camera children stay attached.
  if (doc_literal_word(d, layer, "kind") == "camera") {
    const DocViewCamera v = doc_view_camera_of(d, layer, now);
    return math::mat4::translation(v.look) * v.round;
  }
  const double said = now;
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
  if (member && !restOnly) now -= doc_delay(d, layer, copy);
  const auto turned = [&](const char* name, math::double3 about) {
    return math::mat4::rotation(
        doc_literal(d, layer, name, now, 0) * (double)TAU / 360.0, about);
  };
  float2 half{0.5f};
  float deep = 0.f;
  doc_anchor_half(d, layer, &half, &deep);
  const math::double3 anchor = doc_anchor(d, layer, now, half, deep);
  const bool groupDrivesChildren =
      doc_literal_word(d, layer, "shape") == "null" &&
      !doc_group_children(d, layer).empty();
  const int n = member ? doc_members(d, layer) : 1;
  const DocLaid laid = (member && !restOnly && !groupDrivesChildren)
                           ? doc_laid(d, layer, copy, n, said)
                           : DocLaid{};
  math::double3 shift{0.0};
  math::mat4 own;
  if (!restOnly)
    if (ScriptCopy grpCopy; doc_group_array_copy(d, layer, said, &grpCopy)) {
      shift += math::double3{grpCopy.x, grpCopy.y, grpCopy.z};
      own = own * script_copy_matrix(grpCopy);
    }
  if (member) {
    // Apply scripted offset before falloff reads copy position.
    shift += math::double3{laid.c.x, laid.c.y, laid.c.z};
  }
  // Guard against self-recursion when spatial field signals read position.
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
  if (!restOnly)
    if (const std::vector<AbsentEffect> moving =
            doc_placing_absent(d, layer, said);
        !moving.empty()) {
    const double begins = doc_literal(d, layer, "start", 0, 0);
    const AbsentMoved m =
        absent_motion(moving, layer, 1000.0 * begins,
                      1000.0 * doc_layer_ends(d, layer), 1000.0 * said);
    const double pixel = doc_stage_pixel(d, layer, said);
    // AbsentEffect uses Y-down and clockwise rotation.
    shift += math::double3{m.x * pixel, -m.y * pixel, m.z * pixel};
    own = own *
          math::mat4::rotation(-m.rotate * (double)TAU / 360.0,
                               math::double3{0, 0, 1}) *
          math::mat4::scaling(math::double3{m.scale_x, m.scale_y, 1.0});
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
  double tall = doc_literal(d, layer, "tall", now, 1);
  if (member) {
    auto found = d.place_cache.talls.find(layer);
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
                             doc_line_middle(d, layer, copy, now), 0.0}
             : math::double3{0.0};
  math::double3 eachShift{0.0};
  math::mat4 eachRot;
  math::double3 eachScale{1.0};
  if (!restOnly && doc_has_any_each_groups(d)) {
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
  if (member) {
    const std::string textPath = doc_literal_word(d, layer, "text_path");
    const bool hasTextPath = !textPath.empty() && textPath != "none";
    const auto shSelf = d.on_stage.shown.find(layer);
    const Canvas2D* selfDrawn =
        shSelf == d.on_stage.shown.end() ? nullptr : shSelf->second.drawn;
    const bool isSplit = selfDrawn && !selfDrawn->letters.empty();
    const bool isVert = isSplit && selfDrawn->lettersDown &&
                        doc_literal_word(d, layer, "split") != "lines";
    const double u_i =
        isSplit && (size_t)copy < selfDrawn->letters.size()
            ? 0.5 * ((double)selfDrawn->letters[(size_t)copy].x +
                     (double)selfDrawn->letters[(size_t)copy].y)
            : (n > 1 ? (double)copy / (double)(n - 1) : 0.5);
    if (hasTextPath &&
        (textPath == "arc" || textPath == "circle" || textPath == "wave")) {
      const double span = 2.0 * (isVert ? (double)half.y : (double)half.x);
      const double s_i = (u_i - 0.5) * span;
      const double offset = doc_literal(d, layer, "copy_on_offset", said, 0.0);
      const double bend = doc_literal(d, layer, "text_path_bend", now, 0.0);
      double px = s_i + offset * span, py = 0.0, theta = 0.0;
      if (textPath == "arc") {
        const double phi = bend * M_PI;
        if (std::fabs(phi) >= 1e-4) {
          const double r = span / phi;
          const double a = (s_i + offset * span) / r;
          px = r * std::sin(a);
          py = r * (std::cos(a) - 1.0);
          theta = -a;
        }
      } else if (textPath == "circle") {
        const double r = std::max(1e-4, span / (2.0 * M_PI)) * std::exp(-bend);
        const double a = 2.0 * M_PI * ((u_i - 0.5) + offset);
        px = r * std::sin(a);
        py = r * (std::cos(a) - 1.0);
        theta = -a;
      } else if (textPath == "wave" && std::fabs(bend) >= 1e-5) {
        DocPlaceCache::Along& kept = d.place_cache.along[layer];
        uint64_t wh = kFnv1aOffset;
        const auto mixf = [&](float v) {
          uint32_t bits = 0;
          std::memcpy(&bits, &v, sizeof(bits));
          fnv1a64_mix_u64(wh, bits);
        };
        fnv1a64_mix_u64(wh, 0x57415645ull);  // "WAVE"
        fnv1a64_mix_u64(wh, (uint64_t)(uint32_t)n);
        mixf((float)span), mixf((float)bend), mixf((float)offset);
        if (isSplit)
          for (const float2& lt : selfDrawn->letters) mixf(lt.x), mixf(lt.y);
        const double hLo = (double)(wh & 0xffffffffull);
        const double hHi = (double)(wh >> 32);
        if (kept.of != nullptr || kept.at != hLo || kept.key != hHi) {
          kept.of = nullptr, kept.at = hLo, kept.key = hHi;
          const double amp = bend * 0.25 * span;
          constexpr int kSeg = 32;
          std::vector<tvg::PathCommand> wc;
          std::vector<tvg::Point> wp;
          wc.reserve(kSeg + 1), wp.reserve(kSeg + 1);
          for (int k = 0; k <= kSeg; ++k) {
            const double f = (double)k / (double)kSeg;
            wc.push_back(k == 0 ? tvg::PathCommand::MoveTo
                                : tvg::PathCommand::LineTo);
            wp.push_back({(float)((f - 0.5) * span),
                          (float)(-amp * std::sin(2.0 * M_PI * f))});
          }
          float totalW = 0.f;
          std::vector<float> dummy;
          sk_along_at(wc.data(), (uint32_t)wc.size(), wp.data(),
                      (uint32_t)wp.size(), nullptr, 1, 0.f, dummy, &totalW);
          std::vector<float> dists((size_t)n, 0.f);
          for (int k = 0; k < n; ++k) {
            const double uk =
                isSplit && (size_t)k < selfDrawn->letters.size()
                    ? 0.5 * ((double)selfDrawn->letters[(size_t)k].x +
                             (double)selfDrawn->letters[(size_t)k].y)
                    : (n > 1 ? (double)k / (double)(n - 1) : 0.5);
            dists[(size_t)k] =
                0.5f * totalW + (float)((uk - 0.5 + offset) * span);
          }
          sk_along_at(wc.data(), (uint32_t)wc.size(), wp.data(),
                      (uint32_t)wp.size(), dists.data(), n, 0.f, kept.each);
        }
        if ((size_t)copy * 3 + 2 < kept.each.size()) {
          const float* e = &kept.each[(size_t)copy * 3];
          px = e[0], py = -e[1], theta = -e[2];
        }
      }
      const math::double3 eachLocal = shift;
      shift = math::double3{0.0};
      own = math::mat4::translation(math::double3{px, py, 0.0}) *
            math::mat4::rotation(theta + (isVert ? M_PI * 0.5 : 0.0),
                                 math::double3{0, 0, 1}) *
            math::mat4::translation(eachLocal) * own *
            math::mat4::translation(anchor - middle);
      copiedOn = true;
    } else if (const int on = (int)doc_literal(d, layer, "copy_on", 0, 0);
               (on && on != layer && doc_number(d, on, "copy_on", 0, 0) == 0.0) ||
               (hasTextPath && textPath[0] == 'M')) {
      std::vector<tvg::PathCommand> svgCmds;
      std::vector<tvg::Point> svgPts;
      const Canvas2D* b = nullptr;
      const tvg::PathCommand* cmds = nullptr;
      const tvg::Point* pts = nullptr;
      uint32_t cmdsCnt = 0, ptsCnt = 0;
      float bCutW = 0.f;
      bool havePath = false;
      if (hasTextPath && textPath[0] == 'M') {
        if (sk_svg(textPath.c_str(), svgCmds, svgPts) && !svgCmds.empty()) {
          cmds = svgCmds.data(), cmdsCnt = (uint32_t)svgCmds.size();
          pts = svgPts.data(), ptsCnt = (uint32_t)svgPts.size();
          havePath = true;
        }
      } else {
        const auto found = d.on_stage.shown.find(on);
        b = found == d.on_stage.shown.end() ? nullptr : found->second.drawn;
        havePath =
            canvas_outline_path(b, &cmds, &cmdsCnt, &pts, &ptsCnt, &bCutW);
      }
      if (havePath) {
        const double from = doc_literal(d, layer, "copy_on_offset", said, 0);
        const bool typoSpacing =
            hasTextPath && isSplit && (textPath == "layer" || textPath[0] == 'M');
        const bool fitMode =
            typoSpacing && doc_literal_word(d, layer, "text_path_fit") == "fit";
        DocPlaceCache::Along& kept = d.place_cache.along[layer];
        uint64_t h = kFnv1aOffset;
        const auto mix = [&](uint64_t v) { fnv1a64_mix_u64(h, v); };
        const auto mix_f = [&](float v) {
          uint32_t bits = 0;
          std::memcpy(&bits, &v, sizeof(bits));
          mix(bits);
        };
        mix(b ? b->outlineRev : 0ull);
        if (!b)
          for (unsigned char ch : textPath) mix((uint64_t)ch);
        mix((uint64_t)cmdsCnt);
        mix((uint64_t)ptsCnt);
        mix((uint64_t)(uint32_t)n);
        mix(fitMode ? 2ull : (typoSpacing ? 1ull : 0ull));
        mix_f((float)from);
        const double align = typoSpacing ? doc_literal(d, layer, "align", now, 0.5) : 0.0;
        const double layerSz = doc_literal(d, layer, "size", now, 1);
        const double layerSx = doc_literal(d, layer, "scale_x", now, 1);
        const double layerSy = doc_literal(d, layer, "scale_y", now, 1);
        if (typoSpacing) {
          mix_f((float)align), mix_f((float)layerSz), mix_f((float)layerSx),
              mix_f((float)layerSy);
        }
        const double hLo = (double)(h & 0xffffffffull);
        const double hHi = (double)(h >> 32);
        if (kept.of != b || kept.at != hLo || kept.key != hHi) {
          kept.at = hLo, kept.key = hHi, kept.of = b;
          if (typoSpacing) {
            float pathLen = 0.f;
            std::vector<float> tmp;
            sk_along_at(cmds, cmdsCnt, pts, ptsCnt, nullptr, 1, 0.f, tmp,
                        &pathLen);
            const double worldSpan =
                2.0 * (isVert ? (double)half.y * layerSz * std::fabs(layerSy)
                              : (double)half.x * layerSz * std::fabs(layerSx));
            const double scaleToPath =
                b ? (double)b->plainHigh / std::max(1e-6, (double)b->sheetHigh)
                  : 1.0;
            const double spanPath = worldSpan * scaleToPath;
            std::vector<float> dists((size_t)n, 0.f);
            for (int k = 0; k < n; ++k) {
              const double uk =
                  (size_t)k < selfDrawn->letters.size()
                      ? 0.5 * ((double)selfDrawn->letters[(size_t)k].x +
                               (double)selfDrawn->letters[(size_t)k].y)
                      : (n > 1 ? (double)k / (double)(n - 1) : 0.5);
              dists[(size_t)k] =
                  fitMode
                      ? (float)((from + uk) * (double)pathLen)
                      : (float)(from * (double)pathLen +
                                align * ((double)pathLen - spanPath) +
                                uk * spanPath);
            }
            sk_along_at(cmds, cmdsCnt, pts, ptsCnt, dists.data(), n, 0.f,
                        kept.each);
          } else {
            sk_along(cmds, cmdsCnt, pts, ptsCnt, n, (float)from, kept.each);
          }
        }
        if ((size_t)copy * 3 + 2 < kept.each.size()) {
          const float* e = &kept.each[(size_t)copy * 3];
          const math::mat4 thereOn = b ? doc_place(d, on, now) : there;
          const math::double4 localOn =
              b ? math::double4{
                      (e[0] - 0.5 * bCutW) / b->plainHigh * b->sheetHigh,
                      (0.5 * b->plainHigh - e[1]) / b->plainHigh * b->sheetHigh,
                      0.0, 1.0}
                : math::double4{e[0], -e[1], 0.0, 1.0};
          const math::double4 world = thereOn * localOn;
          const math::double3 way =
              thereOn.upperLeft() *
              math::double3{std::cos(e[2]), -std::sin(e[2]), 0.0};
          const math::mat4 frame =
              there * math::mat4::translation(eachShift) * helped *
              turned("rotate", {0, 0, 1}) * turned("rotate_y", {0, 1, 0}) *
              turned("rotate_x", {1, 0, 0}) * eachRot;
          const math::mat4 back = inverse(frame);
          const math::double3 eachLocal = shift;
          shift = (back * world).xyz;
          const math::double3 w = back.upperLeft() * way;
          own = math::mat4::rotation(
                    std::atan2(w.y, w.x) + (isVert ? M_PI * 0.5 : 0.0),
                    math::double3{0, 0, 1}) *
                math::mat4::translation(eachLocal) * own;
          if (isSplit) own = own * math::mat4::translation(anchor - middle);
          copiedOn = true;
        }
      }
    }
  }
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
  const auto shown = d.on_stage.shown.find(layer);
  const bool is2d = shown != d.on_stage.shown.end()
                        ? shown->second.space == 2
                        : doc_literal_word(d, layer, "space") == "2d";
  if (is2d) {
    // Pin 2D Z translation to 0 while keeping X/Y rotation for tilted overlays.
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
}  // namespace

math::mat4 doc_place(Doc& d, int layer, double now, int deeper, int copy,
                     bool member) {
  return doc_place_impl(d, layer, now, deeper, copy, member, false);
}

math::mat4 doc_place_rest(Doc& d, int layer, double now, int copy) {
  return doc_place_impl(d, layer, now, 0, copy, true, true);
}

std::vector<float> doc_sound_now(Doc& d, int layer, const std::string& file,
                                 const std::string& name, bool fft, int wide) {
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  const double now = d.stage->now;
  const auto mixAll = [&]() {
    std::vector<float> all;
    for (const int t : doc_laid(d)) {
      if (!core::is_audio_kind(doc_word(d, t, "kind"))) continue;
      double sampleAt = 0.0, vol = 0.0;
      if (!doc_audio_sample_time(d, t, now, &sampleAt, &vol) || vol <= 0.0)
        continue;
      const std::string heard = doc_resolve_file(d, doc_word(d, t, "file"));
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
    return mixAll();
  }
  const std::string heard = doc_resolve_file(d, doc_word(d, t, "file"));
  if (heard.empty()) return {};
  const SoundRead* read = sound_of(heard);
  if (!read) return {};
  double sampleAt = 0.0, vol = 0.0;
  if (!doc_audio_sample_time(d, t, now, &sampleAt, &vol) || vol <= 0.0)
    return sound_at(read, fft, wide, -1.0);
  return sound_at(read, fft, wide, sampleAt);
}

std::vector<math::mat4> doc_joins(Doc& d, int layer, double now) {
  const int one = (int)doc_number(d, layer, "connect", 0, 0),
            two = (int)doc_number(d, layer, "connect_to", 0, 0);
  if (!one || one == layer || !d.on_stage.shown.count(one) ||
      (two && (two == layer || !d.on_stage.shown.count(two))))
    return {};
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
    // Floor line width at 35% so thin lines don't break up.
    const double far = length(way),
                 fine = reach > 0.0 && !two ? 0.35 + 0.65 * (1.0 - far / reach)
                                            : 1.0;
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
