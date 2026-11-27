#ifndef MOTOLII_COMMUNITY_VISION_VISION_RUN_H_
#define MOTOLII_COMMUNITY_VISION_VISION_RUN_H_

// Generic recognition ports: Image -> Mask/Texture (Apple Vision & ONNX Runtime)
// and Image -> Keypoints/Boxes (face, hand, body, saliency, text).

#include <cstdint>
#include <string>
#include <vector>

namespace motolii {

struct VisionSpec {
  std::string name;
  std::string engine = "vision";  // "vision" (macOS) or "onnx"
  std::string task = "person";    // "person", "foreground", "saliency"
  std::string model;              // path to .onnx when engine == "onnx"
  int inputWidth = 0;             // 0 = infer from ONNX input tensor
  int inputHeight = 0;
  float mean[3] = {0.f, 0.f, 0.f};
  float std[3] = {1.f, 1.f, 1.f};
  bool nhwc = false;
  std::string outputKind = "mask";  // "mask", "depth", "rgb"
};

struct VisionPoint {
  float x = 0.f, y = 0.f;  // normalized 0..1 (top-left origin)
  float confidence = 0.f;
  std::string name;
};

struct VisionBox {
  float x = 0.f, y = 0.f, w = 0.f, h = 0.f;  // normalized 0..1 (top-left origin)
  float confidence = 0.f;
  std::string text;
};

struct VisionDetections {
  std::vector<VisionPoint> points;
  std::vector<VisionBox> boxes;
};

// Loads a .vision JSON spec or synthesizes one for a bare .onnx file.
bool vision_spec_load(const std::string& file, VisionSpec& out);

// Produces a single-channel 0..1 float mask/depth (size w*h) via macOS Vision.
bool vision_mask_mac(const std::string& task, const uint8_t* rgba, int w, int h,
                     std::vector<float>& outMask, std::string& why);

// Produces either a 1-channel float mask/depth (w*h) or 3-channel RGB (w*h*3)
// via ONNX Runtime. Sets outChannels to 1 or 3.
bool vision_mask_onnx(const VisionSpec& spec, const uint8_t* rgba, int w, int h,
                      std::vector<float>& outData, int& outChannels,
                      std::string& why);

// Runs coordinate/box recognition ("face", "hand", "body", "saliency", "text").
bool vision_detect(const std::string& task, const uint8_t* rgba, int w, int h,
                   VisionDetections& out, std::string& why);

// Applies threshold, feather blur, invert, and output mode (0=cutout RGBA,
// 1=grayscale mask, 2=raw RGB/depth) to produce straight RGBA8 output.
void vision_mask_compose(const uint8_t* srcRgba, int w, int h,
                         const std::vector<float>& data, int channels,
                         float threshold, float feather, bool invert,
                         int outputMode, std::vector<uint8_t>& outRgba);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_VISION_VISION_RUN_H_
