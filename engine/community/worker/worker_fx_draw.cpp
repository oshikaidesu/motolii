// Worker FX GPU slots, WGSL compositing/depth passes, feedback cache, and draw step.
#include "community/worker/worker_fx_internal.h"

#include <math/half.h>
#include <math/mat4.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "base/pixel_alpha.h"
#include "base/runtime_errors.h"
#include "stage/effects/screen_pool.h"

namespace motolii {
namespace {

void write_kv_finite(WorkerJsonWriter& wr, const char* k, double v,
                     double def = 0.0) {
  wr.Key(k), wr.Double(std::isfinite(v) ? v : def);
}

template <typename T>
void write_num_array(WorkerJsonWriter& wr, const char* k, const T* ptr,
                     size_t n) {
  wr.Key(k), wr.StartArray();
  for (size_t i = 0; i < n; ++i)
    wr.Double(std::isfinite((double)ptr[i]) ? (double)ptr[i] : 0.0);
  wr.EndArray();
}

void ensure_wgpu_texture(DawnHost& dawn, WGPUTexture& tex, uint32_t& tw,
                         uint32_t& th, uint32_t w, uint32_t h,
                         WGPUTextureFormat fmt, WGPUTextureUsage usage,
                         const char* label) {
  if (tex && tw == w && th == h) return;
  dawn.release_texture(tex);
  tex = dawn.create_texture(w, h, fmt, usage, label);
  tw = w;
  th = h;
}

void upload_wgpu_texture(Stage& s, WGPUTexture tex, const void* data,
                         size_t bytes, uint32_t bytes_per_row, uint32_t w,
                         uint32_t h) {
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = bytes_per_row;
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, data, bytes, &layout, &ext);
}

DawnPass* ensure_worker_pass(Stage& s, const char* cache_key, const char* name,
                             const char* wgsl, int textures,
                             const DawnPassOptions& opts = {}) {
  auto& slot = screen_cache(s).workerScreens[cache_key];
  if (!slot) {
    std::string why;
    slot = DawnPass::create(*s.dawn, name, wgsl, textures, 16, opts, &why);
    if (!slot)
      std::fprintf(stderr, "%s shader failed: %s\n", name, why.c_str());
  }
  return slot.get();
}

bool read_texture_to_shm(Stage& s, WorkerFxRun& r, WGPUTexture srcW, uint32_t w,
                         uint32_t h, uint8_t* dst, size_t dst_bytes) {
  if (!srcW || !s.dawn || !w || !h || dst_bytes < (size_t)w * h * 4)
    return false;
  DawnPass* copy = screen_shared_copy(s);
  if (!copy) return false;
  ensure_wgpu_texture(*s.dawn, r.read_wgpu, r.read_w, r.read_h, w, h,
                      WGPUTextureFormat_RGBA8Unorm,
                      WGPUTextureUsage_RenderAttachment |
                          WGPUTextureUsage_CopySrc,
                      "worker_read");
  copy->draw(*s.dawn, &srcW, 1, r.read_wgpu);
  if (!s.dawn->readback_rgba8(r.read_wgpu, w, h, dst)) return false;
  unpremultiply_rgba8(dst, (size_t)w * h * 4);
  return true;
}

constexpr const char* kZMergeWgsl = R"(
struct Params {
  cameraNear: f32,
  premul: f32,
  flipY: f32,
  pad2: f32,
};
@group(0) @binding(0) var srcColor: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var srcDepth: texture_2d<f32>;
@group(0) @binding(3) var depthDataSamp: sampler;
@group(0) @binding(4) var sceneDepth: texture_depth_2d;
@group(0) @binding(5) var sceneDepthSamp: sampler_comparison;
@group(0) @binding(6) var<uniform> p: Params;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let suv = select(uv, vec2f(uv.x, 1.0 - uv.y), p.flipY > 0.5);
  var col = textureSampleLevel(srcColor, srcSamp, suv, 0.0);
  if (col.a <= 1e-4) { return vec4f(0.0); }
  if (p.premul > 0.5) { col = vec4f(col.rgb * col.a, col.a); }
  let wz = textureSampleLevel(srcDepth, depthDataSamp, suv, 0.0).r;
  if (wz <= 0.0) { return vec4f(0.0); }
  let dims = vec2f(textureDimensions(sceneDepth));
  let xy = clamp(vec2i(uv * dims), vec2i(0), vec2i(dims) - vec2i(1));
  let raw = textureLoad(sceneDepth, xy, 0);
  if (raw > 1e-6) {
    let sceneZ = p.cameraNear / raw;
    if (wz >= sceneZ) { return vec4f(0.0); }
  }
  return col;
}
)";

constexpr const char* kPremulWgsl = R"(
struct PremulParams {
  premul: f32,
  flipY: f32,
  pad0: f32,
  pad1: f32,
};
@group(0) @binding(0) var srcColor: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var<uniform> p: PremulParams;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let suv = select(uv, vec2f(uv.x, 1.0 - uv.y), p.flipY > 0.5);
  let col = textureSampleLevel(srcColor, srcSamp, suv, 0.0);
  if (p.premul > 0.5) { return vec4f(col.rgb * col.a, col.a); }
  return col;
}
)";

// Packs Filament reversed-Z depth (`near / viewZ`) into BGRA8: R=linear(0..10m), G/B=revZ, A=hit.
constexpr const char* kDepthPackWgsl = R"(
struct DepthPackParams {
  cameraNear: f32,
  maxDepth: f32,
  pad0: f32,
  pad1: f32,
};
@group(0) @binding(0) var srcDepth: texture_depth_2d;
@group(0) @binding(1) var srcDepthSamp: sampler_comparison;
@group(0) @binding(2) var<uniform> p: DepthPackParams;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let dims = vec2f(textureDimensions(srcDepth));
  let xy = clamp(vec2i(uv * dims), vec2i(0), vec2i(dims) - vec2i(1));
  let raw = textureLoad(srcDepth, xy, 0);
  if (raw <= 1e-6) { return vec4f(1.0, 0.0, 0.0, 0.0); }
  let viewZ = p.cameraNear / raw;
  let lin = clamp(viewZ / max(p.maxDepth, 0.01), 0.0, 1.0);
  let hi = clamp(raw, 0.0, 1.0);
  let lo = fract(hi * 255.0);
  return vec4f(lin, hi, lo, 1.0);
}
)";

struct WorkerCamera {
  bool valid = false;
  double view[16] = {};
  double proj[16] = {};
  double position[3] = {};
  double right[3] = {1.0, 0.0, 0.0};
  double up[3] = {0.0, 1.0, 0.0};
  double forward[3] = {0.0, 0.0, -1.0};
  double near_plane = 0.05;
  double far_plane = 100.0;
  double fov_deg = 45.0;
  double aspect = 1.0;
  double shift[2] = {0.0, 0.0};
  bool orthographic = false;
  double ortho_height = 2.0;
};

WorkerCamera camera_of(Stage& s) {
  WorkerCamera out;
  // Read pre-desk_lay projection (`s.desk.was`) when Stage pan/zoom is active.
  auto* cam = s.camera ? s.camera : s.film;
  if (!cam) return out;
  const filament::math::mat4 view = stage_cam_view(cam);
  const filament::math::mat4 proj =
      s.desk.active ? s.desk.was : stage_cam_proj(cam);
  for (int c = 0; c < 4; ++c)
    for (int r = 0; r < 4; ++r)
      out.view[c * 4 + r] = view[c][r], out.proj[c * 4 + r] = proj[c][r];
  const double rx = out.view[0], ry = out.view[4], rz = out.view[8];
  const double ux = out.view[1], uy = out.view[5], uz = out.view[9];
  const double bx = out.view[2], by = out.view[6], bz = out.view[10];
  const double tx = out.view[12], ty = out.view[13], tz = out.view[14];
  out.right[0] = rx, out.right[1] = ry, out.right[2] = rz;
  out.up[0] = ux, out.up[1] = uy, out.up[2] = uz;
  out.forward[0] = -bx, out.forward[1] = -by, out.forward[2] = -bz;
  out.position[0] = -(rx * tx + ux * ty + bx * tz);
  out.position[1] = -(ry * tx + uy * ty + by * tz);
  out.position[2] = -(rz * tx + uz * ty + bz * tz);
  out.near_plane = stage_cam_near(cam);
  out.far_plane = stage_cam_far(cam);
  out.orthographic =
      std::fabs(proj[2][3]) < 1e-6 && std::fabs(proj[3][3] - 1.0) < 1e-4;
  out.shift[0] = out.orthographic ? -proj[3][0] : -proj[2][0];
  out.shift[1] = out.orthographic ? -proj[3][1] : -proj[2][1];
  const double fy = std::fabs(proj[1][1]), fx = std::fabs(proj[0][0]);
  if (fy > 1e-6) {
    if (out.orthographic)
      out.ortho_height = 2.0 / fy;
    else
      out.fov_deg =
          2.0 * std::atan(1.0 / fy) * (180.0 / 3.14159265358979323846);
    if (fx > 1e-6) out.aspect = fy / fx;
  }
  out.valid = true;
  return out;
}

struct WorkerMeshWire {
  std::string shm_path;
  uint64_t version = 0;
  uint32_t vertex_count = 0;
  uint32_t index_count = 0;
  float model[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
};

bool allocate_shared_slot(Stage& s, WorkerFxRun::SharedSlot& slot, uint32_t w,
                          uint32_t h) {
  if (!s.dawn || w == 0 || h == 0) return false;
  if (slot.valid() && slot.image->width() == w && slot.image->height() == h &&
      slot.image->begin_dawn(true) != nullptr)
    return true;
  worker_fx_destroy_shared_slot(slot);
  auto img = SharedImage::create(*s.dawn, w, h, SharedImageFormat::BGRA8);
  if (!img || !img->begin_dawn(true)) return false;
  slot.ext_id = img->external_id();
  slot.ext_name = img->external_name();
  slot.image = std::move(img);
  return true;
}

bool import_shared_slot(Stage& s, WorkerFxRun::SharedSlot& slot,
                        const std::string& kind, uint64_t id,
                        const std::string& name) {
  if (!s.dawn) return false;
  if (kind == "iosurface") {
    if (!id) return false;
    if (slot.valid() && slot.ext_id == id)
      return slot.image->begin_dawn(true) != nullptr;
  } else if (kind == "dxgi") {
    if (name.empty()) return false;
    if (slot.valid() && slot.ext_name == name)
      return slot.image->begin_dawn(true) != nullptr;
  } else {
    return false;
  }
  worker_fx_destroy_shared_slot(slot);
  auto img = kind == "dxgi" ? SharedImage::import_external(*s.dawn, name)
                            : SharedImage::import_external(*s.dawn, id);
  if (!img || !img->begin_dawn(true)) return false;
  slot.image = std::move(img);
  slot.ext_id = id;
  slot.ext_name = name;
  return true;
}

void write_gpu_surface_json(WorkerJsonWriter& wr, const char* key,
                            const SharedImage& img, bool premultiplied) {
  wr.Key(key), wr.StartObject();
  wr.Key("kind"), wr.String(img.external_kind());
  if (img.external_id() != 0) wr.Key("id"), wr.Uint64(img.external_id());
  if (!img.external_name().empty())
    wr.Key("name"), wr.String(img.external_name().c_str());
  wr.Key("width"), wr.Uint(img.width());
  wr.Key("height"), wr.Uint(img.height());
  wr.Key("bytesPerRow"), wr.Uint(img.bytes_per_row());
  wr.Key("format");
  wr.String(img.format() == SharedImageFormat::RGBA16F ? "rgba16f" : "bgra8");
  wr.Key("premultiplied"), wr.Bool(premultiplied);
  wr.EndObject();
}

bool has_external_surface(const SharedImage* img) {
  return img && (img->external_id() != 0 || !img->external_name().empty());
}

// Releases Dawn SharedTextureMemory across worker IPC and re-acquires on every exit path.
struct ExternalGpuHandoff {
  std::vector<SharedImage*> images;

  void release_for_ipc(SharedImage* img) {
    if (!has_external_surface(img)) return;
    if (std::find(images.begin(), images.end(), img) != images.end()) return;
    img->end_dawn();
    images.push_back(img);
  }
  void reacquire_all() {
    for (SharedImage* img : images) img->begin_dawn(true);
    images.clear();
  }
  ~ExternalGpuHandoff() { reacquire_all(); }
};

struct RenderReqArgs {
  uint32_t w = 0, h = 0;
  double time_sec = 0.0, duration_sec = 0.0;
  int frame = 0;
  double fps = 60.0;
  std::string shm_path;
  size_t shm_size = 0, in_offset = 0, out_offset = 0;
  int64_t depth_out_offset = -1;
  bool has_input = false;
  const WorkerCamera* cam = nullptr;
  const std::map<std::string, double>* params = nullptr;
  const SharedImage* gpu_in = nullptr;
  const SharedImage* gpu_out = nullptr;
  const SharedImage* gpu_depth_in = nullptr;
  const WorkerMeshWire* mesh = nullptr;
  std::string instance_id, script_path;
  const SharedImage* gpu_prev = nullptr;
  bool feedback_reset = false;
  const WorkerAudioInput* audio = nullptr;
  const std::vector<Stage::SceneBody>* scene_bodies = nullptr;
};

void write_render_camera(WorkerJsonWriter& wr, const WorkerCamera& c) {
  wr.Key("camera"), wr.StartObject();
  wr.Key("near"), wr.Double(c.near_plane);
  wr.Key("far"), wr.Double(c.far_plane);
  wr.Key("fov"), wr.Double(c.fov_deg);
  wr.Key("aspect"), wr.Double(c.aspect);
  wr.Key("orthographic"), wr.Bool(c.orthographic);
  wr.Key("orthoHeight"), wr.Double(c.ortho_height);
  write_num_array(wr, "shift", c.shift, 2);
  write_num_array(wr, "position", c.position, 3);
  write_num_array(wr, "right", c.right, 3);
  write_num_array(wr, "up", c.up, 3);
  write_num_array(wr, "forward", c.forward, 3);
  write_num_array(wr, "view", c.view, 16);
  write_num_array(wr, "proj", c.proj, 16);
  wr.EndObject();
}

void write_render_scene(WorkerJsonWriter& wr,
                        const std::vector<Stage::SceneBody>& bodies) {
  wr.Key("scene"), wr.StartObject();
  wr.Key("bodies"), wr.StartArray();
  for (const Stage::SceneBody& b : bodies) {
    wr.StartObject();
    wr.Key("id"), wr.Int(b.layerId);
    wr.Key("copy"), wr.Int(b.copy);
    wr.Key("name"), wr.String(b.name.c_str());
    wr.Key("kind"), wr.String(b.kind.c_str());
    wr.Key("shape"), wr.String(b.shape.c_str());
    write_kv_finite(wr, "x", b.x), write_kv_finite(wr, "y", b.y),
        write_kv_finite(wr, "z", b.z);
    write_kv_finite(wr, "rx", b.rx), write_kv_finite(wr, "ry", b.ry),
        write_kv_finite(wr, "rz", b.rz);
    write_kv_finite(wr, "hx", b.hx, 0.5), write_kv_finite(wr, "hy", b.hy, 0.5),
        write_kv_finite(wr, "hz", b.hz, 0.5);
    write_kv_finite(wr, "vx", b.vx), write_kv_finite(wr, "vy", b.vy),
        write_kv_finite(wr, "vz", b.vz);
    write_kv_finite(wr, "impact", b.impact);
    wr.Key("color"), wr.StartArray();
    wr.Double(b.color[0]), wr.Double(b.color[1]), wr.Double(b.color[2]);
    wr.EndArray();
    wr.Key("opacity"), wr.Double(b.opacity);
    wr.Key("mass"), wr.Double(b.mass);
    wr.EndObject();
  }
  wr.EndArray();
  wr.EndObject();
}

std::string build_render_request(const RenderReqArgs& a) {
  rapidjson::StringBuffer sb;
  WorkerJsonWriter wr(sb);
  wr.StartObject();
  wr.Key("op"), wr.String("render");
  if (!a.instance_id.empty())
    wr.Key("instance"), wr.String(a.instance_id.c_str());
  if (!a.script_path.empty())
    wr.Key("script"), wr.String(a.script_path.c_str());
  wr.Key("width"), wr.Uint(a.w);
  wr.Key("height"), wr.Uint(a.h);
  wr.Key("time"), wr.Double(a.time_sec);
  wr.Key("duration"), wr.Double(a.duration_sec);
  wr.Key("frame"), wr.Int(a.frame);
  wr.Key("fps"), wr.Double(a.fps);
  wr.Key("shmPath"), wr.String(a.shm_path.c_str());
  wr.Key("shmSize"), wr.Uint64((uint64_t)a.shm_size);
  wr.Key("inOffset"), wr.Uint64((uint64_t)a.in_offset);
  wr.Key("outOffset"), wr.Uint64((uint64_t)a.out_offset);
  wr.Key("depthOutOffset"), wr.Int64(a.depth_out_offset);
  wr.Key("hasInput"), wr.Bool(a.has_input);
  if (has_external_surface(a.gpu_in))
    write_gpu_surface_json(wr, "gpuIn", *a.gpu_in, true);
  if (has_external_surface(a.gpu_depth_in))
    write_gpu_surface_json(wr, "gpuDepthIn", *a.gpu_depth_in, false);
  if (has_external_surface(a.gpu_prev))
    write_gpu_surface_json(wr, "gpuPrev", *a.gpu_prev, false);
  if (a.feedback_reset) wr.Key("feedbackReset"), wr.Bool(true);
  if (has_external_surface(a.gpu_out))
    write_gpu_surface_json(wr, "gpuOut", *a.gpu_out, true);
  if (a.mesh && a.mesh->vertex_count > 0 && !a.mesh->shm_path.empty()) {
    wr.Key("mesh"), wr.StartObject();
    wr.Key("shmPath"), wr.String(a.mesh->shm_path.c_str());
    wr.Key("version"), wr.Uint64(a.mesh->version);
    wr.Key("vertexCount"), wr.Uint(a.mesh->vertex_count);
    wr.Key("indexCount"), wr.Uint(a.mesh->index_count);
    write_num_array(wr, "model", a.mesh->model, 16);
    wr.EndObject();
  }
  if (a.cam && a.cam->valid) write_render_camera(wr, *a.cam);
  if (a.audio && a.audio->valid) {
    wr.Key("audio"), wr.StartObject();
    write_num_array(wr, "fft", a.audio->fft, 4);
    write_kv_finite(wr, "level", a.audio->level);
    wr.EndObject();
  }
  if (a.scene_bodies) write_render_scene(wr, *a.scene_bodies);
  wr.Key("params"), wr.StartObject();
  if (a.params)
    for (const auto& [k, v] : *a.params) write_kv_finite(wr, k.c_str(), v);
  wr.EndObject();
  wr.EndObject();
  return sb.GetString();
}

size_t feedback_cache_budget_bytes() {
  if (long mb = 0; worker_fx_env_nonneg_long("MOTOLII_FEEDBACK_CACHE_MB", mb))
    return (size_t)mb * 1024ull * 1024ull;
  return 512ull * 1024ull * 1024ull;
}

uint64_t feedback_rev_for(const Stage& s, const WorkerFxRun& r) {
  // Pure generators survive unrelated edits; scene/input-coupled effects track docFeedbackRev.
  const bool scene_coupled = r.desc.needs_input || r.desc.needs_scene ||
                             r.desc.needs_depth || r.desc.needs_mesh;
  return scene_coupled ? s.docFeedbackRev : 0ull;
}

void clear_feedback_entries(WorkerFxRun& r) {
  const DawnHost* dawn = r.stage ? r.stage->dawn.get() : nullptr;
  for (auto& [_, entry] : r.feedback_cache)
    release_wgpu_texture(dawn, entry.wgpu);
  r.feedback_cache.clear();
  r.feedback_cache_bytes = 0;
}

std::string build_render_signature(const Stage& s, const WorkerFxRun& r,
                                   uint32_t rw, uint32_t rh,
                                   const WorkerCamera& cam,
                                   const ScreenNumbers& numbers,
                                   const WorkerAudioInput* audio_in,
                                   std::map<std::string, double>& params) {
  const std::string key = r.numbers_key();
  std::ostringstream sig;
  sig << rw << 'x' << rh << '@' << s.now << '#' << r.reload_gen << ':';
  for (const auto& p : r.desc.params) {
    const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
    params[p.name] = v;
    sig << p.name << '=' << v << ',';
  }
  if (cam.valid) {
    sig << "|cam:";
    for (double v : cam.view) sig << v << ',';
    for (double v : cam.proj) sig << v << ',';
    sig << cam.near_plane;
  }
  if (r.desc.needs_audio && audio_in && audio_in->valid) {
    sig << "|aud:";
    for (float b : audio_in->fft) sig << b << ',';
    sig << audio_in->level;
  }
  if (r.desc.needs_scene) {
    sig << "|scn:" << s.sceneBodies.size();
    for (const Stage::SceneBody& b : s.sceneBodies)
      sig << ',' << b.x << ',' << b.y << ',' << b.z << ',' << b.rz << ','
          << b.hx << ',' << b.hy << ',' << b.hz << ',' << b.opacity << ','
          << b.impact;
  }
  return sig.str();
}

const WorkerMeshWire* pack_mesh_to_shm(WorkerFxRun& r,
                                       const WorkerMeshInput* mesh_in,
                                       WorkerMeshWire& out) {
  if (!r.desc.needs_mesh || !mesh_in || !mesh_in->pos || mesh_in->pos->empty())
    return nullptr;
  const uint32_t vcount = (uint32_t)mesh_in->pos->size();
  const uint32_t icount = mesh_in->idx ? (uint32_t)mesh_in->idx->size() : 0u;
  const size_t pos_bytes = (size_t)vcount * 3 * sizeof(float);
  const size_t nrm_bytes = (size_t)vcount * 3 * sizeof(float);
  const size_t uv_bytes = (size_t)vcount * 2 * sizeof(float);
  const size_t idx_bytes = (size_t)icount * sizeof(uint32_t);
  if (!r.mesh_shm.ensure(pos_bytes + nrm_bytes + uv_bytes + idx_bytes))
    return nullptr;
  const uint64_t ver = mesh_in->version ? mesh_in->version : 1ull;
  if (r.last_mesh_version != ver) {
    uint8_t* dst = r.mesh_shm.data();
    std::memcpy(dst, mesh_in->pos->data(), pos_bytes);
    dst += pos_bytes;
    if (mesh_in->nrm && mesh_in->nrm->size() == vcount) {
      std::memcpy(dst, mesh_in->nrm->data(), nrm_bytes);
    } else {
      auto* n = reinterpret_cast<float*>(dst);
      for (uint32_t i = 0; i < vcount; ++i)
        n[i * 3] = 0.f, n[i * 3 + 1] = 0.f, n[i * 3 + 2] = 1.f;
    }
    dst += nrm_bytes;
    if (mesh_in->uv && mesh_in->uv->size() == vcount)
      std::memcpy(dst, mesh_in->uv->data(), uv_bytes);
    else
      std::memset(dst, 0, uv_bytes);
    dst += uv_bytes;
    if (icount > 0) std::memcpy(dst, mesh_in->idx->data(), idx_bytes);
    r.last_mesh_version = ver;
  }
  out.shm_path = r.mesh_shm.path();
  out.version = ver;
  out.vertex_count = vcount;
  out.index_count = icount;
  std::copy(mesh_in->model, mesh_in->model + 16, out.model);
  return &out;
}

void store_feedback_frame(Stage& s, WorkerFxRun& r, int cur_frame, uint32_t rw,
                          uint32_t rh, WGPUTexture color_wgpu,
                          bool needs_premul, bool bottom_up,
                          const std::string& feedback_sig,
                          uint64_t cur_feedback_rev) {
  const size_t budget = feedback_cache_budget_bytes();
  const size_t frame_bytes = (size_t)rw * rh * 4u;
  if (!s.dawn || budget < frame_bytes) return;
  DawnPass* copy = screen_shared_copy(s);
  if (!copy) return;
  if (!r.feedback_cache.empty() &&
      r.feedback_cache.begin()->second.doc_rev != cur_feedback_rev)
    clear_feedback_entries(r);

  WorkerFxRun::FeedbackFrame recycled;
  if (auto it = r.feedback_cache.find(cur_frame);
      it != r.feedback_cache.end()) {
    if (it->second.w == rw && it->second.h == rh && it->second.wgpu) {
      recycled = std::move(it->second);
      r.feedback_cache_bytes -= frame_bytes;
    } else {
      s.dawn->release_texture(it->second.wgpu);
      r.feedback_cache_bytes -= (size_t)it->second.w * it->second.h * 4u;
    }
    r.feedback_cache.erase(it);
  }
  // Recycle oldest LRU texture of matching dimensions to avoid texture churn.
  while (!recycled.wgpu && r.feedback_cache_bytes + frame_bytes > budget &&
         !r.feedback_cache.empty()) {
    auto victim = std::min_element(
        r.feedback_cache.begin(), r.feedback_cache.end(),
        [](const auto& a, const auto& b) {
          return a.second.lru_tick < b.second.lru_tick;
        });
    const size_t vbytes = (size_t)victim->second.w * victim->second.h * 4u;
    if (victim->second.w == rw && victim->second.h == rh &&
        victim->second.wgpu)
      recycled = std::move(victim->second);
    else
      s.dawn->release_texture(victim->second.wgpu);
    r.feedback_cache_bytes =
        r.feedback_cache_bytes >= vbytes ? r.feedback_cache_bytes - vbytes : 0;
    r.feedback_cache.erase(victim);
  }
  if (!recycled.wgpu) {
    recycled.wgpu = s.dawn->create_texture(
        rw, rh, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
        "worker_feedback_cache");
  }
  if (!recycled.wgpu) return;
  copy->draw(*s.dawn, &color_wgpu, 1, recycled.wgpu);
  recycled.w = rw, recycled.h = rh;
  recycled.premul = needs_premul, recycled.bottom_up = bottom_up;
  recycled.causal_sig = feedback_sig;
  recycled.doc_rev = cur_feedback_rev;
  recycled.lru_tick = ++r.feedback_lru_clock;
  r.feedback_cache[cur_frame] = std::move(recycled);
  r.feedback_cache_bytes += frame_bytes;
}

void mark_shared_output_ready(SharedImage* output_shared) {
  if (!output_shared) return;
  output_shared->set_origin(SharedImageOrigin::TopLeft);
  output_shared->set_cleared(true);
}

void passthrough_worker_frame(Stage& s, WGPUTexture fromW, WGPUTexture toW,
                              SharedImage* output_shared) {
  if (!fromW || !toW || !s.dawn) return;
  if (DawnPass* copy = screen_shared_copy(s)) {
    copy->draw(*s.dawn, &fromW, 1, toW);
    mark_shared_output_ready(output_shared);
  }
}

void composite_worker_output(Stage& s, WorkerFxRun& r, const WorkerCamera& cam,
                             const std::map<std::string, double>& params,
                             WGPUTexture colorW, WGPUTexture toW,
                             SharedImage* output_shared, bool needs_premul,
                             bool bottom_up, bool has_depth) {
  if (!s.dawn || !colorW || !toW) return;
  const auto zIt = params.find("z_merge");
  const bool zmerge_on = has_depth && r.out_depth_wgpu != nullptr &&
                         s.behindDepthWgpu != nullptr &&
                         (zIt == params.end() || zIt->second != 0.0);
  if (zmerge_on) {
    DawnPassOptions opts{};
    opts.depth_mask = (1u << 2);
    if (DawnPass* zp = ensure_worker_pass(s, "__worker_zmerge", "worker_zmerge",
                                          kZMergeWgsl, 3, opts)) {
      const float zparams[4] = {(float)cam.near_plane,
                                needs_premul ? 1.f : 0.f,
                                bottom_up ? 1.f : 0.f, 0.f};
      WGPUTexture texs[3] = {colorW, r.out_depth_wgpu, s.behindDepthWgpu};
      zp->draw(*s.dawn, texs, 3, toW, zparams, sizeof(zparams));
      return mark_shared_output_ready(output_shared);
    }
  }
  if (needs_premul || bottom_up) {
    if (DawnPass* pp = ensure_worker_pass(s, "__worker_premul", "worker_premul",
                                          kPremulWgsl, 1)) {
      const float pparams[4] = {needs_premul ? 1.f : 0.f,
                                bottom_up ? 1.f : 0.f, 0.f, 0.f};
      pp->draw(*s.dawn, &colorW, 1, toW, pparams, sizeof(pparams));
      return mark_shared_output_ready(output_shared);
    }
  }
  if (DawnPass* copy = screen_shared_copy(s)) {
    copy->draw(*s.dawn, &colorW, 1, toW);
    mark_shared_output_ready(output_shared);
  }
}

bool try_hit_worker_caches(Stage& s, WorkerFxRun& r, const WorkerCamera& cam,
                           const std::map<std::string, double>& params,
                           WGPUTexture toW, SharedImage* output_shared,
                           uint32_t rw, uint32_t rh, int cur_frame,
                           bool cacheable_generator, bool use_feedback_cache,
                           const std::string& cur_sig,
                           const std::string& feedback_sig,
                           uint64_t cur_feedback_rev) {
  if (cacheable_generator && !r.cached_sig.empty() && r.cached_sig == cur_sig &&
      r.cached_color_wgpu) {
    composite_worker_output(s, r, cam, params, r.cached_color_wgpu, toW,
                            output_shared, r.cached_premul, r.cached_bottom_up,
                            r.cached_has_depth);
    ++r.cache_hits;
    return true;
  }
  r.cached_sig.clear();
  r.cached_color_wgpu = nullptr;
  if (!use_feedback_cache) return false;
  if (auto it = r.feedback_cache.find(cur_frame);
      it != r.feedback_cache.end() && it->second.wgpu && it->second.w == rw &&
      it->second.h == rh && it->second.doc_rev == cur_feedback_rev &&
      it->second.causal_sig == feedback_sig) {
    it->second.lru_tick = ++r.feedback_lru_clock;
    ++r.cache_hits;
    ++r.feedback_cache_hits;
    composite_worker_output(s, r, cam, params, it->second.wgpu, toW,
                            output_shared, it->second.premul,
                            it->second.bottom_up, false);
    return true;
  }
  ++r.feedback_cache_misses;
  return false;
}

struct WorkerGpuStepSlots {
  SharedImage* gpu_in = nullptr;
  SharedImage* gpu_depth_in = nullptr;
  SharedImage* gpu_prev = nullptr;
  WorkerFxRun::SharedSlot* gpu_out_slot = nullptr;
  bool feedback_reset = false;
};

WorkerGpuStepSlots prepare_worker_gpu_slots(
    Stage& s, WorkerFxRun& r, const WorkerCamera& cam, WGPUTexture fromW,
    WGPUTexture depth_in, uint32_t rw, uint32_t rh, int cur_frame,
    uint64_t cur_feedback_rev, bool want_gpu, bool has_input) {
  WorkerGpuStepSlots out;
  if (r.desc.needs_feedback) {
    if (r.last_feedback_w != 0 &&
        (r.last_feedback_w != rw || r.last_feedback_h != rh))
      worker_fx_clear_feedback_cache(r);
    const bool step_ok =
        s.frames > 0.0
            ? (r.last_feedback_frame == cur_frame - 1)
            : (r.last_feedback_frame >= 0 &&
               s.now > r.last_feedback_time + 1e-6);
    if (!(step_ok && r.last_feedback_w == rw && r.last_feedback_h == rh &&
          r.last_feedback_rev == cur_feedback_rev))
      out.feedback_reset = true;
  }
  if (!want_gpu) return out;
  WorkerFxRun::SharedSlot& slot = r.gpu_out[r.gpu_out_idx];
  const bool resized =
      !slot.valid() || slot.image->width() != rw || slot.image->height() != rh;
  if (!allocate_shared_slot(s, slot, rw, rh)) return out;
  if (resized) r.gpu_out_ready[r.gpu_out_idx] = false;
  out.gpu_out_slot = &slot;
  if (r.desc.needs_feedback) {
    const int prev_idx = 1 - r.gpu_out_idx;
    if (!out.feedback_reset && r.gpu_out_ready[prev_idx] &&
        r.gpu_out[prev_idx].valid() &&
        r.gpu_out[prev_idx].image->width() == rw &&
        r.gpu_out[prev_idx].image->height() == rh)
      out.gpu_prev = r.gpu_out[prev_idx].image.get();
    else
      out.feedback_reset = true;
  }
  bool need_flush = false;
  if (has_input) {
    WGPUTexture dstW = allocate_shared_slot(s, r.gpu_in, rw, rh)
                           ? r.gpu_in.image->begin_dawn(true)
                           : nullptr;
    if (DawnPass* copy = screen_shared_copy(s); copy && dstW) {
      copy->draw(*s.dawn, &fromW, 1, dstW);
      out.gpu_in = r.gpu_in.image.get();
      need_flush = true;
    } else {
      out.gpu_out_slot = nullptr;
    }
  }
  if (out.gpu_out_slot && r.desc.needs_depth && depth_in && s.dawn &&
      allocate_shared_slot(s, r.gpu_depth_in, rw, rh)) {
    DawnPassOptions opts{};
    opts.depth_mask = (1u << 0);
    DawnPass* pack = ensure_worker_pass(
        s, "__worker_depth_pack", "worker_depth_pack", kDepthPackWgsl, 1, opts);
    WGPUTexture dstW = r.gpu_depth_in.image->begin_dawn(true);
    if (pack && dstW) {
      const float dparams[4] = {(float)cam.near_plane, 10.f, 0.f, 0.f};
      pack->draw(*s.dawn, &depth_in, 1, dstW, dparams, sizeof(dparams));
      out.gpu_depth_in = r.gpu_depth_in.image.get();
      need_flush = true;
    }
  }
  if (need_flush && s.dawn) s.dawn->wait_idle();
  return out;
}

WGPUTexture resolve_worker_color_output(Stage& s, WorkerFxRun& r,
                                        const rapidjson::Document& d,
                                        WorkerFxRun::SharedSlot* gpu_out_slot,
                                        bool need_shm, size_t px_bytes,
                                        uint32_t rw, uint32_t rh,
                                        bool& needs_premul) {
  WGPUTexture color_wgpu = nullptr;
  needs_premul = false;
  r.last_used_gpu = false;
  // 1. Worker-owned external GPU surface (Syphon / Metal / Spout2 / vork).
  if (d.HasMember("gpuOut") && d["gpuOut"].IsObject()) {
    const auto& go = d["gpuOut"];
    if (import_shared_slot(s, r.gpu_ext, worker_fx_json_str(go, "kind"),
                           worker_fx_json_u64(go, "id"),
                           worker_fx_json_str(go, "name"))) {
      color_wgpu = r.gpu_ext.image->dawn_texture();
      needs_premul = !worker_fx_json_bool(go, "premultiplied", true);
      r.last_used_gpu = true;
    }
  }
  // 2. Host-allocated zero-copy GPU surface filled by the worker.
  if (!color_wgpu && gpu_out_slot && worker_fx_json_bool(d, "usedGpuOut")) {
    if (WGPUTexture outW = gpu_out_slot->image->begin_dawn(true)) {
      color_wgpu = outW;
      needs_premul = !worker_fx_json_bool(d, "premultiplied", true);
      r.gpu_out_ready[r.gpu_out_idx] = true;
      r.last_feedback_time = s.now;
      r.gpu_out_idx = 1 - r.gpu_out_idx;
      r.last_used_gpu = true;
    }
  }
  // 3. SHM fallback when the worker does not use GPU surfaces.
  if (!color_wgpu) {
    if (!need_shm || !s.dawn || r.shm.size() < px_bytes * 2) return nullptr;
    std::vector<uint8_t> upload(px_bytes);
    std::memcpy(upload.data(), r.shm.data() + px_bytes, px_bytes);
    premultiply_rgba8(upload.data(), upload.size());
    ensure_wgpu_texture(*s.dawn, r.out_wgpu, r.out_w, r.out_h, rw, rh,
                        WGPUTextureFormat_RGBA8Unorm,
                        WGPUTextureUsage_TextureBinding |
                            WGPUTextureUsage_CopyDst,
                        "worker_out");
    upload_wgpu_texture(s, r.out_wgpu, upload.data(), upload.size(), rw * 4u,
                        rw, rh);
    color_wgpu = r.out_wgpu;
  }
  return color_wgpu;
}

void upload_worker_depth_if_needed(Stage& s, WorkerFxRun& r,
                                   const std::map<std::string, double>& params,
                                   bool has_depth, size_t px_bytes,
                                   uint32_t rw, uint32_t rh) {
  const auto zIt = params.find("z_merge");
  const bool zmerge_on = has_depth && s.behindDepthWgpu != nullptr && s.dawn &&
                         (zIt == params.end() || zIt->second != 0.0);
  if (!zmerge_on) return;
  const size_t count = (size_t)rw * rh;
  std::vector<filament::math::half> half_depth(count);
  const auto* src_f =
      reinterpret_cast<const float*>(r.shm.data() + px_bytes * 2);
  for (size_t i = 0; i < count; ++i)
    half_depth[i] = filament::math::half(
        std::isfinite(src_f[i]) ? std::max(0.f, src_f[i]) : 0.f);
  ensure_wgpu_texture(
      *s.dawn, r.out_depth_wgpu, r.out_depth_w, r.out_depth_h, rw, rh,
      WGPUTextureFormat_R16Float,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "worker_out_depth");
  upload_wgpu_texture(s, r.out_depth_wgpu, half_depth.data(),
                      half_depth.size() * sizeof(filament::math::half),
                      rw * (uint32_t)sizeof(filament::math::half), rw, rh);
}

RenderReqArgs build_step_render_args(
    const Stage& s, const WorkerFxRun& r, const WorkerCamera& cam,
    const std::map<std::string, double>& params, const WorkerGpuStepSlots& gpu,
    const WorkerMeshWire* mesh_wire_ptr, const WorkerAudioInput* audio_in,
    uint32_t rw, uint32_t rh, int cur_frame, double fps, bool need_shm,
    size_t px_bytes, bool want_depth, bool has_input) {
  RenderReqArgs args;
  args.w = rw, args.h = rh;
  args.time_sec = s.now, args.duration_sec = s.duration;
  args.frame = cur_frame, args.fps = fps;
  args.shm_path = need_shm ? r.shm.path() : "";
  args.shm_size = need_shm ? r.shm.size() : 0;
  args.out_offset = px_bytes;
  args.depth_out_offset = want_depth ? (int64_t)(px_bytes * 2) : -1;
  args.has_input = has_input;
  args.cam = &cam;
  args.params = &params;
  args.gpu_in = gpu.gpu_in;
  args.gpu_out = gpu.gpu_out_slot ? gpu.gpu_out_slot->image.get() : nullptr;
  args.gpu_depth_in = gpu.gpu_depth_in;
  args.mesh = mesh_wire_ptr;
  if (r.spec.multiplex)
    args.instance_id = r.multiplex_inst_id, args.script_path = r.file;
  args.gpu_prev = gpu.gpu_prev;
  args.feedback_reset = gpu.feedback_reset;
  args.audio =
      (r.desc.needs_audio && audio_in && audio_in->valid) ? audio_in : nullptr;
  args.scene_bodies = r.desc.needs_scene ? &s.sceneBodies : nullptr;
  return args;
}

void release_gpu_slots_for_ipc(ExternalGpuHandoff& handoff,
                               const WorkerGpuStepSlots& gpu, WorkerFxRun& r) {
  handoff.release_for_ipc(gpu.gpu_in);
  handoff.release_for_ipc(gpu.gpu_depth_in);
  handoff.release_for_ipc(gpu.gpu_prev);
  if (gpu.gpu_out_slot) handoff.release_for_ipc(gpu.gpu_out_slot->image.get());
  if (r.gpu_ext.valid()) handoff.release_for_ipc(r.gpu_ext.image.get());
}

void record_worker_step_outputs(Stage& s, WorkerFxRun& r, uint32_t rw,
                                uint32_t rh, int cur_frame,
                                bool cacheable_generator,
                                bool use_feedback_cache,
                                const std::string& cur_sig,
                                const std::string& feedback_sig,
                                uint64_t cur_feedback_rev,
                                WGPUTexture color_wgpu, bool needs_premul,
                                bool bottom_up, bool has_depth) {
  if (cacheable_generator) {
    r.cached_sig = cur_sig;
    r.cached_color_wgpu = color_wgpu;
    r.cached_premul = needs_premul;
    r.cached_bottom_up = bottom_up;
    r.cached_has_depth = has_depth;
  }
  if (r.desc.needs_feedback) {
    r.last_feedback_frame = cur_frame;
    r.last_feedback_w = rw, r.last_feedback_h = rh;
    r.last_feedback_rev = cur_feedback_rev;
    r.last_feedback_time = s.now;
    if (use_feedback_cache)
      store_feedback_frame(s, r, cur_frame, rw, rh, color_wgpu, needs_premul,
                           bottom_up, feedback_sig, cur_feedback_rev);
  }
}

}  // namespace

void worker_fx_destroy_shared_slot(WorkerFxRun::SharedSlot& slot) {
  slot.image.reset();
  slot.ext_id = 0;
  slot.ext_name.clear();
}

void worker_fx_clear_feedback_cache(WorkerFxRun& r) {
  clear_feedback_entries(r);
  r.last_feedback_frame = -1;
  r.last_feedback_w = r.last_feedback_h = 0;
  r.last_feedback_rev = 0;
  r.last_feedback_time = -1.0;
  r.gpu_out_ready[0] = r.gpu_out_ready[1] = false;
}

bool worker_fx_has_cached_frame(const Stage& s, const WorkerFxRun& r,
                                int frame) {
  if (!r.desc.needs_feedback) return false;
  const auto it = r.feedback_cache.find(frame);
  return it != r.feedback_cache.end() && it->second.wgpu &&
         it->second.doc_rev == feedback_rev_for(s, r);
}

int worker_fx_last_feedback_frame(const Stage& s, const WorkerFxRun& r) {
  if (!r.desc.needs_feedback || r.last_feedback_frame < 0 ||
      r.last_feedback_rev != feedback_rev_for(s, r))
    return -1;
  return r.last_feedback_frame;
}

bool worker_fx_render_buffer(WorkerFxRun& r, const uint8_t* in_rgba, uint32_t w,
                             uint32_t h, double time_sec, double duration_sec,
                             int frame, double fps,
                             const std::map<std::string, double>& params,
                             std::vector<uint8_t>& out_rgba, std::string& error,
                             int timeout_ms, std::vector<float>* out_depth,
                             const WorkerAudioInput* audio_in) {
  if (!w || !h) return error = "invalid dimensions", false;
  if (r.spec.id.empty() && !worker_fx_find_spec(r.file, r.spec))
    return error = "no runner for file: " + r.file, false;
  if (!worker_fx_ensure_ready(r, error)) return false;

  const size_t px_bytes = (size_t)w * h * 4;
  const bool want_depth = r.desc.outputs_depth || out_depth != nullptr;
  if (!r.shm.ensure(px_bytes * (want_depth ? 3 : 2)))
    return error = "failed to map shared memory", false;

  const bool has_input = r.desc.needs_input && in_rgba != nullptr;
  if (has_input) std::memcpy(r.shm.data(), in_rgba, px_bytes);

  const WorkerCamera cam;
  RenderReqArgs args;
  args.w = w, args.h = h;
  args.time_sec = time_sec, args.duration_sec = duration_sec;
  args.frame = frame, args.fps = fps;
  args.shm_path = r.shm.path(), args.shm_size = r.shm.size();
  args.out_offset = px_bytes;
  args.depth_out_offset = want_depth ? (int64_t)(px_bytes * 2) : -1;
  args.has_input = has_input;
  args.cam = &cam;
  args.params = &params;
  if (r.spec.multiplex)
    args.instance_id = r.multiplex_inst_id, args.script_path = r.file;
  args.audio = audio_in;

  std::string resp;
  if (!worker_fx_rpc(r, build_render_request(args), resp, timeout_ms))
    return error = "worker render timed out or exited", false;
  rapidjson::Document d;
  if (!worker_fx_parse_json_obj(resp, d))
    return worker_fx_discard(r),
           error = "worker render protocol error: " + resp, false;
  if (!worker_fx_json_bool(d, "ok"))
    return error = worker_fx_json_error(d, "worker render error: " + resp),
           false;

  out_rgba.resize(px_bytes);
  std::memcpy(out_rgba.data(), r.shm.data() + px_bytes, px_bytes);
  if (out_depth) {
    if (worker_fx_json_bool(d, "hasDepth") && want_depth) {
      out_depth->resize((size_t)w * h);
      std::memcpy(out_depth->data(), r.shm.data() + px_bytes * 2, px_bytes);
    } else {
      out_depth->clear();
    }
  }
  return true;
}

void worker_fx_draw_step(Stage& s, WorkerFxRun& r, WGPUTexture from,
                         WGPUTexture to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h, WGPUTexture depth_in,
                         const WorkerMeshInput* mesh_in,
                         const WorkerAudioInput* audio_in,
                         SharedImage* input_shared,
                         SharedImage* output_shared) {
  WGPUTexture fromW = input_shared ? input_shared->begin_dawn(true) : from;
  WGPUTexture toW = output_shared ? output_shared->begin_dawn(false) : to;
  auto passthrough = [&]() {
    passthrough_worker_frame(s, fromW, toW, output_shared);
  };
  if (!w || !h) return passthrough();

  const bool exporting = s.desk.w == 0;
  const uint32_t rw = (!exporting && r.use_half_preview && w >= 64) ? w / 2 : w;
  const uint32_t rh = (!exporting && r.use_half_preview && h >= 64) ? h / 2 : h;
  const int timeout_ms = worker_fx_render_timeout_ms(exporting, r.spec.id);

  std::string err;
  if (!worker_fx_ensure_ready(r, err)) {
    if (!r.reported) {
      std::fprintf(stderr, "worker fx %s skipped: %s\n", r.file.c_str(),
                   err.c_str());
      r.reported = true;
    }
    return passthrough();
  }

  const WorkerCamera cam = camera_of(s);
  std::map<std::string, double> params;
  const std::string cur_sig =
      build_render_signature(s, r, rw, rh, cam, numbers, audio_in, params);
  if (r.stuck && *r.stuck == cur_sig) return passthrough();

  const double fps = screen_rate(s);
  const int cur_frame = (int)std::llround(s.now * fps);
  const uint64_t cur_feedback_rev = feedback_rev_for(s, r);
  const std::string feedback_sig =
      r.desc.needs_feedback
          ? (cur_sig + "|rev:" + std::to_string(cur_feedback_rev))
          : std::string();
  const size_t px_bytes = (size_t)rw * rh * 4;
  const bool want_depth = r.desc.outputs_depth;
  const bool want_gpu = r.desc.supports_gpu_surface &&
                        SharedImage::supports_external_sharing() &&
                        s.dawn_device() != nullptr;
  const bool has_input = r.desc.needs_input && fromW != nullptr;
  const bool cacheable_generator =
      !has_input && !r.desc.needs_depth && !r.desc.needs_mesh &&
      !r.desc.needs_feedback;
  const bool use_feedback_cache =
      r.desc.needs_feedback && !want_depth &&
      (!has_input || s.docFeedbackRev != 0ull);

  if (try_hit_worker_caches(s, r, cam, params, toW, output_shared, rw, rh,
                            cur_frame, cacheable_generator, use_feedback_cache,
                            cur_sig, feedback_sig, cur_feedback_rev))
    return;

  const WorkerGpuStepSlots gpu = prepare_worker_gpu_slots(
      s, r, cam, fromW, depth_in, rw, rh, cur_frame, cur_feedback_rev, want_gpu,
      has_input);
  WorkerMeshWire mesh_wire;
  const WorkerMeshWire* mesh_wire_ptr = pack_mesh_to_shm(r, mesh_in, mesh_wire);

  const bool need_shm = !gpu.gpu_out_slot || want_depth;
  if (need_shm && !r.shm.ensure(px_bytes * (want_depth ? 3 : 2)))
    return passthrough();
  if (has_input && !gpu.gpu_in &&
      !read_texture_to_shm(s, r, fromW, rw, rh, r.shm.data(), px_bytes))
    return passthrough();

  const RenderReqArgs args = build_step_render_args(
      s, r, cam, params, gpu, mesh_wire_ptr, audio_in, rw, rh, cur_frame, fps,
      need_shm, px_bytes, want_depth, has_input);
  ExternalGpuHandoff gpu_handoff;
  release_gpu_slots_for_ipc(gpu_handoff, gpu, r);

  auto fail_step = [&](const std::string& detail) {
    r.stuck = cur_sig;
    if (!r.reported) {
      report_runtime_error("worker", "worker fx " + r.file + detail);
      r.reported = true;
    }
    passthrough();
  };

  std::string resp;
  const bool rpc_ok =
      worker_fx_rpc(r, build_render_request(args), resp, timeout_ms);
  gpu_handoff.reacquire_all();
  if (!rpc_ok) return fail_step(" timed out");
  rapidjson::Document d;
  if (!worker_fx_parse_json_obj(resp, d))
    return worker_fx_discard(r), fail_step(" protocol error: " + resp);
  if (!worker_fx_json_bool(d, "ok"))
    return fail_step(": " + worker_fx_json_error(d, resp));
  r.stuck.reset();
  r.reported = false;

  bool needs_premul = false;
  const bool bottom_up = worker_fx_json_bool(d, "bottomUp");
  WGPUTexture color_wgpu = resolve_worker_color_output(
      s, r, d, gpu.gpu_out_slot, need_shm, px_bytes, rw, rh, needs_premul);
  if (!color_wgpu) return passthrough();

  const bool has_depth =
      want_depth && need_shm && worker_fx_json_bool(d, "hasDepth");
  upload_worker_depth_if_needed(s, r, params, has_depth, px_bytes, rw, rh);
  record_worker_step_outputs(s, r, rw, rh, cur_frame, cacheable_generator,
                             use_feedback_cache, cur_sig, feedback_sig,
                             cur_feedback_rev, color_wgpu, needs_premul,
                             bottom_up, has_depth);
  composite_worker_output(s, r, cam, params, color_wgpu, toW, output_shared,
                          needs_premul, bottom_up, has_depth);
}

}  // namespace motolii
