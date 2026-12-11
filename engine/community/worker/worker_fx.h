#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_FX_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_FX_H_
// Runs external expression/effect workers (Python, Deno WebGPU, vork, etc.)
// declared in shelves/runners/runners.json as one step of a layer's effect
// stack, using a persistent subprocess and memory-mapped RGBA(+Depth) buffers.

#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "base/worker_proc.h"
#include "community/quickjs/script.h"
#include "community/worker/worker_shm.h"
#include "gpu/shared_image.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct WorkerSpec {
  std::string id;
  std::string script;  // Absolute path to runner script (e.g. python_runner.py)
  std::string env_var;
  std::vector<std::string> extensions;
  std::vector<std::string> commands;
  std::vector<std::string> args;  // Optional runner args before script path
  bool multiplex = false;  // Share one sandboxed daemon per trusted script dir.
};

struct WorkerDescribe {
  bool ok = false;
  std::string title;
  std::vector<ScriptParameter> params;
  bool needs_input = true;
  bool needs_depth = false;
  bool outputs_depth = false;
  bool needs_camera = false;
  bool needs_mesh = false;
  bool needs_audio = false;
  bool needs_scene = false;
  bool needs_feedback = false;
  // Explicit lookback window declared by the effect (FEEDBACK_WINDOW):
  // 0 = full causal history from layer start; N > 0 = finite N-frame window.
  int feedback_window = 0;
  bool supports_analyze = false;
  bool supports_gpu_surface = false;
  std::string error;
};

struct WorkerMeshInput {
  const std::vector<filament::math::float3>* pos = nullptr;
  const std::vector<filament::math::float3>* nrm = nullptr;
  const std::vector<filament::math::float2>* uv = nullptr;
  const std::vector<uint32_t>* idx = nullptr;
  float model[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
  uint64_t version = 0;
};

struct WorkerAudioInput {
  float fft[4] = {0.f, 0.f, 0.f, 0.f};
  float level = 0.f;
  bool valid = false;
};

struct WorkerFxRun {
  std::string file, instance_id, trouble;
  WorkerSpec spec;
  WorkerDescribe desc;

  WorkerProc proc;
  WorkerShm shm;
  std::string shm_dir;
  std::shared_ptr<void> daemon;  // Shared WorkerDaemon when spec.multiplex is true.
  std::string multiplex_inst_id;
  bool daemon_ready = false;
  int last_worker_pid = -1;

  Stage* stage = nullptr;
  WGPUTexture read_wgpu = nullptr;
  uint32_t read_w = 0, read_h = 0;

  filament::Texture* out_tex = nullptr;
  WGPUTexture out_wgpu = nullptr;
  uint32_t out_w = 0, out_h = 0;

  WGPUTexture out_depth_wgpu = nullptr;
  uint32_t out_depth_w = 0, out_depth_h = 0;

  // Zero-copy cross-process GPU surfaces backed by unified SharedImage.
  // Double-buffered output avoids tearing against the previous frame in flight.
  struct SharedSlot {
    std::unique_ptr<SharedImage> image;
    filament::Texture* texture = nullptr;
    filament::RenderTarget* render_target = nullptr;
    bool as_render_target = false;
    uint64_t ext_id = 0;
    std::string ext_name;
    bool valid() const { return image && texture; }
  };
  SharedSlot gpu_in;
  SharedSlot gpu_depth_in;
  SharedSlot gpu_out[2];
  SharedSlot gpu_ext;
  int gpu_out_idx = 0;
  bool gpu_out_ready[2] = {false, false};
  double last_feedback_time = -1.0;
  bool last_used_gpu = false;

  // Binary shared memory for live 3D mesh geometry passed to `needsMesh` workers.
  WorkerShm mesh_shm;
  uint64_t last_mesh_version = 0;
  uint64_t reload_gen = 0;

  // Differential node output cache: skips worker IPC & GPU re-render when
  // inputs (dimensions, time, params, camera, reload_gen) are unchanged.
  std::string cached_sig;
  filament::Texture* cached_color_tex = nullptr;
  uint32_t cached_rw = 0, cached_rh = 0;
  bool cached_premul = false;
  bool cached_bottom_up = false;
  bool cached_has_depth = false;
  uint64_t cache_hits = 0;

  // Zero-copy GPU frame history cache for NEEDS_FEEDBACK workers: enables
  // instant O(1) GPU-blit scrubbing without re-simulating previously computed
  // frames, with bounded VRAM LRU eviction and differential rev invalidation.
  struct FeedbackFrame {
    WGPUTexture wgpu = nullptr;
    uint32_t w = 0, h = 0;
    bool premul = false;
    bool bottom_up = false;
    std::string causal_sig;
    uint64_t doc_rev = 0;
    uint64_t lru_tick = 0;
  };
  std::map<int, FeedbackFrame> feedback_cache;
  size_t feedback_cache_bytes = 0;
  uint64_t feedback_lru_clock = 0;
  int last_feedback_frame = -1;
  uint32_t last_feedback_w = 0, last_feedback_h = 0;
  uint64_t last_feedback_rev = 0;
  uint64_t feedback_cache_hits = 0;
  uint64_t feedback_cache_misses = 0;

  std::optional<std::string> stuck;
  bool reported = false;
  bool use_half_preview = false;
  long long stamp = -1;
  int seen = -1;

  std::string numbers_key() const {
    return instance_id.empty() ? file : instance_id + ":" + file;
  }

  ~WorkerFxRun();
};

// Returns true if `file` matches a runner extension in shelves/runners/runners.json.
bool worker_fx_is(const std::string& file);
std::string worker_fx_title(const std::string& file);
std::vector<ScriptParameter> worker_fx_parameters(const std::string& file);

// Queries the runner's `describe` metadata (cached by file mtime).
WorkerDescribe worker_fx_describe(const std::string& file);

std::shared_ptr<WorkerFxRun> worker_fx_open(Stage& s, const std::string& entry);

// Temporal causal feedback cache queries (used by causal timeline roll-up).
bool worker_fx_has_cached_frame(const Stage& s, const WorkerFxRun& r,
                                int frame);
int worker_fx_last_feedback_frame(const Stage& s, const WorkerFxRun& r);
void worker_fx_clear_feedback_cache(WorkerFxRun& r);

void worker_fx_draw_step(Stage& s, WorkerFxRun& r, filament::Texture* from,
                         filament::RenderTarget* to,
                         const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                         filament::Texture* depth_in = nullptr,
                         const WorkerMeshInput* mesh_in = nullptr,
                         const WorkerAudioInput* audio_in = nullptr);

// Headless CPU buffer render (straight RGBA8 in -> straight RGBA8 out + optional
// linear float32 depth) using a persistent WorkerFxRun.
bool worker_fx_render_buffer(WorkerFxRun& r, const uint8_t* in_rgba,
                             uint32_t w, uint32_t h, double time_sec,
                             double duration_sec, int frame, double fps,
                             const std::map<std::string, double>& params,
                             std::vector<uint8_t>& out_rgba,
                             std::string& error, int timeout_ms = 5000,
                             std::vector<float>* out_depth = nullptr,
                             const WorkerAudioInput* audio_in = nullptr);

// Runs a one-shot `analyze` op on a worker script and returns its JSON result.
bool worker_fx_analyze(const std::string& file, const std::string& payload_json,
                       std::string& result_json, std::string& error,
                       int timeout_ms = 120000);

// Returns space-separated single-suffix file extensions registered in
// shelves/runners/runners.json (e.g. ".py .js .ts .blend") for shelf discovery.
std::string worker_fx_extensions();

// Returns a JSON array describing every configured external worker runner, its
// detected runtime executable, and live process status (for Settings > Workers).
std::string worker_fx_status_json();
// Stops active pooled daemons for `runner_id` (or all daemons when empty).
// Returns the number of stopped daemon processes.
int worker_fx_stop(const std::string& runner_id);
// Overrides the detected runtime executable path for `runner_id` (empty clears).
void worker_fx_set_override(const std::string& runner_id,
                            const std::string& exe_path);

void register_worker_fx_runtime();

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_FX_H_
