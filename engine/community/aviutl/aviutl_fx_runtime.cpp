// FxPlugin and FxRuntimeProvider adapter for AviUtl/AviUtl2 Lua scripts.
#include <algorithm>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_run.h"
#include "community/quickjs/script.h"
#include "stage/effects/fx_runtime.h"
#include "stage/effects/screen_fx.h"

namespace motolii {
namespace {

class AviutlPlugin final : public FxPlugin {
 public:
  AviutlPlugin(std::string path, std::string id, std::shared_ptr<AviutlRun> run)
      : path_(std::move(path)), id_(std::move(id)), run_(std::move(run)) {}
  std::string key() const override { return path_; }
  std::string instanceId() const override { return id_; }
  const std::shared_ptr<AviutlRun>& run() const { return run_; }
  FxCaps caps() const override {
    FxCaps c;
    if (run_) {
      c.readsBehind = run_->behind;
      c.readsBackdropDirect = run_->behind;
      c.wide = run_->wide;
    }
    return c;
  }
  void process(const FxProcessContext& ctx) override {
    if (!run_) return;
    if (!ctx.isStage) {
      std::copy(ctx.stack.box, ctx.stack.box + 4, run_->box);
      std::copy(ctx.stack.thingSeen, ctx.stack.thingSeen + 4, run_->seen);
      std::copy(ctx.stack.layerRectPx, ctx.stack.layerRectPx + 4,
                run_->layerRect);
      run_->hasLayerRect = ctx.stack.hasLayerRectPx;
      run_->pieces = ctx.stack.splitPieces;
      run_->layerText = ctx.stack.layerText;
    } else {
      run_->hasLayerRect = false;
      run_->pieces.clear();
      run_->layerText.clear();
    }
    run_->ground = ctx.stack.ground;
    run_->sounds = &ctx.stack.sounds;
    const std::function<std::string(const std::string&, const std::string&,
                                    const std::string&)>
        scopedWords =
            ctx.stack.words && !id_.empty()
                ? std::function<std::string(const std::string&,
                                            const std::string&,
                                            const std::string&)>(
                      [&](const std::string& f, const std::string& n,
                          const std::string& def) {
                        return ctx.stack.words(
                            f == path_ ? (id_ + ":" + f) : f, n, def);
                      })
                : std::function<std::string(const std::string&,
                                            const std::string&,
                                            const std::string&)>();
    run_->words = scopedWords ? &scopedWords
                              : (ctx.stack.words ? &ctx.stack.words : nullptr);
    const ScreenNumbers scoped =
        id_.empty()
            ? ctx.numbers
            : ScreenNumbers([&](const std::string& f, const std::string& n,
                                double u) {
                return ctx.numbers(f == path_ ? (id_ + ":" + f) : f, n, u);
              });
    aviutl_draw_step(ctx.stage, *run_, ctx.inputColor, ctx.outputTarget,
                     scoped, ctx.width, ctx.height);
    run_->words = nullptr;
  }

 private:
  std::string path_, id_;
  std::shared_ptr<AviutlRun> run_;
};

std::string aviutl_chain_name(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  const size_t hash = path.rfind('#');
  return hash != std::string::npos
             ? aviutl_unword(path.substr(hash + 1))
             : std::filesystem::path(path).stem().generic_string();
}

class AviutlFxRuntimeProvider final : public FxRuntimeProvider {
 public:
  FxKind kind() const override { return FxKind::AviUtl; }
  int priority() const override { return 70; }
  bool matches(const std::string& path) const override {
    return aviutl_is(path);
  }
  std::string diskPath(const std::string& path) const override {
    return aviutl_path(path);
  }
  std::string reuseKey(const std::string& /*entry*/,
                       const std::string& path) const override {
    return path;
  }
  std::shared_ptr<FxPlugin> createPlugin(
      Stage& s, const std::string& /*entry*/, const std::string& id,
      const std::string& path,
      const std::vector<std::shared_ptr<FxPlugin>>& prevRack,
      const std::vector<std::shared_ptr<FxPlugin>>& currentRack)
      const override {
    // All AviUtl2 scripts on one layer share a Lua state so globals persist
    // across adjacent steps in the stack.
    std::shared_ptr<lua_State> sharedLua;
    for (const auto& p : currentRack) {
      if (const auto* av = dynamic_cast<const AviutlPlugin*>(p.get());
          av && av->run()) {
        sharedLua = av->run()->ownedLua;
        break;
      }
    }
    if (!sharedLua) {
      for (const auto& p : prevRack) {
        if (const auto* av = dynamic_cast<const AviutlPlugin*>(p.get());
            av && av->run()) {
          sharedLua = av->run()->ownedLua;
          break;
        }
      }
    }
    return std::make_shared<AviutlPlugin>(path, id,
                                          aviutl_open(s, path, sharedLua));
  }
  void finalizeRack(
      const std::vector<std::string>& entries,
      const std::vector<std::shared_ptr<FxPlugin>>& rack) const override {
    std::vector<std::shared_ptr<AviutlRun>> runs;
    for (const auto& p : rack) {
      if (const auto* av = dynamic_cast<const AviutlPlugin*>(p.get());
          av && av->run()) {
        runs.push_back(av->run());
      }
    }
    if (runs.empty()) return;
    std::vector<std::string> names;
    for (const std::string& entry : entries)
      if (entry != "none") names.push_back(aviutl_chain_name(entry));
    for (const auto& r : runs) {
      r->chain = names;
      r->at = (int)(std::find(names.begin(), names.end(),
                              aviutl_chain_name(r->file)) -
                    names.begin());
    }
  }
};

}  // namespace

void register_aviutl_fx_runtime() {
  static const AviutlFxRuntimeProvider kProvider;
  register_fx_runtime(&kProvider);
}

}  // namespace motolii
