// Dynamic module entrypoint compiled only into mod_vision.
#include "base/dynamic_module.h"
#include "community/vision/vision_likeness.h"
#include "community/vision/vision_module_abi.h"

namespace motolii {
void register_vision_fx_runtime();
}  // namespace motolii

extern "C" MOTOLII_MOD_EXPORT const motolii::MotoliiVisionOps*
motolii_mod_vision_ops() {
  static const motolii::MotoliiVisionOps kOps = {
      motolii::kMotoliiVisionOpsAbiVersion,
      sizeof(motolii::MotoliiVisionOps),
      &motolii::register_vision_fx_runtime,
      &motolii::speech_transcribe_file,
      &motolii::vision_detect,
      &motolii::vision_likeness,
  };
  return &kOps;
}
