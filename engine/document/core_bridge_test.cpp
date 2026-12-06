// Integration tests proving CoreDocument & Reactive DAG drive live Doc evaluation.
#include <gtest/gtest.h>
#include <sqlite3.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <string>
#include <vector>

#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/easings_put.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/match/match_layers.h"
#include "document/undo.h"
#include "stage/render/render_stage.h"

namespace motolii {
namespace {

class BridgeDoc {
 public:
  BridgeDoc() : d(new Doc) {
    sqlite3_open(":memory:", &d->file);
    std::string why;
    EXPECT_TRUE(doc_upgrade(d->file, "main", why)) << why;
    sqlite3_exec(
        d->file,
        "create table keyframe(layer integer, name text, at numeric, "
        "value, easing text, primary key(layer, name, at)) without rowid;"
        "create table easing(name text primary key, expression text) without "
        "rowid;"
        "create table undo_step(n integer primary key, change blob, undone "
        "integer default 0, made real);"
        "create table layer(id integer primary key autoincrement);"
        "create table setting(name text primary key, value text) without rowid;",
        nullptr, nullptr, nullptr);
  }
  ~BridgeDoc() {
    doc_close_file(*d);
    delete d;
  }

  int AddLayer(const char* kind = "shape", const char* shape = "rect") {
    sqlite3_exec(d->file, "insert into layer default values", nullptr, nullptr,
                 nullptr);
    const int id = (int)sqlite3_last_insert_rowid(d->file);
    Say(id, "kind", kind);
    if (shape && *shape) Say(id, "shape", shape);
    Put(id, "start", 0.0, 0.0);
    return id;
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

TEST(CoreBridge, DraggingOneLayerSkipsOtherLayersAndOwnSourceInRealDoc) {
  BridgeDoc env;
  Doc& d = *env.d;

  std::vector<int> ids;
  for (int i = 0; i < 10; ++i) ids.push_back(env.AddLayer("shape", "rect"));

  doc_core_sync(d, 0.0, 0);
  EXPECT_EQ(d.core.layer_order().size(), 10u);

  // Clean static frame: zero SQLite scan, zero DAG recomputations.
  doc_core_sync(d, 0.0, 0);
  EXPECT_TRUE(d.dag_state.dirty_transforms.empty());
  EXPECT_TRUE(d.dag_state.dirty_sources.empty());
  EXPECT_TRUE(d.dag_state.dirty_fx.empty());

  // Live in-memory drag of x on layer 1 only dirties layer 1's Transform,
  // skipping its own Source and all other 9 layers completely.
  ASSERT_TRUE(doc_hold(d, ids[0]));
  ASSERT_TRUE(doc_carry(d, "x", 0.75, 0.0));
  doc_core_sync(d, 0.0, ids[0]);

  EXPECT_EQ(d.dag_state.dirty_transforms.count(ids[0]), 1u);
  EXPECT_EQ(d.dag_state.dirty_transforms.size(), 1u);
  EXPECT_TRUE(d.dag_state.dirty_sources.empty());
  EXPECT_TRUE(d.dag_state.dirty_fx.empty());
  EXPECT_TRUE(d.core.has_live_overlay(ids[0]));
  EXPECT_NEAR(d.core.eval_number(ids[0], "x", 0.0), 0.75, 1e-6);
  // Committed layer stays untouched while the live overlay is active.
  ASSERT_NE(d.core.committed_layer(ids[0]), nullptr);
  EXPECT_EQ(d.core.committed_layer(ids[0])->properties.count("x"), 0u);

  ASSERT_TRUE(doc_let_go(d, false));
  doc_core_sync(d, 0.0, ids[0]);
  EXPECT_FALSE(d.core.has_any_live_overlay());
  EXPECT_NEAR(d.core.eval_number(ids[0], "x", 0.0), 0.0, 1e-6);
}

TEST(CoreBridge, CrossLayerExternalMaskOrdersProducerBeforeConsumerInDoc) {
  BridgeDoc env;
  Doc& d = *env.d;

  const int consumer = env.AddLayer("shape", "rect");
  const int producer = env.AddLayer("shape", "circle");
  ASSERT_GT(producer, consumer);

  env.Say(consumer, "fx", "a1b2c3:color/Invert.fs");
  env.Say(consumer, "a1b2c3:effect_mask", "layer");
  env.Put(consumer, "a1b2c3:effect_mask_layer", 0.0, (double)producer);

  doc_core_sync(d, 0.0, 0);
  EXPECT_FALSE(d.dag_state.saw_cycle);

  const auto& ord = d.dag_state.layer_fx_order;
  const auto posProd = std::find(ord.begin(), ord.end(), producer);
  const auto posCons = std::find(ord.begin(), ord.end(), consumer);
  ASSERT_NE(posProd, ord.end());
  ASSERT_NE(posCons, ord.end());
  EXPECT_LT(posProd, posCons);
}

TEST(CoreBridge, CyclicExternalMaskIsGuardedWithoutHanging) {
  BridgeDoc env;
  Doc& d = *env.d;

  const int a = env.AddLayer("shape", "rect");
  const int b = env.AddLayer("shape", "circle");
  env.Say(a, "fx", "a10001:color/Invert.fs");
  env.Say(a, "a10001:effect_mask", "layer");
  env.Put(a, "a10001:effect_mask_layer", 0.0, (double)b);

  env.Say(b, "fx", "b20002:color/Invert.fs");
  env.Say(b, "b20002:effect_mask", "layer");
  env.Put(b, "b20002:effect_mask_layer", 0.0, (double)a);

  doc_core_sync(d, 0.0, 0);
  EXPECT_TRUE(d.dag_state.saw_cycle);
}

TEST(CoreBridge, UndoRedoAndCleanCoreSqliteExportStayInLockstep) {
  BridgeDoc env;
  Doc& d = *env.d;

  const int l1 = env.AddLayer("shape", "rect");
  env.Say(l1, "space", "2d");
  env.Put(l1, "post_process", 0.0, 1.0);
  doc_core_sync(d, 0.0, 0);

  ASSERT_NE(d.core.layer(l1), nullptr);
  EXPECT_EQ(d.core.layer(l1)->space, core::LayerSpace::Screen2D);
  EXPECT_TRUE(d.core.layer(l1)->postProcess);

  // Record a real undo step via doc_set, then undo and redo it.
  ASSERT_TRUE(doc_set(d, l1, "x", 1.25));
  doc_core_sync(d, 0.0, 0);
  EXPECT_NEAR(d.core.eval_number(l1, "x", 0.0), 1.25, 1e-6);

  ASSERT_TRUE(doc_undo_step(d, true));
  doc_core_sync(d, 0.0, 0);
  EXPECT_NEAR(d.core.eval_number(l1, "x", 0.0), 0.0, 1e-6);

  ASSERT_TRUE(doc_undo_step(d, false));
  doc_core_sync(d, 0.0, 0);
  EXPECT_NEAR(d.core.eval_number(l1, "x", 0.0), 1.25, 1e-6);

  // Clean 5-table CoreDocument SQLite export & reload round-trip.
  const std::string cleanPath =
      "/tmp/motolii_core_clean_" + std::to_string((long)getpid()) + ".sqlite";
  std::remove(cleanPath.c_str());
  std::string err;
  ASSERT_TRUE(doc_save_core_sqlite(d, cleanPath, &err)) << err;

  core::CoreDocument reloaded;
  ASSERT_TRUE(reloaded.load_sqlite(cleanPath, &err)) << err;
  ASSERT_NE(reloaded.layer(l1), nullptr);
  EXPECT_EQ(reloaded.layer(l1)->space, core::LayerSpace::Screen2D);
  EXPECT_TRUE(reloaded.layer(l1)->postProcess);
  EXPECT_NEAR(reloaded.eval_number(l1, "x", 0.0), 1.25, 1e-6);
  std::remove(cleanPath.c_str());
}

TEST(CoreBridge, StageOverlayGradingOpensAndClosesWithoutDoubleFree) {
  Stage s = open_stage(64, 64);
  ASSERT_NE(s.engine, nullptr);
  ASSERT_NE(s.view_overlay, nullptr);
  ASSERT_NE(s.overlay_grading, nullptr);
  close_stage(s);
  EXPECT_EQ(s.engine, nullptr);
  EXPECT_EQ(s.overlay_grading, nullptr);
}

TEST(CoreBridge, MemoryStoreServesReadsWithZeroSqliteScansAndAutoRefreshes) {
  BridgeDoc env;
  Doc& d = *env.d;
  const int l1 = env.AddLayer("shape", "rect");
  const int l2 = env.AddLayer("shape", "circle");
  ASSERT_TRUE(doc_set(d, l1, "x", 1.5));
  ASSERT_TRUE(doc_set(d, l2, "x", -2.5));

  // First read / sync primes CoreDocument once.
  doc_core_sync(d, 0.0, l1);
  const uint64_t scans_after_prime = d.dag_state.sql_scans;

  // Repeated playback reads + live multi-layer drags do ZERO SQLite scans.
  ASSERT_TRUE(doc_hold_layers(d, l1, {l2}));
  for (int i = 1; i <= 5; ++i) {
    ASSERT_TRUE(doc_carry(d, "x", 1.5 + i * 0.2, 0.0));
    doc_core_sync(d, i * 0.016, l1);
    EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 1.5 + i * 0.2, 1e-6);
    EXPECT_NEAR(doc_number(d, l2, "x", 0.0, 0.0), -2.5 + i * 0.2, 1e-6);
    EXPECT_EQ(doc_laid(d).size(), 2u);
    EXPECT_EQ(doc_word(d, l1, "shape"), "rect");
  }
  EXPECT_EQ(d.dag_state.sql_scans, scans_after_prime);
  ASSERT_TRUE(doc_let_go(d, false));

  // Direct SQLite edit WITHOUT calling doc_forget() still refreshes automatically.
  sqlite3_exec(d.file,
               "update keyframe set value = 42.0 where layer = 1 and name = 'x'",
               nullptr, nullptr, nullptr);
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 42.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scans_after_prime + 1);
}

TEST(CoreBridge, StructuredHistoryPersistsAndSupportsTimeTravelJump) {
  BridgeDoc env;
  Doc& d = *env.d;
  const int l1 = env.AddLayer("shape", "rect");
  ASSERT_TRUE(doc_set(d, l1, "x", 1.0));  // step 1
  ASSERT_TRUE(doc_set(d, l1, "x", 2.0));  // step 2
  ASSERT_TRUE(doc_set(d, l1, "x", 3.0));  // step 3

  const std::string hist = doc_history_json(d);
  EXPECT_NE(hist.find("\"current\":3"), std::string::npos);
  EXPECT_NE(hist.find("\"summary\":\"L1: x\""), std::string::npos);
  EXPECT_NE(hist.find("\"new\":3"), std::string::npos);

  // Jump straight back to step 1 (skipping step 2) in one call.
  ASSERT_TRUE(doc_jump_history(d, 1));
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 1.0, 1e-6);
  EXPECT_NE(doc_history_json(d).find("\"current\":1"), std::string::npos);

  // Jump straight forward to step 3.
  ASSERT_TRUE(doc_jump_history(d, 3));
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 3.0, 1e-6);
  EXPECT_NE(doc_history_json(d).find("\"current\":3"), std::string::npos);

  // Jump to step 0 restores initial pre-edit state.
  ASSERT_TRUE(doc_jump_history(d, 0));
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_NE(doc_history_json(d).find("\"current\":0"), std::string::npos);
}

TEST(CoreBridge, FastNumericCommitAvoidsFullSqliteScan) {
  BridgeDoc env;
  Doc& d = *env.d;
  Stage stage = open_stage(64, 64);
  ASSERT_NE(stage.engine, nullptr);
  d.stage = &stage;

  const int l1 = env.AddLayer("camera", "");
  const int l2 = env.AddLayer("camera", "");
  ASSERT_TRUE(doc_match(d)) << d.error;
  doc_core_sync(d, 0.0, l1);
  const uint64_t scans_after_prime = d.dag_state.sql_scans;

  // Fast numeric edit on an already-shown layer reloads only layer l1 and
  // keeps sqlite_changes synced past undo_step/history_step inserts.
  ASSERT_TRUE(doc_set(d, l1, "x", 9.25));
  doc_core_sync(d, 0.0, l1);
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 9.25, 1e-6);
  EXPECT_NEAR(doc_number(d, l2, "x", 0.0, 0.0), 0.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scans_after_prime);

  // Subsequent numeric update on the same row coalesces into a single UPDATE
  // in sqlite3session and stays on the eval-only fast path with 0 full scans.
  ASSERT_TRUE(doc_set(d, l1, "x", 12.5));
  doc_core_sync(d, 0.0, l1);
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 12.5, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scans_after_prime);

  doc_teardown(d);
  d.stage = nullptr;
  close_stage(stage);
}

TEST(CoreBridge, IncrementalCoreAndDagSyncSkipsUntouchedLayersDuringDragAndPlayback) {
  BridgeDoc env;
  Doc& d = *env.d;

  std::vector<int> ids;
  for (int i = 0; i < 25; ++i) ids.push_back(env.AddLayer("shape", "rect"));
  // Make only layer 0 animated; layers 1..24 are static.
  env.Put(ids[0], "x", 0.0, 0.0);
  env.Put(ids[0], "x", 1.0, 10.0);

  doc_core_sync(d, 0.0, ids[0]);
  EXPECT_EQ(d.dag.sync_cache().topologyBuilds, 1u);
  const uint64_t syncsAfterPrime = d.dag_state.core_layer_sync_count;
  const uint64_t scansAfterPrime = d.dag_state.sql_scans;

  // 1. Playback across 5 frames: zero topology rebuilds, zero CoreDocument
  // layer syncs, and ONLY the 1 animated layer is hashed each frame.
  for (int f = 1; f <= 5; ++f) {
    doc_core_sync(d, f * 0.1, ids[0]);
    EXPECT_EQ(d.dag.sync_cache().topologyBuilds, 1u);
    EXPECT_EQ(d.dag.sync_cache().hashedLayersLastSync, 1u);
    EXPECT_EQ(d.dag_state.core_layer_sync_count, syncsAfterPrime);
    EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);
  }

  // 2. Live drag of 1 static layer across 4 ticks at fixed time:
  // each tick syncs ONLY that 1 layer into CoreDocument and hashes ONLY 1 layer.
  const int target = ids[5];
  ASSERT_TRUE(doc_hold(d, target));
  for (int step = 1; step <= 4; ++step) {
    const uint64_t before = d.dag_state.core_layer_sync_count;
    ASSERT_TRUE(doc_carry(d, "x", step * 0.5, 0.5));
    doc_core_sync(d, 0.5, ids[0]);
    EXPECT_EQ(d.dag_state.core_layer_sync_count - before, 1u);
    EXPECT_EQ(d.dag.sync_cache().topologyBuilds, 1u);
    EXPECT_EQ(d.dag.sync_cache().hashedLayersLastSync, 1u);
    EXPECT_EQ(d.dag_state.dirty_transforms.size(), 1u);
    EXPECT_EQ(d.dag_state.dirty_transforms.count(target), 1u);
    EXPECT_TRUE(d.dag_state.dirty_sources.empty());
  }

  // 3. Releasing drag restores ONLY the 1 previously held layer; idle frame after
  // does zero CoreDocument syncs and zero layer hashes.
  const uint64_t beforeRelease = d.dag_state.core_layer_sync_count;
  ASSERT_TRUE(doc_let_go(d, false));
  doc_core_sync(d, 0.5, ids[0]);
  EXPECT_EQ(d.dag_state.core_layer_sync_count - beforeRelease, 1u);
  EXPECT_FALSE(d.core.has_any_live_overlay());
  EXPECT_NEAR(d.core.eval_number(target, "x", 0.5), 0.0, 1e-6);

  const uint64_t beforeIdle = d.dag_state.core_layer_sync_count;
  doc_core_sync(d, 0.5, ids[0]);
  EXPECT_EQ(d.dag_state.core_layer_sync_count, beforeIdle);
  EXPECT_EQ(d.dag.sync_cache().hashedLayersLastSync, 0u);
  EXPECT_EQ(d.dag.sync_cache().topologyBuilds, 1u);
}

TEST(CoreBridge, QuickJsEasingEvaluatesWithoutSqliteVmAndAutoInvalidates) {
  BridgeDoc env;
  Doc& d = *env.d;
  // Define custom easings using bezier(), way(), and JS ternary expressions.
  sqlite3_exec(
      d.file,
      "insert into easing(name, expression) values "
      "('Snappy', 'a + (b - a) * bezier(u, .2, 0, 0, 1)'),"
      "('Reverse:Hold', 'a + (b - a) * (1 - way(''Hold'', 1 - u))'),"
      "('StepHalf', 'u < 0.5 ? a : b');",
      nullptr, nullptr, nullptr);

  // Prime store once; repeated evaluations do ZERO SQLite scans.
  EXPECT_TRUE(doc_easing_has_named(d, "Snappy"));
  EXPECT_TRUE(doc_easing_has_named(d, "SlowIn"));
  EXPECT_FALSE(doc_easing_has_named(d, "NoSuchEasing"));
  const uint64_t scansAfterPrime = d.dag_state.sql_scans;

  const double midSnappy = doc_went_by(d, "Snappy", 0.5, 0.5, 1.0, 0.0, 100.0);
  EXPECT_GT(midSnappy, 70.0);
  EXPECT_LT(midSnappy, 99.0);
  EXPECT_NEAR(doc_went_by(d, "Reverse:Hold", 0.5, 0.5, 1.0, 10.0, 20.0), 20.0,
              1e-6);
  EXPECT_NEAR(doc_went_by(d, "StepHalf", 0.25, 0.25, 1.0, 2.0, 8.0), 2.0, 1e-6);
  EXPECT_NEAR(doc_went_by(d, "StepHalf", 0.75, 0.75, 1.0, 2.0, 8.0), 8.0, 1e-6);
  EXPECT_NEAR(doc_went_by(d, "SlowIn", 0.5, 0.5, 1.0, 0.0, 100.0), 12.5, 1e-6);
  EXPECT_NEAR(doc_went_by(d, "SpringOut", 0.0, 0.0, 1.0, 0.0, 100.0), 0.0,
              1e-6);
  EXPECT_NEAR(doc_went_by(d, "SpringOut", 1.0, 1.0, 1.0, 0.0, 100.0), 100.0,
              1e-6);
  // Both pi() and bare pi work via pi.valueOf.
  double piCall = 0.0, piBare = 0.0;
  const double zeros[4] = {0, 0, 0, 0};
  EXPECT_TRUE(doc_easing_eval(d, "3 * pi() * u", 0.5, 0.5, 1.0, 0.0, 1.0, zeros,
                              piCall));
  EXPECT_TRUE(doc_easing_eval(d, "3 * pi * u", 0.5, 0.5, 1.0, 0.0, 1.0, zeros,
                              piBare));
  EXPECT_NEAR(piCall, piBare, 1e-12);
  // Syntax errors and non-finite outputs fail cleanly with an error message.
  double badOut = 0.0;
  std::string badErr;
  EXPECT_FALSE(doc_easing_eval(d, "a + (", 0.5, 0.5, 1.0, 0.0, 1.0, zeros,
                               badOut, &badErr));
  EXPECT_FALSE(badErr.empty());
  badErr.clear();
  EXPECT_FALSE(doc_easing_eval(d, "1 / 0", 0.5, 0.5, 1.0, 0.0, 1.0, zeros,
                               badOut, &badErr));
  EXPECT_FALSE(badErr.empty());
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);

  // Direct SQLite edit without doc_forget() automatically refreshes easings &
  // derived caches on next read.
  sqlite3_exec(d.file,
               "update easing set expression = 'a + (b - a) * u' where name = "
               "'StepHalf';",
               nullptr, nullptr, nullptr);
  EXPECT_NEAR(doc_went_by(d, "StepHalf", 0.25, 0.25, 1.0, 2.0, 8.0), 3.5, 1e-6);
}

TEST(CoreBridge, DirectWriteApiKeepsCoreCoherentWithZeroFullScansAndRollback) {
  BridgeDoc env;
  Doc& d = *env.d;
  const int l1 = env.AddLayer("shape", "rect");
  doc_core_sync(d, 0.0, l1);
  const uint64_t scansAfterPrime = d.dag_state.sql_scans;

  // 1. Static number + word writes keep d.core coherent with zero full scans.
  ASSERT_TRUE(doc_set(d, l1, "x", 3.5)) << d.error;
  ASSERT_TRUE(doc_say(d, l1, "name", "Hero")) << d.error;
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 3.5, 1e-6);
  EXPECT_EQ(doc_word(d, l1, "name"), "Hero");
  ASSERT_NE(d.core.layer(l1), nullptr);
  EXPECT_EQ(d.core.layer(l1)->name, "Hero");
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);

  // 2. Single keyframe, batch keyframes, custom easing, and unkey: zero scans.
  ASSERT_TRUE(doc_key(d, l1, "x", 1.0, 10.0)) << d.error;
  EXPECT_EQ(doc_keys(d, l1, "x"), 1);
  EXPECT_NEAR(doc_number(d, l1, "x", 1.0, 0.0), 10.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);

  const double times[3] = {0.0, 0.5, 1.0};
  const double vals[3] = {0.0, 5.0, 20.0};
  ASSERT_TRUE(doc_key_many(d, l1, "y", 3, times, vals, "Linear")) << d.error;
  EXPECT_EQ(doc_keys(d, l1, "y"), 3);
  EXPECT_NEAR(doc_number(d, l1, "y", 0.5, 0.0), 5.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);

  ASSERT_TRUE(doc_define(d, "HalfJump", "u < 0.5 ? a : b")) << d.error;
  EXPECT_TRUE(doc_easing_has_named(d, "HalfJump"));
  ASSERT_TRUE(doc_easing(d, l1, "y", 0.0, "HalfJump")) << d.error;
  EXPECT_NEAR(doc_number(d, l1, "y", 0.1, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(d, l1, "y", 0.4, 0.0), 5.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);

  ASSERT_TRUE(doc_unkey(d, l1, "y", 0.5)) << d.error;
  EXPECT_EQ(doc_keys(d, l1, "y"), 2);
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);

  // 3. Compound transaction reads newly written values mid-tx with zero scans,
  // and rollback cleanly restores pre-transaction committed state.
  doc_act(d);
  ASSERT_TRUE(doc_write_word(d, l1, "name", "RolledBack"));
  ASSERT_TRUE(doc_write_number(d, l1, "x", 99.0));
  EXPECT_EQ(doc_word(d, l1, "name"), "RolledBack");
  EXPECT_NEAR(doc_number(d, l1, "x", 0.0, 0.0), 99.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scansAfterPrime);
  d.act.ok = false;
  EXPECT_FALSE(doc_acted(d));
  EXPECT_EQ(doc_word(d, l1, "name"), "Hero");
  EXPECT_EQ(doc_keys(d, l1, "x"), 1);
  EXPECT_NEAR(doc_number(d, l1, "x", 1.0, 0.0), 10.0, 1e-6);

  // 4. Undo & redo stay in lockstep across doc_write_* mutations.
  ASSERT_TRUE(doc_undo_step(d, true));  // undo doc_unkey(y, 0.5)
  EXPECT_EQ(doc_keys(d, l1, "y"), 3);
  ASSERT_TRUE(doc_undo_step(d, false));  // redo doc_unkey(y, 0.5)
  EXPECT_EQ(doc_keys(d, l1, "y"), 2);

  // 5. Transform, retime, duplicate, and erase flush CoreDocument -> SQLite
  // identically (verified by forced reload from SQLite).
  const uint64_t scansBeforeMore = d.dag_state.sql_scans;
  ASSERT_TRUE(doc_transform_prop(d, l1, "y", 2.0, 1.0));
  ASSERT_TRUE(doc_retime_layer_keys(d, l1, 0.0, 1.0, 0.5));
  const int l2 = doc_duplicate_layer(d, l1);
  ASSERT_GT(l2, 0);
  EXPECT_EQ(d.dag_state.sql_scans, scansBeforeMore);
  EXPECT_EQ(doc_word(d, l2, "name"), "Hero");
  EXPECT_NEAR(doc_number(d, l2, "y", 0.5, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(d, l2, "y", 1.5, 0.0), 41.0, 1e-6);

  doc_core_invalidate(d);
  EXPECT_EQ(doc_word(d, l2, "name"), "Hero");
  EXPECT_NEAR(doc_number(d, l2, "y", 0.5, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(d, l2, "y", 1.5, 0.0), 41.0, 1e-6);
  ASSERT_TRUE(doc_erase_layer(d, l2));
  EXPECT_EQ(d.core.layer(l2), nullptr);
}

TEST(CoreBridge, CopyPropAndLayerZeroMarksGuidesKeepCoreCoherentWithZeroScans) {
  BridgeDoc env;
  Doc& d = *env.d;
  const int l1 = env.AddLayer("shape", "rect");
  doc_core_sync(d, 0.0, l1);
  const uint64_t scans = d.dag_state.sql_scans;

  // doc_copy_prop duplicates keyed properties and easings cleanly with 0 scans.
  ASSERT_TRUE(doc_write_key(d, l1, "js_src_amt", 0.0, 1.0, "Linear"));
  ASSERT_TRUE(doc_write_key(d, l1, "js_src_amt", 1.0, 5.0, "SlowOut"));
  ASSERT_TRUE(doc_copy_prop(d, l1, "js_src_amt", "js_dst_amt"));
  EXPECT_EQ(d.dag_state.sql_scans, scans);
  EXPECT_EQ(doc_keys(d, l1, "js_dst_amt"), 2);
  EXPECT_NEAR(doc_number(d, l1, "js_dst_amt", 1.0, 0.0), 5.0, 1e-6);

  // doc_work_is, doc_guide, and doc_mark_colour update layer 0 in CoreDocument
  // with zero full SQLite scans.
  ASSERT_TRUE(doc_work_is(d, 1.0, 4.0));
  double wIn = 0.0, wOut = 0.0;
  doc_work(d, &wIn, &wOut);
  EXPECT_NEAR(wIn, 1.0, 1e-6);
  EXPECT_NEAR(wOut, 4.0, 1e-6);
  EXPECT_EQ(d.dag_state.sql_scans, scans);

  ASSERT_TRUE(doc_guide(d, "x", 0.25, true));
  ASSERT_TRUE(doc_guide(d, "y", -0.5, true));
  EXPECT_EQ(doc_guides(d), "x 0.25\ny -0.5\n");
  ASSERT_TRUE(doc_guide(d, "x", 0.25, false));
  EXPECT_EQ(doc_guides(d), "y -0.5\n");
  EXPECT_EQ(d.dag_state.sql_scans, scans);

  ASSERT_TRUE(doc_mark(d, 2.0, "Beat"));
  ASSERT_TRUE(doc_mark_colour(d, 2.0, 4));
  EXPECT_EQ(doc_mark_colours(d), "2 4\n");
  ASSERT_TRUE(doc_mark_colour(d, 2.0, 0));
  EXPECT_EQ(doc_mark_colours(d), "");
}

}  // namespace
}  // namespace motolii
