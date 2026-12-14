// FxPlugin and FxRuntimeProvider adapter for AviUtl/AviUtl2 Lua scripts.
#include <algorithm>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_run.h"
#include "community/quickjs/script.h"
#include "shelf/shelf_folders.h"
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
    WGPUTexture fromW =
        ctx.inputShared ? ctx.inputShared->begin_dawn(true) : ctx.inputWgpu;
    WGPUTexture toW =
        ctx.outputShared ? ctx.outputShared->begin_dawn(false) : ctx.outputWgpu;
    aviutl_draw_step(ctx.stage, *run_, fromW, toW,
                     scoped, ctx.width, ctx.height);
    if (ctx.outputShared && toW) {
      ctx.outputShared->set_origin(SharedImageOrigin::TopLeft);
      ctx.outputShared->set_cleared(true);
    }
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
  bool parameters(const std::string& path,
                  std::vector<ScriptParameter>& out) const override {
    out = aviutl_parameters(path);
    return true;
  }
  std::string discoverShelfEntries() const override {
    static std::mutex lock;
    std::lock_guard<std::mutex> hold(lock);
    static std::string all;
    static int seen = -1;
    static std::map<std::string,
                    std::pair<std::filesystem::file_time_type, std::string>>
        read;
    if (!doc_folder_moved(seen)) return all;
    all.clear();
    std::error_code wrong;
    for (const auto& dir : doc_folders("aviutl_scripts")) {
      std::vector<std::filesystem::path> files;
      for (auto e = std::filesystem::recursive_directory_iterator(dir, wrong);
           !wrong && e != std::filesystem::recursive_directory_iterator();
           e.increment(wrong))
        if (e->is_regular_file(wrong) && aviutl_is(e->path().generic_string()))
          files.push_back(e->path());
      wrong.clear();
      std::sort(files.begin(), files.end());
      for (const auto& f : files) {
        const auto stamp = std::filesystem::last_write_time(f, wrong);
        auto& [when, lines] = read[f.generic_string()];
        if (lines.empty() || when != stamp) {
          when = stamp, lines.clear();
          std::istringstream in(aviutl_read_file(f.generic_string()));
          const bool many = f.filename().generic_string()[0] == '@';
          std::string name = many ? "" : f.stem().generic_string(), label;
          bool sound = false, clock = false;
          const std::string ext = f.extension().generic_string();
          const auto put = [&] {
            std::string tags;
            for (const auto& [on, word] :
                 {std::pair{ext == ".scn2" || ext == ".scn", "transition"},
                  {ext == ".obj2" || ext == ".obj", "generator"},
                  {sound, "sound"},
                  {clock, "time"}})
              if (on) tags += (tags.empty() ? "" : " ") + std::string(word);
            if (!name.empty()) {
              const std::string ref =
                  f.generic_string() + (many ? "#" + aviutl_word(name) : "");
              lines +=
                  name + "\t" + ref + "\t" + label +
                  fx_shelf_tile_fields(
                      ref, many ? std::filesystem::path()
                                : std::filesystem::path(f).replace_extension(
                                      ".png")) +
                  "\t\t" + tags + "\n";
            }
            sound = clock = false;
          };
          for (std::string line; std::getline(in, line);) {
            if (line.rfind("\xEF\xBB\xBF", 0) == 0) line.erase(0, 3);
            line.erase(line.find_last_not_of(" \t\r") + 1);
            if (many && line.rfind("@", 0) == 0) {
              put(), name = line.substr(1), label.clear();
              continue;
            }
            if (label.empty() && line.rfind("--label:", 0) == 0)
              label = line.substr(8);
            sound = sound || line.find("obj.getaudio") != std::string::npos;
            clock = clock || line.find("obj.time") != std::string::npos ||
                    line.find("obj.frame") != std::string::npos;
          }
          put();
        }
        all += lines;
      }
    }
    if (!all.empty()) all.pop_back();
    return all;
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
