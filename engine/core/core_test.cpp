// Unit tests for Motolii's minimal core: single-source CoreDocument
// transactions/SQLite persistence and 6-line Reactive DAG differential updates.
#include "core/dag.h"
#include "core/document.h"

#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <filesystem>
#include <string>
#include <vector>

#ifdef _WIN32
#include <process.h>
#else
#include <unistd.h>
#endif

namespace motolii::core {
namespace {

TEST(CoreDocument, TransactionCommitRollbackUndoRedoAreExact) {
  CoreDocument doc;
  const int a = doc.add_layer("shape", "Hero", LayerSpace::World25D);
  const int b = doc.add_layer("text", "Title", LayerSpace::Screen2D);
  ASSERT_TRUE(doc.layer(a)->postProcess);
  ASSERT_FALSE(doc.layer(b)->postProcess);

  // Switch 2D layer into camera post-processing explicitly.
  EXPECT_TRUE(doc.set_post_process(b, true));
  EXPECT_TRUE(doc.layer(b)->postProcess);

  // Hover-preview style transaction rolled back leaves zero trace and bumps versions.
  const uint64_t verBefore = doc.layer(a)->version;
  doc.begin_transaction();
  const std::string previewFx = doc.add_effect(a, "shelves/effects/glitch/Broken LCD.fs");
  EXPECT_FALSE(previewFx.empty());
  EXPECT_EQ(doc.layer(a)->effects.size(), 1u);
  EXPECT_TRUE(doc.rollback_transaction());
  EXPECT_TRUE(doc.layer(a)->effects.empty());
  EXPECT_GT(doc.layer(a)->version, verBefore);

  // Atomic multi-layer drag translates both layers in one undo step.
  EXPECT_TRUE(doc.translate_layers({a, b}, 12.5, -4.0));
  EXPECT_DOUBLE_EQ(doc.eval_number(a, "x", 0.0), 12.5);
  EXPECT_DOUBLE_EQ(doc.eval_number(a, "y", 0.0), -4.0);
  EXPECT_DOUBLE_EQ(doc.eval_number(b, "x", 0.0), 12.5);
  EXPECT_DOUBLE_EQ(doc.eval_number(b, "y", 0.0), -4.0);

  EXPECT_TRUE(doc.undo());
  EXPECT_DOUBLE_EQ(doc.eval_number(a, "x", 0.0), 0.0);
  EXPECT_DOUBLE_EQ(doc.eval_number(b, "x", 0.0), 0.0);
  EXPECT_TRUE(doc.redo());
  EXPECT_DOUBLE_EQ(doc.eval_number(a, "x", 0.0), 12.5);
  EXPECT_DOUBLE_EQ(doc.eval_number(b, "y", 0.0), -4.0);
}

TEST(CoreDocument, CleanSqliteRoundTripPreservesStateWithoutLegacyShims) {
  CoreDocument doc;
  doc.settings().width = 1280;
  doc.settings().height = 720;
  doc.settings().background = "101820";
  const int l1 = doc.add_layer("shape", "Card", LayerSpace::World25D);
  const int l2 = doc.add_layer("text", "Caption", LayerSpace::Screen2D);
  doc.set_parent(l2, l1);
  doc.set_post_process(l2, true);
  doc.set_word(l1, "fill", "ef4444");
  doc.set_keyframe(l1, "x", 0.0, 0.0);
  doc.set_keyframe(l1, "x", 2.0, 100.0);
  const std::string fxId = doc.add_effect(l1, "shelves/effects/stylize/sl_ascii_boxes.wgsl");
  doc.set_word(l1, fxId + ":effect_output", "luma_mask");

  static std::atomic<int> seq{0};
  const int pid =
#ifdef _WIN32
      _getpid();
#else
      static_cast<int>(getpid());
#endif
  const auto path = std::filesystem::temp_directory_path() /
                    ("motolii_core_test_" + std::to_string(pid) + "_" +
                     std::to_string(seq.fetch_add(1)) + ".motolii");
  std::string err;
  ASSERT_TRUE(doc.save_sqlite(path.generic_string(), &err)) << err;

  CoreDocument loaded;
  ASSERT_TRUE(loaded.load_sqlite(path.generic_string(), &err)) << err;
  std::filesystem::remove(path);

  EXPECT_EQ(loaded.settings().width, 1280);
  EXPECT_EQ(loaded.settings().height, 720);
  EXPECT_EQ(loaded.settings().background, "101820");
  ASSERT_EQ(loaded.layer_order().size(), 2u);
  EXPECT_EQ(loaded.layer(l2)->parent, l1);
  EXPECT_EQ(loaded.layer(l2)->space, LayerSpace::Screen2D);
  EXPECT_TRUE(loaded.layer(l2)->postProcess);
  EXPECT_EQ(loaded.eval_word(l1, "fill"), "ef4444");
  EXPECT_DOUBLE_EQ(loaded.eval_number(l1, "x", 1.0), 50.0);
  ASSERT_EQ(loaded.layer(l1)->effects.size(), 1u);
  EXPECT_EQ(loaded.layer(l1)->effects[0].id, fxId);
  EXPECT_EQ(loaded.eval_word(l1, fxId + ":effect_output"), "luma_mask");
}

TEST(CoreDag, DraggingOneLayerOfHundredSkipsAllOtherLayersAndOwnEffects) {
  CoreDocument doc;
  constexpr int kLayers = 100;
  std::vector<int> ids;
  ids.reserve(kLayers);
  for (int i = 0; i < kLayers; ++i) {
    const int id = doc.add_layer("shape");
    doc.add_effect(id, "shelves/effects/stylize/sl_ascii_boxes.wgsl");
    ids.push_back(id);
  }

  DagGraph dag;
  int transformRuns = 0, sourceRuns = 0, fxRuns = 0, boardRuns = 0;
  LayerDagHooks hooks;
  hooks.onTransform = [&](int) { ++transformRuns; };
  hooks.onSource = [&](int) { ++sourceRuns; };
  hooks.onEffect = [&](int, const std::string&) { ++fxRuns; };
  hooks.onBoard = [&](int) { ++boardRuns; };

  auto boards = sync_document_dag(dag, doc, 0.0, ids[42], hooks);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_EQ(transformRuns, kLayers);
  EXPECT_EQ(sourceRuns, kLayers);
  EXPECT_EQ(fxRuns, kLayers);
  EXPECT_EQ(boardRuns, kLayers);

  // Drag layer 42's X coordinate: 0 sources, 0 effects, only 1 transform + 1 board.
  transformRuns = sourceRuns = fxRuns = boardRuns = 0;
  doc.set_number(ids[42], "x", 240.0);
  boards = sync_document_dag(dag, doc, 0.0, ids[42], hooks);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);
  EXPECT_EQ(transformRuns, 1);
  EXPECT_EQ(boardRuns, 1);
}

TEST(CoreDag, EditingThirdEffectStepSkipsSourceAndFirstTwoSteps) {
  CoreDocument doc;
  const int l = doc.add_layer("shape");
  const std::string f0 = doc.add_effect(l, "fx_a.wgsl");
  const std::string f1 = doc.add_effect(l, "fx_b.wgsl");
  const std::string f2 = doc.add_effect(l, "fx_c.wgsl");

  DagGraph dag;
  std::vector<std::string> ran;
  LayerDagHooks hooks;
  hooks.onSource = [&](int) { ran.push_back("source"); };
  hooks.onEffect = [&](int, const std::string& eid) { ran.push_back(eid); };

  auto boards = sync_document_dag(dag, doc, 0.0, l, hooks);
  for (uint32_t b : boards) dag.eval(b);
  ASSERT_EQ(ran.size(), 4u);

  ran.clear();
  doc.set_number(l, f2 + ":amount", 0.75);
  boards = sync_document_dag(dag, doc, 0.0, l, hooks);
  for (uint32_t b : boards) dag.eval(b);
  ASSERT_EQ(ran.size(), 1u);
  EXPECT_EQ(ran[0], f2);
}

TEST(CoreDag, ExternalMaskOrdersProducerBeforeConsumerAndGuardsCycles) {
  CoreDocument doc;
  const int consumer = doc.add_layer("shape", "Top");
  const int maskSrc = doc.add_layer("shape", "Mask");
  const std::string cFx = doc.add_effect(consumer, "invert.wgsl");
  doc.set_word(consumer, cFx + ":effect_mask", "layer");
  doc.set_number(consumer, cFx + ":effect_mask_layer", maskSrc);

  DagGraph dag;
  std::vector<std::string> order;
  LayerDagHooks hooks;
  hooks.onSource = [&](int lid) { order.push_back("src:" + std::to_string(lid)); };
  hooks.onEffect = [&](int lid, const std::string&) {
    order.push_back("fx:" + std::to_string(lid));
  };

  auto boards = sync_document_dag(dag, doc, 0.0, consumer, hooks);
  // Evaluate consumer first; DAG must still compute maskSrc before consumer's FX.
  dag.eval(boards[0]);
  const auto maskPos = std::find(order.begin(), order.end(),
                                 "src:" + std::to_string(maskSrc));
  const auto fxPos = std::find(order.begin(), order.end(),
                               "fx:" + std::to_string(consumer));
  ASSERT_NE(maskPos, order.end());
  ASSERT_NE(fxPos, order.end());
  EXPECT_LT(maskPos, fxPos);
  EXPECT_FALSE(dag.saw_cycle());

  // Mutual mask cycle must terminate cleanly and report `saw_cycle()`.
  const std::string mFx = doc.add_effect(maskSrc, "blur.wgsl");
  doc.set_word(maskSrc, mFx + ":effect_mask", "layer");
  doc.set_number(maskSrc, mFx + ":effect_mask_layer", consumer);
  boards = sync_document_dag(dag, doc, 0.0, consumer, hooks);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_TRUE(dag.saw_cycle());
}

TEST(CoreDocument, LiveOverlayIsolatesCommittedStateAndDrivesDagIncrementally) {
  CoreDocument doc;
  const int a = doc.add_layer("shape", "Hero", LayerSpace::World25D);
  const int b = doc.add_layer("shape", "Other", LayerSpace::World25D);
  doc.set_number(a, "x", 10.0);
  doc.set_word(a, "fill", "ff0000");
  doc.add_effect(a, "fx_blur.wgsl");

  DagGraph dag;
  int transformRuns = 0, sourceRuns = 0, fxRuns = 0;
  LayerDagHooks hooks;
  hooks.onTransform = [&](int) { ++transformRuns; };
  hooks.onSource = [&](int) { ++sourceRuns; };
  hooks.onEffect = [&](int, const std::string&) { ++fxRuns; };

  auto boards = sync_document_dag(dag, doc, 0.0, a, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 2);
  EXPECT_EQ(sourceRuns, 2);
  EXPECT_EQ(fxRuns, 1);

  // Apply non-destructive live overlay changing only `x` on layer `a`.
  const Layer* committedBefore = doc.committed_layer(a);
  ASSERT_NE(committedBefore, nullptr);
  PropertyMap overlayProps = committedBefore->properties;
  overlayProps["x"].number = 42.0;

  transformRuns = sourceRuns = fxRuns = 0;
  ASSERT_TRUE(doc.set_live_overlay(
      a, committedBefore->kind, committedBefore->name, committedBefore->parent,
      committedBefore->space, committedBefore->postProcess,
      committedBefore->start, committedBefore->duration,
      committedBefore->visible, committedBefore->effects, overlayProps));
  EXPECT_TRUE(doc.has_live_overlay(a));
  EXPECT_TRUE(doc.has_any_live_overlay());
  EXPECT_FALSE(doc.has_live_overlay(b));

  // Readers see live overlay; committed layer stays completely untouched.
  EXPECT_DOUBLE_EQ(doc.eval_number(a, "x", 0.0), 42.0);
  EXPECT_DOUBLE_EQ(doc.committed_layer(a)->properties.at("x").number, 10.0);

  // DAG sees ONLY layer `a`'s Transform change (0 Source, 0 FX, 0 Other layer).
  boards = sync_document_dag(dag, doc, 0.0, a, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 1);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);

  // SQLite persistence always serializes committed state, never live overlays.
  static std::atomic<int> seq{0};
  const int pid =
#ifdef _WIN32
      _getpid();
#else
      static_cast<int>(getpid());
#endif
  const auto path = std::filesystem::temp_directory_path() /
                    ("motolii_overlay_test_" + std::to_string(pid) + "_" +
                     std::to_string(seq.fetch_add(1)) + ".motolii");
  std::string err;
  ASSERT_TRUE(doc.save_sqlite(path.generic_string(), &err)) << err;
  CoreDocument loaded;
  ASSERT_TRUE(loaded.load_sqlite(path.generic_string(), &err)) << err;
  std::filesystem::remove(path);
  EXPECT_DOUBLE_EQ(loaded.eval_number(a, "x", 0.0), 10.0);

  // Clearing live overlay restores committed value with bumped version so DAG
  // recomputes ONLY Transform while skipping Source and Effects.
  transformRuns = sourceRuns = fxRuns = 0;
  ASSERT_TRUE(doc.clear_live_overlay(a));
  EXPECT_FALSE(doc.has_live_overlay(a));
  EXPECT_FALSE(doc.has_any_live_overlay());
  EXPECT_DOUBLE_EQ(doc.eval_number(a, "x", 0.0), 10.0);

  boards = sync_document_dag(dag, doc, 0.0, a, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 1);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);

  // Second clear is a clean no-op and idle sync does zero work.
  EXPECT_FALSE(doc.clear_live_overlay(a));
  transformRuns = sourceRuns = fxRuns = 0;
  boards = sync_document_dag(dag, doc, 0.0, a, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 0);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);
}

}  // namespace
}  // namespace motolii::core
