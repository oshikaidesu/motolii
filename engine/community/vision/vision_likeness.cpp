// ONNX Runtime CLIP/FontCLIP image embedding vector generator.
#if __has_include(<onnxruntime_cxx_api.h>)
#include <onnxruntime_cxx_api.h>
#define MOTOLII_HAS_ONNXRUNTIME 1
#endif

#include <cmath>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "community/vision/vision_likeness.h"

namespace motolii {
#if defined(MOTOLII_HAS_ONNXRUNTIME)
namespace {

constexpr int kClipSide = 224;
constexpr int kClipArea = kClipSide * kClipSide;

Ort::Session* open_likeness_session(const char* model) {
  static std::mutex opening;
  static Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "motolii");
  static std::map<std::string, std::unique_ptr<Ort::Session>> open;
  std::lock_guard<std::mutex> one(opening);
  auto& session = open[model];
  if (!session) {
    // std::filesystem::path yields wchar_t* on Windows as ORT expects.
    session = std::make_unique<Ort::Session>(
        env, std::filesystem::path(model).c_str(), Ort::SessionOptions{});
  }
  return session.get();
}

std::vector<float> pack_clip_input(const unsigned char* rgba, int n) {
  // CLIP Normalize mean/std from OpenAI clip.py.
  const float mean[3] = {0.48145466f, 0.4578275f, 0.40821073f};
  const float spread[3] = {0.26862954f, 0.26130258f, 0.27577711f};
  std::vector<float> in(static_cast<size_t>(n) * 3 * kClipArea);
  for (int i = 0; i < n; ++i) {
    for (int c = 0; c < 3; ++c) {
      for (int p = 0; p < kClipArea; ++p) {
        const size_t dst = (static_cast<size_t>(i) * 3 + c) * kClipArea + p;
        const size_t src = (static_cast<size_t>(i) * kClipArea + p) * 4 + c;
        in[dst] = (rgba[src] / 255.f - mean[c]) / spread[c];
      }
    }
  }
  return in;
}

void l2_normalize_rows(const float* src, int n, int dims, float* out) {
  for (int i = 0; i < n; ++i) {
    double sum2 = 0.0;
    const size_t base = static_cast<size_t>(i) * dims;
    for (int k = 0; k < dims; ++k) {
      const float v = src[base + k];
      if (std::isfinite(v)) sum2 += static_cast<double>(v) * v;
    }
    if (!std::isfinite(sum2)) sum2 = 0.0;
    const float scale =
        sum2 > 0.0 ? static_cast<float>(1.0 / std::sqrt(sum2)) : 0.f;
    for (int k = 0; k < dims; ++k) {
      const float v = src[base + k];
      out[base + k] = std::isfinite(v) ? v * scale : 0.f;
    }
  }
}

}  // namespace
#endif

int vision_likeness(const char* model, const unsigned char* rgba, int n,
                    int dims, float* out) {
  std::error_code ec;
  if (!model || !rgba || !out || n < 1 || dims < 1 ||
      !std::filesystem::is_regular_file(model, ec)) {
    return 0;
  }
#if !defined(MOTOLII_HAS_ONNXRUNTIME)
  return 0;
#else
  try {
    Ort::Session* session = open_likeness_session(model);
    std::vector<float> in = pack_clip_input(rgba, n);
    const int64_t shape[4] = {n, 3, kClipSide, kClipSide};
    Ort::MemoryInfo cpu =
        Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::Value x =
        Ort::Value::CreateTensor<float>(cpu, in.data(), in.size(), shape, 4);
    Ort::AllocatorWithDefaultOptions names;
    const auto in_name = session->GetInputNameAllocated(0, names);
    const auto out_name = session->GetOutputNameAllocated(0, names);
    const char* ins[] = {in_name.get()};
    const char* outs[] = {out_name.get()};
    auto y = session->Run(Ort::RunOptions{nullptr}, ins, &x, 1, outs, 1);
    if (y.empty() || !y[0].IsTensor()) return 0;
    const auto info = y[0].GetTensorTypeAndShapeInfo();
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) return 0;
    const auto said = info.GetShape();
    if (said.size() != 2 || said[0] != n || said[1] != dims) return 0;
    l2_normalize_rows(y[0].GetTensorData<float>(), n, dims, out);
    return n;
  } catch (...) {
    return 0;
  }
#endif
}

}  // namespace motolii
