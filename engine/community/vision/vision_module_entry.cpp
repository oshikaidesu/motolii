// Dynamic module entrypoint compiled only into mod_vision.
#include <dawn/dawn_proc.h>
#include <dawn/dawn_proc_table.h>

#include "base/dynamic_module.h"
#include "community/vision/vision_likeness.h"
#include "community/vision/vision_module_abi.h"

namespace motolii {
void register_vision_fx_runtime();
namespace {
void bind_dawn_procs_impl(const void* proc_table) {
  if (proc_table)
    dawnProcSetProcs(static_cast<const DawnProcTable*>(proc_table));
}
}  // namespace
}  // namespace motolii

extern "C" MOTOLII_MOD_EXPORT const motolii::MotoliiVisionOps*
motolii_mod_vision_ops() {
  static const motolii::MotoliiVisionOps kOps = {
      motolii::kMotoliiVisionOpsAbiVersion,
      sizeof(motolii::MotoliiVisionOps),
      &motolii::bind_dawn_procs_impl,
      &motolii::register_vision_fx_runtime,
      &motolii::speech_transcribe_file,
      &motolii::vision_detect,
      &motolii::vision_likeness,
  };
  return &kOps;
}
