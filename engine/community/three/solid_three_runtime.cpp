// FxRuntimeProvider adapter for Three.js 3D solid generator scripts.
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "community/three/solid_three.h"
#include "stage/effects/fx_runtime.h"

namespace motolii {
namespace {

class SolidThreeFxRuntimeProvider final : public FxRuntimeProvider {
 public:
  FxKind kind() const override { return FxKind::Solid; }
  bool isExternalStep() const override { return false; }
  // Checked after TypeGpu and ISF so `.tgpu.js` never triggers disk probes.
  int priority() const override { return 40; }
  bool matches(const std::string& path) const override {
    return solid_is(path);
  }
  bool buildSolid(
      const std::string& file, const std::map<std::string, double>& numbers,
      const std::map<std::string, std::string>& words, double wide, double high,
      const std::vector<uint8_t>& cover, int coverW, int coverH, SolidMesh& out,
      std::string& why,
      const std::vector<std::vector<float>>* contours) const override {
    return solid_three(file, numbers, words, wide, high, cover, coverW, coverH,
                       out, why, contours);
  }
};

}  // namespace

void register_solid_three_fx_runtime() {
  static const SolidThreeFxRuntimeProvider kProvider;
  register_fx_runtime(&kProvider);
}

}  // namespace motolii
