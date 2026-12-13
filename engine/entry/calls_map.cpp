// Shelf map C API entrypoints: t-SNE layout, CLIP likeness forwarder, and font specimen rasterizer.
#include <thorvg.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <mutex>
#include <vector>

#include "community/vision/vision_likeness.h"
#include "entry/motolii.h"
#include "qdtsne/qdtsne.hpp"

int motolii_map(const float* points, int n, int dims, double* xy) {
  if (!points || !xy || n < 4 || dims < 1) return 0;
  try {
    std::vector<double> data(points, points + (size_t)n * (size_t)dims);
    knncolle::VptreeBuilder<int, double, double> near(
        std::make_shared<knncolle::EuclideanDistance<double, double>>());
    qdtsne::Options o;
    // qdtsne requires roughly three neighbours per unit of perplexity.
    o.perplexity = std::min(o.perplexity, (n - 1) / 3.0);
    auto status =
        qdtsne::initialize<2>((std::size_t)dims, n, data.data(), near, o);
    auto y = qdtsne::initialize_random<2>((std::size_t)n);
    status.run(y.data());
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

int motolii_likeness(const char* model, const unsigned char* rgba, int n,
                     int dims, float* out) {
  return motolii::vision_likeness(model, rgba, n, dims, out);
}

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
    // White premultiplied text: any channel holds the pixel coverage.
    for (size_t i = 0; i < px.size(); ++i)
      grey[i] = (unsigned char)(px[i] & 0xFF);
    return 1;
  } catch (...) {
    return 0;
  }
}
