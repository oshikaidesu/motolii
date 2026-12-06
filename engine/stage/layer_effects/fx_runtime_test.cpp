// Verifies FxRuntimeProvider registration, priority ordering, and fx_kind
// delegation inside motolii_stage_layer_effects with zero community libraries.

#include <gtest/gtest.h>

#include <string>
#include <vector>

#include "stage/effects/fx_runtime.h"
#include "stage/layer_effects/fx_kind.h"

namespace motolii {
namespace {

class StubProvider final : public FxRuntimeProvider {
 public:
  StubProvider(FxKind k, int prio, std::string suffix, std::string titleText,
               std::string diskOverride = "", bool externalStep = true,
               std::string troubleText = "", std::string shelfText = "")
      : kind_(k),
        priority_(prio),
        suffix_(std::move(suffix)),
        title_(std::move(titleText)),
        diskOverride_(std::move(diskOverride)),
        externalStep_(externalStep),
        trouble_(std::move(troubleText)),
        shelf_(std::move(shelfText)) {}

  FxKind kind() const override { return kind_; }
  bool isExternalStep() const override { return externalStep_; }
  int priority() const override { return priority_; }
  bool matches(const std::string& path) const override {
    return path.size() >= suffix_.size() &&
           path.compare(path.size() - suffix_.size(), suffix_.size(),
                        suffix_) == 0;
  }
  std::string diskPath(const std::string& path) const override {
    return diskOverride_.empty() ? FxRuntimeProvider::diskPath(path)
                                 : diskOverride_;
  }
  std::string title(const std::string& /*path*/) const override {
    return title_;
  }
  bool parameters(const std::string& /*path*/,
                  std::vector<ScriptParameter>& out) const override {
    ScriptParameter p;
    p.name = "amount";
    p.label = "Amount";
    p.usual = 0.5;
    out = {p};
    return true;
  }
  std::string troubleMessage(const std::string& path) const override {
    return trouble_.empty() ? "" : (trouble_ + ":" + path);
  }
  std::string discoverShelfEntries() const override { return shelf_; }

 private:
  FxKind kind_;
  int priority_;
  std::string suffix_;
  std::string title_;
  std::string diskOverride_;
  bool externalStep_;
  std::string trouble_;
  std::string shelf_;
};

struct ScopedProvider {
  const FxRuntimeProvider* provider;
  explicit ScopedProvider(const FxRuntimeProvider* p) : provider(p) {
    register_fx_runtime(provider);
  }
  ~ScopedProvider() { unregister_fx_runtime(provider); }
};

TEST(FxRuntime, RoutesClassificationAndMetadataWithoutCommunityLibraries) {
  StubProvider worker(FxKind::Worker, 100, ".py", "Py Worker", "", true,
                      "worker_err", "Py\t/fx/a.py\tWorker");
  StubProvider ae(FxKind::AePlugin, 80, ".plugin", "AE Glow", "/custom/glow",
                  true, "", "Glow\t/fx/Glow.plugin\tAfter Effects");
  StubProvider solid(FxKind::Solid, 40, ".solid.js", "", "", false);

  ScopedProvider regW(&worker);
  ScopedProvider regAe(&ae);
  ScopedProvider regS(&solid);

  EXPECT_EQ(fx_kind("a1b2c3:filter.py"), FxKind::Worker);
  EXPECT_EQ(fx_kind("Glow.plugin"), FxKind::AePlugin);
  EXPECT_EQ(fx_kind("box.solid.js"), FxKind::Solid);
  // Built-in TypeGPU/ISF sit at priority 50, ahead of Solid (40).
  EXPECT_EQ(fx_kind("shader.tgpu.js"), FxKind::TypeGpu);
  EXPECT_EQ(fx_kind("blur.wgsl"), FxKind::Wgsl);

  EXPECT_TRUE(fx_is_external_step(FxKind::Worker));
  EXPECT_TRUE(fx_is_external_step(FxKind::AePlugin));
  EXPECT_FALSE(fx_is_external_step(FxKind::Solid));
  EXPECT_FALSE(fx_is_external_step(FxKind::Wgsl));
  EXPECT_FALSE(fx_is_external_step(FxKind::Isf));
  EXPECT_FALSE(fx_is_external_step(FxKind::Script));
  EXPECT_TRUE(fx_is_screen_entry(FxKind::Worker));
  EXPECT_TRUE(fx_is_screen_entry(FxKind::Solid));

  EXPECT_EQ(fx_runtime_title("a1b2c3:filter.py"), "Py Worker");
  EXPECT_EQ(fx_runtime_title("Glow.plugin"), "AE Glow");
  EXPECT_EQ(fx_disk_path("a1b2c3:Glow.plugin"), "/custom/glow");

  EXPECT_EQ(fx_trouble_message("a1b2c3:filter.py"), "worker_err:filter.py");
  EXPECT_EQ(fx_trouble_message("Glow.plugin"), "");

  EXPECT_EQ(fx_discover_shelf_entries(),
            "Py\t/fx/a.py\tWorker\nGlow\t/fx/Glow.plugin\tAfter Effects");

  std::vector<ScriptParameter> params;
  EXPECT_TRUE(fx_runtime_parameters("filter.py", params));
  ASSERT_EQ(params.size(), 1u);
  EXPECT_EQ(params[0].name, "amount");
}

TEST(FxRuntime, RegistrationIsIdempotentAndRespectsPriorityOrder) {
  StubProvider high(FxKind::Worker, 100, ".dual", "High");
  StubProvider low(FxKind::Vision, 90, ".dual", "Low");

  ScopedProvider regLow(&low);
  ScopedProvider regHigh(&high);
  // Re-registering the same pointer must not duplicate entries.
  register_fx_runtime(&high);

  EXPECT_EQ(find_fx_runtime("test.dual"), &high);
  EXPECT_EQ(fx_kind("test.dual"), FxKind::Worker);
  EXPECT_EQ(find_fx_runtime(FxKind::Vision), &low);
}

}  // namespace
}  // namespace motolii
