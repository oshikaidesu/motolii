// Compute-shader stack that deforms any 3D Mesh's vertices and normals on the
// GPU each frame (Blender-style modifier stack). See layer_fx.h.
#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "shelf/wgsl_attributes.h"
#include "gpu/compute_interop.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/layer_effects/layer_fx.h"

namespace motolii {

namespace {

std::string points_text(const std::string& file) {
  return wgsl_strip_ui_attributes(read_text(file));
}

const std::string& kFrames() {
  static const std::string text =
      read_text(doc_engine("stage/layer_effects/layer_points_frames.wgsl"));
  return text;
}

constexpr auto kStatThrottle = std::chrono::milliseconds(250);

bool wgsl_uses_time(const std::string& text) {
  size_t pos = 0;
  while ((pos = text.find(".time", pos)) != std::string::npos) {
    const size_t after = pos + 5;
    if (after >= text.size() ||
        (!std::isalnum((unsigned char)text[after]) && text[after] != '_'))
      return true;
    pos = after;
  }
  return false;
}

struct CompiledPoints {
  std::filesystem::file_time_type stamp;
  std::chrono::steady_clock::time_point lastStat{};
  interop::Program* program = nullptr;
  uint64_t generation = 0;
  bool compiled = false;
  bool writesNormals = false;
  bool stateful = false;
  bool pingPongState = false;
  bool usesTime = false;
  bool usesAudio = false;
  std::vector<ScreenUniformField> uniformFields;
  uint32_t uniformBytes = 0;
};

std::mutex& points_cache_lock() {
  static std::mutex lock;
  return lock;
}

std::map<std::pair<filament::Engine*, std::string>, CompiledPoints>&
points_program_cache() {
  static std::map<std::pair<filament::Engine*, std::string>, CompiledPoints> c;
  return c;
}

std::map<filament::Engine*, interop::Program*>& frames_program_cache() {
  static std::map<filament::Engine*, interop::Program*> c;
  return c;
}

void points_programs_drop_stage(Stage& s) {
  points_programs_drop(s.engine);
}

// Compiles and caches each points compute shader per (engine, file, mtime).
CompiledPoints points_program(Stage& s, const std::string& file) {
  s.pointsDrop = points_programs_drop_stage;
  std::lock_guard<std::mutex> hold(points_cache_lock());
  auto& cache = points_program_cache();
  auto& entry = cache[{s.engine, file}];
  const auto now = std::chrono::steady_clock::now();
  if (entry.compiled && (now - entry.lastStat) < kStatThrottle) return entry;
  entry.lastStat = now;
  std::error_code wrong;
  const auto stamp = std::filesystem::last_write_time(file, wrong);
  if (!entry.compiled || entry.stamp != stamp) {
    if (entry.program) interop::free_program(s.engine, entry.program);
    entry.program = nullptr;
    entry.compiled = true;
    static uint64_t nextGen = 1;
    entry.generation = nextGen++;
    entry.stamp = stamp;
    const std::string text = points_text(file);
    entry.pingPongState = text.find("@binding(16)") != std::string::npos;
    entry.stateful = entry.pingPongState ||
                     text.find("--stateful") != std::string::npos ||
                     text.find("@binding(14)") != std::string::npos;
    entry.usesTime = wgsl_uses_time(text);
    entry.usesAudio = text.find(".audio") != std::string::npos ||
                      text.find(".beat") != std::string::npos;
    entry.uniformFields.clear();
    entry.uniformBytes = 0;
    screen_reflect_uniform(text, entry.uniformFields, entry.uniformBytes);
    using interop::Kind;
    const Kind slots[9] = {Kind::UNIFORM, Kind::STORAGE, Kind::STORAGE,
                           Kind::STORAGE, Kind::STORAGE, Kind::STORAGE,
                           Kind::STORAGE, Kind::STORAGE, Kind::STORAGE};
    const int slotCount = entry.pingPongState ? 9 : (entry.stateful ? 8 : 7);
    if (s.dawn && s.dawn->validate_wgsl(text.c_str())) {
      entry.program =
          interop::program(s.engine, "points", text.c_str(), slots, slotCount);
    }
    entry.writesNormals = text.find("@binding(10)") != std::string::npos;
  }
  return entry;
}

interop::Program* frames_program(Stage& s) {
  s.pointsDrop = points_programs_drop_stage;
  std::lock_guard<std::mutex> hold(points_cache_lock());
  auto& cache = frames_program_cache();
  auto& prog = cache[s.engine];
  if (!prog && s.dawn && s.dawn->validate_wgsl(kFrames().c_str())) {
    const interop::Kind two[2] = {interop::Kind::STORAGE,
                                  interop::Kind::STORAGE};
    prog = interop::program(s.engine, "frames", kFrames().c_str(), two, 2);
  }
  return prog;
}

struct PointsSlot {
  interop::Program* program = nullptr;
  uint64_t programGen = 0;
  interop::Buffer* knobs = nullptr;
  uint32_t knobBytes = 0;
  interop::Buffer* inPos = nullptr;
  interop::Buffer* outPos = nullptr;
  interop::Buffer* inNrm = nullptr;
  interop::Buffer* outNrm = nullptr;
  interop::Buffer* curState = nullptr;
  interop::Buffer* prevState = nullptr;
  interop::Set* set = nullptr;
  std::vector<float> knobBuf;
  std::vector<float> lastKnobs;
};

struct ActivePointsStep {
  CompiledPoints compiled;
  const PointsStep* step = nullptr;
};

// Packs uniform fields using Tint-reflected offsets so vec2/vec4/auto fields
// (time, dt, frame, vertexCount, reset, audio, beat, grid) stay spec-aligned.
void pack_points_knobs(const Stage& s, const CompiledPoints& cp,
                       const PointsStep& st, uint32_t n, float dt,
                       bool resetState, std::vector<float>& out) {
  out.clear();
  if (cp.uniformBytes == 0 || cp.uniformFields.empty()) {
    if (cp.stateful) {
      out.push_back((float)s.now);
      out.push_back(dt);
      out.push_back((float)n);
      out.push_back(resetState ? 1.f : 0.f);
    } else {
      out.push_back((float)s.now);
    }
    out.insert(out.end(), st.knobs.begin(), st.knobs.end());
    out.resize((out.size() + 3) / 4 * 4, 0.f);
    return;
  }
  const size_t nFloats = ((cp.uniformBytes + 15u) & ~15u) / sizeof(float);
  out.assign(nFloats, 0.f);
  const auto writeSlot = [&](size_t idx, float val, bool isInt) {
    if (idx >= out.size()) return;
    if (isInt) {
      const int32_t iv = (int32_t)std::lround(val);
      std::memcpy(&out[idx], &iv, sizeof(iv));
    } else {
      out[idx] = val;
    }
  };
  const double fps = screen_rate(s);
  const float frameNum = (float)std::llround(std::max(0.0, s.now) * fps);
  size_t posCursor = 0;
  for (const ScreenUniformField& f : cp.uniformFields) {
    const size_t base = f.offset / sizeof(float);
    if (f.name == "time") {
      writeSlot(base, (float)s.now, f.isInt);
    } else if (f.name == "dt") {
      writeSlot(base, dt, f.isInt);
    } else if (f.name == "frame") {
      writeSlot(base, frameNum, f.isInt);
    } else if (f.name == "vertexCount") {
      writeSlot(base, (float)n, f.isInt);
    } else if (f.name == "reset") {
      writeSlot(base, resetState ? 1.f : 0.f, f.isInt);
    } else if (f.name == "beat") {
      writeSlot(base, st.beat, f.isInt);
    } else if (f.name == "audio") {
      for (uint32_t c = 0; c < f.count && c < 4; ++c)
        writeSlot(base + c, st.audio[c], f.isInt);
    } else if (f.name == "grid") {
      for (uint32_t c = 0; c < f.count && c < 2; ++c)
        writeSlot(base + c, st.grid[c], f.isInt);
    } else {
      static constexpr char kAxes[4] = {'x', 'y', 'z', 'w'};
      for (uint32_t c = 0; c < f.count && c < 4; ++c) {
        const std::string key =
            f.count == 1 ? f.name : f.name + "_" + kAxes[c];
        float v = 0.f;
        if (const auto it = st.namedKnobs.find(key); it != st.namedKnobs.end())
          v = it->second;
        else if (posCursor < st.knobs.size())
          v = st.knobs[posCursor++];
        writeSlot(base + c, v, f.isInt);
      }
    }
  }
}

}  // namespace

// GPU ping-pong buffers and bound descriptor sets for one deformed mesh.
struct PointsFx {
  filament::Engine* engine = nullptr;
  // Read-only undeformed source buffers; never written by compute passes so
  // multi-pass ping-pong never corrupts base geometry across frames.
  interop::Buffer *srcPos = nullptr, *srcNrm = nullptr;
  interop::Buffer *posA = nullptr, *posB = nullptr;
  interop::Buffer *nrmA = nullptr, *nrmB = nullptr;
  interop::Buffer* tangents = nullptr;
  interop::Buffer *stateA = nullptr, *stateB = nullptr;
  int stateFront = 0;
  interop::Buffer *meshPos = nullptr, *meshFrames = nullptr, *meshUvs = nullptr;
  interop::Set *framesA = nullptr, *framesB = nullptr;
  filament::VertexBuffer* vb = nullptr;
  filament::VertexBuffer* seen = nullptr;
  uint64_t meshRev = UINT64_MAX;
  std::vector<PointsSlot> slots;
  std::vector<ActivePointsStep> active;
  std::vector<float> tangentsCpu;
  uint32_t lastN = 0;
  size_t lastStepCount = 0;
  double lastDeformTime = -1.0;
  bool deformed = false;
  bool stateInit = false;
  double lastTime = -1.0;

  void releaseGpu() {
    for (PointsSlot& slot : slots) {
      interop::free_set(engine, slot.set);
      interop::free_buffer(engine, slot.knobs, true);
    }
    slots.clear();
    interop::free_set(engine, framesA), framesA = nullptr;
    interop::free_set(engine, framesB), framesB = nullptr;
    interop::free_buffer(engine, srcPos, true), srcPos = nullptr;
    interop::free_buffer(engine, srcNrm, true), srcNrm = nullptr;
    interop::free_buffer(engine, posA, true), posA = nullptr;
    interop::free_buffer(engine, posB, true), posB = nullptr;
    interop::free_buffer(engine, nrmA, true), nrmA = nullptr;
    interop::free_buffer(engine, nrmB, true), nrmB = nullptr;
    interop::free_buffer(engine, tangents, true), tangents = nullptr;
    interop::free_buffer(engine, stateA, true), stateA = nullptr;
    interop::free_buffer(engine, stateB, true), stateB = nullptr;
    stateFront = 0;
    interop::free_buffer(engine, meshPos, false), meshPos = nullptr;
    interop::free_buffer(engine, meshFrames, false), meshFrames = nullptr;
    interop::free_buffer(engine, meshUvs, false), meshUvs = nullptr;
    lastN = 0;
    lastStepCount = 0;
    lastDeformTime = -1.0;
    deformed = false;
  }
};

bool points_is(const std::string& file) {
  if (file.size() < 5 || file.compare(file.size() - 5, 5, ".wgsl") != 0)
    return false;
  // Asked for every file of every layer each frame: throttle stat to 250ms.
  struct KnownEntry {
    std::filesystem::file_time_type stamp;
    std::chrono::steady_clock::time_point lastStat{};
    bool isMeshCompute = false;
  };
  static std::mutex lock;
  static std::map<std::string, KnownEntry> known;
  std::lock_guard<std::mutex> hold(lock);
  const auto now = std::chrono::steady_clock::now();
  auto at = known.find(file);
  if (at != known.end() && (now - at->second.lastStat) < kStatThrottle)
    return at->second.isMeshCompute;
  std::error_code wrong;
  const auto stamp = std::filesystem::last_write_time(file, wrong);
  if (at == known.end() || at->second.stamp != stamp) {
    const std::string src = points_text(file);
    // General-purpose 2D/storage-texture compute shaders belong to ScreenFx,
    // not 3D mesh vertex deformers.
    const bool isMeshCompute =
        src.find("@compute") != std::string::npos &&
        src.find("--compute") == std::string::npos &&
        src.find("texture_storage_2d") == std::string::npos &&
        src.find("@fragment") == std::string::npos;
    at = known.insert_or_assign(file, KnownEntry{stamp, now, isMeshCompute})
             .first;
  } else {
    at->second.lastStat = now;
  }
  return at->second.isMeshCompute;
}

void points_fx_free(PointsFx*& state) {
  if (state) state->releaseGpu();
  delete state;
  state = nullptr;
}

void mesh_points_restore(Stage& s, Mesh* m, PointsFx*& state) {
  if (!state || !state->deformed || !m || !m->objects || !m->vb ||
      m->pos.empty()) {
    if (state) state->deformed = false;
    return;
  }
  const size_t n = m->pos.size();
  interop::upload_buffer(s.engine, m->object[0], m->pos.data(),
                         n * sizeof(float) * 3);
  if (m->quat.size() == n)
    interop::upload_buffer(s.engine, m->object[1], m->quat.data(),
                           n * sizeof(float) * 4);
  state->deformed = false;
}

void ensure_points_buffers(Stage& s, Mesh* m, PointsFx& p, uint32_t cap) {
  using interop::Kind;
  p.releaseGpu();
  p.meshPos = interop::buffer(s.engine, m->object[0]);
  p.meshFrames = interop::buffer(s.engine, m->object[1]);
  p.meshUvs = interop::buffer(s.engine, m->object[2]);
  const uint32_t three = cap * 3 * (uint32_t)sizeof(float);
  p.srcPos = interop::buffer(s.engine, Kind::STORAGE, three);
  p.srcNrm = interop::buffer(s.engine, Kind::STORAGE, three);
  p.posA = interop::buffer(s.engine, Kind::STORAGE, three);
  p.posB = interop::buffer(s.engine, Kind::STORAGE, three);
  p.nrmA = interop::buffer(s.engine, Kind::STORAGE, three);
  p.nrmB = interop::buffer(s.engine, Kind::STORAGE, three);
  p.tangents = interop::buffer(s.engine, Kind::STORAGE,
                               cap * 4 * (uint32_t)sizeof(float));
  p.stateA = interop::buffer(s.engine, Kind::STORAGE,
                             cap * 4 * (uint32_t)sizeof(float));
  p.stateB = interop::buffer(s.engine, Kind::STORAGE,
                             cap * 4 * (uint32_t)sizeof(float));
  p.stateFront = 0;
  if (interop::Program* fp = frames_program(s)) {
    interop::Buffer* const twoA[2] = {p.nrmA, p.meshFrames};
    interop::Buffer* const twoB[2] = {p.nrmB, p.meshFrames};
    p.framesA = interop::set(s.engine, fp, twoA);
    p.framesB = interop::set(s.engine, fp, twoB);
  }
  p.vb = m->vb;
  p.meshRev = UINT64_MAX;
  p.stateInit = false;
  p.lastTime = -1.0;
}

void upload_points_source(Stage& s, Mesh* m, PointsFx& p, uint32_t n) {
  p.tangentsCpu.resize((size_t)n * 4);
  for (uint32_t i = 0; i < n; ++i) {
    const filament::math::quatf q =
        i < m->quat.size() ? m->quat[i]
                           : filament::math::quatf{1.f, 0.f, 0.f, 0.f};
    p.tangentsCpu[4 * i] = 1 - 2 * (q.y * q.y + q.z * q.z);
    p.tangentsCpu[4 * i + 1] = 2 * (q.x * q.y + q.w * q.z);
    p.tangentsCpu[4 * i + 2] = 2 * (q.x * q.z - q.w * q.y);
    p.tangentsCpu[4 * i + 3] = q.w < 0 ? -1.f : 1.f;
  }
  interop::write(s.engine, p.srcPos, m->pos.data(), n * 3 * sizeof(float));
  if (m->nrm.size() >= n) {
    interop::write(s.engine, p.srcNrm, m->nrm.data(), n * 3 * sizeof(float));
  } else {
    std::vector<filament::math::float3> padded(n, {0.f, 0.f, 1.f});
    std::copy(m->nrm.begin(), m->nrm.end(), padded.begin());
    interop::write(s.engine, p.srcNrm, padded.data(), n * 3 * sizeof(float));
  }
  interop::write(s.engine, p.tangents, p.tangentsCpu.data(),
                 n * 4 * sizeof(float));
  p.meshRev = m->revision;
}

void dispatch_points_step(Stage& s, PointsFx& p, PointsSlot& slot,
                          const CompiledPoints& cp, const PointsStep& st,
                          uint32_t n, float dt, bool resetState, bool sameTime,
                          interop::Buffer* curPos, interop::Buffer* outPos,
                          interop::Buffer* curNrm, interop::Buffer* outNrm) {
  auto& knobs = slot.knobBuf;
  pack_points_knobs(s, cp, st, n, dt, resetState, knobs);
  const uint32_t knobBytes = (uint32_t)(knobs.size() * sizeof(float));
  if (!slot.knobs || slot.knobBytes != knobBytes) {
    interop::free_buffer(s.engine, slot.knobs, true);
    interop::free_set(s.engine, slot.set);
    slot.knobs = interop::buffer(s.engine, interop::Kind::UNIFORM, knobBytes);
    slot.knobBytes = knobBytes;
    slot.set = nullptr;
  }
  interop::Buffer* const prevSt = p.stateFront == 0 ? p.stateA : p.stateB;
  interop::Buffer* const curSt =
      cp.pingPongState ? (p.stateFront == 0 ? p.stateB : p.stateA) : prevSt;
  if (!slot.set || slot.program != cp.program ||
      slot.programGen != cp.generation || slot.inPos != curPos ||
      slot.outPos != outPos || slot.inNrm != curNrm || slot.outNrm != outNrm ||
      slot.curState != curSt || slot.prevState != prevSt) {
    interop::free_set(s.engine, slot.set);
    interop::Buffer* const all[9] = {slot.knobs, curPos,  p.meshUvs,
                                     outPos,     curNrm,  outNrm,
                                     p.tangents, curSt,   prevSt};
    slot.set = interop::set(s.engine, cp.program, all);
    slot.program = cp.program;
    slot.programGen = cp.generation;
    slot.inPos = curPos;
    slot.outPos = outPos;
    slot.inNrm = curNrm;
    slot.outNrm = outNrm;
    slot.curState = curSt;
    slot.prevState = prevSt;
  }
  interop::write(s.engine, slot.knobs, knobs.data(), knobBytes);
  interop::run(s.engine, cp.program, slot.set, (n + 63) / 64);
  if (cp.pingPongState && !sameTime) p.stateFront = 1 - p.stateFront;
  slot.lastKnobs = st.knobs;
}

void mesh_points_deform(Stage& s, Mesh* m,
                        const std::vector<PointsStep>& steps,
                        PointsFx*& state) {
  if (steps.empty()) {
    mesh_points_restore(s, m, state);
    return;
  }
  if (!m || !m->objects || !m->vb || m->pos.empty() || !m->object[0] ||
      !m->object[1] || !m->object[2])
    return;
  if (!state) state = new PointsFx;
  PointsFx& p = *state;
  // Buffers made in this pass are not on the GPU until a frame has begun with
  // them (see thing_fx_solid): they are written from the next pass on.
  if (p.seen != m->vb) {
    p.seen = m->vb;
    return;
  }
  auto& active = p.active;
  active.clear();
  for (const PointsStep& st : steps) {
    if (st.file.empty()) continue;
    CompiledPoints cp = points_program(s, st.file);
    if (cp.program) active.push_back({cp, &st});
  }
  if (active.empty()) {
    mesh_points_restore(s, m, state);
    return;
  }
  const uint32_t n = (uint32_t)m->pos.size();
  const uint32_t cap = std::max(m->vbRoom, n);
  if (cap == 0) return;
  p.engine = s.engine;
  const bool vbChanged = p.vb != m->vb || n > m->vbRoom;
  const bool anyStateful = std::any_of(
      active.begin(), active.end(),
      [](const ActivePointsStep& a) { return a.compiled.stateful; });
  const bool anyAudio = std::any_of(
      active.begin(), active.end(),
      [](const ActivePointsStep& a) { return a.compiled.usesAudio; });

  if (!vbChanged && p.deformed && p.meshRev == m->revision && p.lastN == n &&
      !anyStateful && !anyAudio && p.lastStepCount == active.size() &&
      p.slots.size() >= active.size()) {
    bool unchanged = true;
    for (size_t k = 0; k < active.size(); ++k) {
      const CompiledPoints& cp = active[k].compiled;
      const PointsSlot& slot = p.slots[k];
      if (slot.program != cp.program || slot.programGen != cp.generation ||
          (cp.usesTime && p.lastDeformTime != s.now) ||
          slot.lastKnobs != active[k].step->knobs) {
        unchanged = false;
        break;
      }
    }
    if (unchanged) {
      p.lastTime = s.now;
      return;
    }
  }

  if (vbChanged) ensure_points_buffers(s, m, p, cap);
  if (p.slots.size() < active.size()) p.slots.resize(active.size());

  const bool resetState =
      !p.stateInit || p.lastTime < 0.0 || s.now <= 0.001 || s.now < p.lastTime - 0.001;
  const bool sameTime =
      !resetState && p.lastTime >= 0.0 && std::fabs(s.now - p.lastTime) < 1e-6;
  const float dt =
      sameTime
          ? 0.f
          : (p.lastTime >= 0.0 && s.now > p.lastTime)
                ? (float)std::clamp(s.now - p.lastTime, 1.0 / 240.0, 0.1)
                : (float)(1.0 / std::max(1.0, s.frames > 0.0 ? s.frames : 60.0));
  p.lastTime = s.now;
  if (anyStateful && resetState) {
    std::vector<float> zeros((size_t)n * 4, 0.f);
    interop::write(s.engine, p.stateA, zeros.data(),
                   n * 4 * (uint32_t)sizeof(float));
    interop::write(s.engine, p.stateB, zeros.data(),
                   n * 4 * (uint32_t)sizeof(float));
    p.stateFront = 0;
    p.stateInit = true;
  }

  if (vbChanged || p.meshRev != m->revision) upload_points_source(s, m, p, n);

  interop::Buffer* curPos = p.srcPos;
  interop::Buffer* curNrm = p.srcNrm;
  bool wroteNormals = false;

  for (size_t k = 0; k < active.size(); ++k) {
    const CompiledPoints& cp = active[k].compiled;
    interop::Buffer* const outPos =
        (k + 1 == active.size()) ? p.meshPos
                                 : (curPos == p.posA ? p.posB : p.posA);
    interop::Buffer* const outNrm = (curNrm == p.nrmA ? p.nrmB : p.nrmA);
    dispatch_points_step(s, p, p.slots[k], cp, *active[k].step, n, dt,
                         resetState, sameTime, curPos, outPos, curNrm, outNrm);
    curPos = outPos;
    if (cp.writesNormals) {
      curNrm = outNrm;
      wroteNormals = true;
    }
  }

  if (wroteNormals) {
    if (interop::Program* fp = frames_program(s)) {
      interop::Set* fset = (curNrm == p.nrmA) ? p.framesA : p.framesB;
      if (fset) interop::run(s.engine, fp, fset, (n + 63) / 64);
    }
  }
  p.lastN = n;
  p.lastStepCount = active.size();
  p.lastDeformTime = s.now;
  p.deformed = true;
}

void points_programs_drop(filament::Engine* engine) {
  if (!engine) return;
  std::lock_guard<std::mutex> hold(points_cache_lock());
  auto& pc = points_program_cache();
  for (auto it = pc.begin(); it != pc.end();) {
    if (it->first.first == engine) {
      if (it->second.program) interop::free_program(engine, it->second.program);
      it = pc.erase(it);
    } else ++it;
  }
  auto& fc = frames_program_cache();
  if (auto it = fc.find(engine); it != fc.end()) {
    if (it->second) interop::free_program(engine, it->second);
    fc.erase(it);
  }
}

}  // namespace motolii
