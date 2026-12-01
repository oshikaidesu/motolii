// Native zero-copy WebGPU / Three.js TSL worker process backed by QuickJS-ng
// (native ESM) and Google Dawn via mystralnative bindings.
#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#else
#include <unistd.h>
#endif

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurface.h>
#include <mach-o/dyld.h>
#endif

#include <quickjs.h>
#include <webgpu/webgpu.h>

#include "base/json.h"
#include "mystral/canvas/canvas2d.h"
#include "mystral/gltf/gltf_loader.h"
#include "mystral/js/engine.h"
#include "mystral/webgpu/context.h"

// Headless worker never uses mystralnative's PNG file helper.
extern "C" int stbi_write_png(const char*, int, int, int, const void*, int) {
  return 0;
}

namespace mystral {
namespace js {
std::unique_ptr<Engine> createQuickJSEngine();
}
namespace webgpu {
bool initBindings(js::Engine* engine, void* wgpuInstance, void* wgpuDevice,
                  void* wgpuQueue, void* wgpuSurface, uint32_t surfaceFormat,
                  uint32_t width, uint32_t height, bool debug = false);
void setOffscreenTexture(void* texture, void* textureView);
void beginDawnFrame();
void endDawnFrame();
js::JSValueHandle wrapExternalTexture(void* wgpuTexture, uint32_t width,
                                      uint32_t height, uint32_t format);
}  // namespace webgpu
namespace canvas {
struct Canvas2DContext::Impl {};
js::JSValueHandle createCanvas2DContext(js::Engine* engine, int, int) {
  return engine->newNull();
}
Canvas2DContext::Canvas2DContext(int w, int h) : width_(w), height_(h) {}
Canvas2DContext::~Canvas2DContext() = default;
const uint8_t* Canvas2DContext::getPixelData() const { return nullptr; }
size_t Canvas2DContext::getPixelDataSize() const { return 0; }
}  // namespace canvas
namespace gltf {
std::unique_ptr<GLTFData> loadGLTF(const std::string&) { return nullptr; }
std::unique_ptr<GLTFData> loadGLTFFromMemory(const uint8_t*, size_t,
                                             const std::string&) {
  return nullptr;
}
}  // namespace gltf
}  // namespace mystral

namespace {

FILE* g_proto_out = nullptr;
std::string g_three_dir;
uint64_t g_reload_seq = 0;

void send_json_line(const std::string& json) {
  if (!g_proto_out) return;
  std::fwrite(json.data(), 1, json.size(), g_proto_out);
  std::fputc('\n', g_proto_out);
  std::fflush(g_proto_out);
}

void send_error(const std::string& msg) {
  rapidjson::StringBuffer sb;
  rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
  wr.StartObject();
  wr.Key("ok"), wr.Bool(false);
  wr.Key("error"), wr.String(msg.c_str());
  wr.EndObject();
  send_json_line(sb.GetString());
}

std::string read_text_strip_bom(const std::string& path) {
  std::ifstream ifs(path, std::ios::binary);
  if (!ifs) return {};
  std::ostringstream oss;
  oss << ifs.rdbuf();
  std::string s = oss.str();
  if (s.size() >= 3 && (unsigned char)s[0] == 0xEF &&
      (unsigned char)s[1] == 0xBB && (unsigned char)s[2] == 0xBF) {
    s.erase(0, 3);
  }
  return s;
}

std::string exe_dir() {
#ifdef __APPLE__
  uint32_t sz = 0;
  _NSGetExecutablePath(nullptr, &sz);
  std::string buf(sz, '\0');
  if (_NSGetExecutablePath(buf.data(), &sz) == 0) {
    std::error_code ec;
    auto p = std::filesystem::weakly_canonical(buf.c_str(), ec);
    if (!ec) return p.parent_path().generic_string();
  }
#elif defined(_WIN32)
  char buf[MAX_PATH] = {};
  if (GetModuleFileNameA(nullptr, buf, MAX_PATH) > 0) {
    return std::filesystem::path(buf).parent_path().generic_string();
  }
#else
  std::error_code ec;
  auto p = std::filesystem::read_symlink("/proc/self/exe", ec);
  if (!ec) return p.parent_path().generic_string();
#endif
  return ".";
}

std::string find_three_dir() {
  if (const char* env = std::getenv("MOTOLII_THREE_DIR"); env && *env) {
    if (std::filesystem::is_regular_file(
            std::filesystem::path(env) / "three.webgpu.js")) {
      return std::filesystem::weakly_canonical(env).generic_string();
    }
  }
  const std::filesystem::path base = exe_dir();
  const std::vector<std::filesystem::path> candidates = {
      base / ".." / "third_party" / "js" / "three",
      base / "third_party" / "js" / "three",
      std::filesystem::current_path() / "engine" / "third_party" / "js" / "three",
      std::filesystem::current_path() / "third_party" / "js" / "three",
  };
  std::error_code ec;
  for (const auto& c : candidates) {
    if (std::filesystem::is_regular_file(c / "three.webgpu.js", ec)) {
      return std::filesystem::weakly_canonical(c, ec).generic_string();
    }
  }
  return {};
}

char* qjs_mod_normalize(JSContext* ctx, const char* base, const char* name,
                        void*) {
  std::string n = name ? name : "";
  if (n.rfind("file://", 0) == 0) n.erase(0, 7);
  // Strip cache-bust query suffix if present.
  std::string query;
  if (const size_t q = n.find('?'); q != std::string::npos) {
    query = n.substr(q);
    n.resize(q);
  }
  if (!g_three_dir.empty()) {
    if (n == "three/webgpu")
      return js_strdup(ctx, (g_three_dir + "/three.webgpu.js").c_str());
    if (n == "three/tsl")
      return js_strdup(ctx, (g_three_dir + "/three.tsl.js").c_str());
    if (n == "three" || n == "./three.core.js")
      return js_strdup(ctx, (g_three_dir + "/three.core.js").c_str());
  }
  std::string b = base ? base : "";
  if (const size_t q = b.find('?'); q != std::string::npos) b.resize(q);
  std::filesystem::path p(n);
  if (p.is_relative()) p = std::filesystem::path(b).parent_path() / p;
  std::error_code ec;
  p = std::filesystem::weakly_canonical(p, ec);
  std::string out = p.generic_string() + query;
  return js_strdup(ctx, out.c_str());
}

JSModuleDef* qjs_mod_loader(JSContext* ctx, const char* name, void*) {
  std::string path = name ? name : "";
  if (const size_t q = path.find('?'); q != std::string::npos) path.resize(q);
  const std::string src = read_text_strip_bom(path);
  if (src.empty()) {
    JS_ThrowReferenceError(ctx, "cannot open module: %s", path.c_str());
    return nullptr;
  }
  JSValue v = JS_Eval(ctx, src.c_str(), src.size(), name,
                      JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(v)) return nullptr;
  auto* m = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(v));
  JS_FreeValue(ctx, v);
  return m;
}

std::string qjs_exception_string(JSContext* ctx) {
  JSValue ex = JS_GetException(ctx);
  const char* msg = JS_ToCString(ctx, ex);
  std::string out = msg ? msg : "JavaScript exception";
  if (msg) JS_FreeCString(ctx, msg);
  JSValue stack = JS_GetPropertyStr(ctx, ex, "stack");
  if (JS_IsString(stack)) {
    const char* st = JS_ToCString(ctx, stack);
    if (st && *st) {
      out += "\n";
      out += st;
    }
    if (st) JS_FreeCString(ctx, st);
  }
  JS_FreeValue(ctx, stack);
  JS_FreeValue(ctx, ex);
  return out;
}

struct HeaderParam {
  std::string kind;
  std::string name;
  std::string label;
  double min_v = 0.0;
  double max_v = 1.0;
  double def_num = 0.0;
  double step = 0.0;
  std::string def_str;
  std::vector<std::string> choices;
};

std::string trim_ws(const std::string& s) {
  size_t a = 0;
  while (a < s.size() && std::isspace((unsigned char)s[a])) ++a;
  size_t b = s.size();
  while (b > a && std::isspace((unsigned char)s[b - 1])) --b;
  return s.substr(a, b - a);
}

void parse_header_comments(const std::string& src, std::string& title,
                           std::vector<HeaderParam>& out) {
  std::istringstream iss(src);
  std::string line;
  int lineno = 0;
  while (std::getline(iss, line) && lineno < 80) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (lineno == 0 && line.rfind("// ", 0) == 0) {
      const size_t colon = line.find(':');
      if (colon != std::string::npos) title = trim_ws(line.substr(3, colon - 3));
    }
    ++lineno;
    std::string t = trim_ws(line);
    if (t.rfind("//", 0) != 0) continue;
    t = trim_ws(t.substr(2));
    if (t.rfind("--", 0) != 0) continue;
    t.erase(0, 2);
    const size_t at = t.find('@');
    const size_t colon = t.find(':');
    if (at == std::string::npos || colon == std::string::npos || colon < at)
      continue;
    const std::string kind = trim_ws(t.substr(0, at));
    const std::string name = trim_ws(t.substr(at + 1, colon - at - 1));
    if (name.empty()) continue;
    std::vector<std::string> parts;
    std::stringstream ss(t.substr(colon + 1));
    std::string cell;
    while (std::getline(ss, cell, ',')) parts.push_back(trim_ws(cell));
    HeaderParam p;
    p.kind = kind;
    p.name = name;
    p.label = (!parts.empty() && !parts[0].empty()) ? parts[0] : name;
    if (kind == "track") {
      p.min_v = parts.size() > 1 && !parts[1].empty() ? std::atof(parts[1].c_str()) : 0.0;
      p.max_v = parts.size() > 2 && !parts[2].empty() ? std::atof(parts[2].c_str()) : 1.0;
      p.def_num = parts.size() > 3 && !parts[3].empty() ? std::atof(parts[3].c_str()) : p.min_v;
      p.step = parts.size() > 4 && !parts[4].empty() ? std::atof(parts[4].c_str()) : 0.0;
      out.push_back(std::move(p));
    } else if (kind == "check") {
      std::string v = parts.size() > 1 ? parts[1] : "0";
      for (char& c : v) c = (char)std::tolower((unsigned char)c);
      p.def_num = (v == "1" || v == "true" || v == "yes" || v == "on") ? 1.0 : 0.0;
      out.push_back(std::move(p));
    } else if (kind == "color") {
      std::string hex = parts.size() > 1 ? parts[1] : "ffffff";
      if (!hex.empty() && hex[0] == '#') hex.erase(0, 1);
      p.def_str = hex.size() == 6 ? hex : "ffffff";
      out.push_back(std::move(p));
    } else if (kind == "select") {
      for (size_t i = 1; i < parts.size(); ++i) p.choices.push_back(parts[i]);
      out.push_back(std::move(p));
    } else if (kind == "text") {
      p.def_str = parts.size() > 1 ? parts[1] : "";
      out.push_back(std::move(p));
    }
  }
}

constexpr const char* kBootstrapJs = R"JS(
globalThis.window = globalThis;
globalThis.self = globalThis;
globalThis.devicePixelRatio = 1;
globalThis.innerWidth = 512;
globalThis.innerHeight = 512;
globalThis.addEventListener = function(){};
globalThis.removeEventListener = function(){};
globalThis.GPURenderBundleEncoder = class GPURenderBundleEncoder {};

globalThis.__motolii_raf = [];
globalThis.requestAnimationFrame = function(cb) {
  if (typeof cb === 'function') globalThis.__motolii_raf.push(cb);
  return globalThis.__motolii_raf.length;
};
globalThis.cancelAnimationFrame = function() {};
globalThis.__motolii_step_raf = function(nowMs) {
  const q = globalThis.__motolii_raf;
  globalThis.__motolii_raf = [];
  for (let i = 0; i < q.length; i++) q[i](nowMs);
};

globalThis.canvas = {
  id: 'canvas',
  tagName: 'CANVAS',
  width: 512,
  height: 512,
  clientWidth: 512,
  clientHeight: 512,
  style: {},
  addEventListener: function(){},
  removeEventListener: function(){},
  getBoundingClientRect: function() {
    return {
      x: 0, y: 0,
      width: this.width, height: this.height,
      left: 0, top: 0, right: this.width, bottom: this.height
    };
  },
};

globalThis.document = {
  getElementById: function(id) {
    return id === 'canvas' ? globalThis.canvas : null;
  },
  createElement: function(tag) {
    if (tag === 'canvas') return globalThis.canvas;
    return { style: {}, addEventListener: function(){}, removeEventListener: function(){} };
  },
  createElementNS: function(ns, tag) { return this.createElement(tag); },
  body: { appendChild: function(){}, removeChild: function(){}, style: {} },
  addEventListener: function(){},
  removeEventListener: function(){},
};

globalThis.MotoliiGui = class MotoliiGui {
  constructor() { this.controls = []; }
  add(target, prop, minOrOpts, max, step) {
    const cur = target[prop];
    let def;
    if (Array.isArray(minOrOpts)) {
      const idx = Math.max(0, minOrOpts.indexOf(String(cur ?? '')));
      def = { kind: 'select', name: prop, label: prop, choices: minOrOpts.map(String), default: idx };
    } else if (typeof cur === 'boolean') {
      def = { kind: 'check', name: prop, label: prop, default: cur ? 1 : 0 };
    } else {
      const num = Number(cur ?? 0);
      const lo = typeof minOrOpts === 'number' ? minOrOpts : 0;
      const hi = typeof max === 'number' ? max : Math.max(1, num * 2);
      def = { kind: 'track', name: prop, label: prop, min: lo, max: hi, default: num, step: typeof step === 'number' ? step : 0 };
    }
    const bound = { def, target, prop, onChange: [] };
    this.controls.push(bound);
    const h = {
      name(l) { bound.def.label = l; return h; },
      min(v) { bound.def.min = v; return h; },
      max(v) { bound.def.max = v; return h; },
      step(v) { bound.def.step = v; return h; },
      listen() { return h; },
      onChange(fn) { bound.onChange.push(fn); return h; },
      onFinishChange(fn) { bound.onChange.push(fn); return h; },
    };
    return h;
  }
  addColor(target, prop) {
    const raw = String(target[prop] ?? '#ffffff').replace(/^#/, '');
    const bound = {
      def: { kind: 'color', name: prop, label: prop, default: raw.length === 6 ? raw : 'ffffff' },
      target, prop, onChange: [],
    };
    this.controls.push(bound);
    const h = {
      name(l) { bound.def.label = l; return h; },
      onChange(fn) { bound.onChange.push(fn); return h; },
    };
    return h;
  }
  addBinding(target, prop, opts) {
    const choices = opts && opts.options ? Object.keys(opts.options) : undefined;
    const h = choices ? this.add(target, prop, choices)
                      : this.add(target, prop, opts && opts.min, opts && opts.max, opts && opts.step);
    if (opts && opts.label) h.name(opts.label);
    return { on(_ev, fn) { h.onChange(v => fn({ value: v })); } };
  }
  addFolder() { return this; }
  applyParams(params) {
    for (const c of this.controls) {
      if (c.def.kind === 'color') {
        const r = Math.round(params[c.def.name + '_r'] ?? 255);
        const g = Math.round(params[c.def.name + '_g'] ?? 255);
        const b = Math.round(params[c.def.name + '_b'] ?? 255);
        const hex = '#' + [r, g, b].map(x => Math.max(0, Math.min(255, x)).toString(16).padStart(2, '0')).join('');
        if (c.target[c.prop] !== hex) {
          c.target[c.prop] = hex;
          for (const fn of c.onChange) fn(hex);
        }
        continue;
      }
      if (!(c.def.name in params)) continue;
      const raw = params[c.def.name];
      let next = raw;
      if (c.def.kind === 'check') next = raw !== 0;
      else if (c.def.kind === 'select' && c.def.choices) {
        const idx = Math.max(0, Math.min(c.def.choices.length - 1, Math.round(raw)));
        next = c.def.choices[idx];
      }
      if (c.target[c.prop] !== next) {
        c.target[c.prop] = next;
        for (const fn of c.onChange) fn(next);
      }
    }
  }
};
globalThis.motoliiGui = new globalThis.MotoliiGui();
globalThis.__motolii_tex_cache = {};
globalThis.__motolii_mesh = null;
globalThis.__motolii_set_mesh_buf = function(buf, vcount, icount, version) {
  const posBytes = vcount * 12;
  const nrmBytes = vcount * 12;
  const uvBytes = vcount * 8;
  globalThis.__motolii_mesh = {
    version,
    vertexCount: vcount,
    indexCount: icount,
    position: new Float32Array(buf, 0, vcount * 3),
    normal: new Float32Array(buf, posBytes, vcount * 3),
    uv: new Float32Array(buf, posBytes + nrmBytes, vcount * 2),
    index: icount > 0 ? new Uint32Array(buf, posBytes + nrmBytes + uvBytes, icount) : null,
    modelMatrix: new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]),
  };
};

globalThis.__motolii_set_size = function(w, h) {
  if (globalThis.canvas.width !== w || globalThis.canvas.height !== h) {
    globalThis.canvas.width = w;
    globalThis.canvas.height = h;
    globalThis.canvas.clientWidth = w;
    globalThis.canvas.clientHeight = h;
    globalThis.innerWidth = w;
    globalThis.innerHeight = h;
  }
};

globalThis.__motolii_describe_json = function(mod) {
  const params = [];
  const seen = new Set();
  if (mod && Array.isArray(mod.PARAMS)) {
    for (const item of mod.PARAMS) {
      if (item && typeof item === 'object' && item.name && !seen.has(item.name)) {
        params.push(item);
        seen.add(item.name);
      }
    }
  }
  for (const c of globalThis.motoliiGui.controls) {
    if (!seen.has(c.def.name)) {
      params.push(c.def);
      seen.add(c.def.name);
    }
  }
  return JSON.stringify({
    title: (mod && typeof mod.TITLE === 'string') ? mod.TITLE : '',
    params,
    needsInput: mod && mod.NEEDS_INPUT !== undefined ? Boolean(mod.NEEDS_INPUT) : false,
    needsDepth: Boolean(mod && mod.NEEDS_DEPTH),
    outputsDepth: Boolean(mod && mod.OUTPUTS_DEPTH),
    needsCamera: Boolean(mod && mod.NEEDS_CAMERA),
    needsMesh: Boolean(mod && mod.NEEDS_MESH),
    needsAudio: Boolean(mod && mod.NEEDS_AUDIO),
    supportsAnalyze: Boolean(mod && typeof mod.analyze === 'function'),
  });
};
)JS";

struct SharedOutSlot {
  uint64_t id = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  bool as_input = false;
#ifdef __APPLE__
  IOSurfaceRef iosurf = nullptr;
#endif
  WGPUSharedTextureMemory mem = nullptr;
  WGPUTexture tex = nullptr;
  WGPUTextureView view = nullptr;
  bool js_cached = false;

  void release() {
    js_cached = false;
    if (view) wgpuTextureViewRelease(view), view = nullptr;
    if (tex) wgpuTextureRelease(tex), tex = nullptr;
    if (mem) wgpuSharedTextureMemoryRelease(mem), mem = nullptr;
#ifdef __APPLE__
    if (iosurf) CFRelease(iosurf), iosurf = nullptr;
#endif
    id = 0;
    width = 0;
    height = 0;
    as_input = false;
  }
};

class NativeWebGpuWorker {
 public:
  explicit NativeWebGpuWorker(std::string script_path)
      : script_path_(std::move(script_path)) {}

  ~NativeWebGpuWorker() {
    clear_shared_slots();
    release_fallback_target();
    free_module_ref();
  }

  bool init_gpu(std::string& err) {
    if (!gpu_.initializeHeadless()) {
      err = "Dawn initializeHeadless failed";
      return false;
    }
    if (!gpu_.createOffscreenTarget(512, 512)) {
      err = "createOffscreenTarget failed";
      return false;
    }
    return true;
  }

  bool init_js(std::string& err) {
    free_module_ref();
    for (auto& [_, slot] : shared_slots_) slot.js_cached = false;
    cached_mesh_version_ = 0;
    js_ = mystral::js::createQuickJSEngine();
    if (!js_) {
      err = "createQuickJSEngine failed";
      return false;
    }
    qcx_ = static_cast<JSContext*>(js_->getRawContext());
    qrt_ = JS_GetRuntime(qcx_);
    JS_SetModuleLoaderFunc(qrt_, qjs_mod_normalize, qjs_mod_loader, nullptr);

    if (!js_->evalScript(kBootstrapJs, "motolii_bootstrap.js")) {
      err = "bootstrap eval failed";
      return false;
    }
    if (!mystral::webgpu::initBindings(
            js_.get(), gpu_.getInstance(), gpu_.getDevice(), gpu_.getQueue(),
            nullptr, WGPUTextureFormat_BGRA8Unorm, 512, 512, false)) {
      err = "initBindings failed";
      return false;
    }
    mystral::webgpu::setOffscreenTexture(gpu_.getOffscreenTexture(),
                                         gpu_.getOffscreenTextureView());
    // Acquire real GPUDevice JS wrapper once so setup(ctx)/render(ctx) get it.
    if (!js_->evalScript(
            "globalThis.__motolii_device_ready = (async () => {\n"
            "  const a = await navigator.gpu.requestAdapter();\n"
            "  globalThis.__motolii_device = a ? await a.requestDevice() : null;\n"
            "})();\n",
            "motolii_device.js")) {
      err = "device bootstrap failed";
      return false;
    }
    pump_jobs(64);
    return true;
  }

  bool load_script(std::string& err) {
    free_module_ref();
    const std::string src = read_text_strip_bom(script_path_);
    if (src.empty()) {
      err = "cannot read script: " + script_path_;
      return false;
    }
    std::error_code ec;
    const std::string abs_path =
        std::filesystem::weakly_canonical(script_path_, ec).generic_string();
    const std::string mod_name =
        abs_path + "?v=" + std::to_string(++g_reload_seq);

    const bool is_mod = JS_DetectModule(src.c_str(), src.size());
    if (is_mod) {
      JSValue compiled =
          JS_Eval(qcx_, src.c_str(), src.size(), mod_name.c_str(),
                  JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
      if (JS_IsException(compiled)) {
        err = qjs_exception_string(qcx_);
        return false;
      }
      auto* m = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(compiled));
      JSValue res = JS_EvalFunction(qcx_, compiled);
      if (JS_IsException(res)) {
        err = qjs_exception_string(qcx_);
        return false;
      }
      if (!await_if_promise(res, err)) {
        JS_FreeValue(qcx_, res);
        return false;
      }
      JS_FreeValue(qcx_, res);
      mod_ns_ = JS_GetModuleNamespace(qcx_, m);
      if (JS_IsException(mod_ns_)) {
        err = qjs_exception_string(qcx_);
        mod_ns_ = JS_UNDEFINED;
        return false;
      }
    } else {
      JSValue res = JS_Eval(qcx_, src.c_str(), src.size(), mod_name.c_str(),
                            JS_EVAL_TYPE_GLOBAL);
      if (JS_IsException(res)) {
        err = qjs_exception_string(qcx_);
        return false;
      }
      JS_FreeValue(qcx_, res);
      pump_jobs(256);
      mod_ns_ = JS_GetGlobalObject(qcx_);
    }

    JSValue g = JS_GetGlobalObject(qcx_);
    JS_SetPropertyStr(qcx_, g, "__motolii_mod", JS_DupValue(qcx_, mod_ns_));
    JS_FreeValue(qcx_, g);

    // Run exported setup(ctx) if provided.
    JSValue setup_fn = JS_GetPropertyStr(qcx_, mod_ns_, "setup");
    if (JS_IsFunction(qcx_, setup_fn)) {
      JSValue setup_call = JS_Eval(
          qcx_,
          "globalThis.__motolii_mod.setup({"
          "  device: globalThis.__motolii_device,"
          "  gui: globalThis.motoliiGui,"
          "  canvas: globalThis.canvas,"
          "  width: globalThis.canvas.width,"
          "  height: globalThis.canvas.height"
          "})",
          std::strlen(
              "globalThis.__motolii_mod.setup({"
              "  device: globalThis.__motolii_device,"
              "  gui: globalThis.motoliiGui,"
              "  canvas: globalThis.canvas,"
              "  width: globalThis.canvas.width,"
              "  height: globalThis.canvas.height"
              "})"),
          "motolii_setup.js", JS_EVAL_TYPE_GLOBAL);
      JS_FreeValue(qcx_, setup_fn);
      if (JS_IsException(setup_call)) {
        err = qjs_exception_string(qcx_);
        return false;
      }
      if (!await_if_promise(setup_call, err)) {
        JS_FreeValue(qcx_, setup_call);
        return false;
      }
      JS_FreeValue(qcx_, setup_call);
    } else {
      JS_FreeValue(qcx_, setup_fn);
      // Wait for top-level async main() (e.g. standalone Three.js demos calling
      // renderer.init() and registering requestAnimationFrame).
      pump_jobs(256);
    }
    loaded_ = true;
    return true;
  }

  std::string build_describe_response() {
    std::string header_title;
    std::vector<HeaderParam> header_params;
    parse_header_comments(read_text_strip_bom(script_path_), header_title,
                          header_params);

    JSValue js_str =
        JS_Eval(qcx_, "globalThis.__motolii_describe_json(globalThis.__motolii_mod)",
                std::strlen(
                    "globalThis.__motolii_describe_json(globalThis.__motolii_mod)"),
                "motolii_describe.js", JS_EVAL_TYPE_GLOBAL);
    std::string mod_json = "{}";
    if (JS_IsString(js_str)) {
      const char* s = JS_ToCString(qcx_, js_str);
      if (s) mod_json = s, JS_FreeCString(qcx_, s);
    }
    JS_FreeValue(qcx_, js_str);

    rapidjson::Document md;
    md.Parse(mod_json.c_str());

    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
    wr.StartObject();
    wr.Key("ok"), wr.Bool(true);
    std::string title = header_title;
    if (md.IsObject() && md.HasMember("title") && md["title"].IsString() &&
        std::strlen(md["title"].GetString()) > 0) {
      title = md["title"].GetString();
    }
    wr.Key("title"), wr.String(title.c_str());

    wr.Key("params"), wr.StartArray();
    std::map<std::string, bool> seen;
    for (const auto& p : header_params) {
      seen[p.name] = true;
      wr.StartObject();
      wr.Key("kind"), wr.String(p.kind.c_str());
      wr.Key("name"), wr.String(p.name.c_str());
      wr.Key("label"), wr.String(p.label.c_str());
      if (p.kind == "track") {
        wr.Key("min"), wr.Double(p.min_v);
        wr.Key("max"), wr.Double(p.max_v);
        wr.Key("default"), wr.Double(p.def_num);
        wr.Key("step"), wr.Double(p.step);
      } else if (p.kind == "check") {
        wr.Key("default"), wr.Double(p.def_num);
      } else if (p.kind == "color" || p.kind == "text") {
        wr.Key("default"), wr.String(p.def_str.c_str());
      } else if (p.kind == "select") {
        wr.Key("choices"), wr.StartArray();
        for (const auto& ch : p.choices) wr.String(ch.c_str());
        wr.EndArray();
        wr.Key("default"), wr.Int(0);
      }
      wr.EndObject();
    }
    if (md.IsObject() && md.HasMember("params") && md["params"].IsArray()) {
      for (const auto& item : md["params"].GetArray()) {
        if (!item.IsObject() || !item.HasMember("name") ||
            !item["name"].IsString())
          continue;
        const std::string nm = item["name"].GetString();
        if (seen.count(nm)) continue;
        seen[nm] = true;
        item.Accept(wr);
      }
    }
    wr.EndArray();

    auto bool_field = [&](const char* k) {
      return md.IsObject() && md.HasMember(k) && md[k].IsBool() &&
             md[k].GetBool();
    };
    wr.Key("needsInput"), wr.Bool(bool_field("needsInput"));
    wr.Key("needsDepth"), wr.Bool(bool_field("needsDepth"));
    wr.Key("outputsDepth"), wr.Bool(bool_field("outputsDepth"));
    wr.Key("needsCamera"), wr.Bool(bool_field("needsCamera"));
    wr.Key("needsMesh"), wr.Bool(bool_field("needsMesh"));
    wr.Key("needsAudio"), wr.Bool(bool_field("needsAudio"));
    wr.Key("supportsAnalyze"), wr.Bool(bool_field("supportsAnalyze"));
#ifdef __APPLE__
    wr.Key("supportsGpuSurface"), wr.Bool(true);
#else
    wr.Key("supportsGpuSurface"), wr.Bool(false);
#endif
    wr.Key("supportsDirectShader"), wr.Bool(false);
    wr.EndObject();
    return sb.GetString();
  }

  bool handle_render(const rapidjson::Document& req, std::string& resp_json,
                     std::string& err) {
    if (!loaded_ && !load_script(err)) return false;

    const uint32_t w =
        (req.HasMember("width") && req["width"].IsUint()) ? req["width"].GetUint() : 512;
    const uint32_t h =
        (req.HasMember("height") && req["height"].IsUint()) ? req["height"].GetUint() : 512;
    const double time_sec =
        (req.HasMember("time") && req["time"].IsNumber()) ? req["time"].GetDouble() : 0.0;
    const double duration_sec =
        (req.HasMember("duration") && req["duration"].IsNumber())
            ? req["duration"].GetDouble()
            : 0.0;
    const int frame =
        (req.HasMember("frame") && req["frame"].IsInt()) ? req["frame"].GetInt() : 0;
    const double fps =
        (req.HasMember("fps") && req["fps"].IsNumber()) ? req["fps"].GetDouble() : 60.0;
    const bool has_input =
        req.HasMember("hasInput") && req["hasInput"].IsBool() && req["hasInput"].GetBool();

    // Bind zero-copy GPU output & optional input/depth surfaces if provided.
    SharedOutSlot* active_shared = nullptr;
    SharedOutSlot* active_in = nullptr;
    SharedOutSlot* active_depth_in = nullptr;
    WGPUTexture target_tex = nullptr;
    WGPUTextureView target_view = nullptr;

#ifdef __APPLE__
    auto bind_iosurf = [&](const char* key, bool as_input) -> SharedOutSlot* {
      if (!req.HasMember(key) || !req[key].IsObject()) return nullptr;
      const auto& obj = req[key];
      const std::string kind =
          (obj.HasMember("kind") && obj["kind"].IsString()) ? obj["kind"].GetString() : "";
      const uint64_t id =
          (obj.HasMember("id") && obj["id"].IsUint64()) ? obj["id"].GetUint64() : 0;
      const uint32_t sw =
          (obj.HasMember("width") && obj["width"].IsUint()) ? obj["width"].GetUint() : w;
      const uint32_t sh =
          (obj.HasMember("height") && obj["height"].IsUint()) ? obj["height"].GetUint() : h;
      if (kind != "iosurface" || id == 0) return nullptr;
      SharedOutSlot* slot = acquire_iosurface_slot(id, sw, sh, as_input);
      if (!slot) return nullptr;
      WGPUSharedTextureMemoryBeginAccessDescriptor begin{};
      begin.initialized = as_input;
      wgpuSharedTextureMemoryBeginAccess(slot->mem, slot->tex, &begin);
      return slot;
    };
    active_shared = bind_iosurf("gpuOut", false);
    if (active_shared) {
      target_tex = active_shared->tex;
      target_view = active_shared->view;
    }
    active_in = bind_iosurf("gpuIn", true);
    active_depth_in = bind_iosurf("gpuDepthIn", true);
#endif

    auto ensure_js_tex = [&](SharedOutSlot* slot) {
      if (!slot || slot->js_cached) return;
      auto h = mystral::webgpu::wrapExternalTexture(
          slot->tex, slot->width, slot->height, WGPUTextureFormat_BGRA8Unorm);
      js_->setGlobalProperty("__motolii_tmp_tex", h);
      char reg_js[160];
      std::snprintf(
          reg_js, sizeof(reg_js),
          "globalThis.__motolii_tex_cache['%llu'] = globalThis.__motolii_tmp_tex; "
          "globalThis.__motolii_tmp_tex = null;",
          (unsigned long long)slot->id);
      JS_FreeValue(qcx_, JS_Eval(qcx_, reg_js, std::strlen(reg_js), "reg_tex",
                                 JS_EVAL_TYPE_GLOBAL));
      slot->js_cached = true;
    };
    ensure_js_tex(active_in);
    ensure_js_tex(active_depth_in);

    // Load live 3D mesh geometry from shared memory when mesh version changes.
    bool has_mesh = false;
    std::string mesh_model_json = "null";
    if (req.HasMember("mesh") && req["mesh"].IsObject()) {
      const auto& mo = req["mesh"];
      const std::string mpath =
          (mo.HasMember("shmPath") && mo["shmPath"].IsString()) ? mo["shmPath"].GetString() : "";
      const uint64_t mver =
          (mo.HasMember("version") && mo["version"].IsUint64()) ? mo["version"].GetUint64() : 0;
      const uint32_t vcount =
          (mo.HasMember("vertexCount") && mo["vertexCount"].IsUint()) ? mo["vertexCount"].GetUint() : 0;
      const uint32_t icount =
          (mo.HasMember("indexCount") && mo["indexCount"].IsUint()) ? mo["indexCount"].GetUint() : 0;
      if (!mpath.empty() && vcount > 0) {
        if (mver != cached_mesh_version_) {
          const size_t need =
              (size_t)vcount * (3 + 3 + 2) * sizeof(float) +
              (size_t)icount * sizeof(uint32_t);
          std::ifstream mfs(mpath, std::ios::binary);
          if (mfs) {
            std::vector<uint8_t> raw(need);
            mfs.read(reinterpret_cast<char*>(raw.data()), (std::streamsize)need);
            if ((size_t)mfs.gcount() == need) {
              JSValue ab = JS_NewArrayBufferCopy(qcx_, raw.data(), raw.size());
              JSValue g = JS_GetGlobalObject(qcx_);
              JS_SetPropertyStr(qcx_, g, "__motolii_tmp_mesh_buf", ab);
              JS_FreeValue(qcx_, g);
              char mjs[192];
              std::snprintf(
                  mjs, sizeof(mjs),
                  "globalThis.__motolii_set_mesh_buf(globalThis.__motolii_tmp_mesh_buf, %u, %u, %llu); "
                  "globalThis.__motolii_tmp_mesh_buf = null;",
                  vcount, icount, (unsigned long long)mver);
              JS_FreeValue(qcx_, JS_Eval(qcx_, mjs, std::strlen(mjs), "set_mesh",
                                         JS_EVAL_TYPE_GLOBAL));
              cached_mesh_version_ = mver;
            }
          }
        }
        if (cached_mesh_version_ != 0) {
          has_mesh = true;
          if (mo.HasMember("model") && mo["model"].IsArray()) {
            rapidjson::StringBuffer msb;
            rapidjson::Writer<rapidjson::StringBuffer> mwr(msb);
            mo["model"].Accept(mwr);
            mesh_model_json = msb.GetString();
          }
        }
      }
    }

    if (!active_shared) {
      if (!ensure_fallback_target(w, h)) {
        err = "failed to allocate fallback offscreen target";
        return false;
      }
      target_tex = fb_tex_;
      target_view = fb_view_;
    }

    mystral::webgpu::setOffscreenTexture(target_tex, target_view);

    // Sync canvas dimensions and apply Motolii parameters.
    {
      char sz_js[128];
      std::snprintf(sz_js, sizeof(sz_js), "globalThis.__motolii_set_size(%u, %u);",
                    w, h);
      JS_FreeValue(qcx_, JS_Eval(qcx_, sz_js, std::strlen(sz_js), "size",
                                 JS_EVAL_TYPE_GLOBAL));
    }

    // Build JSON for params and camera to pass cleanly into JS.
    std::string params_json = "{}";
    if (req.HasMember("params") && req["params"].IsObject()) {
      rapidjson::StringBuffer psb;
      rapidjson::Writer<rapidjson::StringBuffer> pwr(psb);
      req["params"].Accept(pwr);
      params_json = psb.GetString();
    }
    std::string cam_json = "null";
    if (req.HasMember("camera") && req["camera"].IsObject()) {
      rapidjson::StringBuffer csb;
      rapidjson::Writer<rapidjson::StringBuffer> cwr(csb);
      req["camera"].Accept(cwr);
      cam_json = csb.GetString();
    }

    std::ostringstream call_js;
    call_js << "(function(){\n"
            << "  const params = " << params_json << ";\n"
            << "  const camera = " << cam_json << ";\n"
            << "  const inputTexture = "
            << (active_in ? ("globalThis.__motolii_tex_cache['" + std::to_string(active_in->id) + "'] || null") : "null")
            << ";\n"
            << "  const depthTexture = "
            << (active_depth_in ? ("globalThis.__motolii_tex_cache['" + std::to_string(active_depth_in->id) + "'] || null") : "null")
            << ";\n"
            << "  let mesh = " << (has_mesh ? "globalThis.__motolii_mesh" : "null") << ";\n"
            << "  const meshModel = " << mesh_model_json << ";\n"
            << "  if (mesh && Array.isArray(meshModel) && meshModel.length === 16) {\n"
            << "    mesh.modelMatrix.set(meshModel);\n"
            << "  }\n"
            << "  globalThis.motoliiGui.applyParams(params);\n"
            << "  const mod = globalThis.__motolii_mod;\n"
            << "  if (mod && typeof mod.render === 'function') {\n"
            << "    return mod.render({\n"
            << "      device: globalThis.__motolii_device,\n"
            << "      gui: globalThis.motoliiGui,\n"
            << "      canvas: globalThis.canvas,\n"
            << "      width: " << w << ",\n"
            << "      height: " << h << ",\n"
            << "      time: " << time_sec << ",\n"
            << "      duration: " << duration_sec << ",\n"
            << "      frame: " << frame << ",\n"
            << "      fps: " << fps << ",\n"
            << "      params,\n"
            << "      camera,\n"
            << "      hasInput: " << (has_input ? "true" : "false") << ",\n"
            << "      inputTexture,\n"
            << "      depthTexture,\n"
            << "      mesh,\n"
            << "    });\n"
            << "  }\n"
            << "  globalThis.__motolii_step_raf(" << (time_sec * 1000.0) << ");\n"
            << "  return undefined;\n"
            << "})()";

    const std::string code = call_js.str();
    mystral::webgpu::beginDawnFrame();
    JSValue ret = JS_Eval(qcx_, code.c_str(), code.size(), "motolii_render.js",
                          JS_EVAL_TYPE_GLOBAL);
    bool ok = true;
    if (JS_IsException(ret)) {
      err = qjs_exception_string(qcx_);
      ok = false;
    } else {
      if (!await_if_promise(ret, err)) ok = false;
      JS_FreeValue(qcx_, ret);
    }
    pump_jobs(64);
    mystral::webgpu::endDawnFrame();
    wait_gpu_done();

    auto end_iosurf = [](SharedOutSlot* slot) {
      if (!slot) return;
      WGPUSharedTextureMemoryEndAccessState ended{};
      wgpuSharedTextureMemoryEndAccess(slot->mem, slot->tex, &ended);
      wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
    };
    end_iosurf(active_shared);
    end_iosurf(active_in);
    end_iosurf(active_depth_in);

    if (!ok) return false;

    if (!active_shared) {
      const std::string shm_path =
          (req.HasMember("shmPath") && req["shmPath"].IsString())
              ? req["shmPath"].GetString()
              : "";
      const uint64_t out_offset =
          (req.HasMember("outOffset") && req["outOffset"].IsUint64())
              ? req["outOffset"].GetUint64()
              : 0;
      if (!shm_path.empty()) {
        if (!readback_to_shm(target_tex, w, h, shm_path, out_offset, err))
          return false;
      }
    }

    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
    wr.StartObject();
    wr.Key("ok"), wr.Bool(true);
    wr.Key("usedGpuOut"), wr.Bool(active_shared != nullptr);
    wr.Key("premultiplied"), wr.Bool(false);
    wr.Key("hasDepth"), wr.Bool(false);
    wr.EndObject();
    resp_json = sb.GetString();
    return true;
  }

  bool handle_reload(std::string& resp_json, std::string& err) {
    if (!init_js(err)) return false;
    if (!load_script(err)) return false;
    resp_json = build_describe_response();
    return true;
  }

  bool handle_analyze(const rapidjson::Document& req, std::string& resp_json,
                      std::string& err) {
    if (!loaded_ && !load_script(err)) return false;
    std::string payload_json = "{}";
    if (req.HasMember("payload")) {
      rapidjson::StringBuffer psb;
      rapidjson::Writer<rapidjson::StringBuffer> pwr(psb);
      req["payload"].Accept(pwr);
      payload_json = psb.GetString();
    }
    const std::string code =
        "(async function(){ return JSON.stringify(await globalThis.__motolii_mod.analyze(" +
        payload_json + ")); })()";
    JSValue ret = JS_Eval(qcx_, code.c_str(), code.size(), "motolii_analyze.js",
                          JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(ret)) {
      err = qjs_exception_string(qcx_);
      return false;
    }
    JSValue resolved = JS_UNDEFINED;
    if (!await_promise_result(ret, resolved, err)) {
      JS_FreeValue(qcx_, ret);
      return false;
    }
    JS_FreeValue(qcx_, ret);
    const char* s = JS_IsString(resolved) ? JS_ToCString(qcx_, resolved) : nullptr;
    const std::string res_str = s ? s : "null";
    if (s) JS_FreeCString(qcx_, s);
    JS_FreeValue(qcx_, resolved);
    resp_json = "{\"ok\":true,\"result\":" + res_str + "}";
    return true;
  }

 private:
  void free_module_ref() {
    if (qcx_ && !JS_IsUndefined(mod_ns_)) {
      JS_FreeValue(qcx_, mod_ns_);
      mod_ns_ = JS_UNDEFINED;
    }
    loaded_ = false;
  }

  void pump_jobs(int max_steps) {
    if (!qrt_) return;
    JSContext* jcx = nullptr;
    for (int i = 0; i < max_steps; ++i) {
      int r = JS_ExecutePendingJob(qrt_, &jcx);
      if (r <= 0) break;
    }
    wgpuInstanceProcessEvents(gpu_.getInstance());
  }

  bool await_if_promise(JSValue val, std::string& err) {
    JSValue ignored = JS_UNDEFINED;
    if (!await_promise_result(val, ignored, err)) return false;
    JS_FreeValue(qcx_, ignored);
    return true;
  }

  bool await_promise_result(JSValue val, JSValue& out, std::string& err) {
    if (!JS_IsPromise(val)) {
      out = JS_DupValue(qcx_, val);
      return true;
    }
    for (int i = 0; i < 4000; ++i) {
      pump_jobs(64);
      const JSPromiseStateEnum st = JS_PromiseState(qcx_, val);
      if (st == JS_PROMISE_FULFILLED) {
        out = JS_PromiseResult(qcx_, val);
        return true;
      }
      if (st == JS_PROMISE_REJECTED) {
        JSValue rej = JS_PromiseResult(qcx_, val);
        const char* s = JS_ToCString(qcx_, rej);
        err = s ? s : "unhandled promise rejection";
        if (s) JS_FreeCString(qcx_, s);
        JSValue stack = JS_GetPropertyStr(qcx_, rej, "stack");
        if (JS_IsString(stack)) {
          const char* st_s = JS_ToCString(qcx_, stack);
          if (st_s && *st_s) err += std::string("\n") + st_s;
          if (st_s) JS_FreeCString(qcx_, st_s);
        }
        JS_FreeValue(qcx_, stack);
        JS_FreeValue(qcx_, rej);
        return false;
      }
      mystral::webgpu::endDawnFrame();
    }
    err = "async script promise did not settle";
    return false;
  }

  void wait_gpu_done() {
    bool done = false;
    WGPUQueueWorkDoneCallbackInfo info{};
    info.mode = WGPUCallbackMode_AllowProcessEvents;
    info.callback = [](WGPUQueueWorkDoneStatus, WGPUStringView, void* ud1,
                       void*) { *static_cast<bool*>(ud1) = true; };
    info.userdata1 = &done;
    wgpuQueueOnSubmittedWorkDone(gpu_.getQueue(), info);
    while (!done) wgpuInstanceProcessEvents(gpu_.getInstance());
  }

#ifdef __APPLE__
  SharedOutSlot* acquire_iosurface_slot(uint64_t id, uint32_t w, uint32_t h,
                                        bool as_input) {
    auto it = shared_slots_.find(id);
    if (it != shared_slots_.end()) {
      if (it->second.width == w && it->second.height == h &&
          it->second.as_input == as_input)
        return &it->second;
      it->second.release();
      shared_slots_.erase(it);
    }
    // Keep cache bounded to recent host input/depth/double-buffered output surfaces.
    if (shared_slots_.size() >= 8) {
      clear_shared_slots();
    }
    IOSurfaceRef iosurf = IOSurfaceLookup((IOSurfaceID)id);
    if (!iosurf) return nullptr;

    WGPUSharedTextureMemoryIOSurfaceDescriptor from{};
    from.chain.sType = WGPUSType_SharedTextureMemoryIOSurfaceDescriptor;
    from.ioSurface = iosurf;
    WGPUSharedTextureMemoryDescriptor desc{};
    desc.nextInChain = &from.chain;
    WGPUSharedTextureMemory mem =
        wgpuDeviceImportSharedTextureMemory(gpu_.getDevice(), &desc);
    if (!mem) {
      CFRelease(iosurf);
      return nullptr;
    }

    WGPUTextureDescriptor td{};
    td.size = {w, h, 1};
    td.format = WGPUTextureFormat_BGRA8Unorm;
    td.usage = as_input ? (WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc)
                        : (WGPUTextureUsage_RenderAttachment |
                           WGPUTextureUsage_CopySrc |
                           WGPUTextureUsage_TextureBinding);
    td.dimension = WGPUTextureDimension_2D;
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    WGPUTexture tex = wgpuSharedTextureMemoryCreateTexture(mem, &td);
    if (!tex) {
      wgpuSharedTextureMemoryRelease(mem);
      CFRelease(iosurf);
      return nullptr;
    }

    WGPUTextureViewDescriptor vd{};
    vd.format = WGPUTextureFormat_BGRA8Unorm;
    vd.dimension = WGPUTextureViewDimension_2D;
    vd.baseMipLevel = 0;
    vd.mipLevelCount = 1;
    vd.baseArrayLayer = 0;
    vd.arrayLayerCount = 1;
    vd.aspect = WGPUTextureAspect_All;
    WGPUTextureView view = wgpuTextureCreateView(tex, &vd);
    if (!view) {
      wgpuTextureRelease(tex);
      wgpuSharedTextureMemoryRelease(mem);
      CFRelease(iosurf);
      return nullptr;
    }

    SharedOutSlot slot;
    slot.id = id;
    slot.width = w;
    slot.height = h;
    slot.as_input = as_input;
    slot.iosurf = iosurf;
    slot.mem = mem;
    slot.tex = tex;
    slot.view = view;
    auto [ins, _] = shared_slots_.emplace(id, slot);
    return &ins->second;
  }
#endif

  void clear_shared_slots() {
    for (auto& [_, slot] : shared_slots_) slot.release();
    shared_slots_.clear();
    if (qcx_) {
      const char* clr = "globalThis.__motolii_tex_cache = {};";
      JS_FreeValue(qcx_, JS_Eval(qcx_, clr, std::strlen(clr), "clr_tex",
                                 JS_EVAL_TYPE_GLOBAL));
    }
  }

  bool ensure_fallback_target(uint32_t w, uint32_t h) {
    if (fb_tex_ && fb_w_ == w && fb_h_ == h) return true;
    release_fallback_target();
    WGPUTextureDescriptor td{};
    td.size = {w, h, 1};
    td.format = WGPUTextureFormat_BGRA8Unorm;
    td.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc |
               WGPUTextureUsage_TextureBinding;
    td.dimension = WGPUTextureDimension_2D;
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    fb_tex_ = wgpuDeviceCreateTexture(gpu_.getDevice(), &td);
    if (!fb_tex_) return false;
    WGPUTextureViewDescriptor vd{};
    vd.format = WGPUTextureFormat_BGRA8Unorm;
    vd.dimension = WGPUTextureViewDimension_2D;
    vd.mipLevelCount = 1;
    vd.arrayLayerCount = 1;
    vd.aspect = WGPUTextureAspect_All;
    fb_view_ = wgpuTextureCreateView(fb_tex_, &vd);
    if (!fb_view_) {
      release_fallback_target();
      return false;
    }
    fb_w_ = w;
    fb_h_ = h;
    return true;
  }

  void release_fallback_target() {
    if (fb_readbuf_) wgpuBufferRelease(fb_readbuf_), fb_readbuf_ = nullptr;
    fb_readbuf_size_ = 0;
    if (fb_view_) wgpuTextureViewRelease(fb_view_), fb_view_ = nullptr;
    if (fb_tex_) wgpuTextureRelease(fb_tex_), fb_tex_ = nullptr;
    fb_w_ = fb_h_ = 0;
  }

  bool readback_to_shm(WGPUTexture tex, uint32_t w, uint32_t h,
                       const std::string& shm_path, uint64_t out_offset,
                       std::string& err) {
    const uint32_t bpr = ((w * 4u) + 255u) & ~255u;
    const size_t total = (size_t)bpr * h;
    if (!fb_readbuf_ || fb_readbuf_size_ < total) {
      if (fb_readbuf_) wgpuBufferRelease(fb_readbuf_);
      WGPUBufferDescriptor bd{};
      bd.size = total;
      bd.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
      fb_readbuf_ = wgpuDeviceCreateBuffer(gpu_.getDevice(), &bd);
      fb_readbuf_size_ = fb_readbuf_ ? total : 0;
    }
    if (!fb_readbuf_) {
      err = "failed creating readback buffer";
      return false;
    }

    WGPUCommandEncoder enc =
        wgpuDeviceCreateCommandEncoder(gpu_.getDevice(), nullptr);
    WGPUTexelCopyTextureInfo src{};
    src.texture = tex;
    src.aspect = WGPUTextureAspect_All;
    WGPUTexelCopyBufferInfo dst{};
    dst.buffer = fb_readbuf_;
    dst.layout.bytesPerRow = bpr;
    dst.layout.rowsPerImage = h;
    WGPUExtent3D ext{w, h, 1};
    wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
    WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
    wgpuQueueSubmit(gpu_.getQueue(), 1, &cmd);
    wgpuCommandBufferRelease(cmd);
    wgpuCommandEncoderRelease(enc);

    struct MapState {
      bool done = false;
      WGPUMapAsyncStatus status = WGPUMapAsyncStatus_Error;
    } ms;
    WGPUBufferMapCallbackInfo mci{};
    mci.mode = WGPUCallbackMode_AllowProcessEvents;
    mci.callback = [](WGPUMapAsyncStatus st, WGPUStringView, void* ud1, void*) {
      auto* s = static_cast<MapState*>(ud1);
      s->status = st;
      s->done = true;
    };
    mci.userdata1 = &ms;
    wgpuBufferMapAsync(fb_readbuf_, WGPUMapMode_Read, 0, total, mci);
    while (!ms.done) wgpuInstanceProcessEvents(gpu_.getInstance());
    if (ms.status != WGPUMapAsyncStatus_Success) {
      err = "readback mapAsync failed";
      return false;
    }

    const auto* mapped = static_cast<const uint8_t*>(
        wgpuBufferGetConstMappedRange(fb_readbuf_, 0, total));
    std::vector<uint8_t> rgba((size_t)w * h * 4);
    if (mapped) {
      for (uint32_t y = 0; y < h; ++y) {
        const uint8_t* row = mapped + (size_t)y * bpr;
        uint8_t* out = rgba.data() + (size_t)y * w * 4;
        for (uint32_t x = 0; x < w; ++x) {
          out[x * 4 + 0] = row[x * 4 + 2];
          out[x * 4 + 1] = row[x * 4 + 1];
          out[x * 4 + 2] = row[x * 4 + 0];
          out[x * 4 + 3] = row[x * 4 + 3];
        }
      }
    }
    wgpuBufferUnmap(fb_readbuf_);

    std::fstream fs(shm_path,
                    std::ios::binary | std::ios::in | std::ios::out);
    if (!fs) {
      err = "cannot open shmPath: " + shm_path;
      return false;
    }
    fs.seekp((std::streamoff)out_offset, std::ios::beg);
    fs.write(reinterpret_cast<const char*>(rgba.data()),
             (std::streamsize)rgba.size());
    fs.flush();
    return true;
  }

  std::string script_path_;
  mystral::webgpu::Context gpu_;
  std::unique_ptr<mystral::js::Engine> js_;
  JSContext* qcx_ = nullptr;
  JSRuntime* qrt_ = nullptr;
  JSValue mod_ns_ = JS_UNDEFINED;
  bool loaded_ = false;

  std::unordered_map<uint64_t, SharedOutSlot> shared_slots_;
  uint64_t cached_mesh_version_ = 0;
  WGPUTexture fb_tex_ = nullptr;
  WGPUTextureView fb_view_ = nullptr;
  WGPUBuffer fb_readbuf_ = nullptr;
  size_t fb_readbuf_size_ = 0;
  uint32_t fb_w_ = 0;
  uint32_t fb_h_ = 0;
};

}  // namespace

int main(int argc, char** argv) {
  // Isolate JSON-lines protocol channel so Dawn / Mystral stdout logs never
  // corrupt parent IPC.
#ifdef _WIN32
  int proto_fd = _dup(1);
  _dup2(2, 1);
  _setmode(proto_fd, _O_BINARY);
  g_proto_out = _fdopen(proto_fd, "wb");
#else
  int proto_fd = dup(STDOUT_FILENO);
  dup2(STDERR_FILENO, STDOUT_FILENO);
  g_proto_out = fdopen(proto_fd, "wb");
#endif

  if (argc < 2) {
    send_error("missing script path");
    return 1;
  }
  const std::string script_path = argv[1];
  g_three_dir = find_three_dir();

  NativeWebGpuWorker worker(script_path);
  std::string err;
  if (!worker.init_gpu(err) || !worker.init_js(err)) {
    send_error(err);
    return 1;
  }

  send_json_line("{\"ok\":true,\"ready\":true,\"runner\":\"native_webgpu\"}");

  std::string line;
  while (std::getline(std::cin, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;

    rapidjson::Document req;
    if (req.Parse(line.c_str()).HasParseError() || !req.IsObject()) {
      send_error("invalid json request");
      continue;
    }
    const std::string op =
        (req.HasMember("op") && req["op"].IsString()) ? req["op"].GetString() : "";
    if (op == "quit") {
      send_json_line("{\"ok\":true}");
      break;
    } else if (op == "describe") {
      err.clear();
      if (!worker.load_script(err)) {
        send_error(err);
      } else {
        send_json_line(worker.build_describe_response());
      }
    } else if (op == "reload") {
      std::string resp;
      err.clear();
      if (!worker.handle_reload(resp, err)) {
        send_error(err);
      } else {
        send_json_line(resp);
      }
    } else if (op == "render") {
      std::string resp;
      err.clear();
      if (!worker.handle_render(req, resp, err)) {
        send_error(err);
      } else {
        send_json_line(resp);
      }
    } else if (op == "analyze") {
      std::string resp;
      err.clear();
      if (!worker.handle_analyze(req, resp, err)) {
        send_error(err);
      } else {
        send_json_line(resp);
      }
    } else {
      send_error("unknown op: " + op);
    }
  }
  return 0;
}
