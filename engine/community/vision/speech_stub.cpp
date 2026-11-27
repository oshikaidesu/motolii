// Non-Apple stub for Speech.framework transcription.
#include "community/vision/speech_run.h"

namespace motolii {

bool speech_transcribe_file(const std::string&, const std::string&,
                            std::vector<SpeechWord>& out, std::string& why) {
  out.clear();
  why = "Apple Speech transcription is only available on macOS";
  return false;
}

}  // namespace motolii
