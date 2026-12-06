// Builds a layer's 3D shape by running a three.js shape script in QuickJS.
//
// three.js is MIT licensed (github.com/mrdoob/three.js, r186). The library is
// build/three.core.js plus two of its examples, under third_party/js/three.
//
// A shape script lives in solids/*.js. Its parameters are declared in its
// header comment, as for a preset script (see script.h), and it exports
// `solid(k)`, which returns a BufferGeometry. The script is run unmodified, the
// same way three_isf.cpp runs a three.js effect, and the geometry's typed
// arrays are copied out into a SolidMesh.
//
// A single QuickJS runtime is shared by all calls, because loading
// three.core.js takes about 24 ms. Modules it has loaded are cached by name.
#include "community/three/solid_three.h"

#include <quickjs.h>

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// Returns the whole contents of `file`, or an empty string if it cannot be
// read.
std::string solid_text(const std::string& file) { return read_text(file); }

}  // namespace

struct SolidFlags {
  bool is = false;
  bool reads = false;
  bool moves = false;
};
// Cached by (file, mtime) with 250ms stat throttle since doc_fx_list / doc_layers_fx query every frame.
static SolidFlags solid_flags(const std::string& file) {
  if (file.size() < 3 || file.compare(file.size() - 3, 3, ".js") != 0)
    return {};
  struct CachedFlags {
    std::filesystem::file_time_type stamp;
    std::chrono::steady_clock::time_point lastStat{};
    SolidFlags flags;
  };
  static std::mutex lock;
  static std::map<std::string, CachedFlags> known;
  const auto now = std::chrono::steady_clock::now();
  std::lock_guard<std::mutex> guard(lock);
  auto at = known.find(file);
  if (at != known.end() &&
      (now - at->second.lastStat) < std::chrono::milliseconds(250)) {
    return at->second.flags;
  }
  std::error_code wrong;
  const auto stamp = std::filesystem::last_write_time(file, wrong);
  if (at == known.end() || at->second.stamp != stamp) {
    const std::string text = solid_text(file);
    const bool is = text.find("export function solid") != std::string::npos;
    const bool reads = is && text.find("k.alpha") != std::string::npos;
    const bool moves = is && text.find("k.time") != std::string::npos;
    at = known.insert_or_assign(file,
                                CachedFlags{stamp, now, SolidFlags{is, reads, moves}})
             .first;
  } else {
    at->second.lastStat = now;
  }
  return at->second.flags;
}
// See solid_three.h.
bool solid_is(const std::string& file) { return solid_flags(file).is; }
// See solid_three.h.
bool solid_reads(const std::string& file) { return solid_flags(file).reads; }
// See solid_three.h.
bool solid_moves(const std::string& file) { return solid_flags(file).moves; }

namespace {

struct SolidRuntimeState {
  std::chrono::steady_clock::time_point deadline =
      std::chrono::steady_clock::time_point::max();
  std::filesystem::path entry_file;
  std::filesystem::path script_dir;
};

bool path_within_root(const std::filesystem::path& canon_target,
                      const std::filesystem::path& root) {
  if (root.empty()) return false;
  std::error_code ec;
  const auto canon_root = std::filesystem::weakly_canonical(root, ec);
  if (ec || canon_root.empty() || canon_root == canon_root.root_path())
    return false;
  const auto rel = canon_target.lexically_relative(canon_root);
  if (rel.empty()) return false;
  auto it = rel.begin();
  return it != rel.end() && *it != "..";
}

// QuickJS module-name normalizer. Resolves the import `name` found in the
// module `base` to a full path. The bare name 'three' maps to the three.core.js
// beside the importing file, as in the import map of three.js's
// examples/*.html. Relative names are resolved against the importing file's
// directory.
char* solid_name(JSContext* cx, const char* base, const char* name, void*) {
  std::string b = base ? base : "";
  if (const size_t q = b.find('?'); q != std::string::npos) b.resize(q);
  std::string n = name ? name : "";
  std::string tail;
  if (const size_t q = n.find('?'); q != std::string::npos) {
    tail = n.substr(q);
    n.resize(q);
  }
  const std::filesystem::path dir = std::filesystem::path(b).parent_path();
  const std::filesystem::path to =
      n == "three"             ? dir / "three.core.js"
      : (!n.empty() && n[0] == '.') ? dir / n
                                    : std::filesystem::path(n);
  const std::string out = to.lexically_normal().generic_string() + tail;
  return js_strdup(cx, out.c_str());
}
// QuickJS module loader. Compiles the module at the path `name` without running
// it. Strips any `?v=...` hot-reload cache buster before reading disk.
JSModuleDef* solid_load(JSContext* cx, const char* name, void* opaque) {
  std::string path = name ? name : "";
  if (const size_t q = path.find('?'); q != std::string::npos) path.resize(q);
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(path, ec);
  const auto* state = static_cast<const SolidRuntimeState*>(opaque);
  const bool allowed =
      !ec && !canon.empty() &&
      ((state && !state->entry_file.empty() && canon == state->entry_file) ||
       (state && path_within_root(canon, state->script_dir)) ||
       path_within_root(canon, doc_engine("third_party/js")) ||
       path_within_root(canon, doc_engine("community/three")) ||
       path_within_root(canon, doc_engine("..") / "shelves"));
  if (!allowed) {
    JS_ThrowReferenceError(cx, "solid module import outside allowed roots: %s",
                           path.c_str());
    return nullptr;
  }
  const std::string src = solid_text(canon.generic_string());
  JSValue built = JS_Eval(cx, src.c_str(), src.size(), name,
                          JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(built)) return nullptr;
  auto* m = (JSModuleDef*)JS_VALUE_GET_PTR(built);
  JS_FreeValue(cx, built);
  return m;
}

// JavaScript run after the shape script is imported, in solid_wrap.js beside
// this file. Read once; the text is small.
const std::string& solid_wrap() {
  static const std::string text =
      read_text(doc_engine("community/three/solid_wrap.js"));
  return text;
}

// Copies the typed array held in the global property `name` of `g` into `into`,
// reinterpreting its bytes as T. `into` is left unchanged if the property is
// not a typed array.
template <typename T>
void solid_array(JSContext* cx, JSValue g, const char* name,
                 std::vector<T>& into) {
  JSValue a = JS_GetPropertyStr(cx, g, name);
  if (JS_IsException(a)) {
    JS_FreeValue(cx, JS_GetException(cx));
    return;
  }
  size_t from = 0, bytes = 0, each = 0, size = 0;
  JSValue buffer = JS_GetTypedArrayBuffer(cx, a, &from, &bytes, &each);
  if (JS_IsException(buffer)) {
    JS_FreeValue(cx, JS_GetException(cx));
  } else {
    const uint8_t* p = JS_GetArrayBuffer(cx, &size, buffer);
    if (!p) {
      JS_FreeValue(cx, JS_GetException(cx));
    } else if (each == sizeof(T) && from <= size && bytes <= size - from &&
               (bytes % sizeof(T)) == 0) {
      into.resize(bytes / sizeof(T));
      if (bytes > 0) std::memcpy(into.data(), p + from, bytes);
    }
  }
  JS_FreeValue(cx, buffer), JS_FreeValue(cx, a);
}

}  // namespace

// See solid_three.h. The runtime and context are created on first use and are
// guarded by a mutex, so calls from several threads are serialized.
bool solid_three(const std::string& file,
                 const std::map<std::string, double>& numbers,
                 const std::map<std::string, std::string>& words, double wide,
                 double high, const std::vector<uint8_t>& cover, int coverW,
                 int coverH, SolidMesh& out, std::string& why,
                 const std::vector<std::vector<float>>* contours) {
  static std::mutex lock;
  static JSRuntime* rt = nullptr;
  static JSContext* cx = nullptr;
  static JSValue runWrap = JS_UNDEFINED;
  static SolidRuntimeState state;
  static int built = 0;
  std::lock_guard<std::mutex> hold(lock);
  if (!rt) {
    rt = JS_NewRuntime();
    // Cap memory, stack, and per-call runtime so untrusted solid scripts cannot hang or OOM.
    JS_SetMemoryLimit(rt, 128u * 1024u * 1024u);
    JS_SetMaxStackSize(rt, 512u * 1024u);
    JS_SetInterruptHandler(
        rt,
        [](JSRuntime*, void* opaque) -> int {
          const auto* st = static_cast<const SolidRuntimeState*>(opaque);
          return std::chrono::steady_clock::now() > st->deadline ? 1 : 0;
        },
        &state);
    cx = JS_NewContext(rt);
    JS_SetModuleLoaderFunc(rt, solid_name, solid_load, &state);
  }
  // Shared runtime may be called from different render/worker threads.
  JS_UpdateStackTop(rt);
  JSValue g = JS_GetGlobalObject(cx);
  if (!JS_IsFunction(cx, runWrap)) {
    const std::string& wrap = solid_wrap();
    JSValue init = JS_Eval(cx, wrap.c_str(), wrap.size(), "<solid_wrap>",
                           JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(init)) JS_FreeValue(cx, JS_GetException(cx));
    JS_FreeValue(cx, init);
    JS_FreeValue(cx, runWrap);
    runWrap = JS_GetPropertyStr(cx, g, "__runSolid");
  }
  JSValue k = JS_NewObject(cx);
  for (const auto& [n, v] : numbers)
    JS_SetPropertyStr(cx, k, n.c_str(), JS_NewFloat64(cx, v));
  for (const auto& [n, w] : words)
    JS_SetPropertyStr(cx, k, n.c_str(), JS_NewString(cx, w.c_str()));
  JS_SetPropertyStr(cx, k, "w", JS_NewFloat64(cx, wide)),
      JS_SetPropertyStr(cx, k, "h", JS_NewFloat64(cx, high));
  JS_SetPropertyStr(cx, k, "coverW", JS_NewInt32(cx, coverW)),
      JS_SetPropertyStr(cx, k, "coverH", JS_NewInt32(cx, coverH));
  JS_SetPropertyStr(cx, g, "__k", k);
  JS_SetPropertyStr(
      cx, g, "__cover",
      cover.empty() ? JS_UNDEFINED
                    : JS_NewArrayBufferCopy(cx, cover.data(), cover.size()));
  if (contours && !contours->empty()) {
    JSValue arr = JS_NewArray(cx);
    for (size_t i = 0; i < contours->size(); ++i) {
      const auto& ring = (*contours)[i];
      JSValue buf = JS_NewArrayBufferCopy(
          cx, reinterpret_cast<const uint8_t*>(ring.data()),
          ring.size() * sizeof(float));
      JS_SetPropertyUint32(cx, arr, (uint32_t)i, buf);
    }
    JS_SetPropertyStr(cx, g, "__contours", arr);
  } else {
    JS_SetPropertyStr(cx, g, "__contours", JS_UNDEFINED);
  }
  JS_SetPropertyStr(cx, g, "__why", JS_NewString(cx, ""));
  // Cache-bust QuickJS's module table whenever the solid script changes on disk,
  // and register the imported solid() once per (path, version) to avoid leaking wrapper modules.
  static std::map<std::string, std::pair<std::filesystem::file_time_type, int>>
      versions;
  static std::map<std::string, int> registeredVersion;
  const std::string abs =
      std::filesystem::absolute(file).lexically_normal().generic_string();
  std::error_code ec;
  const auto stamp = std::filesystem::last_write_time(abs, ec);
  auto& verEntry = versions[abs];
  if (verEntry.second == 0 || (!ec && verEntry.first != stamp)) {
    verEntry.first = stamp;
    ++verEntry.second;
  }
  auto escapeJs = [](const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
      if (c == '\\' || c == '\'') out.push_back('\\');
      out.push_back(c);
    }
    return out;
  };
  const std::string key = abs + "?v=" + std::to_string(verEntry.second);
  JSValue ran = JS_UNDEFINED;
  {
    struct CallScope {
      SolidRuntimeState& st;
      CallScope(SolidRuntimeState& s, const std::filesystem::path& file_path,
                std::chrono::milliseconds limit)
          : st(s) {
        std::error_code wec;
        st.entry_file = std::filesystem::weakly_canonical(file_path, wec);
        if (wec) st.entry_file.clear();
        st.script_dir = file_path.parent_path();
        st.deadline = std::chrono::steady_clock::now() + limit;
      }
      ~CallScope() {
        st.deadline = std::chrono::steady_clock::time_point::max();
        st.entry_file.clear();
        st.script_dir.clear();
      }
    } scope(state, std::filesystem::path(abs), std::chrono::milliseconds(2000));
    if (registeredVersion[abs] != verEntry.second) {
      const std::string esc = escapeJs(key);
      const std::string regCode =
          "import { solid } from '" + esc +
          "';\n(globalThis.__solids || (globalThis.__solids = "
          "Object.create(null)))['" +
          esc + "'] = solid;\n";
      const std::string name = "<solid_reg " + std::to_string(++built) + ">";
      ran = JS_Eval(cx, regCode.c_str(), regCode.size(), name.c_str(),
                    JS_EVAL_TYPE_MODULE);
      for (JSContext* job = nullptr;;) {
        const int jr = JS_ExecutePendingJob(rt, &job);
        if (jr == 0) break;
        if (jr < 0) {
          if (job) JS_FreeValue(job, JS_GetException(job));
          break;
        }
      }
      if (!JS_IsException(ran)) {
        if (JS_PromiseState(cx, ran) == JS_PROMISE_REJECTED) {
          JSValue err = JS_PromiseResult(cx, ran);
          JS_FreeValue(cx, ran);
          ran = JS_Throw(cx, err);
        } else {
          registeredVersion[abs] = verEntry.second;
          JS_FreeValue(cx, ran);
          ran = JS_UNDEFINED;
        }
      }
    }
    if (!JS_IsException(ran)) {
      JS_SetPropertyStr(cx, g, "__solidKey", JS_NewString(cx, key.c_str()));
      ran = JS_Call(cx, runWrap, g, 0, nullptr);
      for (JSContext* job = nullptr;;) {
        const int jr = JS_ExecutePendingJob(rt, &job);
        if (jr == 0) break;
        if (jr < 0) {
          if (job) JS_FreeValue(job, JS_GetException(job));
          break;
        }
      }
    }
  }
  if (JS_IsException(ran)) {
    JSValue e = JS_GetException(cx);
    const char* s = JS_ToCString(cx, e);
    why = std::string("the shape's module: ") + (s ? s : "?");
    JS_FreeCString(cx, s), JS_FreeValue(cx, e);
    JS_RunGC(rt);
  } else if (JSValue w = JS_GetPropertyStr(cx, g, "__why");
             const char* s = JS_ToCString(cx, w)) {
    why = s;
    JS_FreeCString(cx, s), JS_FreeValue(cx, w);
  }
  JS_FreeValue(cx, ran);
  out = SolidMesh{};
  if (why.empty()) {
    solid_array(cx, g, "__pos", out.pos), solid_array(cx, g, "__nrm", out.nrm),
        solid_array(cx, g, "__uv", out.uv),
        solid_array(cx, g, "__idx", out.idx);
    JSValue r = JS_GetPropertyStr(cx, g, "__repeat");
    out.repeat = JS_ToBool(cx, r) > 0;
    JS_FreeValue(cx, r);
  }
  JS_FreeValue(cx, g);
  return why.empty();
}

}  // namespace motolii
