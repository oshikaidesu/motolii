#ifndef MOTOLII_COMMUNITY_VISION_VISION_LIKENESS_H_
#define MOTOLII_COMMUNITY_VISION_VISION_LIKENESS_H_

// ONNX Runtime CLIP/FontCLIP image embedding vector generator.

namespace motolii {

int vision_likeness(const char* model, const unsigned char* rgba, int n,
                    int dims, float* out);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_VISION_VISION_LIKENESS_H_
