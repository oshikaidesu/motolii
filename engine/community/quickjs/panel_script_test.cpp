#include "community/quickjs/panel_script.h"

#include <gtest/gtest.h>

#include <tuple>
#include <string>

#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

TEST(PanelScript, RendersDeclarativeUiTreeAndRunsActions) {
  const std::string src = R"JS(
    function render(ctx) {
      const step = (ctx.state && ctx.state.step) || 4;
      return ui.column([
        ui.badge(ctx.selected.length + " selected"),
        ui.number("Step", step, { id: "step", min: 1, max: 30, unit: "f" }),
        ui.button("Apply", "apply", { accent: true }),
      ]);
    }
    function onAction(action, ctx) {
      if (action.id === "step") return { state: { step: action.value } };
      if (action.id === "apply") {
        const step = (ctx.state && ctx.state.step) || 4;
        return {
          notice: "Applied",
          ops: ctx.selected.map((id, i) => ({
            op: "set", layer: id, name: "start", value: i * step / ctx.fps
          })),
        };
      }
      return {};
    }
  )JS";

  std::string err;
  const std::string ctx =
      R"JSON({"fps":30,"selected":[1,2],"state":{"step":6}})JSON";
  const std::string tree = panel_eval_render_source(src, "test.js", ctx, &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(tree.find("\"type\":\"column\""), std::string::npos) << tree;
  EXPECT_NE(tree.find("\"2 selected\""), std::string::npos) << tree;
  EXPECT_NE(tree.find("\"value\":6"), std::string::npos) << tree;

  const std::string res = panel_eval_action_source(
      src, "test.js", R"JSON({"id":"apply"})JSON", ctx, &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(res.find("\"notice\":\"Applied\""), std::string::npos) << res;
  EXPECT_NE(res.find("\"op\":\"set\""), std::string::npos) << res;
  EXPECT_NE(res.find("\"value\":0.2"), std::string::npos) << res;
}

TEST(PanelScript, StopsRunawayInfiniteLoopSafely) {
  const std::string src = "function render(ctx) { while (true) {} }";
  std::string err;
  const std::string out = panel_eval_render_source(src, "hang.js", "{}", &err);
  EXPECT_TRUE(out.empty());
  EXPECT_NE(err.find("timed out"), std::string::npos) << err;
}

TEST(PanelScript, ReportsMissingRenderFunctionCleanly) {
  std::string err;
  const std::string out =
      panel_eval_render_source("const x = 1;", "empty.js", "{}", &err);
  EXPECT_TRUE(out.empty());
  EXPECT_NE(err.find("render"), std::string::npos) << err;
}

TEST(PanelScript, ListsBundledShelfPanels) {
  const std::string listed = panel_list();
  EXPECT_NE(listed.find("Stagger\t"), std::string::npos) << listed;
  EXPECT_NE(listed.find("Quick Rig\t"), std::string::npos) << listed;
}

TEST(PanelScript, ResolvesSidecarCardUiAndEvaluatesVectorMapping) {
  const auto fx = doc_folders("effects").front() / "blur" / "Diagonal Blur.fs";
  const std::string ui = panel_card_ui_file(fx.generic_string());
  ASSERT_FALSE(ui.empty());
  EXPECT_NE(ui.find("Diagonal Blur.ui.js"), std::string::npos) << ui;

  std::string err;
  const std::string rendered = panel_eval_card_render(
      ui, R"JSON({"params":{"width":0.5,"angle":0}})JSON", &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(rendered.find("\"hide\":[\"width\",\"angle\"]"), std::string::npos)
      << rendered;
  EXPECT_NE(rendered.find("\"type\":\"svg\""), std::string::npos) << rendered;

  const std::string act = panel_eval_card_action(
      ui, R"JSON({"id":"compass","value":{"x":0.5,"y":0.71}})JSON", "{}", &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(act.find("\"width\":0.5"), std::string::npos) << act;
  EXPECT_NE(act.find("\"angle\":0.5"), std::string::npos) << act;
}

TEST(PanelScript, ExpressionSidecarsExcludeFromShelfAndRenderCleanly) {
  // Sidecar `.ui.js` files must never show up as standalone expressions or
  // effects.
  for (const auto& p : doc_folder_files("expressions", ".js .css")) {
    const std::string name = p.filename().generic_string();
    EXPECT_FALSE(name.size() > 6 &&
                 name.compare(name.size() - 6, 6, ".ui.js") == 0)
        << name;
  }
  for (const auto& p : doc_folder_files("effects", ".wgsl .fs .mjs .js")) {
    const std::string name = p.filename().generic_string();
    EXPECT_FALSE(name.size() > 6 &&
                 name.compare(name.size() - 6, 6, ".ui.js") == 0)
        << name;
  }

  // Every bundled Expression `.ui.js` template resolves and renders a valid
  // ui.svg tree.
  const auto exprDir = doc_folders("expressions").front();
  for (const char* expr : {"rigid_body.js", "wind.js", "Field.vism", "wave.js",
                           "rise_to_sound.js", "Scale_Assist.js", "lyric.js"}) {
    const std::string uiFile =
        panel_card_ui_file((exprDir / expr).generic_string());
    ASSERT_FALSE(uiFile.empty()) << expr;
    std::string err;
    const std::string tree =
        panel_eval_card_render(uiFile, R"JSON({"params":{}})JSON", &err);
    ASSERT_TRUE(err.empty()) << expr << ": " << err;
    EXPECT_NE(tree.find("\"type\":\"svg\""), std::string::npos)
        << expr << ": " << tree;
  }

  // Jolt Rigid Body mode toggle switches Mass cleanly between 0 (Floor) and 1
  // (Dynamic).
  const std::string rbUi =
      panel_card_ui_file((exprDir / "rigid_body.js").generic_string());
  std::string err;
  const std::string floorAct = panel_eval_card_action(
      rbUi, R"JSON({"id":"mode","value":"Floor (Static)"})JSON", "{}", &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(floorAct.find("\"mass\":0"), std::string::npos) << floorAct;

  // Rise to Sound multi-handle drag (`ctx.state.drag`) and live `ctx.audio`
  // rendering.
  const std::string audioUi =
      panel_card_ui_file((exprDir / "rise_to_sound.js").generic_string());
  const std::string liveTree = panel_eval_card_render(
      audioUi,
      R"JSON({"params":{"start":60,"end":1800},"audio":[0.2,0.5,0.9,0.7,0.4,0.3,0.2,0.1]})JSON",
      &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(liveTree.find("LIVE"), std::string::npos) << liveTree;

  // Grabbing near the lower edge (~u=0.17 for 60Hz) sets ephemeral
  // `state.drag="lo"`.
  const std::string grabLo = panel_eval_card_action(
      audioUi,
      R"JSON({"id":"band","value":{"x":0.18,"y":0.5,"phase":"down"}})JSON",
      R"JSON({"params":{"start":60,"end":1800},"state":{}})JSON", &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(grabLo.find("\"drag\":\"lo\""), std::string::npos) << grabLo;
}

TEST(PanelScript, EvaluatesVismShowcaseAndNewUiPreludeHelpers) {
  const std::string listed = panel_list();
  EXPECT_NE(listed.find("Vism Showcase\t"), std::string::npos) << listed;

  const auto panelPath = doc_folders("panels").front() / "Vism Showcase.js";
  std::string err;
  for (const char* skin : {"Pop 3D", "Wavetable", "Hardware", "Beat Sync",
                           "GPU Shader", "Rig Picker", "Pro Curve", "Kawaii"}) {
    const std::string ctx =
        std::string(R"JSON({"state":{"skin":")JSON") + skin + R"JSON("}})JSON";
    const std::string tree =
        panel_eval_render(panelPath.generic_string(), ctx, &err);
    ASSERT_TRUE(err.empty()) << skin << ": " << err;
    EXPECT_NE(tree.find("\"type\":\"box\""), std::string::npos) << skin;
  }

  // Flagship bundled Vism effect sidecars resolve, render surface + controls,
  // and handle presets.
  const auto fxDir = doc_folders("effects").front();
  for (const auto& [rel, actionId, expectedParam] :
       std::initializer_list<std::tuple<const char*, const char*, const char*>>{
           {"glitch/VHS Glitch.fs", "p:track", "\"analogDistort\":3.5"},
           {"stylize/Bloom.fs", "p:dreamy", "\"intensity\":0.58"},
           {"color/Chroma Zoom.fs", "p:punch", "\"master_zoom\":1.18"},
       }) {
    const std::string uiFile =
        panel_card_ui_file((fxDir / rel).generic_string());
    ASSERT_FALSE(uiFile.empty()) << rel;
    const std::string tree =
        panel_eval_card_render(uiFile, R"JSON({"params":{}})JSON", &err);
    ASSERT_TRUE(err.empty()) << rel << ": " << err;
    EXPECT_NE(tree.find("\"surface\""), std::string::npos) << rel;
    const std::string act = panel_eval_card_action(
        uiFile, std::string(R"JSON({"id":")JSON") + actionId + R"JSON("})JSON",
        R"JSON({"params":{}})JSON", &err);
    ASSERT_TRUE(err.empty()) << rel << ": " << err;
    EXPECT_NE(act.find(expectedParam), std::string::npos) << rel << ": " << act;
  }

  // Bundled Auto Lyric (Texflow-compatible Vism console) lists, renders all 4
  // modes, and emits ops.
  EXPECT_NE(listed.find("Auto Lyric\t"), std::string::npos) << listed;
  const auto lyricPath = doc_folders("panels").front() / "Auto Lyric.js";
  for (int mode = 0; mode < 4; ++mode) {
    const std::string ctx =
        std::string(
            R"JSON({"selected":[1],"layers":[{"id":1,"name":"L1","kind":"text","text":"テスト"}],"state":{"mode":)JSON") +
        std::to_string(mode) + R"JSON(}})JSON";
    const std::string tree =
        panel_eval_render(lyricPath.generic_string(), ctx, &err);
    ASSERT_TRUE(err.empty()) << "Auto Lyric mode " << mode << ": " << err;
    EXPECT_NE(tree.find("\"Auto Lyric\""), std::string::npos) << tree;
  }
  const std::string applyRes = panel_eval_action(
      lyricPath.generic_string(), R"JSON({"id":"apply"})JSON",
      R"JSON({"selected":[1],"layers":[{"id":1,"name":"L1","kind":"text","text":"テスト","fx":""}]})JSON",
      &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(applyRes.find("expressions/texflow.js"), std::string::npos)
      << applyRes;
  EXPECT_NE(applyRes.find("\"js_mode\""), std::string::npos) << applyRes;
}

TEST(PanelScript, ExposesUnifiedHostGlobalsStageLayerAudioInVism) {
  const std::string src = R"JS(
    function render(ctx) {
      const L = layer("Leader");
      const me = layer();
      return ui.box([
        ui.text(L.name + ":" + L.scaleX + ":" + me.id + ":" + stage.fps + ":" + stage.beat),
        ui.vu(audio.bass, { label: "BASS" }),
      ]);
    }
  )JS";
  const std::string ctx = R"JSON({
    "time": 1.5,
    "fps": 24,
    "bpm": 120,
    "selected": [2],
    "audio": [0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2, 0.1, 0.1],
    "layers": [
      {"id": 1, "name": "Leader", "kind": "shape", "scale_x": 1.75},
      {"id": 2, "name": "Follower", "kind": "text", "parent": 1}
    ]
  })JSON";
  std::string err;
  const std::string out =
      panel_eval_render_source(src, "vism_host.js", ctx, &err);
  ASSERT_TRUE(err.empty()) << err;
  EXPECT_NE(out.find("Leader:1.75:2:24:3"), std::string::npos) << out;
  EXPECT_NE(out.find("\"label\":\"BASS\""), std::string::npos) << out;
}

}  // namespace
}  // namespace motolii
