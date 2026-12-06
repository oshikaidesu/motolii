#include "document/evaluate/world.h"

#include <math/vec2.h>
#include <math/vec3.h>
#include <sqlite3.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <functional>
#include <iterator>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/evaluate/kept_frames.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/scripts/script_reads.h"
#include "document/scripts/scripts.h"

namespace motolii {

namespace math = filament::math;
using filament::math::float2;

namespace {

void hash_double(uint64_t& h, double v) {
  uint64_t bits = 0x7ff8000000000000ull;
  if (!std::isnan(v)) {
    const double c = v == 0.0 ? 0.0 : v;
    std::memcpy(&bits, &c, sizeof bits);
  }
  h = fnv1a64(&bits, sizeof bits, h);
}

std::string hex_hash(uint64_t h) {
  char buf[17];
  std::snprintf(buf, sizeof buf, "%016llx", (unsigned long long)h);
  return std::string(buf, 16);
}

// Collects the script parameters of relation `by` at time `at` into typed maps
// (no JS source formatting or unescaped string interpolation).
void doc_relate_param_maps(Doc& d, int by, const DocScript& sc, double at,
                           std::map<std::string, double>& nums,
                           std::map<std::string, std::string>& words,
                           uint64_t& h) {
  nums.clear(), words.clear();
  for (size_t i = 0; i < sc.parameters.size(); ++i) {
    const std::string& name = sc.parameters[i].name;
    h = fnv1a64(name, h);
    h = fnv1a64_mix(h, 0xff);
    if (sc.parameters[i].kind != "select") {
      const double v =
          doc_number(d, by, sc.names[i].c_str(), at, sc.parameters[i].usual);
      nums[name] = v;
      hash_double(h, v);
      continue;
    }
    const std::string w = doc_word(d, by, sc.names[i].c_str());
    const std::string val =
        w.empty()
            ? sc.parameters[i].words.substr(0, sc.parameters[i].words.find(' '))
            : w;
    words[name] = val;
    h = fnv1a64(val, h);
    h = fnv1a64_mix(h, 0xfe);
  }
}

}  // namespace

const std::vector<double>& doc_related_all(Doc& d, int by, double t) {
  DocSolver::RelatedKept& k = d.solver.relatedKept[by];
  // A relation asked for while it is being worked out, because its script read
  // a layer that one of its own layers leads to, gives nothing: those layers
  // show what is under it.
  thread_local std::set<int> working;
  if (working.count(by)) return k.values;
  struct Working {
    int by;
    explicit Working(int by) : by(by) { working.insert(by); }
    ~Working() { working.erase(by); }
  } work(by);
  DocKeptTells tells{d, k};
  if (doc_kept_stands(d, k, t)) return k.values;
  k.values.clear();
  DocScript* sc = doc_script_of(d, doc_word(d, by, "script"));
  if (!sc || !sc->run || !sc->run->ok()) return k.values;
  if (k.solves < 0) k.solves = sc->run->relate_arity() > 3;
  const DocRelation& rel = doc_relation_of(d, by);
  constexpr size_t many = std::size(doc_relate_names);
  // What the script reads of other layers: layerValue() and the rest.
  doc_script_reads(d, *sc->run);

  struct FrameInput {
    std::vector<std::array<double, 14>> rows;
    double at = 0.0;
    std::map<std::string, double> nums;
    std::map<std::string, std::string> words;
    size_t frame = 0;
    bool awake = true;
  } input;

  const auto tell = [&](double at, size_t frame) {
    input.rows.clear();
    input.at = at;
    input.frame = frame;
    uint64_t h = kFnv1aOffset;
    for (size_t i = 0; i < rel.members.size(); ++i) {
      const int layer = rel.members[i];
      if (!layer) continue;
      const int was = rel.under.empty() ? 0 : rel.under[i];
      std::array<double, 14> row{};
      double size = 1;
      math::double3 place{0.0};
      for (size_t j = 0; j < many; ++j) {
        const char* name = doc_relate_names[j];
        const double own = doc_number(
                         d, layer, name, at,
                         !strcmp(name, "size") || !strcmp(name, "opacity") ? 1
                                                                           : 0),
                     is = was ? doc_related(d, was, layer, name, at, own) : own;
        if (!strcmp(name, "size")) size = is;
        if (name[0] >= 'x' && !name[1]) place[name[0] - 'x'] = is;
        row[j] = is;
      }
      float2 half{0.f};
      doc_half(d, layer, &half);
      row[8] = 2.0 * half.x * size;
      row[9] = 2.0 * half.y * size;
      row[10] = (double)layer;
      row[11] = doc_falloff_at(d, by, place, at);
      for (size_t axis = 0; axis < 2; ++axis)
        row[12 + axis] =
            rel.from.empty() ? std::nan("") : rel.from[2 * i + axis];
      for (double v : row) hash_double(h, v);
      input.rows.push_back(row);
    }
    hash_double(h, at);
    doc_relate_param_maps(d, by, *sc, at, input.nums, input.words, h);
    h = fnv1a64(&by, sizeof by, h);
    h = fnv1a64(&frame, sizeof frame, h);
    input.awake = !k.solves || doc_number(d, by, "strength", at, 1) > 0;
    h = fnv1a64_mix(h, (uint8_t)input.awake);
    return hex_hash(h);
  };

  // Builds the input as `tell` does. On the first frame it also records which
  // layers are read.
  const auto told = [&](double at, size_t frame) {
    std::set<int>* const outer = d.solver.reading;
    if (!frame) k.reads.clear(), d.solver.reading = &k.reads;
    const std::string key = tell(at, frame);
    d.solver.reading = outer;
    return key;
  };
  const auto eval_input = [&] {
    return sc->run->call_relates(input.rows, input.at, input.nums, input.words,
                                 by, input.frame, input.awake);
  };
  if (k.solves &&
      !doc_kept_walk(
          d, k, t, [&](size_t f) { return told((double)f / 60.0, f); },
          [&](const std::string&, size_t) { return eval_input(); }))
    return k.values;
  std::vector<double> said;
  if (k.solves) {
    said = k.frames[std::min((size_t)std::max(0.0, std::round(t * 60.0)),
                             k.frames.size() - 1)];
  } else {
    told(t, 0);
    said = eval_input();
  }
  if (said.size() !=
      many * (rel.members.size() -
              (size_t)std::count(rel.members.begin(), rel.members.end(), 0)))
    return k.values;
  k.values.assign(many * rel.members.size(), 0.0);
  for (size_t i = 0, in = 0; i < rel.members.size(); ++i)
    if (rel.members[i]) {
      if (many * (in + 1) <= said.size())
        std::copy_n(said.begin() + (long)(many * in), many,
                    k.values.begin() + (long)(many * i));
      ++in;
    }
  return k.values;
}

bool doc_pushes(Doc& d, int by) {
  DocScript* sc = doc_script_of(d, doc_word(d, by, "script"));
  if (!sc || !sc->run || !sc->run->ok()) return false;
  if (sc->pushes < 0) sc->pushes = sc->run->has_force() ? 1 : 0;
  return sc->pushes > 0;
}

namespace {
// All relations that push share one world (d3-force contract).
constexpr size_t doc_world_told = 11, doc_world_at = 8, doc_world_speed = 11,
                 doc_world_home = 14, doc_world_kept = 17;

void doc_world_made(Doc& d) {
  DocSolver::World w;
  std::vector<int> files;
  doc_core_refresh(d);
  for (const auto& [lid, _] : d.core.layers()) {
    const core::Layer* l = doc_core_committed_layer(d, lid);
    if (!l) continue;
    const auto fit = l->properties.find("file");
    if (fit != l->properties.end() && fit->second.hasWord &&
        fit->second.word == "relate")
      files.push_back(lid);
  }
  std::sort(files.begin(), files.end());
  for (const int by : files) {
    if (!doc_pushes(d, by)) continue;
    w.forces.push_back(by);
    const DocRelation& rel = doc_relation_of(d, by);
    for (size_t i = 0; i < rel.members.size(); ++i)
      if (const int t = rel.members[i];
          t && w.slot.emplace(t, w.layers.size()).second)
        w.layers.push_back(t),
            w.below.push_back(rel.under.empty() ? 0 : rel.under[i]);
  }
  d.solver.world = std::move(w);
}

const std::vector<double>* doc_world(Doc& d, double t) {
  DocSolver::RelatedKept& k = d.solver.relatedKept[0];
  DocKeptTells tells{d, k};
  const auto known = [&]() -> const std::vector<double>* {
    return k.frames.empty()
               ? nullptr
               : &k.frames[std::min((size_t)std::max(0.0, std::round(t * 60.0)),
                                    k.frames.size() - 1)];
  };
  if (d.solver.walking || doc_kept_stands(d, k, t)) return known();
  if (k.solves < 0) {
    const std::vector<int> was = d.solver.world.layers;
    doc_world_made(d), k.solves = 1;
    if (d.solver.world.layers != was)
      k.frames.clear(), k.told.clear(), k.sure = k.fresh = 0;
  }
  struct Walking {
    Doc& d;
    explicit Walking(Doc& d) : d(d) { d.solver.walking = true; }
    ~Walking() { d.solver.walking = false; }
  } walking(d);
  const DocSolver::World& w = d.solver.world;
  const size_t many = std::size(doc_relate_names), n = w.layers.size();

  struct Call {
    DocScript* sc = nullptr;
    int by = 0;
    size_t frame = 0;
    double at = 0.0;
    bool asleep = false;
    bool awake = false;
    std::vector<std::array<double, 18>> rows;
    std::map<std::string, double> nums;
    std::map<std::string, std::string> words;
    std::vector<std::pair<size_t, double>> on;
  };
  std::vector<Call> calls;
  std::vector<double> now, home;
  const auto tell = [&](size_t f) {
    const double at = (double)f / 60.0;
    std::set<int>* const outer = d.solver.reading;
    if (!f) k.reads.clear(), d.solver.reading = &k.reads;
    const double* const was = f ? k.frames[f - 1].data() : nullptr;
    now.assign(n * doc_world_told, 0.0), home.assign(n * (many + 2), 0.0);
    for (size_t s = 0; s < n; ++s) {
      double size = 1;
      for (size_t j = 0; j < many; ++j) {
        const char* name = doc_relate_names[j];
        const double own = doc_number(
            d, w.layers[s], name, at,
            !strcmp(name, "size") || !strcmp(name, "opacity") ? 1 : 0);
        const double is = home[s * (many + 2) + j] =
            w.below[s] ? doc_related(d, w.below[s], w.layers[s], name, at, own)
                       : own;
        now[s * doc_world_told + j] = is;
        if (!strcmp(name, "size")) size = is;
      }
      float2 half{0.f};
      doc_half(d, w.layers[s], &half);
      home[s * (many + 2) + many] = 2.0 * half.x * size;
      home[s * (many + 2) + many + 1] = 2.0 * half.y * size;
      if (was)
        for (size_t j = 0; j < 3; ++j)
          now[s * doc_world_told + j] =
              was[s * doc_world_kept + doc_world_at + j],
          now[s * doc_world_told + many + j] =
              was[s * doc_world_kept + doc_world_speed + j];
    }
    calls.clear();
    uint64_t h = kFnv1aOffset;
    for (const int by : w.forces) {
      DocScript* sc = doc_script_of(d, doc_word(d, by, "script"));
      if (!sc || !sc->run) continue;
      const DocRelation& rel = doc_relation_of(d, by);
      const double strength = doc_number(d, by, "strength", at, 1),
                   weight = f && doc_number(d, by, "visible", 0, 1) > 0.5 &&
                                    std::isfinite(strength)
                                ? std::max(0.0, strength)
                                : 0.0;
      Call call;
      call.sc = sc, call.by = by, call.frame = f, call.at = at;
      if (f && weight <= 0.0) {
        call.asleep = true;
        h = fnv1a64_mix(h, 0x01);
        h = fnv1a64(&by, sizeof by, h);
        h = fnv1a64(&f, sizeof f, h);
        calls.push_back(std::move(call));
        continue;
      }
      h = fnv1a64_mix(h, 0x02);
      for (const int layer : rel.members) {
        if (!layer) continue;
        const size_t s = w.slot.at(layer);
        const double *const is = &now[s * doc_world_told],
                            *const stands = &home[s * (many + 2)];
        const double near = doc_falloff_at(d, by, {is[0], is[1], is[2]}, at);
        std::array<double, 18> row{};
        for (size_t j = 0; j < doc_world_told; ++j) row[j] = is[j];
        row[11] = stands[many];
        row[12] = stands[many + 1];
        row[13] = (double)layer;
        row[14] = near;
        row[15] = stands[0];
        row[16] = stands[1];
        row[17] = stands[2];
        for (double v : row) hash_double(h, v);
        call.rows.push_back(row);
        call.on.emplace_back(s, weight * near);
      }
      hash_double(h, at);
      doc_relate_param_maps(d, by, *sc, at, call.nums, call.words, h);
      h = fnv1a64(&by, sizeof by, h);
      h = fnv1a64(&f, sizeof f, h);
      call.awake = weight > 0.0;
      h = fnv1a64_mix(h, (uint8_t)call.awake);
      calls.push_back(std::move(call));
    }
    d.solver.reading = outer;
    return hex_hash(h);
  };
  const auto make = [&](const std::string&, size_t f) {
    std::vector<double> sum = now, pushed(n, 0.0), next(n * doc_world_kept);
    for (const Call& call : calls) {
      if (call.asleep) {
        call.sc->run->call_asleep(call.by, call.frame);
        continue;
      }
      const std::vector<double> said = call.sc->run->call_forces(
          call.rows, call.at, call.nums, call.words, call.by, call.frame,
          call.awake);
      if (said.size() != call.on.size() * doc_world_told) continue;
      for (size_t in = 0; in < call.on.size(); ++in) {
        const auto [s, weight] = call.on[in];
        pushed[s] += weight;
        for (size_t j = 0; j < doc_world_told; ++j)
          sum[s * doc_world_told + j] +=
              weight *
              (said[in * doc_world_told + j] - now[s * doc_world_told + j]);
      }
    }
    for (size_t s = 0; s < n; ++s) {
      const double share = std::min(1.0, pushed[s]),
                   *const stands = &home[s * (many + 2)],
                   *const sums = &sum[s * doc_world_told];
      double* const out = &next[s * doc_world_kept];
      std::copy_n(sums + 3, many - 3, out + 3);
      for (size_t j = 0; j < 3; ++j) {
        const double speed =
            share > 0.0 ? sums[many + j]
            : f ? stands[j] -
                      k.frames[f - 1][s * doc_world_kept + doc_world_home + j]
                : 0.0;
        out[doc_world_at + j] = share > 0.0 ? sums[j] + speed : stands[j],
                           out[doc_world_speed + j] = speed,
                           out[doc_world_home + j] = stands[j];
        out[j] = stands[j] + (out[doc_world_at + j] - stands[j]) * share;
      }
    }
    return next;
  };
  doc_kept_walk(d, k, t, tell, make);
  return known();
}
}  // namespace

double doc_world_value(Doc& d, int layer, size_t name, double t,
                       double otherwise) {
  const std::vector<double>* const all = doc_world(d, t);
  const auto at = d.solver.world.slot.find(layer);
  return !all || at == d.solver.world.slot.end() ||
                 (at->second + 1) * doc_world_kept > all->size()
             ? otherwise
             : (*all)[at->second * doc_world_kept + name];
}

}  // namespace motolii
