// Implements screen_interop.h.
#include "screen_interop.h"

#include <backend/DescriptorSetOffsetArray.h>
#include <backend/PipelineState.h>
#include <backend/Program.h>
#include <filament/Engine.h>
#include <filament/IndexBuffer.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <filament/VertexBuffer.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <vector>

#include "details/Engine.h"
#include "details/IndexBuffer.h"
#include "details/RenderTarget.h"
#include "details/Texture.h"
#include "details/VertexBuffer.h"
#include "gpu_interop.h"

namespace interop {
using namespace filament;
using namespace filament::backend;

// Vertex shader for Filament's full-screen triangle. The position arrives at
// location 0 and runs from (-1,-1) past the far corners. The uv is derived from
// it with (0,0) at the top left.
static const char* const sVertex = R"(
struct Out { @builtin(position) position: vec4f, @location(0) uv: vec2f };
@vertex fn main(@location(0) p: vec4f) -> Out {
  var o: Out;
  o.position = vec4f(p.xy, 0.0, 1.0);
  o.uv = vec2f(0.5 * p.x + 0.5, 0.5 - 0.5 * p.y);
  return o;
}
)";

// Vertex shader for mesh passes. The position (x, y, z, w) is passed through
// unchanged, so the GPU's divide by w lays the image in perspective. The colour
// and uv follow. The attribute locations are the ones Filament's WebGPU backend
// assigns: shaderLocation equals the attribute index, so POSITION is 0, COLOR
// is 2 and UV0 is 3. See WebGPUVertexBufferInfo.cpp.
static const char* const sMeshVertex = R"(
struct Out { @builtin(position) position: vec4f, @location(0) uv: vec2f, @location(1) colour: vec4f };
@vertex fn main(@location(0) p: vec4f, @location(2) c: vec4f, @location(3) uv: vec2f) -> Out {
  var o: Out;
  o.position = p;
  o.uv = uv;
  o.colour = c;
  return o;
}
)";

// Thread-safe freelist for uniform upload staging blocks so per-pass parameter
// writes avoid repeated calloc/free while remaining safe across Screen drop.
struct ParamPool {
  uint32_t bytes = 0;
  std::mutex lock;
  std::vector<void*> freeList;
  explicit ParamPool(uint32_t b) : bytes(b) {}
  ~ParamPool() {
    for (void* p : freeList) std::free(p);
  }
  void* acquire() {
    std::lock_guard<std::mutex> hold(lock);
    if (!freeList.empty()) {
      void* p = freeList.back();
      freeList.pop_back();
      return p;
    }
    return std::malloc(bytes);
  }
  void release(void* p) {
    std::lock_guard<std::mutex> hold(lock);
    if (freeList.size() < 512) {
      freeList.push_back(p);
      return;
    }
    std::free(p);
  }
};

// Key for per-Screen descriptor set caching (uniform offset is supplied
// dynamically via DYNAMIC_OFFSET, so one set serves every pass using the same
// textures, sampler, and parameter buffer).
struct SetKey {
  static constexpr int kInline = 8;
  int count = 0;
  int sampler = 0;
  uint32_t bufId = 0;
  uintptr_t ptrs[kInline] = {};
  uint32_t ids[kInline] = {};
  uint32_t dims[kInline] = {};
  bool operator==(const SetKey& o) const {
    if (count != o.count || sampler != o.sampler || bufId != o.bufId)
      return false;
    for (int i = 0; i < count; ++i)
      if (ptrs[i] != o.ptrs[i] || ids[i] != o.ids[i] || dims[i] != o.dims[i])
        return false;
    return true;
  }
};

struct SetKeyHash {
  size_t operator()(const SetKey& k) const {
    uint64_t h = 14695981039346656037ull;
    const auto mix = [&](uint64_t v) { h = (h ^ v) * 1099511628211ull; };
    mix((uint64_t)k.count);
    mix((uint64_t)k.sampler);
    mix((uint64_t)k.bufId);
    for (int i = 0; i < k.count; ++i) {
      mix((uint64_t)k.ptrs[i]);
      mix(((uint64_t)k.ids[i] << 32) | k.dims[i]);
    }
    return (size_t)h;
  }
};

// Global generation bumped whenever Motolii destroys textures so cached
// descriptor sets can never alias a recycled 4-bit-age Filament handle.
static std::atomic<uint64_t> gTextureGen{1};
// Tracks destroyed descriptor sets to prevent HandleAllocator overflow during
// heavy script bursts (e.g. 30,000 uncached draws/frame).
static std::atomic<uint32_t> gDestroyedSince{0};

// A compiled shader with the buffers its passes share.
struct Screen {
  ProgramHandle program;
  DescriptorSetLayoutHandle layout;
  int textureCount = 1;
  unsigned depthMask = 0;
  // Parameters of all passes in one buffer, each pass at its own offset. A pass
  // may be written several times in one frame, and a single shared slot would
  // show only the last write. This follows Filament's per-renderable uniforms,
  // one buffer with an offset per renderable (FScene's mRenderableUBO). One
  // buffer per pass would need one handle per pass, which overflows the
  // driver's handle arena when a script draws 30,000 times a frame.
  BufferObjectHandle parameters;
  // parameterRoom is the number of passes the buffer has room for.
  // parameterStride is the distance between consecutive passes, rounded up to
  // the device's uniform offset alignment.
  uint32_t parameterRoom = 0, parameterStride = 0;
  uint32_t parameterBytes = 0;
  std::shared_ptr<ParamPool> paramPool;
  uint64_t cacheGen = 0;
  std::unordered_map<SetKey, DescriptorSetHandle, SetKeyHash> setCache;
  // Vertex and index buffers and the render primitive made from them, with the
  // number of corners they have room for.
  struct Mesh {
    VertexBuffer* vb = nullptr;
    IndexBuffer* ib = nullptr;
    RenderPrimitiveHandle primitive;
    uint32_t room = 0;
  };
  // Corners of all passes in one mesh, stored one pass after another in draw
  // order and restarting from 0 each frame. Each pass draws from its own range.
  // As with the parameters, a separate mesh per pass would take three handles
  // each.
  Mesh corners;
  // Index of the first corner for the next pass.
  uint32_t cursor = 0;
  bool mesh = false;
};

// Returns the driver command stream of `engine`.
static DriverApi& driver(Engine* engine) {
  return downcast(engine)->getDriverApi();
}

static void destroySet(Engine* engine, DriverApi& d,
                       DescriptorSetHandle&& set) {
  d.destroyDescriptorSet(std::move(set));
  if (gDestroyedSince.fetch_add(1, std::memory_order_relaxed) + 1 >= 4096) {
    gDestroyedSince.store(0, std::memory_order_relaxed);
    engine->flushAndWait();
  }
}

static void clearSetCache(Engine* engine, Screen* s) {
  if (s->setCache.empty()) return;
  DriverApi& d = driver(engine);
  for (auto& [k, handle] : s->setCache)
    destroySet(engine, d, std::move(handle));
  s->setCache.clear();
}

// Returns whether Dawn accepts the fragment shader. The shader module is
// created once on Filament's own device, on its driver thread, inside an error
// scope. On failure the message is stored in `why` if it is not null. Returns
// true when there is no WebGPU device.
static bool takes(Engine* engine, const char* fragment, std::string* why) {
  WGPUDevice device = (WGPUDevice)interop::device(engine);
  WGPUInstance instance = (WGPUInstance)interop::instance(engine);
  if (!device || !instance) return true;
  struct Said {
    std::atomic<bool> done{false};
    bool ok = false;
    std::string message;
  };
  auto said = std::make_shared<Said>();
  // Keep a heap-allocated shared_ptr alive across any delayed Dawn callback to prevent UAF on timeout.
  auto* cb_holder = new std::shared_ptr<Said>(said);
  interop::on_driver(engine, [&] {
    wgpuDevicePushErrorScope(device, WGPUErrorFilter_Validation);
    WGPUShaderSourceWGSL code{};
    code.chain.sType = WGPUSType_ShaderSourceWGSL;
    code.code = {fragment, WGPU_STRLEN};
    WGPUShaderModuleDescriptor built{};
    built.nextInChain = &code.chain;
    WGPUShaderModule module = wgpuDeviceCreateShaderModule(device, &built);
    WGPUPopErrorScopeCallbackInfo told{};
    told.mode = WGPUCallbackMode_AllowProcessEvents;
    told.callback = [](WGPUPopErrorScopeStatus, WGPUErrorType type,
                       WGPUStringView message, void* to, void*) {
      auto* holder = static_cast<std::shared_ptr<Said>*>(to);
      Said& s = **holder;
      s.ok = type == WGPUErrorType_NoError;
      if (!s.ok && message.data)
        s.message.assign(message.data, message.length == WGPU_STRLEN
                                           ? std::strlen(message.data)
                                           : message.length);
      s.done.store(true, std::memory_order_release);
      delete holder;
    };
    told.userdata1 = cb_holder;
    wgpuDevicePopErrorScope(device, told);
    // Dawn normally reports within a moment; wait two seconds at most.
    for (int i = 0; i < 40000 && !said->done.load(std::memory_order_acquire);
         ++i) {
      wgpuInstanceProcessEvents(instance);
      if (!said->done.load(std::memory_order_acquire))
        std::this_thread::sleep_for(std::chrono::microseconds(50));
    }
    if (module) wgpuShaderModuleRelease(module);
  });
  engine->flushAndWait();
  if (!said->done.load(std::memory_order_acquire)) {
    if (why) *why = "shader validation timed out";
    return false;
  }
  if (!said->ok && why) *why = said->message;
  return said->ok;
}

// Creates the program and descriptor layout for the shader. Returns nullptr if
// Dawn rejects it. Parameter size is rounded up to a multiple of 16 bytes.
Screen* screen(Engine* engine, const char* name, const char* fragment,
               uint32_t parameterBytes, std::string* why, int textureCount,
               unsigned layered, bool mesh, unsigned depthMask) {
  if (!takes(engine, fragment, why)) return nullptr;
  DriverApi& d = driver(engine);
  auto* s = new Screen;
  s->parameterBytes = (parameterBytes + 15u) & ~15u;
  s->textureCount = textureCount < 1 ? 1 : textureCount;
  s->depthMask = depthMask;
  s->mesh = mesh;
  backend::Program p;
  p.shaderLanguage(ShaderLanguage::WGSL);
  p.diagnostics(
      utils::CString(name),
      [](utils::CString const&,
         utils::io::ostream& out) -> utils::io::ostream& { return out; });
  p.shader(ShaderStage::VERTEX, mesh ? sMeshVertex : sVertex,
           std::strlen(mesh ? sMeshVertex : sVertex) + 1);
  p.shader(ShaderStage::FRAGMENT, fragment, std::strlen(fragment) + 1);
  const size_t n = (size_t)s->textureCount + 1;
  backend::Program::DescriptorBindingsInfo bindings =
      backend::Program::DescriptorBindingsInfo::with_capacity(n);
  backend::DescriptorSetLayout layout;
  layout.label = utils::CString(name);
  layout.descriptors =
      utils::FixedCapacityVector<DescriptorSetLayoutDescriptor>::with_capacity(
          n);
  for (int i = 0; i < s->textureCount; ++i) {
    const DescriptorType kind =
        (depthMask >> i) & 1u
            ? DescriptorType::SAMPLER_2D_DEPTH
        : (layered >> i) & 1u
            ? DescriptorType::SAMPLER_2D_ARRAY_FLOAT
            : DescriptorType::SAMPLER_2D_FLOAT;
    bindings.push_back(
        {utils::CString("picture"), kind, descriptor_binding_t(i)});
    layout.descriptors.push_back(
        {kind, ShaderStageFlags::FRAGMENT, descriptor_binding_t(i)});
  }
  if (s->parameterBytes) {
    s->paramPool = std::make_shared<ParamPool>(s->parameterBytes);
    bindings.push_back({utils::CString("knobs"), DescriptorType::UNIFORM_BUFFER,
                        descriptor_binding_t(s->textureCount)});
    layout.descriptors.push_back({DescriptorType::UNIFORM_BUFFER,
                                  ShaderStageFlags::FRAGMENT,
                                  descriptor_binding_t(s->textureCount),
                                  DescriptorFlags::DYNAMIC_OFFSET});
  }
  p.descriptorBindings(0, std::move(bindings));
  s->program = d.createProgram(std::move(p), utils::ImmutableCString{name});
  s->layout = d.createDescriptorSetLayout(std::move(layout),
                                          utils::ImmutableCString{name});
  return s;
}

// Returns the parameter buffer, growing it if `pass` does not fit.
static BufferObjectHandle parametersOf(Engine* engine, Screen* s, int pass) {
  DriverApi& d = driver(engine);
  if (!s->parameterStride) {
    const uint32_t align =
        (uint32_t)std::max<size_t>(d.getUniformBufferOffsetAlignment(), 4);
    s->parameterStride = (s->parameterBytes + align - 1) / align * align;
  }
  if ((uint32_t)pass >= s->parameterRoom) {
    // Grow by doubling. Clear cached descriptor sets referencing the old buffer
    // before releasing it; the old buffer is freed in command order after draws
    // already queued that read it.
    clearSetCache(engine, s);
    if (s->parameterRoom) d.destroyBufferObject(s->parameters);
    uint32_t room = std::max(s->parameterRoom, 16u);
    while (room <= (uint32_t)pass) room *= 2;
    s->parameterRoom = room;
    s->parameters = d.createBufferObject(
        room * s->parameterStride, BufferObjectBinding::UNIFORM,
        BufferUsage::DYNAMIC, utils::ImmutableCString{"screen"});
  }
  return s->parameters;
}

// Queues an upload of a pass's parameters, padded with zeros up to the
// parameter size.
void parameters(Engine* engine, Screen* s, const void* data, uint32_t bytes,
                int pass) {
  if (!s->parameterBytes || !bytes) return;
  const BufferObjectHandle to = parametersOf(engine, s, pass);
  bytes = bytes < s->parameterBytes ? bytes : s->parameterBytes;
  void* copy = s->paramPool->acquire();
  std::memcpy(copy, data, bytes);
  if (bytes < s->parameterBytes)
    std::memset((uint8_t*)copy + bytes, 0, s->parameterBytes - bytes);
  auto* keep = new std::shared_ptr<ParamPool>(s->paramPool);
  driver(engine).updateBufferObject(
      to,
      BufferDescriptor(
          copy, s->parameterBytes,
          [](void* p, size_t, void* user) {
            auto* pool = static_cast<std::shared_ptr<ParamPool>*>(user);
            (*pool)->release(p);
            delete pool;
          },
          keep),
      (uint32_t)pass * s->parameterStride);
}

// Appends `count` corners after those of earlier passes in this frame and
// returns the render primitive. `first` receives the index of the first
// appended corner. If they do not fit, the mesh is recreated twice as large and
// the old one is released after the draws already queued that read it. Pass 0
// restarts from the beginning of the buffer.
static RenderPrimitiveHandle meshOf(Engine* engine, Screen* s, int pass,
                                    const float* corners, uint32_t count,
                                    uint32_t* first) {
  if (pass == 0) s->cursor = 0;
  Screen::Mesh& m = s->corners;
  if (m.room < s->cursor + count) {
    if (m.vb)
      driver(engine).destroyRenderPrimitive(m.primitive), engine->destroy(m.vb),
          engine->destroy(m.ib);
    m.room = std::max(m.room, 64u);
    while (m.room < s->cursor + count) m.room *= 2;
    m.vb = VertexBuffer::Builder()
               .vertexCount(m.room)
               .bufferCount(1)
               .attribute(VertexAttribute::POSITION, 0,
                          VertexBuffer::AttributeType::FLOAT4, 0,
                          MESH_CORNER * sizeof(float))
               .attribute(VertexAttribute::COLOR, 0,
                          VertexBuffer::AttributeType::FLOAT4,
                          4 * sizeof(float), MESH_CORNER * sizeof(float))
               .attribute(VertexAttribute::UV0, 0,
                          VertexBuffer::AttributeType::FLOAT2,
                          8 * sizeof(float), MESH_CORNER * sizeof(float))
               .build(*engine);
    m.ib = IndexBuffer::Builder()
               .indexCount(m.room)
               .bufferType(IndexBuffer::IndexType::UINT)
               .build(*engine);
    auto* order = (uint32_t*)std::malloc(m.room * sizeof(uint32_t));
    for (uint32_t i = 0; i < m.room; ++i) order[i] = i;
    m.ib->setBuffer(*engine, IndexBuffer::BufferDescriptor(
                                 order, m.room * sizeof(uint32_t),
                                 [](void* p, size_t, void*) { std::free(p); }));
    m.primitive = driver(engine).createRenderPrimitive(
        downcast(m.vb)->getHwHandle(), downcast(m.ib)->getHwHandle(),
        PrimitiveType::TRIANGLES);
  }
  void* copy = std::malloc(count * MESH_CORNER * sizeof(float));
  std::memcpy(copy, corners, count * MESH_CORNER * sizeof(float));
  m.vb->setBufferAt(*engine, 0,
                    VertexBuffer::BufferDescriptor(
                        copy, count * MESH_CORNER * sizeof(float),
                        [](void* p, size_t, void*) { std::free(p); }),
                    s->cursor * MESH_CORNER * sizeof(float));
  *first = s->cursor, s->cursor += count;
  return m.primitive;
}

// Queues one pass: sets up the descriptor set, blending and viewport, then
// draws a full-screen triangle or the mesh.
void draw(Engine* engine, Screen* s, Texture* const* from, RenderTarget* to,
          uint32_t w, uint32_t h, int pass, const int* at, bool over, int blend,
          int sampler, const float* corners, uint32_t count) {
  DriverApi& d = driver(engine);
  if (s->mesh && (!corners || count < 3)) return;
  uint32_t first = 0;
  const RenderPrimitiveHandle primitive =
      s->mesh ? meshOf(engine, s, pass, corners, count, &first)
              : downcast(engine)->getFullScreenRenderPrimitive();
  // Reuse cached descriptor sets keyed by texture pointers + handles + dims +
  // sampler + parameter buffer ID, invalidated whenever textures are destroyed
  // (gTextureGen) or the parameter buffer grows. The uniform buffer uses
  // DYNAMIC_OFFSET so one bind group serves all passes of a shared shader.
  SamplerParams linear{};
  linear.filterMag =
      sampler == 1 ? SamplerMagFilter::NEAREST : SamplerMagFilter::LINEAR,
  linear.filterMin =
      sampler == 1 ? SamplerMinFilter::NEAREST : SamplerMinFilter::LINEAR;
  linear.wrapS = linear.wrapT = sampler == 2 ? SamplerWrapMode::REPEAT
                                : sampler == 3
                                    ? SamplerWrapMode::MIRRORED_REPEAT
                                    : SamplerWrapMode::CLAMP_TO_EDGE;
  SamplerParams depthSampler{};
  depthSampler.filterMag = SamplerMagFilter::NEAREST;
  depthSampler.filterMin = SamplerMinFilter::NEAREST;
  depthSampler.wrapS = depthSampler.wrapT = SamplerWrapMode::CLAMP_TO_EDGE;
  depthSampler.compareMode = SamplerCompareMode::COMPARE_TO_TEXTURE;
  depthSampler.compareFunc = SamplerCompareFunc::LE;
  const BufferObjectHandle paramBuf =
      s->parameterBytes ? parametersOf(engine, s, pass) : BufferObjectHandle{};
  const uint64_t gen = gTextureGen.load(std::memory_order_relaxed);
  if (s->cacheGen != gen) {
    clearSetCache(engine, s);
    s->cacheGen = gen;
  }
  DescriptorSetHandle set;
  bool cached = false;
  if (s->textureCount <= SetKey::kInline) {
    SetKey key;
    key.count = s->textureCount;
    key.sampler = sampler;
    key.bufId = s->parameterBytes ? paramBuf.getId() : 0u;
    for (int i = 0; i < s->textureCount; ++i) {
      key.ptrs[i] = reinterpret_cast<uintptr_t>(from[i]);
      key.ids[i] = downcast(from[i])->getHwHandle().getId();
      key.dims[i] = ((uint32_t)from[i]->getWidth() << 16) ^
                    (uint32_t)from[i]->getHeight();
    }
    auto it = s->setCache.find(key);
    if (it != s->setCache.end()) {
      set = it->second;
      cached = true;
    } else {
      if (s->setCache.size() >= 512) clearSetCache(engine, s);
      set = d.createDescriptorSet(s->layout, utils::ImmutableCString{"screen"});
      for (int i = 0; i < s->textureCount; ++i)
        d.updateDescriptorSetTexture(
            set, descriptor_binding_t(i), downcast(from[i])->getHwHandle(),
            ((s->depthMask >> i) & 1u) ? depthSampler : linear);
      if (s->parameterBytes)
        d.updateDescriptorSetBuffer(set, descriptor_binding_t(s->textureCount),
                                    paramBuf, 0u, s->parameterBytes);
      s->setCache.emplace(key, set);
      cached = true;
    }
  } else {
    set = d.createDescriptorSet(s->layout, utils::ImmutableCString{"screen"});
    for (int i = 0; i < s->textureCount; ++i)
      d.updateDescriptorSetTexture(
          set, descriptor_binding_t(i), downcast(from[i])->getHwHandle(),
          ((s->depthMask >> i) & 1u) ? depthSampler : linear);
    if (s->parameterBytes)
      d.updateDescriptorSetBuffer(set, descriptor_binding_t(s->textureCount),
                                  paramBuf, 0u, s->parameterBytes);
  }
  RenderPassParams params{};
  params.viewport =
      at ? backend::Viewport{at[0], at[1], (uint32_t)at[2], (uint32_t)at[3]}
         : backend::Viewport{0, 0, w, h};
  // When laying over, keep what is already in the target.
  params.flags.discardStart =
      over ? TargetBufferFlags::NONE : TargetBufferFlags::ALL;
  // Drawing only inside a rectangle (not compositing over existing contents):
  // clear everything else to transparent.
  if (at && !over)
    params.flags.clear = TargetBufferFlags::COLOR,
    params.clearColor = {0.f, 0.f, 0.f, 0.f};
  PipelineState pipeline{};
  pipeline.program = s->program;
  pipeline.pipelineLayout.setLayout = {s->layout};
  pipeline.rasterState.culling = CullingMode::NONE;
  pipeline.rasterState.depthWrite = false;
  pipeline.rasterState.depthFunc = RasterState::DepthFunc::A;
  pipeline.rasterState.colorWrite = true;
  // Filament's own way to lay a translucent image over another: premultiplied
  // alpha, with the top image over what is under it.
  if (over) {
    pipeline.rasterState.blendFunctionSrcRGB = BlendFunction::ONE,
    pipeline.rasterState.blendFunctionSrcAlpha = BlendFunction::ONE;
    pipeline.rasterState.blendFunctionDstRGB =
        BlendFunction::ONE_MINUS_SRC_ALPHA,
    pipeline.rasterState.blendFunctionDstAlpha =
        BlendFunction::ONE_MINUS_SRC_ALPHA;
    if (blend == 1)
      pipeline.rasterState.blendFunctionDstRGB =
          pipeline.rasterState.blendFunctionDstAlpha = BlendFunction::ONE;
    if (blend == 2)
      pipeline.rasterState.blendFunctionSrcRGB =
          pipeline.rasterState.blendFunctionSrcAlpha = BlendFunction::ZERO,
      pipeline.rasterState.blendFunctionDstRGB =
          pipeline.rasterState.blendFunctionDstAlpha = BlendFunction::SRC_ALPHA;
    // Keeps what is there outside what is drawn: Porter-Duff "out", the W3C
    // destination-out.
    if (blend == 3)
      pipeline.rasterState.blendFunctionSrcRGB =
          pipeline.rasterState.blendFunctionSrcAlpha = BlendFunction::ZERO;
    // Colours are laid over as usual, but the alphas are added.
    if (blend == 4)
      pipeline.rasterState.blendFunctionDstAlpha = BlendFunction::ONE;
    // Screen: the same as Filament's BlendingMode::SCREEN in
    // MaterialDefinition.cpp.
    if (blend == 5)
      pipeline.rasterState.blendFunctionDstRGB =
          BlendFunction::ONE_MINUS_SRC_COLOR;
    // Multiply, treating what is under as opaque: Cs * Cb + Cb * (1 - as),
    // where Cs is the source colour, Cb the backdrop colour and as the source
    // alpha. This matches how LAY_multiply in flat.mat lays a sheet.
    if (blend == 6)
      pipeline.rasterState.blendFunctionSrcRGB = BlendFunction::DST_COLOR;
  }
  if (s->parameterBytes) {
    d.bindDescriptorSet(
        set, 0,
        DescriptorSetOffsetArray({(uint32_t)pass * s->parameterStride}, d));
  } else {
    d.bindDescriptorSet(set, 0, {});
  }
  // A null target means the screen, as with the frame's swap chain.
  d.beginRenderPass(to ? downcast(to)->getHwHandle()
                       : downcast(engine)->getDefaultRenderTarget(),
                    params);
  d.draw(pipeline, primitive, first, s->mesh ? count : 3, 1);
  d.endRenderPass();
  d.bindDescriptorSet({}, 0, {});
  if (!cached) destroySet(engine, d, std::move(set));
}

// Invalidates cached descriptor sets across all Screens when textures are
// destroyed.
void invalidate_textures(Engine*) {
  gTextureGen.fetch_add(1, std::memory_order_relaxed);
}

void begin_frame() { gDestroyedSince = 0; }

// Destroys the GPU objects of `s` and deletes it.
void drop(Engine* engine, Screen* s) {
  DriverApi& d = driver(engine);
  clearSetCache(engine, s);
  if (s->parameterRoom) d.destroyBufferObject(s->parameters);
  if (const Screen::Mesh& m = s->corners; m.vb)
    d.destroyRenderPrimitive(m.primitive), engine->destroy(m.vb),
        engine->destroy(m.ib);
  d.destroyDescriptorSetLayout(s->layout);
  d.destroyProgram(s->program);
  delete s;
}
}  // namespace interop
