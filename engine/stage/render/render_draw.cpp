// Stage transform updates, video/image export, view options, lights, and skybox.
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
#include <utils/EntityManager.h>
#include <viewer/Settings.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <csignal>
#include <cstdio>
#include <deque>
#include <filesystem>
#include <initializer_list>
#include <mutex>
#include <string_view>
#include <thread>

#include "base/pixel_alpha.h"
#include "base/posix.h"
#include "base/video_encoder.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::View;
using filament::math::mat4f;

namespace {

bool is_one_of(std::string_view v, std::initializer_list<std::string_view> list) {
  return std::find(list.begin(), list.end(), v) != list.end();
}

// 4-slot async writer overlaps CPU unpremultiply + pipe write with GPU rendering.
struct AsyncPipeWriter {
  FILE* pipe = nullptr;
  bool alpha = false, stop = false, failed = false;
  std::mutex mu;
  std::condition_variable cvFree, cvReady;
  std::deque<std::vector<uint8_t>> freeBufs, readyBufs;
  std::thread worker;

  AsyncPipeWriter(FILE* p, bool a, size_t bytes) : pipe(p), alpha(a) {
    for (int k = 0; k < 4; ++k) freeBufs.emplace_back(bytes);
    worker = std::thread([this] { run(); });
  }
  ~AsyncPipeWriter() { finish(); }
  void push(std::deque<std::vector<uint8_t>>& q, std::condition_variable& cv,
            std::vector<uint8_t>&& buf) {
    { std::lock_guard lk(mu); q.push_back(std::move(buf)); }
    cv.notify_one();
  }
  void run() {
    for (;;) {
      std::vector<uint8_t> buf;
      {
        std::unique_lock lk(mu);
        cvReady.wait(lk, [&] { return stop || !readyBufs.empty(); });
        if (readyBufs.empty() && stop) break;
        buf = std::move(readyBufs.front());
        readyBufs.pop_front();
      }
      if (alpha) unpremultiply_rgba8(buf.data(), buf.size());
      const bool ok = std::fwrite(buf.data(), 1, buf.size(), pipe) == buf.size();
      {
        std::lock_guard lk(mu);
        if (!ok) failed = true;
        freeBufs.push_back(std::move(buf));
      }
      cvFree.notify_one();
      if (!ok) break;
    }
  }
  std::vector<uint8_t> acquire(bool* failedOut) {
    std::unique_lock lk(mu);
    cvFree.wait(lk, [&] { return failed || !freeBufs.empty(); });
    if (failed) { if (failedOut) *failedOut = true; return {}; }
    auto buf = std::move(freeBufs.front());
    freeBufs.pop_front();
    return buf;
  }
  void submit(std::vector<uint8_t>&& b) { push(readyBufs, cvReady, std::move(b)); }
  void recycle(std::vector<uint8_t>&& b) {
    if (!b.empty()) push(freeBufs, cvFree, std::move(b));
  }
  bool finish() {
    { std::lock_guard lk(mu); stop = true; }
    cvReady.notify_all();
    if (worker.joinable()) worker.join();
    return !failed;
  }
};

std::string require_enc(std::string enc, const char* label) {
  if (enc.empty()) std::fprintf(stderr, "film: this ffmpeg lists no %s encoder\n", label);
  return enc;
}

std::string format_rate(double r) {
  char buf[32];
  std::snprintf(buf, sizeof buf, "%.6g", r);
  return buf;
}

std::string build_film_way(std::string_view ending, const char* path,
                           const FilmWay& said, double inputRate) {
  auto& q = shell_quoted;
  const std::string scale =
      said.high > 0 ? "scale=-2:" + std::to_string(said.high) + ":flags=lanczos" : "";
  const std::string mbps = std::to_string(said.mbps) + "M";
  const std::string rateArg =
      said.rate > 0.0 ? " -r " + format_rate(said.rate) : "";
  const std::string sr =
      (scale.empty() || ending == ".gif" ? "" : " -vf " + q(scale)) +
      (ending != ".gif" ? rateArg : "");
  const std::string anSr = " -an" + sr;
  const std::string stem =
      std::filesystem::path(path).replace_extension().generic_string();
  if (ending == ".gif") {
    const double fps = said.rate > 0.0 ? std::clamp(said.rate, 1.0, 50.0) : 15.0;
    const char* pal =
        said.alpha
            ? "split[a][b];[a]palettegen=reserve_transparent=1[p];[b][p]paletteuse=alpha_threshold=128\" "
            : "split[a][b];[a]palettegen[p];[b][p]paletteuse\" ";
    return " -an -vf \"fps=" + format_rate(fps) + "," +
           (scale.empty() ? "" : scale + ",") + pal + q(path);
  }
  if (ending == ".apng") return anSr + " -f apng -plays 0 -c:v apng " + q(path);
  if (ending == ".png") return anSr + " -c:v png " + q(stem + "_%04d.png");
  if (ending == ".jpg")
    return anSr + " -c:v mjpeg -q:v 2 -pix_fmt yuvj420p " + q(stem + "_%04d.jpg");
  if (ending == ".webp") {
    const std::string webp = require_enc(webp_encoder_here(), "WebP");
    return webp.empty() ? "" : anSr + " -c:v " + webp + " -lossless 0 -q:v 85 -loop 0 " + q(path);
  }
  // Tag all YUV video outputs as BT.709 so transcoders and players preserve preview colors.
  const std::string sr709 =
      " -vf " + q(scale.empty() ? std::string("scale=trunc(iw/2)*2:trunc(ih/2)*2:"
                                              "out_color_matrix=bt709:out_range=tv")
                                : (scale + ":out_color_matrix=bt709:out_range=tv")) +
      rateArg;
  constexpr const char* kBt709Color =
      " -color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709 ";
  constexpr const char* kBt709Tags =
      " -color_range tv -colorspace bt709 -color_primaries bt709 "
      "-color_trc bt709 -movflags +faststart ";
  if (ending == ".webm") {
    const std::string webm = require_enc(webm_encoder_here(), "VP9/VP8");
    if (webm.empty()) return {};
    return sr709 + " -c:v " + webm + " " +
           (said.mbps > 0.0 ? "-b:v " + mbps : std::string("-crf 24 -b:v 0")) +
           (said.alpha ? " -pix_fmt yuva420p -auto-alt-ref 0" : " -pix_fmt yuv420p") +
           kBt709Color + q(path);
  }
  if (ending == ".mov" && said.alpha)
    // ProRes 4444 preserves alpha cross-platform; -vendor apl0 matches Apple players.
    return sr709 + " -c:v prores_ks -profile:v 4444 -pix_fmt yuva444p10le -vendor apl0" +
           kBt709Tags + q(path);
  if (ending == ".mov") {
    const std::string hevc = require_enc(hevc_encoder_here(), "HEVC");
    if (hevc.empty()) return {};
    return sr709 + " -c:v " + hevc + (hevc == "hevc_mf" ? " -hw_encoding 1 " : " ") +
           (said.mbps > 0.0 ? "-b:v " + mbps
            : hevc == "hevc_videotoolbox" ? std::string("-q:v 65") : std::string("-b:v 8M")) +
           (hevc == "hevc_mf" ? " -pix_fmt nv12" : " -pix_fmt yuv420p") +
           " -tag:v hvc1" + kBt709Tags + q(path);
  }
  const std::string h264 = require_enc(h264_encoder_here(), "H.264");
  if (h264.empty()) return {};
  return sr709 + " -c:v " + h264 + h264_quality(h264, said.mbps) + "-g " +
         std::to_string(std::max(1, (int)std::lround(inputRate))) +
         " -pix_fmt yuv420p" + kBt709Tags + q(path);
}

const filament::ToneMapper* tone_mapper_by_name(std::string_view name) {
  static filament::PBRNeutralToneMapper pbrNeutral;
  static filament::AgxToneMapper agxNone(filament::AgxToneMapper::AgxLook::NONE),
      agxPunchy(filament::AgxToneMapper::AgxLook::PUNCHY);
  static filament::ACESToneMapper aces;
  static filament::LinearToneMapper linear;
  if (name == "linear") return &linear;
  if (name == "agx") return &agxNone;
  if (name == "agx_punchy") return &agxPunchy;
  if (name == "aces") return &aces;
  return &pbrNeutral;
}

filament::viewer::Settings parse_viewer_json(const std::vector<std::string>& json) {
  filament::viewer::Settings out;
  filament::viewer::JsonSerializer read;
  for (const std::string& t : json) read.readJson(t.c_str(), t.size(), &out);
  return out;
}

void apply_light_channels(filament::LightManager& lm,
                          filament::LightManager::Instance inst, int group) {
  const int g = std::clamp(group, 0, 7);
  for (unsigned ch = 0; ch <= 7; ++ch) lm.setLightChannel(inst, ch, (int)ch == g);
}

filament::math::float3 light_linear_color(const StageLightState& st) {
  return st.colorLinear ? st.color
                        : filament::Color::toLinear<filament::ACCURATE>(
                              filament::sRGBColor{st.color});
}

float light_bulb_radius(bool isSun, float softness) {
  return softness > 0.f ? (isSun ? 0.05f * softness : 0.5f * softness) : -1.f;
}

template <class Fn>
void for_each_light(filament::LightManager& lm, filament::Scene* sc, Fn&& fn) {
  sc->forEach([&](utils::Entity e) { if (lm.hasComponent(e)) fn(e); });
}

}  // namespace

void move(Stage& s, const Mesh* m,
          const std::function<mat4f(int, const mat4f&)>& to, const mat4f* eye) {
  auto& tm = s.engine->getTransformManager();
  for (size_t idx : stage_renderables_for(s, m)) {
    const Stage::Renderable& d = s.renderables[idx];
    if (!d.many) {
      tm.setTransform(tm.getInstance(d.thing), to(d.nth, d.place));
      continue;
    }
    std::vector<mat4f> all((size_t)d.count);
    for (int k = 0; k < d.count; ++k) all[(size_t)k] = to(d.nth + k, d.place);
    if (eye)
      std::stable_sort(all.begin(), all.end(), [eye](const mat4f& a, const mat4f& b) {
        return (*eye * a[3]).z < (*eye * b[3]).z;
      });
    d.many->setLocalTransforms(all.data(), all.size());
  }
}

bool film(Stage& s, const char* path, int frameCount,
          const std::function<bool(double)>& pose, const FilmWay& said) {
  std::vector<Stage::Sound> soundList;
  if (said.hasSounds) soundList = said.sounds;
  else for (const auto& [who, tells] : s.sounding) soundList.push_back(tells());
  std::string ending = std::filesystem::path(path).extension().generic_string();
  for (char& c : ending) c = (char)std::tolower((unsigned char)c);
  const double inputRate = said.rate > 0.0 ? said.rate : 60.0;
  const std::string way = build_film_way(ending, path, said, inputRate);
  if (way.empty()) return false;
  // Declared before FilmGuard so the temp WAV is deleted only after ffmpeg exits.
  struct TempWavGuard {
    std::string path;
    ~TempWavGuard() {
      std::error_code ec;
      if (!path.empty()) std::filesystem::remove(path, ec);
    }
  } tempWav;
  std::string sound;
  if (!soundList.empty() &&
      !is_one_of(ending, {".gif", ".webp", ".apng", ".png", ".jpg"}) &&
      said.render_audio) {
    const std::string opus = ending == ".webm" ? opus_encoder_here() : "";
    const std::string audioCodec =
        ending == ".webm"
            ? (" -c:a " + (opus.empty() ? std::string("vorbis -strict -2") : opus) +
               " -b:a 160k -t ")
            : (ending == ".mov" && said.alpha) ? " -c:a pcm_s16le -t "
                                               : " -c:a aac -b:a 160k -t ";
    static std::atomic<uint64_t> audioSeq{0};
    const auto ticks = std::chrono::steady_clock::now().time_since_epoch().count();
    tempWav.path = (std::filesystem::temp_directory_path() /
                    ("motolii_export_audio_" + std::to_string(ticks) + "_" +
                     std::to_string(audioSeq.fetch_add(1, std::memory_order_relaxed)) +
                     ".wav"))
                       .generic_string();
    const double durationSec = frameCount / inputRate;
    if (said.render_audio(soundList, durationSec, tempWav.path))
      sound = " -i " + shell_quoted(tempWav.path) + " -map 0:v -map 1:a" +
              audioCodec + std::to_string(durationSec);
  }
  const std::string cmd =
      "ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgba -s " +
      std::to_string(s.w) + "x" + std::to_string(s.h) + " -r " +
      format_rate(inputRate) + " -i -" + sound + way;
  // Ignore SIGPIPE so a failed ffmpeg exits cleanly via fwrite return value.
#ifdef SIGPIPE
  std::signal(SIGPIPE, SIG_IGN);
#endif
  FILE* to = popen(cmd.c_str(), "w");
  if (!to) return false;
  // Match blend mode to said.alpha so preview transparency cannot leak into opaque exports.
  const View::BlendMode wasBlend = s.view->getBlendMode();
  s.view->setBlendMode(said.alpha ? View::BlendMode::TRANSLUCENT : View::BlendMode::OPAQUE);
  struct FilmGuard {
    Stage& s;
    View::BlendMode wasBlend;
    FILE*& pipe;
    ~FilmGuard() {
      s.view->setBlendMode(wasBlend);
      if (pipe) pclose(pipe), pipe = nullptr;
    }
  } filmGuard{s, wasBlend, to};

  const size_t frameBytes = (size_t)s.w * s.h * 4;
  AsyncPipeWriter writer(to, said.alpha, frameBytes);
  s.by_clock = false;
  const int samples = std::max(1, said.blur);
  std::vector<uint32_t> sum(samples > 1 ? frameBytes : 0);
  bool cancelled = false, pipeFailed = false;
  for (int i = 0; i < frameCount && !cancelled && !pipeFailed; ++i) {
    std::vector<uint8_t> pic = writer.acquire(&pipeFailed);
    if (pipeFailed) break;
    // Smart-render fast path: reuse cached RGBA8 frame without GPU evaluation.
    if (samples == 1 && said.readCached && said.readCached(i, pic)) {
      if (said.tickOnly && said.tickOnly((double)i / frameCount)) {
        cancelled = true, writer.recycle(std::move(pic));
        break;
      }
      writer.submit(std::move(pic));
      continue;
    }
    if (samples > 1) std::fill(sum.begin(), sum.end(), 0u);
    for (int k = 0; k < samples; ++k) {
      const double at =
          samples > 1 ? std::max(0.0, i + 0.5 * ((k + 0.5) / samples - 0.5)) : (double)i;
      if (pose) {
        if (pose(at / frameCount)) { cancelled = true; break; }
      } else {
        time_is(s, at / (double)inputRate);
      }
      draw(s, &pic);
      if (samples > 1)
        for (size_t j = 0; j < pic.size(); ++j) sum[j] += pic[j];
    }
    if (cancelled) { writer.recycle(std::move(pic)); break; }
    if (samples > 1)
      for (size_t j = 0; j < pic.size(); ++j)
        pic[j] = (uint8_t)((sum[j] + samples / 2) / samples);
    else if (said.storeCached)
      said.storeCached(i, pic);
    writer.submit(std::move(pic));
  }
  const bool writeOk = writer.finish();
  const bool ok = pclose(std::exchange(to, nullptr)) == 0 && writeOk && !cancelled;
  if (cancelled) std::remove(path);
  return ok;
}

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
  s.view_grading =
      filament::ColorGrading::Builder().toneMapper(&as_it_is).build(*s.engine);
  s.view->setColorGrading(s.view_grading);
}

bool stage_apply_color_grading(Stage& s, const std::string& toneName,
                               const std::vector<std::string>& viewerJson) {
  const bool theirs = std::any_of(viewerJson.begin(), viewerJson.end(), [](const auto& t) {
    return t.find("\"colorGrading\"") != std::string::npos;
  });
  const auto parsed = theirs ? parse_viewer_json(viewerJson) : filament::viewer::Settings{};
  auto* now = theirs ? filament::viewer::createColorGrading(parsed.view.colorGrading, s.engine)
                     : filament::ColorGrading::Builder()
                           .quality(filament::ColorGrading::QualityLevel::ULTRA)
                           .toneMapper(tone_mapper_by_name(toneName))
                           .build(*s.engine);
  s.view->setColorGrading(now);
  if (auto* was = std::exchange(s.view_grading, now)) s.engine->destroy(was);
  return theirs
             ? parsed.view.colorGrading.toneMapping == filament::viewer::ToneMapping::PBR_NEUTRAL
             : toneName == "pbr_neutral";
}

void stage_apply_view_json(filament::View* view,
                           const std::vector<std::string>& viewerJson,
                           bool* shadowOverride, bool* dofOverride) {
  if (!view || viewerJson.empty()) return;
#define STAGE_VIEW_JSON_FIELDS(F)                                              \
  F(antiAliasing, AntiAliasing)           F(dithering, Dithering)              \
  F(shadowType, ShadowType)               F(bloom, BloomOptions)               \
  F(vignette, VignetteOptions)            F(fog, FogOptions)                   \
  F(ssao, AmbientOcclusionOptions)        F(dof, DepthOfFieldOptions)          \
  F(taa, TemporalAntiAliasingOptions)     F(msaa, MultiSampleAntiAliasingOptions) \
  F(vsmShadowOptions, VsmShadowOptions)   F(guardBand, GuardBandOptions)       \
  F(renderQuality, RenderQuality)                                              \
  F(screenSpaceReflections, ScreenSpaceReflectionsOptions)
  filament::viewer::Settings in;
#define STAGE_READ_FIELD(field, method) in.view.field = view->get##method();
  STAGE_VIEW_JSON_FIELDS(STAGE_READ_FIELD)
#undef STAGE_READ_FIELD
  filament::viewer::JsonSerializer read;
  for (const std::string& t : viewerJson) {
    read.readJson(t.c_str(), t.size(), &in);
    if (shadowOverride && t.find("\"shadowType\"") != std::string::npos) *shadowOverride = true;
    if (dofOverride && t.find("\"dof\"") != std::string::npos) *dofOverride = true;
  }
#define STAGE_WRITE_FIELD(field, method) view->set##method(in.view.field);
  STAGE_VIEW_JSON_FIELDS(STAGE_WRITE_FIELD)
#undef STAGE_WRITE_FIELD
#undef STAGE_VIEW_JSON_FIELDS
}

filament::ColorGrading* stage_build_linear_grading(
    Stage& s, const std::string& toneName,
    const std::vector<std::string>& viewerJson, bool hasJsonGrade) {
  using namespace filament::color;
  if (hasJsonGrade) {
    auto in = parse_viewer_json(viewerJson);
    in.view.colorGrading.colorspace = Rec709 - Linear - D65;
    return filament::viewer::createColorGrading(in.view.colorGrading, s.engine);
  }
  return filament::ColorGrading::Builder()
      .quality(filament::ColorGrading::QualityLevel::HIGH)
      .toneMapper(tone_mapper_by_name(toneName))
      .outputColorSpace(Rec709 - Linear - D65)
      .build(*s.engine);
}

void stage_apply_view_options(Stage& s, const std::vector<std::string>& viewerJson) {
  if (!s.view) return;
  View::AmbientOcclusionOptions ao{};
  ao.enabled = true, ao.bentNormals = true;
  ao.aoType = View::AmbientOcclusionOptions::AmbientOcclusionType::GTAO;
  ao.quality = View::QualityLevel::MEDIUM, ao.lowPassFilter = View::QualityLevel::HIGH;
  ao.radius = 0.35f, ao.intensity = 0.85f, ao.power = 1.1f;
  s.view->setBloomOptions({}), s.view->setVignetteOptions({}),
      s.view->setFogOptions({}), s.view->setAmbientOcclusionOptions(ao),
      s.view->setScreenSpaceReflectionsOptions({}),
      s.view->setTemporalAntiAliasingOptions({}), s.view->setGuardBandOptions({});
  s.view->setAntiAliasing(View::AntiAliasing::NONE);
  s.view->setDithering(View::Dithering::TEMPORAL);
  auto many = s.view->getMultiSampleAntiAliasingOptions();
  many.enabled = true, many.sampleCount = 4;
  s.view->setMultiSampleAntiAliasingOptions(many);
  s.viewerShadowOverride = false, s.viewerDofOverride = false;
  stage_apply_view_json(s.view, viewerJson, &s.viewerShadowOverride, &s.viewerDofOverride);
}

utils::Entity stage_create_light(Stage& s, const StageLightState& st) {
  using LM = filament::LightManager;
  const utils::Entity e = utils::EntityManager::get().create();
  const auto ltype = st.type == StageLightType::Sun    ? LM::Type::SUN
                     : st.type == StageLightType::Spot ? LM::Type::FOCUSED_SPOT
                                                       : LM::Type::POINT;
  LM::ShadowOptions shade;
  shade.mapSize = 2048, shade.screenSpaceContactShadows = st.contactShadows;
  if (st.shadowSoftness > 0.f)
    shade.shadowBulbRadius =
        light_bulb_radius(st.type == StageLightType::Sun, st.shadowSoftness);
  auto b = LM::Builder(ltype).color(light_linear_color(st))
               .castShadows(st.castShadows).shadowOptions(shade);
  if (st.type != StageLightType::Sun) b.falloff(st.falloff);
  b.build(*s.engine, e);
  auto& lights = s.engine->getLightManager();
  apply_light_channels(lights, lights.getInstance(e), st.lightGroup);
  return e;
}

void stage_update_light(Stage& s, utils::Entity e, const StageLightState& st) {
  using LM = filament::LightManager;
  auto& lights = s.engine->getLightManager();
  const auto it = lights.getInstance(e);
  if (!it) return;
  lights.setPosition(it, st.position), lights.setDirection(it, st.direction);
  lights.setColor(it, light_linear_color(st));
  const auto ltype = lights.getType(it);
  const bool isSun = ltype == LM::Type::SUN;
  if (isSun) {
    lights.setIntensity(it, 42000.f * st.intensity);
    lights.setSunAngularRadius(it, st.sunAngularDeg / 2.f);
    lights.setSunHaloSize(it, st.sunHalo);
  } else {
    lights.setIntensityCandela(it, 42000.f * 36.f * st.intensity);
    lights.setFalloff(it, st.falloff);
  }
  if (lights.isShadowCaster(it) != st.castShadows) lights.setShadowCaster(it, st.castShadows);
  const float bulb = light_bulb_radius(isSun, st.shadowSoftness);
  if (const auto& cur = lights.getShadowOptions(it);
      cur.screenSpaceContactShadows != st.contactShadows ||
      std::fabs(cur.shadowBulbRadius - bulb) > 1e-4f) {
    auto next = cur;
    next.mapSize = 2048, next.screenSpaceContactShadows = st.contactShadows;
    next.shadowBulbRadius = bulb;
    lights.setShadowOptions(it, next);
  }
  apply_light_channels(lights, it, st.lightGroup);
  if (ltype == LM::Type::FOCUSED_SPOT) {
    const float cone = st.spotConeDeg * TAU / 360.f;
    lights.setSpotLightCone(it, 0.8f * cone, cone);
  }
}

void stage_sync_scene_lights(Stage& s, filament::Scene* dst,
                             filament::IndirectLight* ownIbl, bool shareLights) {
  if (!dst) return;
  auto& lm = s.engine->getLightManager();
  dst->setIndirectLight(ownIbl ? ownIbl : s.scene->getIndirectLight());
  std::vector<utils::Entity> stageLights, existing;
  for_each_light(lm, s.scene, [&](utils::Entity e) { stageLights.push_back(e); });
  for_each_light(lm, dst, [&](utils::Entity e) { existing.push_back(e); });
  for (utils::Entity le : existing)
    if (!shareLights || std::find(stageLights.begin(), stageLights.end(), le) == stageLights.end())
      dst->remove(le);
  if (shareLights)
    for (utils::Entity le : stageLights)
      if (!dst->hasEntity(le)) dst->addEntity(le);
}

void stage_copy_scene_lights(Stage& s, filament::Scene* into) {
  for_each_light(s.engine->getLightManager(), s.scene,
                 [into](utils::Entity e) { into->addEntity(e); });
}

filament::Skybox* stage_create_ktx_skybox(Stage& s, const uint8_t* data, uint32_t size,
                                          float intensity, bool showSun) {
  if (!data || !size || !s.engine) return nullptr;
  auto* bundle = new image::Ktx1Bundle(data, size);
  if (auto* tex = ktxreader::Ktx1Reader::createTexture(s.engine, bundle, false))
    return filament::Skybox::Builder()
        .environment(tex).intensity(intensity).showSun(showSun).build(*s.engine);
  delete bundle;
  return nullptr;
}

void stage_set_scene_skybox(Stage& s, filament::Skybox* sky) {
  if (sky) sky->setLayerMask(0xFF, 0x01);
  if (s.scene) s.scene->setSkybox(sky);
}

float stage_indirect_light_intensity(const Stage& s) {
  auto* ibl = s.scene ? s.scene->getIndirectLight() : nullptr;
  return ibl ? ibl->getIntensity() : 0.f;
}

void stage_set_indirect_light_params(Stage& s, float intensity, float rotateRad) {
  if (auto* ibl = s.scene ? s.scene->getIndirectLight() : nullptr) {
    ibl->setIntensity(intensity);
    ibl->setRotation(
        filament::math::mat3f::rotation(rotateRad, filament::math::float3{0, 1, 0}));
  }
}

void stage_set_backdrop_order(Stage& s, const Mesh* bm) {
  auto& rm = s.engine->getRenderableManager();
  for (const Stage::Renderable& made : s.renderables)
    if (made.of == bm) {
      const auto inst = rm.getInstance(made.thing);
      rm.setPriority(inst, 0), rm.setChannel(inst, 0);
    }
}

}  // namespace motolii
