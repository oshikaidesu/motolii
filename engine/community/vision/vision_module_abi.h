#ifndef MOTOLII_COMMUNITY_VISION_VISION_MODULE_ABI_H_
#define MOTOLII_COMMUNITY_VISION_VISION_MODULE_ABI_H_

// Dynamic module ABI table exported by mod_vision.

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "community/vision/speech_run.h"
#include "community/vision/vision_run.h"

namespace motolii {

constexpr uint32_t kMotoliiVisionOpsAbiVersion = 1;

struct MotoliiVisionOps {
  uint32_t abi_version;
  size_t abi_size;
  void (*bind_dawn_procs)(const void* proc_table);
  void (*register_fx)();
  bool (*speech_transcribe_file)(const std::string&, const std::string&,
                                 std::vector<SpeechWord>&, std::string&);
  bool (*vision_detect)(const std::string&, const uint8_t*, int, int,
                        VisionDetections&, std::string&);
  int (*vision_likeness)(const char*, const unsigned char*, int, int, float*);
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_VISION_VISION_MODULE_ABI_H_
