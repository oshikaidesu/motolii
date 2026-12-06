// Integration tests for doc_script_reads + doc_expressions_lay against a real
// in-memory SQLite Doc: verifies non-relation property access, layer metadata,
// hierarchy, camera, real ISF effect parameters, and pasted AE expressions.

#include "document/scripts/script_reads.h"

#include <gtest/gtest.h>
#include <sqlite3.h>

#include <cmath>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "community/script_runner/script_runner.h"
#include "document/cards.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/match/match_look.h"
#include "document/match/rebuild.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"
#include <thorvg.h>
#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {
namespace {

namespace fs = std::filesystem;

fs::path RepoRoot() {
  return fs::path(__FILE__)
      .parent_path()
      .parent_path()
      .parent_path()
      .parent_path();
}

struct MiniDoc {
  Doc* d = nullptr;
  MiniDoc() : d(new Doc) {
    doc_register_eval_host();
    sqlite3_open(":memory:", &d->file);
    sqlite3_exec(d->file,
                 "create table keyframe(layer integer, name text, at numeric, "
                 "value, easing text, primary key(layer, name, at)) "
                 "without rowid;",
                 nullptr, nullptr, nullptr);
  }
  void Say(int id, const char* name, const char* word) {
    sqlite3_exec(d->file,
                 sqlite3_mprintf("insert or replace into keyframe(layer, name, "
                                 "at, value) values(%d, %Q, 0.0, %Q)",
                                 id, name, word),
                 nullptr, nullptr, nullptr);
    doc_forget(*d);
  }
  void Put(int id, const char* name, double v, double at = 0.0) {
    sqlite3_exec(d->file,
                 sqlite3_mprintf("insert or replace into keyframe(layer, name, "
                                 "at, value) values(%d, %Q, %!.17g, %!.17g)",
                                 id, name, at, v),
                 nullptr, nullptr, nullptr);
    doc_forget(*d);
  }
};

struct TempJs {
  fs::path path;
  TempJs(const std::string& stem, const std::string& body)
      : path(fs::temp_directory_path() / ("motolii_doc_expr_" + stem + ".js")) {
    std::ofstream(path) << body;
  }
  ~TempJs() { fs::remove(path); }
};

TEST(ScriptReadsDoc, UnlocksAllPropertiesHierarchyCameraAndRealIsfEffect) {
  MiniDoc doc;
  // Stage settings: 24 fps, 120 BPM.
  doc.Put(0, "frame_rate", 24.0);
  doc.Put(0, "bpm", 120.0);
  doc.Put(0, "bpm_from", 0.5);

  // Layer 1: Leader shape with non-relation properties (scale_x, trim) and a
  // real ISF effect (Bright.fs).
  doc.Say(1, "kind", "shape");
  doc.Say(1, "name", "Leader");
  doc.Put(1, "scale_x", 1.0, 0.0);
  doc.Put(1, "scale_x", 3.0, 2.0);
  doc.Put(1, "trim", 0.42, 0.0);
  const std::string bright_fx =
      (RepoRoot() / "shelves" / "effects" / "color" / "Bright.fs")
          .generic_string();
  doc.Say(1, "fx", bright_fx.c_str());
  doc.Put(1, doc_screen_parameter(bright_fx, "bright").c_str(), 0.65, 0.0);

  // Layer 2: Child text layer parented to Leader.
  doc.Say(2, "kind", "text");
  doc.Say(2, "name", "Title");
  doc.Say(2, "text", "Motolii!");
  doc.Put(2, "parent", 1.0);

  // Layer 3: Active camera with custom distance & focal length.
  doc.Say(3, "kind", "camera");
  doc.Say(3, "name", "MainCam");
  doc.Put(3, "distance", 2.0);
  doc.Put(3, "focal_length", 24.0);

  TempJs js("all_props", R"js(
    function each(i, n, t, k) {
      const L = layer("Leader");
      const out = [
        L.scaleX,
        L.get("trim"),
        L.keys("scale_x").length,
        L.fx("Bright", "bright"),
        L.children.length,
        layer("Title").text.length,
        layer("Title").parent.id,
        stage.fps,
        stage.bpm,
        stage.beat,
        stage.camera().id,
        stage.camera().distance,
      ];
      return { x: out[i] };
    }
  )js");
  doc.Say(2, "script", js.path.generic_string().c_str());

  DocScript* sc = doc_script_of(*doc.d, js.path.generic_string());
  ASSERT_NE(sc, nullptr);
  ASSERT_NE(sc->run, nullptr);
  ASSERT_TRUE(sc->run->ok()) << sc->run->trouble();

  const auto copies = doc_copies_laid(*doc.d, 2, 12, 1.0);
  ASSERT_EQ(copies.size(), 12u);
  EXPECT_NEAR(copies[0].x, 2.0, 1e-6);   // scale_x linearly interpolated at t=1
  EXPECT_NEAR(copies[1].x, 0.42, 1e-6);  // trim
  EXPECT_DOUBLE_EQ(copies[2].x, 2.0);    // 2 keyframes on scale_x
  EXPECT_NEAR(copies[3].x, 0.65, 1e-6);  // Bright.fs -> bright
  EXPECT_DOUBLE_EQ(copies[4].x, 1.0);    // 1 child (Title)
  EXPECT_DOUBLE_EQ(copies[5].x, 8.0);    // "Motolii!".length
  EXPECT_DOUBLE_EQ(copies[6].x, 1.0);    // parent id
  EXPECT_DOUBLE_EQ(copies[7].x, 24.0);   // fps
  EXPECT_DOUBLE_EQ(copies[8].x, 120.0);  // bpm
  EXPECT_NEAR(copies[9].x, 1.0, 1e-6);   // (1.0 - 0.5) * 120 / 60 = 1 beat
  EXPECT_DOUBLE_EQ(copies[10].x, 3.0);   // camera layer id
  EXPECT_DOUBLE_EQ(copies[11].x, 2.0);   // camera distance
}

TEST(ScriptReadsDoc, PastedRawAeExpressionReadsOtherLayerAndLoopOut) {
  MiniDoc doc;
  doc.Put(0, "frame_rate", 30.0);

  // Layer 1: Leader animated in x from 0 to 2.0 over [0, 1].
  doc.Say(1, "kind", "shape");
  doc.Say(1, "name", "Leader");
  doc.Put(1, "x", 0.0, 0.0);
  doc.Put(1, "x", 2.0, 1.0);

  // Layer 2: Follower with a raw pasted AE expression (no each(), wrapped by
  // site_adapter.cpp) trailing Leader by 0.5 seconds!
  doc.Say(2, "kind", "shape");
  doc.Say(2, "name", "Follower");
  TempJs follow_ae(
      "raw_ae_follow",
      "thisComp.layer(\"Leader\").transform.position.valueAtTime(time - 0.5)");
  doc.Say(2, "script", follow_ae.path.generic_string().c_str());

  DocScript* sc = doc_script_of(*doc.d, follow_ae.path.generic_string());
  ASSERT_NE(sc, nullptr);
  ASSERT_NE(sc->run, nullptr);
  ASSERT_TRUE(sc->run->ok()) << sc->run->trouble();

  // At t = 1.0, Leader was at x = 1.0 at t = 0.5 -> Follower delta x == 1.0.
  const auto copies = doc_copies_laid(*doc.d, 2, 1, 1.0);
  ASSERT_EQ(copies.size(), 1u);
  EXPECT_NEAR(copies[0].x, 1.0, 1e-5);

  // Layer 3: Raw pasted AE loopOut("pingpong") on rotation.
  doc.Say(3, "kind", "shape");
  doc.Say(3, "name", "Spinner");
  doc.Put(3, "rotate", 0.0, 0.0);
  doc.Put(3, "rotate", -100.0, 1.0);
  TempJs loop_ae("raw_ae_loop",
                 "// --property:rotation\nloopOut(\"pingpong\")");
  doc.Say(3, "script", loop_ae.path.generic_string().c_str());

  DocScript* sc_loop = doc_script_of(*doc.d, loop_ae.path.generic_string());
  ASSERT_NE(sc_loop, nullptr);
  ASSERT_NE(sc_loop->run, nullptr);
  ASSERT_TRUE(sc_loop->run->ok()) << sc_loop->run->trouble();

  // At t = 1.25: base rotate is -100 (held), AE loopOut("pingpong") gives +75
  // -> target rotate = -75, so delta = +25 degrees!
  const auto loop_copies = doc_copies_laid(*doc.d, 3, 1, 1.25);
  ASSERT_EQ(loop_copies.size(), 1u);
  EXPECT_NEAR(loop_copies[0].rotate, 25.0, 1e-3);
}

TEST(ScriptReadsDoc, Sketch2DReadsLiveLayersAndEncodesLineDash) {
  MiniDoc doc;
  doc.Say(1, "kind", "shape");
  doc.Say(1, "name", "Target");
  doc.Put(1, "x", 0.0, 0.0);

  TempJs sketch("live_hud_2d", R"js(
    function setup() {
      createCanvas(1920, 1080);
    }
    function draw() {
      clear();
      const target = layer("Target");
      const x = 100 + target.x * 100 + stage.time * 50;
      const y = 200;
      noFill();
      stroke(255, 0, 0);
      strokeWeight(2);
      drawingContext.setLineDash([8, 4]);
      line(x, y, x + 50, y);
    }
  )js");

  const std::string p5 =
      (RepoRoot() / "engine" / "third_party" / "js" / "p5" / "p5.min.js")
          .generic_string();
  Script run(sketch.path.generic_string(), p5);
  ASSERT_TRUE(run.ok()) << run.trouble();
  ASSERT_TRUE(run.flat());
  ASSERT_TRUE(run.asks());

  doc_script_reads(*doc.d, run);
  run.set_host_context(2, 0.0, 0.0, 60.0, 1920.0, 1080.0, 8.0, 2.0 / 1080.0);

  auto find_stroke = [](const std::vector<double>& o, double* x0,
                        std::vector<double>* more_out) -> bool {
    for (size_t i = 1; i + 12 <= o.size();) {
      const double* p = &o[i];
      const size_t n = (size_t)p[9], more = (size_t)p[10];
      if (p[0] == 2.0 && n >= 3 && p[12] == 0.0) {
        *x0 = p[13];
        more_out->assign(p + 12 + n, p + 12 + n + more);
        return true;
      }
      i += 12 + n + more;
    }
    return false;
  };

  double x0 = 0.0;
  std::vector<double> more;
  const auto p0 = run.paints_live(0, 0.0);
  ASSERT_TRUE(find_stroke(p0, &x0, &more));
  EXPECT_NEAR(x0, 100.0, 1e-4);
  // Dash payload: [4, offset, count, seg0, seg1].
  ASSERT_GE(more.size(), 5u);
  EXPECT_DOUBLE_EQ(more[0], 4.0);
  EXPECT_DOUBLE_EQ(more[2], 2.0);
  EXPECT_NEAR(more[3], 8.0, 1e-4);
  EXPECT_NEAR(more[4], 4.0, 1e-4);

  // Move Target at the same frame 0 (like dragging on stage): must update
  // immediately without stale frame memoization.
  doc.Put(1, "x", 2.0, 0.0);
  const auto p1 = run.paints_live(0, 0.0);
  ASSERT_TRUE(find_stroke(p1, &x0, &more));
  EXPECT_NEAR(x0, 300.0, 1e-4);

  // Advance to t = 1.0s: stage.time contributes +50 px.
  run.set_host_context(2, 1.0, 0.0, 60.0, 1920.0, 1080.0, 8.0, 2.0 / 1080.0);
  const auto p2 = run.paints_live(60, 1.0);
  ASSERT_TRUE(find_stroke(p2, &x0, &more));
  EXPECT_NEAR(x0, 350.0, 1e-4);
}

TEST(ScriptReadsDoc, Sketch2DExposesTrackParamsToCardsAndDraw) {
  MiniDoc doc;
  TempJs sketch(
      "track_params_2d",
      "// --track@ringRadius:Ring Radius,20,400,120\n"
      "// --select@mode:Mode,solid dashed\n"
      "function setup() {\n"
      "  createCanvas(1920, 1080);\n"
      "}\n"
      "function draw() {\n"
      "  clear();\n"
      "  noFill();\n"
      "  stroke(255, 0, 0);\n"
      "  strokeWeight(2);\n"
      "  if (params.mode === \"dashed\") drawingContext.setLineDash([6, 4]);\n"
      "  else drawingContext.setLineDash([]);\n"
      "  line(ringRadius, 100, ringRadius + 40, 100);\n"
      "}\n");

  doc.Say(1, "kind", "image");
  doc.Say(1, "file", sketch.path.generic_string().c_str());

  // Header --track@ and --select@ must appear on the layer's Script card.
  const std::string cards = doc_cards_of(*doc.d, 1);
  EXPECT_NE(cards.find("js_ringRadius"), std::string::npos) << cards;
  EXPECT_NE(cards.find("js_mode"), std::string::npos) << cards;

  const std::string p5 =
      (RepoRoot() / "engine" / "third_party" / "js" / "p5" / "p5.min.js")
          .generic_string();
  Script run(sketch.path.generic_string(), p5);
  ASSERT_TRUE(run.ok()) << run.trouble();
  run.set_host_context(1, 0.0, 0.0, 60.0, 1920.0, 1080.0, 8.0, 2.0 / 1080.0);
  run.set_host_params({{"ringRadius", 260.0}}, {{"mode", "dashed"}});

  const auto o = run.paints_live(0, 0.0);
  bool found = false;
  for (size_t i = 1; i + 12 <= o.size();) {
    const double* p = &o[i];
    const size_t n = (size_t)p[9], more = (size_t)p[10];
    if (p[0] == 2.0 && n >= 3 && p[12] == 0.0) {
      EXPECT_NEAR(p[13], 260.0, 1e-4);
      ASSERT_GE(more, 5u);
      EXPECT_DOUBLE_EQ(p[12 + n], 4.0);
      found = true;
      break;
    }
    i += 12 + n + more;
  }
  EXPECT_TRUE(found);
}

TEST(ScriptReadsDoc, LiveP5SketchSupportsTraceContoursBlobsAndSampleImage) {
  MiniDoc doc;
  TempJs sketch(
      "blob_source_2d",
      "function setup() {\n"
      "  createCanvas(200, 200);\n"
      "  pixelDensity(1);\n"
      "}\n"
      "function draw() {\n"
      "  background(0);\n"
      "  noStroke();\n"
      "  fill(255);\n"
      "  const dx = frameCount * 2;\n"
      "  circle(50 + dx, 60, 40);\n"
      "  circle(150, 140, 36);\n"
      "}\n");
  doc.Say(1, "kind", "image");
  doc.Say(1, "name", "Blobs");
  doc.Say(1, "file", sketch.path.generic_string().c_str());

  TempJs reader("blob_reader_expr", R"js(
    function each(i, n, t, k) {
      const L = layer("Blobs");
      const tr = L.traceContours(0.45, 0.01, t);
      const blobs = tr.blobs.slice().sort((a, b) => a.cy - b.cy);
      const px = L.sample([50, 60], [1, 1], true, t);
      const out = [
        blobs.length,
        blobs.length > 0 ? blobs[0].cx : -1,
        blobs.length > 0 ? blobs[0].area : 0,
        px[0],
      ];
      return { x: out[i] };
    }
  )js");
  doc.Say(2, "kind", "shape");
  doc.Say(2, "script", reader.path.generic_string().c_str());

  DocScript* sc = doc_script_of(*doc.d, reader.path.generic_string());
  ASSERT_NE(sc, nullptr);
  ASSERT_NE(sc->run, nullptr);
  ASSERT_TRUE(sc->run->ok()) << sc->run->trouble();

  const auto c0 = doc_copies_laid(*doc.d, 2, 4, 0.0);
  ASSERT_EQ(c0.size(), 4u);
  EXPECT_DOUBLE_EQ(c0[0].x, 2.0);        // 2 circles detected by OpenCV
  EXPECT_NEAR(c0[1].x, 0.25, 0.03);      // circle at x=50/200 = 0.25
  EXPECT_GT(c0[2].x, 0.01);              // non-trivial blob area
  EXPECT_GT(c0[3].x, 0.9);               // white pixel sampled at (50, 60)

  const auto c1 = doc_copies_laid(*doc.d, 2, 4, 0.5);  // frame ~30 -> dx=60 -> x=110/200=0.55
  ASSERT_EQ(c1.size(), 4u);
  EXPECT_DOUBLE_EQ(c1[0].x, 2.0);
  EXPECT_NEAR(c1[1].x, 0.55, 0.05);      // top blob tracked rightward cleanly!
  EXPECT_LT(c1[3].x, 0.1);               // (50, 60) is now black background
}

TEST(ScriptReadsDoc, PathDistancePrefersDeformedShapeOverPlainPrimitive) {
  static std::once_flag tvgOnce;
  std::call_once(tvgOnce, [] { tvg::Initializer::init(0); });

  MiniDoc doc;
  doc.Say(1, "kind", "shape");
  doc.Say(1, "name", "Deformed");

  // `plain` is a small centered square [40..60]x[40..60] inside 100x100, while
  // `shape` is deformed to fill [5..95]x[5..95] (so stage point (0.35, 0) is
  // OUTSIDE plain yet INSIDE the deformed shape).
  Canvas2D canvas{};
  canvas.plainHigh = 100.f;
  canvas.wideBy = 1.f;
  canvas.ownHalf = {0.5f, 0.5f};
  canvas.plain = {tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
                  tvg::PathCommand::LineTo, tvg::PathCommand::LineTo,
                  tvg::PathCommand::Close};
  canvas.plainAt = {{40.f, 40.f}, {60.f, 40.f}, {60.f, 60.f}, {40.f, 60.f}};
  tvg::Shape* deformed = tvg::Shape::gen();
  deformed->moveTo(5.f, 5.f);
  deformed->lineTo(95.f, 5.f);
  deformed->lineTo(95.f, 95.f);
  deformed->lineTo(5.f, 95.f);
  deformed->close();
  canvas.shape = deformed;
  doc.d->on_stage.shown[1].drawn = &canvas;

  TempJs reader("deformed_sdf_reader", R"js(
    function each(i, n, t, k) {
      const r = layer("Deformed").distanceToPath([0.35, 0.0], t);
      return { x: r.distance, y: r.inside ? 1 : 0 };
    }
  )js");
  doc.Say(2, "kind", "shape");
  doc.Say(2, "script", reader.path.generic_string().c_str());

  DocScript* sc = doc_script_of(*doc.d, reader.path.generic_string());
  ASSERT_NE(sc, nullptr);
  ASSERT_NE(sc->run, nullptr);
  ASSERT_TRUE(sc->run->ok()) << sc->run->trouble();

  const auto copies = doc_copies_laid(*doc.d, 2, 1, 0.0);
  ASSERT_EQ(copies.size(), 1u);
  // Point (0.35, 0) is inside [5..95] -> negative signed distance (~ -0.10).
  EXPECT_LT(copies[0].x, -0.05);
  EXPECT_DOUBLE_EQ(copies[0].y, 1.0);

  doc.d->on_stage.shown.erase(1);
  tvg::Paint::rel(deformed);
}

TEST(ScriptReadsDoc, PathDistanceSlicesIndividualSplitLetterCopies) {
  static std::once_flag tvgOnce;
  std::call_once(tvgOnce, [] { tvg::Initializer::init(0); });

  MiniDoc doc;
  doc.Say(1, "kind", "text");
  doc.Say(1, "name", "SplitWord");

  // Two split glyphs in a 200x100 path box: letter 0 at x=[10..80], letter 1
  // at x=[120..190]. Stage sheet is 2.0 wide x 1.0 tall ([-1..1] x [-0.5..0.5]).
  Canvas2D canvas{};
  canvas.plainHigh = 100.f;
  canvas.wideBy = 2.f;
  canvas.ownHalf = {1.f, 0.5f};
  canvas.letters = {{0.f, 0.5f}, {0.5f, 1.f}};
  tvg::Shape* glyphs = tvg::Shape::gen();
  glyphs->moveTo(10.f, 20.f);
  glyphs->lineTo(80.f, 20.f);
  glyphs->lineTo(80.f, 80.f);
  glyphs->lineTo(10.f, 80.f);
  glyphs->close();
  glyphs->moveTo(120.f, 20.f);
  glyphs->lineTo(190.f, 20.f);
  glyphs->lineTo(190.f, 80.f);
  glyphs->lineTo(120.f, 80.f);
  glyphs->close();
  canvas.shape = glyphs;
  doc.d->on_stage.shown[1].drawn = &canvas;

  TempJs reader("split_copy_sdf_reader", R"js(
    function each(i, n, t, k) {
      const L = layer("SplitWord");
      // Point (-0.55, 0) is inside letter 0 and outside letter 1.
      const r0 = L.distanceToPath([-0.55, 0.0], t, 0);
      const r1 = L.distanceToPath([-0.55, 0.0], t, 1);
      return { x: i === 0 ? (r0.inside ? 1 : 0) : (r1.inside ? 1 : 0),
               y: i === 0 ? r0.distance : r1.distance };
    }
  )js");
  doc.Say(2, "kind", "shape");
  doc.Say(2, "script", reader.path.generic_string().c_str());

  DocScript* sc = doc_script_of(*doc.d, reader.path.generic_string());
  ASSERT_NE(sc, nullptr);
  ASSERT_NE(sc->run, nullptr);
  ASSERT_TRUE(sc->run->ok()) << sc->run->trouble();

  const auto copies = doc_copies_laid(*doc.d, 2, 2, 0.0);
  ASSERT_EQ(copies.size(), 2u);
  EXPECT_DOUBLE_EQ(copies[0].x, 1.0);
  EXPECT_LT(copies[0].y, -0.05);
  EXPECT_DOUBLE_EQ(copies[1].x, 0.0);
  EXPECT_GT(copies[1].y, 0.5);

  doc.d->on_stage.shown.erase(1);
  tvg::Paint::rel(glyphs);
}

TEST(ScriptReadsDoc, PathDistanceEvaluatesKeyframedDeformationAtArbitraryTime) {
  static std::once_flag tvgOnce;
  std::call_once(tvgOnce, [] { tvg::Initializer::init(0); });

  MiniDoc doc;
  doc.Say(1, "kind", "shape");
  doc.Say(1, "name", "Morph");
  // Offset grows the square outward from 0.0 at t=0 to +0.25 at t=1.
  doc.Put(1, "offset", 0.0, 0.0);
  doc.Put(1, "offset", 0.25, 1.0);

  // Plain square [30..70]x[30..70] inside 100x100 (stage [-0.2..0.2]).
  Canvas2D canvas{};
  canvas.plainHigh = 100.f;
  canvas.plainSide = 100.f;
  canvas.wideBy = 1.f;
  canvas.ownHalf = {0.5f, 0.5f};
  canvas.plain = {tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
                  tvg::PathCommand::LineTo, tvg::PathCommand::LineTo,
                  tvg::PathCommand::Close};
  canvas.plainAt = {{30.f, 30.f}, {70.f, 30.f}, {70.f, 70.f}, {30.f, 70.f}};
  tvg::Shape* s0 = tvg::Shape::gen();
  s0->appendPath(canvas.plain.data(), (uint32_t)canvas.plain.size(),
                 canvas.plainAt.data(), (uint32_t)canvas.plainAt.size());
  canvas.shape = s0;
  doc.d->on_stage.shown[1].drawn = &canvas;

  TempJs reader("time_deform_sdf_reader", R"js(
    function each(i, n, t, k) {
      const L = layer("Morph");
      // Point (0.32, 0) is outside at t=0 (half-width 0.20) and inside at t=1
      // (offset +0.25 -> half-width ~0.45), even though canvas.shape is at t=0.
      const r = L.distanceToPath([0.32, 0.0], i === 0 ? 0.0 : 1.0);
      return { x: r.distance, y: r.inside ? 1 : 0 };
    }
  )js");
  doc.Say(2, "kind", "shape");
  doc.Say(2, "script", reader.path.generic_string().c_str());

  DocScript* sc = doc_script_of(*doc.d, reader.path.generic_string());
  ASSERT_NE(sc, nullptr);
  ASSERT_NE(sc->run, nullptr);
  ASSERT_TRUE(sc->run->ok()) << sc->run->trouble();

  const auto copies = doc_copies_laid(*doc.d, 2, 2, 0.0);
  ASSERT_EQ(copies.size(), 2u);
  EXPECT_GT(copies[0].x, 0.05);
  EXPECT_DOUBLE_EQ(copies[0].y, 0.0);
  EXPECT_LT(copies[1].x, -0.05);
  EXPECT_DOUBLE_EQ(copies[1].y, 1.0);

  doc.d->on_stage.shown.erase(1);
  tvg::Paint::rel(s0);
}

TEST(ScriptReadsDoc, TextStylesChainsAndDoesNotAutoSplitText) {
  MiniDoc doc;
  doc.Say(1, "kind", "text");
  doc.Say(1, "name", "Headline");
  doc.Say(1, "text", "Sales 2026");
  doc.Say(1, "text_styles", "@kanji color: #aaaaaa");

  TempJs s1("text_styles_1", R"js(
    function textStyles(t, k, value) {
      const sz = Math.round(100 + t * 50);
      return [value, styleRule(/\d+/, { size: sz, color: '#ff8a3d' })];
    }
  )js");
  TempJs s2("text_styles_2", R"js(
    function textStyles(t, k, value) {
      return [value, styleRule(/Sales/i, { tracking: 0.1 })];
    }
  )js");
  const std::string fxBoth =
      s1.path.generic_string() + " " + s2.path.generic_string();
  doc.Say(1, "fx", fxBoth.c_str());

  bool moves = false;
  const std::string at0 = doc_text_styles_shown(*doc.d, 1, 0.0, &moves);
  EXPECT_TRUE(moves);
  EXPECT_NE(at0.find("@kanji color: #aaaaaa"), std::string::npos) << at0;
  EXPECT_NE(at0.find("@/\\d+/ font-size: 100%; color: #ff8a3d"),
            std::string::npos)
      << at0;
  EXPECT_NE(at0.find("@/Sales/i letter-spacing: 0.1em"), std::string::npos)
      << at0;

  const std::string at1 = doc_text_styles_shown(*doc.d, 1, 1.0, &moves);
  EXPECT_TRUE(moves);
  EXPECT_NE(at1.find("@/\\d+/ font-size: 150%; color: #ff8a3d"),
            std::string::npos)
      << at1;
  EXPECT_NE(at0, at1);

  // textStyles()-only expressions must NOT trigger automatic fx.split = true.
  Stage dummyStage{};
  dummyStage.now = 0.0;
  doc.d->stage = &dummyStage;
  LayerBuild buildStylesOnly{*doc.d, dummyStage, 1};
  buildStylesOnly.kind = "text";
  match_flat_look(buildStylesOnly);
  EXPECT_FALSE(buildStylesOnly.fx.split);

  // Adding an expression with each() restores automatic fx.split = true.
  TempJs mover("text_each_mover", R"js(
    function each(i, n, t, k) { return { y: Math.sin(t + i) * 0.1 }; }
  )js");
  const std::string fxWithEach = fxBoth + " " + mover.path.generic_string();
  doc.Say(1, "fx", fxWithEach.c_str());
  LayerBuild buildWithEach{*doc.d, dummyStage, 1};
  buildWithEach.kind = "text";
  match_flat_look(buildWithEach);
  EXPECT_TRUE(buildWithEach.fx.split);
  doc.d->stage = nullptr;
}

}  // namespace
}  // namespace motolii
