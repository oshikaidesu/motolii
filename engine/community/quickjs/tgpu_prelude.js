// TypeGPU runtime facade (`d`, `tgpu`) loaded as a QuickJS ES module for
// `.tgpu.js` shaders. Authors import `tgpu, { d } from 'typegpu'`.
function mkType(wgsl) {
  return { __tgpuType: true, wgsl, toString() { return wgsl; } };
}
let _uid = 0;
function nextId(prefix) { return prefix + '_' + (++_uid); }

export const d = {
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
    return {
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

export const tgpu = {
  fn(argTypes, retType) {
    return (bodyOrStrings, ...rest) => {
      const deps = new Set();
      const rawBody = Array.isArray(bodyOrStrings)
        ? renderTemplate(bodyOrStrings, rest, deps)
        : String(bodyOrStrings);
      return {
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

globalThis.d = d;
globalThis.tgpu = tgpu;
export default tgpu;
