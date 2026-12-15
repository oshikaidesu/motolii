// QuickJS-ng evaluator for anime.js easing expressions.
#include "community/quickjs/script.h"

#include <quickjs.h>

#include <chrono>
#include <mutex>
#include <string>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

const std::string& anime_prelude() {
  static const std::string text =
      read_text(doc_engine("community/quickjs/anime_prelude.js"));
  return text;
}

}  // namespace

double anime_ease(const std::string& bundle, const std::string& said, double u,
                  std::string* trouble) {
  static std::mutex one;
  static JSRuntime* rt = nullptr;
  static JSContext* cx = nullptr;
  static JSValue at = JS_UNDEFINED;
  static std::string why;
  static std::chrono::steady_clock::time_point deadline =
      std::chrono::steady_clock::time_point::max();
  struct DeadlineGuard {
    std::chrono::steady_clock::time_point* slot;
    DeadlineGuard(std::chrono::steady_clock::time_point* s,
                  std::chrono::milliseconds limit)
        : slot(s) {
      *slot = std::chrono::steady_clock::now() + limit;
    }
    ~DeadlineGuard() { *slot = std::chrono::steady_clock::time_point::max(); }
  };
  std::lock_guard<std::mutex> held(one);
  if (!rt) {
    rt = JS_NewRuntime();
    // Sandbox untrusted easing expressions against OOM, deep recursion, and
    // infinite loops.
    JS_SetMemoryLimit(rt, 32u * 1024u * 1024u);
    JS_SetMaxStackSize(rt, 256u * 1024u);
    JS_SetInterruptHandler(
        rt,
        [](JSRuntime*, void* opaque) -> int {
          const auto limit =
              *static_cast<const std::chrono::steady_clock::time_point*>(
                  opaque);
          return std::chrono::steady_clock::now() > limit ? 1 : 0;
        },
        &deadline);
    cx = JS_NewContext(rt);
    JS_UpdateStackTop(rt);
    const std::string bundle_text = read_text(bundle);
    const std::string src =
        std::string(
            "globalThis.setImmediate = function () { return 0; }; "
            "globalThis.clearImmediate = function () {};\n") +
        bundle_text + anime_prelude();
    JSValue ran = JS_UNDEFINED;
    {
      DeadlineGuard init_guard(&deadline, std::chrono::milliseconds(2000));
      ran = JS_Eval(cx, src.c_str(), src.size(), "anime", JS_EVAL_TYPE_GLOBAL);
    }
    if (bundle_text.empty() || JS_IsException(ran)) {
      if (JS_IsException(ran)) JS_FreeValue(cx, JS_GetException(cx));
      why = "anime.js is not where it is stored: " + bundle;
    }
    JS_FreeValue(cx, ran);
    JSValue g = JS_GetGlobalObject(cx);
    at = JS_GetPropertyStr(cx, g, "__ease_at");
    JS_FreeValue(cx, g);
  }
  if (!why.empty()) {
    if (trouble) *trouble = why;
    return u;
  }
  JS_UpdateStackTop(rt);
  JSValue args[2] = {JS_NewStringLen(cx, said.c_str(), said.size()),
                     JS_NewFloat64(cx, u)};
  if (JS_IsException(args[0])) {
    JS_FreeValue(cx, JS_GetException(cx));
    if (trouble) *trouble = "out of memory";
    JS_RunGC(rt);
    return u;
  }
  JSValue out = JS_UNDEFINED;
  double v = u;
  bool ok = false;
  {
    DeadlineGuard call_guard(&deadline, std::chrono::milliseconds(50));
    out = JS_Call(cx, at, JS_UNDEFINED, 2, args);
    if (!JS_IsException(out)) {
      if (JS_ToFloat64(cx, &v, out) < 0) {
        JS_FreeValue(cx, JS_GetException(cx));
        v = u;
      } else {
        ok = true;
      }
    }
  }
  JS_FreeValue(cx, args[0]);
  if (JS_IsException(out)) {
    JSValue e = JS_GetException(cx);
    const char* s = nullptr;
    {
      DeadlineGuard fmt_guard(&deadline, std::chrono::milliseconds(50));
      s = JS_ToCString(cx, e);
    }
    if (!s) JS_FreeValue(cx, JS_GetException(cx));
    if (trouble) *trouble = s ? s : "interrupted";
    JS_FreeCString(cx, s);
    JS_FreeValue(cx, e);
    JS_RunGC(rt);
  } else if (!ok) {
    if (trouble) *trouble = "easing did not return a number";
    JS_RunGC(rt);
  }
  JS_FreeValue(cx, out);
  return v;
}

}  // namespace motolii
