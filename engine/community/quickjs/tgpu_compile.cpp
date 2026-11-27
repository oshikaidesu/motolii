// Compiles TypeGPU (.tgpu.js) shader modules into WGSL via QuickJS-ng.
#include "community/quickjs/tgpu_compile.h"

#include <quickjs.h>

#include <cstring>
#include <regex>
#include <sstream>
#include <string>

#include "base/file_read.h"

namespace motolii {

namespace {

const char* const kTgpuPrelude = R"JS(
(function (g) {
  function mkType(wgsl) {
    return { __tgpuType: true, wgsl, toString() { return wgsl; } };
  }
  let _uid = 0;
  function nextId(prefix) { return prefix + '_' + (++_uid); }

  const d = {
    f32: mkType('f32'),
    i32: mkType('i32'),
    u32: mkType('u32'),
    bool: mkType('bool'),
    vec2f: mkType('vec2f'),
    vec3f: mkType('vec3f'),
    vec4f: mkType('vec4f'),
    vec2i: mkType('vec2i'),
    vec3i: mkType('vec3i'),
    vec4i: mkType('vec4i'),
    vec2u: mkType('vec2u'),
    vec3u: mkType('vec3u'),
    vec4u: mkType('vec4u'),
    mat2x2f: mkType('mat2x2f'),
    mat3x3f: mkType('mat3x3f'),
    mat4x4f: mkType('mat4x4f'),
    arrayOf(elem, count) {
      const inner = elem && elem.wgsl ? elem.wgsl : String(elem);
      return mkType(count !== undefined ? `array<${inner}, ${count}>` : `array<${inner}>`);
    },
    struct(fields, explicitName) {
      const name = explicitName || nextId('TgpuStruct');
      const obj = {
        __tgpuStruct: true,
        __tgpuDecl: true,
        name,
        wgsl: name,
        fields,
        $name(n) { this.name = n; this.wgsl = n; return this; },
        emit(declName) {
          const nm = declName || this.name;
          const lines = Object.entries(this.fields).map(([k, v]) => {
            const ty = v && v.wgsl ? v.wgsl : String(v);
            return `  ${k}: ${ty},`;
          });
          return `struct ${nm} {\n${lines.join('\n')}\n}`;
        },
        toString() { return this.name; },
      };
      return obj;
    },
  };

  function renderTemplate(strings, values, collector) {
    let out = '';
    for (let i = 0; i < strings.length; i++) {
      out += strings[i];
      if (i < values.length) {
        const v = values[i];
        if (v && typeof v === 'object') {
          if (v.__tgpuDecl && collector) collector.add(v);
          out += v.name || v.wgsl || String(v);
        } else {
          out += String(v);
        }
      }
    }
    return out;
  }

  const tgpu = {
    fn(argTypes, retType) {
      return (bodyOrStrings, ...rest) => {
        const deps = new Set();
        const rawBody = Array.isArray(bodyOrStrings)
          ? renderTemplate(bodyOrStrings, rest, deps)
          : String(bodyOrStrings);
        const obj = {
          __tgpuFn: true,
          __tgpuDecl: true,
          name: nextId('tgpu_fn'),
          argTypes: argTypes || [],
          retType: retType || null,
          body: rawBody,
          deps,
          $name(n) { this.name = n; return this; },
          emit(declName) {
            const nm = declName || this.name;
            const trimmed = this.body.trim();
            if (trimmed.startsWith('(') || trimmed.startsWith('fn ')) {
              return trimmed.startsWith('fn ') ? trimmed : `fn ${nm}${trimmed}`;
            }
            const ret = this.retType ? ` -> ${this.retType.wgsl || this.retType}` : '';
            const args = this.argTypes.map((t, idx) => `a${idx}: ${t.wgsl || t}`).join(', ');
            return `fn ${nm}(${args})${ret} {\n${this.body}\n}`;
          },
          toString() { return this.name; },
        };
        return obj;
      };
    },
    computeFn(opts) {
      const wg = (opts && opts.workgroupSize) || [8, 8, 1];
      const entry = (opts && opts.name) || 'main';
      return (bodyOrStrings, ...rest) => {
        const deps = new Set();
        const rawBody = Array.isArray(bodyOrStrings)
          ? renderTemplate(bodyOrStrings, rest, deps)
          : String(bodyOrStrings);
        return {
          __tgpuCompute: true,
          __tgpuDecl: true,
          name: entry,
          workgroupSize: wg,
          body: rawBody,
          deps,
          $name(n) { this.name = n; return this; },
          emit(declName) {
            const nm = declName || this.name;
            const wgStr = Array.isArray(this.workgroupSize)
              ? this.workgroupSize.join(', ')
              : String(this.workgroupSize);
            const trimmed = this.body.trim();
            if (trimmed.startsWith('(')) {
              return `@compute @workgroup_size(${wgStr})\nfn ${nm}${trimmed}`;
            }
            return `@compute @workgroup_size(${wgStr})\nfn ${nm}(@builtin(global_invocation_id) gid: vec3u) {\n${this.body}\n}`;
          },
          toString() { return this.name; },
        };
      };
    },
    fragmentFn(opts) {
      const entry = (opts && opts.name) || 'main';
      return (bodyOrStrings, ...rest) => {
        const deps = new Set();
        const rawBody = Array.isArray(bodyOrStrings)
          ? renderTemplate(bodyOrStrings, rest, deps)
          : String(bodyOrStrings);
        return {
          __tgpuFragment: true,
          __tgpuDecl: true,
          name: entry,
          body: rawBody,
          deps,
          $name(n) { this.name = n; return this; },
          emit(declName) {
            const nm = declName || this.name;
            const trimmed = this.body.trim();
            if (trimmed.startsWith('(')) {
              return `@fragment\nfn ${nm}${trimmed}`;
            }
            return `@fragment\nfn ${nm}(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {\n${this.body}\n}`;
          },
          toString() { return this.name; },
        };
      };
    },
    wgsl(strings, ...values) {
      const deps = new Set();
      const body = renderTemplate(strings, values, deps);
      const decls = [];
      const seen = new Set();
      function visit(item) {
        if (!item || seen.has(item)) return;
        seen.add(item);
        if (item.deps) item.deps.forEach(visit);
        if (typeof item.emit === 'function') decls.push(item.emit());
      }
      deps.forEach(visit);
      return (decls.length ? decls.join('\n\n') + '\n\n' : '') + body;
    },
    resolve(spec) {
      if (typeof spec === 'string') return spec;
      const externals = (spec && spec.externals) || {};
      const decls = [];
      const seen = new Set();
      function visit(item, keyName) {
        if (!item || seen.has(item)) return;
        seen.add(item);
        if (item.deps) item.deps.forEach((d0) => visit(d0));
        if (typeof item.emit === 'function') {
          if (keyName && !item.__explicitName) {
            if (item.__tgpuStruct || item.__tgpuFn) {
              item.name = keyName;
              if (item.__tgpuStruct) item.wgsl = keyName;
            }
          }
          decls.push(item.emit(item.__tgpuCompute || item.__tgpuFragment ? item.name : keyName));
        } else if (typeof item === 'string') {
          decls.push(item);
        }
      }
      for (const [k, v] of Object.entries(externals)) visit(v, k);
      const tmpl = (spec && spec.template) || '';
      return (decls.length ? decls.join('\n\n') + '\n\n' : '') + tmpl;
    },
  };

  g.d = d;
  g.tgpu = tgpu;
})(globalThis);
)JS";

std::string js_exception_text(JSContext* cx) {
  JSValue exc = JS_GetException(cx);
  const char* s = JS_ToCString(cx, exc);
  std::string out = s ? s : "TypeGPU evaluation failed";
  if (s) JS_FreeCString(cx, s);
  JS_FreeValue(cx, exc);
  return out;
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

  // Strip ESM `import ... from 'typegpu...'` (provided by prelude) and rewrite
  // `export default` into a global assignment so standard QuickJS script eval
  // handles both ESM-style and script-style `.tgpu.js` files.
  std::string script = std::regex_replace(
      raw,
      std::regex(R"(^\s*import\s+[^\n;]*from\s+['"][^'"]*typegpu[^'"]*['"]\s*;?)",
                 std::regex::multiline),
      "");
  script = std::regex_replace(
      script, std::regex(R"(\bexport\s+default\b)"), "globalThis.__tgpu_out =");

  JSRuntime* rt = JS_NewRuntime();
  if (!rt) {
    why = "failed to create QuickJS runtime for TypeGPU";
    return "";
  }
  JS_SetMemoryLimit(rt, 64ull << 20);
  JSContext* cx = JS_NewContext(rt);
  if (!cx) {
    JS_FreeRuntime(rt);
    why = "failed to create QuickJS context for TypeGPU";
    return "";
  }

  JSValue pre = JS_Eval(cx, kTgpuPrelude, std::strlen(kTgpuPrelude),
                        "tgpu_prelude.js", JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(pre)) {
    why = js_exception_text(cx);
    JS_FreeValue(cx, pre);
    JS_FreeContext(cx);
    JS_FreeRuntime(rt);
    return "";
  }
  JS_FreeValue(cx, pre);

  JSValue res =
      JS_Eval(cx, script.c_str(), script.size(), file.c_str(), JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(res)) {
    why = js_exception_text(cx);
    JS_FreeValue(cx, res);
    JS_FreeContext(cx);
    JS_FreeRuntime(rt);
    return "";
  }

  JSValue outVal = JS_UNDEFINED;
  JSValue g = JS_GetGlobalObject(cx);
  for (const char* prop : {"__tgpu_out", "wgsl", "shader"}) {
    JSValue cand = JS_GetPropertyStr(cx, g, prop);
    if (!JS_IsUndefined(cand) && !JS_IsNull(cand)) {
      outVal = cand;
      break;
    }
    JS_FreeValue(cx, cand);
  }
  if (JS_IsUndefined(outVal)) outVal = JS_DupValue(cx, res);
  if (JS_IsFunction(cx, outVal)) {
    JSValue called = JS_Call(cx, outVal, JS_UNDEFINED, 0, nullptr);
    JS_FreeValue(cx, outVal);
    if (JS_IsException(called)) {
      why = js_exception_text(cx);
      JS_FreeValue(cx, called);
      JS_FreeValue(cx, g);
      JS_FreeValue(cx, res);
      JS_FreeContext(cx);
      JS_FreeRuntime(rt);
      return "";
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
    if (why.empty()) why = "TypeGPU module returned empty WGSL";
    return "";
  }
  return header + body;
}

}  // namespace motolii
