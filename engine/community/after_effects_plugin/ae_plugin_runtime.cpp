// FxPlugin and FxRuntimeProvider adapter for native After Effects plugins.
#include <algorithm>
#include <filesystem>
#include <memory>
#include <mutex>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "community/after_effects_plugin/ae_plugin.h"
#include "community/after_effects_plugin/ae_plugin_fx.h"
#include "shelf/shelf_folders.h"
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
    WGPUTexture fromW =
        ctx.inputShared ? ctx.inputShared->begin_dawn(true) : ctx.inputWgpu;
    WGPUTexture toW =
        ctx.outputShared ? ctx.outputShared->begin_dawn(false) : ctx.outputWgpu;
    ae_plugin_draw_step(ctx.stage, *run_, fromW, toW,
                        ctx.numbers, ctx.textures, ctx.width, ctx.height);
    if (ctx.outputShared && toW) {
      ctx.outputShared->set_origin(SharedImageOrigin::TopLeft);
      ctx.outputShared->set_cleared(true);
    }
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
  std::string discoverShelfEntries() const override {
    static std::mutex lock;
    std::lock_guard<std::mutex> hold(lock);
    static std::string all;
    static int seen = -1;
    if (!doc_folder_moved(seen)) return all;
    all.clear();
    std::error_code wrong;
    for (const auto& dir : doc_folders("ae_plugins")) {
      std::vector<std::filesystem::path> files;
      for (auto e = std::filesystem::recursive_directory_iterator(
               dir,
               std::filesystem::directory_options::follow_directory_symlink,
               wrong);
           !wrong && e != std::filesystem::recursive_directory_iterator();
           e.increment(wrong)) {
        const std::string p = e->path().generic_string();
        if (ae_plugin_is(p)) {
          files.push_back(e->path());
          // On macOS a .plugin is a bundle directory; do not descend into it.
          if (e->is_directory(wrong)) e.disable_recursion_pending();
        }
      }
      wrong.clear();
      std::sort(files.begin(), files.end());
      for (const auto& f : files) {
        const std::string p = f.generic_string();
        const AePluginInfo info = ae_plugin_probe(p);
        if (!info.ok) continue;
        std::string about = info.about;
        std::replace(about.begin(), about.end(), '\t', ' ');
        all += (all.empty() ? "" : "\n") + ae_plugin_title(p) + "\t" + p +
               "\tAfter Effects" +
               fx_shelf_tile_fields(
                   p, std::filesystem::path(f).replace_extension(".png")) +
               "\t" + about + "\t" + info.tags;
      }
    }
    return all;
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
