// GPU regression tests for Stage Edit View (desk) compositing with active Stage
// post-FX, off-stage pasteboard vectors, zoomed-in negative desk origins, and
// zero borrowed-runtime errors.

#include <gtest/gtest.h>

#include <cmath>
#include <filesystem>
#include <string>
#include <vector>

#include "base/runtime_errors.h"
#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/shown.h"
#include "document/match.h"
#include "document/undo.h"
#include "stage/live.h"
#include "stage/render/render_stage.h"

namespace motolii {
namespace {

namespace fs = std::filesystem;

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

std::string find_repo_file(const fs::path& start, const char* rel) {
  fs::path p = start;
  for (int i = 0; i < 6; ++i) {
    const fs::path cand = p / rel;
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

  StageDoc(int w = 320, int h = 180) : stage(open_stage(w, h)) {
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

TEST(StageDesk, StageFxPreservesOffStageVectorsAndZoomedUvWithoutErrors) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  ASSERT_NE(s.dawn, nullptr);

  // Attach a real WGSL Stage post-FX so `live_draw` takes the
  // `placed = desk && hasOver` path.
  doc_say(d, 0, "behind", "colour");
  doc_say(d, 0, "background", "d0d0d0");
  const std::string fxPath =
      find_repo_file(env.cwd.prev, "shelves/effects/color/bleach_bypass.wgsl");
  ASSERT_FALSE(fxPath.empty()) << "bleach_bypass.wgsl not found";
  doc_say(d, 0, "script", fxPath.c_str());

  // Vivid red rectangle straddling the right edge of the 320x180 composition
  // so it extends well onto the right pasteboard while leaving the left half
  // of the composition neutral grey.
  const int rect = doc_add(d, "shape", "rect");
  ASSERT_GT(rect, 0);
  doc_say(d, rect, "fill", "ff2020");
  doc_say(d, rect, "stroke", "");
  doc_set(d, rect, "wide", 1.8);
  doc_set(d, rect, "size", 1.6);
  doc_set(d, rect, "x", 2.6);
  doc_set(d, rect, "y", 0.0);
  env.Sync(0.0);
  ASSERT_TRUE(static_cast<bool>(s.vizOver))
      << "Stage post-FX did not activate s.vizOver";

  double frame[8] = {};
  ASSERT_TRUE(doc_frame(d, rect, 0.0, frame));
  const double compLeftEdge = frame[0] - 0.5 * frame[2];
  const double compRightEdge = frame[0] + 0.5 * frame[2];
  ASSERT_GT(compLeftEdge, 140.0) << "left side of comp should be uncovered (cx="
                                 << frame[0] << " w=" << frame[2] << ")";
  ASSERT_GT(compRightEdge, 350.0)
      << "rect should extend onto right pasteboard (cx=" << frame[0]
      << " w=" << frame[2] << ")";

  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);
  live->desk = live_open(s, 400, 240);
  ASSERT_NE(live->desk, nullptr);

  const uint64_t errBefore = runtime_error_count();

  // Case 1: Zoomed out (Fit) — comp rect [100..260, 60..150] inside 400x240
  // desk. Sample a pixel inside the rect on the right pasteboard (past x=260).
  s.desk.w = 400;
  s.desk.h = 240;
  s.desk.x = 100.0;
  s.desk.y = 60.0;
  s.desk.scale = 0.5;
  s.desk.point = 1.0;
  live_draw(s, live);
  s.dawn->wait_idle();
  const int slotFit = (live->desk->next + Live::N - 1) % Live::N;
  std::vector<uint8_t> rgbaFit(400u * 240u * 4u, 0);
  ASSERT_TRUE(s.dawn->readback_rgba8(live->desk->shared[slotFit], 400, 240,
                                     rgbaFit.data()));
  const int offX = std::clamp((int)std::lround(100.0 + 0.5 * (320.0 + compRightEdge) * 0.5),
                              264, 395);
  const int offY = std::clamp((int)std::lround(60.0 + frame[1] * 0.5), 60, 150);
  const size_t offIdx = ((size_t)offY * 400u + (size_t)offX) * 4u;
  EXPECT_GT(rgbaFit[offIdx + 0], rgbaFit[offIdx + 1] + 40)
      << "expected off-stage red shape on right pasteboard at (" << offX << ","
      << offY << "), frame=(" << frame[0] << "," << frame[1] << "," << frame[2]
      << "x" << frame[3] << "), got RGB=" << (int)rgbaFit[offIdx + 0] << ","
      << (int)rgbaFit[offIdx + 1] << "," << (int)rgbaFit[offIdx + 2];

  // Case 2: Zoomed in with negative desk origin (comp spills off top-left and
  // right). Left side stays neutral grey; right side hits the red rect cleanly
  // without UV squash or Dawn viewport error.
  s.desk.x = -120.0;
  s.desk.y = -80.0;
  s.desk.scale = 2.0;  // comp rect [-120..520, -80..280]
  live_draw(s, live);
  s.dawn->wait_idle();
  const int slotZoom = (live->desk->next + Live::N - 1) % Live::N;
  std::vector<uint8_t> rgbaZoom(400u * 240u * 4u, 0);
  ASSERT_TRUE(s.dawn->readback_rgba8(live->desk->shared[slotZoom], 400, 240,
                                     rgbaZoom.data()));
  const int zoomY = std::clamp((int)std::lround(-80.0 + frame[1] * 2.0), 10, 230);
  const size_t leftIdx = ((size_t)zoomY * 400u + 10u) * 4u;
  EXPECT_LT(std::abs((int)rgbaZoom[leftIdx + 0] - (int)rgbaZoom[leftIdx + 2]),
            25)
      << "zoomed-in left comp pixel should stay neutral grey (got RGB="
      << (int)rgbaZoom[leftIdx + 0] << "," << (int)rgbaZoom[leftIdx + 1] << ","
      << (int)rgbaZoom[leftIdx + 2] << ")";
  const int rightX = std::clamp(
      (int)std::lround(-120.0 + (compLeftEdge + 15.0) * 2.0), 200, 395);
  const size_t rightIdx = ((size_t)zoomY * 400u + (size_t)rightX) * 4u;
  EXPECT_GT(rgbaZoom[rightIdx + 0], rgbaZoom[rightIdx + 1] + 50)
      << "zoomed-in right comp pixel at (" << rightX << "," << zoomY
      << ") should hit red rect without UV drift (got RGB="
      << (int)rgbaZoom[rightIdx + 0] << "," << (int)rgbaZoom[rightIdx + 1]
      << "," << (int)rgbaZoom[rightIdx + 2] << ")";

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;

  live_close(s, live->desk);
  live->desk = nullptr;
  live_close(s, live);
}

}  // namespace
}  // namespace motolii
