#ifndef MOTOLII_COMMUNITY_VISION_SPEECH_RUN_H_
#define MOTOLII_COMMUNITY_VISION_SPEECH_RUN_H_

// Audio/video speech transcription port backed by Apple Speech.framework on macOS.

#include <string>
#include <vector>

namespace motolii {

struct SpeechWord {
  std::string text;
  double start = 0.0;
  double end = 0.0;
  double confidence = 0.0;
};

// Transcribes spoken words with timestamps from an audio or video file.
// Results are cached by (file, locale, mtime). Empty locale uses system locale.
bool speech_transcribe_file(const std::string& file, const std::string& locale,
                            std::vector<SpeechWord>& out, std::string& why);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_VISION_SPEECH_RUN_H_
