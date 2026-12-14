#ifndef MOTOLII_STAGE_RENDER_RENDER_DRAW_H_
#define MOTOLII_STAGE_RENDER_RENDER_DRAW_H_
// Stage renderable transforms, video/image export, and screenshots.
#include <math/mat4.h>

#include <functional>

#include "stage/render/render_stage.h"

namespace motolii {

// When eye is given, sorts instances back-to-front so flat shapes overlap cleanly.
void move(Stage& s, const Mesh* m,
          const std::function<
              filament::math::mat4f(int, const filament::math::mat4f&)>& to,
          const filament::math::mat4f* eye = nullptr);

// 0/false keeps defaults; alpha is supported for .png, .gif, and .mov (ProRes 4444).
struct FilmWay {
  int high = 0;
  double rate = 0.0;
  double mbps = 0.0;
  int blur = 0;
  bool alpha = false;
  bool hasSounds = false;
  std::vector<Stage::Sound> sounds;
  std::function<bool(const std::vector<Stage::Sound>&, double duration,
                     const std::string& out_wav)>
      render_audio;
  // Smart-render cache hooks (used when blur <= 1).
  std::function<bool(int, std::vector<uint8_t>&)> readCached;
  std::function<void(int, const std::vector<uint8_t>&)> storeCached;
  std::function<bool(double)> tickOnly;
};
// Exports frameCount frames via ffmpeg; pose returns true to cancel.
bool film(Stage& s, const char* path, int frameCount,
          const std::function<bool(double)>& pose, const FilmWay& said = {});

// Draws three frames and reads pixels after the last one.
bool shoot(Stage& s, const char* path);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_RENDER_DRAW_H_
