// Dynamic module entry point for mod_aviutl.
#include <cstddef>
#include <cstdint>

#include "base/dynamic_module.h"
#include "community/aviutl/aviutl.h"

namespace motolii {

struct MotoliiAviutlOps {
  uint32_t abi_version;
  size_t abi_size;
  void (*register_fx)();
};

}  // namespace motolii

extern "C" MOTOLII_MOD_EXPORT const void* motolii_mod_aviutl_ops() {
  static const motolii::MotoliiAviutlOps kOps = {
      1u,
      sizeof(motolii::MotoliiAviutlOps),
      &motolii::register_aviutl_fx_runtime,
  };
  return &kOps;
}
