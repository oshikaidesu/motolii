#include "stage/render/render_draw.h"

#include <filament/Camera.h>
#include <filament/Color.h>
#include <filament/ColorGrading.h>
#include <filament/Engine.h>
#include <filament/IndirectLight.h>
#include <filament/InstanceBuffer.h>
#include <filament/LightManager.h>
#include <filament/RenderableManager.h>
#include <filament/Scene.h>
#include <filament/Skybox.h>
#include <filament/ToneMapper.h>
#include <filament/TransformManager.h>
#include <filament/View.h>
#include <ktxreader/Ktx1Reader.h>
#include <math/mat4.h>
#include <utils/EntityManager.h>
#include <viewer/Settings.h>

#include <algorithm>
#include <atomic>
#include <chrono>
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

#include "base/pixel_alpha.h"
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
  std::vector<Stage::Sound> soundList;
  if (said.hasSounds) {
    soundList = said.sounds;
  } else {
    for (const auto& [who, tells] : s.sounding) soundList.push_back(tells());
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
          : (ending == ".mov" && said.alpha)
                ? " -c:a pcm_s16le -t "
                : " -c:a aac -b:a 160k -t ";
  // Declared before FilmGuard so the temp WAV is deleted only after ffmpeg exits.
  struct TempWavGuard {
    std::string path;
    ~TempWavGuard() {
      if (!path.empty()) {
        std::error_code ec;
        std::filesystem::remove(path, ec);
      }
    }
  } tempWav;
  std::string sound;
  if (!soundList.empty() && !silent && said.render_audio) {
    static std::atomic<uint64_t> audioSeq{0};
    const uint64_t seq = audioSeq.fetch_add(1, std::memory_order_relaxed);
    const auto ticks =
        std::chrono::steady_clock::now().time_since_epoch().count();
    tempWav.path = (std::filesystem::temp_directory_path() /
                    ("motolii_export_audio_" + std::to_string(ticks) + "_" +
                     std::to_string(seq) + ".wav"))
                       .generic_string();
    const double durationSec = frameCount / (double)inputRate;
    if (said.render_audio(soundList, durationSec, tempWav.path)) {
      sound = " -i " + quoted(tempWav.path) + " -map 0:v -map 1:a" +
              audioCodec + std::to_string(durationSec);
    }
  }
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
  const int gifFps = said.rate > 0 ? std::clamp(said.rate, 1, 50) : 15;
  const std::string gifPalette =
      said.alpha
          ? "split[a][b];[a]palettegen=reserve_transparent=1[p];[b][p]paletteuse=alpha_threshold=128\" "
          : "split[a][b];[a]palettegen[p];[b][p]paletteuse\" ";
  // Output arguments for each format. JPEG uses -q:v 2, which is nearly the
  // best quality.
  const std::string way =
      ending == ".gif"
          ? " -an -vf \"fps=" + std::to_string(gifFps) + "," +
                (scale.empty() ? "" : scale + ",") + gifPalette + quoted(path)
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
  // translucent mode (see View.h); force OPAQUE when !said.alpha so editor
  // transparent preview cannot leak into opaque exports, and always restore.
  const View::BlendMode wasBlend = s.view->getBlendMode();
  s.view->setBlendMode(said.alpha ? View::BlendMode::TRANSLUCENT
                                  : View::BlendMode::OPAQUE);
  struct FilmGuard {
    Stage& s;
    View::BlendMode wasBlend;
    FILE*& pipe;
    ~FilmGuard() {
      s.view->setBlendMode(wasBlend);
      if (pipe) pclose(pipe), pipe = nullptr;
    }
  } filmGuard{s, wasBlend, to};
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
        if (alpha) unpremultiply_rgba8(buf.data(), buf.size());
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

namespace {
const filament::ToneMapper* stage_tone_mapper_by_name(const std::string& name) {
  static filament::PBRNeutralToneMapper pbrNeutral;
  static filament::AgxToneMapper agxNone(
      filament::AgxToneMapper::AgxLook::NONE);
  static filament::AgxToneMapper agxPunchy(
      filament::AgxToneMapper::AgxLook::PUNCHY);
  static filament::ACESToneMapper aces;
  static filament::LinearToneMapper linear;
  if (name == "linear") return &linear;
  if (name == "agx") return &agxNone;
  if (name == "agx_punchy") return &agxPunchy;
  if (name == "aces") return &aces;
  return &pbrNeutral;
}
}  // namespace

void stage_set_dynamic_resolution(Stage& s, float scale) {
  if (!s.view) return;
  View::DynamicResolutionOptions o;
  o.enabled = scale < 1.f;
  o.minScale = o.maxScale = filament::math::float2{scale};
  o.quality = filament::QualityLevel::MEDIUM;
  s.view->setDynamicResolutionOptions(o);
}

void stage_init_default_view(Stage& s, int wide, int high) {
  if (!s.camera || !s.view || !s.engine) return;
  s.camera->lookAt({0.f, 0.f, 6.f}, {0.f, 0.f, 0.f}, {0, 1, 0});
  s.camera->setProjection(30.0, double(wide) / double(high), 0.05, 60.0,
                          filament::Camera::Fov::VERTICAL);
  s.view->setAmbientOcclusionOptions({.enabled = true});
  s.view->setScreenSpaceRefractionEnabled(false);
  static filament::LinearToneMapper as_it_is;
  s.view_grading = filament::ColorGrading::Builder()
                       .toneMapper(&as_it_is)
                       .build(*s.engine);
  s.view->setColorGrading(s.view_grading);
}

bool stage_apply_color_grading(Stage& s, const std::string& toneName,
                               const std::vector<std::string>& viewerJson) {
  const bool theirs = std::any_of(
      viewerJson.begin(), viewerJson.end(), [](const std::string& t) {
        return t.find("\"colorGrading\"") != std::string::npos;
      });
  bool isPbrNeutral = !theirs && toneName == "pbr_neutral";
  filament::viewer::Settings parsedGrade;
  if (theirs) {
    filament::viewer::JsonSerializer read;
    for (const std::string& t : viewerJson)
      read.readJson(t.c_str(), t.size(), &parsedGrade);
    isPbrNeutral = parsedGrade.view.colorGrading.toneMapping ==
                   filament::viewer::ToneMapping::PBR_NEUTRAL;
  }
  filament::ColorGrading* was = s.view_grading;
  filament::ColorGrading* now =
      theirs
          ? filament::viewer::createColorGrading(parsedGrade.view.colorGrading,
                                                 s.engine)
          : filament::ColorGrading::Builder()
                .quality(filament::ColorGrading::QualityLevel::ULTRA)
                .toneMapper(stage_tone_mapper_by_name(toneName))
                .build(*s.engine);
  s.view->setColorGrading(now);
  s.view_grading = now;
  if (was) s.engine->destroy(was);
  return isPbrNeutral;
}

void stage_apply_view_json(filament::View* view,
                           const std::vector<std::string>& viewerJson,
                           bool* shadowOverride, bool* dofOverride) {
  if (!view || viewerJson.empty()) return;
  filament::viewer::Settings in;
  in.view.antiAliasing = view->getAntiAliasing();
  in.view.dithering = view->getDithering();
  in.view.shadowType = view->getShadowType();
  in.view.bloom = view->getBloomOptions();
  in.view.vignette = view->getVignetteOptions();
  in.view.fog = view->getFogOptions();
  in.view.ssao = view->getAmbientOcclusionOptions();
  in.view.screenSpaceReflections = view->getScreenSpaceReflectionsOptions();
  in.view.dof = view->getDepthOfFieldOptions();
  in.view.taa = view->getTemporalAntiAliasingOptions();
  in.view.msaa = view->getMultiSampleAntiAliasingOptions();
  in.view.vsmShadowOptions = view->getVsmShadowOptions();
  in.view.guardBand = view->getGuardBandOptions();
  in.view.renderQuality = view->getRenderQuality();
  filament::viewer::JsonSerializer read;
  for (const std::string& t : viewerJson) {
    read.readJson(t.c_str(), t.size(), &in);
    if (shadowOverride && t.find("\"shadowType\"") != std::string::npos)
      *shadowOverride = true;
    if (dofOverride && t.find("\"dof\"") != std::string::npos)
      *dofOverride = true;
  }
  view->setAntiAliasing(in.view.antiAliasing);
  view->setDithering(in.view.dithering);
  view->setShadowType(in.view.shadowType);
  view->setBloomOptions(in.view.bloom);
  view->setVignetteOptions(in.view.vignette);
  view->setFogOptions(in.view.fog);
  view->setAmbientOcclusionOptions(in.view.ssao);
  view->setScreenSpaceReflectionsOptions(in.view.screenSpaceReflections);
  view->setDepthOfFieldOptions(in.view.dof);
  view->setTemporalAntiAliasingOptions(in.view.taa);
  view->setMultiSampleAntiAliasingOptions(in.view.msaa);
  view->setVsmShadowOptions(in.view.vsmShadowOptions);
  view->setGuardBandOptions(in.view.guardBand);
  view->setRenderQuality(in.view.renderQuality);
}

filament::ColorGrading* stage_build_linear_grading(
    Stage& s, const std::string& toneName,
    const std::vector<std::string>& viewerJson, bool hasJsonGrade) {
  using namespace filament::color;
  if (hasJsonGrade) {
    filament::viewer::Settings in;
    filament::viewer::JsonSerializer read;
    for (const std::string& t : viewerJson)
      read.readJson(t.c_str(), t.size(), &in);
    in.view.colorGrading.colorspace = Rec709 - Linear - D65;
    return filament::viewer::createColorGrading(in.view.colorGrading, s.engine);
  }
  return filament::ColorGrading::Builder()
      .quality(filament::ColorGrading::QualityLevel::HIGH)
      .toneMapper(stage_tone_mapper_by_name(toneName))
      .outputColorSpace(Rec709 - Linear - D65)
      .build(*s.engine);
}

void stage_apply_view_options(Stage& s,
                              const std::vector<std::string>& viewerJson) {
  if (!s.view) return;
  View::AmbientOcclusionOptions defaultAo{};
  defaultAo.enabled = true;
  defaultAo.aoType = View::AmbientOcclusionOptions::AmbientOcclusionType::GTAO;
  defaultAo.quality = View::QualityLevel::MEDIUM;
  defaultAo.lowPassFilter = View::QualityLevel::HIGH;
  defaultAo.bentNormals = true;
  defaultAo.radius = 0.35f;
  defaultAo.intensity = 0.85f;
  defaultAo.power = 1.1f;
  s.view->setBloomOptions({}), s.view->setVignetteOptions({}),
      s.view->setFogOptions({}), s.view->setAmbientOcclusionOptions(defaultAo),
      s.view->setScreenSpaceReflectionsOptions({}),
      s.view->setTemporalAntiAliasingOptions({}),
      s.view->setGuardBandOptions({});
  s.view->setAntiAliasing(View::AntiAliasing::NONE);
  s.view->setDithering(View::Dithering::TEMPORAL);
  auto many = s.view->getMultiSampleAntiAliasingOptions();
  many.enabled = true;
  many.sampleCount = 4;
  s.view->setMultiSampleAntiAliasingOptions(many);
  s.viewerShadowOverride = false;
  s.viewerDofOverride = false;
  stage_apply_view_json(s.view, viewerJson, &s.viewerShadowOverride,
                        &s.viewerDofOverride);
}

// Deduplicated light channel & color helpers.
namespace {
void apply_light_channels(filament::LightManager& lm,
                          filament::LightManager::Instance inst, int group) {
  const int g = std::clamp(group, 0, 7);
  lm.setLightChannel(inst, 0, g == 0);
  for (unsigned ch = 1; ch <= 7; ++ch) lm.setLightChannel(inst, ch, (int)ch == g);
}
filament::math::float3 light_linear_color(const StageLightState& st) {
  return st.colorLinear
             ? st.color
             : filament::Color::toLinear<filament::ACCURATE>(
                   filament::sRGBColor{st.color});
}
float light_bulb_radius(bool isSun, float softness) {
  return softness > 0.f ? (isSun ? 0.05f * softness : 0.5f * softness) : -1.f;
}
}  // namespace

utils::Entity stage_create_light(Stage& s, const StageLightState& st) {
  using filament::LightManager;
  const utils::Entity e = utils::EntityManager::get().create();
  const auto ltype = st.type == StageLightType::Sun    ? LightManager::Type::SUN
                     : st.type == StageLightType::Spot ? LightManager::Type::FOCUSED_SPOT
                                                       : LightManager::Type::POINT;
  LightManager::ShadowOptions shade;
  shade.mapSize = 2048;
  shade.screenSpaceContactShadows = st.contactShadows;
  if (st.shadowSoftness > 0.f)
    shade.shadowBulbRadius =
        light_bulb_radius(st.type == StageLightType::Sun, st.shadowSoftness);
  auto builder = LightManager::Builder(ltype)
                     .color(light_linear_color(st))
                     .castShadows(st.castShadows)
                     .shadowOptions(shade);
  if (st.type != StageLightType::Sun) builder.falloff(st.falloff);
  builder.build(*s.engine, e);
  auto& lights = s.engine->getLightManager();
  apply_light_channels(lights, lights.getInstance(e), st.lightGroup);
  return e;
}

void stage_update_light(Stage& s, utils::Entity e, const StageLightState& st) {
  using filament::LightManager;
  auto& lights = s.engine->getLightManager();
  const auto it = lights.getInstance(e);
  if (!it) return;
  lights.setPosition(it, st.position);
  lights.setDirection(it, st.direction);
  lights.setColor(it, light_linear_color(st));
  const auto ltype = lights.getType(it);
  const bool isSun = ltype == LightManager::Type::SUN;
  if (isSun) {
    lights.setIntensity(it, 42000.f * st.intensity);
    lights.setSunAngularRadius(it, st.sunAngularDeg / 2.f);
    lights.setSunHaloSize(it, st.sunHalo);
  } else {
    lights.setIntensityCandela(it, 42000.f * 36.f * st.intensity);
    lights.setFalloff(it, st.falloff);
  }
  if (lights.isShadowCaster(it) != st.castShadows)
    lights.setShadowCaster(it, st.castShadows);
  const float bulb = light_bulb_radius(isSun, st.shadowSoftness);
  const auto& curShade = lights.getShadowOptions(it);
  if (curShade.screenSpaceContactShadows != st.contactShadows ||
      std::fabs(curShade.shadowBulbRadius - bulb) > 1e-4f) {
    auto nextShade = curShade;
    nextShade.mapSize = 2048;
    nextShade.screenSpaceContactShadows = st.contactShadows;
    nextShade.shadowBulbRadius = bulb;
    lights.setShadowOptions(it, nextShade);
  }
  apply_light_channels(lights, it, st.lightGroup);
  if (ltype == LightManager::Type::FOCUSED_SPOT) {
    const float cone = st.spotConeDeg * TAU / 360.f;
    lights.setSpotLightCone(it, 0.8f * cone, cone);
  }
}

void stage_sync_scene_lights(Stage& s, filament::Scene* dst,
                             filament::IndirectLight* ownIbl,
                             bool shareLights) {
  if (!dst) return;
  auto& lm = s.engine->getLightManager();
  dst->setIndirectLight(ownIbl ? ownIbl : s.scene->getIndirectLight());
  std::vector<utils::Entity> stageLights, existing;
  s.scene->forEach([&](utils::Entity e) {
    if (lm.hasComponent(e)) stageLights.push_back(e);
  });
  dst->forEach([&](utils::Entity e) {
    if (lm.hasComponent(e)) existing.push_back(e);
  });
  for (utils::Entity le : existing) {
    const bool keep =
        shareLights &&
        std::find(stageLights.begin(), stageLights.end(), le) !=
            stageLights.end();
    if (!keep) dst->remove(le);
  }
  if (shareLights) {
    for (utils::Entity le : stageLights)
      if (!dst->hasEntity(le)) dst->addEntity(le);
  }
}

void stage_copy_scene_lights(Stage& s, filament::Scene* into) {
  auto& lm = s.engine->getLightManager();
  s.scene->forEach([&](utils::Entity e) {
    if (lm.hasComponent(e)) into->addEntity(e);
  });
}

filament::Skybox* stage_create_ktx_skybox(Stage& s, const uint8_t* data,
                                          uint32_t size, float intensity,
                                          bool showSun) {
  if (!data || !size || !s.engine) return nullptr;
  auto* bundle = new image::Ktx1Bundle(data, size);
  if (auto* tex =
          ktxreader::Ktx1Reader::createTexture(s.engine, bundle, false)) {
    return filament::Skybox::Builder()
        .environment(tex)
        .intensity(intensity)
        .showSun(showSun)
        .build(*s.engine);
  }
  delete bundle;
  return nullptr;
}

void stage_set_scene_skybox(Stage& s, filament::Skybox* sky) {
  if (sky) sky->setLayerMask(0xFF, 0x01);
  if (s.scene) s.scene->setSkybox(sky);
}

float stage_indirect_light_intensity(const Stage& s) {
  return (s.scene && s.scene->getIndirectLight())
             ? s.scene->getIndirectLight()->getIntensity()
             : 0.f;
}

void stage_set_indirect_light_params(Stage& s, float intensity,
                                     float rotateRad) {
  if (auto* ibl = s.scene ? s.scene->getIndirectLight() : nullptr) {
    ibl->setIntensity(intensity);
    ibl->setRotation(filament::math::mat3f::rotation(
        rotateRad, filament::math::float3{0, 1, 0}));
  }
}

void stage_set_backdrop_order(Stage& s, const Mesh* bm) {
  auto& rm = s.engine->getRenderableManager();
  for (const Stage::Renderable& made : s.renderables)
    if (made.of == bm) {
      const auto inst = rm.getInstance(made.thing);
      rm.setPriority(inst, 0);
      rm.setChannel(inst, 0);
    }
}

}  // namespace motolii
