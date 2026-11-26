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
#include "document/edit/time_edit.h"
#include "document/evaluate/value_at.h"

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

  // Warm cache for both layers.
  EXPECT_NEAR(doc_number(*h.d, 1, "x", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*h.d, 2, "x", 0.0, 0.0), 2.0, 1e-6);
  ASSERT_EQ(h.d->value_cache.moving.count(1), 1u);
  ASSERT_EQ(h.d->value_cache.moving.count(2), 1u);

  // Scoped invalidation clears only layer 1; layer 2 stays hot in RAM.
  doc_forget_keys(*h.d, 1);
  EXPECT_EQ(h.d->value_cache.moving.count(1), 0u);
  EXPECT_EQ(h.d->value_cache.moving.count(2), 1u);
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

}  // namespace
}  // namespace motolii
