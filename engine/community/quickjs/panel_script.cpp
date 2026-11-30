// Sandboxed QuickJS evaluator for JS custom UI panels (WebView-less CEP).
// 詳細: docs/design/custom_panels.md
#include "community/quickjs/panel_script.h"

#include <quickjs.h>

#include <chrono>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

#include "base/file_read.h"
#include "base/hash.h"
#include "base/json.h"
#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

constexpr size_t kPanelMemoryLimit = 16 * 1024 * 1024;
constexpr auto kPanelTimeout = std::chrono::milliseconds(500);

struct TimeoutGuard {
  std::chrono::steady_clock::time_point deadline;
  bool timed_out = false;
};

template <typename Target>
int panel_interrupt(Target*, void* opaque) {
  auto* g = static_cast<TimeoutGuard*>(opaque);
  if (std::chrono::steady_clock::now() > g->deadline) {
    g->timed_out = true;
    return 1;
  }
  return 0;
}

std::string js_exception_string(JSContext* cx, bool timed_out) {
  if (timed_out) return "Panel script timed out (>500ms)";
  JSValue exc = JS_GetException(cx);
  std::string msg = "Panel script error";
  if (const char* s = JS_ToCString(cx, exc)) {
    msg = s;
    JS_FreeCString(cx, s);
  }
  JSValue stack = JS_GetPropertyStr(cx, exc, "stack");
  if (!JS_IsUndefined(stack) && !JS_IsNull(stack)) {
    if (const char* st = JS_ToCString(cx, stack)) {
      if (st[0] != '\0') msg += std::string("\n") + st;
      JS_FreeCString(cx, st);
    }
  }
  JS_FreeValue(cx, stack);
  JS_FreeValue(cx, exc);
  return msg;
}

// Compiles JS source to QuickJS bytecode once and caches it by content hash so
// repeated panel render/action calls skip lexing and parsing while keeping full
// per-call sandbox isolation.
std::vector<uint8_t> cached_bytecode(const std::string& source,
                                     const std::string& filename,
                                     std::string* error) {
  const uint64_t key = fnv1a64(filename + "\x01" + source);
  static std::mutex lock;
  static std::unordered_map<uint64_t, std::vector<uint8_t>> cache;
  {
    std::lock_guard<std::mutex> hold(lock);
    if (auto it = cache.find(key); it != cache.end()) return it->second;
  }
  JSRuntime* rt = JS_NewRuntime();
  JSContext* cx = JS_NewContext(rt);
  JSValue fn = JS_Eval(cx, source.c_str(), source.size(), filename.c_str(),
                       JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
  std::vector<uint8_t> out;
  if (JS_IsException(fn)) {
    if (error) *error = js_exception_string(cx, false);
    JS_FreeValue(cx, fn);
  } else {
    size_t len = 0;
    if (uint8_t* buf = JS_WriteObject(cx, &len, fn, JS_WRITE_OBJ_BYTECODE)) {
      out.assign(buf, buf + len);
      js_free(cx, buf);
    }
    JS_FreeValue(cx, fn);
  }
  JS_FreeContext(cx);
  JS_FreeRuntime(rt);
  if (!out.empty()) {
    std::lock_guard<std::mutex> hold(lock);
    if (cache.size() >= 64) cache.clear();
    cache[key] = out;
  }
  return out;
}

const std::vector<uint8_t>& panel_prelude_bytecode() {
  static const std::vector<uint8_t> bc = [] {
    const std::string src =
        read_text(doc_engine("community/quickjs/panel_prelude.js"));
    return cached_bytecode(src, "<panel_ui>", nullptr);
  }();
  return bc;
}

bool eval_bytecode(JSContext* cx, const std::vector<uint8_t>& bc) {
  if (bc.empty()) return false;
  JSValue obj = JS_ReadObject(cx, bc.data(), bc.size(), JS_READ_OBJ_BYTECODE);
  if (JS_IsException(obj)) {
    JS_FreeValue(cx, obj);
    return false;
  }
  JSValue res = JS_EvalFunction(cx, obj);
  const bool ok = !JS_IsException(res);
  JS_FreeValue(cx, res);
  return ok;
}

std::string eval_panel_call(const std::string& source,
                            const std::string& filename, const char* fn_name,
                            const char* fallback_fn,
                            const std::string* action_json,
                            const std::string& ctx_json, std::string* error) {
  std::string compileErr;
  const std::vector<uint8_t> scriptBc =
      cached_bytecode(source, filename, &compileErr);
  if (scriptBc.empty()) {
    if (error) *error = compileErr.empty() ? "Panel script error" : compileErr;
    return "";
  }

  JSRuntime* rt = JS_NewRuntime();
  JS_SetMemoryLimit(rt, kPanelMemoryLimit);
  TimeoutGuard guard{std::chrono::steady_clock::now() + kPanelTimeout, false};
  JS_SetInterruptHandler(rt, static_cast<JSInterruptHandler*>(&panel_interrupt),
                         &guard);
  JSContext* cx = JS_NewContext(rt);

  auto fail = [&](const std::string& msg) -> std::string {
    if (error) *error = msg;
    JS_FreeContext(cx);
    JS_FreeRuntime(rt);
    return "";
  };

  if (!eval_bytecode(cx, panel_prelude_bytecode()))
    return fail(js_exception_string(cx, guard.timed_out));

  if (!eval_bytecode(cx, scriptBc))
    return fail(js_exception_string(cx, guard.timed_out));

  JSValue global = JS_GetGlobalObject(cx);
  JSValue fn = JS_GetPropertyStr(cx, global, fn_name);
  if (!JS_IsFunction(cx, fn) && fallback_fn != nullptr) {
    JS_FreeValue(cx, fn);
    fn = JS_GetPropertyStr(cx, global, fallback_fn);
  }
  if (!JS_IsFunction(cx, fn)) {
    JS_FreeValue(cx, fn);
    JS_FreeValue(cx, global);
    if (action_json != nullptr) {
      JS_FreeContext(cx);
      JS_FreeRuntime(rt);
      return "{}";
    }
    return fail(std::string("Missing function `") + fn_name + "(ctx)`");
  }

  const std::string ctx_str = ctx_json.empty() ? "{}" : ctx_json;
  JSValue ctx_val =
      JS_ParseJSON(cx, ctx_str.c_str(), ctx_str.size(), "<ctx.json>");
  if (JS_IsException(ctx_val)) {
    JS_FreeValue(cx, ctx_val);
    JS_FreeValue(cx, fn);
    JS_FreeValue(cx, global);
    return fail(js_exception_string(cx, guard.timed_out));
  }

  JS_SetPropertyStr(cx, global, "__vismCtx", JS_DupValue(cx, ctx_val));

  JSValue result = JS_UNDEFINED;
  if (action_json != nullptr) {
    const std::string act_str = action_json->empty() ? "{}" : *action_json;
    JSValue act_val =
        JS_ParseJSON(cx, act_str.c_str(), act_str.size(), "<action.json>");
    if (JS_IsException(act_val)) {
      JS_FreeValue(cx, act_val);
      JS_FreeValue(cx, ctx_val);
      JS_FreeValue(cx, fn);
      JS_FreeValue(cx, global);
      return fail(js_exception_string(cx, guard.timed_out));
    }
    JSValue argv[2] = {act_val, ctx_val};
    result = JS_Call(cx, fn, global, 2, argv);
    JS_FreeValue(cx, act_val);
  } else {
    JSValue argv[1] = {ctx_val};
    result = JS_Call(cx, fn, global, 1, argv);
  }
  JS_FreeValue(cx, ctx_val);
  JS_FreeValue(cx, fn);
  JS_FreeValue(cx, global);

  if (JS_IsException(result)) {
    JS_FreeValue(cx, result);
    return fail(js_exception_string(cx, guard.timed_out));
  }

  std::string out = "{}";
  if (!JS_IsUndefined(result) && !JS_IsNull(result)) {
    JSValue json = JS_JSONStringify(cx, result, JS_UNDEFINED, JS_UNDEFINED);
    if (JS_IsException(json)) {
      JS_FreeValue(cx, json);
      JS_FreeValue(cx, result);
      return fail(js_exception_string(cx, guard.timed_out));
    }
    if (const char* s = JS_ToCString(cx, json)) {
      out = s;
      JS_FreeCString(cx, s);
    }
    JS_FreeValue(cx, json);
  }
  JS_FreeValue(cx, result);
  JS_FreeContext(cx);
  JS_FreeRuntime(rt);
  return out;
}

std::string sanitize_tab(std::string s) {
  for (char& c : s) {
    if (c == '\t' || c == '\r' || c == '\n') c = ' ';
  }
  const size_t a = s.find_first_not_of(' ');
  if (a == std::string::npos) return "";
  const size_t b = s.find_last_not_of(' ');
  return s.substr(a, b - a + 1);
}

void read_panel_meta(const std::filesystem::path& path, std::string& title,
                     std::string& about, std::string& acts, std::string& tone) {
  title = path.stem().string();
  about.clear();
  acts = "Panel";
  tone = "accent";
  const std::string src = read_text(path);
  std::istringstream in(src);
  std::string line;
  for (int i = 0; i < 24 && std::getline(in, line); ++i) {
    const size_t s = line.find_first_not_of(" \t");
    if (s == std::string::npos) continue;
    if (line.compare(s, 2, "//") != 0) break;
    std::string body = sanitize_tab(line.substr(s + 2));
    auto take = [&](const char* key, std::string& dst) {
      const size_t klen = std::strlen(key);
      if (body.compare(0, klen, key) == 0) {
        const std::string val = sanitize_tab(body.substr(klen));
        if (!val.empty()) dst = val;
      }
    };
    take("--title:", title);
    take("--about:", about);
    take("--acts:", acts);
    take("--tone:", tone);
  }
}

}  // namespace

std::string panel_list() {
  std::string out;
  for (const auto& path : doc_folder_files("panels", ".js")) {
    std::string title, about, acts, tone;
    read_panel_meta(path, title, about, acts, tone);
    if (!out.empty()) out += '\n';
    out += sanitize_tab(title) + '\t' + path.generic_string() + '\t' +
           sanitize_tab(about) + '\t' + sanitize_tab(acts) + '\t' +
           sanitize_tab(tone);
  }
  return out;
}

std::string panel_eval_render_source(const std::string& source,
                                     const std::string& filename,
                                     const std::string& ctx_json,
                                     std::string* error) {
  return eval_panel_call(source, filename, "render", nullptr, nullptr, ctx_json,
                         error);
}

std::string panel_eval_action_source(const std::string& source,
                                     const std::string& filename,
                                     const std::string& action_json,
                                     const std::string& ctx_json,
                                     std::string* error) {
  return eval_panel_call(source, filename, "onAction", nullptr, &action_json,
                         ctx_json, error);
}

std::string panel_eval_render(const std::string& file_path,
                              const std::string& ctx_json, std::string* error) {
  const std::string src = read_text(file_path);
  if (src.empty()) {
    if (error) *error = "Panel file is empty or unreadable: " + file_path;
    return "";
  }
  return panel_eval_render_source(src, file_path, ctx_json, error);
}

std::string panel_eval_action(const std::string& file_path,
                              const std::string& action_json,
                              const std::string& ctx_json, std::string* error) {
  const std::string src = read_text(file_path);
  if (src.empty()) {
    if (error) *error = "Panel file is empty or unreadable: " + file_path;
    return "";
  }
  return panel_eval_action_source(src, file_path, action_json, ctx_json, error);
}

std::string panel_card_ui_file(const std::string& effect_path) {
  if (effect_path.empty()) return "";
  std::error_code ec;
  const std::filesystem::path p(resolve_shelf_path(effect_path));
  // Vism pack manifest (`vism.json`) or `.vism` bundle folder: resolve its
  // declared `ui` file (or `ui.js` / `<stem>.ui.js` / `card.ui.js`).
  const bool isManifest =
      p.filename() == "vism.json" && std::filesystem::is_regular_file(p, ec);
  const bool isBundle =
      p.extension() == ".vism" && std::filesystem::is_directory(p, ec);
  if (isManifest || isBundle) {
    const std::filesystem::path dir = isManifest ? p.parent_path() : p;
    const std::filesystem::path manifest =
        isManifest ? p : (dir / "vism.json");
    if (std::filesystem::is_regular_file(manifest, ec)) {
      rapidjson::Document doc;
      if (!doc.Parse(read_text(manifest).c_str()).HasParseError() &&
          doc.IsObject() && doc.HasMember("ui") && doc["ui"].IsString()) {
        const std::filesystem::path uiPath = dir / doc["ui"].GetString();
        if (std::filesystem::is_regular_file(uiPath, ec))
          return uiPath.generic_string();
      }
    }
    const std::string stem = dir.extension() == ".vism"
                                 ? dir.stem().string()
                                 : dir.filename().string();
    for (const std::filesystem::path& cand :
         {dir / "ui.js", dir / (stem + ".ui.js"), dir / "card.ui.js"}) {
      if (std::filesystem::is_regular_file(cand, ec))
        return cand.generic_string();
    }
    return "";
  }
  const std::filesystem::path sidecar =
      p.parent_path() / (p.stem().string() + ".ui.js");
  if (std::filesystem::is_regular_file(sidecar, ec)) {
    return sidecar.generic_string();
  }
  if (p.parent_path().extension() == ".vism") {
    const std::filesystem::path bundleUi = p.parent_path() / "ui.js";
    if (std::filesystem::is_regular_file(bundleUi, ec)) {
      return bundleUi.generic_string();
    }
  }
  const std::string ext = p.extension().string();
  if ((ext == ".js" || ext == ".mjs") &&
      std::filesystem::is_regular_file(p, ec)) {
    const std::string src = read_text(p);
    if (src.find("function renderCard") != std::string::npos ||
        src.find("renderCard =") != std::string::npos ||
        src.find("renderCard=") != std::string::npos) {
      return p.generic_string();
    }
  }
  return "";
}

std::string panel_eval_card_render(const std::string& ui_file,
                                   const std::string& ctx_json,
                                   std::string* error) {
  const std::string src = read_text(ui_file);
  if (src.empty()) {
    if (error) *error = "Card UI file is empty or unreadable: " + ui_file;
    return "";
  }
  return eval_panel_call(src, ui_file, "renderCard", "render", nullptr,
                         ctx_json, error);
}

std::string panel_eval_card_action(const std::string& ui_file,
                                   const std::string& action_json,
                                   const std::string& ctx_json,
                                   std::string* error) {
  const std::string src = read_text(ui_file);
  if (src.empty()) {
    if (error) *error = "Card UI file is empty or unreadable: " + ui_file;
    return "";
  }
  return eval_panel_call(src, ui_file, "onCardAction", "onAction", &action_json,
                         ctx_json, error);
}

}  // namespace motolii
