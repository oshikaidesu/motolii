// Unit tests for Option A in-memory drag overlays (DocHeld multi-bar + keyframe
// time remapping) and SQLite write-free live evaluation.

#include <gtest/gtest.h>
#include <sqlite3.h>

#include <cmath>
#include <vector>

#include "document/document.h"
#include "document/edit/easings_put.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/undo.h"

namespace motolii {
namespace {

class HeldDoc {
 public:
  HeldDoc() : d(new Doc) {
    sqlite3_open(":memory:", &d->file);
    sqlite3_exec(
        d->file,
        "create table keyframe(layer integer, name text, at numeric, "
        "value, easing text, primary key(layer, name, at)) without rowid;"
        "create table easing(name text primary key, expression text) without "
        "rowid;"
        "create table undo_step(n integer primary key, change blob, undone "
        "integer default 0, made real);"
        "create table layer(id integer primary key autoincrement);",
        nullptr, nullptr, nullptr);
  }

  void AddLayer(int id, const char* kind = "shape", double start = 0.0,
                int parent = 0) {
    Say(id, "kind", kind);
    Put(id, "start", 0.0, start);
    if (parent > 0) Put(id, "parent", 0.0, (double)parent);
  }

  void Say(int id, const char* name, const char* word) {
    char* sql = sqlite3_mprintf(
        "insert or replace into keyframe(layer, name, at, value) "
        "values(%d, %Q, 0.0, %Q)",
        id, name, word);
    sqlite3_exec(d->file, sql, nullptr, nullptr, nullptr);
    sqlite3_free(sql);
    doc_forget(*d);
  }

  void Put(int id, const char* name, double at, double value) {
    char* sql = sqlite3_mprintf(
        "insert or replace into keyframe(layer, name, at, value) "
        "values(%d, %Q, %!.17g, %!.17g)",
        id, name, at, value);
    sqlite3_exec(d->file, sql, nullptr, nullptr, nullptr);
    sqlite3_free(sql);
    doc_forget(*d);
  }

  Doc* d;
};

TEST(HoldOverlay, MultiBarShiftMovesStartsAndKeyframesInMemoryWithoutSqliteWrites) {
  HeldDoc h;
  h.AddLayer(1, "shape", 1.0);
  h.Put(1, "x", 1.0, 0.0);
  h.Put(1, "x", 2.0, 10.0);

  h.AddLayer(2, "shape", 2.0);
  h.Put(2, "x", 2.0, 20.0);
  h.Put(2, "x", 4.0, 40.0);

  // Layer 3 is untouched.
  h.AddLayer(3, "shape", 0.5);
  h.Put(3, "x", 0.0, 5.0);

  // Warm value cache before drag.
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 1.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 3.0, 0.0), 30.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "x", 0.0, 0.0), 5.0, 1e-6);

  const int changes_before = sqlite3_total_changes(h.d->file);

  ASSERT_TRUE(doc_hold_bars(*h.d, {1, 2}));
  ASSERT_TRUE(doc_carry(*h.d, "bar", 1.0, 0.0));

  // Zero SQLite writes occurred during the drag!
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);

  // Starts shifted in memory.
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 2.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "start", 0.0, 0.0), 3.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "start", 0.0, 0.0), 0.5, 1e-6);

  // Animated keyframes shifted in memory by +1.0s!
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 2.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 4.0, 0.0), 30.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "x", 0.0, 0.0), 5.0, 1e-6);

  // Clamps so no member goes below 0.0s (layer 1 starts at 1.0s -> min delta -1.0s).
  ASSERT_TRUE(doc_carry(*h.d, "bar", -5.0, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "start", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);

  // Cancel restores immediately with zero SQLite writes.
  ASSERT_TRUE(doc_let_go(*h.d, false));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 1.5, 0.0), 5.0, 1e-6);
}

TEST(HoldOverlay, KeyframeRemapEvaluatesInMemoryWithPropertyScoping) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.Put(1, "x", 0.0, 0.0);
  h.Put(1, "x", 1.0, 10.0);
  h.Put(1, "y", 0.0, 0.0);
  h.Put(1, "y", 1.0, 100.0);

  // Warm cache.
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "y", 0.5, 0.0), 50.0, 1e-6);

  const int changes_before = sqlite3_total_changes(h.d->file);

  // Move only property `x`'s keyframe at 1.0s -> 2.0s in memory.
  ASSERT_TRUE(doc_carry_keys(*h.d, "1|x|1.000000:2.000000"));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);

  // `x` is now interpolated over [0.0, 2.0], so at 1.0s it is 5.0; `y` is untouched (100.0 at 1.0s).
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 1.0, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "y", 1.0, 0.0), 100.0, 1e-6);

  // Move all animated properties at 1.0s -> 2.0s (empty property filter).
  ASSERT_TRUE(doc_carry_keys(*h.d, "1||1.000000:2.000000"));
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 1.0, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "y", 1.0, 0.0), 50.0, 1e-6);

  // Clearing overlay restores original curve immediately.
  ASSERT_TRUE(doc_carry_keys(*h.d, ""));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 1.0, 0.0), 10.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "y", 1.0, 0.0), 100.0, 1e-6);
}

TEST(HoldOverlay, TargetedCachePreservesUntouchedLayers) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.Put(1, "x", 0.0, 1.0);
  h.AddLayer(2, "shape", 0.0);
  h.Put(2, "x", 0.0, 2.0);

  // Warm CoreDocument for both layers.
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 2.0, 1e-6);
  ASSERT_TRUE(h.d->core.has_layer(1));
  ASSERT_TRUE(h.d->core.has_layer(2));
  const uint64_t scans_before = h.d->dag_state.sql_scans;

  // Scoped single-layer reload refreshes layer 1 without full-scanning layer 2.
  sqlite3_exec(h.d->file,
               "update keyframe set value = 9.0 where layer = 1 and name = 'x'",
               nullptr, nullptr, nullptr);
  doc_forget_keys(*h.d, 1);
  EXPECT_EQ(h.d->dag_state.sql_scans, scans_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 9.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 2.0, 1e-6);
}

TEST(HoldOverlay, UnkeyResolvesOffGridAndFloatDriftedTimestampsWithoutDuplicating) {
  HeldDoc h;
  h.AddLayer(1, "camera", 0.0);
  // Real t=0 keyframe has easing='Linear' (via doc_key); second key simulates
  // ±1e7 float drift or off-grid timestamp (e.g. 50/60 + 0.001s).
  ASSERT_TRUE(doc_key(*h.d, 1, "x", 0.0, 0.0));
  h.Put(1, "x", 50.0 / 60.0 + 0.001, 5.0);
  ASSERT_EQ(doc_keys(*h.d, 1, "x"), 2);

  // Moving from frame-rounded 50/60 to 80/60 must remove the drifted key and not duplicate.
  ASSERT_TRUE(doc_unkey(*h.d, 1, "x", 50.0 / 60.0));
  ASSERT_TRUE(doc_key(*h.d, 1, "x", 80.0 / 60.0, 5.0));
  EXPECT_EQ(doc_keys(*h.d, 1, "x"), 2);
  EXPECT_EQ(doc_keys(*h.d, 1, "x", 80.0 / 60.0), 1);
}

TEST(HoldOverlay, PrefixedStrokeWidthCarriesInMemoryAndRecognizesMakingProps) {
  EXPECT_EQ(doc_prop_base("a1b2c3:stroke_width"), "stroke_width");
  EXPECT_FALSE(doc_is_making("stroke_width"));
  EXPECT_FALSE(doc_is_making("a1b2c3:stroke_width"));
  EXPECT_TRUE(doc_is_making("dash"));
  EXPECT_TRUE(doc_is_making("a1b2c3:dash"));

  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.Put(1, "stroke_width", 0.0, 4.0);
  sqlite3_exec(h.d->file,
               "insert into keyframe(layer, name, at, value) values "
               "(1, 'strokes', 0.0, 'a1b2c3:');"
               "insert into keyframe(layer, name, at, value) values "
               "(1, 'a1b2c3:stroke', 0.0, 'ffffff');"
               "insert into keyframe(layer, name, at, value) values "
               "(1, 'a1b2c3:stroke_width', 0.0, 8.0);",
               nullptr, nullptr, nullptr);
  doc_forget(*h.d);

  const long changes_before = sqlite3_total_changes(h.d->file);
  ASSERT_TRUE(doc_hold(*h.d, 1));
  ASSERT_TRUE(doc_carry(*h.d, "stroke_width", 12.0, 0.0));
  ASSERT_TRUE(doc_carry(*h.d, "a1b2c3:stroke_width", 18.0, 0.0));
  // Live drag updates in-memory evaluation without touching SQLite.
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "stroke_width", 0.0, 0.0), 12.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "a1b2c3:stroke_width", 0.0, 0.0), 18.0, 1e-6);

  // Cancel restores both original values cleanly.
  ASSERT_TRUE(doc_let_go(*h.d, false));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "stroke_width", 0.0, 0.0), 4.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "a1b2c3:stroke_width", 0.0, 0.0), 8.0, 1e-6);
}

TEST(HoldOverlay, AutoBuildDepsTracksReadsAndCarryWordWritesZeroSqlite) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  sqlite3_exec(h.d->file,
               "insert into keyframe(layer, name, at, value) values "
               "(1, 'fill', 0.0, 'ff0000');"
               "insert into keyframe(layer, name, at, value) values "
               "(1, 'custom_build_prop', 0.0, 7.0);",
               nullptr, nullptr, nullptr);
  doc_forget(*h.d);

  // Simulate build_layer reading arbitrary properties (including an unlisted one).
  DocShownLayer built;
  {
    DocBuildTrackScope scope(h.d->build_track, 1, &built.deps);
    EXPECT_EQ(doc_word(*h.d, 1, "fill"), "ff0000");
    EXPECT_NEAR(doc_number(*h.d, 1, "custom_build_prop", 0.0, 0.0), 7.0, 1e-6);
    {
      DocBuildTrackPause pause(h.d->build_track);
      (void)doc_number(*h.d, 1, "stroke_width", 0.0, 0.0);
    }
  }
  h.d->on_stage.shown[1] = built;

  // Recorded properties automatically require rebuild; unrecorded/paused ones do not.
  EXPECT_TRUE(doc_needs_match_for(*h.d, 1, "fill"));
  EXPECT_TRUE(doc_needs_match_for(*h.d, 1, "custom_build_prop"));
  EXPECT_FALSE(doc_needs_match_for(*h.d, 1, "stroke_width"));
  EXPECT_FALSE(doc_needs_match_for(*h.d, 1, "x"));

  // Word/color drag via doc_carry_word performs zero SQLite writes until let_go.
  const long changes_before = sqlite3_total_changes(h.d->file);
  ASSERT_TRUE(doc_hold(*h.d, 1));
  ASSERT_TRUE(doc_carry_word(*h.d, "fill", "00ff00"));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_EQ(doc_word(*h.d, 1, "fill"), "00ff00");

  // Cancel reverts cleanly without touching SQLite.
  ASSERT_TRUE(doc_let_go(*h.d, false));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_EQ(doc_word(*h.d, 1, "fill"), "ff0000");
}

TEST(HoldOverlay, BarRightShiftPreservesOpenEndedSpanAndExtendsFullWorkArea) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.d->on_stage.shown[1] = DocShownLayer{};
  ASSERT_TRUE(doc_work_is(*h.d, 0.0, 8.0));

  // Shift an open-ended layer (no explicit duration, default comp = 8s) right by 5s.
  ASSERT_TRUE(doc_hold(*h.d, 1));
  ASSERT_TRUE(doc_carry(*h.d, "bar", 5.0, 0.0));
  ASSERT_TRUE(doc_let_go(*h.d, true));

  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "duration", 0.0, -1.0), 8.0, 1e-6);
  EXPECT_NEAR(doc_seconds(*h.d), 13.0, 1e-6);

  double w_in = 0.0, w_out = 0.0;
  doc_work(*h.d, &w_in, &w_out);
  EXPECT_NEAR(w_in, 0.0, 1e-6);
  EXPECT_NEAR(w_out, 13.0, 1e-6);

  // Tail-extending past the current end also carries a full work area along.
  ASSERT_TRUE(doc_hold(*h.d, 1));
  ASSERT_TRUE(doc_carry(*h.d, "tail", 7.0, 0.0));
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_seconds(*h.d), 20.0, 1e-6);
  doc_work(*h.d, &w_in, &w_out);
  EXPECT_NEAR(w_out, 20.0, 1e-6);

  // A custom sub-range work area stays untouched when a bar extends past the end.
  ASSERT_TRUE(doc_work_is(*h.d, 2.0, 6.0));
  ASSERT_TRUE(doc_hold(*h.d, 1));
  ASSERT_TRUE(doc_carry(*h.d, "tail", 5.0, 0.0));
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_seconds(*h.d), 25.0, 1e-6);
  doc_work(*h.d, &w_in, &w_out);
  EXPECT_NEAR(w_in, 2.0, 1e-6);
  EXPECT_NEAR(w_out, 6.0, 1e-6);
}

TEST(HoldOverlay, RepeatedTailAndHeadTrimOnOpenEndedShapeDoesNotCollapseToZero) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.d->on_stage.shown[1] = DocShownLayer{};
  ASSERT_NEAR(doc_seconds(*h.d), 8.0, 1e-6);

  // Repeated tail drag updates (total delta from drag start) must subtract once from initial 8s,
  // never cumulatively shrinking through doc_seconds(d) down to 0s.
  ASSERT_TRUE(doc_hold(*h.d, 1));
  for (int i = 1; i <= 10; ++i) {
    ASSERT_TRUE(doc_carry(*h.d, "tail", -0.2 * i, 0.0));
  }
  EXPECT_NEAR(doc_number(*h.d, 1, "duration", 0.0, -1.0), 6.0, 1e-6);
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_number(*h.d, 1, "duration", 0.0, -1.0), 6.0, 1e-6);

  // Extending an open-ended shape right across multiple updates must not explode exponentially either.
  HeldDoc h2;
  h2.AddLayer(1, "shape", 1.0);
  h2.d->on_stage.shown[1] = DocShownLayer{};
  ASSERT_TRUE(doc_hold(*h2.d, 1));
  for (int i = 1; i <= 8; ++i) {
    ASSERT_TRUE(doc_carry(*h2.d, "tail", 0.5 * i, 0.0));
  }
  // Initial open-ended span was 8.0 - 1.0 = 7.0s; +4.0s total delta => 11.0s.
  EXPECT_NEAR(doc_number(*h2.d, 1, "duration", 0.0, -1.0), 11.0, 1e-6);
  ASSERT_TRUE(doc_let_go(*h2.d, true));
  EXPECT_NEAR(doc_number(*h2.d, 1, "duration", 0.0, -1.0), 11.0, 1e-6);

  // Head trim on an open-ended shape clamps cleanly inside the initial 8.0s composition end.
  HeldDoc h3;
  h3.AddLayer(1, "shape", 0.0);
  h3.d->on_stage.shown[1] = DocShownLayer{};
  ASSERT_TRUE(doc_hold(*h3.d, 1));
  ASSERT_TRUE(doc_carry(*h3.d, "head", 20.0, 0.0));
  EXPECT_NEAR(doc_number(*h3.d, 1, "start", 0.0, 0.0), 8.0 - 1e-3, 1e-5);
  ASSERT_TRUE(doc_let_go(*h3.d, false));
}

TEST(HoldOverlay, SpanAbsoluteTrimSetsExactBoundsAndAdjustsVideoClock) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.d->on_stage.shown[1] = DocShownLayer{};

  // Repeated absolute span updates on an open-ended shape stay exact with zero SQLite writes.
  const long before = sqlite3_total_changes(h.d->file);
  ASSERT_TRUE(doc_hold(*h.d, 1));
  ASSERT_TRUE(doc_carry(*h.d, "span", 0.0, 6.0));
  ASSERT_TRUE(doc_carry(*h.d, "span", 0.0, 4.5));
  ASSERT_TRUE(doc_carry(*h.d, "span", 1.5, 3.0));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), before);
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 1.5, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "duration", 0.0, -1.0), 3.0, 1e-6);
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 1.5, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 1, "duration", 0.0, -1.0), 3.0, 1e-6);

  // Head trim on a video layer advances begin by speed * deltaStart and restores when dragged back.
  HeldDoc hv;
  hv.AddLayer(1, "video", 2.0);
  hv.Put(1, "duration", 0.0, 5.0);
  hv.Put(1, "begin", 0.0, 1.0);
  hv.Put(1, "speed", 0.0, 2.0);
  ASSERT_TRUE(doc_hold(*hv.d, 1));
  ASSERT_TRUE(doc_carry(*hv.d, "span", 3.5, 3.5));
  EXPECT_NEAR(doc_number(*hv.d, 1, "begin", 0.0, 0.0), 4.0, 1e-6);
  ASSERT_TRUE(doc_carry(*hv.d, "span", 2.0, 5.0));
  EXPECT_NEAR(doc_number(*hv.d, 1, "begin", 0.0, 0.0), 1.0, 1e-6);
  ASSERT_TRUE(doc_let_go(*hv.d, false));
}

TEST(HoldOverlay, ResizeModifierToggleResetsStalePositionAndAxisScale) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.Put(1, "x", 0.0, 0.0);
  h.Put(1, "y", 0.0, 0.0);
  h.Put(1, "scale_x", 0.0, 1.0);
  h.Put(1, "scale_y", 0.0, 1.0);
  doc_forget(*h.d);

  ASSERT_TRUE(doc_hold(*h.d, 1));
  // Seed grip snapshot directly (as doc_carry("grip", ...) does on a stage).
  h.d->held.from[" grip x"] = 150.0;
  h.d->held.from[" grip y"] = 100.0;
  h.d->held.from[" pivot x"] = 100.0;
  h.d->held.from[" pivot y"] = 100.0;
  h.d->held.from[" middle x"] = 100.0;
  h.d->held.from[" middle y"] = 100.0;
  h.d->held.from[" wide"] = 100.0;
  h.d->held.from[" high"] = 100.0;
  h.d->held.from[" turned"] = 0.0;
  h.d->held.from[" point"] = 100.0;
  h.d->held.from[" uniform3d"] = 0.0;

  // 1. Shift + edge resize ("even_side") scales BOTH scale_x and scale_y and shifts x.
  ASSERT_TRUE(doc_carry(*h.d, "even_side", 50.0, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_x", 0.0, 1.0), 1.5, 1e-5);
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_y", 0.0, 1.0), 1.5, 1e-5);
  EXPECT_GT(std::fabs(doc_number(*h.d, 1, "x", 0.0, 0.0)), 0.1);

  // 2. Releasing Shift ("side") on the right edge must restore untouched scale_y to 1.0.
  ASSERT_TRUE(doc_carry(*h.d, "side", 50.0, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_x", 0.0, 1.0), 1.5, 1e-5);
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_y", 0.0, 1.0), 1.0, 1e-5);

  // 3. Pressing Alt ("scale") mid-drag must restore x back to original 0.0 (no stale shift).
  ASSERT_TRUE(doc_carry(*h.d, "scale", 50.0, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_x", 0.0, 1.0), 2.0, 1e-5);
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_y", 0.0, 1.0), 1.0, 1e-5);
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 0.0, 1e-5);
  ASSERT_TRUE(doc_let_go(*h.d, false));
}

TEST(HoldOverlay, MultiLayerPlaceMovesPeersLiveBeforeReleaseAndSkipsSelectedDescendants) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.AddLayer(2, "shape", 0.0);
  h.AddLayer(3, "shape", 0.0, /*parent=*/1);
  h.Put(1, "x", 0.0, 1.0);
  h.Put(1, "y", 0.0, 2.0);
  h.Put(2, "x", 0.0, 5.0);
  h.Put(2, "y", 0.0, -3.0);
  h.Put(3, "x", 0.0, 0.5);
  h.Put(3, "y", 0.0, 0.5);
  doc_forget(*h.d);

  // Warm literal cache before drag to verify live drag bypasses stale cache for peers too.
  EXPECT_NEAR(doc_literal(*h.d, 2, "x", 0.0, 0.0), 5.0, 1e-6);

  const long changes_before = sqlite3_total_changes(h.d->file);
  ASSERT_TRUE(doc_hold_layers(*h.d, 1, {2, 3}));
  ASSERT_TRUE(doc_carry(*h.d, "place", 100.0, 50.0));

  // Before release: zero SQLite writes, both lead & peer move live by identical delta;
  // child (layer 3) whose parent (layer 1) is also held does not double-move.
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  const double dx1 = doc_number(*h.d, 1, "x", 0.0, 0.0) - 1.0;
  const double dy1 = doc_number(*h.d, 1, "y", 0.0, 0.0) - 2.0;
  EXPECT_GT(dx1, 0.0);
  EXPECT_LT(dy1, 0.0);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0) - 5.0, dx1, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "y", 0.0, 0.0) - (-3.0), dy1, 1e-6);
  EXPECT_NEAR(doc_literal(*h.d, 2, "x", 0.0, 0.0) - 5.0, dx1, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "x", 0.0, 0.0), 0.5, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "y", 0.0, 0.0), 0.5, 1e-6);

  // Second live update tracks continuously before release.
  ASSERT_TRUE(doc_carry(*h.d, "place", 200.0, -40.0));
  const double dx2 = doc_number(*h.d, 1, "x", 0.0, 0.0) - 1.0;
  const double dy2 = doc_number(*h.d, 1, "y", 0.0, 0.0) - 2.0;
  EXPECT_NEAR(dx2, dx1 * 2.0, 1e-5);
  EXPECT_GT(dy2, 0.0);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0) - 5.0, dx2, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "y", 0.0, 0.0) - (-3.0), dy2, 1e-6);

  // Cancel restores every held layer without touching SQLite.
  ASSERT_TRUE(doc_let_go(*h.d, false));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 5.0, 1e-6);

  // Commit writes all held layers as one undo step; single undo reverts both.
  ASSERT_TRUE(doc_hold_layers(*h.d, 1, {2, 3}));
  ASSERT_TRUE(doc_carry(*h.d, "place", 100.0, 50.0));
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0) - 1.0, dx1, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0) - 5.0, dx1, 1e-6);

  ASSERT_TRUE(doc_undo(*h.d));
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 5.0, 1e-6);
}

TEST(HoldOverlay, MultiLayerPropertyWordScaleAndTurnUpdatePeersLiveBeforeRelease) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.AddLayer(2, "shape", 0.0);
  h.Put(1, "opacity", 0.0, 1.0);
  h.Put(2, "opacity", 0.0, 0.8);
  h.Put(1, "rotate", 0.0, 10.0);
  h.Put(2, "rotate", 0.0, 40.0);
  h.Put(1, "scale_x", 0.0, 1.0);
  h.Put(2, "scale_x", 0.0, 2.0);
  h.Put(1, "scale_y", 0.0, 1.0);
  h.Put(2, "scale_y", 0.0, 2.0);
  h.Say(1, "fill", "112233");
  h.Say(2, "fill", "445566");
  doc_forget(*h.d);

  // 1. Live property delta drag + live word/color drag updates both layers before release.
  const long changes_before = sqlite3_total_changes(h.d->file);
  ASSERT_TRUE(doc_hold_layers(*h.d, 1, {2}));
  ASSERT_TRUE(doc_carry(*h.d, "opacity", 0.6, 0.0));
  ASSERT_TRUE(doc_carry_word(*h.d, "fill", "ff00aa"));
  EXPECT_EQ(sqlite3_total_changes(h.d->file), changes_before);
  EXPECT_NEAR(doc_number(*h.d, 1, "opacity", 0.0, 1.0), 0.6, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "opacity", 0.0, 1.0), 0.4, 1e-6);
  EXPECT_EQ(doc_word(*h.d, 1, "fill"), "ff00aa");
  EXPECT_EQ(doc_word(*h.d, 2, "fill"), "ff00aa");
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_number(*h.d, 2, "opacity", 0.0, 1.0), 0.4, 1e-6);
  EXPECT_EQ(doc_word(*h.d, 2, "fill"), "ff00aa");

  // Single undo reverts both layers' opacity and fill together.
  ASSERT_TRUE(doc_undo(*h.d));
  EXPECT_NEAR(doc_number(*h.d, 1, "opacity", 0.0, 1.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "opacity", 0.0, 1.0), 0.8, 1e-6);
  EXPECT_EQ(doc_word(*h.d, 1, "fill"), "112233");
  EXPECT_EQ(doc_word(*h.d, 2, "fill"), "445566");

  // 2. Live stage handle scale & turn also scale/rotate peers live before release.
  ASSERT_TRUE(doc_hold_layers(*h.d, 1, {2}));
  h.d->held.from[" grip x"] = 150.0;
  h.d->held.from[" grip y"] = 100.0;
  h.d->held.from[" pivot x"] = 100.0;
  h.d->held.from[" pivot y"] = 100.0;
  h.d->held.from[" turned"] = 0.0;
  h.d->held.from[" uniform3d"] = 0.0;
  ASSERT_TRUE(doc_carry(*h.d, "scale", 50.0, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_x", 0.0, 1.0), 2.0, 1e-5);
  EXPECT_NEAR(doc_number(*h.d, 2, "scale_x", 0.0, 1.0), 4.0, 1e-5);

  ASSERT_TRUE(doc_carry(*h.d, "turn", -50.0, 50.0));  // +90 deg clockwise -> -90 deg stage
  const double dRot = doc_number(*h.d, 1, "rotate", 0.0, 0.0) - 10.0;
  EXPECT_NEAR(dRot, -90.0, 1e-3);
  EXPECT_NEAR(doc_number(*h.d, 2, "rotate", 0.0, 0.0) - 40.0, dRot, 1e-3);
  ASSERT_TRUE(doc_let_go(*h.d, false));
}

TEST(HoldOverlay, Uniform3DResizePreservesFlatShapeZeroScaleZ) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.Put(1, "scale_x", 0.0, 1.0);
  h.Put(1, "scale_y", 0.0, 1.0);
  h.Put(1, "rotate_x", 0.0, 30.0);
  h.Put(1, "rotate_y", 0.0, 38.0);
  doc_forget(*h.d);

  ASSERT_TRUE(doc_hold(*h.d, 1));
  h.d->held.from[" grip x"] = 150.0;
  h.d->held.from[" grip y"] = 150.0;
  h.d->held.from[" pivot x"] = 100.0;
  h.d->held.from[" pivot y"] = 100.0;
  h.d->held.from[" middle x"] = 100.0;
  h.d->held.from[" middle y"] = 100.0;
  h.d->held.from[" wide"] = 100.0;
  h.d->held.from[" high"] = 100.0;
  h.d->held.from[" turned"] = 0.0;
  h.d->held.from[" point"] = 100.0;
  h.d->held.from[" uniform3d"] = 1.0;

  ASSERT_TRUE(doc_carry(*h.d, "side", 50.0, 50.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_x", 0.0, 1.0), 1.5, 1e-5);
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_y", 0.0, 1.0), 1.5, 1e-5);
  EXPECT_FALSE(h.d->held.tried.count("scale_z"));
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_number(*h.d, 1, "scale_z", 0.0, 0.0), 0.0, 1e-6);
}

TEST(HoldOverlay, MultiDragSignalBaseDeltaNoJumpOrDoubleApply) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.AddLayer(2, "shape", 0.0);
  h.AddLayer(3, "shape", 0.0);
  h.Put(1, "x", 0.0, 1.0);
  h.Put(2, "x", 0.0, 2.0);
  h.Put(3, "x", 0.0, 3.0);
  // Layer 1 has +0.5 constant signal, layer 2 has none, layer 3 has +0.2.
  ASSERT_TRUE(doc_say(*h.d, 1, "signals", "x + 0.5 0.5 wave square 1 0 0"));
  ASSERT_TRUE(doc_say(*h.d, 3, "signals", "x + 0.2 0.2 wave square 1 0 0"));
  doc_forget(*h.d);

  // At t=0: effective x values are 1.5, 2.0, 3.2.
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.5, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 2.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "x", 0.0, 0.0), 3.2, 1e-6);

  // Dragging lead effective x from 1.5 to 1.6 (+0.1) must move every layer's
  // Base(t) by +0.1 without jumping peer 2 or double-applying peer 3's signal.
  ASSERT_TRUE(doc_hold_layers(*h.d, 1, {2, 3}));
  ASSERT_TRUE(doc_carry(*h.d, "x", 1.6, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.6, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 2.1, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "x", 0.0, 0.0), 3.3, 1e-6);
  ASSERT_TRUE(doc_let_go(*h.d, true));

  double b1 = 0, b3 = 0;
  ASSERT_TRUE(doc_signal_base(*h.d, 1, "x", 0.0, 0.0, &b1));
  ASSERT_TRUE(doc_signal_base(*h.d, 3, "x", 0.0, 0.0, &b3));
  EXPECT_NEAR(b1, 1.1, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 2.1, 1e-6);
  EXPECT_NEAR(b3, 3.1, 1e-6);
}

TEST(HoldOverlay, ParentAndChildSelectedDoNotDoubleMoveInEitherOrder) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.AddLayer(2, "shape", 0.0);
  h.Put(1, "x", 0.0, 1.0);
  h.Put(2, "x", 0.0, 0.5);
  h.Put(2, "parent", 0.0, 1.0);
  doc_forget(*h.d);

  // Parent as lead, child as peer: child local x stays unchanged.
  ASSERT_TRUE(doc_hold_layers(*h.d, 1, {2}));
  ASSERT_TRUE(doc_carry(*h.d, "x", 1.4, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.4, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 0.5, 1e-6);
  ASSERT_TRUE(doc_let_go(*h.d, false));

  // Child as lead, parent as peer: parent receives +0.4 delta, child stays at 0.5.
  ASSERT_TRUE(doc_hold_layers(*h.d, 2, {1}));
  ASSERT_TRUE(doc_carry(*h.d, "x", 0.9, 0.0));
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.4, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 0.5, 1e-6);
  ASSERT_TRUE(doc_let_go(*h.d, false));
}

TEST(HoldOverlay, InheritedLockProtectsChildrenInHoldBarsAndTimeAlign) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.AddLayer(2, "shape", 1.0);
  h.AddLayer(3, "shape", 2.0);
  h.Put(2, "parent", 0.0, 1.0);
  h.Put(1, "lock", 0.0, 1.0);
  doc_forget(*h.d);

  EXPECT_TRUE(doc_effectively_locked(*h.d, 1));
  EXPECT_TRUE(doc_effectively_locked(*h.d, 2));
  EXPECT_FALSE(doc_effectively_locked(*h.d, 3));
  EXPECT_FALSE(doc_set(*h.d, 2, "x", 5.0));

  // doc_hold_bars skips locked group & inherited-locked child, moves unlocked layer 3.
  ASSERT_TRUE(doc_hold_bars(*h.d, {1, 2, 3}));
  ASSERT_TRUE(doc_carry(*h.d, "bar", 1.5, 0.0));
  ASSERT_TRUE(doc_let_go(*h.d, true));
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "start", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "start", 0.0, 0.0), 3.5, 1e-6);

  // doc_time_align skips locked layers instead of failing the whole batch.
  ASSERT_TRUE(doc_time_align(*h.d, {1, 2, 3}, "playhead", 0.5));
  EXPECT_NEAR(doc_number(*h.d, 1, "start", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "start", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 3, "start", 0.0, 0.0), 0.5, 1e-6);
}

TEST(HoldOverlay, OwnClockAdvancesForwardAndSkipsReverseVideo) {
  HeldDoc h;
  h.AddLayer(1, "video", 0.0);
  h.Put(1, "speed", 0.0, 2.0);
  h.AddLayer(2, "video", 0.0);
  h.Put(2, "speed", 0.0, -1.5);
  h.AddLayer(3, "video", 0.0);
  h.Put(3, "speed", 0.0, 1.0);
  doc_forget(*h.d);

  EXPECT_NEAR(doc_own_clock(*h.d, 1, 0.5), 1.0, 1e-6);
  EXPECT_NEAR(doc_own_clock(*h.d, 2, 0.5), 0.0, 1e-6);
  EXPECT_NEAR(doc_own_clock(*h.d, 3, 0.5), 0.5, 1e-6);
}

TEST(HoldOverlay, AutoEndGrowsWithKeyframesMarkersAndWorkOutAndShrinksOnClear) {
  HeldDoc h;
  h.AddLayer(1, "shape", 0.0);
  h.d->on_stage.shown[1] = DocShownLayer{};
  // Empty open-ended project falls back to 8s.
  EXPECT_NEAR(doc_seconds(*h.d), 8.0, 1e-6);

  // Placing a keyframe at 14s grows auto-end automatically.
  ASSERT_TRUE(doc_write_key(*h.d, 1, "x", 14.0, 200.0));
  EXPECT_NEAR(doc_seconds(*h.d), 14.0, 1e-6);

  // Placing a stage marker further right grows auto-end further.
  ASSERT_TRUE(doc_mark(*h.d, 18.0, "Outro"));
  EXPECT_NEAR(doc_seconds(*h.d), 18.0, 1e-6);

  // Extending the Loop Brace past current content is never clamped back to 8s.
  ASSERT_TRUE(doc_work_is(*h.d, 2.0, 22.0));
  EXPECT_NEAR(doc_seconds(*h.d), 22.0, 1e-6);
  double w_in = 0.0, w_out = 0.0;
  doc_work(*h.d, &w_in, &w_out);
  EXPECT_NEAR(w_in, 2.0, 1e-6);
  EXPECT_NEAR(w_out, 22.0, 1e-6);

  // Clearing explicit work range returns auto-end to content (18s marker).
  ASSERT_TRUE(doc_work_clear(*h.d));
  EXPECT_NEAR(doc_seconds(*h.d), 18.0, 1e-6);
  doc_work(*h.d, &w_in, &w_out);
  EXPECT_NEAR(w_in, 0.0, 1e-6);
  EXPECT_NEAR(w_out, 18.0, 1e-6);

  // Deleting the 18s marker shrinks auto-end back to the 14s keyframe.
  ASSERT_TRUE(doc_mark(*h.d, 18.0, ""));
  EXPECT_NEAR(doc_seconds(*h.d), 14.0, 1e-6);

  // Moving the furthest keyframe inward to 5s shrinks auto-end to 5s.
  ASSERT_TRUE(doc_erase_key(*h.d, 1, "x", 14.0));
  ASSERT_TRUE(doc_write_key(*h.d, 1, "x", 5.0, 100.0));
  EXPECT_NEAR(doc_seconds(*h.d), 5.0, 1e-6);
}

}  // namespace
}  // namespace motolii
