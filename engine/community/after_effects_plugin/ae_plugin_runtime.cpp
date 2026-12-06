// FxPlugin and FxRuntimeProvider adapter for native After Effects plugins.
#include <filesystem>
#include <memory>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "community/after_effects_plugin/ae_plugin.h"
#include "community/after_effects_plugin/ae_plugin_fx.h"
#include "stage/effects/fx_runtime.h"

namespace motolii {
namespace {

class AeFxPlugin final : public FxPlugin {
 public:
  AeFxPlugin(std::string entry, std::string id,
             std::shared_ptr<AePluginRun> run)
      : key_(std::move(entry)), id_(std::move(id)), run_(std::move(run)) {}
  std::string key() const override { return key_; }
  std::string instanceId() const override { return id_; }
  FxCaps caps() const override { return {}; }
  void process(const FxProcessContext& ctx) override {
    if (!run_) return;
    ae_plugin_draw_step(ctx.stage, *run_, ctx.inputColor, ctx.outputTarget,
                        ctx.numbers, ctx.textures, ctx.width, ctx.height);
  }

 private:
  std::string key_, id_;
  std::shared_ptr<AePluginRun> run_;
};

class AePluginFxRuntimeProvider final : public FxRuntimeProvider {
 public:
  FxKind kind() const override { return FxKind::AePlugin; }
  int priority() const override { return 80; }
  bool matches(const std::string& path) const override {
    return ae_plugin_is(path);
  }
  std::string diskPath(const std::string& path) const override { return path; }
  bool exists(const std::string& path) const override {
    if (path.empty()) return false;
    std::error_code ec;
    // macOS .plugin bundles are directories rather than regular files.
    return std::filesystem::exists(path, ec);
  }
  std::string title(const std::string& path) const override {
    return ae_plugin_title(path);
  }
  bool parameters(const std::string& path,
                  std::vector<ScriptParameter>& out) const override {
    out = ae_plugin_parameters(path);
    return true;
  }
  std::shared_ptr<FxPlugin> createPlugin(
      Stage& s, const std::string& entry, const std::string& id,
      const std::string& /*path*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*prevRack*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*currentRack*/)
      const override {
    return std::make_shared<AeFxPlugin>(entry, id, ae_plugin_open(s, entry));
  }
};

}  // namespace

void register_ae_plugin_fx_runtime() {
  static const AePluginFxRuntimeProvider kProvider;
  register_fx_runtime(&kProvider);
}

}  // namespace motolii
