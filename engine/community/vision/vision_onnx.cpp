// Generic ONNX Runtime image-to-mask/depth/RGB runner + .vision spec loader + mask composer.
#if __has_include(<onnxruntime_cxx_api.h>)
#include <onnxruntime_cxx_api.h>
#define MOTOLII_HAS_ONNXRUNTIME 1
#endif

#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "base/file_read.h"
#include "base/json.h"
#include "community/vision/vision_run.h"

namespace motolii {

bool vision_spec_load(const std::string& file, VisionSpec& out) {
  out = VisionSpec{};
  const std::filesystem::path p(file);
  const std::string ext = p.extension().generic_string();
  out.name = p.stem().generic_string();
  if (ext == ".onnx") {
    out.engine = "onnx";
    out.model = file;
    return std::filesystem::is_regular_file(file);
  }
  const std::string text = read_text(file);
  if (text.empty()) return false;
  rapidjson::Document doc;
  if (doc.Parse(text.c_str()).HasParseError() || !doc.IsObject()) return false;
  if (doc.HasMember("name") && doc["name"].IsString())
    out.name = doc["name"].GetString();
  if (doc.HasMember("engine") && doc["engine"].IsString())
    out.engine = doc["engine"].GetString();
  if (doc.HasMember("task") && doc["task"].IsString())
    out.task = doc["task"].GetString();
  if (doc.HasMember("output") && doc["output"].IsString())
    out.outputKind = doc["output"].GetString();
  if (doc.HasMember("model") && doc["model"].IsString()) {
    const std::filesystem::path m(doc["model"].GetString());
    out.model = (m.is_absolute() ? m : (p.parent_path() / m))
                    .lexically_normal()
                    .generic_string();
  }
  if (doc.HasMember("inputWidth") && doc["inputWidth"].IsInt())
    out.inputWidth = doc["inputWidth"].GetInt();
  if (doc.HasMember("inputHeight") && doc["inputHeight"].IsInt())
    out.inputHeight = doc["inputHeight"].GetInt();
  if (doc.HasMember("nhwc") && doc["nhwc"].IsBool())
    out.nhwc = doc["nhwc"].GetBool();
  if (doc.HasMember("mean") && doc["mean"].IsArray() &&
      doc["mean"].Size() >= 3) {
    for (int i = 0; i < 3; ++i)
      if (doc["mean"][i].IsNumber()) out.mean[i] = doc["mean"][i].GetFloat();
  }
  if (doc.HasMember("std") && doc["std"].IsArray() && doc["std"].Size() >= 3) {
    for (int i = 0; i < 3; ++i)
      if (doc["std"][i].IsNumber())
        out.std[i] = std::max(1e-6f, doc["std"][i].GetFloat());
  }
  return true;
}

bool vision_mask_onnx(const VisionSpec& spec, const uint8_t* rgba, int w, int h,
                      std::vector<float>& outData, int& outChannels,
                      std::string& why) {
  std::error_code ec;
  if (!rgba || w <= 0 || h <= 0) {
    why = "invalid input frame for ONNX vision";
    return false;
  }
  if (spec.model.empty() || !std::filesystem::is_regular_file(spec.model, ec)) {
    why = "ONNX model not found: " + spec.model;
    return false;
  }
#if !defined(MOTOLII_HAS_ONNXRUNTIME)
  why = "engine built without ONNX Runtime";
  return false;
#else
  static std::mutex lock;
  try {
    // Declare Ort::Env before `sessions` so reverse-order static teardown
    // destroys every Ort::Session while Ort::Env is still alive.
    static Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "motolii_vision");
    static std::map<std::string, std::unique_ptr<Ort::Session>> sessions;
    Ort::Session* session = nullptr;
    {
      std::lock_guard<std::mutex> guard(lock);
      auto& entry = sessions[spec.model];
      if (!entry) {
        Ort::SessionOptions opts;
        opts.SetIntraOpNumThreads(
            std::max(1, (int)std::thread::hardware_concurrency() / 2));
        opts.SetGraphOptimizationLevel(
            GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
        entry = std::make_unique<Ort::Session>(
            env, std::filesystem::path(spec.model).c_str(), opts);
      }
      session = entry.get();
    }
    Ort::AllocatorWithDefaultOptions alloc;
    auto inInfo = session->GetInputTypeInfo(0).GetTensorTypeAndShapeInfo();
    auto inShape = inInfo.GetShape();
    bool nhwc = spec.nhwc;
    int inH = spec.inputHeight, inW = spec.inputWidth;
    if (inShape.size() == 4) {
      if (inShape[3] == 3 && inShape[1] != 3) nhwc = true;
      const int hDim = nhwc ? (int)inShape[1] : (int)inShape[2];
      const int wDim = nhwc ? (int)inShape[2] : (int)inShape[3];
      if (inH <= 0) inH = hDim > 0 ? hDim : 512;
      if (inW <= 0) inW = wDim > 0 ? wDim : 512;
    } else {
      if (inH <= 0) inH = 512;
      if (inW <= 0) inW = 512;
    }
    std::vector<float> input((size_t)3 * inH * inW);
    const auto sample_rgb = [&](float fx, float fy, float rgb[3]) {
      const int x0 = std::clamp((int)std::floor(fx), 0, w - 1);
      const int y0 = std::clamp((int)std::floor(fy), 0, h - 1);
      const int x1 = std::min(w - 1, x0 + 1);
      const int y1 = std::min(h - 1, y0 + 1);
      const float wx = std::clamp(fx - (float)x0, 0.f, 1.f);
      const float wy = std::clamp(fy - (float)y0, 0.f, 1.f);
      const uint8_t* p00 = rgba + ((size_t)y0 * w + x0) * 4;
      const uint8_t* p10 = rgba + ((size_t)y0 * w + x1) * 4;
      const uint8_t* p01 = rgba + ((size_t)y1 * w + x0) * 4;
      const uint8_t* p11 = rgba + ((size_t)y1 * w + x1) * 4;
      for (int c = 0; c < 3; ++c) {
        const float top = p00[c] + (p10[c] - p00[c]) * wx;
        const float bot = p01[c] + (p11[c] - p01[c]) * wx;
        rgb[c] = ((top + (bot - top) * wy) / 255.f - spec.mean[c]) / spec.std[c];
      }
    };
    const size_t area = (size_t)inH * inW;
    for (int y = 0; y < inH; ++y) {
      const float fy = ((float)y + 0.5f) * (float)h / (float)inH - 0.5f;
      for (int x = 0; x < inW; ++x) {
        const float fx = ((float)x + 0.5f) * (float)w / (float)inW - 0.5f;
        float rgb[3];
        sample_rgb(fx, fy, rgb);
        if (nhwc) {
          const size_t idx = ((size_t)y * inW + x) * 3;
          input[idx + 0] = rgb[0], input[idx + 1] = rgb[1],
          input[idx + 2] = rgb[2];
        } else {
          const size_t p = (size_t)y * inW + x;
          input[0 * area + p] = rgb[0];
          input[1 * area + p] = rgb[1];
          input[2 * area + p] = rgb[2];
        }
      }
    }
    const int64_t tensorShape[4] = {
        1, nhwc ? inH : 3, nhwc ? inW : inH, nhwc ? 3 : inW};
    Ort::MemoryInfo cpu =
        Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::Value inTensor = Ort::Value::CreateTensor<float>(
        cpu, input.data(), input.size(), tensorShape, 4);
    const auto inName = session->GetInputNameAllocated(0, alloc);
    const auto outName = session->GetOutputNameAllocated(0, alloc);
    const char* ins[] = {inName.get()};
    const char* outs[] = {outName.get()};
    auto results = session->Run(Ort::RunOptions{nullptr}, ins, &inTensor, 1,
                                outs, 1);
    if (results.empty() || !results[0].IsTensor()) {
      why = "ONNX model returned no tensor output";
      return false;
    }
    const auto info = results[0].GetTensorTypeAndShapeInfo();
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
      why = "unsupported non-float32 ONNX output tensor type";
      return false;
    }
    const auto outShape = info.GetShape();
    const float* raw = results[0].GetTensorData<float>();
    int oh = 0, ow = 0, oc = 1;
    bool outNhwc = false;
    if (outShape.size() == 4) {
      if (outShape[3] >= 1 && outShape[3] <= 4 && outShape[1] > 4 &&
          outShape[2] > 4) {
        outNhwc = true;
        oh = (int)outShape[1], ow = (int)outShape[2], oc = (int)outShape[3];
      } else {
        oc = (int)outShape[1], oh = (int)outShape[2], ow = (int)outShape[3];
      }
    } else if (outShape.size() == 3) {
      oh = (int)outShape[1], ow = (int)outShape[2], oc = 1;
    } else if (outShape.size() == 2) {
      oh = (int)outShape[0], ow = (int)outShape[1], oc = 1;
    }
    if (oh <= 0 || ow <= 0 || oc <= 0) {
      why = "unsupported ONNX output shape";
      return false;
    }
    const size_t total = (size_t)oh * (size_t)ow * (size_t)oc;
    if (info.GetElementCount() < total) {
      why = "ONNX output tensor element count smaller than shape";
      return false;
    }
    outChannels = (oc >= 3 && spec.outputKind == "rgb") ? 3 : 1;
    // Normalize unbounded logits/depth maps cleanly to 0..1 when needed.
    float lo = 1e30f, hi = -1e30f;
    for (size_t i = 0; i < total; ++i)
      lo = std::min(lo, raw[i]), hi = std::max(hi, raw[i]);
    const bool needNorm = (spec.outputKind == "depth") || lo < -0.05f || hi > 1.05f;
    const float span = std::max(1e-6f, hi - lo);
    const auto fetch = [&](int x, int y, int c) -> float {
      x = std::clamp(x, 0, ow - 1);
      y = std::clamp(y, 0, oh - 1);
      const float v = outNhwc ? raw[((size_t)y * ow + x) * oc + c]
                              : raw[((size_t)c * oh + y) * ow + x];
      return needNorm ? std::clamp((v - lo) / span, 0.f, 1.f)
                      : std::clamp(v, 0.f, 1.f);
    };
    outData.resize((size_t)w * h * outChannels);
    for (int y = 0; y < h; ++y) {
      const float fy = ((float)y + 0.5f) * (float)oh / (float)h - 0.5f;
      const int y0 = std::clamp((int)std::floor(fy), 0, oh - 1);
      const int y1 = std::min(oh - 1, y0 + 1);
      const float wy = std::clamp(fy - (float)y0, 0.f, 1.f);
      for (int x = 0; x < w; ++x) {
        const float fx = ((float)x + 0.5f) * (float)ow / (float)w - 0.5f;
        const int x0 = std::clamp((int)std::floor(fx), 0, ow - 1);
        const int x1 = std::min(ow - 1, x0 + 1);
        const float wx = std::clamp(fx - (float)x0, 0.f, 1.f);
        for (int c = 0; c < outChannels; ++c) {
          const float top =
              fetch(x0, y0, c) + (fetch(x1, y0, c) - fetch(x0, y0, c)) * wx;
          const float bot =
              fetch(x0, y1, c) + (fetch(x1, y1, c) - fetch(x0, y1, c)) * wx;
          outData[((size_t)y * w + x) * outChannels + c] =
              top + (bot - top) * wy;
        }
      }
    }
    return true;
  } catch (const Ort::Exception& e) {
    why = e.what();
    return false;
  }
#endif
}

void vision_mask_compose(const uint8_t* srcRgba, int w, int h,
                         const std::vector<float>& data, int channels,
                         float threshold, float feather, bool invert,
                         int outputMode, std::vector<uint8_t>& outRgba) {
  if (!srcRgba || w <= 0 || h <= 0 || channels <= 0 ||
      data.size() < (size_t)w * (size_t)h * (size_t)channels) {
    outRgba.clear();
    return;
  }
  outRgba.resize((size_t)w * h * 4);
  if (outputMode == 2) {
    for (size_t i = 0; i < (size_t)w * h; ++i) {
      if (channels >= 3) {
        outRgba[4 * i + 0] =
            (uint8_t)std::clamp((int)std::lround(data[channels * i + 0] * 255.f), 0, 255);
        outRgba[4 * i + 1] =
            (uint8_t)std::clamp((int)std::lround(data[channels * i + 1] * 255.f), 0, 255);
        outRgba[4 * i + 2] =
            (uint8_t)std::clamp((int)std::lround(data[channels * i + 2] * 255.f), 0, 255);
        outRgba[4 * i + 3] = srcRgba[4 * i + 3];
      } else {
        const uint8_t g =
            (uint8_t)std::clamp((int)std::lround(data[i] * 255.f), 0, 255);
        outRgba[4 * i + 0] = outRgba[4 * i + 1] = outRgba[4 * i + 2] = g;
        outRgba[4 * i + 3] = 255;
      }
    }
    return;
  }
  std::vector<float> mask((size_t)w * h);
  const float edge = std::max(0.02f, feather * 0.015f);
  for (size_t i = 0; i < (size_t)w * h; ++i) {
    float v = data[i * channels];
    if (threshold > 0.f) {
      const float lo = std::max(0.f, threshold - edge);
      const float hi = std::min(1.f, threshold + edge);
      v = hi > lo ? std::clamp((v - lo) / (hi - lo), 0.f, 1.f)
                  : (v >= threshold ? 1.f : 0.f);
    }
    if (invert) v = 1.f - v;
    mask[i] = v;
  }
  const int r = std::clamp((int)std::lround(feather), 0, 256);
  if (r > 0) {
    // Fast separable box blur on the 1-channel mask.
    std::vector<float> tmp((size_t)w * h);
    const float inv = 1.f / (float)(2 * r + 1);
    for (int y = 0; y < h; ++y) {
      float acc = 0.f;
      for (int k = -r; k <= r; ++k)
        acc += mask[(size_t)y * w + std::clamp(k, 0, w - 1)];
      for (int x = 0; x < w; ++x) {
        tmp[(size_t)y * w + x] = acc * inv;
        acc += mask[(size_t)y * w + std::min(w - 1, x + r + 1)] -
               mask[(size_t)y * w + std::max(0, x - r)];
      }
    }
    for (int x = 0; x < w; ++x) {
      float acc = 0.f;
      for (int k = -r; k <= r; ++k)
        acc += tmp[(size_t)std::clamp(k, 0, h - 1) * w + x];
      for (int y = 0; y < h; ++y) {
        mask[(size_t)y * w + x] = acc * inv;
        acc += tmp[(size_t)std::min(h - 1, y + r + 1) * w + x] -
               tmp[(size_t)std::max(0, y - r) * w + x];
      }
    }
  }
  for (size_t i = 0; i < (size_t)w * h; ++i) {
    const float m = std::clamp(mask[i], 0.f, 1.f);
    if (outputMode == 1) {
      const uint8_t g = (uint8_t)std::clamp((int)std::lround(m * 255.f), 0, 255);
      outRgba[4 * i + 0] = g;
      outRgba[4 * i + 1] = g;
      outRgba[4 * i + 2] = g;
      outRgba[4 * i + 3] = 255;
    } else {
      outRgba[4 * i + 0] = srcRgba[4 * i + 0];
      outRgba[4 * i + 1] = srcRgba[4 * i + 1];
      outRgba[4 * i + 2] = srcRgba[4 * i + 2];
      outRgba[4 * i + 3] =
          (uint8_t)std::clamp((int)std::lround((float)srcRgba[4 * i + 3] * m),
                              0, 255);
    }
  }
}

}  // namespace motolii
