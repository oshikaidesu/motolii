// Unit tests for Motolii's minimal core: unified CoreDocument APIs, live
// drag overlays, in-place property mutations, and Reactive DAG updates.
#include "core/dag.h"
#include "core/document.h"
#include "core/layer_traits.h"

#include <gtest/gtest.h>

#include <algorithm>
#include <string>
#include <vector>

namespace motolii::core {
namespace {

Property num_prop(double v) {
  Property p;
  p.hasNumeric = true;
  p.number = v;
  return p;
}

Property word_prop(const std::string& w) {
  Property p;
  p.hasWord = true;
  p.isWord = true;
  p.word = w;
  return p;
}

void add_synced_layer(CoreDocument& doc, int id, const std::string& kind,
                      const std::string& name = "",
                      LayerSpace space = LayerSpace::World25D,
                      const std::vector<EffectStep>& effects = {},
                      const PropertyMap& props = {}) {
  doc.sync_layer(id, kind, name, 0, space, space != LayerSpace::Screen2D, 0.0,
                 kDefaultLayerDuration, true, effects, props);
  std::vector<int> ord = doc.layer_order();
  if (std::find(ord.begin(), ord.end(), id) == ord.end()) {
    ord.push_back(id);
    doc.set_layer_order(ord);
  }
}

void set_num(CoreDocument& doc, int id, const std::string& key, double v) {
  doc.mutate_layer_property(id, key, [&](PropertyMap& props,
                                         const std::string& k) {
    props[k] = num_prop(v);
    return true;
  });
}

void set_w(CoreDocument& doc, int id, const std::string& key,
           const std::string& w) {
  doc.mutate_layer_property(id, key, [&](PropertyMap& props,
                                         const std::string& k) {
    props[k] = word_prop(w);
    return true;
  });
}

TEST(CoreDocument, UnifiedSyncInPlaceMutationAndEasings) {
  CoreDocument doc;
  add_synced_layer(doc, 1, "shape", "Hero", LayerSpace::World25D);
  add_synced_layer(doc, 2, "text", "Title", LayerSpace::Screen2D);
  ASSERT_TRUE(doc.layer(1)->postProcess);
  ASSERT_FALSE(doc.layer(2)->postProcess);

  // Differential sync updates layer metadata while preserving untouched props.
  set_w(doc, 1, "fill", "ef4444");
  EXPECT_EQ(doc.eval_word(1, "fill"), "ef4444");
  const uint64_t fillVerBefore = doc.committed_layer(1)->properties.at("fill").version;
  set_num(doc, 1, "x", 12.5);
  EXPECT_EQ(doc.committed_layer(1)->properties.at("fill").version, fillVerBefore);
  EXPECT_DOUBLE_EQ(doc.eval_number(1, "x", 0.0), 12.5);

  // Re-writing the exact same value is a version no-op.
  const uint64_t revBefore = doc.revision();
  set_num(doc, 1, "x", 12.5);
  EXPECT_EQ(doc.revision(), revBefore);

  // Easing table CRUD.
  doc.set_easing("Snap", "u < 0.5 ? a : b");
  ASSERT_NE(doc.find_easing("Snap"), nullptr);
  EXPECT_EQ(*doc.find_easing("Snap"), "u < 0.5 ? a : b");
  EXPECT_TRUE(doc.sync_easings({}));
  EXPECT_EQ(doc.find_easing("Snap"), nullptr);

  // Erasing a layer removes it from committed state and layer order.
  EXPECT_TRUE(doc.erase_layer_entry(2));
  EXPECT_FALSE(doc.has_layer(2));
  EXPECT_EQ(doc.layer_order().size(), 1u);
}

TEST(CoreDag, DraggingOneLayerOfHundredSkipsAllOtherLayersAndOwnEffects) {
  CoreDocument doc;
  constexpr int kLayers = 100;
  std::vector<int> ids;
  ids.reserve(kLayers);
  for (int i = 1; i <= kLayers; ++i) {
    doc.sync_layer(i, "shape", "", 0, LayerSpace::World25D, true, 0.0,
                   kDefaultLayerDuration, true,
                   {{"fx_1", "shelves/effects/stylize/sl_ascii_boxes.wgsl", true,
                     1}},
                   {});
    ids.push_back(i);
  }
  doc.set_layer_order(ids);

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

  // Mutate layer 42's X in place: 0 sources, 0 effects, only 1 transform + 1 board.
  transformRuns = sourceRuns = fxRuns = boardRuns = 0;
  set_num(doc, ids[42], "x", 240.0);
  boards = sync_document_dag(dag, doc, 0.0, ids[42], hooks);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);
  EXPECT_EQ(transformRuns, 1);
  EXPECT_EQ(boardRuns, 1);
}

TEST(CoreDag, EditingThirdEffectStepSkipsSourceAndFirstTwoSteps) {
  CoreDocument doc;
  const std::vector<EffectStep> fx = {
      {"fx_0", "fx_a.wgsl", true, 1},
      {"fx_1", "fx_b.wgsl", true, 1},
      {"fx_2", "fx_c.wgsl", true, 1},
  };
  add_synced_layer(doc, 1, "shape", "Hero", LayerSpace::World25D, fx);

  DagGraph dag;
  std::vector<std::string> ran;
  LayerDagHooks hooks;
  hooks.onSource = [&](int) { ran.push_back("source"); };
  hooks.onEffect = [&](int, const std::string& eid) { ran.push_back(eid); };

  auto boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t b : boards) dag.eval(b);
  ASSERT_EQ(ran.size(), 4u);

  ran.clear();
  set_num(doc, 1, "fx_2:amount", 0.75);
  boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t b : boards) dag.eval(b);
  ASSERT_EQ(ran.size(), 1u);
  EXPECT_EQ(ran[0], "fx_2");
}

TEST(CoreDag, ExternalMaskOrdersProducerBeforeConsumerAndUsesEvalCallback) {
  CoreDocument doc;
  const int consumer = 1;
  const int maskSrc = 2;
  PropertyMap cProps;
  cProps["fx_1:effect_mask"] = word_prop("layer");
  cProps["fx_1:effect_mask_layer"] = num_prop(0.0);  // Overridden via callback
  add_synced_layer(doc, consumer, "shape", "Top", LayerSpace::World25D,
                   {{"fx_1", "invert.wgsl", true, 1}}, cProps);
  add_synced_layer(doc, maskSrc, "shape", "Mask", LayerSpace::World25D);

  DagGraph dag;
  std::vector<std::string> order;
  LayerDagHooks hooks;
  hooks.onSource = [&](int lid) { order.push_back("src:" + std::to_string(lid)); };
  hooks.onEffect = [&](int lid, const std::string&) {
    order.push_back("fx:" + std::to_string(lid));
  };
  // Custom EvalNumberFn overrides linear eval_number (simulating eased/expression track).
  EvalNumberFn evalNum = [&](int lid, const std::string& prop, double t,
                             double fallback) {
    if (lid == consumer && prop == "fx_1:effect_mask_layer")
      return (double)maskSrc;
    return doc.eval_number(lid, prop, t, fallback);
  };

  auto boards = sync_document_dag(dag, doc, 0.5, consumer, hooks, evalNum);
  dag.eval(boards[0]);
  const auto maskPos = std::find(order.begin(), order.end(), "src:2");
  const auto fxPos = std::find(order.begin(), order.end(), "fx:1");
  ASSERT_NE(maskPos, order.end());
  ASSERT_NE(fxPos, order.end());
  EXPECT_LT(maskPos, fxPos);
  EXPECT_FALSE(dag.saw_cycle());

  // Mutual mask cycle terminates cleanly and sets `saw_cycle()`.
  PropertyMap mProps;
  mProps["fx_2:effect_mask"] = word_prop("layer");
  mProps["fx_2:effect_mask_layer"] = num_prop(consumer);
  doc.sync_layer(maskSrc, "shape", "Mask", 0, LayerSpace::World25D, true, 0.0,
                 kDefaultLayerDuration, true, {{"fx_2", "blur.wgsl", true, 1}},
                 mProps);
  boards = sync_document_dag(dag, doc, 0.5, consumer, hooks, evalNum);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_TRUE(dag.saw_cycle());
}

TEST(CoreDocument, LiveOverlayIsolatesCommittedStateAndDrivesDagIncrementally) {
  CoreDocument doc;
  PropertyMap aProps;
  aProps["x"] = num_prop(10.0);
  aProps["fill"] = word_prop("ff0000");
  add_synced_layer(doc, 1, "shape", "Hero", LayerSpace::World25D,
                   {{"fx_1", "fx_blur.wgsl", true, 1}}, aProps);
  add_synced_layer(doc, 2, "shape", "Other", LayerSpace::World25D);

  DagGraph dag;
  int transformRuns = 0, sourceRuns = 0, fxRuns = 0;
  LayerDagHooks hooks;
  hooks.onTransform = [&](int) { ++transformRuns; };
  hooks.onSource = [&](int) { ++sourceRuns; };
  hooks.onEffect = [&](int, const std::string&) { ++fxRuns; };

  auto boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 2);
  EXPECT_EQ(sourceRuns, 2);
  EXPECT_EQ(fxRuns, 1);

  const Layer* committedBefore = doc.committed_layer(1);
  ASSERT_NE(committedBefore, nullptr);
  PropertyMap overlayProps = committedBefore->properties;
  overlayProps["x"].number = 42.0;

  transformRuns = sourceRuns = fxRuns = 0;
  ASSERT_TRUE(doc.set_live_overlay(
      1, committedBefore->kind, committedBefore->name, committedBefore->parent,
      committedBefore->space, committedBefore->postProcess,
      committedBefore->start, committedBefore->duration,
      committedBefore->visible, committedBefore->effects, overlayProps));
  EXPECT_TRUE(doc.has_live_overlay(1));
  EXPECT_TRUE(doc.has_any_live_overlay());
  EXPECT_FALSE(doc.has_live_overlay(2));

  EXPECT_DOUBLE_EQ(doc.eval_number(1, "x", 0.0), 42.0);
  EXPECT_DOUBLE_EQ(doc.committed_layer(1)->properties.at("x").number, 10.0);

  boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 1);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);

  transformRuns = sourceRuns = fxRuns = 0;
  ASSERT_TRUE(doc.clear_live_overlay(1));
  EXPECT_FALSE(doc.has_live_overlay(1));
  EXPECT_FALSE(doc.has_any_live_overlay());
  EXPECT_DOUBLE_EQ(doc.eval_number(1, "x", 0.0), 10.0);

  boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 1);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);

  EXPECT_FALSE(doc.clear_live_overlay(1));
  transformRuns = sourceRuns = fxRuns = 0;
  boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t bid : boards) dag.eval(bid);
  EXPECT_EQ(transformRuns, 0);
  EXPECT_EQ(sourceRuns, 0);
  EXPECT_EQ(fxRuns, 0);
}

TEST(CoreDocument, HierarchyIndexAndEachGroupDagPropagation) {
  CoreDocument doc;
  PropertyMap grpProps;
  grpProps["shape"] = word_prop("null");
  grpProps["group_apply"] = word_prop("each");
  grpProps["group_links"] = word_prop("2 999 3 2 1");  // self + missing + dup
  add_synced_layer(doc, 1, "shape", "EachGrp", LayerSpace::World25D, {},
                   grpProps);
  add_synced_layer(doc, 2, "shape", "MemberA", LayerSpace::World25D);
  add_synced_layer(doc, 3, "shape", "MemberB", LayerSpace::World25D);
  add_synced_layer(doc, 4, "shape", "Unlinked", LayerSpace::World25D);

  const HierarchyIndex& h = doc.hierarchy();
  EXPECT_TRUE(h.hasAnyEach);
  EXPECT_TRUE(h.is_each(1));
  EXPECT_FALSE(h.is_each(2));
  EXPECT_EQ(h.linked_of(1), (std::vector<int>{2, 3}));
  ASSERT_EQ(h.each_of(2).size(), 1u);
  EXPECT_EQ(h.each_of(2)[0].group, 1);
  EXPECT_EQ(h.each_of(2)[0].index, 0);
  EXPECT_EQ(h.each_of(2)[0].count, 2);
  ASSERT_EQ(h.each_of(3).size(), 1u);
  EXPECT_EQ(h.each_of(3)[0].index, 1);
  EXPECT_TRUE(h.each_of(4).empty());

  DagGraph dag;
  std::vector<int> transformed;
  LayerDagHooks hooks;
  hooks.onTransform = [&](int lid) { transformed.push_back(lid); };

  auto boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_EQ(transformed.size(), 4u);

  // Mutating the Each group's transform must dirty its linked members (2, 3)
  // while skipping unlinked layer 4!
  transformed.clear();
  set_num(doc, 1, "x", 50.0);
  boards = sync_document_dag(dag, doc, 0.0, 1, hooks);
  for (uint32_t b : boards) dag.eval(b);
  EXPECT_NE(std::find(transformed.begin(), transformed.end(), 1),
            transformed.end());
  EXPECT_NE(std::find(transformed.begin(), transformed.end(), 2),
            transformed.end());
  EXPECT_NE(std::find(transformed.begin(), transformed.end(), 3),
            transformed.end());
  EXPECT_EQ(std::find(transformed.begin(), transformed.end(), 4),
            transformed.end());
}

TEST(CoreTraits, LayerTraitsAndTransitionTablesAreComplete) {
  for (size_t i = 1; i < static_cast<size_t>(LayerKind::Count); ++i) {
    const LayerKind k = static_cast<LayerKind>(i);
    const LayerTraits& t = layer_traits(k);
    EXPECT_EQ(t.kind, k);
    EXPECT_EQ(parse_layer_kind(t.name), k);
  }
  EXPECT_EQ(parse_layer_kind("unknown"), LayerKind::Unknown);
  EXPECT_TRUE(is_audio_kind("video"));
  EXPECT_TRUE(is_audio_kind("audio"));
  EXPECT_FALSE(is_audio_kind("shape"));
  const LayerTraits nullTraits = layer_traits_for("shape", "null", "");
  EXPECT_FALSE(nullTraits.canFill);
  EXPECT_FALSE(nullTraits.canStroke);
  EXPECT_FALSE(nullTraits.canFlatLook);
  EXPECT_TRUE(layer_traits_for("image", "", ".png").canStroke);
  EXPECT_FALSE(layer_traits_for("image", "", ".svg").canStroke);

  for (size_t i = 0; i < static_cast<size_t>(Transition::Count); ++i) {
    const Transition tr = static_cast<Transition>(i);
    const char* name = transition_name(tr);
    ASSERT_NE(name, nullptr);
    EXPECT_EQ(parse_transition(name), tr);
  }
}

}  // namespace
}  // namespace motolii::core
