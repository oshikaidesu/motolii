// Coordinate continuity unit tests for text-to-path conversion, text explode
// (letters/strokes), pivot drag on paths, and split-text copy_on placement.

#include "document/edit/paths.h"

#include <filament/Camera.h>
#include <gtest/gtest.h>
#include <math/mat4.h>
#include <math/vec4.h>
#include <sqlite3.h>
#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/edit/easings_put.h"
#include "document/edit/elements.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/presets.h"
#include "document/edit/stroke_put.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_clipping.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/undo.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_extrude.h"
#include "stage/canvas/path_operations.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {
namespace {

namespace fs = std::filesystem;
namespace math = filament::math;

// Ensures Filament finds compiled .filamat files regardless of test cwd.
struct EngineCwdGuard {
  fs::path prev;
  EngineCwdGuard() : prev(fs::current_path()) {
    fs::path p = prev;
    for (int i = 0; i < 6; ++i) {
      if (fs::exists(p / "out/filament_webgpu/flat.filamat")) {
        fs::current_path(p / "out/filament_webgpu");
        return;
      }
      if (fs::exists(p / "engine/out/filament_webgpu/flat.filamat")) {
        fs::current_path(p / "engine/out/filament_webgpu");
        return;
      }
      if (!p.has_parent_path()) break;
      p = p.parent_path();
    }
  }
  ~EngineCwdGuard() {
    std::error_code ec;
    fs::current_path(prev, ec);
  }
};

std::string find_font(const char* rel) {
  fs::path p = fs::current_path();
  for (int i = 0; i < 6; ++i) {
    for (const fs::path& cand : {p / rel, p / "engine" / rel})
      if (fs::is_regular_file(cand)) return cand.generic_string();
    if (!p.has_parent_path()) break;
    p = p.parent_path();
  }
  return "";
}

struct StageDoc {
  EngineCwdGuard cwd;
  Stage stage;
  Doc* doc = nullptr;

  StageDoc(int w = 1280, int h = 720) : stage(open_stage(w, h)) {
    doc = doc_open(stage, ":memory:");
  }

  ~StageDoc() {
    if (doc) {
      doc_teardown(*doc);
      doc_close_file(*doc);
      delete doc;
    }
    close_stage(stage);
  }

  void Sync(double at = 0.0) {
    stage.now = at;
    ASSERT_TRUE(doc_match(*doc)) << doc->error;
    doc_evaluate(*doc, at);
  }
};

struct ScreenBox {
  double minX = 1e30, minY = 1e30, maxX = -1e30, maxY = -1e30;
  bool valid = false;

  void Include(const math::double2& p) {
    minX = std::min(minX, p.x);
    minY = std::min(minY, p.y);
    maxX = std::max(maxX, p.x);
    maxY = std::max(maxY, p.y);
    valid = true;
  }

  double cx() const { return 0.5 * (minX + maxX); }
  double cy() const { return 0.5 * (minY + maxY); }
  double w() const { return maxX - minX; }
  double h() const { return maxY - minY; }
};

ScreenBox mesh_screen_box(Doc& d, int layer, double now) {
  ScreenBox box;
  const auto it = d.on_stage.shown.find(layer);
  if (it == d.on_stage.shown.end() || !it->second.drawn) return box;
  const Canvas2D* drawn = it->second.drawn;
  const math::mat4 place = doc_shown_at(d, layer, now);
  if (drawn->cut && drawn->sheet) {
    for (const math::float3& v : drawn->sheet->pos) {
      const math::double3 w =
          (place * math::double4{v.x, v.y, v.z, 1.0}).xyz;
      box.Include(doc_seen(d, w));
    }
    return box;
  }
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  float pathW = 0.f;
  if (canvas_outline_path(drawn, &cmds, &cmdsCnt, &pts, &ptsCnt, &pathW) &&
      cmdsCnt > 0 && ptsCnt > 0) {
    auto include_path = [&](const tvg::PathCommand* c, uint32_t nc,
                            const tvg::Point* p, uint32_t np) {
      std::vector<std::vector<math::float2>> rings;
      path_to_rings(c, nc, p, rings, np);
      for (const auto& ring : rings) {
        for (const math::float2& pt : ring) {
          const double lx =
              ((double)pt.x - 0.5 * (double)pathW) / (double)drawn->plainHigh *
              (double)drawn->sheetHigh;
          const double ly =
              (0.5 * (double)drawn->plainHigh - (double)pt.y) /
              (double)drawn->plainHigh * (double)drawn->sheetHigh;
          const math::double3 w =
              (place * math::double4{lx, ly, 0.0, 1.0}).xyz;
          box.Include(doc_seen(d, w));
        }
      }
    };
    if (!drawn->fx.hollow) include_path(cmds, cmdsCnt, pts, ptsCnt);
    if (drawn->fx.hasEdge && drawn->livePrimaryStroke > 0.f &&
        drawn->strokeScale > 0.f) {
      std::vector<tvg::PathCommand> sCmds;
      std::vector<tvg::Point> sPts;
      const int cap =
          drawn->fx.cap < 0 ? (int)tvg::StrokeCap::Square : drawn->fx.cap;
      const int join =
          drawn->fx.join < 0 ? (int)tvg::StrokeJoin::Miter : drawn->fx.join;
      if (sk_stroke_outline(cmds, cmdsCnt, pts, ptsCnt,
                            drawn->livePrimaryStroke * drawn->strokeScale, cap,
                            join, sCmds, sPts)) {
        include_path(sCmds.data(), (uint32_t)sCmds.size(), sPts.data(),
                     (uint32_t)sPts.size());
      }
    }
    if (box.valid) return box;
  }
  if (drawn->sheet) {
    for (const math::float3& v : drawn->sheet->pos) {
      const math::double3 w =
          (place * math::double4{v.x, v.y, v.z, 1.0}).xyz;
      box.Include(doc_seen(d, w));
    }
  }
  return box;
}

ScreenBox group_screen_box(Doc& d, int grp, double now) {
  ScreenBox box;
  for (const int child : doc_under(d, grp)) {
    const ScreenBox cb = mesh_screen_box(d, child, now);
    if (!cb.valid) continue;
    box.Include({cb.minX, cb.minY});
    box.Include({cb.maxX, cb.maxY});
  }
  return box;
}

TEST(PathsContinuity, DocToPathPreservesDefaultAndTransformedTextBounds) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  // 1. Default new text (size = 0.5) with anchor_x = -1.0 (left-aligned pivot).
  const int t1 = doc_add(d, "text", font.c_str());
  ASSERT_GT(t1, 0);
  ASSERT_TRUE(doc_say(d, t1, "text", "Hello Path"));
  ASSERT_TRUE(doc_set(d, t1, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox before1 = mesh_screen_box(d, t1, 0.0);
  ASSERT_TRUE(before1.valid);
  ASSERT_GT(before1.w(), 20.0);

  ASSERT_TRUE(doc_to_path(d, t1)) << d.error;
  env.Sync(0.0);
  EXPECT_EQ(doc_word(d, t1, "kind"), "shape");
  EXPECT_EQ(doc_word(d, t1, "shape"), "path");
  EXPECT_NEAR(doc_number(d, t1, "size", 0.0, 1.0), 0.5, 1e-6);

  const ScreenBox after1 = mesh_screen_box(d, t1, 0.0);
  ASSERT_TRUE(after1.valid);
  EXPECT_NEAR(after1.cx(), before1.cx(), 0.25);
  EXPECT_NEAR(after1.cy(), before1.cy(), 0.25);
  EXPECT_NEAR(after1.w(), before1.w(), 0.25);
  EXPECT_NEAR(after1.h(), before1.h(), 0.25);

  // 2. Rotated, non-uniformly scaled text with size = 2.0 and non-zero anchor.
  const int t2 = doc_add(d, "text", font.c_str());
  ASSERT_GT(t2, 0);
  ASSERT_TRUE(doc_say(d, t2, "text", "Motolii"));
  ASSERT_TRUE(doc_set(d, t2, "size", 2.0));
  ASSERT_TRUE(doc_set(d, t2, "scale_x", 1.35));
  ASSERT_TRUE(doc_set(d, t2, "scale_y", 0.75));
  ASSERT_TRUE(doc_set(d, t2, "rotate", 32.0));
  ASSERT_TRUE(doc_set(d, t2, "x", 0.25));
  ASSERT_TRUE(doc_set(d, t2, "y", -0.18));
  ASSERT_TRUE(doc_set(d, t2, "anchor_x", -1.0));
  ASSERT_TRUE(doc_set(d, t2, "anchor_y", 0.5));
  env.Sync(0.0);
  const ScreenBox before2 = mesh_screen_box(d, t2, 0.0);
  ASSERT_TRUE(before2.valid);

  ASSERT_TRUE(doc_to_path(d, t2)) << d.error;
  env.Sync(0.0);
  const ScreenBox after2 = mesh_screen_box(d, t2, 0.0);
  ASSERT_TRUE(after2.valid);
  EXPECT_NEAR(after2.cx(), before2.cx(), 0.25);
  EXPECT_NEAR(after2.cy(), before2.cy(), 0.25);
  EXPECT_NEAR(after2.w(), before2.w(), 0.25);
  EXPECT_NEAR(after2.h(), before2.h(), 0.25);

  // 3. Keyframed size and scale_x remain continuous at both t=0 and t=1.
  const int t3 = doc_add(d, "text", font.c_str());
  ASSERT_GT(t3, 0);
  ASSERT_TRUE(doc_say(d, t3, "text", "Anim"));
  ASSERT_TRUE(doc_key(d, t3, "size", 0.0, 0.4));
  ASSERT_TRUE(doc_key(d, t3, "size", 1.0, 1.1));
  ASSERT_TRUE(doc_key(d, t3, "scale_x", 0.0, 1.0));
  ASSERT_TRUE(doc_key(d, t3, "scale_x", 1.0, 1.8));
  ASSERT_TRUE(doc_set(d, t3, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox before3_t0 = mesh_screen_box(d, t3, 0.0);
  env.Sync(1.0);
  const ScreenBox before3_t1 = mesh_screen_box(d, t3, 1.0);

  env.Sync(0.0);
  ASSERT_TRUE(doc_to_path(d, t3)) << d.error;
  env.Sync(0.0);
  const ScreenBox after3_t0 = mesh_screen_box(d, t3, 0.0);
  env.Sync(1.0);
  const ScreenBox after3_t1 = mesh_screen_box(d, t3, 1.0);
  EXPECT_NEAR(after3_t0.cx(), before3_t0.cx(), 0.25);
  EXPECT_NEAR(after3_t0.w(), before3_t0.w(), 0.25);
  EXPECT_NEAR(after3_t1.cx(), before3_t1.cx(), 0.25);
  EXPECT_NEAR(after3_t1.w(), before3_t1.w(), 0.25);
}

TEST(PathsContinuity, DocToPathMatchesMetricsVerticalAndStrokeLayout) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string jp =
      find_font("third_party/noto_sans_jp/NotoSansJP-Regular.otf");
  ASSERT_FALSE(jp.empty());

  // Proportional CJK metrics (`palt kern`) + anchor_x = -1.
  const int tProp = doc_add(d, "text", jp.c_str());
  ASSERT_GT(tProp, 0);
  ASSERT_TRUE(doc_say(d, tProp, "text", "あ、い。「う」"));
  ASSERT_TRUE(doc_say(d, tProp, "metrics", "proportional"));
  ASSERT_TRUE(doc_set(d, tProp, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox beforeProp = mesh_screen_box(d, tProp, 0.0);
  ASSERT_TRUE(doc_to_path(d, tProp)) << d.error;
  env.Sync(0.0);
  const ScreenBox afterProp = mesh_screen_box(d, tProp, 0.0);
  EXPECT_NEAR(afterProp.cx(), beforeProp.cx(), 0.3);
  EXPECT_NEAR(afterProp.cy(), beforeProp.cy(), 0.3);
  EXPECT_NEAR(afterProp.w(), beforeProp.w(), 0.3);
  EXPECT_NEAR(afterProp.h(), beforeProp.h(), 0.3);

  // wrap = "vertical" sets vertical typesetting matching match_look.cpp.
  const int tVert = doc_add(d, "text", jp.c_str());
  ASSERT_GT(tVert, 0);
  ASSERT_TRUE(doc_say(d, tVert, "text", "あいう"));
  ASSERT_TRUE(doc_say(d, tVert, "wrap", "vertical"));
  ASSERT_TRUE(doc_set(d, tVert, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox beforeVert = mesh_screen_box(d, tVert, 0.0);
  ASSERT_GT(beforeVert.h(), beforeVert.w());
  ASSERT_TRUE(doc_to_path(d, tVert)) << d.error;
  env.Sync(0.0);
  const ScreenBox afterVert = mesh_screen_box(d, tVert, 0.0);
  EXPECT_NEAR(afterVert.cx(), beforeVert.cx(), 0.3);
  EXPECT_NEAR(afterVert.cy(), beforeVert.cy(), 0.3);
  EXPECT_NEAR(afterVert.w(), beforeVert.w(), 0.3);
  EXPECT_NEAR(afterVert.h(), beforeVert.h(), 0.3);

  // Stroked text keeps identical bounds after path conversion.
  const int tStroke = doc_add(d, "text", jp.c_str());
  ASSERT_GT(tStroke, 0);
  ASSERT_TRUE(doc_say(d, tStroke, "text", "漢字"));
  ASSERT_TRUE(doc_set(d, tStroke, "stroke_width", 10.0));
  ASSERT_TRUE(doc_say(d, tStroke, "stroke", "ff3300"));
  ASSERT_TRUE(doc_set(d, tStroke, "anchor_x", -1.0));
  env.Sync(0.0);
  ASSERT_NE(d.on_stage.shown[tStroke].drawn->vector, nullptr);
  ASSERT_GT(d.on_stage.shown[tStroke].drawn->livePrimaryStroke, 0.f);
  const ScreenBox beforeStroke = mesh_screen_box(d, tStroke, 0.0);
  ASSERT_TRUE(doc_to_path(d, tStroke)) << d.error;
  env.Sync(0.0);
  ASSERT_NE(d.on_stage.shown[tStroke].drawn->vector, nullptr);
  ASSERT_FALSE(d.on_stage.shown[tStroke].drawn->cut);
  ASSERT_GT(d.on_stage.shown[tStroke].drawn->livePrimaryStroke, 0.f);
  const ScreenBox afterStroke = mesh_screen_box(d, tStroke, 0.0);
  EXPECT_NEAR(afterStroke.cx(), beforeStroke.cx(), 0.5);
  EXPECT_NEAR(afterStroke.cy(), beforeStroke.cy(), 0.5);
  EXPECT_NEAR(afterStroke.w(), beforeStroke.w(), 0.5);
  EXPECT_NEAR(afterStroke.h(), beforeStroke.h(), 0.5);
}

TEST(PathsContinuity, DocTextExplodePreservesWorldWithAnchorAndParent) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  const int parent = doc_add(d, "shape", "null");
  ASSERT_GT(parent, 0);
  ASSERT_TRUE(doc_set(d, parent, "x", 0.32));
  ASSERT_TRUE(doc_set(d, parent, "y", -0.22));
  ASSERT_TRUE(doc_set(d, parent, "rotate", 25.0));
  ASSERT_TRUE(doc_set(d, parent, "scale_x", 1.25));
  ASSERT_TRUE(doc_set(d, parent, "scale_y", 0.9));

  // Strokes mode with non-zero anchor + transformed parent.
  const int tStrokes = doc_add(d, "text", font.c_str());
  ASSERT_GT(tStrokes, 0);
  ASSERT_TRUE(doc_say(d, tStrokes, "text", "Hello"));
  ASSERT_TRUE(doc_set(d, tStrokes, "parent", (double)parent));
  ASSERT_TRUE(doc_set(d, tStrokes, "x", 0.15));
  ASSERT_TRUE(doc_set(d, tStrokes, "y", 0.1));
  ASSERT_TRUE(doc_set(d, tStrokes, "rotate", -12.0));
  ASSERT_TRUE(doc_set(d, tStrokes, "anchor_x", -1.0));
  ASSERT_TRUE(doc_set(d, tStrokes, "anchor_y", 0.5));
  env.Sync(0.0);
  const ScreenBox beforeStrokes = mesh_screen_box(d, tStrokes, 0.0);
  ASSERT_TRUE(beforeStrokes.valid);

  const int grpStrokes = doc_text_explode(d, tStrokes, "strokes");
  ASSERT_GT(grpStrokes, 0) << d.error;
  env.Sync(0.0);
  const ScreenBox afterStrokes = group_screen_box(d, grpStrokes, 0.0);
  ASSERT_TRUE(afterStrokes.valid);
  EXPECT_NEAR(afterStrokes.cx(), beforeStrokes.cx(), 0.3);
  EXPECT_NEAR(afterStrokes.cy(), beforeStrokes.cy(), 0.3);
  EXPECT_NEAR(afterStrokes.w(), beforeStrokes.w(), 0.3);
  EXPECT_NEAR(afterStrokes.h(), beforeStrokes.h(), 0.3);

  // Letters mode with non-zero anchor + transformed parent.
  const int tLetters = doc_add(d, "text", font.c_str());
  ASSERT_GT(tLetters, 0);
  ASSERT_TRUE(doc_say(d, tLetters, "text", "World"));
  ASSERT_TRUE(doc_set(d, tLetters, "parent", (double)parent));
  ASSERT_TRUE(doc_set(d, tLetters, "x", -0.1));
  ASSERT_TRUE(doc_set(d, tLetters, "y", 0.2));
  ASSERT_TRUE(doc_set(d, tLetters, "rotate", 18.0));
  ASSERT_TRUE(doc_set(d, tLetters, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox beforeLetters = mesh_screen_box(d, tLetters, 0.0);
  ASSERT_TRUE(beforeLetters.valid);

  const int grpLetters = doc_text_explode(d, tLetters, "letters");
  ASSERT_GT(grpLetters, 0) << d.error;
  env.Sync(0.0);
  const ScreenBox afterLetters = group_screen_box(d, grpLetters, 0.0);
  ASSERT_TRUE(afterLetters.valid);
  EXPECT_NEAR(afterLetters.cx(), beforeLetters.cx(), 0.5);
  EXPECT_NEAR(afterLetters.cy(), beforeLetters.cy(), 0.5);
  EXPECT_NEAR(afterLetters.w(), beforeLetters.w(), 0.5);
  EXPECT_NEAR(afterLetters.h(), beforeLetters.h(), 0.5);
}

TEST(PathsContinuity, DocTextExplodeVerticalLettersAndSpace2DCamera) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string jp =
      find_font("third_party/noto_sans_jp/NotoSansJP-Regular.otf");
  ASSERT_FALSE(jp.empty());

  // 1. Vertical Japanese letters must stack vertically (not collapse at bottom).
  const int tVert = doc_add(d, "text", jp.c_str());
  ASSERT_GT(tVert, 0);
  ASSERT_TRUE(doc_say(d, tVert, "text", "あいう"));
  ASSERT_TRUE(doc_say(d, tVert, "writing", "vertical"));
  ASSERT_TRUE(doc_set(d, tVert, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox beforeVert = mesh_screen_box(d, tVert, 0.0);
  ASSERT_TRUE(beforeVert.valid);

  const int grpVert = doc_text_explode(d, tVert, "letters");
  ASSERT_GT(grpVert, 0) << d.error;
  env.Sync(0.0);
  const std::vector<int> vkids = doc_under(d, grpVert);
  ASSERT_EQ(vkids.size(), 3u);
  const ScreenBox b0 = mesh_screen_box(d, vkids[0], 0.0);
  const ScreenBox b1 = mesh_screen_box(d, vkids[1], 0.0);
  const ScreenBox b2 = mesh_screen_box(d, vkids[2], 0.0);
  EXPECT_GT(b1.cy(), b0.cy() + 20.0);
  EXPECT_GT(b2.cy(), b1.cy() + 20.0);
  const ScreenBox afterVert = group_screen_box(d, grpVert, 0.0);
  EXPECT_NEAR(afterVert.cx(), beforeVert.cx(), 0.5);
  EXPECT_NEAR(afterVert.cy(), beforeVert.cy(), 0.5);
  EXPECT_NEAR(afterVert.w(), beforeVert.w(), 0.5);
  EXPECT_NEAR(afterVert.h(), beforeVert.h(), 0.5);

  // 2. Horizontal Japanese punctuation (`あ、。`) uses advance-box center.
  const int tPunct = doc_add(d, "text", jp.c_str());
  ASSERT_GT(tPunct, 0);
  ASSERT_TRUE(doc_say(d, tPunct, "text", "あ、。"));
  ASSERT_TRUE(doc_set(d, tPunct, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox beforePunct = mesh_screen_box(d, tPunct, 0.0);
  const int grpPunct = doc_text_explode(d, tPunct, "letters");
  ASSERT_GT(grpPunct, 0) << d.error;
  env.Sync(0.0);
  const ScreenBox afterPunct = group_screen_box(d, grpPunct, 0.0);
  EXPECT_NEAR(afterPunct.cx(), beforePunct.cx(), 0.5);
  EXPECT_NEAR(afterPunct.cy(), beforePunct.cy(), 0.5);
  EXPECT_NEAR(afterPunct.w(), beforePunct.w(), 0.5);
  EXPECT_NEAR(afterPunct.h(), beforePunct.h(), 0.5);

  // 3. space == "2d" under a panned, zoomed, and rolled active camera.
  const int cam = doc_add(d, "camera", "");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_set(d, cam, "x", 0.55));
  ASSERT_TRUE(doc_set(d, cam, "y", -0.35));
  ASSERT_TRUE(doc_set(d, cam, "distance", 1.7));
  ASSERT_TRUE(doc_set(d, cam, "rotate", 20.0));
  env.Sync(0.0);

  const int t2d = doc_add(d, "text", jp.c_str());
  ASSERT_GT(t2d, 0);
  ASSERT_TRUE(doc_say(d, t2d, "space", "2d"));
  ASSERT_TRUE(doc_say(d, t2d, "text", "テスト"));
  ASSERT_TRUE(doc_set(d, t2d, "x", -0.25));
  ASSERT_TRUE(doc_set(d, t2d, "y", 0.15));
  ASSERT_TRUE(doc_set(d, t2d, "scale_x", 1.0));
  ASSERT_TRUE(doc_set(d, t2d, "scale_y", 1.0));
  ASSERT_TRUE(doc_set(d, t2d, "rotate", 0.0));
  ASSERT_TRUE(doc_set(d, t2d, "anchor_x", -1.0));
  env.Sync(0.0);
  const ScreenBox before2d = mesh_screen_box(d, t2d, 0.0);
  ASSERT_TRUE(before2d.valid);

  const int grp2dStrokes = doc_text_explode(d, t2d, "strokes");
  ASSERT_GT(grp2dStrokes, 0) << d.error;
  env.Sync(0.0);
  EXPECT_EQ(doc_word(d, grp2dStrokes, "space"), "2d");
  for (const int k : doc_under(d, grp2dStrokes))
    EXPECT_EQ(doc_word(d, k, "space"), "2d");
  const ScreenBox after2dStrokes = group_screen_box(d, grp2dStrokes, 0.0);
  EXPECT_NEAR(after2dStrokes.cx(), before2d.cx(), 0.5);
  EXPECT_NEAR(after2dStrokes.cy(), before2d.cy(), 0.5);
  EXPECT_NEAR(after2dStrokes.w(), before2d.w(), 0.5);
  EXPECT_NEAR(after2dStrokes.h(), before2d.h(), 0.5);

  ASSERT_TRUE(doc_set(d, t2d, "visible", 1.0));
  env.Sync(0.0);
  const int grp2dLetters = doc_text_explode(d, t2d, "letters");
  ASSERT_GT(grp2dLetters, 0) << d.error;
  env.Sync(0.0);
  for (const int k : doc_under(d, grp2dLetters))
    EXPECT_EQ(doc_word(d, k, "space"), "2d");
  const ScreenBox after2dLetters = group_screen_box(d, grp2dLetters, 0.0);
  EXPECT_NEAR(after2dLetters.cx(), before2d.cx(), 0.5);
  EXPECT_NEAR(after2dLetters.cy(), before2d.cy(), 0.5);
  EXPECT_NEAR(after2dLetters.w(), before2d.w(), 0.5);
  EXPECT_NEAR(after2dLetters.h(), before2d.h(), 0.5);
}

TEST(PathsContinuity, PivotDragOnWideAndStretchedPathDoesNotMoveBody) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;

  // Path with wide = 4.0 and a vertex stretched well beyond ownHalf so
  // doc_half != doc_anchor_half.
  const int p = doc_add(d, "shape", "path");
  ASSERT_GT(p, 0);
  ASSERT_TRUE(doc_set(d, p, "wide", 4.0));
  ASSERT_TRUE(
      doc_say(d, p, "path", "M-0.5 -0.5 L0.5 -0.5 L3.8 0.5 L-0.5 0.5 Z"));
  ASSERT_TRUE(doc_set(d, p, "size", 0.5));
  ASSERT_TRUE(doc_set(d, p, "rotate", 22.0));
  ASSERT_TRUE(doc_set(d, p, "anchor_x", -0.5));
  env.Sync(0.0);

  double frameBefore[8] = {};
  ASSERT_TRUE(doc_frame(d, p, 0.0, frameBefore));
  const ScreenBox bodyBefore = mesh_screen_box(d, p, 0.0);
  const math::double2 originBefore = doc_seen(
      d, (doc_shown_at(d, p, 0.0) * math::double4{0, 0, 0, 1}).xyz);

  // Drag the pivot by (+100px, -40px).
  ASSERT_TRUE(doc_hold(d, p));
  ASSERT_TRUE(doc_carry(d, "grip", frameBefore[5], frameBefore[6]));
  ASSERT_TRUE(doc_carry(d, "pivot", 100.0, -40.0));

  double frameAfter[8] = {};
  ASSERT_TRUE(doc_frame(d, p, 0.0, frameAfter));
  const ScreenBox bodyAfter = mesh_screen_box(d, p, 0.0);
  const math::double2 originAfter = doc_seen(
      d, (doc_shown_at(d, p, 0.0) * math::double4{0, 0, 0, 1}).xyz);

  // Layer body stays completely stationary (< 0.1px), while pivot moves by
  // (+100px, -40px).
  EXPECT_NEAR(originAfter.x, originBefore.x, 0.1);
  EXPECT_NEAR(originAfter.y, originBefore.y, 0.1);
  EXPECT_NEAR(bodyAfter.cx(), bodyBefore.cx(), 0.1);
  EXPECT_NEAR(bodyAfter.cy(), bodyBefore.cy(), 0.1);
  EXPECT_NEAR(frameAfter[5] - frameBefore[5], 100.0, 0.25);
  EXPECT_NEAR(frameAfter[6] - frameBefore[6], -40.0, 0.25);

  ASSERT_TRUE(doc_let_go(d, true));
}

TEST(PathsContinuity, CopyOnSplitTextPlacesEveryLetterExactlyOnGuidePath) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  const int guide = doc_add(d, "shape", "path");
  ASSERT_GT(guide, 0);
  ASSERT_TRUE(doc_say(d, guide, "path", "M-1.5 0 C-0.5 -0.8 0.5 0.8 1.5 0"));
  ASSERT_TRUE(doc_set(d, guide, "wide", 3.0));
  ASSERT_TRUE(doc_set(d, guide, "x", 0.2));
  ASSERT_TRUE(doc_set(d, guide, "y", -0.12));
  ASSERT_TRUE(doc_set(d, guide, "rotate", 15.0));

  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "ABCDE"));
  ASSERT_TRUE(doc_say(d, txt, "split", "letters"));
  ASSERT_TRUE(doc_set(d, txt, "anchor_x", -1.0));
  ASSERT_TRUE(doc_set(d, txt, "anchor_y", 0.5));
  ASSERT_TRUE(doc_set(d, txt, "copy_on", (double)guide));
  env.Sync(0.0);

  const int n = doc_members(d, txt);
  ASSERT_EQ(n, 5);
  const auto git = d.on_stage.shown.find(guide);
  ASSERT_NE(git, d.on_stage.shown.end());
  const Canvas2D* b = git->second.drawn;
  ASSERT_NE(b, nullptr);
  ASSERT_TRUE(b->vector != nullptr && !b->cut);

  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  float bCutW = 0.f;
  ASSERT_TRUE(canvas_outline_path(b, &cmds, &cmdsCnt, &pts, &ptsCnt, &bCutW));
  std::vector<float> along;
  sk_along(cmds, cmdsCnt, pts, ptsCnt, n, 0.f, along);
  ASSERT_GE(along.size(), (size_t)n * 3);

  const math::mat4 guidePlace = doc_place(d, guide, 0.0);
  for (int i = 0; i < n; ++i) {
    const float* e = &along[(size_t)i * 3];
    const math::double3 expectedWorld =
        (guidePlace *
         math::double4{
             (e[0] - 0.5 * bCutW) / b->plainHigh * b->sheetHigh,
             (0.5 * b->plainHigh - e[1]) / b->plainHigh * b->sheetHigh, 0.0,
             1.0})
            .xyz;
    const math::double3 middle{doc_letter_middle(d, txt, i),
                               doc_line_middle(d, txt, i), 0.0};
    const math::mat4 letterPlace = doc_place(d, txt, 0.0, 0, i, true);
    const math::double3 actualWorld =
        (letterPlace * math::double4{middle, 1.0}).xyz;
    const math::double2 expectedPx = doc_seen(d, expectedWorld);
    const math::double2 actualPx = doc_seen(d, actualWorld);
    EXPECT_NEAR(actualPx.x, expectedPx.x, 0.1) << "letter " << i;
    EXPECT_NEAR(actualPx.y, expectedPx.y, 0.1) << "letter " << i;
  }
}

TEST(PathsContinuity, Pillar1_PerGlyphBoxesAndSymmetricNonDrift) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "ABC"));
  ASSERT_TRUE(doc_set(d, txt, "size", 0.18));
  env.Sync(0.0);

  std::vector<double> quadsBefore;
  double basisBefore[4] = {};
  ASSERT_TRUE(doc_text_glyphs(d, txt, 0.0, quadsBefore, basisBefore));
  ASSERT_EQ(quadsBefore.size(), 24u);
  EXPECT_GT(std::hypot(basisBefore[0], basisBefore[1]), 10.0);
  EXPECT_GT(std::hypot(basisBefore[2], basisBefore[3]), 10.0);

  // Move only glyph 0 in text_styles; glyphs 1 and 2 must NOT drift.
  ASSERT_TRUE(doc_say(
      d, txt, "text_styles",
      "0 1 translate: 0.6em -0.4em; rotate: 20deg; scale: 1.2 1.2"));
  env.Sync(0.0);

  std::vector<double> quadsAfter;
  double basisAfter[4] = {};
  ASSERT_TRUE(doc_text_glyphs(d, txt, 0.0, quadsAfter, basisAfter));
  ASSERT_EQ(quadsAfter.size(), 24u);
  const double cx0Before = 0.25 * (quadsBefore[0] + quadsBefore[2] +
                                   quadsBefore[4] + quadsBefore[6]);
  const double cx0After =
      0.25 * (quadsAfter[0] + quadsAfter[2] + quadsAfter[4] + quadsAfter[6]);
  EXPECT_GT(cx0After - cx0Before, 10.0);
  // Dragging glyph 0 further must keep glyphs 1 and 2 completely stationary.
  ASSERT_TRUE(doc_say(
      d, txt, "text_styles",
      "0 1 translate: 1.2em -0.8em; rotate: 35deg; scale: 1.3 1.3"));
  env.Sync(0.0);
  std::vector<double> quadsDrag;
  double basisDrag[4] = {};
  ASSERT_TRUE(doc_text_glyphs(d, txt, 0.0, quadsDrag, basisDrag));
  for (int g = 1; g < 3; ++g) {
    const int o = g * 8;
    const double ax =
        0.25 * (quadsAfter[o] + quadsAfter[o + 2] + quadsAfter[o + 4] +
                quadsAfter[o + 6]);
    const double ay =
        0.25 * (quadsAfter[o + 1] + quadsAfter[o + 3] + quadsAfter[o + 5] +
                quadsAfter[o + 7]);
    const double dx =
        0.25 * (quadsDrag[o] + quadsDrag[o + 2] + quadsDrag[o + 4] +
                quadsDrag[o + 6]);
    const double dy =
        0.25 * (quadsDrag[o + 1] + quadsDrag[o + 3] + quadsDrag[o + 5] +
                quadsDrag[o + 7]);
    EXPECT_NEAR(dx, ax, 0.2) << "glyph " << g << " drifted X during drag";
    EXPECT_NEAR(dy, ay, 0.2) << "glyph " << g << " drifted Y during drag";
  }
}

TEST(PathsContinuity, Pillar2_TextOnPathArcWaveCirclePivotAndClip) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "HELLO"));
  ASSERT_TRUE(doc_set(d, txt, "size", 0.14));
  env.Sync(0.0);

  // 1. Generic copy_on path guide auto-enables split on text and places letters along the guide.
  const int guide = doc_add(d, "shape", "circle");
  ASSERT_GT(guide, 0);
  ASSERT_TRUE(doc_set(d, txt, "copy_on", guide));
  env.Sync(0.0);
  EXPECT_EQ(doc_members(d, txt), 5);
  const auto letterWorld = [&](int i) {
    const math::double3 mid{doc_letter_middle(d, txt, i),
                            doc_line_middle(d, txt, i), 0.0};
    return (doc_place(d, txt, 0.0, 0, i, true) * math::double4{mid, 1.0}).xyz;
  };
  const auto c0 = letterWorld(0);
  const auto c2 = letterWorld(2);
  EXPECT_GT(std::hypot(c2.x - c0.x, c2.y - c0.y), 0.1);

  // 2. Per-letter pivot (`text_pivot`: -100 Bot / 0 Mid / +100 Top).
  ASSERT_TRUE(doc_set(d, txt, "copy_on", 0.0));
  ASSERT_TRUE(doc_say(d, txt, "split", "letters"));
  env.Sync(0.0);
  ASSERT_TRUE(doc_set(d, txt, "text_pivot", -100.0));
  const double pivBot = doc_line_middle(d, txt, 0);
  ASSERT_TRUE(doc_set(d, txt, "text_pivot", 0.0));
  const double pivMid = doc_line_middle(d, txt, 0);
  ASSERT_TRUE(doc_set(d, txt, "text_pivot", 100.0));
  const double pivTop = doc_line_middle(d, txt, 0);
  EXPECT_LT(pivBot, pivMid);
  EXPECT_LT(pivMid, pivTop);

  // 3. Per-letter clip mask (`text_clip` = "line" / "letter") auto-enables split.
  ASSERT_TRUE(doc_say(d, txt, "split", "none"));
  ASSERT_TRUE(doc_say(d, txt, "text_clip", "letter"));
  env.Sync(0.0);
  EXPECT_EQ(doc_members(d, txt), 5);
}

TEST(PathsContinuity, Pillar3_SpatialMotionPathContinuityVerticalHoldLiveDrag) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;

  const int sh = doc_add(d, "shape", "rect");
  ASSERT_GT(sh, 0);
  ASSERT_TRUE(doc_key(d, sh, "x", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, sh, "y", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, sh, "x", 1.0, 0.0));
  ASSERT_TRUE(doc_key(d, sh, "y", 1.0, 1.0));
  env.Sync(0.5);

  // 1. Zero deviation = straight vertical path.
  const math::double3 pStraight = doc_position(d, sh, 0.5);
  EXPECT_NEAR(pStraight.x, 0.0, 1e-6);
  EXPECT_NEAR(pStraight.y, 0.5, 1e-6);

  // 2. Continuity 0 -> 1e-4 (Invariant #1).
  ASSERT_TRUE(doc_say(d, sh, "motion_path", "0:0.0001,0,0,0.0001,0,0"));
  const math::double3 pEps = doc_position(d, sh, 0.5);
  EXPECT_NEAR(pEps.x, 0.000075, 1e-6);
  EXPECT_NEAR(pEps.y, 0.5, 1e-6);

  // 3. Pure vertical move bends horizontally at s=0.5 by 3/8 * (D0.x + D1.x).
  ASSERT_TRUE(doc_say(d, sh, "motion_path", "0:0.4,0,0,0.4,0,0"));
  const math::double3 pArc = doc_position(d, sh, 0.5);
  EXPECT_NEAR(pArc.x, 0.3, 1e-5);
  EXPECT_NEAR(pArc.y, 0.5, 1e-5);

  // 4. Live drag matches committed value identically (Invariant #2).
  ASSERT_TRUE(doc_hold(d, sh));
  ASSERT_TRUE(doc_carry_word(d, "motion_path", "0:-0.24,0.08,0,-0.24,0.08,0"));
  const math::double3 pLive = doc_position(d, sh, 0.5);
  ASSERT_TRUE(doc_let_go(d, true));
  const math::double3 pCommitted = doc_position(d, sh, 0.5);
  EXPECT_NEAR(pLive.x, pCommitted.x, 1e-6);
  EXPECT_NEAR(pLive.y, pCommitted.y, 1e-6);
  EXPECT_NEAR(pCommitted.x, -0.18, 1e-5);

  // 5. Hold easing produces zero mid-air spatial deviation.
  ASSERT_TRUE(doc_easing(d, sh, "y", 0.0, "Hold"));
  ASSERT_TRUE(doc_easing(d, sh, "x", 0.0, "Hold"));
  const math::double3 pHold = doc_position(d, sh, 0.5);
  EXPECT_NEAR(pHold.x, 0.0, 1e-6);
  EXPECT_NEAR(pHold.y, 0.0, 1e-6);
}

TEST(PathsContinuity, Domain4_MissingMediaRecoveryAndDocPackRelativeReload) {
  EngineCwdGuard cwd;
  Stage stage = open_stage(640, 360);
  const fs::path tmpRoot =
      fs::temp_directory_path() / "motolii_domain4_recovery_test";
  std::error_code ec;
  fs::remove_all(tmpRoot, ec);
  fs::create_directories(tmpRoot, ec);

  const fs::path projPath = tmpRoot / "proj.motolii";
  const fs::path packedPath = tmpRoot / "packed" / "proj_packed.motolii";
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  int shapeId = 0, missA = 0, missB = 0;
  {
    Doc* d = doc_open(stage, projPath.c_str());
    ASSERT_NE(d, nullptr);
    shapeId = doc_add(*d, "shape", "rect");
    const int txt = doc_add(*d, "text", font.c_str());
    missA = doc_add(*d, "text", font.c_str());
    missB = doc_add(*d, "text", font.c_str());
    ASSERT_GT(shapeId, 0);
    ASSERT_GT(txt, 0);
    ASSERT_GT(missA, 0);
    ASSERT_GT(missB, 0);
    ASSERT_TRUE(doc_say(*d, txt, "text", "Pack"));
    // Directly write two missing file paths into SQLite to simulate moved assets.
    sqlite3_exec(
        d->file,
        ("UPDATE keyframe SET value='/nonexistent/missing_a.ttf' WHERE layer=" +
         std::to_string(missA) + " AND name='file';" +
         "UPDATE keyframe SET value='/nonexistent/missing_b.ttf' WHERE layer=" +
         std::to_string(missB) + " AND name='file';")
            .c_str(),
        nullptr, nullptr, nullptr);
    doc_teardown(*d);
    doc_close_file(*d);
  }

  // Reopen with 2 missing files: unrelated edits and deleting a missing layer must NOT roll back.
  {
    Doc* d = doc_open(stage, projPath.c_str());
    ASSERT_NE(d, nullptr);
    doc_match(*d);
    EXPECT_TRUE(doc_set(*d, shapeId, "x", 0.35)) << d->error;
    EXPECT_NEAR(doc_number(*d, shapeId, "x", 0.0, 0.0), 0.35, 1e-6);
    EXPECT_TRUE(doc_remove(*d, missB)) << d->error;
    EXPECT_TRUE(doc_remove(*d, missA)) << d->error;
    EXPECT_GE(doc_pack(*d, (tmpRoot / "packed").generic_string(), "proj_packed"),
              1)
        << d->error;
    doc_teardown(*d);
    doc_close_file(*d);
  }

  // Reopen the packed project from a completely different folder after deleting original!
  const fs::path movedDir = tmpRoot / "moved_copy";
  fs::rename(tmpRoot / "packed", movedDir, ec);
  ASSERT_FALSE(ec);
  {
    Doc* d = doc_open(stage, (movedDir / "proj_packed.motolii").c_str());
    ASSERT_NE(d, nullptr);
    EXPECT_TRUE(doc_match(*d)) << d->error;
    EXPECT_NEAR(doc_number(*d, shapeId, "x", 0.0, 0.0), 0.35, 1e-6);
    doc_teardown(*d);
    doc_close_file(*d);
  }

  close_stage(stage);
  fs::remove_all(tmpRoot, ec);
}

TEST(PathsContinuity, StaggerModeTotalVsStepAndTextPathFitWaveArcLength) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "ABCDE"));
  ASSERT_TRUE(doc_say(d, txt, "split", "letters"));
  ASSERT_TRUE(doc_set(d, txt, "stagger", 0.2));
  env.Sync(0.0);

  // Default mode is "total": total span equals stagger (0.2s) regardless of letter count.
  EXPECT_NEAR(doc_delay(d, txt, 0), 0.0, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 2), 0.1, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 4), 0.2, 1e-6);
  ASSERT_TRUE(doc_say(d, txt, "stagger_from", "centre"));
  EXPECT_NEAR(doc_delay(d, txt, 0), 0.2, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 1), 0.1, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 2), 0.0, 1e-6);

  // Explicit "step" mode: fixed per-letter delay without 2x bug on centre/edges.
  ASSERT_TRUE(doc_say(d, txt, "stagger_mode", "step"));
  ASSERT_TRUE(doc_say(d, txt, "stagger_from", "start"));
  EXPECT_NEAR(doc_delay(d, txt, 0), 0.0, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 1), 0.2, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 4), 0.8, 1e-6);
  ASSERT_TRUE(doc_say(d, txt, "stagger_from", "centre"));
  EXPECT_NEAR(doc_delay(d, txt, 0), 0.4, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 1), 0.2, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 2), 0.0, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 4), 0.4, 1e-6);
  ASSERT_TRUE(doc_say(d, txt, "stagger_from", "edges"));
  EXPECT_NEAR(doc_delay(d, txt, 0), 0.0, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 1), 0.2, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 2), 0.4, 1e-6);
  EXPECT_NEAR(doc_delay(d, txt, 4), 0.0, 1e-6);

  const auto letterPos = [&](int i) {
    return (doc_place(d, txt, 0.0, 0, i, true) *
            math::double4{doc_letter_middle(d, txt, i), 0.0, 0.0, 1.0})
        .xyz;
  };
  env.Sync(0.0);
  const double flatSpan = length(letterPos(4) - letterPos(0));
  ASSERT_GT(flatSpan, 0.05);

  // Generic copy_on + copy_on_fit: flow keeps real typography width; fit stretches to full pathLen.
  const int lineGuide = doc_add(d, "shape", "path");
  ASSERT_GT(lineGuide, 0);
  ASSERT_TRUE(doc_say(d, lineGuide, "path", "M -1.5 0 L 1.5 0"));
  ASSERT_TRUE(doc_set(d, lineGuide, "wide", 3.0));
  ASSERT_TRUE(doc_set(d, txt, "copy_on", lineGuide));
  ASSERT_TRUE(doc_say(d, txt, "copy_on_fit", "flow"));
  env.Sync(0.0);
  const auto f0 = letterPos(0);
  const auto f4 = letterPos(4);
  const double flowDist = std::fabs(f4.x - f0.x);
  EXPECT_NEAR(flowDist, flatSpan, 0.05);

  ASSERT_TRUE(doc_say(d, txt, "copy_on_fit", "fit"));
  env.Sync(0.0);
  const auto s0 = letterPos(0);
  const auto s4 = letterPos(4);
  const double fitDist = std::fabs(s4.x - s0.x);
  EXPECT_GT(fitDist, flowDist * 1.8);
}

TEST(PathsContinuity, PvScenarioGaps_ClipStackEmptyTextStrokeElementsPresetsIsoCam) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  // 1. .psb extension is recognized as image.
  EXPECT_STREQ(doc_kind_of("comic_page.psb"), "image");

  // 2. Stacked clip=1 layers all clip to the nearest non-clip base layer.
  const int base = doc_add(d, "shape", "rect");
  const int clip1 = doc_add(d, "shape", "circle");
  const int clip2 = doc_add(d, "shape", "star");
  ASSERT_GT(base, 0);
  ASSERT_GT(clip1, 0);
  ASSERT_GT(clip2, 0);
  ASSERT_TRUE(doc_set(d, clip1, "clip", 1.0));
  ASSERT_TRUE(doc_set(d, clip2, "clip", 1.0));
  env.Sync(0.0);
  const auto lie = doc_laid(d);
  const auto beforeOf = doc_compute_before_map(d, lie, 0.0);
  ASSERT_TRUE(beforeOf.count(clip1));
  ASSERT_TRUE(beforeOf.count(clip2));
  EXPECT_EQ(beforeOf.at(clip1), base);
  EXPECT_EQ(beforeOf.at(clip2), base);

  // 3. group_mask ignores hidden/light top layer and picks the topmost visible layer.
  const int grp = doc_add(d, "shape", "null");
  const int gChild = doc_add(d, "shape", "rect");
  const int gMask = doc_add(d, "shape", "circle");
  const int gHidden = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_say(d, grp, "group_mask", "mask"));
  ASSERT_TRUE(doc_set(d, gChild, "parent", grp));
  ASSERT_TRUE(doc_set(d, gMask, "parent", grp));
  ASSERT_TRUE(doc_set(d, gHidden, "parent", grp));
  ASSERT_TRUE(doc_set(d, gHidden, "visible", 0.0));
  env.Sync(0.0);
  const auto tops = doc_mask_group_tops(d, doc_laid(d));
  ASSERT_TRUE(tops.count(grp));
  EXPECT_EQ(tops.at(grp), gMask);

  // 4. Split text with text_clip + clip=1 receives matte on copy MIs without clobbering matteUse.w.
  const int sTxt = doc_add(d, "text", font.c_str());
  ASSERT_GT(sTxt, 0);
  ASSERT_TRUE(doc_say(d, sTxt, "text", "JOJO"));
  ASSERT_TRUE(doc_say(d, sTxt, "split", "letters"));
  ASSERT_TRUE(doc_say(d, sTxt, "text_clip", "letter"));
  ASSERT_TRUE(doc_set(d, sTxt, "clip", 1.0));
  env.Sync(0.0);
  const auto stIt = d.on_stage.shown.find(sTxt);
  ASSERT_NE(stIt, d.on_stage.shown.end());
  ASSERT_NE(stIt->second.drawn, nullptr);
  int checkedCopyMis = 0;
  for (const Stage::Renderable& r : env.stage.renderables) {
    if (r.of != stIt->second.drawn->sheet || r.matte) continue;
    const auto miIt = d.copy_materials.looks.find(r.thing.getId());
    if (miIt == d.copy_materials.looks.end() || !miIt->second) continue;
    const auto use = stage_param_get_float4(miIt->second, "matteUse");
    EXPECT_GT(std::fabs(use.x), 0.5f);  // clip matte slot 0 active
    EXPECT_GT(use.w, 0.5f);             // text_clip slot 3 preserved
    ++checkedCopyMis;
  }
  EXPECT_GT(checkedCopyMis, 0);
  // Disabling split after clipping must not leave dangling copy MIs in s.cuts (UAF guard).
  ASSERT_TRUE(doc_say(d, sTxt, "text_clip", "none"));
  ASSERT_TRUE(doc_say(d, sTxt, "split", "none"));
  env.Sync(0.0);
  ASSERT_TRUE(doc_set(d, sTxt, "clip", 0.0));
  env.Sync(0.0);

  // 5. Adjustment layer (fill == "behind") must never freeze in layer FX static cache.
  const int adj = doc_add(d, "shape", "rect");
  ASSERT_GT(adj, 0);
  ASSERT_TRUE(doc_say(d, adj, "fill", "behind"));
  const std::string blinkFx =
      find_font("shelves/effects/stylize/am_blink.wgsl");
  ASSERT_FALSE(blinkFx.empty());
  ASSERT_TRUE(doc_say(d, adj, "fx", blinkFx.c_str())) << d.error;
  env.Sync(0.0);
  const auto adjFx = d.effects.layerFx.find(adj);
  ASSERT_NE(adjFx, d.effects.layerFx.end());
  EXPECT_FALSE(adjFx->second.cacheEligible);

  // 6. Unset text keeps font-stem placeholder; explicit empty "" renders blank without error.
  const int emptyTxt = doc_add(d, "text", font.c_str());
  ASSERT_GT(emptyTxt, 0);
  env.Sync(0.0);
  ASSERT_TRUE(d.on_stage.shown.count(emptyTxt));
  EXPECT_NE(d.on_stage.shown.at(emptyTxt).drawn, nullptr);
  ASSERT_TRUE(doc_say(d, emptyTxt, "text", "")) << d.error;
  EXPECT_TRUE(doc_match(d)) << d.error;
  env.Sync(0.0);
  ASSERT_TRUE(d.on_stage.shown.count(emptyTxt));
  EXPECT_EQ(d.on_stage.shown.at(emptyTxt).drawn, nullptr);
  ASSERT_TRUE(doc_say(d, emptyTxt, "text", "GO"));
  env.Sync(0.0);
  EXPECT_NE(d.on_stage.shown.at(emptyTxt).drawn, nullptr);

  // 6b. Ariiol-style typewriter.js expression: blank before delay, ruby-safe after delay.
  const int typeTxt = doc_add(d, "text", font.c_str());
  ASSERT_GT(typeTxt, 0);
  const std::string typewriterJs = find_font("shelves/expressions/typewriter.js");
  ASSERT_FALSE(typewriterJs.empty());
  ASSERT_TRUE(doc_say(d, typeTxt, "text", "A｜奇妙《きみょう》B"));
  ASSERT_TRUE(doc_say(d, typeTxt, "script", typewriterJs.c_str())) << d.error;
  ASSERT_TRUE(doc_set(d, typeTxt, "js_delay", 1.0));
  ASSERT_TRUE(doc_set(d, typeTxt, "js_cps", 10.0));
  ASSERT_TRUE(doc_set(d, typeTxt, "js_cursor", 0.0));
  env.Sync(0.2);
  ASSERT_TRUE(d.on_stage.shown.count(typeTxt));
  EXPECT_EQ(d.on_stage.shown.at(typeTxt).drawn, nullptr);
  env.Sync(1.25);
  bool wordsMove = false;
  EXPECT_EQ(doc_text_shown(d, typeTxt, 1.25, &wordsMove), "A｜奇妙《きみょう》");
  EXPECT_TRUE(wordsMove);
  EXPECT_NE(d.on_stage.shown.at(typeTxt).drawn, nullptr);

  // 6c. manga_speedlines.wgsl compiles cleanly on Dawn Tint with zero trouble.
  const int speedLayer = doc_add(d, "shape", "rect");
  ASSERT_GT(speedLayer, 0);
  const std::string speedWgsl =
      find_font("shelves/effects/generate/manga_speedlines.wgsl");
  ASSERT_FALSE(speedWgsl.empty());
  const SharedScreen& speedSh = screen_shared(env.stage, speedWgsl);
  EXPECT_TRUE(speedSh.proto.trouble.empty()) << speedSh.proto.trouble;
  EXPECT_NE(speedSh.pass.get(), nullptr);
  ASSERT_TRUE(doc_say(d, speedLayer, "fx", speedWgsl.c_str())) << d.error;
  env.Sync(0.5);

  // 7. doc_stroke_add inherits outside/inside stroke_align.
  ASSERT_TRUE(doc_say(d, base, "stroke_align", "outside"));
  ASSERT_TRUE(doc_stroke_add(d, base));
  const auto strokes = doc_stroke_list(d, base);
  ASSERT_FALSE(strokes.empty());
  const std::string sid = fx_entry_id(strokes.back());
  EXPECT_EQ(doc_word(d, base, (sid + ":stroke_align").c_str()), "outside");

  // 8. Group isolation uses a camera placed inside the isolated group.
  const int isoGrp = doc_add(d, "shape", "null");
  const int isoCam = doc_add(d, "camera", "");
  ASSERT_GT(isoGrp, 0);
  ASSERT_GT(isoCam, 0);
  ASSERT_TRUE(doc_set(d, isoCam, "parent", isoGrp));
  ASSERT_TRUE(doc_set(d, isoCam, "x", 1.5));
  d.isolated_group = isoGrp;
  env.Sync(0.0);
  EXPECT_TRUE(d.on_stage.shown.at(isoCam).eval_used);
  d.isolated_group = 0;

  // 9. Preset save/paste remaps target and prefixed :effect_mask_layer links.
  const fs::path tmpDir = fs::temp_directory_path() / "motolii_pv_preset_test";
  std::error_code ec;
  fs::remove_all(tmpDir, ec);
  fs::create_directories(tmpDir, ec);
  const fs::path presetFile = tmpDir / "shot.motolii";

  const int pGrp = doc_add(d, "shape", "null");
  const int pSubject = doc_add(d, "shape", "rect");
  const int pCam = doc_add(d, "camera", "");
  ASSERT_TRUE(doc_set(d, pSubject, "parent", pGrp));
  ASSERT_TRUE(doc_set(d, pCam, "parent", pGrp));
  ASSERT_TRUE(doc_set(d, pCam, "target", pSubject));
  ASSERT_TRUE(doc_set(d, pGrp, "a1b2c3:effect_mask_layer", pSubject)) << d.error;
  ASSERT_TRUE(doc_preset_save(d, pGrp, presetFile.c_str(), true)) << d.error;

  DocPresetPasteInfo pasteInfo;
  const int pastedRoot =
      doc_preset_paste(d, presetFile.c_str(), 0.0, "", 0, "", &pasteInfo);
  ASSERT_GT(pastedRoot, 0) << d.error;
  int pastedSub = 0, pastedCam = 0;
  for (const int id : doc_layers(d)) {
    if ((int)doc_number(d, id, "parent", 0, 0) != pastedRoot) continue;
    if (doc_word(d, id, "kind") == "camera") pastedCam = id;
    else if (doc_word(d, id, "kind") == "shape") pastedSub = id;
  }
  ASSERT_GT(pastedSub, 0);
  ASSERT_GT(pastedCam, 0);
  EXPECT_EQ((int)std::lround(doc_number(d, pastedCam, "target", 0, 0)),
            pastedSub);
  EXPECT_EQ((int)std::lround(
                doc_number(d, pastedRoot, "a1b2c3:effect_mask_layer", 0, 0)),
            pastedSub);

  // 10. doc_elements_follow preserves instance retime properties when master updates.
  const int elemInst = doc_element_add(d, presetFile.c_str(), 0.0);
  ASSERT_GT(elemInst, 0) << d.error;
  ASSERT_TRUE(doc_say(d, elemInst, "retime", "loop"));
  ASSERT_TRUE(doc_set(d, elemInst, "retime_in", 0.5));
  ASSERT_TRUE(doc_set(d, elemInst, "retime_out", 2.0));
  ASSERT_TRUE(doc_set(d, elemInst, "element_at", 1.0));  // force mtime mismatch
  EXPECT_GE(doc_elements_follow(d), 1);
  EXPECT_EQ(doc_word(d, elemInst, "retime"), "loop");
  EXPECT_NEAR(doc_number(d, elemInst, "retime_in", 0, 0), 0.5, 1e-6);
  EXPECT_NEAR(doc_number(d, elemInst, "retime_out", 0, 0), 2.0, 1e-6);
  // Element root link (a1b2c3:effect_mask_layer) must remap to the refreshed child subject.
  int elemSub = 0;
  for (const int id : doc_layers(d)) {
    if ((int)doc_number(d, id, "parent", 0, 0) == elemInst &&
        doc_word(d, id, "kind") == "shape") {
      elemSub = id;
    }
  }
  ASSERT_GT(elemSub, 0);
  EXPECT_EQ((int)std::lround(
                doc_number(d, elemInst, "a1b2c3:effect_mask_layer", 0, 0)),
            elemSub);

  fs::remove_all(tmpDir, ec);
}

TEST(PathsContinuity, AuditFixes_MotionPathOvershootHoldWaveCacheAndSlot3) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;
  const std::string font =
      find_font("third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());

  // V4a: motion_path preserves overshoot progress s > 1.5 without clamping.
  const int over = doc_add(d, "shape", "rect");
  ASSERT_GT(over, 0);
  ASSERT_TRUE(doc_key(d, over, "x", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, over, "x", 1.0, 1.0));
  ASSERT_TRUE(doc_easing(d, over, "x", 0.0, "Bezier 0.2 3.0 0.8 3.0"));
  ASSERT_TRUE(doc_say(d, over, "motion_path", "0:0,0.4,0,0,0.4,0"));
  const double sx = doc_number(d, over, "x", 0.5, 0.0);
  ASSERT_GT(sx, 1.5);  // Overshoot exceeds old 1.5 clamp ceiling.
  const math::double3 mpOver = doc_motion_path_offset(d, over, 0.5);
  const double expectedY =
      3.0 * (1.0 - sx) * (1.0 - sx) * sx * 0.4 + 3.0 * (1.0 - sx) * sx * sx * 0.4;
  EXPECT_NEAR(mpOver.y, expectedY, 1e-4);

  // V4b: static Hold on X must NOT suppress motion_path when Y is moving.
  const int yMove = doc_add(d, "shape", "rect");
  ASSERT_GT(yMove, 0);
  ASSERT_TRUE(doc_key(d, yMove, "x", 0.0, 0.2));
  ASSERT_TRUE(doc_key(d, yMove, "x", 1.0, 0.2));
  ASSERT_TRUE(doc_easing(d, yMove, "x", 0.0, "Hold"));
  ASSERT_TRUE(doc_key(d, yMove, "y", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, yMove, "y", 1.0, 1.0));
  ASSERT_TRUE(doc_say(d, yMove, "motion_path", "0:0.4,0,0,0.4,0,0"));
  const math::double3 mpY = doc_motion_path_offset(d, yMove, 0.5);
  EXPECT_NEAR(mpY.x, 0.3, 1e-4);

  // copy_on path guide populates place_cache.along[layer] for O(1) per-letter reuse.
  const int guide = doc_add(d, "shape", "circle");
  ASSERT_GT(guide, 0);
  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "WAVE"));
  ASSERT_TRUE(doc_set(d, txt, "copy_on", guide));
  env.Sync(0.0);
  const auto p0 = doc_place(d, txt, 0.0, 0, 1, true);
  ASSERT_TRUE(d.place_cache.along.count(txt) > 0);
  EXPECT_NE(d.place_cache.along.at(txt).of, nullptr);
  EXPECT_EQ(d.place_cache.along.at(txt).each.size(), 12u);
  const auto p1 = doc_place(d, txt, 0.0, 0, 1, true);
  EXPECT_NEAR(p0[3][0], p1[3][0], 1e-6);
  EXPECT_NEAR(p0[3][1], p1[3][1], 1e-6);
  ASSERT_TRUE(doc_set(d, txt, "copy_on", 0.0));
  ASSERT_TRUE(doc_say(d, txt, "split", "letters"));

  // V6: 3 clip mattes + text_clip (slot 3) coexist cleanly without clobbering slot 3.
  ASSERT_TRUE(doc_say(d, txt, "text_clip", "letter"));
  int prev = txt;
  for (int i = 0; i < 3; ++i) {
    const int clip = doc_add(d, "shape", "rect");
    ASSERT_GT(clip, 0);
    ASSERT_TRUE(doc_set(d, prev, "clip", 1.0));
    prev = clip;
  }
  env.Sync(0.0);
  const auto txtIt = d.on_stage.shown.find(txt);
  ASSERT_NE(txtIt, d.on_stage.shown.end());
  ASSERT_TRUE(txtIt->second.in);
  ASSERT_NE(txtIt->second.drawn, nullptr);
  int checkedSlot3 = 0;
  for (const Stage::Renderable& r : env.stage.renderables) {
    if (r.of != txtIt->second.drawn->sheet || r.matte) continue;
    const auto miIt = d.copy_materials.looks.find(r.thing.getId());
    if (miIt == d.copy_materials.looks.end() || !miIt->second) continue;
    const auto use = stage_param_get_float4(miIt->second, "matteUse");
    EXPECT_GT(use.w, 0.5f);  // slot 3 reserved for text_clip must stay intact
    ++checkedSlot3;
  }
  EXPECT_GT(checkedSlot3, 0);

  // V6b: releasing slot 0 while slot 1 is active must allocate the free slot 0
  // on the next matted() call without colliding with or overwriting slot 1.
  filament::MaterialInstance* testMi = nullptr;
  for (const Stage::Renderable& r : env.stage.renderables) {
    if (r.of != txtIt->second.drawn->sheet || r.matte) continue;
    auto miIt = d.copy_materials.looks.find(r.thing.getId());
    if (miIt != d.copy_materials.looks.end() && miIt->second) {
      testMi = miIt->second;
      break;
    }
  }
  ASSERT_NE(testMi, nullptr);
  unmatte_look(env.stage, testMi);
  const int m0 = matte(env.stage, txtIt->second.drawn->sheet,
                       {filament::math::mat4f{}});
  const int m1 = matte(env.stage, txtIt->second.drawn->sheet,
                       {filament::math::mat4f{}});
  ASSERT_GE(m0, 0);
  ASSERT_GE(m1, 0);
  ASSERT_TRUE(matted(env.stage, testMi, m0, true, 0.f));   // slot 0
  ASSERT_TRUE(matted(env.stage, testMi, m1, false, 0.f));  // slot 1
  release_matte(env.stage, m0);                            // frees slot 0; slot 1 stays
  const int m2 = matte(env.stage, txtIt->second.drawn->sheet,
                       {filament::math::mat4f{}});
  ASSERT_GE(m2, 0);
  ASSERT_TRUE(matted(env.stage, testMi, m2, true, 0.f));   // must reuse slot 0, not clobber slot 1
  const auto afterRealloc = stage_param_get_float4(testMi, "matteUse");
  EXPECT_GT(afterRealloc.x, 0.5f);   // slot 0 = inside (+1)
  EXPECT_LT(afterRealloc.y, -0.5f);  // slot 1 = outside (-1) preserved
  EXPECT_GT(afterRealloc.w, 0.5f);   // slot 3 = text_clip preserved
  int slot0Count = 0, slot1Count = 0;
  for (const Stage::Cut& c : env.stage.cuts) {
    if (c.look != testMi) continue;
    if (c.slot == 0) ++slot0Count;
    if (c.slot == 1) ++slot1Count;
  }
  EXPECT_EQ(slot0Count, 1);
  EXPECT_EQ(slot1Count, 1);
  release_matte(env.stage, m1);
  release_matte(env.stage, m2);
}

TEST(PathsContinuity, GameUiAndMixedFpsMvGaps) {
  StageDoc env;
  ASSERT_NE(env.doc, nullptr);
  Doc& d = *env.doc;

  // 1. Per-group/layer frame_rate (12fps = 2s on 60fps comp) steps keyframes,
  //    signals, JS expressions, and FX shader time while camera stays smooth 60fps.
  const int charGrp = doc_add(d, "shape", "null");
  ASSERT_GT(charGrp, 0);
  ASSERT_TRUE(doc_set(d, charGrp, "frame_rate", 12.0));
  const int hero = doc_add(d, "shape", "rect");
  ASSERT_GT(hero, 0);
  ASSERT_TRUE(doc_parent(d, hero, charGrp));
  ASSERT_TRUE(doc_key(d, hero, "x", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, hero, "x", 1.0, 1.0));
  ASSERT_TRUE(doc_say(d, hero, "signals", "y + -0.5 0.5 wave sine 1.0 0.0"));
  ASSERT_TRUE(doc_say(d, hero, "script", "shelves/expressions/wave.js"));
  ASSERT_TRUE(doc_say(d, hero, "fx", "shelves/effects/stylize/sl_halftone.wgsl"));

  const int cam = doc_add(d, "camera", "");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_key(d, cam, "x", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, cam, "x", 1.0, 1.0));

  const double t1 = 1.0 / 60.0, t2 = 3.0 / 60.0, t3 = 6.0 / 60.0;
  env.Sync(t1);
  ASSERT_TRUE(draw(env.stage, nullptr));
  const double hx1 = doc_number(d, hero, "x", t1, -1.0);
  const double hy1 = doc_number(d, hero, "y", t1, -1.0);
  const auto hp1 = doc_place(d, hero, t1);
  ASSERT_TRUE(d.effects.layerFx.count(hero) > 0);
  const double fxTime1 = d.effects.layerFx.at(hero).cachedLayerTime;
  const double cx1 = doc_number(d, cam, "x", t1, -1.0);

  env.Sync(t2);
  ASSERT_TRUE(draw(env.stage, nullptr));
  const double hx2 = doc_number(d, hero, "x", t2, -1.0);
  const double hy2 = doc_number(d, hero, "y", t2, -1.0);
  const auto hp2 = doc_place(d, hero, t2);
  const double fxTime2 = d.effects.layerFx.at(hero).cachedLayerTime;
  const double cx2 = doc_number(d, cam, "x", t2, -1.0);

  // Within the first 12fps step [0, 1/12), hero stays strictly held while camera moves smoothly.
  EXPECT_NEAR(hx1, 0.0, 1e-6);
  EXPECT_NEAR(hx2, hx1, 1e-6);
  EXPECT_NEAR(hy2, hy1, 1e-6);
  EXPECT_NEAR(hp2[3][0], hp1[3][0], 1e-6);
  EXPECT_NEAR(hp2[3][1], hp1[3][1], 1e-6);
  EXPECT_NEAR(fxTime1, 0.0, 1e-6);
  EXPECT_NEAR(fxTime2, 0.0, 1e-6);
  EXPECT_GT(cx2 - cx1, 0.02);

  // Crossing 1/12s advances all hero clocks together to the 1/12s step.
  env.Sync(t3);
  ASSERT_TRUE(draw(env.stage, nullptr));
  EXPECT_NEAR(doc_number(d, hero, "x", t3, -1.0), 1.0 / 12.0, 1e-6);
  EXPECT_GT(doc_number(d, hero, "y", t3, -1.0), hy1 + 0.1);
  EXPECT_NEAR(d.effects.layerFx.at(hero).cachedLayerTime, 1.0 / 12.0, 1e-6);

  // 2. Explicit FX coordinate space (`effect_space`: screen vs object).
  ASSERT_TRUE(doc_say(d, hero, "effect_space", "screen"));
  env.Sync(t3);
  EXPECT_FALSE(d.effects.layerFx.at(hero).world);
  ASSERT_TRUE(doc_say(d, hero, "effect_space", "object"));
  env.Sync(t3);
  EXPECT_TRUE(d.effects.layerFx.at(hero).world);
  ASSERT_TRUE(doc_say(d, hero, "fx", ""));
  ASSERT_TRUE(doc_set(d, cam, "visible", 0.0));
  ASSERT_TRUE(doc_set(d, charGrp, "visible", 0.0));
  env.stage.now = 0.0;

  // 3. Multi-level nested mattes (`clip = 1` inside `group_mask = "mask"` uses matte0 + matte1).
  const int panelGrp = doc_add(d, "shape", "null");
  ASSERT_GT(panelGrp, 0);
  ASSERT_TRUE(doc_say(d, panelGrp, "group_mask", "mask"));
  const int baseChar = doc_add(d, "shape", "rect");
  ASSERT_GT(baseChar, 0);
  ASSERT_TRUE(doc_parent(d, baseChar, panelGrp));
  ASSERT_TRUE(doc_say(d, baseChar, "fill", "ff2222"));
  ASSERT_TRUE(doc_set(d, baseChar, "scale_x", 0.6));
  ASSERT_TRUE(doc_set(d, baseChar, "scale_y", 0.6));
  ASSERT_TRUE(doc_set(d, baseChar, "x", -0.25));  // left half

  const int highlight = doc_add(d, "shape", "rect");
  ASSERT_GT(highlight, 0);
  ASSERT_TRUE(doc_parent(d, highlight, panelGrp));
  ASSERT_TRUE(doc_say(d, highlight, "fill", "2255ff"));
  ASSERT_TRUE(doc_set(d, highlight, "scale_x", 1.8));
  ASSERT_TRUE(doc_set(d, highlight, "scale_y", 1.8));
  ASSERT_TRUE(doc_set(d, highlight, "clip", 1.0));  // clips to baseChar AND panelGrp's mask

  const int slashMask = doc_add(d, "shape", "rect");
  ASSERT_GT(slashMask, 0);
  ASSERT_TRUE(doc_parent(d, slashMask, panelGrp));
  ASSERT_TRUE(doc_set(d, slashMask, "scale_x", 0.6));
  ASSERT_TRUE(doc_set(d, slashMask, "scale_y", 0.6));
  ASSERT_TRUE(doc_set(d, slashMask, "x", 0.0));  // center overlaps right half of baseChar

  env.Sync(0.0);
  ASSERT_TRUE(d.on_stage.cuts.count(highlight) > 0);
  const auto& hcut = d.on_stage.cuts.at(highlight);
  EXPECT_EQ(hcut.from, baseChar);
  EXPECT_GE(hcut.matte, 0);
  ASSERT_EQ(hcut.extra.size(), 1u);
  EXPECT_EQ(hcut.extra[0].from, slashMask);
  EXPECT_GE(hcut.extra[0].matte, 0);

  // Verify actual rendered intersection pixels: blue only where BOTH baseChar & slashMask overlap.
  std::vector<uint8_t> rgba((size_t)env.stage.w * (size_t)env.stage.h * 4, 0);
  ASSERT_TRUE(draw(env.stage, nullptr));
  ASSERT_TRUE(draw(env.stage, &rgba));
  auto sampleAt = [&](double wx, double wy) -> std::array<int, 3> {
    const auto pt = doc_seen(d, {wx, wy, 0.0});
    const int px = std::clamp((int)std::lround(pt.x), 0, env.stage.w - 1);
    const int py = std::clamp((int)std::lround(pt.y), 0, env.stage.h - 1);
    const size_t off = ((size_t)py * (size_t)env.stage.w + (size_t)px) * 4;
    return {rgba[off], rgba[off + 1], rgba[off + 2]};
  };
  const auto bothIn = sampleAt(-0.12, 0.0);    // inside baseChar [-0.55,+0.05] AND slashMask [-0.30,+0.30]
  const auto onlyBase = sampleAt(-0.45, 0.0);  // inside baseChar only (clipped out by slashMask)
  const auto onlySlash = sampleAt(0.18, 0.0);  // inside slashMask only (clipped out by baseChar)
  EXPECT_GT(bothIn[2], bothIn[0] + 80) << "intersection should render blue highlight";
  EXPECT_LT(onlyBase[2], 60) << "outside outer group_mask must be clipped";
  EXPECT_LT(onlySlash[2], 60) << "outside inner clip-to-below must be clipped";

  // Clearing group_mask releases the extra matte slot cleanly.
  ASSERT_TRUE(doc_say(d, panelGrp, "group_mask", "none"));
  env.Sync(0.0);
  EXPECT_TRUE(d.on_stage.cuts.at(highlight).extra.empty());
  ASSERT_TRUE(doc_set(d, panelGrp, "visible", 0.0));

  // 4. Stylo CSS group (`ui_badge.css`): Signal-driven child resize + nested flex group + auto-fit plate.
  const int badgeGrp = doc_add(d, "shape", "null");
  ASSERT_GT(badgeGrp, 0);
  ASSERT_TRUE(doc_say(d, badgeGrp, "script", "shelves/expressions/ui_badge.css"));
  const int plate = doc_add(d, "shape", "rect");
  ASSERT_GT(plate, 0);
  ASSERT_TRUE(doc_parent(d, plate, badgeGrp));
  ASSERT_TRUE(doc_set(d, plate, "scale_x", 0.2));
  ASSERT_TRUE(doc_set(d, plate, "scale_y", 0.2));
  const int dynIcon = doc_add(d, "shape", "rect");
  ASSERT_GT(dynIcon, 0);
  ASSERT_TRUE(doc_parent(d, dynIcon, badgeGrp));
  ASSERT_TRUE(doc_set(d, dynIcon, "scale_x", 0.2));
  ASSERT_TRUE(doc_set(d, dynIcon, "scale_y", 0.2));
  ASSERT_TRUE(doc_say(d, dynIcon, "signals", "scale_x + 0.0 0.8 wave sine 0.5 0.0"));

  const int nestedRow = doc_add(d, "shape", "null");
  ASSERT_GT(nestedRow, 0);
  ASSERT_TRUE(doc_parent(d, nestedRow, badgeGrp));
  ASSERT_TRUE(doc_say(d, nestedRow, "script", "shelves/expressions/flex_row.css"));
  const int subA = doc_add(d, "shape", "rect");
  const int subB = doc_add(d, "shape", "rect");
  ASSERT_GT(subA, 0);
  ASSERT_GT(subB, 0);
  ASSERT_TRUE(doc_parent(d, subA, nestedRow));
  ASSERT_TRUE(doc_parent(d, subB, nestedRow));
  ASSERT_TRUE(doc_set(d, subA, "scale_x", 0.25));
  ASSERT_TRUE(doc_set(d, subB, "scale_x", 0.25));

  env.Sync(0.0);
  const auto plateM0 = doc_place(d, plate, 0.0);
  const double plateW0 = length(plateM0[0].xyz);
  const auto nestedM0 = doc_place(d, nestedRow, 0.0);
  const auto iconM0 = doc_place(d, dynIcon, 0.0);
  // Nested group must have positive laid width so icon and nestedRow sit apart horizontally.
  EXPECT_GT(nestedM0[3][0] - iconM0[3][0], 0.15);

  // At t=0.5s, wave signal grows dynIcon's scale_x -> plate auto-expands to wrap it.
  env.Sync(0.5);
  const auto plateM1 = doc_place(d, plate, 0.5);
  const double plateW1 = length(plateM1[0].xyz);
  EXPECT_GT(plateW1, plateW0 + 0.15) << "auto-fit plate must expand with Signal-driven child";
}

}  // namespace
}  // namespace motolii
