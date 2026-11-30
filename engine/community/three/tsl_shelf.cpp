#include "community/three/tsl_shelf.h"

#include <quickjs.h>

#include <cctype>
#include <filesystem>
#include <fstream>
#include <map>
#include <sstream>
#include <string_view>

#include "base/file_read.h"

namespace motolii {

namespace {

// What one conversion's module loader knows.
struct TslRun {
  std::filesystem::path three;
  std::string code;
  // What the code imports from a module that is not here (a page's controls,
  // its panel of sliders), by module: the names it asks for.
  std::map<std::string, std::string> absent;
  // The first promise the code left rejected: what went wrong inside an async
  // function of the page, which nothing else reports.
  std::string rejected;
};

const char* const kPasted = "<pasted tsl>";
const char* const kAbsent = "<absent ";

std::string tsl_text(const std::filesystem::path& file) {
  return read_text(file);
}

// QuickJS module-name normalizer: three.js's own names as its import map has
// them (three, three/webgpu, three/tsl), a relative name against the importing
// file with .js where it gives no extension, and any other module as one that
// is not here.
char* tsl_name(JSContext* cx, const char* base, const char* name, void* held) {
  const TslRun& run = *(const TslRun*)held;
  const std::string n = name;
  std::string to;
  if (n == kPasted)
    to = n;
  else if (n == "three" || n == "three/webgpu")
    to = (run.three / "three.webgpu.js").generic_string();
  else if (n == "three/tsl")
    to = (run.three / "three.tsl.js").generic_string();
  else if (n[0] == '.' || n[0] == '/') {
    std::filesystem::path p =
        n[0] == '/' ? std::filesystem::path(n)
                    : std::filesystem::path(base).parent_path() / n;
    if (p.extension().empty()) p += ".js";
    to = p.lexically_normal().generic_string();
  } else
    to = kAbsent + n + ">";
  return js_strdup(cx, to.c_str());
}

// QuickJS module loader. The pasted code is the text in hand. A module that is
// not here is made of what the code asks of it: every name something that can
// be called, made and read without end, so the page's own setting-up of things
// that draw nothing goes through.
JSModuleDef* tsl_load(JSContext* cx, const char* name, void* held) {
  const TslRun& run = *(const TslRun*)held;
  const std::string n = name;
  std::string src;
  if (n == kPasted)
    src = run.code;
  else if (n.rfind(kAbsent, 0) == 0) {
    src =
        "const any=new Proxy(function(){},{get:(t,k)=>k===Symbol.toPrimitive?"
        "()=>0:any,apply:()=>any,construct:()=>any,set:()=>true});"
        "export default any;";
    const auto names = run.absent.find(n);
    if (names != run.absent.end()) src += names->second;
  } else
    src = tsl_text(n);
  JSValue built = JS_Eval(cx, src.c_str(), src.size(), name,
                          JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(built)) return nullptr;
  auto* m = (JSModuleDef*)JS_VALUE_GET_PTR(built);
  JS_FreeValue(cx, built);
  return m;
}

void tsl_rejected(JSContext* cx, JSValueConst, JSValueConst reason,
                  bool handled, void* held) {
  TslRun& run = *(TslRun*)held;
  if (handled || !run.rejected.empty()) return;
  const char* s = JS_ToCString(cx, reason);
  run.rejected = s ? s : "?";
  if (s) JS_FreeCString(cx, s);
}

std::string tsl_global(JSContext* cx, JSValue g, const char* name) {
  JSValue v = JS_GetPropertyStr(cx, g, name);
  const char* s = JS_IsString(v) ? JS_ToCString(cx, v) : nullptr;
  const std::string out = s ? s : "";
  if (s) JS_FreeCString(cx, s);
  JS_FreeValue(cx, v);
  return out;
}

}  // namespace

bool tsl_shelf(const std::string& three, const std::string& writers,
               const std::string& code, const std::string& name,
               std::string& effect, std::string& points, std::string& why) {
  TslRun run{three, code, {}};
  // Scan `import [default,] { b, c as d } from 'module'` without regex.
  auto isJsIdent = [](char c) {
    return std::isalnum((unsigned char)c) || c == '_' || c == '$';
  };
  for (size_t i = 0; i < code.size();) {
    if (code.compare(i, 6, "import") == 0 &&
        (i == 0 || !isJsIdent(code[i - 1])) &&
        (i + 6 < code.size() && std::isspace((unsigned char)code[i + 6]))) {
      size_t p = i + 6;
      auto ws = [&] {
        while (p < code.size() && std::isspace((unsigned char)code[p])) ++p;
      };
      ws();
      // Optional default import `foo,`
      if (p < code.size() && isJsIdent(code[p])) {
        size_t q = p;
        while (q < code.size() && isJsIdent(code[q])) ++q;
        while (q < code.size() && std::isspace((unsigned char)code[q])) ++q;
        if (q < code.size() && code[q] == ',') {
          p = q + 1;
          ws();
        }
      }
      if (p < code.size() && code[p] == '{') {
        const size_t close = code.find('}', p + 1);
        if (close != std::string::npos) {
          const std::string_view list(code.data() + p + 1, close - p - 1);
          p = close + 1;
          ws();
          if (code.compare(p, 4, "from") == 0 && p + 4 < code.size() &&
              !isJsIdent(code[p + 4])) {
            p += 4;
            ws();
            if (p < code.size() && (code[p] == '\'' || code[p] == '"')) {
              const char q = code[p++];
              const size_t qEnd = code.find(q, p);
              if (qEnd != std::string::npos) {
                const std::string mod = code.substr(p, qEnd - p);
                std::string& names = run.absent[kAbsent + mod + ">"];
                size_t j = 0;
                while (j < list.size()) {
                  while (j < list.size() && !isJsIdent(list[j])) ++j;
                  const size_t nStart = j;
                  while (j < list.size() && isJsIdent(list[j])) ++j;
                  if (j > nStart) {
                    const std::string sym(list.substr(nStart, j - nStart));
                    // Skip optional `as alias` so alias isn't recorded as export.
                    size_t k = j;
                    while (k < list.size() &&
                           std::isspace((unsigned char)list[k]))
                      ++k;
                    if (list.substr(k, 2) == "as" && k + 2 < list.size() &&
                        std::isspace((unsigned char)list[k + 2])) {
                      k += 2;
                      while (k < list.size() &&
                             std::isspace((unsigned char)list[k]))
                        ++k;
                      while (k < list.size() && isJsIdent(list[k])) ++k;
                      j = k;
                    }
                    if (names.find(" " + sym + "=") == std::string::npos)
                      names += "export const " + sym + "=any;";
                  }
                }
                i = qEnd + 1;
                continue;
              }
            }
          }
        }
      }
    }
    ++i;
  }
  JSRuntime* rt = JS_NewRuntime();
  JSContext* cx = JS_NewContext(rt);
  JS_SetModuleLoaderFunc(rt, tsl_name, tsl_load, &run);
  JS_SetHostPromiseRejectionTracker(rt, tsl_rejected, &run);
  const std::string by =
      ": pasted three.js Shading Language, by three.js's own builder "
      "(engine/community/three/tsl_shelf.h)";
  // The page is stood in before the code's module is run: its imports of
  // three.js are the same modules from_page.js patched.
  const std::string driver =
      "import { stand, drawnMesh, made } from '" +
      (std::filesystem::path(writers) / "from_page.js").generic_string() +
      "';\ntry {\n  stand();\n  await import('" + kPasted +
      "');\n  const mesh = drawnMesh();\n"
      "  if (!mesh) globalThis.__why = 'the code draws no mesh with a node "
      "material';\n  else {\n    const t = made(mesh, ['// ' + __name + __by, "
      "'// --label:Generate'], ['// ' + __name + ' Points' + __by, "
      "'// --label:3d']);\n    globalThis.__effect = t.effect || '';\n"
      "    globalThis.__points = t.points || '';\n  }\n"
      "} catch (e) { globalThis.__why = String(e) + ' ' + (e.stack || ''); }\n";
  JSValue g = JS_GetGlobalObject(cx);
  JS_SetPropertyStr(cx, g, "__name", JS_NewString(cx, name.c_str()));
  JS_SetPropertyStr(cx, g, "__by", JS_NewString(cx, by.c_str()));
  JSValue ran = JS_Eval(cx, driver.c_str(), driver.size(), "<tsl to shelf>",
                        JS_EVAL_TYPE_MODULE);
  for (JSContext* job; JS_ExecutePendingJob(rt, &job) > 0;) {
  }
  why.clear();
  if (JS_IsException(ran)) {
    JSValue e = JS_GetException(cx);
    const char* s = JS_ToCString(cx, e);
    why = std::string("the code's module: ") + (s ? s : "?");
    JS_FreeCString(cx, s), JS_FreeValue(cx, e);
  } else
    why = tsl_global(cx, g, "__why");
  if (!why.empty() && !run.rejected.empty()) why += ": " + run.rejected;
  effect = tsl_global(cx, g, "__effect"),
  points = tsl_global(cx, g, "__points");
  if (why.empty() && effect.empty() && points.empty())
    why = "the mesh's material has no colorNode and no positionNode";
  JS_FreeValue(cx, ran), JS_FreeValue(cx, g);
  JS_FreeContext(cx), JS_FreeRuntime(rt);
  return why.empty();
}

}  // namespace motolii
