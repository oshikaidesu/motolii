// FxPlugin and FxRuntimeProvider adapter for .vision and .onnx recognition fx.
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "community/vision/vision_fx.h"
#include "stage/effects/fx_runtime.h"

namespace motolii {
namespace {

class VisionPlugin final : public FxPlugin {
 public:
  VisionPlugin(std::string entry, std::string id,
               std::shared_ptr<VisionFxRun> run)
      : key_(std::move(entry)), id_(std::move(id)), run_(std::move(run)) {}
  std::string key() const override { return key_; }
  std::string instanceId() const override { return id_; }
  FxCaps caps() const override { return {}; }
  void process(const FxProcessContext& ctx) override {
    if (!run_) return;
    vision_fx_draw_step(ctx.stage, *run_, ctx.inputColor, ctx.outputTarget,
                        ctx.numbers, ctx.width, ctx.height, ctx.inputShared,
                        ctx.outputShared);
  }

 private:
  std::string key_, id_;
  std::shared_ptr<VisionFxRun> run_;
};

class VisionFxRuntimeProvider final : public FxRuntimeProvider {
 public:
  FxKind kind() const override { return FxKind::Vision; }
  int priority() const override { return 90; }
  bool matches(const std::string& path) const override {
    return vision_fx_is(path);
  }
  std::string title(const std::string& path) const override {
    return vision_fx_title(path);
  }
  bool parameters(const std::string& path,
                  std::vector<ScriptParameter>& out) const override {
    out = vision_fx_parameters(path);
    return true;
  }
  std::shared_ptr<FxPlugin> createPlugin(
      Stage& s, const std::string& entry, const std::string& id,
      const std::string& /*path*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*prevRack*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*currentRack*/)
      const override {
    return std::make_shared<VisionPlugin>(entry, id, vision_fx_open(s, entry));
  }
};

}  // namespace

void register_vision_fx_runtime() {
  static const VisionFxRuntimeProvider kProvider;
  register_fx_runtime(&kProvider);
}

}  // namespace motolii
