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
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/undo.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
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

TEST(StageDesk, EachGroupFxNoRackThrashAnimatedCropAndViewBehind2DLayers) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  ASSERT_NE(s.dawn, nullptr);
  const uint64_t errBefore = runtime_error_count();

  doc_say(d, 0, "behind", "colour");
  doc_say(d, 0, "background", "000000");

  // 1. Keyframed crop_left evaluates at `now` (not hardcoded t=0) and stays
  //    active even when the layer is also matte-clipped (`shaped && cropped`).
  const int matteLayer = doc_add(d, "shape", "circle");
  const int croppedLayer = doc_add(d, "shape", "rect");
  ASSERT_GT(matteLayer, 0);
  ASSERT_GT(croppedLayer, 0);
  doc_say(d, matteLayer, "fill", "ffffff");
  doc_say(d, croppedLayer, "fill", "ff4040");
  ASSERT_TRUE(doc_set(d, croppedLayer, "clip", 1.0));
  ASSERT_TRUE(doc_key(d, croppedLayer, "crop_left", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, croppedLayer, "crop_left", 1.0, 0.5));
  ASSERT_TRUE(doc_key(d, croppedLayer, "clip_feather", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, croppedLayer, "clip_feather", 1.0, 12.0));
  env.Sync(0.0);
  EXPECT_TRUE(s.scissors.empty());
  const std::string cutHow0 = d.on_stage.cuts[croppedLayer].how;
  env.Sync(1.0);
  EXPECT_FALSE(s.scissors.empty())
      << "crop_left=0.5 at t=1.0 must stay active alongside shaped matte clip";
  EXPECT_NE(d.on_stage.cuts[croppedLayer].how, cutHow0)
      << "keyframed clip_feather must evaluate at `now` instead of t=0";

  // 2. Each-group FX must keep identical `e.st.files` between doc_layer_stands
  //    and doc_layers_fx (no twice-per-frame rack rebuild thrashing).
  const std::string fxPath =
      find_repo_file(env.cwd.prev, "shelves/effects/color/bleach_bypass.wgsl");
  ASSERT_FALSE(fxPath.empty());
  const int grp = doc_add(d, "shape", "null");
  const int grpKid = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_set(d, grp, "start", 0.0));
  ASSERT_TRUE(doc_set(d, grpKid, "start", 0.0));
  ASSERT_TRUE(doc_say(d, grp, "group_apply", "each"));
  ASSERT_TRUE(doc_say(d, grp, "fx", fxPath.c_str()));
  ASSERT_TRUE(doc_parent(d, grpKid, grp));
  env.Sync(0.0);
  auto fxIt = d.effects.layerFx.find(grpKid);
  ASSERT_NE(fxIt, d.effects.layerFx.end());
  const std::string filesAfterEval = fxIt->second.st.files;
  ASSERT_FALSE(filesAfterEval.empty());
  (void)doc_layer_stands(d, grpKid, fxIt->second);
  EXPECT_EQ(fxIt->second.st.files, filesAfterEval)
      << "doc_layer_stands must not drop Each-group FX and thrash e.st.rack";

  // 3. view_behind must include 2D/overlay (0x04) layers so blend=difference
  //    over a 2D green base produces magenta (white - green), not white.
  StageDoc blendEnv(160, 90);
  Stage& bs = blendEnv.stage;
  Doc& bd = *blendEnv.doc;
  doc_say(bd, 0, "behind", "colour");
  doc_say(bd, 0, "background", "000000");
  const int base2d = doc_add(bd, "shape", "rect");
  const int top2d = doc_add(bd, "shape", "rect");
  ASSERT_TRUE(doc_say(bd, base2d, "space", "2d"));
  ASSERT_TRUE(doc_say(bd, base2d, "fill", "00ff00"));
  ASSERT_TRUE(doc_say(bd, base2d, "stroke", ""));
  ASSERT_TRUE(doc_set(bd, base2d, "wide", 4.0));
  ASSERT_TRUE(doc_set(bd, base2d, "size", 4.0));
  ASSERT_TRUE(doc_say(bd, top2d, "space", "2d"));
  ASSERT_TRUE(doc_say(bd, top2d, "fill", "ffffff"));
  ASSERT_TRUE(doc_say(bd, top2d, "stroke", ""));
  ASSERT_TRUE(doc_set(bd, top2d, "wide", 4.0));
  ASSERT_TRUE(doc_set(bd, top2d, "size", 4.0));
  ASSERT_TRUE(doc_say(bd, top2d, "blend", "difference"));
  blendEnv.Sync(0.0);

  Live* live = live_open(bs, 160, 90);
  ASSERT_NE(live, nullptr);
  live_draw(bs, live);
  bs.dawn->wait_idle();
  const int slot = (live->next + Live::N - 1) % Live::N;
  std::vector<uint8_t> rgba(160u * 90u * 4u, 0);
  ASSERT_TRUE(bs.dawn->readback_rgba8(live->shared[slot], 160, 90, rgba.data()));
  const size_t mid = (45u * 160u + 80u) * 4u;
  EXPECT_GT(rgba[mid + 0], 180)
      << "difference(white, 2D green) should keep high R; got RGB="
      << (int)rgba[mid + 0] << "," << (int)rgba[mid + 1] << ","
      << (int)rgba[mid + 2];
  EXPECT_LT(rgba[mid + 1], 80)
      << "difference(white, 2D green) must see 2D green in view_behind and "
         "subtract G; got RGB="
      << (int)rgba[mid + 0] << "," << (int)rgba[mid + 1] << ","
      << (int)rgba[mid + 2];
  EXPECT_GT(rgba[mid + 2], 180)
      << "difference(white, 2D green) should keep high B; got RGB="
      << (int)rgba[mid + 0] << "," << (int)rgba[mid + 1] << ","
      << (int)rgba[mid + 2];
  live_close(bs, live);

  // 4. Entering Edit View at default distance 1.0 must keep Stage 1:1 with
  //    zero size jump (no sudden shrinking) and keep d.camera.rig anchored to
  //    the production camera frame even when orbiting the overview camera.
  double frameBefore[8] = {};
  ASSERT_TRUE(doc_frame(d, matteLayer, 0.0, frameBefore));
  d.working_camera.asked = true;
  d.working_camera.position[0] = 0.0;
  d.working_camera.position[1] = 0.0;
  d.working_camera.position[2] = 1.0;
  env.Sync(0.0);
  double frameEdit[8] = {};
  ASSERT_TRUE(doc_frame(d, matteLayer, 0.0, frameEdit));
  EXPECT_NEAR(frameEdit[0], frameBefore[0], 1e-2);
  EXPECT_NEAR(frameEdit[1], frameBefore[1], 1e-2);
  EXPECT_NEAR(frameEdit[2], frameBefore[2], 1e-2);
  EXPECT_NEAR(frameEdit[3], frameBefore[3], 1e-2);
  const auto rigFront = d.camera.rig;
  d.working_camera.position[0] = 35.0;
  d.working_camera.position[1] = -20.0;
  d.working_camera.position[2] = 1.5;
  env.Sync(0.0);
  // Orbiting s.god must NOT drag d.camera.rig (production backdrop/2D rig).
  for (int col = 0; col < 4; ++col) {
    for (int row = 0; row < 4; ++row) {
      EXPECT_NEAR(d.camera.rig[col][row], rigFront[col][row], 1e-5);
    }
  }
  d.working_camera.asked = false;

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST(StageDesk, CameraReleaseTargetOrthoProjectionAndEditViewInvariants) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  const uint64_t errBefore = runtime_error_count();

  // 1. Parented rotated target + parented rotated camera: releasing Z-target
  //    via doc_camera_target_anchor + inverse(doc_above) must produce ZERO jump
  //    in both `eye` and `look`.
  const int targetParent = doc_add(d, "shape", "null");
  const int target = doc_add(d, "shape", "rect");
  const int camParent = doc_add(d, "shape", "null");
  const int cam = doc_add(d, "camera", "");
  ASSERT_GT(targetParent, 0);
  ASSERT_GT(target, 0);
  ASSERT_GT(camParent, 0);
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_set(d, targetParent, "x", 1.2));
  ASSERT_TRUE(doc_set(d, targetParent, "y", -0.4));
  ASSERT_TRUE(doc_set(d, targetParent, "rotate", 45.0));
  ASSERT_TRUE(doc_parent(d, target, targetParent));
  ASSERT_TRUE(doc_set(d, target, "x", 0.8));
  ASSERT_TRUE(doc_set(d, target, "z", -0.6));

  ASSERT_TRUE(doc_set(d, camParent, "x", -0.5));
  ASSERT_TRUE(doc_set(d, camParent, "rotate_y", 30.0));
  ASSERT_TRUE(doc_set(d, camParent, "rotate", -15.0));
  ASSERT_TRUE(doc_parent(d, cam, camParent));
  ASSERT_TRUE(doc_set(d, cam, "x", 0.3));
  ASSERT_TRUE(doc_set(d, cam, "y", 0.2));
  ASSERT_TRUE(doc_set(d, cam, "target", (double)target));
  env.Sync(0.0);

  const DocViewCamera beforeRelease = doc_view_camera_of(d, cam, 0.0);
  const filament::math::double3 anchor = doc_camera_target_anchor(d, cam, 0.0);
  const filament::math::mat4 invAbove = inverse(doc_above(d, cam, 0.0));
  const filament::math::double3 delta =
      (invAbove * filament::math::double4{anchor, 0.0}).xyz;
  const double cx = doc_number(d, cam, "x", 0.0, 0.0);
  const double cy = doc_number(d, cam, "y", 0.0, 0.0);
  const double cz = doc_number(d, cam, "z", 0.0, 0.0);
  ASSERT_TRUE(doc_put(d, cam, "x", 0.0, cx + delta.x));
  ASSERT_TRUE(doc_put(d, cam, "y", 0.0, cy + delta.y));
  ASSERT_TRUE(doc_put(d, cam, "z", 0.0, cz + delta.z));
  ASSERT_TRUE(doc_put(d, cam, "target", 0.0, 0.0));
  env.Sync(0.0);

  const DocViewCamera afterRelease = doc_view_camera_of(d, cam, 0.0);
  for (int i = 0; i < 3; ++i) {
    EXPECT_NEAR(afterRelease.look[i], beforeRelease.look[i], 1e-5);
    EXPECT_NEAR(afterRelease.eye[i], beforeRelease.eye[i], 1e-5);
  }

  // 2. Orthographic + lens-shift camera under zoomed desk_lay: pre-desk
  //    projection (`s.desk.was`) must remain identical to non-desk projection
  //    so workers/WebGPU/doc_seen never shrink or drift with viewport zoom.
  ASSERT_TRUE(doc_say(d, cam, "projection", "orthographic"));
  ASSERT_TRUE(doc_set(d, cam, "shift_x", 0.25));
  ASSERT_TRUE(doc_set(d, cam, "shift_y", -0.15));
  env.Sync(0.0);
  const filament::math::mat4 prodProj = stage_cam_proj(s.camera);
  const filament::math::double2 seenBefore =
      doc_seen(d, filament::math::double3{0.5, -0.2, -0.4});

  s.desk.w = 640;
  s.desk.h = 360;
  s.desk.x = -120.0;
  s.desk.y = -80.0;
  s.desk.scale = 3.5;
  s.desk.point = 1.0;
  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);
  live_draw(s, live);
  // While desk is active, s.desk.was holds the exact un-zoomed production proj
  // (restored on exit), and doc_seen remains invariant to desk zoom/pan.
  const filament::math::double2 seenAfter =
      doc_seen(d, filament::math::double3{0.5, -0.2, -0.4});
  EXPECT_NEAR(seenAfter.x, seenBefore.x, 1e-3);
  EXPECT_NEAR(seenAfter.y, seenBefore.y, 1e-3);
  const filament::math::mat4 projAfter = stage_cam_proj(s.camera);
  for (int col = 0; col < 4; ++col) {
    for (int row = 0; row < 4; ++row) {
      EXPECT_NEAR(projAfter[col][row], prodProj[col][row], 1e-5);
    }
  }
  live_close(s, live);

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST(StageDesk, BoxcamBlendShiftLockedHoldAndCameraFrameInvariants) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;

  // 1. Multi-camera Cinemachine opacity blend: bottom camera A at x=0, f/0 (off),
  //    top camera B at x=4, distance=2, aperture=2.0, opacity=0.5.
  const int camA = doc_add(d, "camera", "camera");
  const int camB = doc_add(d, "camera", "camera");
  ASSERT_GT(camA, 0);
  ASSERT_GT(camB, 0);
  ASSERT_TRUE(doc_set(d, camA, "x", 0.0));
  ASSERT_TRUE(doc_set(d, camA, "distance", 1.0));
  ASSERT_TRUE(doc_set(d, camB, "x", 4.0));
  ASSERT_TRUE(doc_set(d, camB, "distance", 2.0));
  ASSERT_TRUE(doc_set(d, camB, "aperture", 2.0));
  ASSERT_TRUE(doc_set(d, camB, "opacity", 0.5));
  env.Sync(0.0);

  const DocCameraFrame mid = doc_blended_camera_of(d, 0.0, (int)s.w, (int)s.h);
  EXPECT_TRUE(mid.blended);
  EXPECT_NEAR(mid.look.x, 2.0, 1e-5);
  EXPECT_NEAR(mid.far, 1.5, 1e-5);
  // Aperture blends in 1/f (CoC) space: lerp(0, 1/2.0, 0.5) = 0.25 -> f/4.0.
  EXPECT_NEAR(mid.aperture, 4.0, 1e-4);

  // opacity=0 skips camB completely so camA stays active.
  ASSERT_TRUE(doc_set(d, camB, "opacity", 0.0));
  env.Sync(0.0);
  const DocCameraFrame skip = doc_blended_camera_of(d, 0.0, (int)s.w, (int)s.h);
  EXPECT_FALSE(skip.blended);
  EXPECT_EQ(skip.activeCamera, camA);
  EXPECT_NEAR(skip.look.x, 0.0, 1e-5);

  // 2. Lens shift 2x consistency between Filament projection and doc_camera_frame_world.
  ASSERT_TRUE(doc_set(d, camA, "shift_x", 0.2));
  ASSERT_TRUE(doc_set(d, camA, "shift_y", -0.1));
  env.Sync(0.0);
  const DocCameraFrame shifted =
      doc_camera_frame_world(d, camA, 0.0, (int)s.w, (int)s.h);
  const filament::math::double2 centerPx = doc_seen(d, shifted.frameCenter);
  EXPECT_NEAR(centerPx.x, double(s.w) * 0.5, 1.0);
  EXPECT_NEAR(centerPx.y, double(s.h) * 0.5, 1.0);

  // 3. Locked camera is rejected by doc_hold immediately.
  ASSERT_TRUE(doc_set(d, camA, "lock", 1.0));
  EXPECT_FALSE(doc_hold(d, camA));
  ASSERT_TRUE(doc_set(d, camA, "lock", 0.0));
  EXPECT_TRUE(doc_hold(d, camA));

  // 4. Perspective cam_frame & cam_roll unprojection must work under Filament's
  //    infinite far plane (ndcZ=0 finite point, never ndcZ=+1 where w=0).
  ASSERT_TRUE(doc_set(d, camA, "shift_x", 0.0));
  ASSERT_TRUE(doc_set(d, camA, "shift_y", 0.0));
  env.Sync(0.0);
  const double distBefore = doc_number(d, camA, "distance", 0.0, 1.0);
  EXPECT_TRUE(doc_carry(d, "cam_frame", double(s.w) * 0.75, double(s.h) * 0.25));
  EXPECT_TRUE(doc_carry(d, "cam_frame", double(s.w) * 0.90, double(s.h) * 0.10));
  EXPECT_GT(doc_number(d, camA, "distance", 0.0, 1.0), distBefore + 0.05);
  d.held = DocHeld{};
  EXPECT_TRUE(doc_hold(d, camA));
  const double rotBefore = doc_number(d, camA, "rotate", 0.0, 0.0);
  EXPECT_TRUE(doc_carry(d, "cam_roll", double(s.w) * 0.50, double(s.h) * 0.20));
  EXPECT_TRUE(doc_carry(d, "cam_roll", double(s.w) * 0.70, double(s.h) * 0.50));
  EXPECT_GT(std::fabs(doc_number(d, camA, "rotate", 0.0, 0.0) - rotBefore),
            10.0);
  d.held = DocHeld{};

  // 5. Orthogonal `perspective` dolly-zoom invariant: changing perspective
  //    across 0% (ortho), 50% (standard), and 100% (ultra-wide) keeps the
  //    Boxcam frame height identical while changing FOV/pullback; `depth_blur`
  //    maps linearly to CoC without inverse f-number math.
  const int camP = doc_add(d, "camera", "camera");
  ASSERT_GT(camP, 0);
  ASSERT_TRUE(doc_set(d, camP, "distance", 1.2));
  ASSERT_TRUE(doc_set(d, camP, "perspective", 50.0));
  const DocCameraFrame f50 =
      doc_camera_frame_world(d, camP, 0.0, (int)s.w, (int)s.h);
  ASSERT_TRUE(doc_set(d, camP, "perspective", 100.0));
  const DocCameraFrame f100 =
      doc_camera_frame_world(d, camP, 0.0, (int)s.w, (int)s.h);
  ASSERT_TRUE(doc_set(d, camP, "perspective", 0.0));
  const DocCameraFrame f0 =
      doc_camera_frame_world(d, camP, 0.0, (int)s.w, (int)s.h);
  EXPECT_FALSE(f50.ortho);
  EXPECT_FALSE(f100.ortho);
  EXPECT_TRUE(f0.ortho);
  EXPECT_GT(f100.fov, f50.fov + 0.5);
  EXPECT_LT(f100.far, f50.far * 0.5);
  EXPECT_NEAR(length(f100.upVec), length(f50.upVec), 1e-5);
  EXPECT_NEAR(length(f0.upVec), length(f50.upVec), 1e-5);
  ASSERT_TRUE(doc_set(d, camP, "depth_blur", 50.0));
  const DocCameraFrame fBlur =
      doc_camera_frame_world(d, camP, 0.0, (int)s.w, (int)s.h);
  EXPECT_GT(fBlur.aperture, 0.5);
  EXPECT_LT(fBlur.aperture, 2.0);

  // 6. In Boxcam overview, `d.camera.rig` anchors the 2D onion overlay coplanar
  //    with the tilted Boxcam frame rectangle (`frame.corners[0..3]`), and
  //    orbiting `s.god` must not move `d.camera.rig`.
  ASSERT_TRUE(doc_set(d, camP, "rotate_x", 35.0));
  ASSERT_TRUE(doc_set(d, camP, "rotate_y", -25.0));
  d.working_camera.asked = true;
  env.Sync(0.0);
  const DocCameraFrame tilted =
      doc_blended_camera_of(d, 0.0, (int)s.w, (int)s.h);
  const filament::math::double3 rigCenter =
      (d.camera.rig * filament::math::double4{0.0, 0.0, 0.0, 1.0}).xyz;
  EXPECT_NEAR(rigCenter.x, tilted.frameCenter.x, 1e-4);
  EXPECT_NEAR(rigCenter.y, tilted.frameCenter.y, 1e-4);
  EXPECT_NEAR(rigCenter.z, tilted.frameCenter.z, 1e-4);
  const double halfY = kStageBack * (12.0 / 45.0);
  const double halfX = halfY * ((double)s.w / (double)s.h);
  const filament::math::double3 c0 =
      (d.camera.rig * filament::math::double4{-halfX, halfY, 0.0, 1.0}).xyz;
  const filament::math::double3 c2 =
      (d.camera.rig * filament::math::double4{halfX, -halfY, 0.0, 1.0}).xyz;
  EXPECT_NEAR(c0.x, tilted.corners[0].x, 1e-4);
  EXPECT_NEAR(c0.y, tilted.corners[0].y, 1e-4);
  EXPECT_NEAR(c0.z, tilted.corners[0].z, 1e-4);
  EXPECT_NEAR(c2.x, tilted.corners[2].x, 1e-4);
  EXPECT_NEAR(c2.y, tilted.corners[2].y, 1e-4);
  EXPECT_NEAR(c2.z, tilted.corners[2].z, 1e-4);
  const filament::math::mat4 rigBeforeOrbit = d.camera.rig;
  d.working_camera.position[0] = 3.5;
  d.working_camera.position[1] = 2.0;
  env.Sync(0.0);
  for (int col = 0; col < 4; ++col) {
    for (int row = 0; row < 4; ++row) {
      EXPECT_NEAR(d.camera.rig[col][row], rigBeforeOrbit[col][row], 1e-6);
    }
  }
  d.working_camera.asked = false;
}

TEST(StageDesk, SeamlessBackdropAndImplicitDefaultBoxcam) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  const uint64_t errBefore = runtime_error_count();

  ASSERT_TRUE(doc_say(d, 0, "behind", "colour"));
  ASSERT_TRUE(doc_say(d, 0, "background", "ffffff"));
  d.working_camera.asked = true;
  env.Sync(0.0);

  // 1. Implicit default Boxcam (`layer == 0`) exposes valid 4 corners + center
  //    with zero Camera layers in the document (`eye` coincides with s.god at 1:1).
  const std::string g0 = doc_gizmo(d, 0, 0.0);
  std::istringstream gs(g0);
  double vals[10] = {};
  for (int i = 0; i < 10; ++i) {
    ASSERT_TRUE(bool(gs >> vals[i])) << "gizmo(0) = " << g0;
  }
  EXPECT_NEAR(vals[0], 0.0, 2.0);
  EXPECT_NEAR(vals[1], 0.0, 2.0);
  EXPECT_NEAR(vals[4], 320.0, 2.0);
  EXPECT_NEAR(vals[5], 180.0, 2.0);
  EXPECT_NEAR(vals[8], 160.0, 2.0);
  EXPECT_NEAR(vals[9], 90.0, 2.0);

  // 2. Seamless infinite canvas backdrop fills the entire widened desk viewport
  //    (outer corner pixel stays bright white, tinted only by the subtle ~14%
  //    rangefinder veil — never a black surround frame).
  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);
  live->desk = live_open(s, 400, 240);
  ASSERT_NE(live->desk, nullptr);
  s.desk.w = 400;
  s.desk.h = 240;
  s.desk.x = 100.0;
  s.desk.y = 60.0;
  s.desk.scale = 0.5;
  s.desk.point = 1.0;
  s.desk.workingView = true;
  Stage::DeskCamera defCam{};
  defCam.hasFrame = true;
  defCam.isOutput = true;
  defCam.frame[0] = 0.f;
  defCam.frame[1] = 0.f;
  defCam.frame[2] = 320.f;
  defCam.frame[3] = 0.f;
  defCam.frame[4] = 320.f;
  defCam.frame[5] = 180.f;
  defCam.frame[6] = 0.f;
  defCam.frame[7] = 180.f;
  s.desk.cameras = {defCam};
  live_draw(s, live);
  s.dawn->wait_idle();
  const int slot = (live->desk->next + Live::N - 1) % Live::N;
  std::vector<uint8_t> rgba(400u * 240u * 4u, 0);
  ASSERT_TRUE(
      s.dawn->readback_rgba8(live->desk->shared[slot], 400, 240, rgba.data()));
  // Top-left outside-frame corner (10, 10) must be bright (> 190, i.e. white
  // under ~14% veil), never black (< 30).
  const size_t cornerIdx = (10u * 400u + 10u) * 4u;
  EXPECT_GT(rgba[cornerIdx + 0], 190)
      << "expected seamless white canvas at outer desk corner, got RGB="
      << (int)rgba[cornerIdx + 0] << "," << (int)rgba[cornerIdx + 1] << ","
      << (int)rgba[cornerIdx + 2];
  EXPECT_GT(rgba[cornerIdx + 1], 190);
  EXPECT_GT(rgba[cornerIdx + 2], 190);

  // 3. Secondary Camera View pass (`s.film`, `s.desk.w = 0`) with a 35° tilted
  //    camera still fills all four corners with white backdrop (never tilted card).
  const int cam = doc_add(d, "camera", "camera");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_set(d, cam, "rotate_x", 35.0));
  ASSERT_TRUE(doc_set(d, cam, "rotate_y", -25.0));
  env.Sync(0.0);
  god_view(s, false);
  s.desk.w = 0;
  live_draw(s, live);
  s.dawn->wait_idle();
  const int filmSlot = (live->next + Live::N - 1) % Live::N;
  std::vector<uint8_t> filmRgba(320u * 180u * 4u, 0);
  ASSERT_TRUE(s.dawn->readback_rgba8(live->shared[filmSlot], 320, 180,
                                     filmRgba.data()));
  const size_t filmCorner = (8u * 320u + 8u) * 4u;
  EXPECT_GT(filmRgba[filmCorner + 0], 235)
      << "tilted Camera View corner should stay pure white, got RGB="
      << (int)filmRgba[filmCorner + 0] << "," << (int)filmRgba[filmCorner + 1]
      << "," << (int)filmRgba[filmCorner + 2];
  god_view(s, true);

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
  live_close(s, live->desk);
  live->desk = nullptr;
  live_close(s, live);
}

TEST(StageDesk, MatteSourceTeardownReleasesCutWithoutUafOrErrors) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  ASSERT_NE(s.dawn, nullptr);
  const uint64_t errBefore = runtime_error_count();

  const std::string font = find_repo_file(
      env.cwd.prev, "engine/third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());
  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "MASK"));
  const int fillShape = doc_add(d, "shape", "rect");
  ASSERT_GT(fillShape, 0);
  ASSERT_TRUE(doc_say(d, fillShape, "fill", "ff3366"));
  // Clip fillShape to the text layer directly below it (`clip = 1`, `clip_matte = alpha`).
  ASSERT_TRUE(doc_set(d, fillShape, "clip", 1.0));
  ASSERT_TRUE(doc_say(d, fillShape, "clip_matte", "alpha"));
  env.Sync(0.0);
  ASSERT_TRUE(d.on_stage.cuts.count(fillShape));
  EXPECT_EQ(d.on_stage.cuts[fillShape].from, txt);

  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);
  live_draw(s, live);
  s.dawn->wait_idle();

  // Trigger rapid rebuilds of the matte source (typing text + vector resize)
  // and full deletion of the matte source while fillShape still references it.
  ASSERT_TRUE(doc_hold(d, txt));
  for (const char* w : {"M", "MA", "MASKED", "MASKED TEXT"}) {
    ASSERT_TRUE(doc_carry_word(d, "text", w));
    live_draw(s, live);
  }
  ASSERT_TRUE(doc_let_go(d, true));
  live_draw(s, live);
  ASSERT_TRUE(doc_remove(d, txt));
  env.Sync(0.0);
  live_draw(s, live);
  s.dawn->wait_idle();

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
  live_close(s, live);
}

TEST(StageDesk, LiveTextTypingPreservesPathEffects) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  ASSERT_NE(s.dawn, nullptr);
  const uint64_t errBefore = runtime_error_count();

  const std::string font = find_repo_file(
      env.cwd.prev, "engine/third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());
  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "Hello"));
  ASSERT_TRUE(doc_say(d, txt, "path_ops", "zigzag trim"));
  ASSERT_TRUE(doc_set(d, txt, "zigzag", 0.08));
  ASSERT_TRUE(doc_set(d, txt, "zigzag_ridges", 8.0));
  ASSERT_TRUE(doc_set(d, txt, "trim", 0.4));
  env.Sync(0.0);

  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);
  auto checkBent = [&](const char* phase) {
    live_draw(s, live);
    const auto it = d.on_stage.shown.find(txt);
    ASSERT_NE(it, d.on_stage.shown.end()) << phase;
    ASSERT_NE(it->second.drawn, nullptr) << phase;
    EXPECT_FALSE(it->second.drawn->bentSteps.empty()) << phase;
    EXPECT_EQ(it->second.drawn->bentSteps[0].kind, 2) << phase;
    EXPECT_NEAR(it->second.drawn->bentSteps[0].a, 0.08f, 1e-4f) << phase;
    EXPECT_NEAR(it->second.drawn->trimmed.x, 0.4f, 1e-4f) << phase;
  };
  checkBent("initial plain text");

  // Live typing (carry_word) on plain cut-mesh text.
  ASSERT_TRUE(doc_hold(d, txt));
  ASSERT_TRUE(doc_carry_word(d, "text", "Hello!"));
  checkBent("live carry_word plain text");
  ASSERT_TRUE(doc_carry_word(d, "text", "Hello World"));
  checkBent("second live carry_word plain text");
  ASSERT_TRUE(doc_let_go(d, true));
  checkBent("after let_go plain text");

  // Also test styled vector text (non-cut vector_text path with textColors + trim).
  ASSERT_TRUE(doc_say(d, txt, "text_styles", "0 3 color: #ff0000"));
  env.Sync(0.0);
  checkBent("initial styled vector text");

  ASSERT_TRUE(doc_hold(d, txt));
  ASSERT_TRUE(doc_carry_word(d, "text", "Hello Styled"));
  checkBent("live carry_word styled vector text");
  ASSERT_TRUE(doc_let_go(d, true));
  checkBent("after let_go styled vector text");
  s.dawn->wait_idle();
  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
  live_close(s, live);
}

TEST(StageDesk, TwoDLayerOnionOverlayAndProductionCameraMaster) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  ASSERT_NE(s.dawn, nullptr);
  const uint64_t errBefore = runtime_error_count();

  ASSERT_TRUE(doc_say(d, 0, "behind", "colour"));
  ASSERT_TRUE(doc_say(d, 0, "background", "000000"));
  const int cam = doc_add(d, "camera", "camera");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_set(d, cam, "rotate_x", 25.0));
  ASSERT_TRUE(doc_set(d, cam, "rotate_y", -30.0));
  const int rect = doc_add(d, "shape", "rect");
  ASSERT_GT(rect, 0);
  ASSERT_TRUE(doc_say(d, rect, "space", "2d"));
  ASSERT_TRUE(doc_say(d, rect, "fill", "ff0000"));

  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);

  // 1. Boxcam overview with 2D overlay ON: 2D layer renders as a thin onion
  //    (~28% opacity) while `doc_frame` and `doc_hits_at` still project in
  //    Camera View composition coordinates via `s.film`.
  d.working_camera.asked = true;
  d.working_camera.show_2d_overlay = true;
  d.working_camera.position[0] = 4.0;
  d.working_camera.position[1] = 1.5;
  env.Sync(0.0);
  double f[8] = {};
  ASSERT_TRUE(doc_frame(d, rect, 0.0, f));
  EXPECT_NEAR(f[0], 160.0, 2.0);
  EXPECT_NEAR(f[1], 90.0, 2.0);
  int hits[8] = {};
  const int hitCount = doc_hits_at(d, 160.0, 90.0, 0.0, 4.0, hits, 8);
  ASSERT_GE(hitCount, 1);
  EXPECT_EQ(hits[0], rect);

  // Draw through `s.film` while still in Boxcam edit state vs production eval:
  // with show_2d_overlay=true in Boxcam, opacity is ~28% (dim red);
  // with show_2d_overlay=false, opacity is 0% (pure black);
  // with working_camera.asked=false (Camera View master), opacity is 100%.
  auto readCenterRed = [&]() -> int {
    god_view(s, false);
    s.desk.w = 0;
    live_draw(s, live);
    s.dawn->wait_idle();
    const int slot = (live->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> rgba(320u * 180u * 4u, 0);
    EXPECT_TRUE(s.dawn->readback_rgba8(live->shared[slot], 320, 180, rgba.data()));
    return (int)rgba[(90u * 320u + 160u) * 4u + 0];
  };

  const int onionRed = readCenterRed();
  EXPECT_GT(onionRed, 40);
  EXPECT_LT(onionRed, 200);

  d.working_camera.show_2d_overlay = false;
  env.Sync(0.0);
  const int hiddenRed = readCenterRed();
  EXPECT_LT(hiddenRed, 10);

  d.working_camera.asked = false;
  d.working_camera.show_2d_overlay = true;
  env.Sync(0.0);
  const int masterRed = readCenterRed();
  EXPECT_GT(masterRed, 230);

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
  live_close(s, live);
}

TEST(StageDesk, PureDawnCompositorBypassesFilamentFor2D25DAndMatte) {
  StageDoc env(320, 180);
  Stage& s = env.stage;
  Doc& d = *env.doc;
  ASSERT_NE(s.dawn, nullptr);
  EXPECT_EQ(s.view_behind, nullptr);
  EXPECT_EQ(s.behind, nullptr);
  EXPECT_EQ(s.behindDepth, nullptr);
  const uint64_t errBefore = runtime_error_count();

  ASSERT_TRUE(doc_say(d, 0, "behind", "colour"));
  ASSERT_TRUE(doc_say(d, 0, "background", "000000"));
  const int cam = doc_add(d, "camera", "camera");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_set(d, cam, "rotate_x", 20.0) && doc_set(d, cam, "rotate_y", -25.0));
  const int rect2d = doc_add(d, "shape", "rect");
  ASSERT_GT(rect2d, 0);
  ASSERT_TRUE(doc_say(d, rect2d, "space", "2d") &&
              doc_say(d, rect2d, "fill", "ff0000") &&
              doc_say(d, rect2d, "stroke", ""));

  Live* live = live_open(s, 320, 180);
  ASSERT_NE(live, nullptr);
  live->desk = live_open(s, 400, 240);
  ASSERT_NE(live->desk, nullptr);

  auto drawCameraCenterR = [&]() -> int {
    const uint64_t before = s.dawnComposeCount, beforeFil = s.filamentRenderCount;
    god_view(s, false); s.desk.w = 0;
    live_draw(s, live); s.dawn->wait_idle();
    EXPECT_EQ(s.dawnComposeCount, before + 1);
    EXPECT_EQ(s.filamentRenderCount, beforeFil);
    const int slot = (live->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> rgba(320u * 180u * 4u, 0);
    EXPECT_TRUE(s.dawn->readback_rgba8(live->shared[slot], 320, 180, rgba.data()));
    return (int)rgba[(90u * 320u + 160u) * 4u + 0];
  };

  // 1. Boxcam 2D onion overlay (~28% / 0%) and Camera View master (100%).
  d.working_camera.asked = true; d.working_camera.show_2d_overlay = true;
  env.Sync(0.0); ASSERT_TRUE(static_cast<bool>(s.dawnCompose));
  const int onionR = drawCameraCenterR();
  EXPECT_GT(onionR, 40); EXPECT_LT(onionR, 200);

  d.working_camera.show_2d_overlay = false;
  env.Sync(0.0); ASSERT_TRUE(static_cast<bool>(s.dawnCompose));
  EXPECT_LT(drawCameraCenterR(), 10);

  d.working_camera.asked = false; d.working_camera.show_2d_overlay = true;
  env.Sync(0.0); ASSERT_TRUE(static_cast<bool>(s.dawnCompose));
  EXPECT_GT(drawCameraCenterR(), 230);

  // Export readback (`draw(s, &pic)`) also routes through pure DawnCompositor.
  std::vector<uint8_t> expPic;
  const uint64_t beforeExport = s.dawnComposeCount, beforeExportFil = s.filamentRenderCount;
  ASSERT_TRUE(draw(s, &expPic, true));
  EXPECT_EQ(s.dawnComposeCount, beforeExport + 1);
  EXPECT_EQ(s.filamentRenderCount, beforeExportFil);
  const size_t expMid = (90u * 320u + 160u) * 4u;
  EXPECT_GT(expPic[expMid + 0], 230); EXPECT_LT(expPic[expMid + 1], 20);
  const auto rectIt = d.on_stage.shown.find(rect2d);
  ASSERT_NE(rectIt, d.on_stage.shown.end());
  ASSERT_NE(rectIt->second.drawn, nullptr);
  EXPECT_NE(rectIt->second.drawn->target, nullptr);
  EXPECT_EQ(rectIt->second.drawn->texture, nullptr);

  // 2. Desk pasteboard off-stage 2.5D vector shape via pure DawnCompositor.
  ASSERT_TRUE(doc_set(d, cam, "rotate_x", 0.0) && doc_set(d, cam, "rotate_y", 0.0));
  const int offRect = doc_add(d, "shape", "rect");
  ASSERT_GT(offRect, 0);
  ASSERT_TRUE(doc_say(d, offRect, "fill", "2060ff") && doc_say(d, offRect, "stroke", ""));
  ASSERT_TRUE(doc_set(d, offRect, "wide", 1.8) && doc_set(d, offRect, "size", 1.6) &&
              doc_set(d, offRect, "x", 2.6));
  env.Sync(0.0); ASSERT_TRUE(static_cast<bool>(s.dawnCompose));
  double offFrame[8] = {};
  ASSERT_TRUE(doc_frame(d, offRect, 0.0, offFrame));
  s.desk.w = 400; s.desk.h = 240; s.desk.x = 100.0; s.desk.y = 60.0;
  s.desk.scale = 0.5; s.desk.point = 1.0;
  const uint64_t beforeDesk = s.dawnComposeCount, beforeDeskFil = s.filamentRenderCount;
  live_draw(s, live); s.dawn->wait_idle();
  EXPECT_EQ(s.dawnComposeCount, beforeDesk + 1);
  EXPECT_EQ(s.filamentRenderCount, beforeDeskFil);
  const int deskSlot = (live->desk->next + Live::N - 1) % Live::N;
  std::vector<uint8_t> deskRgba(400u * 240u * 4u, 0);
  ASSERT_TRUE(s.dawn->readback_rgba8(live->desk->shared[deskSlot], 400, 240,
                                     deskRgba.data()));
  const int px = std::clamp(
      (int)std::lround(100.0 + 0.5 * (320.0 + offFrame[0] + 0.5 * offFrame[2]) * 0.5),
      264, 395);
  const int py = std::clamp((int)std::lround(60.0 + offFrame[1] * 0.5), 60, 150);
  const size_t pIdx = ((size_t)py * 400u + (size_t)px) * 4u;
  EXPECT_GT(deskRgba[pIdx + 2], deskRgba[pIdx + 0] + 80)
      << "expected pure-Dawn off-stage blue rect at (" << px << "," << py << ")";
  // Pure-Dawn Live buffers allocate zero Filament render targets or textures.
  for (int i = 0; i < Live::N; ++i) {
    EXPECT_EQ(live->target[i], nullptr); EXPECT_EQ(live->seen[i], nullptr);
    EXPECT_EQ(live->desk->target[i], nullptr); EXPECT_EQ(live->desk->seen[i], nullptr);
  }
  live_close(s, live->desk); live->desk = nullptr; live_close(s, live);

  // 3. 4-side crop (`crop_left = 0.5`) stays on pure Dawn without Filament fallback.
  StageDoc mEnv(160, 160);
  Stage& ms = mEnv.stage;
  Doc& md = *mEnv.doc;
  ms.transparentStage = true;
  const int cropRect = doc_add(md, "shape", "rect");
  ASSERT_GT(cropRect, 0);
  ASSERT_TRUE(doc_say(md, cropRect, "fill", "ff3020"));
  ASSERT_TRUE(doc_say(md, cropRect, "stroke", ""));
  ASSERT_TRUE(doc_set(md, cropRect, "wide", 4.0));
  ASSERT_TRUE(doc_set(md, cropRect, "size", 4.0));
  ASSERT_TRUE(doc_set(md, cropRect, "crop_left", 0.5));
  mEnv.Sync(0.0);
  ASSERT_FALSE(ms.scissors.empty());
  ASSERT_TRUE(static_cast<bool>(ms.dawnCompose));
  std::vector<uint8_t> cropPic;
  const uint64_t beforeCrop = ms.dawnComposeCount, beforeCropFil = ms.filamentRenderCount;
  ASSERT_TRUE(draw(ms, &cropPic, true));
  EXPECT_EQ(ms.dawnComposeCount, beforeCrop + 1);
  EXPECT_EQ(ms.filamentRenderCount, beforeCropFil);
  const size_t cLeft = (80u * 160u + 40u) * 4u, cRight = (80u * 160u + 120u) * 4u;
  EXPECT_EQ(cropPic[cLeft + 3], 0);
  EXPECT_GT(cropPic[cRight + 0], 200);
  EXPECT_GT(cropPic[cRight + 3], 200);
  // Rotated cropped layer cleanly falls back to Filament.
  ASSERT_TRUE(doc_set(md, cropRect, "rotate", 25.0));
  mEnv.Sync(0.0);
  EXPECT_FALSE(static_cast<bool>(ms.dawnCompose));
  ASSERT_TRUE(doc_remove(md, cropRect));

  // 4. Clip matte (`clip = 1`, alpha & inverted) via DawnCompositor::render_matte.
  ms.transparentStage = false;
  ASSERT_TRUE(doc_say(md, 0, "background", "000000"));
  const int maskCircle = doc_add(md, "shape", "circle"),
            fillRect = doc_add(md, "shape", "rect");
  ASSERT_GT(maskCircle, 0); ASSERT_GT(fillRect, 0);
  ASSERT_TRUE(doc_say(md, maskCircle, "fill", "ffffff"));
  ASSERT_TRUE(doc_say(md, maskCircle, "stroke", ""));
  ASSERT_TRUE(doc_set(md, maskCircle, "size", 1.0));
  ASSERT_TRUE(doc_say(md, fillRect, "fill", "20ff40"));
  ASSERT_TRUE(doc_say(md, fillRect, "stroke", ""));
  ASSERT_TRUE(doc_set(md, fillRect, "wide", 4.0));
  ASSERT_TRUE(doc_set(md, fillRect, "size", 4.0));
  ASSERT_TRUE(doc_set(md, fillRect, "clip", 1.0));
  ASSERT_TRUE(doc_say(md, fillRect, "clip_matte", "alpha"));
  mEnv.Sync(0.0);
  ASSERT_TRUE(static_cast<bool>(ms.dawnCompose));

  std::vector<uint8_t> mPic;
  const uint64_t beforeMatte = ms.dawnComposeCount, beforeMatteFil = ms.filamentRenderCount;
  ASSERT_TRUE(draw(ms, &mPic, true));
  EXPECT_EQ(ms.dawnComposeCount, beforeMatte + 1);
  EXPECT_EQ(ms.filamentRenderCount, beforeMatteFil);
  const size_t mMid = (80u * 160u + 80u) * 4u, mCorner = (8u * 160u + 8u) * 4u;
  EXPECT_GT(mPic[mMid + 1], 200); EXPECT_LT(mPic[mMid + 0], 60);
  EXPECT_LT(mPic[mCorner + 1], 20);
  const auto fillIt = md.on_stage.shown.find(fillRect);
  ASSERT_NE(fillIt, md.on_stage.shown.end());
  ASSERT_NE(fillIt->second.drawn, nullptr);
  EXPECT_NE(fillIt->second.drawn->target, nullptr);
  EXPECT_EQ(fillIt->second.drawn->texture, nullptr);

  ASSERT_TRUE(doc_set(md, fillRect, "clip_invert", 1.0));
  mEnv.Sync(0.0);
  ASSERT_TRUE(static_cast<bool>(ms.dawnCompose));
  ASSERT_TRUE(draw(ms, &mPic, true));
  EXPECT_EQ(ms.dawnComposeCount, beforeMatte + 2);
  EXPECT_EQ(ms.filamentRenderCount, beforeMatteFil);
  EXPECT_GT(mPic[mCorner + 1], 200); EXPECT_GT(mPic[mMid + 0], 200);

  // 5. Stage post-FX routes through pure Dawn and grades the output.
  const std::string fxPath =
      find_repo_file(mEnv.cwd.prev, "shelves/effects/color/bleach_bypass.wgsl");
  ASSERT_FALSE(fxPath.empty());
  ASSERT_TRUE(doc_say(md, 0, "script", fxPath.c_str()));
  mEnv.Sync(0.0);
  ASSERT_TRUE(static_cast<bool>(ms.dawnCompose));
  std::vector<uint8_t> fxPic;
  const uint64_t beforeFx = ms.dawnComposeCount, beforeFxFil = ms.filamentRenderCount;
  ASSERT_TRUE(draw(ms, &fxPic, true));
  EXPECT_EQ(ms.dawnComposeCount, beforeFx + 1);
  EXPECT_EQ(ms.filamentRenderCount, beforeFxFil);
  EXPECT_GT((int)fxPic[mCorner + 0], (int)mPic[mCorner + 0] + 40);

  // 6. Adding a 3D solid cleanly falls back to Filament and still renders.
  const int cube = doc_add(md, "solid", "cube");
  ASSERT_GT(cube, 0);
  mEnv.Sync(0.0);
  EXPECT_FALSE(static_cast<bool>(ms.dawnCompose));
  std::vector<uint8_t> solidPic;
  const uint64_t beforeSolid = ms.dawnComposeCount, beforeSolidFil = ms.filamentRenderCount;
  ASSERT_TRUE(draw(ms, &solidPic, true));
  EXPECT_EQ(ms.dawnComposeCount, beforeSolid);
  EXPECT_GT(ms.filamentRenderCount, beforeSolidFil);
  EXPECT_GT(solidPic[mCorner + 1], 150);
  const auto fillAfterIt = md.on_stage.shown.find(fillRect);
  ASSERT_NE(fillAfterIt, md.on_stage.shown.end());
  ASSERT_NE(fillAfterIt->second.drawn, nullptr);
  EXPECT_NE(fillAfterIt->second.drawn->texture, nullptr);

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST(StageDesk, PureDawnLayerFxAndHybrid3DWith2DOverlay) {
  const uint64_t errBefore = runtime_error_count();

  // 1. Per-layer WGSL FX executes on Pure Dawn without main-view Filament fallback.
  {
    StageDoc mEnv(160, 160);
    Stage& ms = mEnv.stage;
    Doc& md = *mEnv.doc;
    ASSERT_NE(ms.dawn, nullptr);
    ASSERT_TRUE(doc_say(md, 0, "behind", "colour"));
    ASSERT_TRUE(doc_say(md, 0, "background", "000000"));
    const int rect = doc_add(md, "shape", "rect");
    ASSERT_GT(rect, 0);
    ASSERT_TRUE(doc_say(md, rect, "fill", "ff2020"));
    ASSERT_TRUE(doc_say(md, rect, "stroke", ""));
    ASSERT_TRUE(doc_set(md, rect, "wide", 4.0));
    ASSERT_TRUE(doc_set(md, rect, "size", 4.0));
    mEnv.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(ms.dawnCompose));
    std::vector<uint8_t> rawPic;
    ASSERT_TRUE(draw(ms, &rawPic, true));
    const size_t mid = (80u * 160u + 80u) * 4u;
    ASSERT_GT(rawPic[mid + 0], 230);

    const std::string fxPath =
        find_repo_file(mEnv.cwd.prev, "shelves/effects/color/bleach_bypass.wgsl");
    ASSERT_FALSE(fxPath.empty());
    ASSERT_TRUE(doc_say(md, rect, "fx", fxPath.c_str()));
    mEnv.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(ms.dawnCompose));

    std::vector<uint8_t> fxPic;
    const uint64_t beforeFx = ms.dawnComposeCount, beforeFxFil = ms.filamentRenderCount;
    ASSERT_TRUE(draw(ms, &fxPic, true));
    EXPECT_EQ(ms.dawnComposeCount, beforeFx + 1);
    EXPECT_EQ(ms.filamentRenderCount, beforeFxFil);
    const auto fxIt = md.effects.layerFx.find(rect);
    ASSERT_NE(fxIt, md.effects.layerFx.end());
    EXPECT_EQ(fxIt->second.st.between[0], nullptr);
    EXPECT_GT(fxPic[mid + 0], 80);
    EXPECT_GT((int)rawPic[mid + 0] - (int)fxPic[mid + 0], 40)
        << "expected bleach_bypass layer FX to visibly darken red on pure Dawn";
    // Second frame hits FX cache with zero Filament renders.
    ASSERT_TRUE(draw(ms, &fxPic, true));
    EXPECT_EQ(ms.dawnComposeCount, beforeFx + 2);
    EXPECT_EQ(ms.filamentRenderCount, beforeFxFil);
  }

  // 2. Hybrid 3D solid (Filament s.view) + 2D overlay (Dawn s.dawnOverlay, no s.view_overlay).
  {
    StageDoc hEnv(160, 160);
    Stage& hs = hEnv.stage;
    Doc& hd = *hEnv.doc;
    ASSERT_NE(hs.dawn, nullptr);
    ASSERT_TRUE(doc_say(hd, 0, "behind", "colour"));
    ASSERT_TRUE(doc_say(hd, 0, "background", "102060"));
    const int cube = doc_add(hd, "solid", "cube");
    ASSERT_GT(cube, 0);
    const int ovRect = doc_add(hd, "shape", "rect");
    ASSERT_GT(ovRect, 0);
    ASSERT_TRUE(doc_say(hd, ovRect, "space", "2d"));
    ASSERT_TRUE(doc_say(hd, ovRect, "fill", "20ff40"));
    ASSERT_TRUE(doc_say(hd, ovRect, "stroke", ""));
    ASSERT_TRUE(doc_set(hd, ovRect, "wide", 1.5));
    ASSERT_TRUE(doc_set(hd, ovRect, "size", 1.5));
    hEnv.Sync(0.0);
    EXPECT_FALSE(static_cast<bool>(hs.dawnCompose));
    EXPECT_FALSE(hs.hasOverlay);
    ASSERT_TRUE(static_cast<bool>(hs.dawnOverlay));

    std::vector<uint8_t> hybridPic;
    const uint64_t beforeHybrid = hs.dawnComposeCount, beforeHybridFil = hs.filamentRenderCount;
    ASSERT_TRUE(draw(hs, &hybridPic, true));
    EXPECT_EQ(hs.dawnComposeCount, beforeHybrid + 1);
    EXPECT_GT(hs.filamentRenderCount, beforeHybridFil);
    const size_t mid = (80u * 160u + 80u) * 4u, corner = (8u * 160u + 8u) * 4u;
    EXPECT_GT(hybridPic[mid + 1], 180);
    EXPECT_LT(hybridPic[mid + 0], 80);
    EXPECT_GT(hybridPic[corner + 2], 50);
    EXPECT_LT(hybridPic[corner + 1], 60);
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST(StageDesk, PureDawnStaticTextMatteLayerFxAndAdvancedBlends) {
  const uint64_t errBefore = runtime_error_count();

  // 1. Plain static Text + Text Track Matte stay 100% pure Dawn (`filamentRenderCount == 0`).
  {
    StageDoc env(240, 160);
    Stage& s = env.stage;
    Doc& d = *env.doc;
    ASSERT_NE(s.dawn, nullptr);
    ASSERT_TRUE(doc_say(d, 0, "behind", "colour"));
    ASSERT_TRUE(doc_say(d, 0, "background", "000000"));
    const std::string font = find_repo_file(
        env.cwd.prev, "engine/third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
    ASSERT_FALSE(font.empty());
    const int txt = doc_add(d, "text", font.c_str());
    ASSERT_GT(txt, 0);
    ASSERT_TRUE(doc_say(d, txt, "text", "HI"));
    ASSERT_TRUE(doc_say(d, txt, "fill", "ffffff"));
    ASSERT_TRUE(doc_set(d, txt, "size", 2.0));
    env.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(s.dawnCompose));
    const auto txtIt = d.on_stage.shown.find(txt);
    ASSERT_NE(txtIt, d.on_stage.shown.end());
    ASSERT_NE(txtIt->second.drawn, nullptr);
    EXPECT_FALSE(txtIt->second.drawn->cut);
    EXPECT_NE(txtIt->second.drawn->target, nullptr);
    EXPECT_EQ(txtIt->second.drawn->texture, nullptr);

    std::vector<uint8_t> txtPic;
    const uint64_t beforeDawn = s.dawnComposeCount, beforeFil = s.filamentRenderCount;
    ASSERT_TRUE(draw(s, &txtPic, true));
    EXPECT_GT(s.dawnComposeCount, beforeDawn);
    EXPECT_EQ(s.filamentRenderCount, beforeFil);
    int brightPx = 0;
    for (size_t i = 0; i < txtPic.size(); i += 4)
      if (txtPic[i] > 180 && txtPic[i + 1] > 180 && txtPic[i + 2] > 180) ++brightPx;
    EXPECT_GT(brightPx, 50) << "expected visible static text pixels on pure Dawn";

    const int fillRect = doc_add(d, "shape", "rect");
    ASSERT_GT(fillRect, 0);
    ASSERT_TRUE(doc_say(d, fillRect, "fill", "20ff40"));
    ASSERT_TRUE(doc_say(d, fillRect, "stroke", ""));
    ASSERT_TRUE(doc_set(d, fillRect, "wide", 4.0));
    ASSERT_TRUE(doc_set(d, fillRect, "size", 4.0));
    ASSERT_TRUE(doc_set(d, fillRect, "clip", 1.0));
    ASSERT_TRUE(doc_say(d, fillRect, "clip_matte", "alpha"));
    env.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(s.dawnCompose));
    std::vector<uint8_t> mattePic;
    const uint64_t beforeMatteDawn = s.dawnComposeCount, beforeMatteFil = s.filamentRenderCount;
    ASSERT_TRUE(draw(s, &mattePic, true));
    EXPECT_GT(s.dawnComposeCount, beforeMatteDawn);
    EXPECT_EQ(s.filamentRenderCount, beforeMatteFil);
    int greenPx = 0;
    for (size_t i = 0; i < mattePic.size(); i += 4)
      if (mattePic[i + 1] > 180 && mattePic[i] < 80) ++greenPx;
    EXPECT_GT(greenPx, 50) << "expected green pixels inside text track matte";
    const size_t corner = (4u * 240u + 4u) * 4u;
    EXPECT_LT(mattePic[corner + 1], 20);
  }

  // 2. Rotated 2D Shape with WGSL Layer FX uses `flatDawnDraw` with zero Filament renders.
  {
    StageDoc fEnv(160, 160);
    Stage& fs = fEnv.stage;
    Doc& fd = *fEnv.doc;
    ASSERT_NE(fs.dawn, nullptr);
    ASSERT_TRUE(doc_say(fd, 0, "behind", "colour"));
    ASSERT_TRUE(doc_say(fd, 0, "background", "000000"));
    const std::string fxPath =
        find_repo_file(fEnv.cwd.prev, "shelves/effects/color/bleach_bypass.wgsl");
    ASSERT_FALSE(fxPath.empty());
    const int rect = doc_add(fd, "shape", "rect");
    ASSERT_GT(rect, 0);
    ASSERT_TRUE(doc_say(fd, rect, "fill", "ff2020"));
    ASSERT_TRUE(doc_say(fd, rect, "stroke", ""));
    ASSERT_TRUE(doc_set(fd, rect, "wide", 4.0));
    ASSERT_TRUE(doc_set(fd, rect, "size", 4.0));
    ASSERT_TRUE(doc_set(fd, rect, "rotate", 25.0));
    ASSERT_TRUE(doc_say(fd, rect, "fx", fxPath.c_str()));
    fEnv.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(fs.dawnCompose));
    std::vector<uint8_t> fxPic;
    const uint64_t beforeDawn = fs.dawnComposeCount, beforeFil = fs.filamentRenderCount;
    ASSERT_TRUE(draw(fs, &fxPic, true));
    EXPECT_GT(fs.dawnComposeCount, beforeDawn);
    EXPECT_EQ(fs.filamentRenderCount, beforeFil);
    const size_t mid = (80u * 160u + 80u) * 4u;
    EXPECT_GT(fxPic[mid + 0], 80);
    EXPECT_LT(fxPic[mid + 0], 210);
  }

  // 3. 2D `difference` & `overlay` blend modes run on pure Dawn without backdrop reads,
  //    while a 3D `cube` increments `filamentRenderCount`.
  {
    StageDoc bEnv(160, 160);
    Stage& bs = bEnv.stage;
    Doc& bd = *bEnv.doc;
    ASSERT_NE(bs.dawn, nullptr);
    ASSERT_TRUE(doc_say(bd, 0, "behind", "colour"));
    ASSERT_TRUE(doc_say(bd, 0, "background", "000000"));
    const int baseRect = doc_add(bd, "shape", "rect");
    const int topRect = doc_add(bd, "shape", "rect");
    ASSERT_GT(baseRect, 0);
    ASSERT_GT(topRect, 0);
    ASSERT_TRUE(doc_say(bd, baseRect, "fill", "cc3366") && doc_say(bd, baseRect, "stroke", ""));
    ASSERT_TRUE(doc_set(bd, baseRect, "wide", 4.0) && doc_set(bd, baseRect, "size", 4.0));
    ASSERT_TRUE(doc_say(bd, topRect, "fill", "33cc99") && doc_say(bd, topRect, "stroke", ""));
    ASSERT_TRUE(doc_set(bd, topRect, "wide", 4.0) && doc_set(bd, topRect, "size", 4.0));
    ASSERT_TRUE(doc_say(bd, topRect, "blend", "difference"));
    bEnv.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(bs.dawnCompose));
    EXPECT_TRUE(bd.effects.reads.empty());

    const size_t mid = (80u * 160u + 80u) * 4u;
    std::vector<uint8_t> diffPic;
    uint64_t beforeDawn = bs.dawnComposeCount, beforeFil = bs.filamentRenderCount;
    ASSERT_TRUE(draw(bs, &diffPic, true));
    EXPECT_GT(bs.dawnComposeCount, beforeDawn);
    EXPECT_EQ(bs.filamentRenderCount, beforeFil);
    EXPECT_NEAR((int)diffPic[mid + 0], 153, 18);
    EXPECT_NEAR((int)diffPic[mid + 1], 153, 18);
    EXPECT_NEAR((int)diffPic[mid + 2], 51, 18);

    ASSERT_TRUE(doc_say(bd, topRect, "blend", "overlay"));
    bEnv.Sync(0.0);
    ASSERT_TRUE(static_cast<bool>(bs.dawnCompose));
    EXPECT_TRUE(bd.effects.reads.empty());
    std::vector<uint8_t> ovPic;
    beforeDawn = bs.dawnComposeCount, beforeFil = bs.filamentRenderCount;
    ASSERT_TRUE(draw(bs, &ovPic, true));
    EXPECT_GT(bs.dawnComposeCount, beforeDawn);
    EXPECT_EQ(bs.filamentRenderCount, beforeFil);
    EXPECT_NEAR((int)ovPic[mid + 0], 173, 18);
    EXPECT_NEAR((int)ovPic[mid + 1], 82, 18);
    EXPECT_NEAR((int)ovPic[mid + 2], 122, 18);

    const int cube = doc_add(bd, "solid", "cube");
    ASSERT_GT(cube, 0);
    bEnv.Sync(0.0);
    EXPECT_FALSE(static_cast<bool>(bs.dawnCompose));
    std::vector<uint8_t> cubePic;
    beforeFil = bs.filamentRenderCount;
    ASSERT_TRUE(draw(bs, &cubePic, true));
    EXPECT_GT(bs.filamentRenderCount, beforeFil);
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST(StageDesk, SplitTextAnimatedStrokeRebuildsWithoutClipping) {
  EngineCwdGuard cwd;
  const uint64_t errBefore = runtime_error_count();
  StageDoc env(320, 180);
  Doc& d = *env.doc;
  Stage& s = env.stage;
  ASSERT_NE(s.dawn, nullptr);

  const std::string font = find_repo_file(
      env.cwd.prev, "engine/third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
  ASSERT_FALSE(font.empty());
  const int txt = doc_add(d, "text", font.c_str());
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(d, txt, "text", "AB"));
  ASSERT_TRUE(doc_say(d, txt, "split", "letters"));
  ASSERT_TRUE(doc_say(d, txt, "stroke", "ff2244"));
  ASSERT_TRUE(doc_say(d, txt, "stroke_align", "outside"));
  ASSERT_TRUE(doc_key(d, txt, "stroke_width", 0.0, 0.0));
  ASSERT_TRUE(doc_key(d, txt, "stroke_width", 1.0, 40.0));
  env.Sync(0.0);

  auto it0 = d.on_stage.shown.find(txt);
  ASSERT_NE(it0, d.on_stage.shown.end());
  ASSERT_NE(it0->second.drawn, nullptr);
  ASSERT_EQ(it0->second.drawn->letters.size(), 2u);
  const float canvasW0 = it0->second.drawn->canvasWide;
  const float canvasH0 = it0->second.drawn->canvasHigh;

  // Advancing to t=1.0 grows stroke_width beyond built logical bounds; split text
  // must flag outgrown and rebuild within the same doc_evaluate without clipping.
  env.Sync(1.0);
  auto it1 = d.on_stage.shown.find(txt);
  ASSERT_NE(it1, d.on_stage.shown.end());
  ASSERT_NE(it1->second.drawn, nullptr);
  EXPECT_EQ(it1->second.drawn->letters.size(), 2u);
  EXPECT_FALSE(it1->second.drawn->outgrown.load());
  EXPECT_GT(it1->second.drawn->canvasWide, canvasW0 + 10.f);
  EXPECT_GT(it1->second.drawn->canvasHigh, canvasH0 + 10.f);

  // Re-evaluating the same frame (even with path deform like offset) must not loop rebuilds.
  const WGPUTexture targetAfterRebuild = it1->second.drawn->target;
  const float canvasW1 = it1->second.drawn->canvasWide;
  const float canvasH1 = it1->second.drawn->canvasHigh;
  ASSERT_NE(targetAfterRebuild, nullptr);
  env.Sync(1.0);
  EXPECT_EQ(d.on_stage.shown.at(txt).drawn->target, targetAfterRebuild);
  EXPECT_FLOAT_EQ(d.on_stage.shown.at(txt).drawn->canvasWide, canvasW1);
  EXPECT_FLOAT_EQ(d.on_stage.shown.at(txt).drawn->canvasHigh, canvasH1);
  EXPECT_FALSE(d.on_stage.shown.at(txt).drawn->outgrown.load());

  ASSERT_TRUE(doc_set(d, txt, "offset", 12.0));
  env.Sync(1.0);
  const WGPUTexture targetAfterDeform = d.on_stage.shown.at(txt).drawn->target;
  EXPECT_FALSE(d.on_stage.shown.at(txt).drawn->outgrown.load());
  env.Sync(1.0);
  EXPECT_EQ(d.on_stage.shown.at(txt).drawn->target, targetAfterDeform);
  EXPECT_FALSE(d.on_stage.shown.at(txt).drawn->outgrown.load());

  std::vector<uint8_t> pic;
  ASSERT_TRUE(draw(s, &pic, true));
  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

}  // namespace
}  // namespace motolii
