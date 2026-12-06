#include "stage/render/render_draw.h"

#include <filament/Engine.h>
#include <filament/InstanceBuffer.h>
#include <filament/TransformManager.h>
#include <filament/View.h>
#include <math/mat4.h>

#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <filesystem>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "base/posix.h"
#include "base/video_encoder.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::View;
using filament::math::mat4f;

void move(Stage& s, const Mesh* m,
          const std::function<mat4f(int, const mat4f&)>& to, const mat4f* eye) {
  auto& tm = s.engine->getTransformManager();
  for (size_t idx : stage_renderables_for(s, m)) {
    const Stage::Renderable& d = s.renderables[idx];
    if (!d.many) {
      tm.setTransform(tm.getInstance(d.thing), to(d.nth, d.place));
      continue;
    }
    // A group drawn in one call: all its transforms are computed and set
    // together.
    std::vector<mat4f> all((size_t)d.count);
    for (int k = 0; k < d.count; ++k) all[(size_t)k] = to(d.nth + k, d.place);
    if (eye)
      std::stable_sort(all.begin(), all.end(),
                       [eye](const mat4f& a, const mat4f& b) {
                         return (*eye * a[3]).z < (*eye * b[3]).z;
                       });
    d.many->setLocalTransforms(all.data(), all.size());
  }
}

bool film(Stage& s, const char* path, int frameCount,
          const std::function<bool(double)>& pose, const FilmWay& said) {
  const auto quoted = [](const std::string& name) {
    return shell_quoted(name);
  };
  std::string files, each, all;
  int n = 0;
  std::vector<Stage::Sound> soundList;
  if (said.hasSounds) {
    soundList = said.sounds;
  } else {
    for (const auto& [who, tells] : s.sounding) soundList.push_back(tells());
  }
  for (const Stage::Sound& a : soundList) {
    const double fast = std::fabs(a.speed);
    // Freeze-frame (speed == 0) produces silence; avoid infinite atempo loop & div-by-0.
    if (fast < 1e-4) continue;
    // Volume automation as ffmpeg asendcmd commands, one every 1/30 s, counted
    // from when the sound starts.
    std::string loud;
    for (size_t i = 0; i < a.loud.size(); ++i)
      if (i == 0 || a.loud[i] != a.loud[i - 1])
        loud += (loud.empty() ? "" : ";") + std::to_string(i / 30.0) +
                " volume@v" + std::to_string(n + 1) + " volume " +
                std::to_string(a.loud[i]);
    // ffmpeg's atempo cannot go below 0.5 in one step, so chain several.
    std::string halved;
    double left = fast;
    for (; left < 0.5; left /= 0.5) halved += "atempo=0.5,";
    // Room for the volume commands and any audio DSP filter chain.
    const std::string afChain =
        a.audio_fx_ffmpeg.empty() ? "" : (a.audio_fx_ffmpeg + ",");
    std::vector<char> how(700 + loud.size() + afChain.size());
    std::snprintf(
        how.data(), how.size(),
        "[%d:a]aresample=48000,atrim=start=%g:end=%g,asetpts=PTS-STARTPTS,%s%"
        "satempo=%g,aloop=loop=-1:size=%ld,atrim=start=%g%s%s,asetpts=PTS-"
        "STARTPTS,%s%svolume@v%d=%g,adelay=delays=%ld:all=1[a%d];",
        n + 1, a.from, a.to, a.speed < 0.0 ? "areverse," : "", halved.c_str(),
        left, std::lround((a.to - a.from) / fast * 48000.0), a.into,
        a.lasts < 0.0 ? "" : ":duration=",
        a.lasts < 0.0 ? "" : std::to_string(a.lasts).c_str(), afChain.c_str(),
        loud.empty() ? "" : ("asendcmd=c='" + loud + "',").c_str(), n + 1,
        a.loud.empty() ? a.gain : a.loud[0], std::lround(a.on * 1000.0), n + 1);
    files += " -i " + quoted(a.file);
    each += how.data();
    all += "[a" + std::to_string(++n) + "]";
  }
  std::string ending =
      std::filesystem::path(path).extension().generic_string();
  for (char& c : ending) c = (char)std::tolower((unsigned char)c);
  const bool usesH264 =
      ending != ".gif" && ending != ".apng" && ending != ".webp" &&
      ending != ".webm" && ending != ".png" && ending != ".jpg" &&
      ending != ".mov";
  const std::string h264 = usesH264 ? h264_encoder_here() : "",
                    webm = ending == ".webm" ? webm_encoder_here() : "",
                    webp = ending == ".webp" ? webp_encoder_here() : "",
                    hevc = ending == ".mov" && !said.alpha ? hevc_encoder_here()
                                                           : "";
  if (usesH264 && h264.empty()) {
    std::fprintf(stderr, "film: this ffmpeg lists no H.264 encoder\n");
    return false;
  }
  if (ending == ".mov" && !said.alpha && hevc.empty()) {
    std::fprintf(stderr, "film: this ffmpeg lists no HEVC encoder\n");
    return false;
  }
  if (ending == ".webm" && webm.empty()) {
    std::fprintf(stderr, "film: this ffmpeg lists no VP9/VP8 encoder\n");
    return false;
  }
  if (ending == ".webp" && webp.empty()) {
    std::fprintf(stderr, "film: this ffmpeg lists no WebP encoder\n");
    return false;
  }
  const int inputRate = said.rate > 0 ? said.rate : 60;
  const bool silent = ending == ".gif" || ending == ".webp" ||
                      ending == ".apng" || ending == ".png" ||
                      ending == ".jpg";
  const std::string opus = ending == ".webm" ? opus_encoder_here() : "";
  const std::string audioCodec =
      ending == ".webm"
          ? (" -c:a " + (opus.empty() ? std::string("vorbis -strict -2") : opus) +
             " -b:a 160k -t ")
          : " -c:a aac -b:a 160k -t ";
  const std::string sound =
      n && !silent
          ? files + " -filter_complex \"" + each + all +
                "amix=inputs=" + std::to_string(n) +
                ":normalize=0:duration=longest,alimiter[a]\" -map 0:v "
                "-map \"[a]\"" + audioCodec +
                std::to_string(frameCount / (double)inputRate)
          : "";
  const std::string scale = said.high > 0
                                ? "scale=-2:" + std::to_string(said.high) +
                                      ":flags=lanczos"
                                : "",
                    mbps = std::to_string(said.mbps) + "M";
  const std::string sized = scale.empty() || ending == ".gif"
                                ? ""
                                : " -vf " + quoted(scale),
                    sized709 =
                        " -vf " +
                        quoted(scale.empty()
                                   ? std::string(
                                         "scale=trunc(iw/2)*2:trunc(ih/2)*2:"
                                         "out_color_matrix=bt709:out_range=tv")
                                   : (scale +
                                      ":out_color_matrix=bt709:out_range=tv")),
                    rate = said.rate > 0 && ending != ".gif"
                               ? " -r " + std::to_string(said.rate)
                               : "";
  // Output arguments for each format. JPEG uses -q:v 2, which is nearly the
  // best quality.
  const std::string way =
      ending == ".gif"
          ? " -an -vf \"fps=15," + (scale.empty() ? "" : scale + ",") +
                "split[a][b];[a]palettegen[p];[b][p]paletteuse\" " +
                quoted(path)
      : ending == ".apng"
          ? " -an" + sized + rate + " -f apng -plays 0 -c:v apng " +
                quoted(path)
      : ending == ".webp"
          ? " -an" + sized + rate + " -c:v " + webp +
                " -lossless 0 -q:v 85 -loop 0 " + quoted(path)
      : ending == ".webm"
          ? sized + rate + " -c:v " + webm + " " +
                (said.mbps > 0.0 ? "-b:v " + mbps
                                 : std::string("-crf 24 -b:v 0")) +
                (said.alpha ? " -pix_fmt yuva420p -auto-alt-ref 0 "
                            : " -pix_fmt yuv420p ") +
                quoted(path)
      : ending == ".png" ? " -an" + sized + rate + " -c:v png " +
                               quoted(std::filesystem::path(path)
                                          .replace_extension()
                                          .generic_string() +
                                      "_%04d.png")
      : ending == ".jpg"
          ? " -an" + sized + rate + " -c:v mjpeg -q:v 2 -pix_fmt yuvj420p " +
                quoted(std::filesystem::path(path)
                           .replace_extension()
                           .generic_string() +
                       "_%04d.jpg")
      : ending == ".mov" && said.alpha
          // Transparency in ProRes 4444, ffmpeg's own encoder: the same on
          // every system, which HEVC with alpha is not (only Apple's
          // VideoToolbox writes it). QuickTime and Final Cut read it; -vendor
          // apl0 is how Apple's own files are marked. The file is larger than
          // HEVC's.
          ? sized + rate +
                " -c:v prores_ks -profile:v 4444 -pix_fmt yuva444p10le -vendor "
                "apl0 " +
                quoted(path)
          // HEVC and H.264 are tagged BT.709 (colorspace, primaries, transfer)
          // so YouTube / Bilibili do not shift the colours when they transcode
          // (UAT 215 / 376). Motolii's own stage draws in sRGB → BT.709
          // transfer is close enough that most players give the preview and the
          // exported file the same look.
          : ending == ".mov"
                // HEVC by the system's own encoder (base/video_encoder.h):
                // VideoToolbox's -q:v 65 on a Mac, a bit rate elsewhere.
                // MediaFoundation's own HEVC encoder is the graphics card's:
                // Windows has no software one unless the HEVC Video Extensions
                // are bought, and without -hw_encoding 1 ffmpeg takes that
                // missing one and fails. The card takes its frames as NV12
                // only, the same 4:2:0 as yuv420p with the two colours
                // interleaved.
                ? sized709 + rate + " -c:v " + hevc +
                      (hevc == "hevc_mf" ? " -hw_encoding 1 " : " ") +
                      (said.mbps > 0.0               ? "-b:v " + mbps
                       : hevc == "hevc_videotoolbox" ? std::string("-q:v 65")
                                                     : std::string("-b:v 8M")) +
                      (hevc == "hevc_mf" ? " -pix_fmt nv12"
                                         : " -pix_fmt yuv420p") +
                      " -tag:v hvc1 -color_range tv -colorspace bt709 "
                      "-color_primaries bt709 -color_trc bt709 -movflags "
                      "+faststart " +
                      quoted(path)
                // H.264 by whichever encoder the LGPL-only ffmpeg has
                // (base/video_encoder.h). On a Mac that is VideoToolbox, whose
                // -q:v 68 is within 1 VMAF point of libx264 -crf 17 (95.9
                // against 96.2 on 180 frames of a photo moving, 95.8
                // against 96.7 on one standing still; 2 points are not told
                // apart, ottverse.com's study of VMAF 95), in a file 0.7 to 2.8
                // times as large.
                : sized709 + rate + " -c:v " + h264 +
                      h264_quality(h264, said.mbps) +
                      "-g " + std::to_string(inputRate) +
                      " -pix_fmt yuv420p -color_range tv -colorspace bt709 "
                      "-color_primaries bt709 -color_trc bt709 -movflags "
                      "+faststart " +
                      quoted(path);
  const std::string cmd =
      "ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgba -s " +
      std::to_string(s.w) + "x" + std::to_string(s.h) + " -r " +
      std::to_string(inputRate) + " -i -" + sound + way;
  // If ffmpeg gives up, writing to it fails and is reported by the return value
  // instead of SIGPIPE ending this program.
#ifdef SIGPIPE
  std::signal(SIGPIPE, SIG_IGN);
#endif
  FILE* to = popen(cmd.c_str(), "w");
  if (!to) return false;
  // Filament keeps the alpha channel through post-processing only in
  // translucent mode (see View.h); restore and close pipe even if pose() throws.
  if (said.alpha) s.view->setBlendMode(View::BlendMode::TRANSLUCENT);
  struct FilmGuard {
    Stage& s;
    bool alpha;
    FILE*& pipe;
    ~FilmGuard() {
      if (alpha)
        s.view->setBlendMode(s.transparentStage ? View::BlendMode::TRANSLUCENT
                                                : View::BlendMode::OPAQUE);
      if (pipe) pclose(pipe), pipe = nullptr;
    }
  } filmGuard{s, said.alpha, to};
  // Async 4-slot frame writer overlaps CPU unpremultiply + 8.3 MB/frame ffmpeg
  // pipe writes with the GPU rendering the next frame (zero per-frame mallocs).
  struct AsyncPipeWriter {
    FILE* pipe = nullptr;
    bool alpha = false;
    size_t frameBytes = 0;
    std::mutex mu;
    std::condition_variable cvEmpty;
    std::condition_variable cvFull;
    std::deque<std::vector<uint8_t>> freeBufs;
    std::deque<std::vector<uint8_t>> readyBufs;
    bool stop = false;
    bool writeFailed = false;
    std::thread worker;

    AsyncPipeWriter(FILE* p, bool a, size_t bytes)
        : pipe(p), alpha(a), frameBytes(bytes) {
      for (int k = 0; k < 4; ++k) freeBufs.emplace_back(frameBytes);
      worker = std::thread([this]() { run(); });
    }

    void run() {
      for (;;) {
        std::vector<uint8_t> buf;
        {
          std::unique_lock<std::mutex> lk(mu);
          cvFull.wait(lk, [&]() { return stop || !readyBufs.empty(); });
          if (readyBufs.empty() && stop) break;
          buf = std::move(readyBufs.front());
          readyBufs.pop_front();
        }
        if (alpha) {
          for (size_t j = 0; j < buf.size(); j += 4) {
            if (const int a = buf[j + 3]; a > 0 && a < 255) {
              for (int c = 0; c < 3; ++c)
                buf[j + c] =
                    (uint8_t)std::min(255, (buf[j + c] * 255 + a / 2) / a);
            }
          }
        }
        const bool ok =
            std::fwrite(buf.data(), 1, buf.size(), pipe) == buf.size();
        {
          std::lock_guard<std::mutex> lk(mu);
          if (!ok) writeFailed = true;
          freeBufs.push_back(std::move(buf));
        }
        cvEmpty.notify_one();
        if (!ok) break;
      }
    }

    std::vector<uint8_t> acquire(bool* failedOut) {
      std::unique_lock<std::mutex> lk(mu);
      cvEmpty.wait(lk, [&]() { return writeFailed || !freeBufs.empty(); });
      if (writeFailed) {
        if (failedOut) *failedOut = true;
        return {};
      }
      std::vector<uint8_t> buf = std::move(freeBufs.front());
      freeBufs.pop_front();
      return buf;
    }

    void submit(std::vector<uint8_t>&& buf) {
      {
        std::lock_guard<std::mutex> lk(mu);
        readyBufs.push_back(std::move(buf));
      }
      cvFull.notify_one();
    }

    void recycle(std::vector<uint8_t>&& buf) {
      if (buf.empty()) return;
      {
        std::lock_guard<std::mutex> lk(mu);
        freeBufs.push_back(std::move(buf));
      }
      cvEmpty.notify_one();
    }

    bool finish() {
      {
        std::lock_guard<std::mutex> lk(mu);
        stop = true;
      }
      cvFull.notify_all();
      if (worker.joinable()) worker.join();
      return !writeFailed;
    }

    ~AsyncPipeWriter() { finish(); }
  };

  const size_t frameBytes = (size_t)s.w * s.h * 4;
  AsyncPipeWriter writer(to, said.alpha, frameBytes);
  s.by_clock = false;
  const int samples = std::max(1, said.blur);
  std::vector<uint32_t> sum(samples > 1 ? frameBytes : 0);
  bool cancelled = false;
  bool pipeFailed = false;
  for (int i = 0; i < frameCount && !cancelled && !pipeFailed; ++i) {
    std::vector<uint8_t> pic = writer.acquire(&pipeFailed);
    if (pipeFailed) break;
    // Smart-render fast path: reuse a full-resolution RGBA8 frame already on
    // RAM/SSD without evaluating the document or invoking the GPU.
    if (samples == 1 && said.readCached && said.readCached(i, pic)) {
      if (said.tickOnly && said.tickOnly((double)i / frameCount)) {
        cancelled = true;
        writer.recycle(std::move(pic));
        break;
      }
      writer.submit(std::move(pic));
      continue;
    }
    if (samples > 1) std::fill(sum.begin(), sum.end(), 0u);
    for (int k = 0; k < samples; ++k) {
      // Time of this sample: the frame itself, or one of several around it for
      // motion blur.
      const double at =
          samples > 1 ? std::max(0.0, i + 0.5 * ((k + 0.5) / samples - 0.5))
                      : (double)i;
      if (pose) {
        if (pose(at / frameCount)) {
          cancelled = true;
          break;
        }
      } else {
        time_is(s, at / (double)inputRate);
      }
      draw(s, &pic);
      if (samples > 1)
        for (size_t j = 0; j < pic.size(); ++j) sum[j] += pic[j];
    }
    if (cancelled) {
      writer.recycle(std::move(pic));
      break;
    }
    if (samples > 1)
      for (size_t j = 0; j < pic.size(); ++j)
        pic[j] = (uint8_t)((sum[j] + samples / 2) / samples);
    else if (said.storeCached)
      said.storeCached(i, pic);
    writer.submit(std::move(pic));
  }
  const bool writeOk = writer.finish();
  FILE* closePipe = to;
  to = nullptr;
  const bool ok = pclose(closePipe) == 0 && writeOk && !cancelled;
  // Cancellation: the partial file on disk is not useful, so it is removed.
  if (cancelled) std::remove(path);
  return ok;
}

}  // namespace motolii
