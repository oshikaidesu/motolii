// FxPlugin and FxRuntimeProvider adapter for external expression workers.
#include <math/mat4.h>
#include <math/vec3.h>

#include <cstdint>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "community/worker/worker_fx.h"
#include "stage/effects/fx_runtime.h"
#include "stage/effects/screen_fx.h"

namespace motolii {
namespace {

using filament::math::float3;
namespace math = filament::math;

class WorkerPlugin final : public FxPlugin {
 public:
  WorkerPlugin(std::string entry, std::string id,
               std::shared_ptr<WorkerFxRun> run)
      : key_(std::move(entry)), id_(std::move(id)), run_(std::move(run)) {}
  std::string key() const override { return key_; }
  std::string instanceId() const override { return id_; }
  FxCaps caps() const override {
    FxCaps c;
    if (run_) {
      const bool outDepth = run_->desc.outputs_depth;
      c.readsBehind = outDepth;
      c.readsBackdropDirect = outDepth;
      c.wide = outDepth;
      c.needsDepth = run_->desc.needs_depth;
      c.needsMesh = run_->desc.needs_mesh;
      c.needsScene = run_->desc.needs_scene;
      c.opaqueGenerator = !run_->desc.needs_input;
      c.needsFeedback = run_->desc.needs_feedback;
      c.feedbackWindow = run_->desc.feedback_window;
      c.cacheable = !outDepth && !run_->desc.needs_input &&
                    !run_->desc.needs_audio && !run_->desc.needs_feedback &&
                    !run_->desc.needs_scene;
    }
    return c;
  }
  bool hasCachedFrame(const Stage& s, int frame) const override {
    return run_ ? worker_fx_has_cached_frame(s, *run_, frame) : false;
  }
  int lastFeedbackFrame(const Stage& s) const override {
    return run_ ? worker_fx_last_feedback_frame(s, *run_) : -1;
  }
  void mixCacheKey(Stage& s, const ScreenNumbers& numbers,
                   uint64_t& hash) const override {
    if (!run_) return;
    fnv1a64_mix(hash, &s.now, sizeof(s.now));
    if (s.camera) {
      const math::mat4 camModel = stage_cam_model(s.camera);
      const math::mat4 camProj =
          s.desk.active ? s.desk.was : stage_cam_proj(s.camera);
      fnv1a64_mix(hash, &camModel, sizeof(camModel));
      fnv1a64_mix(hash, &camProj, sizeof(camProj));
    }
    fnv1a64_mix(hash, &run_->stamp, sizeof(run_->stamp));
    fnv1a64_mix(hash, &run_->reload_gen, sizeof(run_->reload_gen));
    const std::string wkey = run_->numbers_key();
    for (const auto& p : run_->desc.params) {
      const double v = numbers ? numbers(wkey, p.name, p.usual) : p.usual;
      fnv1a64_mix(hash, &v, sizeof(v));
    }
  }
  void process(const FxProcessContext& ctx) override {
    if (!run_) return;
    WorkerMeshInput meshIn;
    const WorkerMeshInput* meshPtr = nullptr;
    if (run_->desc.needs_mesh && ctx.mesh && !ctx.mesh->pos.empty()) {
      const Mesh& m = *ctx.mesh;
      meshIn.pos = &m.pos;
      meshIn.nrm = &m.nrm;
      meshIn.uv = &m.uv;
      meshIn.idx = &m.idx;
      for (int c = 0; c < 4; ++c)
        for (int r = 0; r < 4; ++r)
          meshIn.model[c * 4 + r] = (float)ctx.meshModel[c][r];
      uint64_t mh = kFnv1aOffset;
      const size_t np = m.pos.size(), ni = m.idx.size();
      fnv1a64_mix(mh, &np, sizeof(np));
      fnv1a64_mix(mh, &ni, sizeof(ni));
      fnv1a64_mix(mh, &m.pos.front(), sizeof(float3));
      fnv1a64_mix(mh, &m.pos[np / 2], sizeof(float3));
      fnv1a64_mix(mh, &m.pos.back(), sizeof(float3));
      if (ni > 0) fnv1a64_mix(mh, &m.idx.back(), sizeof(uint32_t));
      meshIn.version = mh ? mh : 1ull;
      meshPtr = &meshIn;
    }
    WorkerAudioInput audioIn;
    const WorkerAudioInput* audioPtr = nullptr;
    if (run_->desc.needs_audio && ctx.stack.sounds) {
      const std::vector<float> bands = ctx.stack.sounds(run_->file, "", true, 4);
      float sum = 0.f;
      for (int b = 0; b < 4; ++b) {
        audioIn.fft[b] = (size_t)b < bands.size() ? bands[(size_t)b] : 0.f;
        sum += audioIn.fft[b];
      }
      audioIn.level = sum * 0.25f;
      audioIn.valid = true;
      audioPtr = &audioIn;
    }
    worker_fx_draw_step(ctx.stage, *run_, ctx.inputWgpu, ctx.outputWgpu,
                        ctx.numbers, ctx.width, ctx.height,
                        run_->desc.needs_depth ? ctx.depthWgpu : nullptr,
                        meshPtr, audioPtr, ctx.inputShared, ctx.outputShared);
  }

 private:
  std::string key_, id_;
  std::shared_ptr<WorkerFxRun> run_;
};

class WorkerFxRuntimeProvider final : public FxRuntimeProvider {
 public:
  FxKind kind() const override { return FxKind::Worker; }
  int priority() const override { return 100; }
  bool matches(const std::string& path) const override {
    return worker_fx_is(path);
  }
  std::string title(const std::string& path) const override {
    return worker_fx_title(path);
  }
  bool parameters(const std::string& path,
                  std::vector<ScriptParameter>& out) const override {
    out = worker_fx_parameters(path);
    return true;
  }
  std::shared_ptr<FxPlugin> createPlugin(
      Stage& s, const std::string& entry, const std::string& id,
      const std::string& /*path*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*prevRack*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*currentRack*/)
      const override {
    return std::make_shared<WorkerPlugin>(entry, id, worker_fx_open(s, entry));
  }
};

}  // namespace

void register_worker_fx_runtime() {
  static const WorkerFxRuntimeProvider kProvider;
  register_fx_runtime(&kProvider);
}

}  // namespace motolii
