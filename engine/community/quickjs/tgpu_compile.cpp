// Compiles TypeGPU (.tgpu.js) shader modules into WGSL via QuickJS-ng native
// ES module loading backed by real TypeGPU 0.12.10 + tinyest-for-wgsl
// runtime `'use gpu'` transpilation (third_party/js/typegpu/).
#include "community/quickjs/tgpu_compile.h"

#include <quickjs.h>

#include <chrono>
#include <cstring>
#include <filesystem>
#include <sstream>
#include <string>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

const std::string& tgpu_bundle_src(const char* rel) {
  if (std::strcmp(rel, "data") == 0) {
    static const std::string src =
        read_text(doc_engine("third_party/js/typegpu/data.mjs"));
    return src;
  }
  if (std::strcmp(rel, "std") == 0) {
    static const std::string src =
        read_text(doc_engine("third_party/js/typegpu/std.mjs"));
    return src;
  }
  if (std::strcmp(rel, "transform") == 0) {
    static const std::string src =
        read_text(doc_engine("third_party/js/typegpu/transform.mjs"));
    return src;
  }
  static const std::string src =
      read_text(doc_engine("third_party/js/typegpu/typegpu.mjs"));
  return src;
}

std::string js_exception_text(JSContext* cx) {
  JSValue exc = JS_GetException(cx);
  const char* s = JS_ToCString(cx, exc);
  std::string out = s ? s : "TypeGPU evaluation failed";
  if (s) JS_FreeCString(cx, s);
  JS_FreeValue(cx, exc);
  return out;
}

// Runs TypeGPU's runtime `'use gpu'` + auto-naming transformer (`transform.mjs`,
// backed by `acorn` + `tinyest-for-wgsl`) on user module source when present.
std::string tgpu_transform_src(JSContext* cx, const std::string& raw) {
  if (raw.find("use gpu") == std::string::npos &&
      raw.find("typegpu") == std::string::npos &&
      raw.find("tgpu") == std::string::npos) {
    return raw;
  }
  JSValue g = JS_GetGlobalObject(cx);
  JSValue fn = JS_GetPropertyStr(cx, g, "__tgpuTransform");
  JS_FreeValue(cx, g);
  if (!JS_IsFunction(cx, fn)) {
    JS_FreeValue(cx, fn);
    return raw;
  }
  JSValue arg = JS_NewStringLen(cx, raw.c_str(), raw.size());
  JSValue res = JS_Call(cx, fn, JS_UNDEFINED, 1, &arg);
  JS_FreeValue(cx, arg);
  JS_FreeValue(cx, fn);
  if (JS_IsException(res)) {
    JS_FreeValue(cx, JS_GetException(cx));
    JS_FreeValue(cx, res);
    return raw;
  }
  std::string out = raw;
  if (JS_IsString(res)) {
    const char* s = JS_ToCString(cx, res);
    if (s) out = s, JS_FreeCString(cx, s);
  }
  JS_FreeValue(cx, res);
  return out;
}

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

// Native QuickJS ES module loader resolving `typegpu`, `typegpu/data`,
// `typegpu/std`, `typegpu/transform`, and relative sibling `.js` modules.
JSModuleDef* tgpu_module_loader(JSContext* cx, const char* module_name,
                                void* opaque) {
  const std::string name(module_name ? module_name : "");
  std::string src;
  bool isUserModule = false;
  if (name == "typegpu") {
    src = tgpu_bundle_src("main");
  } else if (name == "typegpu/data") {
    src = tgpu_bundle_src("data");
  } else if (name == "typegpu/std") {
    src = tgpu_bundle_src("std");
  } else if (name == "typegpu/transform") {
    src = tgpu_bundle_src("transform");
  } else {
    const auto* baseDir = static_cast<const std::filesystem::path*>(opaque);
    std::filesystem::path p(name);
    if (p.is_relative() && baseDir) p = *baseDir / p;
    std::error_code ec;
    const auto canon = std::filesystem::weakly_canonical(p, ec);
    const bool allowed =
        !ec && !canon.empty() &&
        ((baseDir && path_within_root(canon, *baseDir)) ||
         path_within_root(canon, doc_engine("third_party/js")) ||
         path_within_root(canon, doc_engine("..") / "shelves"));
    if (!allowed) {
      JS_ThrowReferenceError(
          cx, "TypeGPU module import outside allowed roots: '%s'",
          name.c_str());
      return nullptr;
    }
    src = read_text(canon);
    isUserModule = true;
  }
  if (src.empty()) {
    JS_ThrowReferenceError(cx, "could not load TypeGPU module '%s'",
                           name.c_str());
    return nullptr;
  }
  if (isUserModule) src = tgpu_transform_src(cx, src);
  JSValue func =
      JS_Eval(cx, src.c_str(), src.size(), name.c_str(),
              JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(func)) return nullptr;
  auto* m = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(func));
  JS_FreeValue(cx, func);
  return m;
}

}  // namespace

bool tgpu_is(const std::string& file) {
  static constexpr const char* kSuffix = ".tgpu.js";
  const size_t n = std::strlen(kSuffix);
  return file.size() >= n &&
         file.compare(file.size() - n, n, kSuffix) == 0;
}

std::string tgpu_compile_wgsl(const std::string& file, std::string& why) {
  why.clear();
  const std::string raw = read_text(file);
  if (raw.empty()) {
    why = "TypeGPU file is empty or unreadable: " + file;
    return "";
  }

  // Extract leading `//` comment block so Motolii `--track@`, `--compute:N`,
  // `--label:`, and `--tag:` headers propagate verbatim into the output WGSL.
  std::string header;
  {
    std::istringstream in(raw);
    for (std::string line; std::getline(in, line);) {
      if (line.rfind("//", 0) == 0) {
        header += line + "\n";
      } else if (line.find_first_not_of(" \t\r") == std::string::npos) {
        header += "\n";
      } else {
        break;
      }
    }
  }

  JSRuntime* rt = JS_NewRuntime();
  if (!rt) {
    why = "failed to create QuickJS runtime for TypeGPU";
    return "";
  }
  JS_SetMemoryLimit(rt, 128ull << 20);
  auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(5);
  JS_SetInterruptHandler(
      rt,
      [](JSRuntime*, void* opaque) -> int {
        return std::chrono::steady_clock::now() >
                       *static_cast<std::chrono::steady_clock::time_point*>(
                           opaque)
                   ? 1
                   : 0;
      },
      &deadline);
  std::error_code absEc;
  const std::filesystem::path absPath = std::filesystem::absolute(file, absEc);
  const std::string modFile = absEc ? file : absPath.generic_string();
  const std::filesystem::path baseDir = std::filesystem::path(modFile).parent_path();
  JS_SetModuleLoaderFunc(rt, nullptr, tgpu_module_loader,
                         const_cast<std::filesystem::path*>(&baseDir));

  JSContext* cx = JS_NewContext(rt);
  if (!cx) {
    JS_FreeRuntime(rt);
    why = "failed to create QuickJS context for TypeGPU";
    return "";
  }

  auto fail = [&](const std::string& msg) -> std::string {
    why = msg;
    JS_FreeContext(cx);
    JS_FreeRuntime(rt);
    return "";
  };

  // Provide minimal `console` and `process.env` expected by TypeGPU in QuickJS.
  {
    static constexpr const char* kEnvStub =
        "globalThis.console = globalThis.console || "
        "{ log(){}, warn(){}, error(){}, info(){}, debug(){} };"
        "globalThis.process = globalThis.process || { env: {} };";
    JSValue c = JS_Eval(cx, kEnvStub, std::strlen(kEnvStub), "<env>",
                        JS_EVAL_TYPE_GLOBAL);
    JS_FreeValue(cx, c);
  }

  // Register the Acorn + tinyest-for-wgsl `'use gpu'` runtime transformer.
  if (!tgpu_bundle_src("transform").empty()) {
    static constexpr const char* kLoadXform =
        "import { transformTypeGpu } from 'typegpu/transform';"
        "globalThis.__tgpuTransform = transformTypeGpu;";
    JSValue x = JS_Eval(cx, kLoadXform, std::strlen(kLoadXform), "<xform>",
                        JS_EVAL_TYPE_MODULE);
    for (JSContext* job = nullptr; JS_ExecutePendingJob(rt, &job) > 0;) {
    }
    JS_FreeValue(cx, x);
  }

  const std::string transformed = tgpu_transform_src(cx, raw);
  const bool isModule = JS_DetectModule(transformed.c_str(), transformed.size());
  JSValue outVal = JS_UNDEFINED;
  JSValue res = JS_UNDEFINED;

  if (isModule) {
    JSValue modVal = JS_Eval(cx, transformed.c_str(), transformed.size(),
                             modFile.c_str(),
                             JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(modVal)) return fail(js_exception_text(cx));
    auto* mod = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(modVal));
    res = JS_EvalFunction(cx, modVal);
    for (JSContext* job = nullptr; JS_ExecutePendingJob(rt, &job) > 0;) {
    }
    if (JS_IsException(res)) {
      JS_FreeValue(cx, res);
      return fail(js_exception_text(cx));
    }
    if (JS_PromiseState(cx, res) == JS_PROMISE_REJECTED) {
      JSValue errVal = JS_PromiseResult(cx, res);
      const char* es = JS_ToCString(cx, errVal);
      std::string msg = es ? es : "TypeGPU module evaluation rejected";
      if (es) JS_FreeCString(cx, es);
      JS_FreeValue(cx, errVal);
      JS_FreeValue(cx, res);
      return fail(msg);
    }
    JSValue ns = JS_GetModuleNamespace(cx, mod);
    if (!JS_IsException(ns)) {
      for (const char* prop : {"default", "wgsl", "shader"}) {
        JSValue cand = JS_GetPropertyStr(cx, ns, prop);
        if (JS_IsException(cand)) {
          JS_FreeValue(cx, JS_GetException(cx));
          continue;
        }
        if (!JS_IsUndefined(cand) && !JS_IsNull(cand)) {
          outVal = cand;
          break;
        }
        JS_FreeValue(cx, cand);
      }
      JS_FreeValue(cx, ns);
    }
  } else {
    // Non-module script: expose `tgpu`, `d`, and `std` on globalThis.
    static constexpr const char* kPre =
        "import tgpu, { d, std } from 'typegpu';"
        "globalThis.tgpu = tgpu; globalThis.d = d; globalThis.std = std;";
    JSValue pre =
        JS_Eval(cx, kPre, std::strlen(kPre), "<tgpu>", JS_EVAL_TYPE_MODULE);
    for (JSContext* job = nullptr; JS_ExecutePendingJob(rt, &job) > 0;) {
    }
    if (JS_IsException(pre)) {
      JS_FreeValue(cx, pre);
      return fail(js_exception_text(cx));
    }
    if (JS_PromiseState(cx, pre) == JS_PROMISE_REJECTED) {
      JSValue errVal = JS_PromiseResult(cx, pre);
      const char* es = JS_ToCString(cx, errVal);
      std::string msg = es ? es : "TypeGPU prelude rejected";
      if (es) JS_FreeCString(cx, es);
      JS_FreeValue(cx, errVal);
      JS_FreeValue(cx, pre);
      return fail(msg);
    }
    JS_FreeValue(cx, pre);
    res = JS_Eval(cx, transformed.c_str(), transformed.size(), file.c_str(),
                  JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(res)) {
      JS_FreeValue(cx, res);
      return fail(js_exception_text(cx));
    }
  }

  JSValue g = JS_GetGlobalObject(cx);
  if (JS_IsUndefined(outVal)) {
    for (const char* prop : {"__tgpu_out", "wgsl", "shader"}) {
      JSValue cand = JS_GetPropertyStr(cx, g, prop);
      if (!JS_IsUndefined(cand) && !JS_IsNull(cand)) {
        outVal = cand;
        break;
      }
      JS_FreeValue(cx, cand);
    }
  }
  if (JS_IsUndefined(outVal)) outVal = JS_DupValue(cx, res);
  if (JS_IsFunction(cx, outVal)) {
    JSValue called = JS_Call(cx, outVal, JS_UNDEFINED, 0, nullptr);
    JS_FreeValue(cx, outVal);
    if (JS_IsException(called)) {
      JS_FreeValue(cx, called);
      JS_FreeValue(cx, g);
      JS_FreeValue(cx, res);
      return fail(js_exception_text(cx));
    }
    outVal = called;
  }

  std::string body;
  if (JS_IsString(outVal)) {
    const char* s = JS_ToCString(cx, outVal);
    if (s) body = s, JS_FreeCString(cx, s);
  } else {
    why = "TypeGPU module must evaluate to or export a WGSL string";
  }

  JS_FreeValue(cx, outVal);
  JS_FreeValue(cx, g);
  JS_FreeValue(cx, res);
  JS_FreeContext(cx);
  JS_FreeRuntime(rt);

  if (body.empty()) {
    if (why.empty()) why = "TypeGPU module produced empty WGSL";
    return "";
  }
  return header + "\n" + body + "\n";
}

}  // namespace motolii
