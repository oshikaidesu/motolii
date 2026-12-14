// Messy Comp architectural invariants & 100-step stateful fuzzing:
// enforces locality (untouched layers never drift), LoopRange independence,
// visual-model parity, positive finite durations, and exact Undo/Redo round-trips.

#include <gtest/gtest.h>
#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <map>
#include <random>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "document/cards.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/easings_put.h"
#include "document/edit/elements.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/paths.h"
#include "document/edit/presets.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"

namespace motolii {
namespace {

struct LayerSnap {
  int id = 0;
  std::string kind;
  double start = 0.0;
  double duration = 0.0;
  int parent = 0;
  std::string group_links;
  std::map<std::string, std::vector<std::pair<double, double>>> num_keys;
};

struct CompSnapshot {
  std::map<int, LayerSnap> layers;
  std::string marks;
  double work_in = 0.0;
  double work_out = 0.0;
  double seconds = 0.0;
};

CompSnapshot Capture(Doc& d) {
  CompSnapshot s;
  doc_core_refresh(d);
  for (int id : doc_layers(d)) {
    LayerSnap ls;
    ls.id = id;
    ls.kind = doc_word(d, id, "kind");
    ls.start = doc_number(d, id, "start", 0.0, 0.0);
    ls.duration = doc_lasts(d, id);
    ls.parent = (int)std::lround(doc_number(d, id, "parent", 0.0, 0.0));
    ls.group_links = doc_word(d, id, "group_links");
    if (const core::Layer* cl = doc_core_committed_layer(d, id)) {
      for (const auto& [pname, prop] : cl->properties) {
        if (!prop.hasNumeric || prop.keyframes.empty()) continue;
        std::vector<std::pair<double, double>> ks;
        ks.reserve(prop.keyframes.size());
        for (const auto& kf : prop.keyframes) {
          if (!kf.isWord) ks.emplace_back(kf.time, kf.value);
        }
        if (!ks.empty()) ls.num_keys[pname] = std::move(ks);
      }
    }
    s.layers[id] = std::move(ls);
  }
  s.marks = doc_marks(d);
  doc_work(d, &s.work_in, &s.work_out);
  s.seconds = doc_seconds(d);
  return s;
}

void ExpectLayerEqual(const LayerSnap& a, const LayerSnap& b,
                      const std::string& ctx) {
  EXPECT_EQ(a.id, b.id) << ctx;
  EXPECT_EQ(a.kind, b.kind) << ctx;
  EXPECT_NEAR(a.start, b.start, 1e-6) << ctx;
  EXPECT_NEAR(a.duration, b.duration, 1e-6) << ctx;
  EXPECT_EQ(a.parent, b.parent) << ctx;
  EXPECT_EQ(a.group_links, b.group_links) << ctx;
  ASSERT_EQ(a.num_keys.size(), b.num_keys.size()) << ctx;
  for (const auto& [k, va] : a.num_keys) {
    auto it = b.num_keys.find(k);
    ASSERT_NE(it, b.num_keys.end()) << ctx << " prop=" << k;
    ASSERT_EQ(va.size(), it->second.size()) << ctx << " prop=" << k;
    for (size_t i = 0; i < va.size(); ++i) {
      EXPECT_NEAR(va[i].first, it->second[i].first, 1e-5)
          << ctx << " prop=" << k;
      EXPECT_NEAR(va[i].second, it->second[i].second, 1e-5)
          << ctx << " prop=" << k;
    }
  }
}

void ExpectSnapshotEqual(const CompSnapshot& a, const CompSnapshot& b,
                         const std::string& ctx) {
  ASSERT_EQ(a.layers.size(), b.layers.size()) << ctx;
  for (const auto& [id, la] : a.layers) {
    auto it = b.layers.find(id);
    ASSERT_NE(it, b.layers.end()) << ctx << " missing layer=" << id;
    ExpectLayerEqual(la, it->second, ctx + " layer=" + std::to_string(id));
  }
  EXPECT_EQ(a.marks, b.marks) << ctx;
  EXPECT_NEAR(a.work_in, b.work_in, 1e-6) << ctx;
  EXPECT_NEAR(a.work_out, b.work_out, 1e-6) << ctx;
  EXPECT_NEAR(a.seconds, b.seconds, 1e-6) << ctx;
}

void ExpectUntouchedLayersEqual(const CompSnapshot& before,
                                const CompSnapshot& after,
                                const std::vector<int>& allowedChangedIds,
                                const std::string& ctx) {
  for (const auto& [id, lb] : before.layers) {
    if (std::find(allowedChangedIds.begin(), allowedChangedIds.end(), id) !=
        allowedChangedIds.end())
      continue;
    auto it = after.layers.find(id);
    ASSERT_NE(it, after.layers.end()) << ctx << " lost layer=" << id;
    ExpectLayerEqual(lb, it->second,
                     ctx + " untouched layer=" + std::to_string(id));
  }
}

class MessyCompDoc {
 public:
  MessyCompDoc() : d(new Doc) {
    sqlite3_open(":memory:", &d->file);
    sqlite3_exec(
        d->file,
        "create table keyframe(layer integer, name text, at numeric, "
        "value, easing text, primary key(layer, name, at)) without rowid;"
        "create table easing(name text primary key, expression text) without "
        "rowid;"
        "create table undo_step(n integer primary key, change blob, undone "
        "integer default 0, made real);"
        "create table history_step(n integer primary key, made real, title text, "
        "detail text);"
        "create table layer(id integer primary key autoincrement);"
        "create table setting(name text primary key, value text) without rowid;",
        nullptr, nullptr, nullptr);
    BuildMessyScene();
  }
  ~MessyCompDoc() {
    if (d->file) sqlite3_close(d->file);
    delete d;
  }

  void SyncShown() {
    d->on_stage.shown.clear();
    for (int id : doc_layers(*d)) d->on_stage.shown[id] = DocShownLayer{};
  }

  void AssertAllInvariants(const std::string& ctx) {
    EXPECT_FALSE(d->held.active()) << ctx;
    const double secs = doc_seconds(*d);
    EXPECT_TRUE(std::isfinite(secs) && secs > 0.0) << ctx;
    double w_in = 0.0, w_out = 0.0;
    doc_work(*d, &w_in, &w_out);
    EXPECT_TRUE(std::isfinite(w_in) && w_in >= 0.0) << ctx;
    EXPECT_TRUE(std::isfinite(w_out) && w_out > w_in) << ctx;
    for (int id : doc_layers(*d)) {
      const double start = doc_number(*d, id, "start", 0.0, 0.0);
      const double dur = doc_lasts(*d, id);
      EXPECT_TRUE(std::isfinite(start) && start >= 0.0)
          << ctx << " layer=" << id;
      EXPECT_TRUE(std::isfinite(dur) && dur >= 1e-3)
          << ctx << " layer=" << id << " dur=" << dur;
      if (doc_visible(*d, id)) {
        double effStart = start, effDur = dur;
        if (doc_group_active_span(*d, id, effStart, effDur)) {
          EXPECT_TRUE(doc_layer_active_at(*d, id, effStart + 0.5 * effDur))
              << ctx << " layer=" << id;
          EXPECT_FALSE(doc_layer_active_at(*d, id, effStart + effDur + 0.5))
              << ctx << " layer=" << id;
          if (effStart >= 0.5) {
            EXPECT_FALSE(doc_layer_active_at(*d, id, effStart - 0.5))
                << ctx << " layer=" << id;
          }
        } else {
          EXPECT_FALSE(doc_layer_active_at(*d, id, start + 0.5 * dur))
              << ctx << " layer=" << id;
        }
      }
    }
  }

  Doc* d = nullptr;
  int shapeA = 0, shapeB = 0, textA = 0, textB = 0;
  int parentGrp = 0, child1 = 0, child2 = 0, linkedGrp = 0;

 private:
  int AddFinite(const char* kind, const char* file, double start, double dur) {
    const int id = doc_add(*d, kind, file);
    EXPECT_GT(id, 0);
    EXPECT_TRUE(doc_set(*d, id, "start", start));
    EXPECT_TRUE(doc_set(*d, id, "duration", dur));
    return id;
  }

  void BuildMessyScene() {
    shapeA = AddFinite("shape", "rect", 0.5, 3.0);
    EXPECT_TRUE(doc_put(*d, shapeA, "x", 0.5, 0.0));
    EXPECT_TRUE(doc_put(*d, shapeA, "x", 2.0, 120.0));
    EXPECT_TRUE(doc_put(*d, shapeA, "x", 3.5, 240.0));

    shapeB = AddFinite("shape", "circle", 2.0, 4.0);
    EXPECT_TRUE(doc_put(*d, shapeB, "y", 2.5, 50.0));
    EXPECT_TRUE(doc_put(*d, shapeB, "y", 5.0, -50.0));

    textA = AddFinite("text", "Hello", 1.0, 2.5);
    EXPECT_TRUE(doc_put(*d, textA, "rotate", 1.0, 0.0));
    EXPECT_TRUE(doc_put(*d, textA, "rotate", 3.0, 45.0));

    textB = AddFinite("text", "World", 4.0, 3.5);
    EXPECT_TRUE(doc_put(*d, textB, "size", 4.5, 1.0));
    EXPECT_TRUE(doc_put(*d, textB, "size", 7.0, 1.5));

    parentGrp = AddFinite("shape", "null", 1.0, 5.0);
    child1 = AddFinite("shape", "rect", 1.5, 2.0);
    child2 = AddFinite("shape", "circle", 2.5, 2.5);
    EXPECT_TRUE(doc_parent(*d, child1, (double)parentGrp));
    EXPECT_TRUE(doc_parent(*d, child2, (double)parentGrp));
    EXPECT_TRUE(doc_put(*d, child1, "x", 1.5, 10.0));
    EXPECT_TRUE(doc_put(*d, child1, "x", 3.0, 40.0));

    linkedGrp = AddFinite("shape", "null", 0.0, 6.0);
    const std::string links =
        std::to_string(shapeA) + " " + std::to_string(textA);
    EXPECT_TRUE(doc_say(*d, linkedGrp, "group_links", links.c_str()));
    EXPECT_TRUE(doc_put(*d, linkedGrp, "opacity", 0.0, 1.0));
    EXPECT_TRUE(doc_put(*d, linkedGrp, "opacity", 4.0, 0.5));

    EXPECT_TRUE(doc_mark(*d, 1.5, "Intro"));
    EXPECT_TRUE(doc_mark(*d, 4.5, "Beat"));
    EXPECT_TRUE(doc_work_is(*d, 1.0, 5.0));
    SyncShown();
  }
};

TEST(TimelineInvariants, LocalityAndLoopRangeIndependence) {
  MessyCompDoc mc;
  mc.AssertAllInvariants("initial");

  // 1. Moving shapeA right must NEVER mutate any other layer or work range.
  const CompSnapshot beforeMove = Capture(*mc.d);
  ASSERT_TRUE(doc_hold(*mc.d, mc.shapeA));
  ASSERT_TRUE(doc_carry(*mc.d, "bar", 6.0, 0.0));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  mc.SyncShown();
  const CompSnapshot afterMove = Capture(*mc.d);
  ExpectUntouchedLayersEqual(beforeMove, afterMove, {mc.shapeA}, "move shapeA");
  EXPECT_NEAR(afterMove.layers.at(mc.shapeA).start, 6.5, 1e-6);
  EXPECT_NEAR(afterMove.layers.at(mc.shapeA).duration, 3.0, 1e-6);
  EXPECT_NEAR(afterMove.work_in, beforeMove.work_in, 1e-6);
  EXPECT_NEAR(afterMove.work_out, beforeMove.work_out, 1e-6);
  mc.AssertAllInvariants("after move");

  // 2. Trimming textA must NEVER mutate any other layer.
  const CompSnapshot beforeTrim = Capture(*mc.d);
  ASSERT_TRUE(doc_hold(*mc.d, mc.textA));
  ASSERT_TRUE(doc_carry(*mc.d, "span", 1.25, 4.0));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  mc.SyncShown();
  const CompSnapshot afterTrim = Capture(*mc.d);
  ExpectUntouchedLayersEqual(beforeTrim, afterTrim, {mc.textA}, "trim textA");
  EXPECT_NEAR(afterTrim.layers.at(mc.textA).start, 1.25, 1e-6);
  EXPECT_NEAR(afterTrim.layers.at(mc.textA).duration, 4.0, 1e-6);
  mc.AssertAllInvariants("after trim");

  // 3. Splitting shapeB must NEVER mutate any other layer.
  const CompSnapshot beforeSplit = Capture(*mc.d);
  const int rightHalf = doc_split(*mc.d, mc.shapeB, 3.5);
  ASSERT_GT(rightHalf, 0);
  mc.SyncShown();
  const CompSnapshot afterSplit = Capture(*mc.d);
  ExpectUntouchedLayersEqual(beforeSplit, afterSplit, {mc.shapeB, rightHalf},
                             "split shapeB");
  EXPECT_NEAR(afterSplit.layers.at(mc.shapeB).duration, 1.5, 1e-6);
  EXPECT_NEAR(afterSplit.layers.at(rightHalf).start, 3.5, 1e-6);
  EXPECT_NEAR(afterSplit.layers.at(rightHalf).duration, 2.5, 1e-6);
  mc.AssertAllInvariants("after split");

  // 4. Changing LoopRange — even far past auto-end — must NEVER mutate layers or doc_seconds!
  const CompSnapshot beforeLoop = Capture(*mc.d);
  ASSERT_TRUE(doc_work_is(*mc.d, 2.0, 18.0));
  const CompSnapshot afterLoop = Capture(*mc.d);
  ExpectUntouchedLayersEqual(beforeLoop, afterLoop, {}, "loop extend");
  EXPECT_NEAR(afterLoop.seconds, beforeLoop.seconds, 1e-6);
  EXPECT_NEAR(afterLoop.work_in, 2.0, 1e-6);
  EXPECT_NEAR(afterLoop.work_out, 18.0, 1e-6);
  ASSERT_TRUE(doc_work_clear(*mc.d));
  const CompSnapshot afterClear = Capture(*mc.d);
  ExpectUntouchedLayersEqual(beforeLoop, afterClear, {}, "loop clear");
  EXPECT_NEAR(afterClear.seconds, beforeLoop.seconds, 1e-6);
  EXPECT_NEAR(afterClear.work_in, 0.0, 1e-6);
  EXPECT_NEAR(afterClear.work_out, beforeLoop.seconds, 1e-6);
  mc.AssertAllInvariants("after loop clear");
}

TEST(TimelineInvariants, VisualModelParityAndPositiveDuration) {
  MessyCompDoc mc;
  mc.AssertAllInvariants("initial");

  // Extreme trims always preserve strictly positive duration and visual-model parity.
  ASSERT_TRUE(doc_hold(*mc.d, mc.shapeA));
  ASSERT_TRUE(doc_carry(*mc.d, "tail", -999.0, 0.0));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  mc.SyncShown();
  EXPECT_GE(doc_lasts(*mc.d, mc.shapeA), 1e-3);
  mc.AssertAllInvariants("extreme tail trim");

  ASSERT_TRUE(doc_hold(*mc.d, mc.textA));
  ASSERT_TRUE(doc_carry(*mc.d, "span", 2.0, 0.0));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  mc.SyncShown();
  EXPECT_GE(doc_lasts(*mc.d, mc.textA), 1e-3);
  mc.AssertAllInvariants("zero span trim");
}

TEST(TimelineInvariants, UndoRedoRoundTripEveryMutation) {
  MessyCompDoc mc;
  const auto checkRoundTrip = [&](const std::string& label, auto&& op) {
    const CompSnapshot before = Capture(*mc.d);
    ASSERT_TRUE(op()) << label;
    mc.SyncShown();
    const CompSnapshot after = Capture(*mc.d);
    mc.AssertAllInvariants(label + " after");
    ASSERT_TRUE(doc_undo(*mc.d)) << label << " undo";
    mc.SyncShown();
    ExpectSnapshotEqual(before, Capture(*mc.d), label + " after undo");
    ASSERT_TRUE(doc_redo(*mc.d)) << label << " redo";
    mc.SyncShown();
    ExpectSnapshotEqual(after, Capture(*mc.d), label + " after redo");
    ASSERT_TRUE(doc_undo(*mc.d)) << label << " restore";
    mc.SyncShown();
    ExpectSnapshotEqual(before, Capture(*mc.d), label + " restored");
  };

  checkRoundTrip("bar move", [&] {
    return doc_hold(*mc.d, mc.shapeA) && doc_carry(*mc.d, "bar", 2.25, 0.0) &&
           doc_let_go(*mc.d, true);
  });
  checkRoundTrip("span trim", [&] {
    return doc_hold(*mc.d, mc.textA) && doc_carry(*mc.d, "span", 1.5, 3.25) &&
           doc_let_go(*mc.d, true);
  });
  checkRoundTrip("split", [&] { return doc_split(*mc.d, mc.shapeB, 3.0) > 0; });
  checkRoundTrip("key put", [&] {
    return doc_put(*mc.d, mc.shapeA, "x", 9.0, 300.0);
  });
  checkRoundTrip("mark set", [&] { return doc_mark(*mc.d, 10.5, "Bridge"); });
  checkRoundTrip("loop set", [&] { return doc_work_is(*mc.d, 2.0, 14.0); });
  checkRoundTrip("loop clear", [&] { return doc_work_clear(*mc.d); });
}

TEST(TimelineInvariants, StatefulFuzz100Steps) {
  MessyCompDoc mc;
  std::mt19937 rng(0x5EED4201u);
  static const std::pair<const char*, const char*> kAddKinds[] = {
      {"shape", "rect"},     {"shape", "null"},
      {"text", "Hello"},     {"camera", ""},
      {"light", "sun"},      {"environment", "lightroom"},
  };
  for (int step = 0; step < 150; ++step) {
    const std::string tag = "fuzz step " + std::to_string(step);
    const std::vector<int> ids = doc_layers(*mc.d);
    ASSERT_FALSE(ids.empty()) << tag;
    const int target = ids[rng() % ids.size()];
    const int op = (int)(rng() % 14);

    if (op == 0) {
      // Bar move on a single layer (note: parent moves descendants too).
      const double delta = ((int)(rng() % 17) - 8) * 0.25;
      ASSERT_TRUE(doc_hold(*mc.d, target)) << tag;
      ASSERT_TRUE(doc_carry(*mc.d, "bar", delta, 0.0)) << tag;
      ASSERT_TRUE(doc_let_go(*mc.d, true)) << tag;
    } else if (op == 1) {
      // Span trim on a single layer: strict locality on every other layer.
      const CompSnapshot before = Capture(*mc.d);
      const double nextStart = (double)(rng() % 20) * 0.5;
      const double nextDur = 0.25 + (double)(rng() % 16) * 0.5;
      ASSERT_TRUE(doc_hold(*mc.d, target)) << tag;
      ASSERT_TRUE(doc_carry(*mc.d, "span", nextStart, nextDur)) << tag;
      ASSERT_TRUE(doc_let_go(*mc.d, true)) << tag;
      mc.SyncShown();
      ExpectUntouchedLayersEqual(before, Capture(*mc.d), {target},
                                 tag + " span trim");
    } else if (op == 2) {
      // Split inside active span if long enough.
      const double s = doc_number(*mc.d, target, "start", 0.0, 0.0);
      const double l = doc_lasts(*mc.d, target);
      if (l > 0.5) {
        const CompSnapshot before = Capture(*mc.d);
        const int made = doc_split(*mc.d, target, s + 0.5 * l);
        ASSERT_GT(made, 0) << tag;
        mc.SyncShown();
        ExpectUntouchedLayersEqual(before, Capture(*mc.d), {target, made},
                                   tag + " split");
      }
    } else if (op == 3) {
      // Keyframe put.
      const double at = (double)(rng() % 24) * 0.5;
      const double val = (double)((int)(rng() % 200) - 100);
      doc_put(*mc.d, target, "x", at, val);
    } else if (op == 4) {
      // Marker add or remove.
      const double at = 1.0 + (double)(rng() % 20) * 0.5;
      ASSERT_TRUE(doc_mark(*mc.d, at, (rng() % 2) ? "M" : "")) << tag;
    } else if (op == 5) {
      // LoopRange change: strict locality + doc_seconds invariance.
      const CompSnapshot before = Capture(*mc.d);
      if (rng() % 3 == 0) {
        ASSERT_TRUE(doc_work_clear(*mc.d)) << tag;
      } else {
        const double a = (double)(rng() % 12) * 0.5;
        const double b = a + 0.5 + (double)(rng() % 20) * 0.5;
        ASSERT_TRUE(doc_work_is(*mc.d, a, b)) << tag;
      }
      const CompSnapshot after = Capture(*mc.d);
      ExpectUntouchedLayersEqual(before, after, {}, tag + " loop");
      EXPECT_NEAR(after.seconds, before.seconds, 1e-6) << tag + " loop";
    } else if (op == 6) {
      // Cancelled drag must leave document bit-identical.
      const CompSnapshot before = Capture(*mc.d);
      ASSERT_TRUE(doc_hold(*mc.d, target)) << tag;
      ASSERT_TRUE(doc_carry(*mc.d, "bar", 3.5, 0.0)) << tag;
      ASSERT_TRUE(doc_let_go(*mc.d, false)) << tag;
      ExpectSnapshotEqual(before, Capture(*mc.d), tag + " cancel");
    } else if (op == 7) {
      doc_undo(*mc.d);
    } else if (op == 8) {
      doc_redo(*mc.d);
    } else if (op == 9) {
      // Multi-bar atomic span carry (SSOT preview + commit).
      const int second = ids[rng() % ids.size()];
      const CompSnapshot before = Capture(*mc.d);
      const double s1 = (double)(rng() % 12) * 0.5;
      const double d1 = 0.5 + (double)(rng() % 10) * 0.5;
      const double s2 = (double)(rng() % 12) * 0.5;
      const double d2 = 0.5 + (double)(rng() % 10) * 0.5;
      std::string spec = std::to_string(target) + ":" + std::to_string(s1) +
                         ":" + std::to_string(d1);
      if (second != target) {
        spec += " " + std::to_string(second) + ":" + std::to_string(s2) + ":" +
                std::to_string(d2);
      }
      ASSERT_TRUE(doc_hold(*mc.d, target)) << tag;
      ASSERT_TRUE(doc_carry_spans(*mc.d, spec)) << tag;
      if (rng() % 2 == 0) {
        ASSERT_TRUE(doc_let_go(*mc.d, true)) << tag;
        mc.SyncShown();
        ExpectUntouchedLayersEqual(before, Capture(*mc.d), {target, second},
                                   tag + " multi spans");
      } else {
        ASSERT_TRUE(doc_let_go(*mc.d, false)) << tag;
        ExpectSnapshotEqual(before, Capture(*mc.d), tag + " spans cancel");
      }
    } else if (op == 10) {
      // Explicit fit_scene_end on target: strict locality on every other layer.
      const CompSnapshot before = Capture(*mc.d);
      if (doc_time_align(*mc.d, {target}, "fit_scene_end", 0.0)) {
        mc.SyncShown();
        ExpectUntouchedLayersEqual(before, Capture(*mc.d), {target},
                                   tag + " fit_scene_end");
      }
    } else if (op == 11) {
      // Add new layer of any kind (bounded to keep fuzz fast).
      if (ids.size() < 18) {
        const auto& [k, arg] = kAddKinds[rng() % 6];
        const int made = doc_add(*mc.d, k, arg);
        ASSERT_GT(made, 0) << tag;
        EXPECT_NEAR(doc_lasts(*mc.d, made), core::kDefaultLayerDuration, 1e-6);
      }
    } else if (op == 12) {
      // Toggle Composite <-> Each or update group_links on any null group.
      for (int id : ids) {
        if (doc_word(*mc.d, id, "shape") == "null") {
          const bool wasEach = doc_group_is_each(*mc.d, id);
          ASSERT_TRUE(
              doc_say(*mc.d, id, "group_apply", wasEach ? "composite" : "each"))
              << tag;
          if (!wasEach) {
            for (int cand : ids) {
              if (cand != id) {
                doc_say(*mc.d, id, "group_links", std::to_string(cand).c_str());
                break;
              }
            }
          }
          break;
        }
      }
    } else {
      // Remove a layer (keep at least 3 layers) and verify link pruning.
      if (ids.size() > 5) {
        ASSERT_TRUE(doc_remove(*mc.d, target)) << tag;
        for (int other : doc_layers(*mc.d)) {
          const auto links = doc_group_linked_ids(*mc.d, other);
          EXPECT_EQ(std::find(links.begin(), links.end(), target), links.end())
              << tag;
        }
      }
    }
    mc.SyncShown();
    mc.AssertAllInvariants(tag);
  }
}

TEST(TimelineInvariants, EveryAddedKindGetsFiniteDurationAndFitSceneEndActionWorks) {
  MessyCompDoc mc;
  const int cam = doc_add(*mc.d, "camera", "");
  const int light = doc_add(*mc.d, "light", "sun");
  const int env = doc_add(*mc.d, "environment", "lightroom");
  const int plain = doc_add(*mc.d, "shape", "rect");
  ASSERT_GT(cam, 0);
  ASSERT_GT(light, 0);
  ASSERT_GT(env, 0);
  ASSERT_GT(plain, 0);
  for (int id : {cam, light, env, plain}) {
    EXPECT_NEAR(doc_lasts(*mc.d, id), core::kDefaultLayerDuration, 1e-6);
    EXPECT_FALSE(doc_set(*mc.d, id, "duration", -1.0));
    EXPECT_FALSE(doc_set(*mc.d, id, "duration", 0.0));
  }
  // Sliding plain far right to 12s..17s NEVER drags cam/light/env along!
  ASSERT_TRUE(doc_hold(*mc.d, plain));
  ASSERT_TRUE(doc_carry(*mc.d, "bar", 12.0, 0.0));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  EXPECT_NEAR(doc_seconds(*mc.d), 17.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, cam), core::kDefaultLayerDuration, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, env), core::kDefaultLayerDuration, 1e-6);

  // Explicit "fit_scene_end" action expands only the targeted layer to [0, auto_end].
  ASSERT_TRUE(doc_time_align(*mc.d, {cam, env}, "fit_scene_end", 0.0));
  EXPECT_NEAR(doc_number(*mc.d, cam, "start", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, cam), 17.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, env), 17.0, 1e-6);
  // Untouched light still stays at its own 5s duration.
  EXPECT_NEAR(doc_lasts(*mc.d, light), core::kDefaultLayerDuration, 1e-6);
}

TEST(TimelineInvariants, GroupParentCompositeToEachAndErasePruneNoJump) {
  MessyCompDoc mc;
  // 1. Composite -> Each centroid transfer preserves direct children's world
  // position and resets the group transform to (0,0,0) so newly linked layers
  // never jump.
  const int grp = doc_add(*mc.d, "shape", "null");
  const int child = doc_add(*mc.d, "shape", "rect");
  const int outsider = doc_add(*mc.d, "shape", "circle");
  ASSERT_GT(grp, 0);
  ASSERT_GT(child, 0);
  ASSERT_GT(outsider, 0);
  ASSERT_TRUE(doc_set(*mc.d, grp, "x", 0.4));
  ASSERT_TRUE(doc_set(*mc.d, grp, "y", -0.25));
  ASSERT_TRUE(doc_set(*mc.d, child, "x", 0.1));
  ASSERT_TRUE(doc_set(*mc.d, child, "y", 0.35));
  ASSERT_TRUE(doc_set(*mc.d, outsider, "x", -0.3));
  ASSERT_TRUE(doc_set(*mc.d, outsider, "y", 0.2));
  ASSERT_TRUE(doc_parent(*mc.d, child, grp));
  mc.SyncShown();

  const auto worldXY = [&](int id, double at) {
    const auto m = doc_place(*mc.d, id, at);
    return std::pair<double, double>{m[3][0], m[3][1]};
  };
  const auto childBefore = worldXY(child, 0.0);
  const auto outsiderBefore = worldXY(outsider, 0.0);

  // Switch grp from composite -> each: child must stay at exact same world XY
  // and grp's (x, y) must be zeroed.
  ASSERT_TRUE(doc_say(*mc.d, grp, "group_apply", "each"));
  mc.SyncShown();
  EXPECT_NEAR(doc_number(*mc.d, grp, "x", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, grp, "y", 0.0, 0.0), 0.0, 1e-6);
  const auto childAfterEach = worldXY(child, 0.0);
  EXPECT_NEAR(childAfterEach.first, childBefore.first, 1e-5);
  EXPECT_NEAR(childAfterEach.second, childBefore.second, 1e-5);

  // Linking outsider into the now-zeroed Each group must NOT make outsider jump!
  ASSERT_TRUE(
      doc_say(*mc.d, grp, "group_links", std::to_string(outsider).c_str()));
  mc.SyncShown();
  const auto outsiderAfterLink = worldXY(outsider, 0.0);
  EXPECT_NEAR(outsiderAfterLink.first, outsiderBefore.first, 1e-5);
  EXPECT_NEAR(outsiderAfterLink.second, outsiderBefore.second, 1e-5);
  EXPECT_EQ(doc_group_linked_ids(*mc.d, grp), (std::vector<int>{outsider}));

  // 2. Erasing outsider automatically prunes it from grp's group_links, and
  // undo restores both the layer and the link atomically.
  ASSERT_TRUE(doc_remove(*mc.d, outsider));
  mc.SyncShown();
  EXPECT_TRUE(doc_group_linked_ids(*mc.d, grp).empty());
  EXPECT_TRUE(doc_word(*mc.d, grp, "group_links").empty());
  ASSERT_TRUE(doc_undo(*mc.d));
  mc.SyncShown();
  EXPECT_EQ(doc_group_linked_ids(*mc.d, grp), (std::vector<int>{outsider}));

  // 3. Parenting a keyed-size layer onto an animated + scaled parent preserves
  // world XY at every keyframe time and scales keyed size cleanly.
  const int animParent = doc_add(*mc.d, "shape", "rect");
  const int keyedChild = doc_add(*mc.d, "shape", "circle");
  ASSERT_TRUE(doc_key(*mc.d, animParent, "x", 0.0, 0.0));
  ASSERT_TRUE(doc_key(*mc.d, animParent, "x", 2.0, 0.5));
  ASSERT_TRUE(doc_set(*mc.d, animParent, "size", 2.0));
  ASSERT_TRUE(doc_key(*mc.d, keyedChild, "x", 0.0, 0.2));
  ASSERT_TRUE(doc_key(*mc.d, keyedChild, "x", 2.0, 0.6));
  ASSERT_TRUE(doc_key(*mc.d, keyedChild, "size", 0.0, 1.0));
  ASSERT_TRUE(doc_key(*mc.d, keyedChild, "size", 2.0, 2.0));
  mc.SyncShown();
  const auto kc0Before = worldXY(keyedChild, 0.0);
  const auto kc2Before = worldXY(keyedChild, 2.0);
  ASSERT_TRUE(doc_parent(*mc.d, keyedChild, animParent));
  mc.SyncShown();
  const auto kc0After = worldXY(keyedChild, 0.0);
  const auto kc2After = worldXY(keyedChild, 2.0);
  EXPECT_NEAR(kc0After.first, kc0Before.first, 1e-4);
  EXPECT_NEAR(kc2After.first, kc2Before.first, 1e-4);
  EXPECT_NEAR(doc_number(*mc.d, keyedChild, "size", 0.0, 1.0), 0.5, 1e-4);
  EXPECT_NEAR(doc_number(*mc.d, keyedChild, "size", 2.0, 1.0), 1.0, 1e-4);
}

TEST(TimelineInvariants, LiveMultiBarCarrySpansPreviewsAndCommitsAtomically) {
  MessyCompDoc mc;
  // Give parentGrp an element_length so `:g` retiming updates it; add a plain
  // group without element_length to verify `:g` never converts plain groups.
  ASSERT_TRUE(doc_set(*mc.d, mc.parentGrp, "element_length", 5.0));
  const int plainGrp = doc_add(*mc.d, "shape", "null");
  ASSERT_GT(plainGrp, 0);
  mc.SyncShown();
  const CompSnapshot before = Capture(*mc.d);

  // Live preview of multi-bar bulk trim (parentGrp + plainGrp + child1 + shapeA).
  const std::string spec = std::to_string(mc.parentGrp) + ":1.5:6.5:g " +
                           std::to_string(plainGrp) + ":1.0:4.0:g " +
                           std::to_string(mc.child1) + ":2.0:4.0 " +
                           std::to_string(mc.shapeA) + ":0.75:3.25";
  ASSERT_TRUE(doc_hold(*mc.d, mc.parentGrp));
  ASSERT_TRUE(doc_carry_spans(*mc.d, spec));
  // Live evaluation sees updated absolute spans immediately.
  EXPECT_NEAR(doc_number(*mc.d, mc.parentGrp, "start", 0.0, 0.0), 1.5, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, mc.parentGrp), 6.5, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, mc.parentGrp, "element_length", 0.0, 0.0), 6.5,
              1e-6);
  // Plain group without prior element_length stays a plain group on `:g`.
  EXPECT_NEAR(doc_number(*mc.d, plainGrp, "element_length", 0.0, 0.0), 0.0,
              1e-6);
  EXPECT_NEAR(doc_number(*mc.d, mc.child1, "start", 0.0, 0.0), 2.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, mc.child1), 4.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, mc.shapeA, "start", 0.0, 0.0), 0.75, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, mc.shapeA), 3.25, 1e-6);

  // Releasing Option mid-drag (switching back to single-layer carry("span"))
  // must clear stale child spans immediately.
  ASSERT_TRUE(doc_carry(*mc.d, "span", 1.25, 5.25));
  EXPECT_NEAR(doc_lasts(*mc.d, mc.parentGrp), 5.25, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, mc.child1), before.layers.at(mc.child1).duration,
              1e-6);

  // Cancel restores bit-identical state.
  ASSERT_TRUE(doc_let_go(*mc.d, false));
  ExpectSnapshotEqual(before, Capture(*mc.d), "bar_spans cancel");

  // Re-apply and commit in one atomic undo step.
  ASSERT_TRUE(doc_hold(*mc.d, mc.parentGrp));
  ASSERT_TRUE(doc_carry_spans(*mc.d, spec));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  mc.SyncShown();
  ExpectUntouchedLayersEqual(before, Capture(*mc.d),
                             {mc.parentGrp, plainGrp, mc.child1, mc.shapeA},
                             "bar_spans commit");
  EXPECT_NEAR(doc_number(*mc.d, mc.parentGrp, "element_length", 0.0, 0.0), 6.5,
              1e-6);
  EXPECT_NEAR(doc_number(*mc.d, plainGrp, "element_length", 0.0, 0.0), 0.0,
              1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, mc.child1), 4.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, mc.shapeA), 3.25, 1e-6);

  // Single doc_undo reverts ALL four layers together.
  ASSERT_TRUE(doc_undo(*mc.d));
  mc.SyncShown();
  ExpectSnapshotEqual(before, Capture(*mc.d), "bar_spans undo");
}

TEST(TimelineInvariants, BlindAuditEdgeCasesHold) {
  MessyCompDoc mc;

  // 1. Multi-bar bar_spans commit succeeds even when a camera/light is included
  // (no `begin` property -> doc_own_clock returns 0.0 instead of NaN).
  const int cam = doc_add(*mc.d, "camera", "");
  const int sun = doc_add(*mc.d, "light", "sun");
  ASSERT_GT(cam, 0);
  ASSERT_GT(sun, 0);
  ASSERT_TRUE(doc_hold(*mc.d, cam));
  ASSERT_TRUE(doc_carry_spans(*mc.d, std::to_string(cam) + ":0.5:4.0 " +
                                         std::to_string(sun) + ":1.0:6.0"));
  ASSERT_TRUE(doc_let_go(*mc.d, true));
  EXPECT_NEAR(doc_number(*mc.d, cam, "start", 0.0, 0.0), 0.5, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, cam), 4.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, sun, "start", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, sun), 6.0, 1e-6);

  // 2. Composite -> Each ignores locked children rather than aborting.
  const int grp = doc_add(*mc.d, "shape", "null");
  const int lockedKid = doc_add(*mc.d, "shape", "rect");
  const int freeKid = doc_add(*mc.d, "shape", "circle");
  ASSERT_TRUE(doc_set(*mc.d, grp, "x", 0.3));
  ASSERT_TRUE(doc_parent(*mc.d, lockedKid, grp));
  ASSERT_TRUE(doc_parent(*mc.d, freeKid, grp));
  ASSERT_TRUE(doc_set(*mc.d, lockedKid, "lock", 1.0));
  mc.SyncShown();
  const auto freeBefore = doc_place(*mc.d, freeKid, 0.0);
  ASSERT_TRUE(doc_say(*mc.d, grp, "group_apply", "each"));
  mc.SyncShown();
  EXPECT_TRUE(doc_group_is_each(*mc.d, grp));
  const auto freeAfter = doc_place(*mc.d, freeKid, 0.0);
  EXPECT_NEAR(freeAfter[3][0], freeBefore[3][0], 1e-5);

  // 3. Parenting a layer inside an Each group onto a rotated+scaled parent
  // preserves world XY cleanly.
  const int eachGrp = doc_add(*mc.d, "shape", "null");
  const int rotParent = doc_add(*mc.d, "shape", "rect");
  const int mover = doc_add(*mc.d, "shape", "circle");
  ASSERT_TRUE(doc_say(*mc.d, eachGrp, "group_apply", "each"));
  ASSERT_TRUE(doc_set(*mc.d, eachGrp, "x", 0.25));
  ASSERT_TRUE(doc_set(*mc.d, eachGrp, "y", -0.15));
  ASSERT_TRUE(doc_say(*mc.d, eachGrp, "group_links",
                      std::to_string(mover).c_str()));
  ASSERT_TRUE(doc_set(*mc.d, rotParent, "x", 0.1));
  ASSERT_TRUE(doc_set(*mc.d, rotParent, "y", 0.2));
  ASSERT_TRUE(doc_set(*mc.d, rotParent, "rotate", 45.0));
  ASSERT_TRUE(doc_set(*mc.d, rotParent, "size", 1.5));
  ASSERT_TRUE(doc_set(*mc.d, mover, "x", -0.2));
  ASSERT_TRUE(doc_set(*mc.d, mover, "y", 0.3));
  mc.SyncShown();
  const auto moverBefore = doc_place(*mc.d, mover, 0.0);
  ASSERT_TRUE(doc_parent(*mc.d, mover, rotParent));
  mc.SyncShown();
  const auto moverAfter = doc_place(*mc.d, mover, 0.0);
  EXPECT_NEAR(moverAfter[3][0], moverBefore[3][0], 1e-4);
  EXPECT_NEAR(moverAfter[3][1], moverBefore[3][1], 1e-4);

  // 4. doc_time_stretch high-speed clamp preserves kMinLayerDuration.
  const int fast = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_set(*mc.d, fast, "duration", 0.2));
  ASSERT_TRUE(doc_time_stretch(*mc.d, fast, 1000.0, "start", 0.0));
  EXPECT_GE(doc_lasts(*mc.d, fast), core::kMinLayerDuration);
  EXPECT_FALSE(doc_time_stretch(*mc.d, fast, 0.0, "start", 0.0));

  // 5. CoreDocument::sync_layer normalizes negative duration/start on insert.
  core::CoreDocument cd;
  cd.sync_layer(1, "shape", "Bad", 0, core::LayerSpace::Screen2D, false, -3.0,
                -1.0, true, {}, {});
  const core::Layer* synced = cd.layer(1);
  ASSERT_NE(synced, nullptr);
  EXPECT_GE(synced->start, 0.0);
  EXPECT_NEAR(synced->duration, core::kDefaultLayerDuration, 1e-6);

  // 6. doc_usual("layer_length") matches kDefaultLayerDuration.
  EXPECT_NEAR(doc_usual(*mc.d, "layer_length"), core::kDefaultLayerDuration,
              1e-6);
}

TEST(TimelineInvariants, BasicVideoEditorFixesHold) {
  MessyCompDoc mc;

  // 1. Group Duplicate (doc_copy_above + optional shift) copies descendants
  // with remapped parent IDs in one undo step.
  const int grp = doc_add(*mc.d, "shape", "null");
  const int cEarly = doc_add(*mc.d, "shape", "rect");
  const int cSpan = doc_add(*mc.d, "shape", "circle");
  ASSERT_TRUE(doc_set(*mc.d, grp, "start", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, grp, "duration", 6.0));
  ASSERT_TRUE(doc_set(*mc.d, cEarly, "start", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, cEarly, "duration", 1.5));
  ASSERT_TRUE(doc_set(*mc.d, cSpan, "start", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, cSpan, "duration", 5.0));
  ASSERT_TRUE(doc_parent(*mc.d, cEarly, grp));
  ASSERT_TRUE(doc_parent(*mc.d, cSpan, grp));
  mc.SyncShown();
  const CompSnapshot beforeDup = Capture(*mc.d);

  const int dupGrp = doc_copy_above(*mc.d, grp, 2.0);
  ASSERT_GT(dupGrp, 0) << mc.d->error;
  const std::vector<int> dupKids = doc_under(*mc.d, dupGrp);
  ASSERT_EQ(dupKids.size(), 2u);
  EXPECT_NEAR(doc_number(*mc.d, dupGrp, "start", 0.0, 0.0), 3.0, 1e-6);
  for (int dk : dupKids) {
    EXPECT_EQ((int)doc_number(*mc.d, dk, "parent", 0.0, 0.0), dupGrp);
    EXPECT_NEAR(doc_number(*mc.d, dk, "start", 0.0, 0.0), 3.0, 1e-6);
  }
  ASSERT_TRUE(doc_undo(*mc.d));
  ExpectSnapshotEqual(beforeDup, Capture(*mc.d), "group dup undo");

  // 2. Group Split partitions & splits descendants across cut time in 1 undo.
  const int splitGrp = doc_split(*mc.d, grp, 3.5);
  ASSERT_GT(splitGrp, 0);
  EXPECT_NEAR(doc_lasts(*mc.d, grp), 2.5, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, splitGrp, "start", 0.0, 0.0), 3.5, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, splitGrp), 3.5, 1e-6);
  // cEarly (1..2.5) stays in first half only; cSpan (1..6) splits into both halves.
  EXPECT_EQ(doc_under(*mc.d, grp).size(), 2u);
  const std::vector<int> splitKids = doc_under(*mc.d, splitGrp);
  ASSERT_EQ(splitKids.size(), 1u);
  EXPECT_NEAR(doc_number(*mc.d, splitKids[0], "start", 0.0, 0.0), 3.5, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, splitKids[0]), 2.5, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, cSpan), 2.5, 1e-6);
  ASSERT_TRUE(doc_undo(*mc.d));
  ExpectSnapshotEqual(beforeDup, Capture(*mc.d), "group split undo");

  // 3. Paste Style (doc_preset_put) and Paste Layer (doc_preset_paste) succeed
  // inside an active doc_act (d.act.depth > 0) and clamp negative keyframe times.
  const int styled = doc_add(*mc.d, "shape", "rect");
  const int target1 = doc_add(*mc.d, "shape", "circle");
  const int target2 = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_set(*mc.d, styled, "opacity", 0.42));
  ASSERT_TRUE(doc_set(*mc.d, styled, "start", 4.0));
  ASSERT_TRUE(doc_key(*mc.d, styled, "x", 2.0, 0.7));
  ASSERT_TRUE(doc_key(*mc.d, styled, "x", 5.0, 0.9));
  const std::string stylePath =
      (std::filesystem::temp_directory_path() / "motolii_test_style.motolii")
          .generic_string();
  const std::string thingPath =
      (std::filesystem::temp_directory_path() / "motolii_test_thing.motolii")
          .generic_string();
  ASSERT_TRUE(doc_preset_save(*mc.d, styled, stylePath.c_str(), false));
  ASSERT_TRUE(doc_preset_save(*mc.d, styled, thingPath.c_str(), true));
  doc_act(*mc.d);
  EXPECT_TRUE(doc_preset_put(*mc.d, target1, stylePath.c_str()));
  EXPECT_TRUE(doc_preset_put(*mc.d, target2, stylePath.c_str()));
  const int pasted = doc_preset_paste(*mc.d, thingPath.c_str(), 1.0);
  EXPECT_GT(pasted, 0);
  ASSERT_TRUE(doc_acted(*mc.d));
  EXPECT_NEAR(doc_number(*mc.d, target1, "opacity", 0.0, 1.0), 0.42, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, target2, "opacity", 0.0, 1.0), 0.42, 1e-6);
  for (double kt : doc_key_times(*mc.d, pasted, "x")) {
    EXPECT_GE(kt, 0.0);
  }
  std::error_code ec;
  std::filesystem::remove(stylePath, ec);
  std::filesystem::remove(thingPath, ec);

  // 4. Float-drifted keyframe writes overwrite the existing key instead of
  // creating duplicate nearby keyframes; retiming clamps >= 0 without collision.
  const int kfLayer = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_key(*mc.d, kfLayer, "x", 0.0, 0.1));
  ASSERT_TRUE(doc_key(*mc.d, kfLayer, "x", 0.30000000000000004, 0.5));
  ASSERT_TRUE(doc_key(*mc.d, kfLayer, "x", 0.3, 0.8));
  EXPECT_EQ(doc_keys(*mc.d, kfLayer, "x"), 2);
  EXPECT_NEAR(doc_number(*mc.d, kfLayer, "x", 0.3, 0.0), 0.8, 1e-6);
  ASSERT_TRUE(doc_retime_layer_keys(*mc.d, kfLayer, 0.0, 1.0, -5.0));
  for (double kt : doc_key_times(*mc.d, kfLayer, "x")) {
    EXPECT_GE(kt, 0.0);
  }

  // 5. Reparenting / ungrouping preserves parent's scale_x and scale_y.
  const int scaledParent = doc_add(*mc.d, "shape", "null");
  const int scaledChild = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_set(*mc.d, scaledParent, "scale_x", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, scaledParent, "scale_y", 0.5));
  ASSERT_TRUE(doc_set(*mc.d, scaledChild, "scale_x", 1.5));
  ASSERT_TRUE(doc_set(*mc.d, scaledChild, "scale_y", 1.2));
  ASSERT_TRUE(doc_write_number(*mc.d, scaledChild, "parent", scaledParent));
  mc.SyncShown();
  ASSERT_TRUE(doc_parent(*mc.d, scaledChild, 0));
  EXPECT_NEAR(doc_number(*mc.d, scaledChild, "scale_x", 0.0, 1.0), 3.0, 1e-5);
  EXPECT_NEAR(doc_number(*mc.d, scaledChild, "scale_y", 0.0, 1.0), 0.6, 1e-5);

  // 6. doc_extract skips locked layers instead of aborting the whole edit.
  const int lockedBg = doc_add(*mc.d, "shape", "rect");
  const int unlockedFg = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_set(*mc.d, lockedBg, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, lockedBg, "duration", 10.0));
  ASSERT_TRUE(doc_set(*mc.d, lockedBg, "lock", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, unlockedFg, "start", 5.0));
  ASSERT_TRUE(doc_set(*mc.d, unlockedFg, "duration", 5.0));
  ASSERT_TRUE(doc_work_is(*mc.d, 1.0, 3.0));
  ASSERT_TRUE(doc_extract(*mc.d));
  EXPECT_NEAR(doc_lasts(*mc.d, lockedBg), 10.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, unlockedFg, "start", 0.0, 0.0), 3.0, 1e-6);
}

TEST(TimelineInvariants, GroupTimeTrimConstrainsAllDescendantsAndStageVisibility) {
  MessyCompDoc mc;
  // Grandparent Group [2.0, 7.0), Parent Group [1.0, 6.0), Child Rect [0.0, 10.0).
  // Effective active window for Child is the intersection [2.0, 6.0).
  const int grandGrp = doc_add(*mc.d, "shape", "null");
  const int innerGrp = doc_add(*mc.d, "shape", "null");
  const int child = doc_add(*mc.d, "shape", "rect");
  ASSERT_GT(grandGrp, 0);
  ASSERT_GT(innerGrp, 0);
  ASSERT_GT(child, 0);
  ASSERT_TRUE(doc_set(*mc.d, grandGrp, "start", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, grandGrp, "duration", 5.0));
  ASSERT_TRUE(doc_set(*mc.d, innerGrp, "start", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, innerGrp, "duration", 5.0));
  ASSERT_TRUE(doc_set(*mc.d, child, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, child, "duration", 10.0));
  ASSERT_TRUE(doc_parent(*mc.d, innerGrp, grandGrp));
  ASSERT_TRUE(doc_parent(*mc.d, child, innerGrp));

  // Outside grandparent/parent group bounds -> inactive even though child's own
  // span [0, 10) covers these times.
  EXPECT_FALSE(doc_layer_active_at(*mc.d, child, 0.5));
  EXPECT_FALSE(doc_layer_active_at(*mc.d, child, 1.5));
  EXPECT_TRUE(doc_layer_active_at(*mc.d, child, 3.0));
  EXPECT_TRUE(doc_layer_active_at(*mc.d, child, 5.5));
  EXPECT_FALSE(doc_layer_active_at(*mc.d, child, 6.5));
  EXPECT_FALSE(doc_layer_active_at(*mc.d, child, 8.0));

  double effStart = 0.0, effLasts = 0.0;
  ASSERT_TRUE(doc_group_active_span(*mc.d, child, effStart, effLasts));
  EXPECT_NEAR(effStart, 2.0, 1e-6);
  EXPECT_NEAR(effLasts, 4.0, 1e-6);

  // Hiding an ancestor Group hides all descendants too.
  ASSERT_TRUE(doc_set(*mc.d, grandGrp, "visible", 0.0));
  EXPECT_FALSE(doc_layer_active_at(*mc.d, child, 3.0));
  EXPECT_FALSE(doc_group_active_span(*mc.d, child, effStart, effLasts));
  ASSERT_TRUE(doc_set(*mc.d, grandGrp, "visible", 1.0));
  EXPECT_TRUE(doc_layer_active_at(*mc.d, child, 3.0));

  // Each-mode Group trim constrains children identically.
  ASSERT_TRUE(doc_say(*mc.d, innerGrp, "group_apply", "each"));
  EXPECT_FALSE(doc_layer_active_at(*mc.d, child, 6.5));
  EXPECT_TRUE(doc_layer_active_at(*mc.d, child, 4.0));

  // Transform parenting to a non-Group shape does NOT trim the child's time.
  const int shapeParent = doc_add(*mc.d, "shape", "rect");
  const int shapeChild = doc_add(*mc.d, "shape", "circle");
  ASSERT_TRUE(doc_set(*mc.d, shapeParent, "start", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, shapeParent, "duration", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, shapeChild, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, shapeChild, "duration", 8.0));
  ASSERT_TRUE(doc_parent(*mc.d, shapeChild, shapeParent));
  EXPECT_TRUE(doc_layer_active_at(*mc.d, shapeChild, 0.5));
  EXPECT_TRUE(doc_layer_active_at(*mc.d, shapeChild, 6.0));
}

TEST(TimelineInvariants,
     NegativeSpeedSplitTrimStretchExtractGroupsAndNestedElements) {
  MessyCompDoc mc;

  // 1. Reversed video split adjusts the earlier half's `begin` by cutTail * |speed|
  //    while keeping the later half's `begin` untouched.
  const int rev = doc_add(*mc.d, "video", "");
  ASSERT_GT(rev, 0);
  ASSERT_TRUE(doc_set(*mc.d, rev, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, rev, "duration", 4.0));
  ASSERT_TRUE(doc_set(*mc.d, rev, "begin", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, rev, "speed", -2.0));
  const int revLater = doc_split(*mc.d, rev, 2.0);
  ASSERT_GT(revLater, 0);
  EXPECT_NEAR(doc_number(*mc.d, rev, "begin", 0.0, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, revLater, "begin", 0.0, 0.0), 1.0, 1e-6);

  // 2. Reversed video trim_end advances `begin` by cutTail * |speed|.
  ASSERT_TRUE(doc_set(*mc.d, revLater, "speed", -1.5));
  ASSERT_TRUE(doc_time_align(*mc.d, {revLater}, "trim_end", 3.0));
  EXPECT_NEAR(doc_lasts(*mc.d, revLater), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, revLater, "begin", 0.0, 0.0), 2.5, 1e-6);

  // 3. doc_time_stretch sign flip mirrors animated keyframes across clip span.
  const int flipped = doc_add(*mc.d, "shape", "rect");
  ASSERT_GT(flipped, 0);
  ASSERT_TRUE(doc_set(*mc.d, flipped, "start", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, flipped, "duration", 4.0));
  ASSERT_TRUE(doc_key(*mc.d, flipped, "x", 2.0, 10.0));
  ASSERT_TRUE(doc_key(*mc.d, flipped, "x", 3.0, 40.0));
  ASSERT_TRUE(doc_key(*mc.d, flipped, "x", 6.0, 90.0));
  ASSERT_TRUE(doc_time_stretch(*mc.d, flipped, -1.0, "start", 2.0));
  EXPECT_NEAR(doc_number(*mc.d, flipped, "x", 2.0, 0.0), 90.0, 1e-5);
  EXPECT_NEAR(doc_number(*mc.d, flipped, "x", 5.0, 0.0), 40.0, 1e-5);
  EXPECT_NEAR(doc_number(*mc.d, flipped, "x", 6.0, 0.0), 10.0, 1e-5);

  // 4. doc_extract splits groups with their children so the post-cut child
  //    stays parented to the post-cut group and remains active after the cut.
  const int grp = doc_add(*mc.d, "shape", "null");
  const int kid = doc_add(*mc.d, "shape", "circle");
  ASSERT_GT(grp, 0);
  ASSERT_GT(kid, 0);
  ASSERT_TRUE(doc_set(*mc.d, grp, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, grp, "duration", 10.0));
  ASSERT_TRUE(doc_set(*mc.d, kid, "start", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, kid, "duration", 8.0));
  ASSERT_TRUE(doc_parent(*mc.d, kid, grp));
  ASSERT_TRUE(doc_work_is(*mc.d, 3.0, 5.0));
  ASSERT_TRUE(doc_extract(*mc.d));
  // Original group & child remain before the cut [0, 3) / [1, 3).
  EXPECT_NEAR(doc_lasts(*mc.d, grp), 3.0, 1e-6);
  EXPECT_NEAR(doc_lasts(*mc.d, kid), 2.0, 1e-6);
  // Find the split-off post-cut circle child: it must be parented to a NEW
  // group starting at 3.0 (not the truncated original `grp`) and active at 5.0.
  int postKid = 0;
  for (int id : doc_layers(*mc.d)) {
    if (id != kid && doc_word(*mc.d, id, "shape") == "circle") {
      const int p = (int)std::lround(doc_number(*mc.d, id, "parent", 0.0, 0.0));
      if (p > 0 && p != grp && doc_word(*mc.d, p, "shape") == "null" &&
          std::fabs(doc_number(*mc.d, p, "start", 0.0, -1.0) - 3.0) < 1e-5) {
        postKid = id;
        break;
      }
    }
  }
  ASSERT_GT(postKid, 0);
  EXPECT_TRUE(doc_layer_active_at(*mc.d, postKid, 5.0));
  EXPECT_FALSE(doc_layer_active_at(*mc.d, postKid, 2.0));

  // 5. Multi-level nested Elements compose doc_element_now outermost-to-innermost.
  const int outerEl = doc_add(*mc.d, "shape", "null");
  const int innerEl = doc_add(*mc.d, "shape", "null");
  const int leaf = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_set(*mc.d, outerEl, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, outerEl, "duration", 4.0));
  ASSERT_TRUE(doc_set(*mc.d, outerEl, "element_length", 2.0));
  ASSERT_TRUE(doc_say(*mc.d, outerEl, "retime", "stretch"));
  ASSERT_TRUE(doc_set(*mc.d, innerEl, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, innerEl, "duration", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, innerEl, "element_length", 1.0));
  ASSERT_TRUE(doc_say(*mc.d, innerEl, "retime", "stretch"));
  ASSERT_TRUE(doc_parent(*mc.d, innerEl, outerEl));
  ASSERT_TRUE(doc_parent(*mc.d, leaf, innerEl));
  // At stage time 2.0: outer stretches [0,4]->[0,2] giving 1.0; inner stretches
  // [0,2]->[0,1] giving 0.5.
  EXPECT_NEAR(doc_element_now(*mc.d, leaf, 2.0), 0.5, 1e-6);
}

TEST(TimelineInvariants, BatchA_ElementsExposedEachAndAudioClock) {
  MessyCompDoc mc;
  ASSERT_NE(mc.d, nullptr);

  // 1. Element save -> doc_element_add -> doc_elements_follow round-trip.
  const int srcGrp = doc_add(*mc.d, "shape", "null");
  const int srcTxt = doc_add(*mc.d, "text", "Hello");
  const int srcRect = doc_add(*mc.d, "shape", "rect");
  ASSERT_GT(srcGrp, 0);
  ASSERT_GT(srcTxt, 0);
  ASSERT_GT(srcRect, 0);
  ASSERT_TRUE(doc_set(*mc.d, srcGrp, "x", 0.5));
  ASSERT_TRUE(doc_set(*mc.d, srcGrp, "y", 0.25));
  ASSERT_TRUE(doc_set(*mc.d, srcGrp, "z", 0.75));
  ASSERT_TRUE(doc_set(*mc.d, srcGrp, "duration", 3.5));
  ASSERT_TRUE(doc_parent(*mc.d, srcTxt, srcGrp));
  ASSERT_TRUE(doc_parent(*mc.d, srcRect, srcGrp));
  ASSERT_TRUE(doc_say(*mc.d, srcGrp, "group_links",
                      std::to_string(srcRect).c_str()));
  const std::string expSpec =
      "pub_1_text " + std::to_string(srcTxt) + " text Title";
  ASSERT_TRUE(doc_say(*mc.d, srcGrp, "exposed", expSpec.c_str()));

  const std::filesystem::path elemPath =
      std::filesystem::temp_directory_path() / "motolii_batch_a_elem.motolii";
  std::error_code ec;
  std::filesystem::remove(elemPath, ec);
  ASSERT_TRUE(doc_preset_save(*mc.d, srcGrp, elemPath.c_str(), true))
      << mc.d->error;

  const int inst = doc_element_add(*mc.d, elemPath.c_str(), 1.0);
  ASSERT_GT(inst, 0) << mc.d->error;
  EXPECT_NEAR(doc_number(*mc.d, inst, "x", 0.0, 9.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, inst, "y", 0.0, 9.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, inst, "z", 0.0, 9.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*mc.d, inst, "element_length", 0.0, 0.0), 3.5, 1e-6);
  // Check `exposed` and `group_links` were remapped to the pasted children.
  const auto instSlots = doc_exposed_slots(*mc.d, inst);
  ASSERT_EQ(instSlots.size(), 1u);
  EXPECT_NE(instSlots[0].child_layer, srcTxt);
  EXPECT_EQ(doc_word(*mc.d, instSlots[0].child_layer, "kind"), "text");
  const std::string instLinks = doc_word(*mc.d, inst, "group_links");
  EXPECT_FALSE(instLinks.empty());
  EXPECT_NE(std::atoi(instLinks.c_str()), srcRect);

  // Override text on the instance child, bump element file mtime, and follow.
  ASSERT_TRUE(doc_say(*mc.d, instSlots[0].child_layer, "text", "Custom"));
  const auto oldTime = std::filesystem::last_write_time(elemPath, ec);
  std::filesystem::last_write_time(elemPath, oldTime + std::chrono::seconds(5),
                                   ec);
  const int beforeCount = (int)doc_layers(*mc.d).size();
  EXPECT_EQ(doc_elements_follow(*mc.d), 1) << mc.d->error;
  EXPECT_EQ((int)doc_layers(*mc.d).size(), beforeCount);
  const auto afterSlots = doc_exposed_slots(*mc.d, inst);
  ASSERT_EQ(afterSlots.size(), 1u);
  EXPECT_EQ(doc_word(*mc.d, afterSlots[0].child_layer, "text"), "Custom");
  std::filesystem::remove(elemPath, ec);

  // 2. Unwritten word prop driven by Exposed control + Each-group word morph.
  const int g = doc_add(*mc.d, "shape", "null");
  const int c = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_parent(*mc.d, c, g));
  // Child `c` has never written `stroke`; expose `stroke` on `g` and override it.
  const std::string gExp = "pub_2_stroke " + std::to_string(c) + " stroke Stroke";
  ASSERT_TRUE(doc_say(*mc.d, g, "exposed", gExp.c_str()));
  ASSERT_TRUE(doc_say(*mc.d, g, "pub_2_stroke", "#ff0000"));
  EXPECT_EQ(doc_word_at(*mc.d, c, "stroke", 0.5), "#ff0000");

  // Unwritten `blend` driven by Each-group morph (~).
  ASSERT_TRUE(doc_say(*mc.d, g, "group_apply", "each"));
  ASSERT_TRUE(doc_say(*mc.d, g, "signals",
                      "blend ~ step multiply 1 1 wave sine 1 0"));
  EXPECT_EQ(doc_word_at(*mc.d, c, "blend", 0.5), "multiply");

  // 3. Exposed numeric + Each-group signal precedence: Exposed feeds base,
  //    Each signal modulates on top instead of being clobbered.
  const std::string gExp2 =
      gExp + "\npub_2_round " + std::to_string(c) + " round Round";
  ASSERT_TRUE(doc_say(*mc.d, g, "exposed", gExp2.c_str()));
  ASSERT_TRUE(doc_set(*mc.d, g, "pub_2_round", 0.2));
  ASSERT_TRUE(doc_say(*mc.d, g, "signals",
                      "round + 0.1 0.1 wave sine 1 0"));
  EXPECT_NEAR(doc_number(*mc.d, c, "round", 0.5, 0.0), 0.3, 1e-5);

  // 4. Per-layer doc_shown_of isolates colliding pub_2_* slots + cycle guard.
  const int g2 = doc_add(*mc.d, "shape", "null");
  const int c2 = doc_add(*mc.d, "shape", "rect");
  ASSERT_TRUE(doc_parent(*mc.d, c2, g2));
  const std::string g2Exp =
      "pub_2_round " + std::to_string(c2) + " x CustomX";
  ASSERT_TRUE(doc_say(*mc.d, g2, "exposed", g2Exp.c_str()));
  const DocShown* s1 = doc_shown_of(*mc.d, g, "pub_2_round");
  ASSERT_NE(s1, nullptr);
  const std::string s1Label = s1->label;
  const DocShown* s2 = doc_shown_of(*mc.d, g2, "pub_2_round");
  ASSERT_NE(s2, nullptr);
  EXPECT_EQ(s1Label, "Round");
  EXPECT_STREQ(s2->label, "CustomX");
  // Self-referential exposed cycle must not overflow the stack.
  const std::string cyc = "pub_loop " + std::to_string(g2) + " pub_loop Loop";
  ASSERT_TRUE(doc_say(*mc.d, g2, "exposed", cyc.c_str()));
  EXPECT_EQ(doc_shown_of(*mc.d, g2, "pub_loop"), nullptr);
  EXPECT_FALSE(doc_knows(*mc.d, g2, "pub_loop"));

  // 5. Unified doc_audio_sample_time: group trim, negative speed, time_remap.
  const int audGrp = doc_add(*mc.d, "shape", "null");
  const int vid = doc_add(*mc.d, "video", "dummy.mp4");
  ASSERT_TRUE(doc_set(*mc.d, audGrp, "start", 1.0));
  ASSERT_TRUE(doc_set(*mc.d, audGrp, "duration", 3.0));
  ASSERT_TRUE(doc_set(*mc.d, vid, "start", 0.0));
  ASSERT_TRUE(doc_set(*mc.d, vid, "duration", 6.0));
  ASSERT_TRUE(doc_set(*mc.d, vid, "begin", 2.0));
  ASSERT_TRUE(doc_set(*mc.d, vid, "speed", -0.5));
  ASSERT_TRUE(doc_parent(*mc.d, vid, audGrp));
  double sec = -1.0, vol = -1.0;
  // Outside group trim [1, 4) -> inactive.
  EXPECT_FALSE(doc_audio_sample_time(*mc.d, vid, 0.5, &sec, &vol));
  // Inside [1, 4) at t=2.0 with speed=-0.5, begin=2.0, start=0, lasts=6:
  // own = 2.0 + (6.0 - 2.0) * 0.5 = 4.0.
  EXPECT_TRUE(doc_audio_sample_time(*mc.d, vid, 2.0, &sec, &vol));
  EXPECT_NEAR(sec, 4.0, 1e-6);
  // With time_remap, time_remap overrides speed/begin directly.
  ASSERT_TRUE(doc_key(*mc.d, vid, "time_remap", 1.0, 10.0));
  ASSERT_TRUE(doc_key(*mc.d, vid, "time_remap", 3.0, 14.0));
  EXPECT_TRUE(doc_audio_sample_time(*mc.d, vid, 2.0, &sec, &vol));
  EXPECT_NEAR(sec, 12.0, 1e-6);
}

TEST(TimelineInvariants, DynamicKindsSchemaContractAndActiveEnvironment) {
  MessyCompDoc mc;
  // 1. Dynamically exercise EVERY entry in engine/document/kinds.h across every
  //    kind it declares: zero hardcoded property lists.
  std::map<std::string, int> layerByKind;
  layerByKind["stage"] = 0;
  layerByKind["video"] = doc_add(*mc.d, "video", "");
  layerByKind["image"] = doc_add(*mc.d, "image", "");
  layerByKind["text"] = doc_add(*mc.d, "text", "");
  layerByKind["solid"] = doc_add(*mc.d, "solid", "cube");
  layerByKind["shape"] = doc_add(*mc.d, "shape", "rect");
  layerByKind["camera"] = doc_add(*mc.d, "camera", "");
  layerByKind["light"] = doc_add(*mc.d, "light", "sun");
  layerByKind["environment"] = doc_add(*mc.d, "environment", "lightroom");
  for (const auto& [k, id] : layerByKind) {
    if (k != "stage") ASSERT_GT(id, 0) << "failed to add kind=" << k;
  }

  for (const DocValue& dv : doc_values) {
    std::istringstream ks(dv.kinds);
    std::string kind;
    while (ks >> kind) {
      auto it = layerByKind.find(kind);
      ASSERT_NE(it, layerByKind.end()) << "unknown kind in kinds.h: " << kind;
      const int id = it->second;
      EXPECT_TRUE(doc_knows(*mc.d, id, dv.name))
          << "doc_knows rejected " << kind << "." << dv.name;

      if (dv.moves && dv.words != nullptr) {
        // Keyframeable word property (e.g. text) must accept word keyframes and
        // step cleanly across t=0 -> t=1 -> t=2.
        ASSERT_TRUE(doc_key_word(*mc.d, id, dv.name, 0.0, "Alpha", "step"))
            << "doc_key_word failed for " << kind << "." << dv.name << ": "
            << mc.d->error;
        ASSERT_TRUE(doc_key_word(*mc.d, id, dv.name, 2.0, "Beta", "step"))
            << "doc_key_word failed for " << kind << "." << dv.name << ": "
            << mc.d->error;
        EXPECT_EQ(doc_word_at(*mc.d, id, dv.name, 0.0), "Alpha");
        EXPECT_EQ(doc_word_at(*mc.d, id, dv.name, 1.0), "Alpha");
        EXPECT_EQ(doc_word_at(*mc.d, id, dv.name, 2.0), "Beta");
      } else if (dv.moves) {
        // Keyframeable numeric property must accept _loop & _mod_amount and
        // interpolate cleanly across t=0 -> t=1 -> t=2.
        const std::string loopProp = std::string(dv.name) + "_loop";
        const std::string modProp = std::string(dv.name) + "_mod_amount";
        EXPECT_TRUE(doc_knows(*mc.d, id, loopProp.c_str()))
            << "missing _loop support for " << kind << "." << dv.name;
        EXPECT_TRUE(doc_knows(*mc.d, id, modProp.c_str()))
            << "missing _mod_amount support for " << kind << "." << dv.name;

        const DocShown* sh = doc_shown_of(*mc.d, id, dv.name);
        const bool isLayerRef = sh && sh->look && std::string(sh->look) == "thing";
        const double span = std::min(10.0, dv.high - dv.low);
        const double v0 = isLayerRef ? 0.0 : (dv.low + span * 0.25);
        const double v1 =
            isLayerRef ? (double)layerByKind["shape"] : (dv.low + span * 0.75);
        ASSERT_TRUE(doc_key(*mc.d, id, dv.name, 0.0, v0))
            << "doc_key failed for " << kind << "." << dv.name << ": "
            << mc.d->error;
        ASSERT_TRUE(doc_key(*mc.d, id, dv.name, 2.0, v1))
            << "doc_key failed for " << kind << "." << dv.name << ": "
            << mc.d->error;
        EXPECT_NEAR(doc_number(*mc.d, id, dv.name, 0.0, -999999.0), v0, 1e-4)
            << kind << "." << dv.name << " @ t=0";
        if (!isLayerRef) {
          EXPECT_NEAR(doc_number(*mc.d, id, dv.name, 1.0, -999999.0),
                      0.5 * (v0 + v1), 1e-4)
              << kind << "." << dv.name << " @ t=1 (must not stick to t=0)";
        }
        EXPECT_NEAR(doc_number(*mc.d, id, dv.name, 2.0, -999999.0), v1, 1e-4)
            << kind << "." << dv.name << " @ t=2";
      } else if (dv.words != nullptr && dv.words[0] != '\0') {
        std::istringstream ws(dv.words);
        std::vector<std::string> toks;
        for (std::string tok; ws >> tok;) toks.push_back(tok);
        for (const std::string& tok : toks) {
          EXPECT_TRUE(
              doc_knows(*mc.d, id, dv.name, nullptr, tok.c_str(), false))
              << "doc_knows rejected valid enum " << kind << "." << dv.name
              << "=" << tok;
        }
        EXPECT_FALSE(doc_knows(*mc.d, id, dv.name, nullptr,
                               "__invalid_motolii_enum__", false))
            << "doc_knows accepted invalid enum for " << kind << "." << dv.name;
      }
    }
  }

  // 2. Active Environment SSOT invariant: active visible in-range environment
  //    layer overrides Stage (layer 0); hidden or out-of-range falls back to 0.
  MessyCompDoc mcEnv;
  const int env = doc_add(*mcEnv.d, "environment", "lightroom");
  ASSERT_GT(env, 0);
  ASSERT_TRUE(doc_say(*mcEnv.d, 0, "background", "111111"));
  ASSERT_TRUE(doc_say(*mcEnv.d, 0, "tone_mapping", "pbr_neutral"));
  ASSERT_TRUE(doc_set(*mcEnv.d, 0, "environment", 1.0));
  ASSERT_TRUE(doc_set(*mcEnv.d, env, "start", 1.0));
  ASSERT_TRUE(doc_set(*mcEnv.d, env, "duration", 3.0));
  ASSERT_TRUE(doc_say(*mcEnv.d, env, "background", "222222"));
  ASSERT_TRUE(doc_say(*mcEnv.d, env, "tone_mapping", "agx"));
  ASSERT_TRUE(doc_key(*mcEnv.d, env, "environment", 1.0, 0.2));
  ASSERT_TRUE(doc_key(*mcEnv.d, env, "environment", 3.0, 0.8));

  EXPECT_EQ(doc_active_environment(*mcEnv.d, 0.5), 0);
  EXPECT_EQ(doc_env_word(*mcEnv.d, "background", 0.5), "111111");
  EXPECT_EQ(doc_env_word(*mcEnv.d, "tone_mapping", 0.5), "pbr_neutral");
  EXPECT_NEAR(doc_env_number(*mcEnv.d, "environment", 0.5, 1.0), 1.0, 1e-5);

  EXPECT_EQ(doc_active_environment(*mcEnv.d, 2.0), env);
  EXPECT_EQ(doc_env_word(*mcEnv.d, "background", 2.0), "222222");
  EXPECT_EQ(doc_env_word(*mcEnv.d, "tone_mapping", 2.0), "agx");
  EXPECT_NEAR(doc_env_number(*mcEnv.d, "environment", 2.0, 1.0), 0.5, 1e-4);

  // Hiding the environment layer falls back cleanly to Stage (0).
  ASSERT_TRUE(doc_set(*mcEnv.d, env, "visible", 0.0));
  EXPECT_EQ(doc_active_environment(*mcEnv.d, 2.0), 0);
  EXPECT_EQ(doc_env_word(*mcEnv.d, "background", 2.0), "111111");
  ASSERT_TRUE(doc_set(*mcEnv.d, env, "visible", 1.0));
  EXPECT_EQ(doc_active_environment(*mcEnv.d, 2.0), env);
}

TEST(TimelineInvariants, GroupClipToBelowAndGroupAsMatteSource) {
  const auto prevCwd = std::filesystem::current_path();
  for (std::filesystem::path p = prevCwd; !p.empty(); p = p.parent_path()) {
    if (std::filesystem::exists(p / "engine/out/filament_webgpu/flat.filamat")) {
      std::filesystem::current_path(p / "engine/out/filament_webgpu");
      break;
    }
    if (std::filesystem::exists(p / "out/filament_webgpu/flat.filamat")) {
      std::filesystem::current_path(p / "out/filament_webgpu");
      break;
    }
    if (!p.has_parent_path() || p == p.parent_path()) break;
  }
  Stage stage = open_stage(320, 180);
  ASSERT_NE(stage.engine, nullptr);
  Doc* d = doc_open(stage, ":memory:");
  ASSERT_NE(d, nullptr);

  // Case 1: Group (Null) with `clip = 1` clips all child layers to the layer
  // directly below the group (skipping its own children in `lie`).
  const int maskShape = doc_add(*d, "shape", "rect");
  ASSERT_GT(maskShape, 0) << d->error;
  const int childA = doc_add(*d, "shape", "rect");
  ASSERT_GT(childA, 0) << d->error;
  const int childB = doc_add(*d, "shape", "rect");
  ASSERT_GT(childB, 0) << d->error;
  const int grp = doc_add(*d, "shape", "null");
  ASSERT_GT(grp, 0) << d->error;
  ASSERT_TRUE(doc_set(*d, maskShape, "scale_x", 0.5)) << d->error;
  ASSERT_TRUE(doc_set(*d, childA, "scale_x", 2.0)) << d->error;
  ASSERT_TRUE(doc_set(*d, childB, "scale_x", 2.0)) << d->error;
  ASSERT_TRUE(doc_say(*d, childA, "fill", "ff2222")) << d->error;
  ASSERT_TRUE(doc_say(*d, childB, "fill", "22ff22")) << d->error;
  ASSERT_TRUE(doc_parent(*d, childA, grp)) << d->error;
  ASSERT_TRUE(doc_parent(*d, childB, grp)) << d->error;
  ASSERT_TRUE(doc_set(*d, grp, "clip", 1.0)) << d->error;
  ASSERT_TRUE(doc_match(*d)) << d->error;
  doc_evaluate(*d, 0.0);
  EXPECT_EQ(d->on_stage.cuts[childA].from, maskShape);
  EXPECT_GE(d->on_stage.cuts[childA].matte, 0);
  EXPECT_EQ(d->on_stage.cuts[childB].from, maskShape);
  EXPECT_GE(d->on_stage.cuts[childB].matte, 0);

  // Case 2: Group (Null) used as the matte source (`clip = 1` on layer above).
  ASSERT_TRUE(doc_set(*d, grp, "clip", 0.0)) << d->error;
  const int clippedAbove = doc_add(*d, "shape", "rect");
  ASSERT_TRUE(doc_set(*d, clippedAbove, "scale_x", 2.0)) << d->error;
  ASSERT_TRUE(doc_set(*d, clippedAbove, "clip", 1.0)) << d->error;
  ASSERT_TRUE(doc_match(*d)) << d->error;
  doc_evaluate(*d, 0.0);
  EXPECT_EQ(d->on_stage.cuts[clippedAbove].from, grp);
  EXPECT_GE(d->on_stage.cuts[clippedAbove].matte, 0);
  // Both children of `grp` must be added into the single matte slot's scene.
  const int slot = d->on_stage.cuts[clippedAbove].matte;
  ASSERT_LT(slot, (int)stage.mattes.size());
  filament::Scene* msc = stage.mattes[(size_t)slot].scene;
  ASSERT_NE(msc, nullptr);
  int matteShapes = 0;
  for (const Stage::Renderable& r : stage.renderables) {
    if (r.matte && stage_scene_has(msc, r.thing)) ++matteShapes;
  }
  EXPECT_EQ(matteShapes, 2);

  // Case 3: `group_mask = "mask"` uses the topmost child to mask the rest.
  ASSERT_TRUE(doc_set(*d, clippedAbove, "clip", 0.0)) << d->error;
  ASSERT_TRUE(doc_say(*d, grp, "group_mask", "mask")) << d->error;
  doc_evaluate(*d, 0.0);
  EXPECT_EQ(d->on_stage.cuts[childA].from, childB);
  EXPECT_GE(d->on_stage.cuts[childA].matte, 0);
  EXPECT_EQ(d->on_stage.cuts[childB].from, 0);

  doc_teardown(*d);
  doc_close_file(*d);
  delete d;
  close_stage(stage);
  std::error_code ec;
  std::filesystem::current_path(prevCwd, ec);
}

TEST(TimelineInvariants, AuditPolice_HalfFrameStretchReverseAndGroupAlign) {
  MessyCompDoc mc;
  Doc& d = *mc.d;
  ASSERT_TRUE(doc_set(d, 0, "frame_rate", 30.0));
  const int l = doc_add(d, "shape", "rect");
  ASSERT_GT(l, 0);

  // 1. Half-frame boundary (0.5 / 30s) must resolve onto the existing key without zombie duplicates.
  const double halfFrame = 0.5 / 30.0;
  ASSERT_TRUE(doc_key(d, l, "x", 1.0, 0.1));
  ASSERT_TRUE(doc_key(d, l, "x", 1.0 + halfFrame, 0.5));
  EXPECT_EQ(doc_keys_of(d, l, "x").at.size(), 1u);
  EXPECT_NEAR(doc_number(d, l, "x", 1.0, 0.0), 0.5, 1e-6);

  // 2. doc_time_stretch 0-clamp keeps keyframes shifted into [0, newEnd] instead of negative drift.
  ASSERT_TRUE(doc_set(d, l, "start", 1.0));
  ASSERT_TRUE(doc_set(d, l, "duration", 2.0));
  ASSERT_TRUE(doc_unkey(d, l, "x", 1.0));
  ASSERT_TRUE(doc_key(d, l, "x", 1.0, 0.0));
  ASSERT_TRUE(doc_key(d, l, "x", 2.0, 1.0));
  ASSERT_TRUE(doc_time_stretch(d, l, 0.5, "end", 3.0)) << d.error;
  EXPECT_NEAR(doc_number(d, l, "start", 0.0, 0.0), 0.0, 1e-6);
  const auto clampedKeys = doc_keys_of(d, l, "x");
  ASSERT_EQ(clampedKeys.at.size(), 2u);
  EXPECT_GE(clampedKeys.at[0], -1e-6);
  EXPECT_NEAR(clampedKeys.at[0], 0.0, 1e-6);
  EXPECT_NEAR(clampedKeys.at[1], 2.0, 1e-6);

  // 3. Negative-speed stretch reverses keyframes and mirrors segment Bezier easing onto the new leading key.
  const int rev = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_set(d, rev, "start", 0.0));
  ASSERT_TRUE(doc_set(d, rev, "duration", 2.0));
  ASSERT_TRUE(doc_key(d, rev, "x", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, rev, "x", 2.0, 1.0));
  ASSERT_TRUE(doc_easing(d, rev, "x", 0.0, "bezier 0.2 0.8 0.4 0.9"));
  ASSERT_TRUE(doc_time_stretch(d, rev, -1.0, "start", 0.0)) << d.error;
  const auto rk = doc_keys_of(d, rev, "x");
  ASSERT_EQ(rk.at.size(), 2u);
  EXPECT_NEAR(rk.value[0], 1.0, 1e-6);
  EXPECT_NEAR(rk.value[1], 0.0, 1e-6);
  // Mirrored cubic-bezier(1-x2, 1-y2, 1-x1, 1-y1) = (0.6, 0.1, 0.8, 0.2) on leading key 0.
  EXPECT_EQ(rk.interp[0].kind, Interp::Bezier);
  EXPECT_NEAR(rk.interp[0].p[0], 0.6, 1e-3);
  EXPECT_NEAR(rk.interp[0].p[1], 0.1, 1e-3);
  EXPECT_NEAR(rk.interp[0].p[2], 0.8, 1e-3);
  EXPECT_NEAR(rk.interp[0].p[3], 0.2, 1e-3);

  // 4. doc_time_align on a Group shifts unlocked children and skips locked children without rolling back.
  const int grp = doc_add(d, "shape", "null");
  const int child = doc_add(d, "shape", "rect");
  const int lockedChild = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_set(d, grp, "start", 0.0));
  ASSERT_TRUE(doc_set(d, grp, "duration", 2.0));
  ASSERT_TRUE(doc_set(d, child, "start", 0.5));
  ASSERT_TRUE(doc_set(d, child, "duration", 1.0));
  ASSERT_TRUE(doc_set(d, lockedChild, "start", 0.5));
  ASSERT_TRUE(doc_set(d, lockedChild, "duration", 1.0));
  ASSERT_TRUE(doc_parent(d, child, grp));
  ASSERT_TRUE(doc_parent(d, lockedChild, grp));
  ASSERT_TRUE(doc_set(d, lockedChild, "lock", 1.0));
  ASSERT_TRUE(doc_time_align(d, {grp}, "playhead", 3.0)) << d.error;
  EXPECT_NEAR(doc_number(d, grp, "start", 0.0, 0.0), 3.0, 1e-6);
  EXPECT_NEAR(doc_number(d, child, "start", 0.0, 0.0), 3.5, 1e-6);
  EXPECT_NEAR(doc_number(d, lockedChild, "start", 0.0, 0.0), 0.5, 1e-6);
}

TEST(TimelineInvariants, AuditPolice_SignalsBaseLetGoAndLiveHoldParity) {
  MessyCompDoc mc;
  Doc& d = *mc.d;
  const int grp = doc_add(d, "shape", "null");
  const int child = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_parent(d, child, grp));

  // 1. doc_let_go preserves keyframes on _mod_* and pub_* properties.
  const std::string exposed = "pub_x " + std::to_string(child) + " x X";
  ASSERT_TRUE(doc_say(d, grp, "exposed", exposed.c_str()));
  ASSERT_TRUE(doc_key(d, grp, "pub_x", 0.0, 0.1));
  ASSERT_TRUE(doc_key(d, grp, "pub_x", 1.0, 0.9));
  ASSERT_TRUE(doc_key(d, grp, "x_mod_amount", 0.0, 0.2));
  ASSERT_TRUE(doc_key(d, grp, "x_mod_amount", 1.0, 0.8));
  ASSERT_TRUE(doc_hold(d, grp));
  ASSERT_TRUE(doc_carry(d, "pub_x", 0.4, 0.0));
  ASSERT_TRUE(doc_carry(d, "x_mod_amount", 0.5, 0.0));
  ASSERT_TRUE(doc_let_go(d, true)) << d.error;
  EXPECT_EQ(doc_keys_of(d, grp, "pub_x").at.size(), 2u);
  EXPECT_EQ(doc_keys_of(d, grp, "x_mod_amount").at.size(), 2u);

  // 2. doc_key_here / doc_put / doc_unkey / doc_stay never bake active signal offset into Base(t).
  const int sig = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_set(d, sig, "x", 0.25));
  // Constant +0.5 signal via wave sine with lo=0.5 hi=0.5.
  ASSERT_TRUE(doc_say(d, sig, "signals", "x + 0.5 0.5 wave sine 1 0 0"));
  EXPECT_NEAR(doc_number(d, sig, "x", 0.0, 0.0), 0.75, 1e-6);
  EXPECT_NEAR(doc_base_number(d, sig, "x", 0.0, 0.0), 0.25, 1e-6);
  ASSERT_TRUE(doc_key_here(d, sig, "x", 0.0));
  EXPECT_NEAR(doc_base_number(d, sig, "x", 0.0, 0.0), 0.25, 1e-6);
  EXPECT_NEAR(doc_number(d, sig, "x", 0.0, 0.0), 0.75, 1e-6);
  ASSERT_TRUE(doc_put(d, sig, "x", 1.0, 0.4));
  ASSERT_TRUE(doc_unkey(d, sig, "x", 1.0));
  EXPECT_NEAR(doc_base_number(d, sig, "x", 0.0, 0.0), 0.25, 1e-6);
  ASSERT_TRUE(doc_stay(d, sig, "x", 0.0));
  EXPECT_NEAR(doc_base_number(d, sig, "x", 0.0, 0.0), 0.25, 1e-6);
  EXPECT_NEAR(doc_number(d, sig, "x", 0.0, 0.0), 0.75, 1e-6);

  // 3. Live drag on a child with exposed pub_* slot matches committed evaluation (no early bypass).
  ASSERT_TRUE(doc_set(d, grp, "pub_x", 0.6));
  ASSERT_TRUE(doc_set(d, child, "x", 0.1));
  const double committed = doc_number(d, child, "x", 0.0, 0.0);
  ASSERT_TRUE(doc_hold(d, child));
  ASSERT_TRUE(doc_carry(d, "x", 0.1, 0.0));
  const double held = doc_number(d, child, "x", 0.0, 0.0);
  EXPECT_NEAR(held, committed, 1e-6);
  EXPECT_NEAR(held, 0.6, 1e-6);
  ASSERT_TRUE(doc_let_go(d, false));
}

}  // namespace
}  // namespace motolii
