// Implements the shelf maps declared in motolii.h: motolii_map lays items out
// on a plane so that similar ones lie near each other, motolii_likeness
// describes images as vectors, and motolii_type_frame draws a font specimen.
// XLN Audio's XO lays out samples by how alike they sound using t-SNE, and
// IDEO's Font Map lays out fonts by their drawn letters. The shelves use the
// same idea. The t-SNE is qdtsne (MIT, third_party/qdtsne), used as in its
// quick start.
// ONNX Runtime is fetched (deps/onnxruntime.sh). Where it could not be, the
// engine is built without it and motolii_likeness answers as it does for a
// model that is not there: the maps are then laid out without images' likeness.
#if __has_include(<onnxruntime_cxx_api.h>)
#include <onnxruntime_cxx_api.h>
#define MOTOLII_HAS_ONNXRUNTIME 1
#endif
#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "entry/motolii.h"
#include "qdtsne/qdtsne.hpp"

// Lays out n points of dims numbers each on a plane with t-SNE, so that similar
// points lie near each other. points holds the n points one after another.
// Writes 2n numbers to xy, with x and y each scaled to the range 0 to 1.
// Returns n, or 0 if there are fewer than 4 points or an argument is invalid.
int motolii_map(const float* points, int n, int dims, double* xy) {
  if (!points || !xy || n < 4 || dims < 1) return 0;
  try {
    // qdtsne expects column-major data: one point per column.
    std::vector<double> data(points, points + (size_t)n * (size_t)dims);
    knncolle::VptreeBuilder<int, double, double> near(
        std::make_shared<knncolle::EuclideanDistance<double, double>>());
    qdtsne::Options o;
    // The perplexity is qdtsne's default of 30, or less when there are few
    // points, because qdtsne needs about three neighbours per unit of perplexity.
    o.perplexity = std::min(o.perplexity, (n - 1) / 3.0);
    auto status =
        qdtsne::initialize<2>((std::size_t)dims, n, data.data(), near, o);
    // qdtsne's default seed, so the same points always give the same map.
    auto y = qdtsne::initialize_random<2>((std::size_t)n);
    status.run(y.data());
    // Scale each axis to the range 0 to 1, where the shelf's plane lies.
    for (int axis = 0; axis < 2; ++axis) {
      double lo = y[axis], hi = y[axis];
      for (int i = 0; i < n; ++i)
        lo = std::min(lo, y[2 * i + axis]), hi = std::max(hi, y[2 * i + axis]);
      for (int i = 0; i < n; ++i)
        xy[2 * i + axis] = hi > lo ? (y[2 * i + axis] - lo) / (hi - lo) : 0.5;
    }
    return n;
  } catch (...) {
    return 0;
  }
}

// Describes each of n images as a vector of `dims` numbers using a CLIP image
// encoder stored as an ONNX file, either OpenAI CLIP ViT-B/32 or FontCLIP, as
// engine/deps/likeness_models.py writes them. rgba holds the images one after
// another, each 224 x 224 pixels in RGBA. The pixels are normalized with CLIP's
// own mean and standard deviation (clip.py, _transform's Normalize) and run
// with the ONNX Runtime C++ API (Env, Session, Run). Each output vector is
// scaled to length 1 (L2 normalization)
// vectors. Writes n * dims floats to out. A model, once opened, stays open for
// the life of the process. Returns n, or 0 if the model file does not exist or
// its output is not n x dims.
int motolii_likeness(const char* model, const unsigned char* rgba, int n,
                     int dims, float* out) {
  constexpr int side = 224, area = side * side;
  std::error_code ec;
  if (!model || !rgba || !out || n < 1 || dims < 1 ||
      !std::filesystem::is_regular_file(model, ec))
    return 0;
#if !defined(MOTOLII_HAS_ONNXRUNTIME)
  return 0;
#else
  static std::mutex opening;
  static std::map<std::string, std::unique_ptr<Ort::Session>> open;
  try {
    static Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "motolii");
    Ort::Session* s = nullptr;
    {
      std::lock_guard<std::mutex> one(opening);
      auto& session = open[model];
      if (!session)
        session = std::make_unique<Ort::Session>(
            env, std::filesystem::path(model).c_str(),  // (wide on Windows)
            Ort::SessionOptions{});
      s = session.get();
    }
    const float mean[3] = {0.48145466f, 0.4578275f, 0.40821073f},
                spread[3] = {0.26862954f, 0.26130258f, 0.27577711f};
    std::vector<float> in((size_t)n * 3 * area);
    for (int i = 0; i < n; ++i)
      for (int c = 0; c < 3; ++c)
        for (int p = 0; p < area; ++p)
          in[((size_t)i * 3 + c) * area + p] =
              (rgba[((size_t)i * area + p) * 4 + c] / 255.f - mean[c]) /
              spread[c];
    const int64_t shape[4] = {n, 3, side, side};
    Ort::MemoryInfo cpu =
        Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::Value x =
        Ort::Value::CreateTensor<float>(cpu, in.data(), in.size(), shape, 4);
    Ort::AllocatorWithDefaultOptions names;
    const auto inName = s->GetInputNameAllocated(0, names),
               outName = s->GetOutputNameAllocated(0, names);
    const char* ins[] = {inName.get()};
    const char* outs[] = {outName.get()};
    auto y = s->Run(Ort::RunOptions{nullptr}, ins, &x, 1, outs, 1);
    const auto said = y[0].GetTensorTypeAndShapeInfo().GetShape();
    if (said.size() != 2 || said[0] != n || said[1] != dims) return 0;
    const float* got = y[0].GetTensorData<float>();
    for (int i = 0; i < n; ++i) {
      double long2 = 0;
      for (int k = 0; k < dims; ++k)
        long2 += (double)got[(size_t)i * dims + k] * got[(size_t)i * dims + k];
      const float by = long2 > 0 ? (float)(1.0 / std::sqrt(long2)) : 0.f;
      for (int k = 0; k < dims; ++k)
        out[(size_t)i * dims + k] = got[(size_t)i * dims + k] * by;
    }
    return n;
  } catch (...) {
    return 0;
  }
#endif
}

#if defined(MOTOLII_HAS_ONNXRUNTIME)
namespace {

struct UnigramVocab {
  std::unordered_map<std::string, std::pair<int, float>> pieces;
  int max_piece_bytes = 0;
  int bos_id = 0, pad_id = 1, eos_id = 2, unk_id = 3;
};

static std::string find_vocab_tsv_for(const std::string& model_path) {
  auto try_replace = [&](const std::string& suffix, const std::string& rep) {
    if (model_path.size() > suffix.size() &&
        model_path.compare(model_path.size() - suffix.size(), suffix.size(),
                           suffix) == 0) {
      std::string cand =
          model_path.substr(0, model_path.size() - suffix.size()) + rep;
      std::error_code ec;
      if (std::filesystem::is_regular_file(cand, ec)) return cand;
    }
    return std::string{};
  };
  if (auto p = try_replace("_int8.onnx", "_vocab.tsv"); !p.empty()) return p;
  if (auto p = try_replace("_fp32.onnx", "_vocab.tsv"); !p.empty()) return p;
  if (auto p = try_replace(".onnx", "_vocab.tsv"); !p.empty()) return p;
  return {};
}

static std::unique_ptr<UnigramVocab> load_unigram_vocab(
    const std::string& path) {
  std::ifstream in(path);
  if (!in) return nullptr;
  auto v = std::make_unique<UnigramVocab>();
  v->pieces.reserve(260000);
  std::string line;
  int id = 0;
  while (std::getline(in, line)) {
    const auto tab = line.rfind('\t');
    if (tab != std::string::npos) {
      std::string piece = line.substr(0, tab);
      float score = std::strtof(line.c_str() + tab + 1, nullptr);
      if (piece == "<s>") v->bos_id = id;
      else if (piece == "<pad>") v->pad_id = id;
      else if (piece == "</s>") v->eos_id = id;
      else if (piece == "<unk>") v->unk_id = id;
      if ((int)piece.size() > v->max_piece_bytes)
        v->max_piece_bytes = (int)piece.size();
      v->pieces.emplace(std::move(piece), std::make_pair(id, score));
    }
    ++id;
  }
  return v->pieces.empty() ? nullptr : std::move(v);
}

// Normalizes UTF-8 whitespace into SentencePiece metaspace (\u2581) and runs
// exact Unigram Viterbi segmentation over UTF-8 codepoint boundaries.
static std::vector<int64_t> tokenize_unigram(const UnigramVocab& v,
                                             const char* raw, int max_len) {
  static constexpr char kMeta[] = "\xE2\x96\x81";
  std::string norm;
  norm.reserve(std::strlen(raw) + 16);
  bool prev_space = true;
  for (const unsigned char* p = reinterpret_cast<const unsigned char*>(raw);
       *p; ++p) {
    if (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') {
      if (!prev_space) {
        norm.append(kMeta, 3);
        prev_space = true;
      }
    } else {
      if (prev_space && norm.empty()) norm.append(kMeta, 3);
      norm.push_back(static_cast<char>(*p));
      prev_space = false;
    }
  }
  if (norm.empty()) return {v.bos_id, v.eos_id};

  // Record UTF-8 character byte offsets so Viterbi only splits on valid chars.
  std::vector<size_t> pos;
  pos.reserve(norm.size() + 1);
  for (size_t i = 0; i < norm.size();) {
    pos.push_back(i);
    unsigned char c = static_cast<unsigned char>(norm[i]);
    size_t step = (c < 0x80) ? 1 : ((c & 0xE0) == 0xC0) ? 2 : ((c & 0xF0) == 0xE0) ? 3 : 4;
    i = std::min(norm.size(), i + step);
  }
  pos.push_back(norm.size());
  const size_t ncp = pos.size() - 1;

  std::vector<float> best(ncp + 1, -1e30f);
  std::vector<size_t> prev_cp(ncp + 1, 0);
  std::vector<int> picked_id(ncp + 1, v.unk_id);
  best[0] = 0.0f;

  for (size_t i = 0; i < ncp; ++i) {
    if (best[i] <= -1e29f) continue;
    bool matched = false;
    const size_t b0 = pos[i];
    for (size_t j = i + 1; j <= ncp; ++j) {
      const size_t len = pos[j] - b0;
      if ((int)len > v.max_piece_bytes) break;
      auto it = v.pieces.find(norm.substr(b0, len));
      if (it != v.pieces.end()) {
        const float cand = best[i] + it->second.second;
        if (cand > best[j]) {
          best[j] = cand;
          prev_cp[j] = i;
          picked_id[j] = it->second.first;
        }
        matched = true;
      }
    }
    if (!matched) {
      const float cand = best[i] - 20.0f;
      if (cand > best[i + 1]) {
        best[i + 1] = cand;
        prev_cp[i + 1] = i;
        picked_id[i + 1] = v.unk_id;
      }
    }
  }

  std::vector<int64_t> rev;
  for (size_t cur = ncp; cur > 0; cur = prev_cp[cur])
    rev.push_back(picked_id[cur]);
  std::vector<int64_t> ids;
  ids.reserve(std::min<size_t>(rev.size() + 2, (size_t)max_len));
  ids.push_back(v.bos_id);
  for (auto it = rev.rbegin();
       it != rev.rend() && (int)ids.size() < max_len - 1; ++it)
    ids.push_back(*it);
  ids.push_back(v.eos_id);
  return ids;
}

}  // namespace
#endif

// Encodes n UTF-8 strings into L2-normalized dims-float vectors using an ONNX
// text encoder (e.g. multilingual_e5_small_int8.onnx + *_vocab.tsv).
int motolii_embed_texts(const char* model, const char* const* texts, int n,
                        int dims, float* out) {
  std::error_code ec;
  if (!model || !texts || !out || n < 1 || dims < 1 ||
      !std::filesystem::is_regular_file(model, ec))
    return 0;
#if !defined(MOTOLII_HAS_ONNXRUNTIME)
  return 0;
#else
  struct TextModel {
    std::unique_ptr<Ort::Session> session;
    std::unique_ptr<UnigramVocab> vocab;
  };
  static std::mutex opening;
  static std::map<std::string, TextModel> open;
  try {
    static Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "motolii_text");
    TextModel* tm = nullptr;
    {
      std::lock_guard<std::mutex> one(opening);
      auto& entry = open[model];
      if (!entry.session) {
        const std::string vocab_path = find_vocab_tsv_for(model);
        if (vocab_path.empty()) return 0;
        auto voc = load_unigram_vocab(vocab_path);
        if (!voc) return 0;
        Ort::SessionOptions opts;
        opts.SetIntraOpNumThreads(4);
        opts.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        entry.session = std::make_unique<Ort::Session>(
            env, std::filesystem::path(model).c_str(), opts);
        entry.vocab = std::move(voc);
      }
      tm = &entry;
    }

    constexpr int kMaxLen = 256;
    std::vector<std::vector<int64_t>> batch_ids((size_t)n);
    size_t seq_len = 2;
    for (int i = 0; i < n; ++i) {
      batch_ids[i] = tokenize_unigram(*tm->vocab, texts[i] ? texts[i] : "", kMaxLen);
      seq_len = std::max(seq_len, batch_ids[i].size());
    }
    std::vector<int64_t> input_ids((size_t)n * seq_len, tm->vocab->pad_id);
    std::vector<int64_t> attention_mask((size_t)n * seq_len, 0);
    for (int i = 0; i < n; ++i) {
      for (size_t j = 0; j < batch_ids[i].size(); ++j) {
        input_ids[(size_t)i * seq_len + j] = batch_ids[i][j];
        attention_mask[(size_t)i * seq_len + j] = 1;
      }
    }

    const int64_t shape[2] = {n, (int64_t)seq_len};
    Ort::MemoryInfo cpu =
        Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::Value tensors[2] = {
        Ort::Value::CreateTensor<int64_t>(cpu, input_ids.data(),
                                          input_ids.size(), shape, 2),
        Ort::Value::CreateTensor<int64_t>(cpu, attention_mask.data(),
                                          attention_mask.size(), shape, 2),
    };
    const char* ins[2] = {"input_ids", "attention_mask"};
    const char* outs[1] = {"embedding"};
    auto y = tm->session->Run(Ort::RunOptions{nullptr}, ins, tensors, 2, outs, 1);
    const auto said = y[0].GetTensorTypeAndShapeInfo().GetShape();
    if (said.size() != 2 || said[0] != n || said[1] != dims) return 0;
    const float* got = y[0].GetTensorData<float>();
    for (int i = 0; i < n; ++i) {
      double norm2 = 0.0;
      for (int k = 0; k < dims; ++k)
        norm2 += (double)got[(size_t)i * dims + k] * got[(size_t)i * dims + k];
      const float inv = norm2 > 0.0 ? (float)(1.0 / std::sqrt(norm2)) : 0.0f;
      for (int k = 0; k < dims; ++k)
        out[(size_t)i * dims + k] = got[(size_t)i * dims + k] * inv;
    }
    return n;
  } catch (...) {
    return 0;
  }
#endif
}

// Draws words in the font file as white on black into grey, a w x h image with
// one byte per pixel giving how much of the pixel is covered. The text is as
// large as fits with a margin of one pixel on each side, and no larger than
// font size `most` when most is above 0. It is drawn on ThorVG's CPU canvas, as
// aviutl_load.h draws a script's text. The font is unloaded afterwards, as
// type_sets does, so a font that was only queried does not stay in memory.
// Returns 1 on success, or 0 if the text could not be drawn.
int motolii_type_frame(const char* font, const char* words, int w, int h,
                       float most, unsigned char* grey) {
  std::error_code ec;
  if (!font || !words || !grey || w < 3 || h < 3 || w > 1024 || h > 1024 ||
      !std::filesystem::is_regular_file(font, ec))
    return 0;
  try {
    // Serialize ThorVG global init and font load across caller threads.
    static std::once_flag initOnce;
    std::call_once(initOnce, [] { tvg::Initializer::init(0); });
    static std::mutex fontLock;
    std::lock_guard<std::mutex> hold(fontLock);
    if (tvg::Text::load(font) != tvg::Result::Success) return 0;
    std::vector<uint32_t> px((size_t)w * (size_t)h, 0);
    tvg::SwCanvas* canvas = tvg::SwCanvas::gen();
    tvg::Text* t = tvg::Text::gen();
    // ThorVG identifies a loaded font by its file name without the extension.
    t->font(std::filesystem::path(font).stem().generic_string().c_str());
    t->size(100.f);
    t->text(words);
    t->fill(255, 255, 255);
    float x = 0.f, y = 0.f, wide = 0.f, tall = 0.f;
    bool added = false;
    bool drew = t->bounds(&x, &y, &wide, &tall) == tvg::Result::Success &&
                wide > 0.f && tall > 0.f;
    if (drew) {
      // Fit the text inside the image with a one pixel margin. FontMap sets its
      // specimen at size 75 and never larger.
      const float k = std::min((w - 2) / wide, (h - 2) / tall),
                  by = most > 0.f ? std::min(k, most / 100.f) : k;
      t->scale(by);
      t->translate((w - wide * by) / 2 - x * by, (h - tall * by) / 2 - y * by);
      if (canvas->target(px.data(), w, w, h, tvg::ColorSpace::ABGR8888) ==
              tvg::Result::Success &&
          canvas->add(t) == tvg::Result::Success) {
        added = true;
        drew = canvas->draw(true) == tvg::Result::Success &&
               canvas->sync() == tvg::Result::Success;
      } else {
        drew = false;
      }
    }
    if (!added) tvg::Paint::rel(t);
    delete canvas;
    if (!drew) return 0;
    // The text is white and premultiplied, so any channel is the coverage.
    for (size_t i = 0; i < px.size(); ++i)
      grey[i] = (unsigned char)(px[i] & 0xFF);
    return 1;
  } catch (...) {
    return 0;
  }
}
