// Dynamic module entry point for mod_aviutl.
#include <dawn/dawn_proc.h>
#include <dawn/dawn_proc_table.h>

#include <cstddef>
#include <cstdint>

#include "base/dynamic_module.h"
#include "community/aviutl/aviutl.h"

namespace motolii {

struct MotoliiAviutlOps {
  uint32_t abi_version;
  size_t abi_size;
  void (*bind_dawn_procs)(const void* proc_table);
  void (*register_fx)();
};

namespace {
void bind_dawn_procs_impl(const void* proc_table) {
  if (proc_table)
    dawnProcSetProcs(static_cast<const DawnProcTable*>(proc_table));
}
}  // namespace

}  // namespace motolii

extern "C" MOTOLII_MOD_EXPORT const void* motolii_mod_aviutl_ops() {
  static const motolii::MotoliiAviutlOps kOps = {
      1u,
      sizeof(motolii::MotoliiAviutlOps),
      &motolii::bind_dawn_procs_impl,
      &motolii::register_aviutl_fx_runtime,
  };
  return &kOps;
}
