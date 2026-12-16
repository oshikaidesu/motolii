// Registers all built-in community effect runtimes with FxRuntimeProvider.
// Linked directly (not via a dead-stripped archive member) into libmotolii and
// document tests so both app startup and cold unit tests see every runtime.

#include <mutex>

#include "community/after_effects_plugin/ae_plugin.h"
#include "community/aviutl/aviutl.h"
#include "community/script_runner/script_parameters.h"
#include "community/three/solid_three.h"
#include "community/vision/vision_fx.h"
#include "community/worker/worker_fx.h"
#include "stage/effects/fx_runtime.h"

namespace motolii {

void register_builtin_fx_runtimes();

void register_builtin_fx_runtimes() {
  static std::once_flag static_once;
  std::call_once(static_once, [] {
    register_worker_fx_runtime();
    register_ae_plugin_fx_runtime();
    register_solid_three_fx_runtime();
  });
  register_vision_fx_runtime();
  register_aviutl_fx_runtime();
}

namespace {

struct BuiltinFxRuntimesAutoInit {
  BuiltinFxRuntimesAutoInit() {
    set_fx_runtime_lazy_init(&register_builtin_fx_runtimes);
    set_script_external_params_fn(
        [](const std::string& file, std::vector<ScriptParameter>& out) {
          const FxRuntimeProvider* rt = find_fx_runtime(file);
          return rt && rt->parameters(file, out);
        });
  }
} g_builtin_fx_runtimes_auto_init;

}  // namespace

}  // namespace motolii
