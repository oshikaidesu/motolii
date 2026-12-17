#ifndef MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_H_
#define MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_H_
// Per-layer offscreen effect chains, 3D solids, and GPU vertex-deformer steps.
#include <math/mat4.h>
#include <math/vec2.h>
#include <utils/Entity.h>

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "stage/effects/fx_runtime.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace filament {
class Camera;
class ColorGrading;
class Engine;
class MaterialInstance;
class Scene;
class Texture;
class View;
}  // namespace filament

namespace motolii {

void thing_effects(Stage& s, ScreenStack& st, const std::string& files);
void stage_effects(Stage& s, ScreenStack& st, const std::string& files,
                   ScreenNumbers numbers, ScreenTextures textures = nullptr);
// needShot=false skips allocating st.shot for flat 2D bypass.
void thing_fx_textures(Stage& s, ScreenStack& st, filament::View* v,
                       bool needShot = true);
inline filament::Texture* thing_fx_seen(const ScreenStack& st) {
  return st.rack.empty() ? st.shot : st.between[0];
}
inline WGPUTexture thing_fx_seen_wgpu(const ScreenStack& st) {
  return st.rack.empty() ? (st.shotSlot ? st.shotSlot->wgpu() : nullptr)
                         : (st.outSlot ? st.outSlot->wgpu() : nullptr);
}
struct ThingFx;
void thing_effects_draw(Stage& s, ScreenStack& st, filament::View* v,
                        const ScreenNumbers& numbers,
                        const ScreenTextures& textures = nullptr,
                        ThingFx* owner = nullptr);

struct PointsStep {
  std::string file;
  std::vector<float> knobs;
  std::map<std::string, float> namedKnobs;
  float audio[4] = {0.f, 0.f, 0.f, 0.f};  // bass, low_mid, high_mid, treble
  float beat = 0.f;
  float grid[2] = {0.f, 0.f};  // Plane.js vertex grid (cols, rows), 0 if non-grid
};

struct ThingFx {
  ScreenStack st;
  filament::View* view = nullptr;
  Mesh* sheet = nullptr;
  filament::MaterialInstance* look = nullptr;
  std::string lay;
  filament::Scene* in = nullptr;
  utils::Entity eye;
  filament::Camera* camera = nullptr;
  double box[4] = {0, 0, 0, 0};
  double sides[4] = {0, 0, 0, 0};
  double ortho[4] = {0, 0, 0, 0};
  double aimScale = 1.0;
  // True: filmed square to layer face; false: screen-aligned.
  bool world = false;
  // Reads Canvas2D::target directly in WGSL, skipping 3D render + toSrgb.
  bool flatBypass = false;
  WGPUTexture flatWgpu = nullptr;
  std::function<bool(WGPUTexture target, uint32_t w, uint32_t h)> flatDawnDraw;
  float flatRect[4] = {0.f, 0.f, 1.f, 1.f};
  float flatWash[4] = {0.f, 0.f, 0.f, 0.f};
  // {cx, cy, w, h} in layer points, plus points per world unit.
  double own[5] = {0, 0, 0, 0, 0};
  double cachedLayerRect[4] = {0, 0, 0, 0};
  bool hasCachedLayerRect = false;
  double cachedLayerTime = 0.0, cachedClipTime = 0.0, cachedClipLength = 0.0;
  bool culled = false;
  bool cacheEligible = false;
  bool cacheNeedsGeneratorHead = false;
  bool cacheValid = false;
  uint64_t cacheBaseKey = 0;
  uint64_t cacheLastKey = 0;
  uint32_t cacheW = 0, cacheH = 0;
  filament::math::mat4 square;
  filament::math::mat4f worldSheet{};
  filament::math::mat4f clipPlace{};
  std::vector<int> stepOwners;
  std::unordered_map<std::string, int> fxOwnerByFile;
  // Solid stays in the world and shows the effect image on its faces.
  bool shell = false;
  std::vector<filament::MaterialInstance*> looks;
  std::string solidFile, solidSaid, solidAs;
  std::map<std::string, double> parameters;
  std::map<std::string, std::string> words;
  filament::math::float2 size{1.f};
  Mesh* solid = nullptr;
  filament::MaterialInstance* solidLook = nullptr;
  bool solidRepeat = false;
  std::vector<PointsStep> pointsSteps;
  struct PointsFx* points = nullptr;
  Mesh* workerMesh = nullptr;
  filament::math::mat4 workerMeshModel{};
  std::vector<std::vector<float>> contours;
  uint64_t contoursKey = 0;
  std::string gradedKey;
  filament::ColorGrading* grading = nullptr;
  bool ownGrading = false;
  // Mutex syncs Filament driver-thread readPixels callback with main thread.
  struct Cover {
    std::mutex mtx;
    std::vector<uint8_t> a;
    int w = 0, h = 0, times = 0;
  };
  std::shared_ptr<Cover> cover = std::make_shared<Cover>();
  WGPUTexture coverWgpu = nullptr;
  uint32_t coverW = 0, coverH = 0;
  uint64_t coverLastKey = 0;
  bool coverReady = false;
};

void thing_fx_into(Stage& s, ThingFx& e, filament::Scene* into);
ThingFx& thing_fx_built(Stage& s, ThingFx& e, const std::string& lay = "",
                        bool world = false, bool shell = false);
void thing_fx_off(Stage& s, ThingFx& e);
double thing_fx_ppp(const Stage& s);
void thing_fx_work(const Stage& s, double* work);
void thing_fx_aim(Stage& s, ThingFx& e, const double* said,
                  double compHigh = 0.0);
void thing_fx_face(Stage& s, ThingFx& e, const filament::math::mat4& place,
                   filament::math::float2 half, double room = 0.0,
                   double dense = 0.0, const double* sides = nullptr);
// Films square to layer face with a fixed 128pt bake margin invariant to camera distance.
void thing_fx_stand(Stage& s, ThingFx& e, const filament::math::mat4& place,
                    filament::math::float2 half, double seen,
                    double compHigh = 0.0);
// When inFrame=true only reshapes existing solids; new materials need next frame's FEngine::prepare.
void thing_fx_solid(Stage& s, ThingFx& e, bool inFrame);

bool points_is(const std::string& file);
// Runs @compute @workgroup_size(64) vertex deformers in group 0:
// bindings 0=uniform(time,params), 2=posIn, 4=uv, 6=posOut, 8=nrmIn, 10=nrmOut, 12=tanIn.
void mesh_points_deform(Stage& s, Mesh* m,
                        const std::vector<PointsStep>& steps,
                        struct PointsFx*& state);
void mesh_points_restore(Stage& s, Mesh* m, struct PointsFx*& state);
void points_fx_free(struct PointsFx*& state);
void points_programs_drop(filament::Engine* engine);
void thing_fx_points(Stage& s, ThingFx& e);
// Async Renderer::readPixels alpha readback (at most cells on longer side).
void thing_fx_cover(Stage& s, ThingFx& e, int cells);

}  // namespace motolii

#endif  // MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_H_
