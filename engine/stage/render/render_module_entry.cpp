// Dynamic module entry point for mod_render_filament.dylib (exports one C ABI symbol).
#include <dawn/dawn_proc.h>
#include <dawn/dawn_proc_table.h>

#include "base/dynamic_module.h"
#include "stage/render/render_module_abi.h"

namespace motolii {
namespace {

void bind_dawn_procs_impl(const void* proc_table) {
  if (proc_table) {
    dawnProcSetProcs(static_cast<const DawnProcTable*>(proc_table));
  }
}

void delete_ibl_prefilter_impl(StageIblPrefilter* p) {
  StageIblPrefilterDeleter{}(p);
}

}  // namespace
}  // namespace motolii

extern "C" MOTOLII_MOD_EXPORT const motolii::MotoliiRenderOps*
motolii_mod_render_filament_ops() {
  static const motolii::MotoliiRenderOps kOps = {
      motolii::kMotoliiRenderAbiVersion,
      motolii::motolii_render_abi_flags(),
      sizeof(motolii::MotoliiRenderOps),
      sizeof(motolii::Stage),
      sizeof(motolii::Mesh),
      sizeof(motolii::Solid),
      sizeof(motolii::StageLightState),
      &motolii::bind_dawn_procs_impl,
      &motolii::delete_ibl_prefilter_impl,
#define MOTOLII_RENDER_ADDR(fn) &motolii::fn,
      MOTOLII_RENDER_FOR_EACH_OP(MOTOLII_RENDER_ADDR)
#undef MOTOLII_RENDER_ADDR
  };
  return &kOps;
}
