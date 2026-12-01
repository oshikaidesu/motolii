// Persistent Motolii external worker runner for Deno WebGPU (.ts / .webgpu.js / .tsl.js).
// Exposes real W3C WebGPU (navigator.gpu), deterministic virtual clock, SHM
// RGBA(+Depth) transfer, and automatic lil-gui / Tweakpane parameter hooking
// into Motolii ValuesCard + keyframes with zero translation layers.

interface ParamDef {
  kind: "track" | "check" | "color" | "select" | "text";
  name: string;
  label: string;
  min?: number;
  max?: number;
  default?: number | string | boolean;
  step?: number;
  choices?: string[];
}

interface BoundControl {
  def: ParamDef;
  target: Record<string, unknown>;
  prop: string;
  onChange: Array<(v: unknown) => void>;
}

const enc = new TextEncoder();
const dec = new TextDecoder();

function send(obj: unknown): void {
  Deno.stdout.writeSync(enc.encode(JSON.stringify(obj) + "\n"));
}

// Intercepts lil-gui / dat.GUI / Tweakpane calls so web demos automatically
// expose their controls as Motolii Inspector cards & keyframes.
export class MotoliiGui {
  controls: BoundControl[] = [];

  add(
    target: Record<string, unknown>,
    prop: string,
    minOrOptions?: number | string[] | Record<string, unknown>,
    max?: number,
    step?: number,
  ) {
    const cur = target[prop];
    let def: ParamDef;
    if (Array.isArray(minOrOptions)) {
      const idx = Math.max(0, minOrOptions.indexOf(String(cur ?? "")));
      def = {
        kind: "select",
        name: prop,
        label: prop,
        choices: minOrOptions.map(String),
        default: idx,
      };
    } else if (typeof cur === "boolean") {
      def = { kind: "check", name: prop, label: prop, default: cur ? 1 : 0 };
    } else {
      const num = Number(cur ?? 0);
      const lo = typeof minOrOptions === "number" ? minOrOptions : 0;
      const hi = typeof max === "number" ? max : Math.max(1, num * 2);
      def = {
        kind: "track",
        name: prop,
        label: prop,
        min: lo,
        max: hi,
        default: num,
        step: typeof step === "number" ? step : 0,
      };
    }
    const bound: BoundControl = { def, target, prop, onChange: [] };
    this.controls.push(bound);
    const handle = {
      name(label: string) {
        bound.def.label = label;
        return handle;
      },
      min(v: number) {
        bound.def.min = v;
        return handle;
      },
      max(v: number) {
        bound.def.max = v;
        return handle;
      },
      step(v: number) {
        bound.def.step = v;
        return handle;
      },
      listen() {
        return handle;
      },
      onChange(fn: (v: unknown) => void) {
        bound.onChange.push(fn);
        return handle;
      },
      onFinishChange(fn: (v: unknown) => void) {
        bound.onChange.push(fn);
        return handle;
      },
    };
    return handle;
  }

  addColor(target: Record<string, unknown>, prop: string) {
    const raw = String(target[prop] ?? "#ffffff").replace(/^#/, "");
    const bound: BoundControl = {
      def: {
        kind: "color",
        name: prop,
        label: prop,
        default: raw.length === 6 ? raw : "ffffff",
      },
      target,
      prop,
      onChange: [],
    };
    this.controls.push(bound);
    const handle = {
      name(label: string) {
        bound.def.label = label;
        return handle;
      },
      onChange(fn: (v: unknown) => void) {
        bound.onChange.push(fn);
        return handle;
      },
    };
    return handle;
  }

  // Tweakpane-compatible alias: pane.addBinding(params, 'speed', { min, max, step, label, options })
  addBinding(
    target: Record<string, unknown>,
    prop: string,
    opts?: {
      min?: number;
      max?: number;
      step?: number;
      label?: string;
      options?: Record<string, unknown>;
    },
  ) {
    const choices = opts?.options ? Object.keys(opts.options) : undefined;
    const h = choices
      ? this.add(target, prop, choices)
      : this.add(target, prop, opts?.min, opts?.max, opts?.step);
    if (opts?.label) h.name(opts.label);
    return {
      on(_ev: string, fn: (e: { value: unknown }) => void) {
        h.onChange((v) => fn({ value: v }));
      },
    };
  }

  addFolder(_title: string): MotoliiGui {
    return this;
  }

  applyParams(params: Record<string, number>): void {
    for (const c of this.controls) {
      if (c.def.kind === "color") {
        const r = Math.round(params[`${c.def.name}_r`] ?? 255);
        const g = Math.round(params[`${c.def.name}_g`] ?? 255);
        const b = Math.round(params[`${c.def.name}_b`] ?? 255);
        const hex = `#${[r, g, b]
          .map((x) => Math.max(0, Math.min(255, x)).toString(16).padStart(2, "0"))
          .join("")}`;
        if (c.target[c.prop] !== hex) {
          c.target[c.prop] = hex;
          for (const fn of c.onChange) fn(hex);
        }
        continue;
      }
      if (!(c.def.name in params)) continue;
      const raw = params[c.def.name];
      let next: unknown = raw;
      if (c.def.kind === "check") next = raw !== 0;
      else if (c.def.kind === "select" && c.def.choices) {
        const idx = Math.max(0, Math.min(c.def.choices.length - 1, Math.round(raw)));
        next = c.def.choices[idx];
      }
      if (c.target[c.prop] !== next) {
        c.target[c.prop] = next;
        for (const fn of c.onChange) fn(next);
      }
    }
  }
}

const HEADER_RE = /^\s*\/\/\s*--(track|check|color|select|text)@([A-Za-z0-9_]+)\s*:\s*(.+)$/;

function parseHeaders(path: string): { title: string; params: ParamDef[] } {
  let title = "";
  const params: ParamDef[] = [];
  let text = "";
  try {
    text = Deno.readTextFileSync(path);
  } catch {
    return { title, params };
  }
  const lines = text.split(/\r?\n/).slice(0, 80);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (i === 0 && line.startsWith("// ") && line.includes(":")) {
      title = line.slice(3, line.indexOf(":")).trim();
    }
    const m = HEADER_RE.exec(line);
    if (!m) continue;
    const kind = m[1] as ParamDef["kind"];
    const name = m[2];
    const parts = m[3].split(",").map((s) => s.trim());
    const label = parts[0] || name;
    if (kind === "track") {
      params.push({
        kind,
        name,
        label,
        min: parts[1] ? Number(parts[1]) : 0,
        max: parts[2] ? Number(parts[2]) : 1,
        default: parts[3] ? Number(parts[3]) : 0,
        step: parts[4] ? Number(parts[4]) : 0,
      });
    } else if (kind === "check") {
      const d = (parts[1] || "0").toLowerCase();
      params.push({
        kind,
        name,
        label,
        default: d === "1" || d === "true" || d === "yes" || d === "on" ? 1 : 0,
      });
    } else if (kind === "color") {
      const hex = (parts[1] || "ffffff").replace(/^#/, "");
      params.push({ kind, name, label, default: hex.length === 6 ? hex : "ffffff" });
    } else if (kind === "select") {
      params.push({ kind, name, label, choices: parts.slice(1), default: 0 });
    } else {
      params.push({ kind, name, label, default: parts[1] || "" });
    }
  }
  return { title, params };
}

function align256(n: number): number {
  return (n + 255) & ~255;
}

class ShmFile {
  path = "";
  file: Deno.FsFile | null = null;

  ensure(path: string): Deno.FsFile {
    if (this.path === path && this.file) return this.file;
    this.close();
    this.file = Deno.openSync(path, { read: true, write: true });
    this.path = path;
    return this.file;
  }

  readAt(path: string, offset: number, dst: Uint8Array): void {
    const f = this.ensure(path);
    f.seekSync(offset, Deno.SeekMode.Start);
    let done = 0;
    while (done < dst.byteLength) {
      const n = f.readSync(dst.subarray(done));
      if (n === null || n === 0) break;
      done += n;
    }
  }

  writeAt(path: string, offset: number, src: Uint8Array): void {
    const f = this.ensure(path);
    f.seekSync(offset, Deno.SeekMode.Start);
    let done = 0;
    while (done < src.byteLength) {
      const n = f.writeSync(src.subarray(done));
      if (n === 0) break;
      done += n;
    }
  }

  close(): void {
    if (this.file) {
      try {
        this.file.close();
      } catch {
        // ignore
      }
      this.file = null;
    }
    this.path = "";
  }
}

const FULLSCREEN_VERT = /* wgsl */ `
struct VSOut {
  @builtin(position) pos: vec4f,
  @location(0) uv: vec2f,
};
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VSOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let p = pts[vid];
  var o: VSOut;
  o.pos = vec4f(p, 0.0, 1.0);
  o.uv = vec2f(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
  return o;
}
`;

// Adapts a standard worker WGSL shader (`fs_main`) to Motolii's zero-copy
// `interop::screen` entry point so it runs directly on Motolii's Dawn GPU
// without CPU readback or intermediate textures.
function wrapWgslForDirect(
  wgsl: string,
  outputsDepth: boolean,
  needsInput: boolean,
): string {
  // Strip `@fragment` on fs_main and `@location(0)` on its uv parameter / return.
  let src = wgsl
    .replace(/@fragment\s+(?=fn\s+fs_main\b)/, "")
    .replace(
      /(fn\s+fs_main\s*\([^)]*)@location\(\s*0\s*\)\s*/,
      "$1",
    )
    .replace(/(fn\s+fs_main\s*\([^)]*\)\s*->\s*)@location\(\s*0\s*\)\s*/, "$1");

  if (!outputsDepth) {
    const outExpr = needsInput ? "_c" : "vec4f(_c.rgb * _c.a, _c.a)";
    return (
      src +
      `\n@fragment\nfn main(@builtin(position) _frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {\n` +
      `  let _c = fs_main(uv);\n` +
      `  return ${outExpr};\n` +
      `}\n`
    );
  }

  // With depth output: binding 2/3 become Motolii's sceneDepth; move uniform to binding 4
  // and append a 16-byte aligned `_motoliiMeta: vec4f` (x=cameraNear, y=zMergeOn).
  const uMatch = src.match(
    /@group\(\s*0\s*\)\s*@binding\(\s*2\s*\)\s*var<uniform>\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([A-Za-z_][A-Za-z0-9_]*)\s*;/,
  );
  const uVar = uMatch ? uMatch[1] : "u";
  const uType = uMatch ? uMatch[2] : "Uniforms";
  src = src.replace(
    /(@group\(\s*0\s*\)\s*)@binding\(\s*2\s*\)(\s*var<uniform>)/,
    "$1@binding(4)$2",
  );
  const structRe = new RegExp(`(struct\\s+${uType}\\s*\\{[\\s\\S]*?)(\\};)`);
  src = src.replace(structRe, "$1  _motoliiMeta: vec4f,\n$2");
  // Strip @location attributes from struct FSOut members so it is a plain return struct.
  src = src.replace(/@location\(\s*[0-9]+\s*\)\s*(?=[A-Za-z_][A-Za-z0-9_]*\s*:)/g, "");

  return (
    src +
    `\n@group(0) @binding(2) var _motoliiSceneDepth: texture_depth_2d;\n` +
    `@group(0) @binding(3) var _motoliiSceneDepthSamp: sampler_comparison;\n` +
    `@fragment\nfn main(@builtin(position) _frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {\n` +
    `  let _res = fs_main(uv);\n` +
    `  let _col = vec4f(_res.color.rgb * _res.color.a, _res.color.a);\n` +
    `  if (_col.a <= 1e-4) { return vec4f(0.0); }\n` +
    `  if (${uVar}._motoliiMeta.y > 0.5) {\n` +
    `    let _wz = _res.depth;\n` +
    `    if (_wz <= 0.0) { return vec4f(0.0); }\n` +
    `    let _dims = vec2f(textureDimensions(_motoliiSceneDepth));\n` +
    `    let _xy = clamp(vec2i(uv * _dims), vec2i(0), vec2i(_dims) - vec2i(1));\n` +
    `    let _raw = textureLoad(_motoliiSceneDepth, _xy, 0);\n` +
    `    if (_raw > 1e-6) {\n` +
    `      let _sceneZ = ${uVar}._motoliiMeta.x / _raw;\n` +
    `      if (_wz >= _sceneZ) { return vec4f(0.0); }\n` +
    `    }\n` +
    `  }\n` +
    `  return _col;\n` +
    `}\n`
  );
}

interface CompiledTsl {
  wgsl: string;
  fields: Array<"f32" | "vec2" | "vec3" | "vec4">;
}

// Compiles a real Three.js TSL node graph via official `three/webgpu` WebGPURenderer
// and adapts its emitted WGSL directly to Motolii's zero-copy Dawn shader path.
class TslDirectCompiler {
  device: GPUDevice;
  cache = new Map<string, CompiledTsl>();
  // deno-lint-ignore no-explicit-any
  threeMod: any = null;
  // deno-lint-ignore no-explicit-any
  tslMod: any = null;

  constructor(device: GPUDevice) {
    this.device = device;
  }

  async compile(
    key: string,
    // deno-lint-ignore no-explicit-any
    build: (THREE: any, TSL: any) => { colorNode: any; opacityNode?: any },
  ): Promise<CompiledTsl> {
    const hit = this.cache.get(key);
    if (hit) return hit;

    const g = globalThis as Record<string, unknown>;
    if (!g.requestAnimationFrame) g.requestAnimationFrame = () => 0;
    if (!g.cancelAnimationFrame) g.cancelAnimationFrame = () => {};

    if (!this.threeMod) {
      this.threeMod = await import("three/webgpu");
      this.tslMod = await import("three/tsl");
    }
    const THREE = this.threeMod;
    const TSL = this.tslMod;

    let capturedFrag = "";
    const origCreate = this.device.createShaderModule.bind(this.device);
    // Temporarily intercept the WGSL emitted by Three.js's official WGSLNodeBuilder.
    (this.device as unknown as { createShaderModule: typeof origCreate }).createShaderModule = (
      desc: GPUShaderModuleDescriptor,
    ) => {
      if (typeof desc.code === "string" && desc.code.includes("@fragment")) {
        capturedFrag = desc.code;
      }
      return origCreate(desc);
    };

    try {
      const built = build(THREE, TSL);
      const mat = new THREE.MeshBasicNodeMaterial();
      mat.colorNode = built.colorNode;
      if (built.opacityNode) {
        mat.opacityNode = built.opacityNode;
        mat.transparent = true;
      }
      const dev = this.device;
      const fakeCanvas = {
        width: 64,
        height: 64,
        style: {},
        getContext: () => ({
          configure() {},
          getCurrentTexture() {
            return dev.createTexture({
              size: [64, 64, 1],
              format: "bgra8unorm",
              usage: GPUTextureUsage.RENDER_ATTACHMENT,
            });
          },
        }),
        addEventListener() {},
        removeEventListener() {},
      };
      const renderer = new THREE.WebGPURenderer({ canvas: fakeCanvas, device: dev });
      await renderer.init();
      const scene = new THREE.Scene();
      const cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
      scene.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat));
      await renderer.compileAsync(scene, cam);
    } finally {
      (this.device as unknown as { createShaderModule: typeof origCreate }).createShaderModule =
        origCreate;
    }

    if (!capturedFrag) {
      throw new Error(`Three.js WebGPURenderer produced no fragment WGSL for '${key}'`);
    }

    // Parse Three.js's generated `struct objectStruct { ... };` field types for std140 packing.
    const fields: Array<"f32" | "vec2" | "vec3" | "vec4"> = [];
    const sm = capturedFrag.match(/struct\s+objectStruct\s*\{([\s\S]*?)\};/);
    if (sm) {
      for (const line of sm[1].split("\n")) {
        const fm = line.match(/:\s*(vec[234]<f32>|f32)/);
        if (!fm) continue;
        if (fm[1] === "f32") fields.push("f32");
        else if (fm[1] === "vec2<f32>") fields.push("vec2");
        else if (fm[1] === "vec3<f32>") fields.push("vec3");
        else fields.push("vec4");
      }
    }

    // Rebind Three.js's `@binding(0) @group(1) var<uniform> object` to Motolii's `@group(0) @binding(2)`.
    let wgsl = capturedFrag.replace(
      /@binding\(\s*0\s*\)\s*@group\(\s*1\s*\)\s*(var<uniform>\s+object\s*:\s*objectStruct\s*;)/,
      "@group(0) @binding(2) $1",
    );
    // Rename Three.js `@fragment fn main(@location(N) v : vec2<f32>)` -> helper `fn _tsl_main(v : vec2<f32>)`.
    wgsl = wgsl.replace(
      /@fragment\s+fn\s+main\s*\(\s*@location\(\s*[0-9]+\s*\)\s*([A-Za-z_][A-Za-z0-9_]*)\s*:\s*vec2<f32>\s*\)\s*->\s*OutputStruct/,
      "fn _tsl_main($1 : vec2<f32>) -> OutputStruct",
    );
    wgsl +=
      `\n@group(0) @binding(0) var _motoliiInTex: texture_2d<f32>;\n` +
      `@group(0) @binding(1) var _motoliiInSamp: sampler;\n` +
      `@fragment\nfn main(@builtin(position) _frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {\n` +
      `  let _o = _tsl_main(vec2f(uv.x, 1.0 - uv.y)).color;\n` +
      `  return vec4f(_o.rgb * _o.a, _o.a);\n` +
      `}\n`;

    const entry: CompiledTsl = { wgsl, fields };
    this.cache.set(key, entry);
    return entry;
  }

  packUniforms(
    fields: Array<"f32" | "vec2" | "vec3" | "vec4">,
    values: Array<number | number[]>,
  ): number[] {
    const out: number[] = [];
    for (let i = 0; i < fields.length; i++) {
      const f = fields[i];
      // Trailing implicit Three.js material opacity uniform defaults to 1.0.
      const v = i < values.length ? values[i] : 1.0;
      if (f === "f32") {
        out.push(typeof v === "number" ? v : Number(v[0] ?? 0));
      } else if (f === "vec2") {
        while (out.length % 2 !== 0) out.push(0);
        const a = Array.isArray(v) ? v : [v, 0];
        out.push(Number(a[0] ?? 0), Number(a[1] ?? 0));
      } else if (f === "vec3") {
        while (out.length % 4 !== 0) out.push(0);
        const a = Array.isArray(v) ? v : [v, v, v];
        // WGSL vec3<f32> has align 16, size 12; a following f32 packs into the 4th lane.
        out.push(Number(a[0] ?? 0), Number(a[1] ?? 0), Number(a[2] ?? 0));
      } else {
        while (out.length % 4 !== 0) out.push(0);
        const a = Array.isArray(v) ? v : [v, v, v, 1];
        out.push(Number(a[0] ?? 0), Number(a[1] ?? 0), Number(a[2] ?? 0), Number(a[3] ?? 1));
      }
    }
    while (out.length % 4 !== 0) out.push(0);
    return out;
  }
}

class GpuTargetPool {
  device: GPUDevice;
  w = 0;
  h = 0;
  hasDepth = false;
  colorTex: GPUTexture | null = null;
  depthTex: GPUTexture | null = null;
  inputTex: GPUTexture | null = null;
  colorReadBuf: GPUBuffer | null = null;
  depthReadBuf: GPUBuffer | null = null;
  sampler: GPUSampler;
  bindGroupLayout: GPUBindGroupLayout;
  pipelineLayout: GPUPipelineLayout;
  pipelines = new Map<string, { pipeline: GPURenderPipeline; uniformBuf: GPUBuffer }>();
  rowBuf = new Uint8Array(0);
  inBuf = new Uint8Array(0);

  constructor(device: GPUDevice) {
    this.device = device;
    this.sampler = device.createSampler({
      magFilter: "linear",
      minFilter: "linear",
      addressModeU: "clamp-to-edge",
      addressModeV: "clamp-to-edge",
    });
    // Explicit layout so generator shaders that ignore inputTex still match binding 0/1/2.
    this.bindGroupLayout = device.createBindGroupLayout({
      entries: [
        { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: "float" } },
        { binding: 1, visibility: GPUShaderStage.FRAGMENT, sampler: { type: "filtering" } },
        { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: "uniform" } },
      ],
    });
    this.pipelineLayout = device.createPipelineLayout({
      bindGroupLayouts: [this.bindGroupLayout],
    });
  }

  ensure(w: number, h: number, wantDepth: boolean): void {
    if (this.w === w && this.h === h && (!wantDepth || this.hasDepth)) return;
    this.colorTex?.destroy();
    this.depthTex?.destroy();
    this.inputTex?.destroy();
    this.colorReadBuf?.destroy();
    this.depthReadBuf?.destroy();

    this.colorTex = this.device.createTexture({
      size: [w, h, 1],
      format: "rgba8unorm",
      usage:
        GPUTextureUsage.RENDER_ATTACHMENT |
        GPUTextureUsage.COPY_SRC |
        GPUTextureUsage.TEXTURE_BINDING |
        GPUTextureUsage.STORAGE_BINDING,
    });
    this.inputTex = this.device.createTexture({
      size: [w, h, 1],
      format: "rgba8unorm",
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    const bpr = align256(w * 4);
    this.colorReadBuf = this.device.createBuffer({
      size: bpr * h,
      usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    });
    if (wantDepth) {
      this.depthTex = this.device.createTexture({
        size: [w, h, 1],
        format: "r32float",
        usage:
          GPUTextureUsage.RENDER_ATTACHMENT |
          GPUTextureUsage.COPY_SRC |
          GPUTextureUsage.TEXTURE_BINDING,
      });
      this.depthReadBuf = this.device.createBuffer({
        size: bpr * h,
        usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
      });
    } else {
      this.depthTex = null;
      this.depthReadBuf = null;
    }
    this.rowBuf = new Uint8Array(w * h * 4);
    this.inBuf = new Uint8Array(w * h * 4);
    this.w = w;
    this.h = h;
    this.hasDepth = wantDepth;
  }

  uploadInput(rgba: Uint8Array, w: number, h: number): void {
    this.device.queue.writeTexture(
      { texture: this.inputTex! },
      rgba,
      { bytesPerRow: w * 4, rowsPerImage: h },
      [w, h, 1],
    );
  }

  renderShader(opts: {
    key: string;
    wgsl: string;
    uniforms: Float32Array;
    outputsDepth?: boolean;
  }): void {
    const outDepth = !!opts.outputsDepth && this.depthTex !== null;
    const cacheKey = `${opts.key}|d=${outDepth ? 1 : 0}`;
    let entry = this.pipelines.get(cacheKey);
    if (!entry) {
      const module = this.device.createShaderModule({
        code: FULLSCREEN_VERT + "\n" + opts.wgsl,
      });
      const targets: GPUColorTargetState[] = [{ format: "rgba8unorm" }];
      if (outDepth) targets.push({ format: "r32float" });
      const pipeline = this.device.createRenderPipeline({
        layout: this.pipelineLayout,
        vertex: { module, entryPoint: "vs_main" },
        fragment: { module, entryPoint: "fs_main", targets },
        primitive: { topology: "triangle-list" },
      });
      const uSize = Math.max(256, align256(opts.uniforms.byteLength));
      const uniformBuf = this.device.createBuffer({
        size: uSize,
        usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
      });
      entry = { pipeline, uniformBuf };
      this.pipelines.set(cacheKey, entry);
    }
    this.device.queue.writeBuffer(entry.uniformBuf, 0, opts.uniforms);
    const bindGroup = this.device.createBindGroup({
      layout: this.bindGroupLayout,
      entries: [
        { binding: 0, resource: this.inputTex!.createView() },
        { binding: 1, resource: this.sampler },
        { binding: 2, resource: { buffer: entry.uniformBuf } },
      ],
    });
    const colorAttachments: GPURenderPassColorAttachment[] = [
      {
        view: this.colorTex!.createView(),
        loadOp: "clear",
        storeOp: "store",
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      },
    ];
    if (outDepth) {
      colorAttachments.push({
        view: this.depthTex!.createView(),
        loadOp: "clear",
        storeOp: "store",
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      });
    }
    const encoder = this.device.createCommandEncoder();
    const pass = encoder.beginRenderPass({ colorAttachments });
    pass.setPipeline(entry.pipeline);
    pass.setBindGroup(0, bindGroup);
    pass.draw(3);
    pass.end();
    this.device.queue.submit([encoder.finish()]);
  }

  async readback(
    shm: ShmFile,
    shmPath: string,
    outOffset: number,
    depthOutOffset: number,
    wroteDepth: boolean,
  ): Promise<void> {
    const w = this.w;
    const h = this.h;
    const bpr = align256(w * 4);
    const encoder = this.device.createCommandEncoder();
    encoder.copyTextureToBuffer(
      { texture: this.colorTex! },
      { buffer: this.colorReadBuf!, bytesPerRow: bpr, rowsPerImage: h },
      [w, h, 1],
    );
    if (wroteDepth && this.depthTex && this.depthReadBuf && depthOutOffset >= 0) {
      encoder.copyTextureToBuffer(
        { texture: this.depthTex },
        { buffer: this.depthReadBuf, bytesPerRow: bpr, rowsPerImage: h },
        [w, h, 1],
      );
    }
    this.device.queue.submit([encoder.finish()]);

    const copyUnpadded = (mapped: Uint8Array) => {
      if (bpr === w * 4) return mapped.subarray(0, w * h * 4);
      const tight = this.rowBuf;
      const rowBytes = w * 4;
      for (let y = 0; y < h; y++) {
        tight.set(mapped.subarray(y * bpr, y * bpr + rowBytes), y * rowBytes);
      }
      return tight;
    };

    const wantDepthRead = wroteDepth && this.depthReadBuf !== null && depthOutOffset >= 0;
    const mapOps: Promise<void>[] = [this.colorReadBuf!.mapAsync(GPUMapMode.READ)];
    if (wantDepthRead) mapOps.push(this.depthReadBuf!.mapAsync(GPUMapMode.READ));
    await Promise.all(mapOps);

    try {
      const view = new Uint8Array(this.colorReadBuf!.getMappedRange());
      shm.writeAt(shmPath, outOffset, copyUnpadded(view));
    } finally {
      this.colorReadBuf!.unmap();
    }

    if (wantDepthRead) {
      try {
        const view = new Uint8Array(this.depthReadBuf!.getMappedRange());
        shm.writeAt(shmPath, depthOutOffset, copyUnpadded(view));
      } finally {
        this.depthReadBuf!.unmap();
      }
    }
  }
}

async function readStdinLines(onLine: (line: string) => Promise<boolean>): Promise<void> {
  const buf = new Uint8Array(65536);
  let carry = "";
  for (;;) {
    const n = await Deno.stdin.read(buf);
    if (n === null) break;
    carry += dec.decode(buf.subarray(0, n), { stream: true });
    let idx: number;
    while ((idx = carry.indexOf("\n")) >= 0) {
      const line = carry.slice(0, idx).replace(/\r$/, "").trim();
      carry = carry.slice(idx + 1);
      if (line.length > 0) {
        const keepGoing = await onLine(line);
        if (!keepGoing) return;
      }
    }
  }
}

async function main(): Promise<void> {
  const scriptPath = Deno.args[0];
  if (!scriptPath) {
    send({ ok: false, error: "missing script path" });
    Deno.exit(1);
  }

  const adapter = await navigator.gpu?.requestAdapter();
  const device = adapter ? await adapter.requestDevice() : null;
  if (!device) {
    send({ ok: false, error: "WebGPU adapter/device unavailable in Deno" });
    Deno.exit(1);
  }

  const pool = new GpuTargetPool(device);
  const tslCompiler = new TslDirectCompiler(device);
  const shm = new ShmFile();
  const sentDirectKeys = new Set<string>();
  let gui = new MotoliiGui();
  let mod: Record<string, unknown> | null = null;
  let reloadSeq = 0;

  async function loadModule(isReload: boolean): Promise<Record<string, unknown>> {
    gui = new MotoliiGui();
    (globalThis as Record<string, unknown>).MotoliiGui = MotoliiGui;
    (globalThis as Record<string, unknown>).motoliiGui = gui;
    const url = new URL(`file://${scriptPath}`);
    url.searchParams.set("v", String(++reloadSeq));
    if (isReload) {
      pool.pipelines.clear();
      tslCompiler.cache.clear();
      sentDirectKeys.clear();
    }
    const loaded = (await import(url.href)) as Record<string, unknown>;
    if (typeof loaded.setup === "function") {
      await (loaded.setup as (ctx: unknown) => unknown)({ device, gui });
    }
    mod = loaded;
    return loaded;
  }

  function buildDescribe(loaded: Record<string, unknown>) {
    const { title: headerTitle, params: headerParams } = parseHeaders(scriptPath);
    const seen = new Set(headerParams.map((p) => p.name));
    const params: ParamDef[] = [...headerParams];
    const modParams = loaded.PARAMS;
    if (Array.isArray(modParams)) {
      for (const item of modParams) {
        if (item && typeof item === "object" && "name" in item && !seen.has(item.name)) {
          params.push(item as ParamDef);
          seen.add(item.name);
        }
      }
    }
    for (const c of gui.controls) {
      if (!seen.has(c.def.name)) {
        params.push(c.def);
        seen.add(c.def.name);
      }
    }
    return {
      ok: true,
      title: (typeof loaded.TITLE === "string" && loaded.TITLE) || headerTitle,
      params,
      needsInput: loaded.NEEDS_INPUT !== undefined ? Boolean(loaded.NEEDS_INPUT) : false,
      needsDepth: Boolean(loaded.NEEDS_DEPTH),
      outputsDepth: Boolean(loaded.OUTPUTS_DEPTH),
      needsCamera: Boolean(loaded.NEEDS_CAMERA),
      needsAudio: Boolean(loaded.NEEDS_AUDIO),
      supportsAnalyze: typeof loaded.analyze === "function",
      supportsDirectShader:
        loaded.DIRECT_SHADER !== undefined ? Boolean(loaded.DIRECT_SHADER) : true,
    };
  }

  send({ ok: true, ready: true, runner: "webgpu", deno: Deno.version.deno });

  try {
    await readStdinLines(async (line) => {
      let req: Record<string, unknown>;
      try {
        req = JSON.parse(line);
      } catch (err) {
        send({ ok: false, error: `invalid json: ${err}` });
        return true;
      }
      const op = String(req.op ?? "");
      try {
        if (op === "describe") {
          const loaded = mod ?? (await loadModule(false));
          send(buildDescribe(loaded));
        } else if (op === "reload") {
          const loaded = await loadModule(true);
          send(buildDescribe(loaded));
        } else if (op === "render") {
          const loaded = mod ?? (await loadModule(false));
          const renderFn = loaded.render;
          if (typeof renderFn !== "function") {
            send({ ok: false, error: "script exports no render(ctx)" });
            return true;
          }
          const w = Number(req.width);
          const h = Number(req.height);
          const shmPath = String(req.shmPath ?? "");
          const inOffset = Number(req.inOffset ?? 0);
          const outOffset = Number(req.outOffset ?? 0);
          const depthOutOffset = Number(req.depthOutOffset ?? -1);
          const hasInput = Boolean(req.hasInput);
          const wantDepth = depthOutOffset >= 0;
          const allowDirect = Boolean(req.supportsDirectShader);

          if (!allowDirect) {
            pool.ensure(w, h, wantDepth);
            if (hasInput && shmPath) {
              shm.readAt(shmPath, inOffset, pool.inBuf);
              pool.uploadInput(pool.inBuf, w, h);
            }
          }

          const params = (req.params ?? {}) as Record<string, number>;
          gui.applyParams(params);

          let directShaderReply: Record<string, unknown> | null = null;
          const camObj = (req.camera ?? null) as Record<string, unknown> | null;
          const needsInputFlag = loaded.NEEDS_INPUT !== undefined ? Boolean(loaded.NEEDS_INPUT) : false;

          const ctx = {
            device,
            gui,
            width: w,
            height: h,
            time: Number(req.time ?? 0),
            duration: Number(req.duration ?? 0),
            frame: Number(req.frame ?? 0),
            fps: Number(req.fps ?? 60),
            params,
            camera: camObj,
            hasInput,
            colorTexture: pool.colorTex,
            depthTexture: pool.depthTex,
            inputTexture: pool.inputTex,
            wroteDepth: false,
            renderShader(opts: {
              key?: string;
              wgsl: string;
              uniforms: Float32Array;
              outputsDepth?: boolean;
            }) {
              const outDepth = opts.outputsDepth ?? wantDepth;
              if (allowDirect) {
                const baseKey = opts.key ?? "main";
                const cacheKey = `${baseKey}|d=${outDepth ? 1 : 0}`;
                const uList = Array.from(opts.uniforms);
                if (outDepth) {
                  while (uList.length % 4 !== 0) uList.push(0);
                  const camNear = Number(camObj?.near ?? 0.05);
                  const zMergeOn = params.z_merge === undefined || params.z_merge !== 0 ? 1 : 0;
                  uList.push(camNear, zMergeOn, 0, 0);
                }
                const payload: Record<string, unknown> = {
                  key: cacheKey,
                  uniforms: uList,
                  usesSceneDepth: outDepth,
                };
                if (!sentDirectKeys.has(cacheKey)) {
                  payload.wgsl = wrapWgslForDirect(opts.wgsl, outDepth, needsInputFlag);
                  sentDirectKeys.add(cacheKey);
                }
                directShaderReply = payload;
                if (outDepth) ctx.wroteDepth = true;
                return;
              }
              pool.renderShader({
                key: opts.key ?? "main",
                wgsl: opts.wgsl,
                uniforms: opts.uniforms,
                outputsDepth: outDepth,
              });
              if (outDepth) ctx.wroteDepth = true;
            },
            async renderTsl(opts: {
              key?: string;
              // deno-lint-ignore no-explicit-any
              build: (THREE: any, TSL: any) => { colorNode: any; opacityNode?: any };
              values: Array<number | number[]>;
            }) {
              const cacheKey = `tsl:${opts.key ?? "main"}`;
              const compiled = await tslCompiler.compile(cacheKey, opts.build);
              const packed = tslCompiler.packUniforms(compiled.fields, opts.values);
              const payload: Record<string, unknown> = {
                key: cacheKey,
                uniforms: packed,
                usesSceneDepth: false,
              };
              if (!sentDirectKeys.has(cacheKey)) {
                payload.wgsl = compiled.wgsl;
                sentDirectKeys.add(cacheKey);
              }
              directShaderReply = payload;
            },
          };

          await (renderFn as (c: typeof ctx) => unknown)(ctx);
          if (directShaderReply) {
            send({ ok: true, hasDepth: ctx.wroteDepth, directShader: directShaderReply });
          } else {
            await pool.readback(shm, shmPath, outOffset, depthOutOffset, ctx.wroteDepth);
            send({ ok: true, hasDepth: ctx.wroteDepth });
          }
        } else if (op === "analyze") {
          const loaded = mod ?? (await loadModule(false));
          if (typeof loaded.analyze !== "function") {
            send({ ok: false, error: "script exports no analyze(payload)" });
            return true;
          }
          const res = await (loaded.analyze as (p: unknown) => unknown)(req.payload ?? {});
          send({ ok: true, result: res });
        } else if (op === "quit") {
          send({ ok: true });
          return false;
        } else {
          send({ ok: false, error: `unknown op: ${op}` });
        }
      } catch (err) {
        send({ ok: false, error: String(err instanceof Error ? err.stack ?? err.message : err) });
      }
      return true;
    });
  } finally {
    shm.close();
  }
}

await main();
