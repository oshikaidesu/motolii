var __defProp = Object.defineProperty;
var __export = (target, all2) => {
  for (var name in all2)
    __defProp(target, name, { get: all2[name], enumerable: true });
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgpu.ts
var tgpu_exports = {};
__export(tgpu_exports, {
  accessor: () => accessor,
  bindGroupLayout: () => bindGroupLayout,
  comptime: () => comptime,
  computeFn: () => computeFn,
  const: () => constant,
  fn: () => fn,
  fragmentFn: () => fragmentFn,
  init: () => init,
  initFromDevice: () => initFromDevice,
  lazy: () => lazy,
  mutableAccessor: () => mutableAccessor,
  privateVar: () => privateVar,
  resolve: () => resolve2,
  resolveWithContext: () => resolveWithContext,
  slot: () => slot,
  unroll: () => unroll,
  vertexFn: () => vertexFn,
  vertexLayout: () => vertexLayout,
  workgroupVar: () => workgroupVar,
  "~unstable": () => tgpuUnstable_exports
});

// virtual:typegpu-pkg
var version = "0.12.10";

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/env.ts
var DEV = process.env.NODE_ENV === "development";
var TEST = process.env.NODE_ENV === "test";

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/symbols.ts
var $internal = /* @__PURE__ */ Symbol(`typegpu:${version}:$internal`);
var $soul = /* @__PURE__ */ Symbol(`typegpu:${version}:$soul`);
var $gpuValueOf = /* @__PURE__ */ Symbol(`typegpu:${version}:$gpuValueOf`);
var $getNameForward = /* @__PURE__ */ Symbol(`typegpu:${version}:$getNameForward`);
var $providing = /* @__PURE__ */ Symbol(`typegpu:${version}:$providing`);
var $ownSnippet = /* @__PURE__ */ Symbol(`typegpu:${version}:$ownSnippet`);
var $comptimeValueOf = /* @__PURE__ */ Symbol(`typegpu:${version}:$comptimeValueOf`);
var $resolve = /* @__PURE__ */ Symbol(`typegpu:${version}:$resolve`);
var $cast = /* @__PURE__ */ Symbol(`typegpu:${version}:$cast`);
var $gpuCallable = /* @__PURE__ */ Symbol(`typegpu:${version}:$gpuCallable`);
var $gpuCallableStrictSignature = /* @__PURE__ */ Symbol(`typegpu:${version}:$gpuCallableStrictSignature`);
var $repr = /* @__PURE__ */ Symbol(`typegpu:${version}:$repr`);
var $gpuRepr = /* @__PURE__ */ Symbol(`typegpu:${version}:$gpuRepr`);
var $reprPartial = /* @__PURE__ */ Symbol(`typegpu:${version}:$reprPartial`);
var $reprPatch = /* @__PURE__ */ Symbol(`typegpu:${version}:$reprPatch`);
var $inRepr = /* @__PURE__ */ Symbol(`typegpu:${version}:$inRepr`);
var $memIdent = /* @__PURE__ */ Symbol(`typegpu:${version}:$memIdent`);
var $validStorageSchema = /* @__PURE__ */ Symbol(`typegpu:${version}:$invalidStorageSchema`);
var $validUniformSchema = /* @__PURE__ */ Symbol(`typegpu:${version}:$validUniformSchema`);
var $validVertexSchema = /* @__PURE__ */ Symbol(`typegpu:${version}:$validVertexSchema`);
var $invalidSchemaReason = /* @__PURE__ */ Symbol(`typegpu:${version}:$invalidSchemaReason`);
function isMarkedInternal(value) {
  return !!value?.[$internal];
}

// node_modules/tsover-runtime/dist/index.js
function polyfillSymbol(name) {
  if (typeof Symbol[name] === "undefined") Object.defineProperty(Symbol, name, {
    value: /* @__PURE__ */ Symbol.for(`Symbol.${name}`),
    writable: false,
    enumerable: false,
    configurable: false
  });
}
function hasOperator(value, operator) {
  return typeof value?.[operator] === "function";
}
function binOp(a, b, opSymbol, fallback) {
  let result = Operator.deferOperation;
  if (hasOperator(a, opSymbol)) result = a[opSymbol](a, b);
  if (result === Operator.deferOperation && hasOperator(b, opSymbol)) result = b[opSymbol](a, b);
  if (result === Operator.deferOperation) return fallback(a, b);
  return result;
}
var normalAdd = (a, b) => a + b;
function add(a, b) {
  if ((typeof a === "number" || typeof a === "string") && (typeof b === "number" || typeof b === "string")) return a + b;
  return binOp(a, b, Operator.plus, normalAdd);
}
var normalSub = (a, b) => a - b;
function sub(a, b) {
  if (typeof a === "number" && typeof b === "number") return a - b;
  return binOp(a, b, Operator.minus, normalSub);
}
var normalMul = (a, b) => a * b;
function mul(a, b) {
  if (typeof a === "number" && typeof b === "number") return a * b;
  return binOp(a, b, Operator.star, normalMul);
}
var normalDiv = (a, b) => a / b;
function div(a, b) {
  if (typeof a === "number" && typeof b === "number") return a / b;
  return binOp(a, b, Operator.slash, normalDiv);
}
var normalPow = (a, b) => a ** b;
function pow(a, b) {
  if (typeof a === "number" && typeof b === "number") return a ** b;
  return binOp(a, b, Operator.starStar, normalPow);
}
var normalMod = (a, b) => a % b;
function mod(a, b) {
  if (typeof a === "number" && typeof b === "number") return a % b;
  return binOp(a, b, Operator.percent, normalMod);
}
var Operator = /* @__PURE__ */ (() => {
  polyfillSymbol("deferOperation");
  polyfillSymbol("operatorPlus");
  polyfillSymbol("operatorMinus");
  polyfillSymbol("operatorStar");
  polyfillSymbol("operatorSlash");
  polyfillSymbol("operatorStarStar");
  polyfillSymbol("operatorPercent");
  polyfillSymbol("operatorEqEq");
  polyfillSymbol("operatorPrePlusPlus");
  polyfillSymbol("operatorPreMinusMinus");
  polyfillSymbol("operatorPostPlusPlus");
  polyfillSymbol("operatorPostMinusMinus");
  polyfillSymbol("operatorPreMinus");
  globalThis.__tsover_add = add;
  globalThis.__tsover_sub = sub;
  globalThis.__tsover_mul = mul;
  globalThis.__tsover_div = div;
  globalThis.__tsover_pow = pow;
  globalThis.__tsover_mod = mod;
  return {
    deferOperation: Symbol.deferOperation,
    plus: Symbol.operatorPlus,
    minus: Symbol.operatorMinus,
    star: Symbol.operatorStar,
    slash: Symbol.operatorSlash,
    starStar: Symbol.operatorStarStar,
    percent: Symbol.operatorPercent,
    eqEq: Symbol.operatorEqEq,
    prePlusPlus: Symbol.operatorPrePlusPlus,
    preMinusMinus: Symbol.operatorPreMinusMinus,
    postPlusPlus: Symbol.operatorPostPlusPlus,
    postMinusMinus: Symbol.operatorPostMinusMinus,
    preMinus: Symbol.operatorPreMinus
  };
})();

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/wgslTypes.ts
var Void = {
  [$internal]: {},
  type: "void",
  toString() {
    return "void";
  }
};
var wgslTypeLiterals = [
  "bool",
  "f32",
  "f16",
  "i32",
  "u32",
  "u16",
  "vec2f",
  "vec2h",
  "vec2i",
  "vec2u",
  "vec2<bool>",
  "vec3f",
  "vec3h",
  "vec3i",
  "vec3u",
  "vec3<bool>",
  "vec4f",
  "vec4h",
  "vec4i",
  "vec4u",
  "vec4<bool>",
  "mat2x2f",
  "mat3x3f",
  "mat4x4f",
  "struct",
  "array",
  "ptr",
  "atomic",
  "decorated",
  "abstractInt",
  "abstractFloat",
  "void",
  "texture_1d",
  "texture_storage_1d",
  "texture_2d",
  "texture_storage_2d",
  "texture_multisampled_2d",
  "texture_depth_2d",
  "texture_depth_multisampled_2d",
  "texture_2d_array",
  "texture_storage_2d_array",
  "texture_depth_2d_array",
  "texture_cube",
  "texture_depth_cube",
  "texture_cube_array",
  "texture_depth_cube_array",
  "texture_3d",
  "texture_storage_3d",
  "texture_external",
  "sampler",
  "sampler_comparison"
];
function isVecInstance(value) {
  const v = value;
  return typeof v?.kind === "string" && v.kind.startsWith("vec") && isMarkedInternal(v);
}
function isVec2(value) {
  const v = value;
  return typeof v?.type === "string" && v.type.startsWith("vec2") && isMarkedInternal(v);
}
function isVec3(value) {
  const v = value;
  return typeof v?.type === "string" && v.type.startsWith("vec3") && isMarkedInternal(v);
}
function isVec4(value) {
  const v = value;
  return typeof v?.type === "string" && v.type.startsWith("vec4") && isMarkedInternal(v);
}
function isVec(value) {
  return isVec2(value) || isVec3(value) || isVec4(value);
}
function isVecBool(value) {
  return isVec(value) && value.type.includes("b");
}
function isMatInstance(value) {
  const v = value;
  return typeof v?.kind?.startsWith === "function" && v.kind.startsWith("mat") && isMarkedInternal(v);
}
function isMat2x2f(value) {
  return value?.type === "mat2x2f" && isMarkedInternal(value);
}
function isMat3x3f(value) {
  return value?.type === "mat3x3f" && isMarkedInternal(value);
}
function isMat4x4f(value) {
  return value?.type === "mat4x4f" && isMarkedInternal(value);
}
function isMat(value) {
  return isMat2x2f(value) || isMat3x3f(value) || isMat4x4f(value);
}
function isInteger(value) {
  return ["abstractInt", "i32", "u32"].includes(value?.type) && isMarkedInternal(value);
}
function isIntegerVec(value) {
  return isVec(value) && isInteger(value.primitive);
}
function isFloat32VecInstance(element) {
  return isVecInstance(element) && ["vec2f", "vec3f", "vec4f"].includes(element.kind);
}
function isInteger32VecInstance(value) {
  return isVecInstance(value) && /[iu]$/.test(value.kind);
}
function isUint32VecInstance(value) {
  return isVecInstance(value) && /[u]$/.test(value.kind);
}
function isWgslData(value) {
  return isMarkedInternal(value) && wgslTypeLiterals.includes(value?.type);
}
function isWgslArray(schema) {
  return schema?.type === "array" && isMarkedInternal(schema);
}
function isWgslStruct(schema) {
  return schema?.type === "struct" && isMarkedInternal(schema);
}
function isPtr(schema) {
  return schema?.type === "ptr" && isMarkedInternal(schema);
}
function isAtomic(schema) {
  return schema?.type === "atomic" && isMarkedInternal(schema);
}
function isAlignAttrib(value) {
  return value?.type === "@align" && isMarkedInternal(value);
}
function isSizeAttrib(value) {
  return value?.type === "@size" && isMarkedInternal(value);
}
function isLocationAttrib(value) {
  return value?.type === "@location" && isMarkedInternal(value);
}
function isInterpolateAttrib(value) {
  return value?.type === "@interpolate" && isMarkedInternal(value);
}
function isBuiltinAttrib(value) {
  return value?.type === "@builtin" && isMarkedInternal(value);
}
function isInvariantAttrib(value) {
  return value?.type === "@invariant" && isMarkedInternal(value);
}
function isDecorated(value) {
  return value?.type === "decorated" && isMarkedInternal(value);
}
function isAbstractFloat(value) {
  return value?.type === "abstractFloat" && isMarkedInternal(value);
}
function isAbstractInt(value) {
  return value?.type === "abstractInt" && isMarkedInternal(value);
}
function isAbstract(value) {
  return isAbstractFloat(value) || isAbstractInt(value);
}
function isVoid(value) {
  return value?.type === "void" && isMarkedInternal(value);
}
function isBool(value) {
  return value?.type === "bool" && isMarkedInternal(value);
}
function isNumericSchema(schema) {
  const type = schema?.type;
  return (type === "abstractInt" || type === "abstractFloat" || type === "f32" || type === "f16" || type === "i32" || type === "u32") && isMarkedInternal(schema);
}
function isHalfPrecisionSchema(schema) {
  const type = schema?.type;
  return (type === "f16" || type === "vec2h" || type === "vec3h" || type === "vec4h") && isMarkedInternal(schema);
}
var ephemeralTypes = ["abstractInt", "abstractFloat", "f32", "f16", "i32", "u32", "bool"];
function isNaturallyEphemeral(schema) {
  return !isMarkedInternal(schema) || ephemeralTypes.includes(schema?.type);
}
function WORKAROUND_getSchema(vec) {
  return vec.schema;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgpuLogger.ts
var warningTypes = [
  "deprecated",
  "suspicious",
  "fallback",
  "precision-loss",
  "implicit-conversion",
  "webgpu-feature-missing",
  "webgpu-limits-exceeded",
  "log-limit-exceeded",
  "external-omitted",
  "uniform-schema-misaligned"
];
var TgpuLogger = class {
  #initialEnabledWarnings;
  #enabledWarnings;
  #warned = /* @__PURE__ */ new WeakMap();
  constructor(prod) {
    if (prod) {
      this.#initialEnabledWarnings = [
        "webgpu-feature-missing",
        "webgpu-limits-exceeded",
        "log-limit-exceeded",
        "external-omitted"
      ];
    } else {
      this.#initialEnabledWarnings = warningTypes;
    }
    this.#enabledWarnings = new Set(this.#initialEnabledWarnings);
  }
  disable(type) {
    this.#enabledWarnings.delete(type);
  }
  reset() {
    this.#enabledWarnings = new Set(this.#initialEnabledWarnings);
  }
  isEnabled(type) {
    return this.#enabledWarnings.has(type);
  }
  warn(type, ...args) {
    if (this.#enabledWarnings.has(type)) {
      console.warn(`\u26A0\uFE0F [${type}] `, ...args);
    }
  }
  warnOnce(type, key, tag, ...args) {
    if (!this.#enabledWarnings.has(type)) {
      return;
    }
    let warnings = this.#warned.get(key);
    if (!warnings) {
      warnings = /* @__PURE__ */ new Set();
      this.#warned.set(key, warnings);
    }
    const warningId = `${type}:${tag}`;
    if (warnings.has(warningId)) {
      return;
    }
    warnings.add(warningId);
    this.warn(type, ...args);
  }
};
var tgpuLogger = new TgpuLogger(!(DEV || TEST));
var logger = tgpuLogger;
var warn = tgpuLogger;

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/stringify.ts
function safeStringify(item) {
  if (Array.isArray(item)) {
    return `[${item.map(safeStringify).join(", ")}]`;
  }
  const asString = String(item);
  if (asString !== "[object Object]") {
    return asString;
  }
  try {
    return JSON.stringify(item);
  } catch (error) {
    logger.warn("suspicious", "Error parsing JSON:", error);
    return "<invalid json>";
  }
}
function niceStringify(item) {
  if (isVecInstance(item) || isMatInstance(item)) {
    return item.toString();
  }
  if (Array.isArray(item)) {
    return `[${item.map(niceStringify).join(", ")}]`;
  }
  if (item && typeof item === "object") {
    return `{ ${Object.entries(item).map(([key, value]) => `${key}: ${niceStringify(value)}`).join(", ")} }`;
  }
  return String(item);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/normalizeMetadata.ts
function normalizeExternalsV2(externals) {
  const result = {};
  for (const [key, value] of Object.entries(externals)) {
    Object.defineProperty(result, key, { get: value, enumerable: true });
  }
  return result;
}
function normalizeMetadata(meta) {
  if (meta.v === 1) {
    const rawExternals = meta.externals;
    const externals = typeof rawExternals === "function" ? rawExternals : () => rawExternals;
    return { ...meta, externals };
  }
  if (meta.v === 2) {
    const externals = normalizeExternalsV2(meta?.externals);
    return { ...meta, externals: () => externals };
  }
  throw new Error(`Unrecognized TypeGPU metadata format: ${safeStringify(meta)}`);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/meta.ts
var globalExt = globalThis;
if (globalExt.__TYPEGPU_VERSION__ !== void 0) {
  console.warn(
    `Found duplicate TypeGPU version. First was ${globalExt.__TYPEGPU_VERSION__}, this one is ${version}. This may cause unexpected behavior.`
  );
}
globalExt.__TYPEGPU_VERSION__ = version;
globalExt.__TYPEGPU_AUTONAME__ = (exp3, label) => isNamable(exp3) && isMarkedInternal(exp3) && !getName(exp3) ? exp3.$name(label) : exp3;
var nameMap = /* @__PURE__ */ new WeakMap();
function isNamable(value) {
  return !!value?.$name;
}
function isForwarded(value) {
  return !!value?.[$getNameForward];
}
function soulOf(value) {
  return value?.[$soul];
}
function getName(definition) {
  if (isForwarded(definition)) {
    return getName(definition[$getNameForward]);
  }
  return nameMap.get(definition) ?? // nameMap is runtime-local, soul labels travel with the resource between runtimes
  soulOf(definition)?.label ?? globalExt.__TYPEGPU_META__?.get(definition)?.name;
}
function setName(definition, name) {
  if (isForwarded(definition)) {
    setName(definition[$getNameForward], name);
    return;
  }
  nameMap.set(definition, name);
  const soul = soulOf(definition);
  if (soul) {
    soul.label = name;
  }
}
var metadataMap = /* @__PURE__ */ new WeakMap();
function getFunctionMetadata(definition) {
  const maybeRawMeta = globalExt.__TYPEGPU_META__?.get(definition);
  if (maybeRawMeta) {
    globalExt.__TYPEGPU_META__?.delete(definition);
    const normalized = normalizeMetadata(maybeRawMeta);
    metadataMap.set(definition, normalized);
    if (maybeRawMeta.name && nameMap.get(definition) === void 0) {
      nameMap.set(definition, maybeRawMeta.name);
    }
  }
  return metadataMap.get(definition);
}
function hasTinyestMetadata(value) {
  return typeof value === "function" && !!getFunctionMetadata(value);
}
var PERF = (DEV || TEST) && {
  get enabled() {
    return !!globalExt.__TYPEGPU_MEASURE_PERF__;
  },
  record(name, data) {
    const records = globalExt.__TYPEGPU_PERF_RECORDS__ ??= /* @__PURE__ */ new Map();
    let entries = records.get(name);
    if (!entries) {
      entries = [];
      records.set(name, entries);
    }
    entries.push(data);
  }
} || void 0;

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/vertexFormat.ts
var vertexFormats = [
  "uint8",
  "uint8x2",
  "uint8x4",
  "sint8",
  "sint8x2",
  "sint8x4",
  "unorm8",
  "unorm8x2",
  "unorm8x4",
  "snorm8",
  "snorm8x2",
  "snorm8x4",
  "uint16",
  "uint16x2",
  "uint16x4",
  "sint16",
  "sint16x2",
  "sint16x4",
  "unorm16",
  "unorm16x2",
  "unorm16x4",
  "snorm16",
  "snorm16x2",
  "snorm16x4",
  "float16",
  "float16x2",
  "float16x4",
  "float32",
  "float32x2",
  "float32x3",
  "float32x4",
  "uint32",
  "uint32x2",
  "uint32x3",
  "uint32x4",
  "sint32",
  "sint32x2",
  "sint32x3",
  "sint32x4",
  "unorm10-10-10-2",
  "unorm8x4-bgra"
];
var kindToDefaultFormatMap = {
  f32: "float32",
  vec2f: "float32x2",
  vec3f: "float32x3",
  vec4f: "float32x4",
  f16: "float16",
  vec2h: "float16x2",
  // vec3h has no direct equivalent in the spec
  vec4h: "float16x4",
  u32: "uint32",
  vec2u: "uint32x2",
  vec3u: "uint32x3",
  vec4u: "uint32x4",
  i32: "sint32",
  vec2i: "sint32x2",
  vec3i: "sint32x3",
  vec4i: "sint32x4"
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/dataTypes.ts
function undecorate(data) {
  if (isDecorated(data) || isLooseDecorated(data)) {
    return data.inner;
  }
  return data;
}
function unptr(data) {
  if (isPtr(data)) {
    return data.inner;
  }
  return data;
}
var looseTypeLiterals = ["unstruct", "disarray", "loose-decorated", ...vertexFormats];
function isLooseData(data) {
  return isMarkedInternal(data) && looseTypeLiterals.includes(data?.type);
}
function isDisarray(schema) {
  return schema?.type === "disarray" && isMarkedInternal(schema);
}
function isUnstruct(schema) {
  return schema?.type === "unstruct" && isMarkedInternal(schema);
}
function isLooseDecorated(value) {
  return value?.type === "loose-decorated" && isMarkedInternal(value);
}
function getCustomAlignment(data) {
  return data.attribs?.find(isAlignAttrib)?.params[0];
}
function getCustomSize(data) {
  return data.attribs?.find(isSizeAttrib)?.params[0];
}
function getCustomLocation(data) {
  return data.attribs?.find(isLocationAttrib)?.params[0];
}
function isData(value) {
  return isWgslData(value) || isLooseData(value);
}
var UnknownData = /* @__PURE__ */ Symbol("UNKNOWN");

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/snippet.ts
function fallthroughCopyOrigin(origin) {
  if (origin === "runtime" || // runtime values stay runtime
  origin === "constant") {
    return origin;
  }
  return "runtime";
}
function isStoredInMemory(snippet) {
  return !(snippet.origin === "runtime" || snippet.origin === "constant");
}
var originToPtrParams = {
  uniform: { space: "uniform", access: "read" },
  immediate: { space: "immediate", access: "read" },
  readonly: { space: "storage", access: "read" },
  mutable: { space: "storage", access: "read-write" },
  workgroup: { space: "workgroup", access: "read-write" },
  private: { space: "private", access: "read-write" },
  function: { space: "function", access: "read-write" },
  // Local declarations are also in the `function` address space
  "local-def": { space: "function", access: "read-write" }
};
function isAddressableOrigin(origin) {
  return origin in originToPtrParams;
}
function isMutableOrigin(origin) {
  return isAddressableOrigin(origin) && originToPtrParams[origin].access === "read-write";
}
var SnippetImpl = class {
  value;
  dataType;
  origin;
  possibleSideEffects;
  constructor(value, dataType, origin, possibleSideEffects) {
    this.value = value;
    this.dataType = dataType;
    this.origin = origin;
    this.possibleSideEffects = possibleSideEffects;
  }
};
function isSnippet(value) {
  return value instanceof SnippetImpl;
}
function isSnippetNumeric(snippet) {
  return isNumericSchema(snippet.dataType);
}
function snip(value, dataType, origin, possibleSideEffects = true) {
  if (DEV && isSnippet(value)) {
    throw new Error("Cannot nest snippets");
  }
  return new SnippetImpl(
    value,
    // We don't care about attributes in snippet land, so we discard that information.
    undecorate(dataType),
    origin,
    possibleSideEffects
  );
}
function withDataType(dataType, snippet) {
  return new SnippetImpl(snippet.value, dataType, snippet.origin, snippet.possibleSideEffects);
}
function withValue(value, snippet) {
  return new SnippetImpl(value, snippet.dataType, snippet.origin, snippet.possibleSideEffects);
}
function withSideEffects(possibleSideEffects, snippet) {
  return new SnippetImpl(snippet.value, snippet.dataType, snippet.origin, possibleSideEffects);
}
function noSideEffects(snippet) {
  return withSideEffects(
    /* possibleSideEffects */
    false,
    snippet
  );
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/getGPUValue.ts
function getGPUValue(object) {
  return object?.[$gpuValueOf];
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/slot/slotTypes.ts
function isSlot(value) {
  return value?.resourceType === "slot";
}
function isLazy(value) {
  return value?.resourceType === "lazy";
}
function isProviding(value) {
  return value?.[$providing] !== void 0;
}
function isAccessor(value) {
  return value?.resourceType === "accessor";
}
function isMutableAccessor(value) {
  return value?.resourceType === "mutable-accessor";
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/types.ts
var NormalState = class {
  type = "normal";
};
var CodegenState = class {
  type = "codegen";
};
var SimulationState = class {
  type = "simulate";
  buffers;
  vars;
  constructor(buffers, vars) {
    this.buffers = buffers;
    this.vars = vars;
  }
};
function isSelfResolvable(value) {
  return !!value?.[$resolve];
}
function getOwnSnippet(value) {
  return value?.[$ownSnippet];
}
function runtimeOnly() {
  return { comptime: false };
}
function isGPUCallable(value) {
  return !!value?.[$gpuCallable];
}
function hasCast(value) {
  return !!value?.[$cast];
}
function asComptime(snippet) {
  const { value } = snippet;
  if (typeof value === "string" && snippet.dataType !== UnknownData) {
    return void 0;
  }
  const getter = value?.[$comptimeValueOf];
  if (!getter) {
    return snippet;
  }
  const result = getter.call(value);
  return result.comptime ? withValue(result.value, snippet) : void 0;
}
function isConstant(snippet) {
  return asComptime(snippet) !== void 0 || snippet.origin === "constant" || snippet.origin === "constant-immutable-def";
}
function isWgsl(value) {
  return typeof value === "number" || typeof value === "boolean" || isSelfResolvable(value) || isWgslData(value) || isSlot(value) || isLazy(value) || isProviding(value);
}
function isGPUBuffer(value) {
  return !!value && typeof value === "object" && "getMappedRange" in value && "mapAsync" in value;
}
function isBuffer(value) {
  return value.resourceType === "buffer";
}
function isUsableAsVertex(buffer2) {
  return !!buffer2.usableAsVertex;
}
function isUsableAsIndex(buffer2) {
  return !!buffer2.usableAsIndex;
}
function isUsableAsUniform(buffer2) {
  return !!buffer2.usableAsUniform;
}
function isUsableAsStorage(value) {
  return !!value?.usableAsStorage;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/execMode.ts
var insideTgpuFn = false;
function provideInsideTgpuFn(callback) {
  if (insideTgpuFn) {
    return callback();
  }
  try {
    insideTgpuFn = true;
    return callback();
  } finally {
    insideTgpuFn = false;
  }
}
function isInsideTgpuFn() {
  return insideTgpuFn;
}
var resolutionCtx;
function provideCtx(ctx, callback) {
  if (resolutionCtx === ctx) {
    return callback();
  }
  const prevCtx = resolutionCtx;
  resolutionCtx = ctx;
  try {
    return callback();
  } finally {
    resolutionCtx = prevCtx;
  }
}
function getResolutionCtx() {
  return resolutionCtx;
}
var topLevelState = new NormalState();
function getExecMode() {
  return resolutionCtx?.mode ?? topLevelState;
}
function inCodegenMode() {
  return resolutionCtx?.mode.type === "codegen";
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/resolve/stitch.ts
function resolvePart(ctx, part) {
  return isSnippet(part) ? ctx.resolveSnippet(part).value : part;
}
function stitch(strings, ...snippets) {
  const ctx = getResolutionCtx();
  let result = "";
  for (let i = 0; i < strings.length; ++i) {
    result += strings[i];
    const snippet = snippets[i];
    if (Array.isArray(snippet)) {
      let first = true;
      for (const element of snippet) {
        if (element === void 0) {
          continue;
        }
        result += (first ? "" : ", ") + resolvePart(ctx, element);
        first = false;
      }
    } else if (snippet) {
      result += resolvePart(ctx, snippet);
    }
  }
  return result;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/matrixColumnsAccess.ts
var MatrixColumnsAccess = class {
  matrix;
  constructor(matrix) {
    this.matrix = matrix;
  }
  [$comptimeValueOf]() {
    const known = asComptime(this.matrix);
    return known ? { comptime: true, value: known.value.columns } : { comptime: false };
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/schemaCallWrapper.ts
function schemaCallWrapper(schema, item) {
  const callSchema = schema;
  if (hasCast(callSchema)) {
    return callSchema[$cast](item);
  }
  if (typeof callSchema !== "function") {
    return item;
  }
  return item === void 0 ? callSchema() : callSchema(item);
}
function schemaCallWrapperGPU(ctx, schema, item) {
  if (!isGPUCallable(schema)) {
    return item;
  }
  const callSchema = schema;
  return item === void 0 || item.value === void 0 ? callSchema[$gpuCallable](ctx, []) : callSchema[$gpuCallable](ctx, [item]);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/tinyest/src/index.ts
var src_exports = {};
__export(src_exports, {
  FuncParameterType: () => FuncParameterType,
  NodeTypeCatalog: () => NodeTypeCatalog,
  embedSourceMap: () => embedSourceMap,
  stripSourceMap: () => stripSourceMap
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/tinyest/src/nodes.ts
var NodeTypeCatalog = {
  // frequent
  block: 0,
  binaryExpr: 1,
  assignmentExpr: 2,
  logicalExpr: 3,
  unaryExpr: 4,
  numericLiteral: 5,
  call: 6,
  memberAccess: 7,
  indexAccess: 8,
  identifier: 9,
  // regular
  return: 10,
  if: 11,
  let: 12,
  const: 13,
  for: 14,
  while: 15,
  continue: 16,
  break: 17,
  forOf: 18,
  switch: 19,
  // rare
  arrayExpr: 100,
  preUpdate: 101,
  postUpdate: 102,
  stringLiteral: 103,
  objectExpr: 104,
  conditionalExpr: 105,
  nullLiteral: 106,
  booleanLiteral: 107
};
var FuncParameterType = {
  identifier: "i",
  destructuredObject: "d"
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/tinyest/src/sourceMapping.ts
var SourceMapNodeType = -1;
function map(arr, line, column) {
  return [SourceMapNodeType, line, column, arr];
}
function embedSourceMap(node, sourceMap) {
  function embed(item) {
    let result;
    if (Array.isArray(item)) {
      result = item.map((elem) => embed(elem));
    } else if (item && typeof item === "object") {
      const obj = item;
      result = Object.fromEntries(
        Object.entries(obj).map(([key, value]) => [key, embed(value)])
      );
    } else {
      result = item;
    }
    if (Array.isArray(result) && Array.isArray(item)) {
      const maybeSource = sourceMap.get(item);
      if (maybeSource) {
        return map(result, ...maybeSource);
      }
    }
    return result;
  }
  return embed(node);
}
function stripSourceMap(node) {
  const sourceMap = /* @__PURE__ */ new Map();
  function strip2(item) {
    if (typeof item !== "object") {
      return item;
    }
    if (Array.isArray(item) && item[0] === SourceMapNodeType) {
      const [, line, column, inner] = item;
      const stripped = strip2(inner);
      if (Array.isArray(stripped)) {
        sourceMap.set(stripped, [line, column]);
      }
      return stripped;
    }
    if (Array.isArray(item)) {
      return item.map(strip2);
    } else if (item) {
      const obj = item;
      return Object.fromEntries(Object.entries(obj).map(([key, value]) => [key, strip2(value)]));
    }
    return item;
  }
  return [strip2(node), sourceMap];
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/tseynit.ts
var { NodeTypeCatalog: NODE } = src_exports;
function stringifyNode(node) {
  if (isExpression(node)) {
    return stringifyExpression(node);
  }
  return stringifyStatement(node, "");
}
function stringifyStatement(node, indent) {
  if (isExpression(node)) {
    return `${indent}${stringifyExpression(node)};`;
  }
  if (node[0] === NODE.block) {
    const statements = node[1].map((n) => stringifyStatement(n, indent + "  "));
    return `{
${statements.join("\n")}
${indent}}`;
  }
  if (node[0] === NODE.return) {
    const expr = node[1] === void 0 ? "" : ` ${stringifyExpression(node[1])}`;
    return `${indent}return${expr};`;
  }
  if (node[0] === NODE.if) {
    const cond = stringifyExpression(node[1]);
    const then = stringifyStatement(node[2], indent);
    const base = `${indent}if (${cond}) ${then}`;
    if (node[3] !== void 0) {
      return `${base} else ${stringifyStatement(node[3], indent)}`;
    }
    return base;
  }
  if (node[0] === NODE.let) {
    const decl = `${indent}let ${stringifyExpression(node[1])}`;
    if (node[2] !== void 0) {
      return `${decl} = ${stringifyExpression(node[2])};`;
    }
    return `${decl};`;
  }
  if (node[0] === NODE.const) {
    const decl = `${indent}const ${stringifyExpression(node[1])}`;
    if (node[2] !== void 0) {
      return `${decl} = ${stringifyExpression(node[2])};`;
    }
    return `${decl};`;
  }
  if (node[0] === NODE.for) {
    const init2 = node[1] ? stringifyStatement(node[1], "") : ";";
    const cond = node[2] ? stringifyExpression(node[2]) : "";
    const update = node[3] ? stringifyStatement(node[3], "") : "";
    const body = stringifyStatement(node[4], indent);
    return `${indent}for (${init2} ${cond}; ${update.slice(0, -1)}) ${body}`;
  }
  if (node[0] === NODE.while) {
    const cond = stringifyExpression(node[1]);
    const body = stringifyStatement(node[2], indent);
    return `${indent}while (${cond}) ${body}`;
  }
  if (node[0] === NODE.continue) {
    return `${indent}continue;`;
  }
  if (node[0] === NODE.break) {
    return `${indent}break;`;
  }
  if (node[0] === NODE.forOf) {
    const leftKind = node[1][0] === NODE.const ? "const" : "let";
    const leftName = stringifyExpression(node[1][1]);
    const right = stringifyExpression(node[2]);
    const body = stringifyStatement(node[3], indent);
    return `${indent}for (${leftKind} ${leftName} of ${right}) ${body}`;
  }
  if (node[0] === NODE.switch) {
    const discriminant = stringifyExpression(node[1]);
    const cases = node[2].map((c) => {
      const test = c[0] === null ? "default" : `case ${stringifyExpression(c[0])}`;
      if (c[1].length === 0) {
        return `${test}:`;
      }
      const consequents = c[1].map((s) => stringifyStatement(s, indent + "    "));
      return `${test}:
${consequents.join("\n")}`;
    });
    return `${indent}switch (${discriminant}) {
${cases.map((c) => `${indent + "  "}${c}`).join("\n")}
${indent}}`;
  }
  assertExhaustive(node);
}
var JS_IDENTIFIER = /^[$_\p{ID_Start}][$_\u{200c}\u{200d}\p{ID_Continue}]*$/u;
function stringifyObjectPropertyKey(key) {
  return JS_IDENTIFIER.test(key) ? key : JSON.stringify(key);
}
function stringifyObjectProperty([key, value, computed]) {
  const keyStr = computed ? `[${stringifyExpression(key)}]` : stringifyObjectPropertyKey(key);
  const valueStr = stringifyExpression(value);
  return `${keyStr}: ${valueStr}`;
}
function stringifyExpression(node) {
  if (typeof node === "string") {
    return node;
  }
  if (typeof node === "boolean") {
    return `${node}`;
  }
  if (node[0] === NODE.identifier) {
    return node[1];
  }
  if (node[0] === NODE.booleanLiteral) {
    return `${node[1]}`;
  }
  if (node[0] === NODE.numericLiteral) {
    return node[1];
  }
  if (node[0] === NODE.stringLiteral) {
    return JSON.stringify(node[1]);
  }
  if (node[0] === NODE.arrayExpr) {
    const elements = node[1].map((n) => stringifyExpression(n));
    return `[${elements.join(", ")}]`;
  }
  if (node[0] === NODE.binaryExpr) {
    return `${wrapIfComplex(node[1])} ${node[2]} ${wrapIfComplex(node[3])}`;
  }
  if (node[0] === NODE.assignmentExpr) {
    return `${stringifyExpression(node[1])} ${node[2]} ${stringifyExpression(node[3])}`;
  }
  if (node[0] === NODE.logicalExpr) {
    return `${wrapIfComplex(node[1])} ${node[2]} ${wrapIfComplex(node[3])}`;
  }
  if (node[0] === NODE.unaryExpr) {
    const sep = node[1].length > 1 ? " " : "";
    return `${node[1]}${sep}${wrapIfComplex(node[2])}`;
  }
  if (node[0] === NODE.call) {
    const callee = wrapIfComplex(node[1]);
    const args = node[2].map((n) => stringifyExpression(n)).join(", ");
    return `${callee}(${args})`;
  }
  if (node[0] === NODE.memberAccess) {
    if (Array.isArray(node[1]) && node[1][0] === NODE.numericLiteral) {
      return `(${stringifyExpression(node[1])}).${stringifyExpression(node[2])}`;
    }
    return `${wrapIfComplex(node[1])}.${stringifyExpression(node[2])}`;
  }
  if (node[0] === NODE.indexAccess) {
    return `${wrapIfComplex(node[1])}[${stringifyExpression(node[2])}]`;
  }
  if (node[0] === NODE.preUpdate) {
    return `${node[1]}${wrapIfComplex(node[2])}`;
  }
  if (node[0] === NODE.postUpdate) {
    return `${wrapIfComplex(node[2])}${node[1]}`;
  }
  if (node[0] === NODE.objectExpr) {
    if (Array.isArray(node[1])) {
      return `{ ${node[1].map(stringifyObjectProperty).join(", ")} }`;
    }
    const entries = Object.entries(node[1]).map(
      ([key, val]) => `${stringifyObjectPropertyKey(key)}: ${stringifyExpression(val)}`
    );
    return `{ ${entries.join(", ")} }`;
  }
  if (node[0] === NODE.conditionalExpr) {
    return `${wrapIfComplex(node[1])} ? ${wrapIfComplex(node[2])} : ${wrapIfComplex(node[3])}`;
  }
  if (node[0] === NODE.nullLiteral) {
    return "null";
  }
  assertExhaustive(node);
}
function assertExhaustive(value) {
  throw new Error(`'${JSON.stringify(value)}' was not handled by the stringify function.`);
}
function isExpression(node) {
  if (typeof node === "string" || typeof node === "boolean" || node[0] === NODE.identifier || node[0] === NODE.booleanLiteral || node[0] === NODE.numericLiteral || node[0] === NODE.stringLiteral || node[0] === NODE.arrayExpr || node[0] === NODE.binaryExpr || node[0] === NODE.assignmentExpr || node[0] === NODE.logicalExpr || node[0] === NODE.unaryExpr || node[0] === NODE.call || node[0] === NODE.memberAccess || node[0] === NODE.indexAccess || node[0] === NODE.preUpdate || node[0] === NODE.postUpdate || node[0] === NODE.objectExpr || node[0] === NODE.conditionalExpr || node[0] === NODE.nullLiteral) {
    node;
    return true;
  }
  node;
  return false;
}
var SIMPLE_NODES = [
  NODE.memberAccess,
  // highest precedence
  NODE.indexAccess,
  // highest precedence
  NODE.call,
  // highest precedence
  NODE.arrayExpr,
  // [] make things not ambiguous
  NODE.stringLiteral,
  NODE.numericLiteral,
  NODE.identifier,
  NODE.booleanLiteral
];
function wrapIfComplex(node) {
  const s = stringifyExpression(node);
  if (typeof node === "string" || typeof node === "boolean") {
    return s;
  }
  if (SIMPLE_NODES.includes(node[0])) {
    return s;
  }
  return `(${s})`;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/errors.ts
var prefix = "Invariant failed";
function invariant(condition, message) {
  if (condition) {
    return;
  }
  if (!DEV && !TEST) {
    throw new Error(prefix);
  }
  const provided = typeof message === "function" ? message() : message;
  const value = provided ? `${prefix}: ${provided}` : prefix;
  throw new Error(value);
}
var ResolutionError = class _ResolutionError extends Error {
  cause;
  trace;
  constructor(cause, trace) {
    let entries = trace.map(
      (ancestor) => `- ${hasTinyestMetadata(ancestor) ? `fn*:${getName(ancestor)}` : ancestor}`
    );
    if (entries.length > 20) {
      entries = [...entries.slice(0, 11), "...", ...entries.slice(-10)];
    }
    super(
      `Resolution of the following tree failed:
${entries.join("\n")}: ${cause && typeof cause === "object" && "message" in cause ? cause.message : cause}`
    );
    this.cause = cause;
    this.trace = trace;
    Object.setPrototypeOf(this, _ResolutionError.prototype);
  }
  appendToTrace(ancestor) {
    const newTrace = [ancestor, ...this.trace];
    return new _ResolutionError(this.cause, newTrace);
  }
};
var ExecutionError = class _ExecutionError extends Error {
  cause;
  trace;
  constructor(cause, trace) {
    let entries = trace.map((ancestor) => `- ${ancestor}`);
    if (entries.length > 20) {
      entries = [...entries.slice(0, 11), "...", ...entries.slice(-10)];
    }
    super(
      `Execution of the following tree failed:
${entries.join("\n")}: ${cause && typeof cause === "object" && "message" in cause ? cause.message : cause}`
    );
    this.cause = cause;
    this.trace = trace;
    Object.setPrototypeOf(this, _ExecutionError.prototype);
  }
  appendToTrace(ancestor) {
    const newTrace = [ancestor, ...this.trace];
    return new _ExecutionError(this.cause, newTrace);
  }
};
var MissingSlotValueError = class _MissingSlotValueError extends Error {
  slot;
  constructor(slot2) {
    super(`Missing value for '${slot2}'`);
    this.slot = slot2;
    Object.setPrototypeOf(this, _MissingSlotValueError.prototype);
  }
};
var NotUniformError = class _NotUniformError extends Error {
  constructor(value) {
    super(
      `Buffer '${getName(value) ?? "<unnamed>"}' is not bindable as a uniform. Use .$usage('uniform') to allow it.`
    );
    Object.setPrototypeOf(this, _NotUniformError.prototype);
  }
};
var MissingBindGroupsError = class _MissingBindGroupsError extends Error {
  constructor(layouts) {
    super(
      `Missing bind groups for layouts: '${[...layouts].map((layout) => getName(layout) ?? "<unnamed>").join(", ")}'. Please provide it using pipeline.with(bindGroup).(...)`
    );
    Object.setPrototypeOf(this, _MissingBindGroupsError.prototype);
  }
};
var MissingVertexBuffersError = class _MissingVertexBuffersError extends Error {
  constructor(layouts) {
    super(
      `Missing vertex buffers for layouts: '${[...layouts].map((layout) => getName(layout) ?? "<unnamed>").join(", ")}'. Please provide it using pipeline.with(layout, buffer).(...)`
    );
    Object.setPrototypeOf(this, _MissingVertexBuffersError.prototype);
  }
};
var MissingImmediatesError = class _MissingImmediatesError extends Error {
  constructor(name) {
    super(
      `Missing value for immediate variable '${name ?? "<unnamed>"}'. Please provide it using pipeline.with(immediate, value), pass.setImmediates(immediate, value), or give the variable a default value`
    );
    Object.setPrototypeOf(this, _MissingImmediatesError.prototype);
  }
};
var IllegalVarAccessError = class _IllegalVarAccessError extends Error {
  constructor(msg) {
    super(msg);
    Object.setPrototypeOf(this, _IllegalVarAccessError.prototype);
  }
};
var IllegalBufferAccessError = class _IllegalBufferAccessError extends Error {
  constructor(msg) {
    super(msg);
    Object.setPrototypeOf(this, _IllegalBufferAccessError.prototype);
  }
};
var WgslTypeError = class _WgslTypeError extends Error {
  constructor(msg) {
    super(msg);
    Object.setPrototypeOf(this, _WgslTypeError.prototype);
  }
};
var WgslForbiddenStatementError = class _WgslForbiddenStatementError extends Error {
  constructor(node) {
    super(
      `Expression statements like '${stringifyNode(node)};' are forbidden in WGSL. Remove the statement, or use the result in code (for example, assign it to a variable).`
    );
    Object.setPrototypeOf(this, _WgslForbiddenStatementError.prototype);
  }
};
var SignatureNotSupportedError = class _SignatureNotSupportedError extends Error {
  constructor(actual, candidates) {
    super(
      `Unsupported data types: ${actual.map((a) => a.type).join(", ")}. Supported types are: ${candidates.map((r) => r.type).join(", ")}.`
    );
    Object.setPrototypeOf(this, _SignatureNotSupportedError.prototype);
  }
};
var FiniteMathAssumptionError = class _FiniteMathAssumptionError extends Error {
  constructor(value, type) {
    super(
      `Cannot convert value '${value}' to type ${type.type} because of the Finite Math Assumption (see: https://www.w3.org/TR/WGSL/#finite-math-assumption)`
    );
    Object.setPrototypeOf(this, _FiniteMathAssumptionError.prototype);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/utilityTypes.ts
function assertExhaustive2(x, location2) {
  throw new Error(`Failed to handle ${x} at ${location2}`);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/accessStructProp.ts
function accessStructProp(target, propName) {
  invariant(
    isWgslStruct(target.dataType) || isUnstruct(target.dataType),
    "Expected snippet type to be struct/unstruct."
  );
  let propType = target.dataType.propTypes[propName];
  if (!propType) {
    return void 0;
  }
  propType = undecorate(propType);
  return snip(
    stitch`${target}.${propName}`,
    propType,
    /* origin */
    target.origin,
    target.possibleSideEffects
  );
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/stringifySnippet.ts
var sourceNodes = /* @__PURE__ */ new WeakMap();
function setSourceNode(snippet, node) {
  if (!sourceNodes.has(snippet)) {
    sourceNodes.set(snippet, node);
  }
  return snippet;
}
function getSourceNode(snippet) {
  return sourceNodes.get(snippet);
}
function stringifySnippet(snippet) {
  const node = getSourceNode(snippet);
  return node !== void 0 ? stringifyNode(node) : String(snippet.value);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/conversion.ts
var INFINITE_RANK = {
  rank: Number.POSITIVE_INFINITY,
  action: "none"
};
function getAutoConversionRank(src, dest) {
  const trueSrc = undecorate(src);
  const trueDst = undecorate(dest);
  if (trueSrc.type === trueDst.type) {
    if (trueSrc.type === "struct" && trueSrc !== trueDst) {
      return { rank: 1, action: "cast", targetType: dest };
    }
    return { rank: 0, action: "none" };
  }
  if (trueSrc.type === "abstractFloat") {
    if (trueDst.type === "f32") return { rank: 1, action: "none" };
    if (trueDst.type === "f16") return { rank: 2, action: "none" };
  }
  if (trueSrc.type === "abstractInt") {
    if (trueDst.type === "i32") return { rank: 3, action: "none" };
    if (trueDst.type === "u32") return { rank: 4, action: "none" };
    if (trueDst.type === "abstractFloat") return { rank: 5, action: "none" };
    if (trueDst.type === "f32") return { rank: 6, action: "none" };
    if (trueDst.type === "f16") return { rank: 7, action: "none" };
  }
  if (isVec(trueSrc) && isVec(trueDst) && // Same length vectors
  trueSrc.type[3] === trueDst.type[3]) {
    return getAutoConversionRank(trueSrc.primitive, trueDst.primitive);
  }
  if (isMat(trueSrc) && isMat(trueDst) && // Same dimensions
  trueSrc.type[3] === trueDst.type[3]) {
    return { rank: 0, action: "none" };
  }
  return INFINITE_RANK;
}
function getImplicitConversionRank(src, dest) {
  const trueSrc = undecorate(src);
  const trueDst = undecorate(dest);
  if (isPtr(trueSrc) && // Only dereferencing implicit pointers, otherwise we'd have a types mismatch between TS and WGSL
  trueSrc.implicit && getAutoConversionRank(trueSrc.inner, trueDst).rank < Number.POSITIVE_INFINITY) {
    return { rank: 0, action: "deref" };
  }
  if (isPtr(trueDst) && getAutoConversionRank(trueSrc, trueDst.inner).rank < Number.POSITIVE_INFINITY) {
    return { rank: 1, action: "ref" };
  }
  const primitivePreference = {
    f32: 0,
    f16: 1,
    i32: 2,
    u32: 3,
    bool: 4
  };
  if (trueSrc.type in primitivePreference && trueDst.type in primitivePreference) {
    const srcType = trueSrc.type;
    const destType = trueDst.type;
    if (srcType !== destType) {
      const srcPref = primitivePreference[srcType];
      const destPref = primitivePreference[destType];
      const rank = destPref < srcPref ? 10 : 20;
      return { rank, action: "cast", targetType: trueDst };
    }
  }
  if ((trueSrc.type === "u32" || trueSrc.type === "i32") && trueDst.type === "abstractFloat") {
    return { rank: 1, action: "cast", targetType: trueDst.concretized };
  }
  if (trueSrc.type === "abstractFloat") {
    if (trueDst.type === "i32") {
      return { rank: 2, action: "cast", targetType: trueDst };
    }
    if (trueDst.type === "u32") {
      return { rank: 3, action: "cast", targetType: trueDst };
    }
  }
  return INFINITE_RANK;
}
var autoRankCache = /* @__PURE__ */ new WeakMap();
var implicitRankCache = /* @__PURE__ */ new WeakMap();
function getConversionRank(src, dest, allowImplicit) {
  const cache = allowImplicit ? implicitRankCache : autoRankCache;
  let byDest = cache.get(src);
  if (!byDest) {
    byDest = /* @__PURE__ */ new WeakMap();
    cache.set(src, byDest);
  }
  let rank = byDest.get(dest);
  if (!rank) {
    rank = computeConversionRank(src, dest, allowImplicit);
    byDest.set(dest, rank);
  }
  return rank;
}
function computeConversionRank(src, dest, allowImplicit) {
  const autoRank = getAutoConversionRank(src, dest);
  if (autoRank.rank < Number.POSITIVE_INFINITY) {
    return autoRank;
  }
  if (allowImplicit) {
    return getImplicitConversionRank(src, dest);
  }
  return INFINITE_RANK;
}
function findBestType(types, uniqueTypes, allowImplicit) {
  let bestResult;
  for (const targetType of uniqueTypes) {
    let destType = targetType;
    const details = [];
    let sum = 0;
    for (const sourceType of types) {
      const conversion = getConversionRank(sourceType, targetType, allowImplicit);
      sum += conversion.rank;
      if (conversion.rank === Number.POSITIVE_INFINITY) {
        break;
      }
      details.push(conversion);
      if (conversion.action === "cast") {
        destType = conversion.targetType;
      }
    }
    if (sum < (bestResult?.sum ?? Number.POSITIVE_INFINITY)) {
      bestResult = { type: destType, details, sum };
    }
  }
  if (!bestResult) {
    return void 0;
  }
  const actions = bestResult.details.map((detail, index) => ({
    sourceIndex: index,
    action: detail.action,
    ...detail.action === "cast" && {
      targetType: detail.targetType
    }
  }));
  return {
    targetType: bestResult.type,
    actions,
    hasImplicitConversions: actions.some((action) => action.action === "cast")
  };
}
function getBestConversion(types, targetTypes) {
  if (types.length === 0) return void 0;
  const uniqueTargetTypes = [...new Set((targetTypes || types).map(undecorate))];
  const explicitResult = findBestType(types, uniqueTargetTypes, false);
  if (explicitResult) {
    return explicitResult;
  }
  const implicitResult = findBestType(types, uniqueTargetTypes, true);
  if (implicitResult) {
    return implicitResult;
  }
  return void 0;
}
function applyActionToSnippet(ctx, snippet, action, targetType) {
  if (action.action === "none") {
    if (targetType === snippet.dataType) {
      return snippet;
    }
    return withDataType(targetType, snippet);
  }
  switch (action.action) {
    case "ref":
      return snip(
        new RefOperator(snippet, targetType),
        targetType,
        snippet.origin,
        snippet.possibleSideEffects
      );
    case "deref":
      return derefSnippet(snippet);
    case "cast": {
      if (isWgslStruct(snippet.dataType) && isWgslStruct(targetType)) {
        const typeName = getName(snippet.dataType) ?? "<unnamed>";
        const targetName = getName(targetType) ?? "<unnamed>";
        if (snippet.possibleSideEffects) {
          throw new Error(
            `Cannot resolve struct cast from '${typeName}' to '${targetName}'. Store the value to a variable first, then cast it.`
          );
        }
        const propSnips = Object.entries(targetType.propTypes).map(([key, dataType]) => {
          const accessedProp = accessStructProp(snippet, key);
          if (!accessedProp) {
            throw new Error(
              `Cannot auto-convert struct '${typeName}' to '${targetName}' because the property '${key}' is missing.`
            );
          }
          const converted = convertToCommonType(ctx, [accessedProp], [dataType]);
          if (!converted || !converted[0]) {
            throw new Error(
              `Cannot auto-convert struct '${typeName}' to '${targetName}' because type '${getName(accessedProp.dataType) ?? "<unnamed>"}' is not convertible to '${getName(undecorate(dataType)) ?? "<unnamed>"}'.`
            );
          }
          return converted[0];
        });
        const targetSnippet = ctx.resolve(targetType).value;
        return snip(
          `${targetSnippet}(${propSnips.map((snip2) => snip2.value).join(", ")})`,
          targetType,
          "runtime",
          false
        );
      }
      return schemaCallWrapperGPU(ctx, targetType, snippet);
    }
    default: {
      assertExhaustive2(action.action, "applyActionToSnippet");
    }
  }
}
function unify(inTypes, restrictTo) {
  if (inTypes.some((type) => type === UnknownData)) {
    return void 0;
  }
  const conversion = getBestConversion(inTypes, restrictTo);
  if (!conversion) {
    return void 0;
  }
  return inTypes.map((type) => isVec(type) || isMat(type) ? type : conversion.targetType);
}
function unifyStrict(inTypes, restrictTo) {
  if (inTypes.some((type) => type === UnknownData)) {
    return void 0;
  }
  const uniqueTargetTypes = [...new Set((restrictTo || inTypes).map(undecorate))];
  const conversion = findBestType(inTypes, uniqueTargetTypes, false);
  if (!conversion) {
    return void 0;
  }
  return inTypes.map((type) => isVec(type) || isMat(type) ? type : conversion.targetType);
}
function convertToCommonType(ctx, values, restrictTo, verbose = true) {
  const types = values.map((value) => value.dataType);
  if (types.some((type) => type === UnknownData)) {
    return void 0;
  }
  invariant(
    !(Array.isArray(restrictTo) && restrictTo.length === 0),
    "Internal error, expected 'restrictTo' to not be an empty array."
  );
  const conversion = getBestConversion(types, restrictTo);
  if (!conversion) {
    return void 0;
  }
  if (verbose && conversion.hasImplicitConversions) {
    logger.warn(
      "implicit-conversion",
      `Implicit conversions from [
${values.map((v) => `  ${stringifySnippet(v)}: ${safeStringify(v.dataType)}`).join(",\n")}
] to ${conversion.targetType.type} are supported, but not recommended.
Consider using explicit conversions instead.`
    );
  }
  return values.map((value, index) => {
    const action = conversion.actions[index];
    invariant(action, "Action should not be undefined");
    return applyActionToSnippet(ctx, value, action, conversion.targetType);
  });
}
function tryConvertSnippet(ctx, snippet, targetDataTypes, verbose = true) {
  const targets = Array.isArray(targetDataTypes) ? targetDataTypes : [targetDataTypes];
  const { value, dataType, origin, possibleSideEffects } = snippet;
  if (targets.length === 1) {
    const target = targets[0];
    if (target === dataType) {
      return snip(value, target, origin, possibleSideEffects);
    }
    if (dataType === UnknownData) {
      return ctx.resolveSnippet(snip(value, target, origin, possibleSideEffects));
    }
  }
  const converted = convertToCommonType(ctx, [snippet], targets, verbose);
  if (converted) {
    return converted[0];
  }
  throw new WgslTypeError(
    `Cannot convert '${stringifySnippet(snippet)}' of type '${String(
      dataType
    )}' to any of the target types: [${targets.map((t) => t.type).join(", ")}]`
  );
}
function convertStructValues(ctx, structType, values) {
  return Object.entries(structType.propTypes).map(([key, targetType]) => {
    const val = values[key];
    if (!val) {
      throw new Error(`Missing property ${key}`);
    }
    const converted = convertToCommonType(ctx, [val], [targetType]);
    return converted?.[0] ?? val;
  });
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/createCallableSchema.ts
function callableSchema(options) {
  const impl2 = ((...args) => {
    return options.normalImpl(...args);
  });
  setName(impl2, options.name);
  impl2.toString = () => options.name;
  impl2[$gpuCallable] = (ctx, args) => {
    const argTypes = options.argTypes(
      ...args.map((s) => {
        if (isPtr(s.dataType) && s.dataType.implicit) {
          return s.dataType.inner;
        }
        return s.dataType;
      })
    );
    const converted = args.map((s, idx) => {
      const argType = argTypes[idx];
      if (!argType) {
        throw new Error("Function called with invalid arguments");
      }
      return tryConvertSnippet(ctx, s, argType, false);
    });
    let result;
    const comptimeArgs = converted.map((s) => asComptime(s));
    if (comptimeArgs.every((s) => s !== void 0)) {
      ctx.pushMode(new NormalState());
      try {
        result = snip(
          options.normalImpl(...comptimeArgs.map((s) => s.value)),
          options.schema(),
          // Functions give up ownership of their return value
          /* origin */
          "constant"
        );
      } finally {
        ctx.popMode("normal");
      }
    } else {
      result = options.codegenImpl(ctx, converted);
    }
    if (!args.some((a) => a.possibleSideEffects)) {
      return noSideEffects(result);
    }
    return result;
  };
  return impl2;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/numeric.ts
var boolCast = callableSchema({
  name: "bool",
  schema: () => bool,
  argTypes: (arg) => arg ? [arg] : [],
  normalImpl(v = false) {
    if (typeof v === "boolean") {
      return v;
    }
    if (typeof v === "number") {
      if (!Number.isFinite(v)) {
        throw new FiniteMathAssumptionError(v, bool);
      }
      return Boolean(v);
    }
    throw new Error(
      `Invalid argument type for 'd.bool'. Got '${typeof v}', expected number or boolean`
    );
  },
  codegenImpl: (ctx, [v]) => {
    if (v === void 0) {
      return ctx.gen.typeInstantiation(bool, []);
    }
    if (isBool(v.dataType) || isSnippetNumeric(v)) {
      return ctx.gen.typeInstantiation(bool, [v]);
    }
    if (v.dataType === UnknownData) {
      throw new WgslTypeError("Unknown argument type for 'd.bool'.");
    }
    throw new SignatureNotSupportedError([v.dataType], [bool, u32, i32, f32, f16]);
  }
});
var bool = Object.assign(boolCast, {
  [$internal]: {},
  type: "bool"
});
var u32Cast = callableSchema({
  name: "u32",
  schema: () => u32,
  argTypes: (arg) => arg ? [arg] : [],
  normalImpl(v) {
    if (v === void 0) {
      return 0;
    }
    if (typeof v === "boolean") {
      return v ? 1 : 0;
    }
    if (!Number.isFinite(v)) {
      throw new FiniteMathAssumptionError(v, u32);
    }
    if (!Number.isInteger(v)) {
      const truncated = Math.trunc(v);
      if (truncated < 0) {
        return 0;
      }
      if (truncated > 4294967295) {
        return 4294967295;
      }
      return truncated;
    }
    return (v & 4294967295) >>> 0;
  },
  codegenImpl: (ctx, [v]) => ctx.gen.typeInstantiation(u32, v ? [v] : [])
});
var u32 = Object.assign(u32Cast, {
  [$internal]: {},
  type: "u32"
});
var i32Cast = callableSchema({
  name: "i32",
  schema: () => i32,
  argTypes: (arg) => arg ? [arg] : [],
  normalImpl(v) {
    if (v === void 0) {
      return 0;
    }
    if (typeof v === "boolean") {
      return v ? 1 : 0;
    }
    if (!Number.isFinite(v)) {
      throw new FiniteMathAssumptionError(v, i32);
    }
    return v | 0;
  },
  codegenImpl: (ctx, [v]) => ctx.gen.typeInstantiation(i32, v ? [v] : [])
});
var u16 = {
  [$internal]: {},
  type: "u16"
};
var i32 = Object.assign(i32Cast, {
  [$internal]: {},
  type: "i32"
});
var f32Cast = callableSchema({
  name: "f32",
  schema: () => f32,
  argTypes: (arg) => arg ? [arg] : [],
  normalImpl(v) {
    if (v === void 0) {
      return 0;
    }
    if (typeof v === "boolean") {
      return v ? 1 : 0;
    }
    if (!Number.isFinite(v)) {
      throw new FiniteMathAssumptionError(v, f32);
    }
    return Math.fround(v);
  },
  codegenImpl: (ctx, [v]) => ctx.gen.typeInstantiation(f32, v ? [v] : [])
});
var f32 = Object.assign(f32Cast, {
  [$internal]: {},
  type: "f32"
});
var buf32 = new ArrayBuffer(4);
var f32arr = new Float32Array(buf32);
var u32arr = new Uint32Array(buf32);
function toHalfBits(x) {
  f32arr[0] = x;
  const bits = u32arr[0];
  const sign2 = bits >>> 31 & 1;
  let exp3 = bits >>> 23 & 255;
  const mant = bits & 8388607;
  if (exp3 === 255) {
    return sign2 << 15 | 31744 | (mant ? 512 : 0);
  }
  exp3 = exp3 - 127 + 15;
  if (exp3 <= 0) {
    if (exp3 < -10) {
      return sign2 << 15;
    }
    const full = mant | 8388608;
    const shift = 14 - exp3;
    const roundBit2 = full >>> shift - 1 & 1;
    const sticky2 = full & (1 << shift - 1) - 1 ? 1 : 0;
    let half2 = full >>> shift;
    if (roundBit2 & (sticky2 | half2 & 1)) {
      half2 += 1;
    }
    return sign2 << 15 | half2;
  }
  if (exp3 >= 31) {
    return sign2 << 15 | 31744;
  }
  const roundBit = mant >>> 12 & 1;
  const sticky = mant & 4095 ? 1 : 0;
  let half = mant >>> 13;
  if (roundBit & (sticky | half & 1)) {
    half += 1;
  }
  if (half === 1024) {
    half = 0;
    ++exp3;
    if (exp3 >= 31) {
      return sign2 << 15 | 31744;
    }
  }
  return sign2 << 15 | exp3 << 10 | half;
}
function fromHalfBits(h) {
  const sign2 = h & 32768 ? -1 : 1;
  const exp3 = h >> 10 & 31;
  const mant = h & 1023;
  if (exp3 === 0) {
    return mant ? sign2 * mant * 2 ** -24 : sign2 * 0;
  }
  if (exp3 === 31) {
    return mant ? Number.NaN : sign2 === 1 ? Number.POSITIVE_INFINITY : Number.NEGATIVE_INFINITY;
  }
  return sign2 * (1 + mant / 1024) * 2 ** (exp3 - 15);
}
function roundToF16(x) {
  return fromHalfBits(toHalfBits(x));
}
var f16Cast = callableSchema({
  name: "f16",
  schema: () => f16,
  argTypes: (arg) => arg ? [arg] : [],
  normalImpl(v) {
    if (v === void 0) {
      return 0;
    }
    if (typeof v === "boolean") {
      return v ? 1 : 0;
    }
    if (!Number.isFinite(v)) {
      throw new FiniteMathAssumptionError(v, f16);
    }
    return roundToF16(v);
  },
  // TODO: make usage of f16() in GPU mode check for feature availability and throw if not available
  codegenImpl: (ctx, [v]) => ctx.gen.typeInstantiation(f16, v ? [v] : [])
});
var f16 = Object.assign(f16Cast, {
  [$internal]: {},
  type: "f16"
});
var abstractInt = {
  [$internal]: {},
  type: "abstractInt",
  toString() {
    return "abstractInt";
  },
  concretized: i32
};
var abstractFloat = {
  [$internal]: {},
  type: "abstractFloat",
  toString() {
    return "abstractFloat";
  },
  concretized: f32
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/generationHelpers.ts
function numericLiteralToSnippet(value) {
  if (value >= 2 ** 63 || value < -(2 ** 63)) {
    return snip(
      value,
      abstractFloat,
      /* origin */
      "constant",
      /* possibleSideEffects */
      false
    );
  }
  if (Number.isInteger(value)) {
    if (!Number.isSafeInteger(value)) {
      logger.warn(
        "precision-loss",
        `The integer ${value} exceeds the safe integer range and may have lost precision.`
      );
    }
    return snip(
      value,
      abstractInt,
      /* origin */
      "constant",
      /* possibleSideEffects */
      false
    );
  }
  return snip(
    value,
    abstractFloat,
    /* origin */
    "constant",
    /* possibleSideEffects */
    false
  );
}
function concretize(type) {
  if (type.type === "abstractFloat") {
    return f32;
  }
  if (type.type === "abstractInt") {
    return i32;
  }
  return type;
}
function concretizeSnippet(snippet) {
  return withDataType(concretize(snippet.dataType), snippet);
}
function coerceToSnippet(value) {
  if (isSnippet(value)) {
    return value;
  }
  if (isRef(value)) {
    throw new Error("Cannot use refs (d.ref(...)) from the outer scope.");
  }
  const ownSnippet = getOwnSnippet(value);
  if (ownSnippet) {
    return ownSnippet;
  }
  if (isVecInstance(value) || isMatInstance(value)) {
    return snip(
      value,
      WORKAROUND_getSchema(value),
      /* origin */
      "constant",
      /* possibleSideEffects */
      false
    );
  }
  if (typeof value === "number") {
    return numericLiteralToSnippet(value);
  }
  if (typeof value === "boolean") {
    return snip(
      value,
      bool,
      /* origin */
      "constant",
      /* possibleSideEffects */
      false
    );
  }
  return snip(
    value,
    UnknownData,
    /* origin */
    "constant",
    /* possibleSideEffects */
    false
  );
}
var ArrayExpression = class {
  [$internal] = true;
  type;
  elements;
  constructor(type, elements) {
    this.type = type;
    this.elements = elements;
  }
  toString() {
    return "ArrayExpression";
  }
  [$comptimeValueOf]() {
    const values = [];
    for (const elem of this.elements) {
      const known = asComptime(elem);
      if (!known) {
        return { comptime: false };
      }
      values.push(known.value);
    }
    return { comptime: true, value: values };
  }
  [$resolve](ctx) {
    for (const elem of this.elements) {
      if (isStoredInMemory(elem) && !isNaturallyEphemeral(elem.dataType)) {
        const snippetStr = stringifySnippet(elem);
        const snippetType = ctx.resolve(concretize(elem.dataType)).value;
        throw new WgslTypeError(
          `'${snippetStr}' reference cannot be used in an array constructor.
-----
Try '${snippetType}(${snippetStr})' or 'arrayOf(${snippetType}, count)([...])' to copy the value instead.
-----`
        );
      }
    }
    return ctx.gen.typeInstantiation(this.type, this.elements);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/ptr.ts
function ptrFn(inner) {
  return INTERNAL_createPtr("function", inner, "read-write");
}
function ptrPrivate(inner) {
  return INTERNAL_createPtr("private", inner, "read-write");
}
function ptrWorkgroup(inner) {
  return INTERNAL_createPtr("workgroup", inner, "read-write");
}
function ptrStorage(inner, access = "read") {
  return INTERNAL_createPtr("storage", inner, access);
}
function ptrUniform(inner) {
  return INTERNAL_createPtr("uniform", inner, "read");
}
function ptrHandle(inner) {
  return INTERNAL_createPtr("handle", inner, "read");
}
function INTERNAL_createPtr(addressSpace, inner, access, implicit = false) {
  return {
    [$internal]: {},
    type: "ptr",
    addressSpace,
    inner,
    access,
    implicit,
    toString: () => `ptr<${addressSpace}, ${inner}, ${access}>`
  };
}
function createPtrFromOrigin(origin, innerDataType) {
  const ptrParams = originToPtrParams[origin];
  if (ptrParams) {
    return INTERNAL_createPtr(ptrParams.space, innerDataType, ptrParams.access);
  }
  return void 0;
}
function implicitFrom(ptr) {
  return INTERNAL_createPtr(
    ptr.addressSpace,
    ptr.inner,
    ptr.access,
    /* implicit */
    true
  );
}
function explicitFrom(ptr) {
  return INTERNAL_createPtr(
    ptr.addressSpace,
    ptr.inner,
    ptr.access,
    /* implicit */
    false
  );
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/ref.ts
var _ref = (() => {
  const impl2 = ((value) => INTERNAL_createRef(value));
  setName(impl2, "ref");
  impl2.toString = () => "ref";
  impl2[$internal] = true;
  impl2[$gpuCallable] = (ctx, [value]) => {
    if (value.origin === "argument") {
      throw new WgslTypeError(
        `d.ref(${stringifySnippet(value)}) is illegal, cannot take a reference of an argument. Copy the value first, and take a reference of the copy.`
      );
    }
    if (value.origin === "constant-immutable-def" || value.origin === "runtime-immutable-def") {
      const typeStr = ctx.resolve(value.dataType).value;
      throw new WgslTypeError(
        `d.ref(${stringifySnippet(value)}) is illegal, cannot take a reference to a constant.
-----
- Try 'd.ref(${typeStr}(${stringifySnippet(value)}));' instead to create a new referencable value.
-----`
      );
    }
    if (isStoredInMemory(value) && isNaturallyEphemeral(value.dataType)) {
      const typeStr = ctx.resolve(value.dataType).value;
      throw new WgslTypeError(
        `d.ref(${stringifySnippet(value)}) is illegal, cannot take a reference to a scalar value.
-----
- Try 'd.ref(${typeStr}(${stringifySnippet(value)}));' instead to create a new referencable scalar.
-----`
      );
    }
    if (isPtr(value.dataType)) {
      return withDataType(explicitFrom(value.dataType), value);
    }
    if (value.dataType === UnknownData || isVoid(value.dataType)) {
      throw new WgslTypeError(
        `d.ref(${stringifySnippet(value)}) is illegal, cannot determine the WGSL type of '${stringifySnippet(value)}'.`
      );
    }
    const ptrType = createPtrFromOrigin(value.origin, value.dataType) ?? // Values that are not addressable become addressable once stored in a
    // function-scope variable (`const life = d.ref(42)`), so that's the type they get.
    ptrFn(concretize(value.dataType));
    return snip(
      new RefOperator(value, ptrType),
      ptrType,
      /* origin */
      "runtime",
      value.possibleSideEffects
    );
  };
  return impl2;
})();
function isRef(value) {
  return value?.[$internal]?.type === "ref";
}
function INTERNAL_createRef(value) {
  const target = {
    [$internal]: { type: "ref" },
    get $() {
      return value;
    },
    set $(newValue) {
      if (newValue && typeof newValue === "object") {
        for (const key of Object.keys(newValue)) {
          value[key] = newValue[key];
        }
      } else {
        value = newValue;
      }
    }
  };
  if (value === void 0 || value === null) {
    throw new Error("Cannot create a ref from undefined or null");
  }
  if (typeof value === "object") {
    return new Proxy(target, {
      get(target2, prop) {
        if (prop in target2) {
          return target2[prop];
        }
        return value[prop];
      },
      set(_target, prop, propValue) {
        if (prop === $internal) {
          return false;
        }
        if (prop === "$") {
          return Reflect.set(target, prop, propValue);
        }
        return Reflect.set(value, prop, propValue);
      }
    });
  }
  return target;
}
var RefOperator = class {
  [$internal];
  snippet;
  ptrType;
  constructor(snippet, ptrType) {
    this[$internal] = true;
    this.snippet = snippet;
    this.ptrType = ptrType;
  }
  /**
   * Whether `snippet` refers to an existing value in memory. If not (e.g. `d.ref(42)`),
   * the ref has to be stored in a variable (`const life = d.ref(42)`) before it can be used.
   */
  get addressable() {
    return isAddressableOrigin(this.snippet.origin);
  }
  get [$ownSnippet]() {
    return snip(this, this.ptrType, this.snippet.origin, this.snippet.possibleSideEffects);
  }
  toString() {
    return `d.ref(${stringifySnippet(this.snippet)})`;
  }
  [$comptimeValueOf]() {
    return { comptime: false };
  }
  [$resolve]() {
    if (!this.addressable) {
      const valueStr = stringifySnippet(this.snippet);
      throw new WgslTypeError(
        `d.ref(${valueStr}) has to be stored in a variable before use, since '${valueStr}' is not an existing value that can be referenced.
-----
- Try 'const ref = d.ref(${valueStr});', and use 'ref' instead.
-----`
      );
    }
    return snip(
      stitch`(&${this.snippet})`,
      this.ptrType,
      this.snippet.origin,
      this.snippet.possibleSideEffects
    );
  }
};
function derefSnippet(snippet) {
  if (!isPtr(snippet.dataType)) {
    return snippet;
  }
  const innerType = snippet.dataType.inner;
  if (snippet.value instanceof RefOperator) {
    const inner = snippet.value.snippet;
    return snip(stitch`${inner}`, innerType, inner.origin, snippet.possibleSideEffects);
  }
  return snip(stitch`(*${snippet})`, innerType, snippet.origin, snippet.possibleSideEffects);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/vectorImpl.ts
var XYZW = ["x", "y", "z", "w"];
var RGBA = ["r", "g", "b", "a"];
var VecBase = class _VecBase extends Array {
  static {
    for (let e0 = 0; e0 < 4; e0++) {
      for (let e1 = 0; e1 < 4; e1++) {
        for (let e2 = 0; e2 < 4; e2++) {
          for (let e3 = 0; e3 < 4; e3++) {
            const xyzwProp = `${XYZW[e0]}${XYZW[e1]}${XYZW[e2]}${XYZW[e3]}`;
            const rgbaProp = `${RGBA[e0]}${RGBA[e1]}${RGBA[e2]}${RGBA[e3]}`;
            const permutation = (/* @__PURE__ */ new Set([e0, e1, e2, e3])).size === 4;
            const property = {
              get() {
                return new this._Vec4(this[e0], this[e1], this[e2], this[e3]);
              },
              ...permutation ? {
                set(other) {
                  const [v0, v1, v2, v3] = other;
                  this[e0] = v0;
                  this[e1] = v1;
                  this[e2] = v2;
                  this[e3] = v3;
                }
              } : {}
            };
            Object.defineProperty(_VecBase.prototype, xyzwProp, property);
            Object.defineProperty(_VecBase.prototype, rgbaProp, property);
          }
        }
      }
    }
    for (let e0 = 0; e0 < 4; e0++) {
      for (let e1 = 0; e1 < 4; e1++) {
        for (let e2 = 0; e2 < 4; e2++) {
          const xyzwProp = `${XYZW[e0]}${XYZW[e1]}${XYZW[e2]}`;
          const rgbaProp = `${RGBA[e0]}${RGBA[e1]}${RGBA[e2]}`;
          const permutation = (/* @__PURE__ */ new Set([e0, e1, e2])).size === 3;
          const property = {
            get() {
              return new this._Vec3(this[e0], this[e1], this[e2]);
            },
            ...permutation ? {
              set(other) {
                const [v0, v1, v2] = other;
                this[e0] = v0;
                this[e1] = v1;
                this[e2] = v2;
              }
            } : {}
          };
          Object.defineProperty(_VecBase.prototype, xyzwProp, property);
          Object.defineProperty(_VecBase.prototype, rgbaProp, property);
        }
      }
    }
    for (let e0 = 0; e0 < 4; e0++) {
      for (let e1 = 0; e1 < 4; e1++) {
        const xyzwProp = `${XYZW[e0]}${XYZW[e1]}`;
        const rgbaProp = `${RGBA[e0]}${RGBA[e1]}`;
        const permutation = (/* @__PURE__ */ new Set([e0, e1])).size === 2;
        const property = {
          get() {
            return new this._Vec2(this[e0], this[e1]);
          },
          ...permutation ? {
            set(other) {
              const [v0, v1] = other;
              this[e0] = v0;
              this[e1] = v1;
            }
          } : {}
        };
        Object.defineProperty(_VecBase.prototype, xyzwProp, property);
        Object.defineProperty(_VecBase.prototype, rgbaProp, property);
      }
    }
  }
  castElement() {
    return this[$internal].elementSchema;
  }
  [$resolve](ctx) {
    const vecSchema = WORKAROUND_getSchema(this);
    if (this.every((e) => !e)) {
      return ctx.gen.typeInstantiation(vecSchema, []);
    }
    if (this.every((e) => this[0] === e)) {
      return ctx.gen.typeInstantiation(vecSchema, [numericLiteralToSnippet(this[0])]);
    }
    return ctx.gen.typeInstantiation(
      vecSchema,
      this.map((e) => numericLiteralToSnippet(e))
    );
  }
  toString() {
    return `${this.kind}(${this.join(", ")})`;
  }
};
var Vec2 = class extends VecBase {
  e0;
  e1;
  constructor(x, y) {
    super(2);
    this.e0 = this.castElement()(x);
    this.e1 = this.castElement()(y ?? x);
  }
  get 0() {
    return this.e0;
  }
  get 1() {
    return this.e1;
  }
  set 0(value) {
    this.e0 = this.castElement()(value);
  }
  set 1(value) {
    this.e1 = this.castElement()(value);
  }
  get x() {
    return this[0];
  }
  get y() {
    return this[1];
  }
  set x(value) {
    this[0] = this.castElement()(value);
  }
  set y(value) {
    this[1] = this.castElement()(value);
  }
  get r() {
    return this[0];
  }
  get g() {
    return this[1];
  }
  set r(value) {
    this[0] = this.castElement()(value);
  }
  set g(value) {
    this[1] = this.castElement()(value);
  }
};
var Vec3 = class extends VecBase {
  e0;
  e1;
  e2;
  constructor(x, y, z) {
    super(3);
    this.e0 = this.castElement()(x);
    this.e1 = this.castElement()(y ?? x);
    this.e2 = this.castElement()(z ?? x);
  }
  get 0() {
    return this.e0;
  }
  get 1() {
    return this.e1;
  }
  get 2() {
    return this.e2;
  }
  set 0(value) {
    this.e0 = this.castElement()(value);
  }
  set 1(value) {
    this.e1 = this.castElement()(value);
  }
  set 2(value) {
    this.e2 = this.castElement()(value);
  }
  get x() {
    return this[0];
  }
  get y() {
    return this[1];
  }
  get z() {
    return this[2];
  }
  set x(value) {
    this[0] = this.castElement()(value);
  }
  set y(value) {
    this[1] = this.castElement()(value);
  }
  set z(value) {
    this[2] = this.castElement()(value);
  }
  get r() {
    return this[0];
  }
  get g() {
    return this[1];
  }
  get b() {
    return this[2];
  }
  set r(value) {
    this[0] = this.castElement()(value);
  }
  set g(value) {
    this[1] = this.castElement()(value);
  }
  set b(value) {
    this[2] = this.castElement()(value);
  }
};
var Vec4 = class extends VecBase {
  e0;
  e1;
  e2;
  e3;
  constructor(x, y, z, w) {
    super(4);
    this.e0 = this.castElement()(x);
    this.e1 = this.castElement()(y ?? x);
    this.e2 = this.castElement()(z ?? x);
    this.e3 = this.castElement()(w ?? x);
  }
  get 0() {
    return this.e0;
  }
  get 1() {
    return this.e1;
  }
  get 2() {
    return this.e2;
  }
  get 3() {
    return this.e3;
  }
  set 0(value) {
    this.e0 = this.castElement()(value);
  }
  set 1(value) {
    this.e1 = this.castElement()(value);
  }
  set 2(value) {
    this.e2 = this.castElement()(value);
  }
  set 3(value) {
    this.e3 = this.castElement()(value);
  }
  get x() {
    return this[0];
  }
  get y() {
    return this[1];
  }
  get z() {
    return this[2];
  }
  get w() {
    return this[3];
  }
  set x(value) {
    this[0] = value;
  }
  set y(value) {
    this[1] = value;
  }
  set z(value) {
    this[2] = value;
  }
  set w(value) {
    this[3] = value;
  }
  get r() {
    return this[0];
  }
  get g() {
    return this[1];
  }
  get b() {
    return this[2];
  }
  get a() {
    return this[3];
  }
  set r(value) {
    this[0] = value;
  }
  set g(value) {
    this[1] = value;
  }
  set b(value) {
    this[2] = value;
  }
  set a(value) {
    this[3] = value;
  }
};
var Vec2fImpl = class _Vec2fImpl extends Vec2 {
  get [$internal]() {
    return {
      elementSchema: f32
    };
  }
  get kind() {
    return "vec2f";
  }
  get _Vec2() {
    return _Vec2fImpl;
  }
  get _Vec3() {
    return Vec3fImpl;
  }
  get _Vec4() {
    return Vec4fImpl;
  }
};
var Vec2hImpl = class _Vec2hImpl extends Vec2 {
  get [$internal]() {
    return {
      elementSchema: f16
    };
  }
  get kind() {
    return "vec2h";
  }
  get _Vec2() {
    return _Vec2hImpl;
  }
  get _Vec3() {
    return Vec3hImpl;
  }
  get _Vec4() {
    return Vec4hImpl;
  }
};
var Vec2iImpl = class _Vec2iImpl extends Vec2 {
  get [$internal]() {
    return {
      elementSchema: i32
    };
  }
  get kind() {
    return "vec2i";
  }
  get _Vec2() {
    return _Vec2iImpl;
  }
  get _Vec3() {
    return Vec3iImpl;
  }
  get _Vec4() {
    return Vec4iImpl;
  }
};
var Vec2uImpl = class _Vec2uImpl extends Vec2 {
  get [$internal]() {
    return {
      elementSchema: u32
    };
  }
  get kind() {
    return "vec2u";
  }
  get _Vec2() {
    return _Vec2uImpl;
  }
  get _Vec3() {
    return Vec3uImpl;
  }
  get _Vec4() {
    return Vec4uImpl;
  }
};
var Vec2bImpl = class _Vec2bImpl extends Vec2 {
  get [$internal]() {
    return {
      elementSchema: bool
    };
  }
  get kind() {
    return "vec2<bool>";
  }
  get _Vec2() {
    return _Vec2bImpl;
  }
  get _Vec3() {
    return Vec3bImpl;
  }
  get _Vec4() {
    return Vec4bImpl;
  }
};
var Vec3fImpl = class _Vec3fImpl extends Vec3 {
  get [$internal]() {
    return {
      elementSchema: f32
    };
  }
  get kind() {
    return "vec3f";
  }
  get _Vec2() {
    return Vec2fImpl;
  }
  get _Vec3() {
    return _Vec3fImpl;
  }
  get _Vec4() {
    return Vec4fImpl;
  }
};
var Vec3hImpl = class _Vec3hImpl extends Vec3 {
  get [$internal]() {
    return {
      elementSchema: f16
    };
  }
  get kind() {
    return "vec3h";
  }
  get _Vec2() {
    return Vec2hImpl;
  }
  get _Vec3() {
    return _Vec3hImpl;
  }
  get _Vec4() {
    return Vec4hImpl;
  }
};
var Vec3iImpl = class _Vec3iImpl extends Vec3 {
  get [$internal]() {
    return {
      elementSchema: i32
    };
  }
  get kind() {
    return "vec3i";
  }
  get _Vec2() {
    return Vec2iImpl;
  }
  get _Vec3() {
    return _Vec3iImpl;
  }
  get _Vec4() {
    return Vec4iImpl;
  }
};
var Vec3uImpl = class _Vec3uImpl extends Vec3 {
  get [$internal]() {
    return {
      elementSchema: u32
    };
  }
  get kind() {
    return "vec3u";
  }
  get _Vec2() {
    return Vec2uImpl;
  }
  get _Vec3() {
    return _Vec3uImpl;
  }
  get _Vec4() {
    return Vec4uImpl;
  }
};
var Vec3bImpl = class _Vec3bImpl extends Vec3 {
  get [$internal]() {
    return {
      elementSchema: bool
    };
  }
  get kind() {
    return "vec3<bool>";
  }
  get _Vec2() {
    return Vec2bImpl;
  }
  get _Vec3() {
    return _Vec3bImpl;
  }
  get _Vec4() {
    return Vec4bImpl;
  }
};
var Vec4fImpl = class _Vec4fImpl extends Vec4 {
  get [$internal]() {
    return {
      elementSchema: f32
    };
  }
  get kind() {
    return "vec4f";
  }
  get _Vec2() {
    return Vec2fImpl;
  }
  get _Vec3() {
    return Vec3fImpl;
  }
  get _Vec4() {
    return _Vec4fImpl;
  }
};
var Vec4hImpl = class _Vec4hImpl extends Vec4 {
  get [$internal]() {
    return {
      elementSchema: f16
    };
  }
  get kind() {
    return "vec4h";
  }
  get _Vec2() {
    return Vec2hImpl;
  }
  get _Vec3() {
    return Vec3hImpl;
  }
  get _Vec4() {
    return _Vec4hImpl;
  }
};
var Vec4iImpl = class _Vec4iImpl extends Vec4 {
  get [$internal]() {
    return {
      elementSchema: i32
    };
  }
  get kind() {
    return "vec4i";
  }
  get _Vec2() {
    return Vec2iImpl;
  }
  get _Vec3() {
    return Vec3iImpl;
  }
  get _Vec4() {
    return _Vec4iImpl;
  }
};
var Vec4uImpl = class _Vec4uImpl extends Vec4 {
  get [$internal]() {
    return {
      elementSchema: u32
    };
  }
  get kind() {
    return "vec4u";
  }
  get _Vec2() {
    return Vec2uImpl;
  }
  get _Vec3() {
    return Vec3uImpl;
  }
  get _Vec4() {
    return _Vec4uImpl;
  }
};
var Vec4bImpl = class _Vec4bImpl extends Vec4 {
  get [$internal]() {
    return {
      elementSchema: bool
    };
  }
  get kind() {
    return "vec4<bool>";
  }
  get _Vec2() {
    return Vec2bImpl;
  }
  get _Vec3() {
    return Vec3bImpl;
  }
  get _Vec4() {
    return _Vec4bImpl;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/vector.ts
var vec2f = makeVecSchema(Vec2fImpl, f32);
var vec2h = makeVecSchema(Vec2hImpl, f16);
var vec2i = makeVecSchema(Vec2iImpl, i32);
var vec2u = makeVecSchema(Vec2uImpl, u32);
var vec2b = makeVecSchema(Vec2bImpl, bool);
var vec3f = makeVecSchema(Vec3fImpl, f32);
var vec3h = makeVecSchema(Vec3hImpl, f16);
var vec3i = makeVecSchema(Vec3iImpl, i32);
var vec3u = makeVecSchema(Vec3uImpl, u32);
var vec3b = makeVecSchema(Vec3bImpl, bool);
var vec4f = makeVecSchema(Vec4fImpl, f32);
var vec4h = makeVecSchema(Vec4hImpl, f16);
var vec4i = makeVecSchema(Vec4iImpl, i32);
var vec4u = makeVecSchema(Vec4uImpl, u32);
var vec4b = makeVecSchema(Vec4bImpl, bool);
var vecTypeToConstructor = {
  vec2f,
  vec2h,
  vec2i,
  vec2u,
  "vec2<bool>": vec2b,
  vec3f,
  vec3h,
  vec3i,
  vec3u,
  "vec3<bool>": vec3b,
  vec4f,
  vec4h,
  vec4i,
  vec4u,
  "vec4<bool>": vec4b
};
function makeVecSchema(VecImpl, primitive) {
  const { kind: type, length: length2 } = new VecImpl();
  const componentCount = length2;
  const cpuConstruct = (...args) => {
    const values = Array.from({ length: args.length });
    let j = 0;
    for (const arg of args) {
      if (typeof arg === "number" || typeof arg === "boolean") {
        values[j++] = arg;
      } else {
        for (let c = 0; c < arg.length; ++c) {
          values[j++] = arg[c];
        }
      }
    }
    if (values.length <= 1 || values.length === componentCount) {
      return new VecImpl(...values);
    }
    throw new Error(`'${type}' constructor called with invalid number of arguments.`);
  };
  const construct = callableSchema({
    name: type,
    schema: () => schema,
    argTypes: (...args) => args.map((arg) => isVec(arg) ? arg : primitive),
    normalImpl: cpuConstruct,
    codegenImpl: (ctx, args) => ctx.gen.typeInstantiation(schema, args)
  });
  const schema = Object.assign(construct, {
    [$internal]: {},
    type,
    primitive,
    componentCount,
    [$repr]: void 0
  });
  VecImpl.prototype.schema = schema;
  return schema;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/comptime.ts
function comptime(func) {
  const impl2 = ((...args) => {
    return func(...args);
  });
  Object.setPrototypeOf(impl2, ComptimePrototype);
  impl2[$getNameForward] = func;
  Object.defineProperty(impl2, $internal, {
    value: { isComptime: true, func }
  });
  return impl2;
}
var ComptimePrototype = {
  toString() {
    return "comptime";
  },
  $name(label) {
    setName(this[$internal].func, label);
    return this;
  },
  [$gpuCallable](ctx, args) {
    const comptimeArgs = args.map((s) => asComptime(s));
    if (!comptimeArgs.every((s) => s !== void 0)) {
      throw new WgslTypeError(
        `Called comptime function with runtime-known values: ${args.filter((_, idx) => comptimeArgs[idx] === void 0).map((s) => `'${stringifySnippet(s)}'`).join(", ")}`
      );
    }
    ctx.pushMode(new NormalState());
    try {
      return coerceToSnippet(
        this[$internal].func.apply(void 0, comptimeArgs.map((s) => s.value))
      );
    } finally {
      ctx.popMode();
    }
  }
};
Object.setPrototypeOf(ComptimePrototype, Function.prototype);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/vertexFormatData.ts
var TgpuVertexFormatDataImpl = class _TgpuVertexFormatDataImpl {
  type;
  static {
    _TgpuVertexFormatDataImpl.prototype[$internal] = {};
  }
  constructor(type) {
    this.type = type;
  }
  [$gpuCallable](ctx, [v]) {
    return schemaCallWrapperGPU(ctx, formatToWGSLType[this.type], v);
  }
  [$cast](v) {
    return schemaCallWrapper(formatToWGSLType[this.type], v);
  }
};
var formatToWGSLType = {
  uint8: u32,
  uint8x2: vec2u,
  uint8x4: vec4u,
  sint8: i32,
  sint8x2: vec2i,
  sint8x4: vec4i,
  unorm8: f32,
  unorm8x2: vec2f,
  unorm8x4: vec4f,
  snorm8: f32,
  snorm8x2: vec2f,
  snorm8x4: vec4f,
  uint16: u32,
  uint16x2: vec2u,
  uint16x4: vec4u,
  sint16: i32,
  sint16x2: vec2i,
  sint16x4: vec4i,
  unorm16: f32,
  unorm16x2: vec2f,
  unorm16x4: vec4f,
  snorm16: f32,
  snorm16x2: vec2f,
  snorm16x4: vec4f,
  float16: f32,
  float16x2: vec2f,
  float16x4: vec4f,
  float32: f32,
  float32x2: vec2f,
  float32x3: vec3f,
  float32x4: vec4f,
  uint32: u32,
  uint32x2: vec2u,
  uint32x3: vec3u,
  uint32x4: vec4u,
  sint32: i32,
  sint32x2: vec2i,
  sint32x3: vec3i,
  sint32x4: vec4i,
  "unorm10-10-10-2": vec4f,
  "unorm8x4-bgra": vec4f
};
var packedFormats = new Set(Object.keys(formatToWGSLType));
var uint8 = new TgpuVertexFormatDataImpl("uint8");
var uint8x2 = new TgpuVertexFormatDataImpl("uint8x2");
var uint8x4 = new TgpuVertexFormatDataImpl("uint8x4");
var sint8 = new TgpuVertexFormatDataImpl("sint8");
var sint8x2 = new TgpuVertexFormatDataImpl("sint8x2");
var sint8x4 = new TgpuVertexFormatDataImpl("sint8x4");
var unorm8 = new TgpuVertexFormatDataImpl("unorm8");
var unorm8x2 = new TgpuVertexFormatDataImpl("unorm8x2");
var unorm8x4 = new TgpuVertexFormatDataImpl("unorm8x4");
var snorm8 = new TgpuVertexFormatDataImpl("snorm8");
var snorm8x2 = new TgpuVertexFormatDataImpl("snorm8x2");
var snorm8x4 = new TgpuVertexFormatDataImpl("snorm8x4");
var uint16 = new TgpuVertexFormatDataImpl("uint16");
var uint16x2 = new TgpuVertexFormatDataImpl("uint16x2");
var uint16x4 = new TgpuVertexFormatDataImpl("uint16x4");
var sint16 = new TgpuVertexFormatDataImpl("sint16");
var sint16x2 = new TgpuVertexFormatDataImpl("sint16x2");
var sint16x4 = new TgpuVertexFormatDataImpl("sint16x4");
var unorm16 = new TgpuVertexFormatDataImpl("unorm16");
var unorm16x2 = new TgpuVertexFormatDataImpl("unorm16x2");
var unorm16x4 = new TgpuVertexFormatDataImpl("unorm16x4");
var snorm16 = new TgpuVertexFormatDataImpl("snorm16");
var snorm16x2 = new TgpuVertexFormatDataImpl("snorm16x2");
var snorm16x4 = new TgpuVertexFormatDataImpl("snorm16x4");
var float16 = new TgpuVertexFormatDataImpl("float16");
var float16x2 = new TgpuVertexFormatDataImpl("float16x2");
var float16x4 = new TgpuVertexFormatDataImpl("float16x4");
var float32 = new TgpuVertexFormatDataImpl("float32");
var float32x2 = new TgpuVertexFormatDataImpl("float32x2");
var float32x3 = new TgpuVertexFormatDataImpl("float32x3");
var float32x4 = new TgpuVertexFormatDataImpl("float32x4");
var uint32 = new TgpuVertexFormatDataImpl("uint32");
var uint32x2 = new TgpuVertexFormatDataImpl("uint32x2");
var uint32x3 = new TgpuVertexFormatDataImpl("uint32x3");
var uint32x4 = new TgpuVertexFormatDataImpl("uint32x4");
var sint32 = new TgpuVertexFormatDataImpl("sint32");
var sint32x2 = new TgpuVertexFormatDataImpl("sint32x2");
var sint32x3 = new TgpuVertexFormatDataImpl("sint32x3");
var sint32x4 = new TgpuVertexFormatDataImpl("sint32x4");
var unorm10_10_10_2 = new TgpuVertexFormatDataImpl("unorm10-10-10-2");
var unorm8x4_bgra = new TgpuVertexFormatDataImpl("unorm8x4-bgra");
function isPackedData(value) {
  return packedFormats.has(value?.type) && isMarkedInternal(value);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/alignmentOf.ts
var knownAlignmentMap = {
  f32: 4,
  f16: 2,
  i32: 4,
  u32: 4,
  bool: 4,
  u16: 2,
  vec2f: 8,
  vec2h: 4,
  vec2i: 8,
  vec2u: 8,
  "vec2<bool>": 8,
  vec3f: 16,
  vec3h: 8,
  vec3i: 16,
  vec3u: 16,
  "vec3<bool>": 16,
  vec4f: 16,
  vec4h: 8,
  vec4i: 16,
  vec4u: 16,
  "vec4<bool>": 16,
  mat2x2f: 8,
  mat3x3f: 16,
  mat4x4f: 16,
  atomic: 4
};
function computeAlignment(data) {
  const dataType = data?.type;
  const knownAlignment = knownAlignmentMap[dataType];
  if (knownAlignment !== void 0) {
    return knownAlignment;
  }
  if (isWgslStruct(data)) {
    return Object.values(data.propTypes).map(alignmentOf).reduce((a, b) => a > b ? a : b);
  }
  if (isWgslArray(data)) {
    return alignmentOf(data.elementType);
  }
  if (isUnstruct(data) || isDisarray(data)) {
    return customAlignmentOf(data);
  }
  if (isDecorated(data) || isLooseDecorated(data)) {
    return getCustomAlignment(data) ?? alignmentOf(data.inner);
  }
  if (packedFormats.has(dataType)) {
    return 1;
  }
  throw new Error(`Cannot determine alignment of data: ${safeStringify(data)}`);
}
function computeCustomAlignment(data) {
  if (isUnstruct(data) || isWgslStruct(data)) {
    const firstProp = Object.values(data.propTypes)[0];
    return firstProp ? customAlignmentOf(firstProp) : 1;
  }
  if (isDisarray(data)) {
    return customAlignmentOf(data.elementType);
  }
  if (isLooseDecorated(data)) {
    return getCustomAlignment(data) ?? customAlignmentOf(data.inner);
  }
  return getCustomAlignment(data) ?? 1;
}
var cachedAlignments = /* @__PURE__ */ new WeakMap();
var cachedCustomAlignments = /* @__PURE__ */ new WeakMap();
function alignmentOf(data) {
  let alignment = cachedAlignments.get(data);
  if (alignment === void 0) {
    alignment = computeAlignment(data);
    cachedAlignments.set(data, alignment);
  }
  return alignment;
}
function customAlignmentOf(data) {
  let alignment = cachedCustomAlignments.get(data);
  if (alignment === void 0) {
    alignment = computeCustomAlignment(data);
    cachedCustomAlignments.set(data, alignment);
  }
  return alignment;
}
var PUBLIC_alignmentOf = comptime((schema) => alignmentOf(schema));

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/mathUtils.ts
var roundUp = (value, modulo) => {
  const bitMask = modulo - 1;
  const invBitMask = ~bitMask;
  return (value & bitMask) === 0 ? value : (value & invBitMask) + modulo;
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/schemaMemoryLayout.ts
var knownSizesMap = {
  bool: 4,
  f32: 4,
  f16: 2,
  i32: 4,
  u32: 4,
  u16: 2,
  vec2f: 8,
  vec2h: 4,
  vec2i: 8,
  vec2u: 8,
  "vec2<bool>": 8,
  vec3f: 12,
  vec3h: 6,
  vec3i: 12,
  vec3u: 12,
  "vec3<bool>": 12,
  vec4f: 16,
  vec4h: 8,
  vec4i: 16,
  vec4u: 16,
  "vec4<bool>": 16,
  mat2x2f: 16,
  mat3x3f: 48,
  mat4x4f: 64,
  uint8: 1,
  uint8x2: 2,
  uint8x4: 4,
  sint8: 1,
  sint8x2: 2,
  sint8x4: 4,
  unorm8: 1,
  unorm8x2: 2,
  unorm8x4: 4,
  snorm8: 1,
  snorm8x2: 2,
  snorm8x4: 4,
  uint16: 2,
  uint16x2: 4,
  uint16x4: 8,
  sint16: 2,
  sint16x2: 4,
  sint16x4: 8,
  unorm16: 2,
  unorm16x2: 4,
  unorm16x4: 8,
  snorm16: 2,
  snorm16x2: 4,
  snorm16x4: 8,
  float16: 2,
  float16x2: 4,
  float16x4: 8,
  float32: 4,
  float32x2: 8,
  float32x3: 12,
  float32x4: 16,
  uint32: 4,
  uint32x2: 8,
  uint32x3: 12,
  uint32x4: 16,
  sint32: 4,
  sint32x2: 8,
  sint32x3: 12,
  sint32x4: 16,
  "unorm10-10-10-2": 4,
  "unorm8x4-bgra": 4,
  atomic: 4
};
function computeMLOfStruct(struct2) {
  let size2 = 0;
  let longestContiguousPrefix = 0;
  let isContiguous2 = true;
  let prefixEnd = false;
  for (const property of Object.values(struct2.propTypes)) {
    if (Number.isNaN(size2)) {
      throw new Error("Only the last property of a struct can be unbounded");
    }
    const prevSize = size2;
    size2 = roundUp(size2, alignmentOf(property));
    const hasPadding = prevSize !== size2;
    const propLayout = getMemoryLayout(property);
    size2 += propLayout.size;
    if (Number.isNaN(size2) && property.type !== "array") {
      throw new Error("Cannot nest unbounded struct within another struct");
    }
    if (prefixEnd) {
      continue;
    }
    if (!hasPadding && propLayout.isContiguous) {
      longestContiguousPrefix += propLayout.size;
    } else {
      prefixEnd = true;
      isContiguous2 = false;
      if (!hasPadding) {
        longestContiguousPrefix += propLayout.longestContiguousPrefix;
      }
    }
  }
  const trueSize = roundUp(size2, alignmentOf(struct2));
  return {
    isContiguous: size2 === trueSize && isContiguous2,
    size: trueSize,
    longestContiguousPrefix
  };
}
function computeMLOfUnstruct(data) {
  let size2 = 0;
  let longestContiguousPrefix = 0;
  let isContiguous2 = true;
  let prefixEnd = false;
  for (const property of Object.values(data.propTypes)) {
    const alignment = customAlignmentOf(property);
    const prevSize = size2;
    size2 = roundUp(size2, alignment);
    const hasPadding = prevSize !== size2;
    if (hasPadding) {
      isContiguous2 = false;
    }
    const propLayout = getMemoryLayout(property);
    size2 += propLayout.size;
    if (prefixEnd) {
      continue;
    }
    if (!hasPadding && propLayout.isContiguous) {
      longestContiguousPrefix += propLayout.size;
    } else {
      prefixEnd = true;
      isContiguous2 = false;
      if (!hasPadding) {
        longestContiguousPrefix += propLayout.longestContiguousPrefix;
      }
    }
  }
  return {
    isContiguous: isContiguous2,
    size: size2,
    longestContiguousPrefix
  };
}
function computeMLOfWgslArray(data) {
  const elementType = data.elementType;
  const elementMemoryLayout = getMemoryLayout(elementType);
  const elementSize = elementMemoryLayout.size;
  const stride = strideOf(data);
  const hasPadding = stride > elementSize;
  const isContiguous2 = !hasPadding && elementMemoryLayout.isContiguous;
  const size2 = data.elementCount === 0 ? Number.NaN : data.elementCount * stride;
  let longestContiguousPrefix;
  if (isContiguous2) {
    longestContiguousPrefix = size2;
  } else {
    longestContiguousPrefix = elementMemoryLayout.longestContiguousPrefix;
  }
  return { size: size2, isContiguous: isContiguous2, longestContiguousPrefix };
}
function computeMLOfDisarray(data) {
  const elementType = data.elementType;
  const elementMemoryLayout = getMemoryLayout(elementType);
  const elementSize = elementMemoryLayout.size;
  const stride = strideOf(data);
  const hasPadding = stride > elementSize;
  const isContiguous2 = !hasPadding && elementMemoryLayout.isContiguous;
  const size2 = data.elementCount * stride;
  let longestContiguousPrefix;
  if (isContiguous2) {
    longestContiguousPrefix = size2;
  } else {
    longestContiguousPrefix = elementMemoryLayout.longestContiguousPrefix;
  }
  return { size: size2, isContiguous: isContiguous2, longestContiguousPrefix };
}
function getMemoryLayout(data) {
  let layout = cachedLayouts.get(data);
  if (layout === void 0) {
    layout = computeMemoryLayout(data);
    cachedLayouts.set(data, layout);
  }
  return layout;
}
function computeMemoryLayout(data) {
  const knownSize = knownSizesMap[data.type];
  if (knownSize !== void 0) {
    return {
      isContiguous: data.type !== "mat3x3f",
      size: knownSize,
      longestContiguousPrefix: data.type === "mat3x3f" ? 12 : knownSize
    };
  }
  if (isWgslStruct(data)) {
    return computeMLOfStruct(data);
  }
  if (isUnstruct(data)) {
    return computeMLOfUnstruct(data);
  }
  if (isWgslArray(data)) {
    return computeMLOfWgslArray(data);
  }
  if (isDisarray(data)) {
    return computeMLOfDisarray(data);
  }
  if (isDecorated(data) || isLooseDecorated(data)) {
    const size2 = getCustomSize(data);
    const undecoratedLayout = getMemoryLayout(undecorate(data));
    if (size2) {
      const isContiguous2 = size2 === undecoratedLayout.size && undecoratedLayout.isContiguous;
      return {
        isContiguous: isContiguous2,
        size: size2,
        longestContiguousPrefix: undecoratedLayout.longestContiguousPrefix
      };
    }
    return getMemoryLayout(data.inner);
  }
  throw new Error(`Cannot determine memory layout of data: ${data}`);
}
var cachedLayouts = /* @__PURE__ */ new WeakMap();
function strideOf(schema) {
  return roundUp(getMemoryLayout(schema.elementType).size, alignmentOf(schema));
}
function getLayoutInfo(schema, key) {
  return getMemoryLayout(schema)[key];
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/sizeOf.ts
function sizeOf(schema) {
  return getLayoutInfo(schema, "size");
}
var PUBLIC_sizeOf = comptime((schema) => sizeOf(schema));

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/attributes.ts
function withAttribute(attribs, attrib) {
  return [
    attrib,
    ...attribs.filter((existing) => existing.type !== attrib.type)
  ];
}
function attribute(data, attrib) {
  if (isDecorated(data)) {
    return new DecoratedImpl(data.inner, withAttribute(data.attribs, attrib));
  }
  if (isLooseDecorated(data)) {
    return new LooseDecoratedImpl(data.inner, withAttribute(data.attribs, attrib));
  }
  if (isLooseData(data)) {
    return new LooseDecoratedImpl(data, [attrib]);
  }
  return new DecoratedImpl(data, [attrib]);
}
function align(alignment, data) {
  return attribute(data, {
    [$internal]: true,
    type: "@align",
    params: [alignment]
    // oxlint-disable-next-line typescript/no-explicit-any -- tired of lying to types
  });
}
function size(size2, data) {
  return attribute(data, {
    [$internal]: true,
    type: "@size",
    params: [size2]
    // oxlint-disable-next-line typescript/no-explicit-any -- tired of lying to types
  });
}
function location(location2, data) {
  return attribute(data, {
    [$internal]: true,
    type: "@location",
    params: [location2]
    // oxlint-disable-next-line typescript/no-explicit-any -- tired of lying to types
  });
}
function interpolate(interpolationType, data) {
  return attribute(data, {
    [$internal]: true,
    type: "@interpolate",
    params: [interpolationType]
    // oxlint-disable-next-line typescript/no-explicit-any -- tired of lying to types
  });
}
function invariant2(data) {
  if (!isBuiltin(data)) {
    throw new Error(
      "The @invariant attribute must only be applied to the position built-in value."
    );
  }
  const builtinAttrib = isDecorated(data) || isLooseDecorated(data) ? data.attribs.find(isBuiltinAttrib) : void 0;
  if (!builtinAttrib || builtinAttrib.params[0] !== "position") {
    throw new Error(
      "The @invariant attribute must only be applied to the position built-in value."
    );
  }
  return attribute(data, {
    [$internal]: true,
    type: "@invariant",
    params: []
    // oxlint-disable-next-line typescript/no-explicit-any -- tired of lying to types
  });
}
function isBuiltin(value) {
  return (isDecorated(value) || isLooseDecorated(value)) && value.attribs.find(isBuiltinAttrib) !== void 0;
}
function getAttributesString(field) {
  if (!isDecorated(field) && !isLooseDecorated(field)) {
    return "";
  }
  return field.attribs.map((attrib) => {
    if (attrib.params.length === 0) {
      return `${attrib.type} `;
    }
    return `${attrib.type}(${attrib.params.join(", ")}) `;
  }).join("");
}
var BaseDecoratedImpl = class {
  [$internal] = {};
  inner;
  attribs;
  // ---
  constructor(inner, attribs) {
    this.inner = inner;
    this.attribs = attribs;
    const alignAttrib = attribs.find(isAlignAttrib)?.params[0];
    const sizeAttrib = attribs.find(isSizeAttrib)?.params[0];
    if (alignAttrib !== void 0) {
      if (alignAttrib <= 0) {
        throw new Error(`Custom data alignment must be a positive number, got: ${alignAttrib}.`);
      }
      if (Math.log2(alignAttrib) % 1 !== 0) {
        throw new Error(`Alignment has to be a power of 2, got: ${alignAttrib}.`);
      }
      if (isWgslData(this.inner)) {
        if (alignAttrib % alignmentOf(this.inner) !== 0) {
          throw new Error(
            `Custom alignment has to be a multiple of the standard data alignment. Got: ${alignAttrib}, expected multiple of: ${alignmentOf(
              this.inner
            )}.`
          );
        }
      }
    }
    if (sizeAttrib !== void 0) {
      if (sizeAttrib < sizeOf(this.inner)) {
        throw new Error(
          `Custom data size cannot be smaller then the standard data size. Got: ${sizeAttrib}, expected at least: ${sizeOf(
            this.inner
          )}.`
        );
      }
      if (sizeAttrib <= 0) {
        throw new Error(`Custom data size must be a positive number. Got: ${sizeAttrib}.`);
      }
    }
  }
};
var DecoratedImpl = class extends BaseDecoratedImpl {
  [$internal] = {};
  type = "decorated";
  // ---
};
var LooseDecoratedImpl = class extends BaseDecoratedImpl {
  [$internal] = {};
  type = "loose-decorated";
  // ---
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/nameUtils.ts
var bannedTokens = /* @__PURE__ */ new Set([
  // keywords
  "alias",
  "break",
  "case",
  "const",
  "const_assert",
  "continue",
  "continuing",
  "default",
  "diagnostic",
  "discard",
  "else",
  "enable",
  "false",
  "fn",
  "for",
  "if",
  "let",
  "loop",
  "override",
  "requires",
  "return",
  "struct",
  "switch",
  "true",
  "var",
  "while",
  // reserved words
  "NULL",
  "Self",
  "abstract",
  "active",
  "alignas",
  "alignof",
  "as",
  "asm",
  "asm_fragment",
  "async",
  "attribute",
  "auto",
  "await",
  "become",
  "cast",
  "catch",
  "class",
  "co_await",
  "co_return",
  "co_yield",
  "coherent",
  "column_major",
  "common",
  "compile",
  "compile_fragment",
  "concept",
  "const_cast",
  "consteval",
  "constexpr",
  "constinit",
  "crate",
  "debugger",
  "decltype",
  "delete",
  "demote",
  "demote_to_helper",
  "do",
  "dynamic_cast",
  "enum",
  "explicit",
  "export",
  "extends",
  "extern",
  "external",
  "fallthrough",
  "filter",
  "final",
  "finally",
  "friend",
  "from",
  "fxgroup",
  "get",
  "goto",
  "groupshared",
  "highp",
  "impl",
  "implements",
  "import",
  "inline",
  "instanceof",
  "interface",
  "layout",
  "lowp",
  "macro",
  "macro_rules",
  "match",
  "mediump",
  "meta",
  "mod",
  "module",
  "move",
  "mut",
  "mutable",
  "namespace",
  "new",
  "nil",
  "noexcept",
  "noinline",
  "nointerpolation",
  "non_coherent",
  "noncoherent",
  "noperspective",
  "null",
  "nullptr",
  "of",
  "operator",
  "package",
  "packoffset",
  "partition",
  "pass",
  "patch",
  "pixelfragment",
  "precise",
  "precision",
  "premerge",
  "priv",
  "protected",
  "pub",
  "public",
  "readonly",
  "ref",
  "regardless",
  "register",
  "reinterpret_cast",
  "require",
  "resource",
  "restrict",
  "self",
  "set",
  "shared",
  "sizeof",
  "smooth",
  "snorm",
  "static",
  "static_assert",
  "static_cast",
  "std",
  "subroutine",
  "super",
  "target",
  "template",
  "this",
  "thread_local",
  "throw",
  "trait",
  "try",
  "type",
  "typedef",
  "typeid",
  "typename",
  "typeof",
  "union",
  "unless",
  "unorm",
  "unsafe",
  "unsized",
  "use",
  "using",
  "varying",
  "virtual",
  "volatile",
  "wgsl",
  "where",
  "with",
  "writeonly",
  "yield",
  // Keywords that should be reserved
  "sampler",
  "uniform",
  "storage"
]);
var templateEnumerants = /* @__PURE__ */ new Set([
  // address spaces
  "function",
  "private",
  "workgroup",
  "uniform",
  "storage",
  "immediate",
  // access modes
  "read",
  "write",
  "read_write",
  // texel formats
  "rgba8unorm",
  "rgba8snorm",
  "rgba8uint",
  "rgba8sint",
  "rgba16unorm",
  "rgba16snorm",
  "rgba16uint",
  "rgba16sint",
  "rgba16float",
  "rg8unorm",
  "rg8snorm",
  "rg8uint",
  "rg8sint",
  "rg16unorm",
  "rg16snorm",
  "rg16uint",
  "rg16sint",
  "rg16float",
  "r8unorm",
  "r8snorm",
  "r8uint",
  "r8sint",
  "r16unorm",
  "r16snorm",
  "r16uint",
  "r16sint",
  "r16float",
  "r32uint",
  "r32sint",
  "r32float",
  "rg32uint",
  "rg32sint",
  "rg32float",
  "rgba32uint",
  "rgba32sint",
  "rgba32float",
  "bgra8unorm",
  "rgb10a2unorm",
  "rgb10a2uint",
  "rg11b10ufloat"
]);
var builtins = /* @__PURE__ */ new Set([
  // constructors
  "array",
  "bool",
  "f16",
  "f32",
  "i32",
  "u32",
  "mat2x2",
  "mat2x3",
  "mat2x4",
  "mat3x2",
  "mat3x3",
  "mat3x4",
  "mat4x2",
  "mat4x3",
  "mat4x4",
  "vec2",
  "vec3",
  "vec4",
  // bitcast
  "bitcast",
  // logical
  "all",
  "any",
  "select",
  // array
  "arrayLength",
  // numeric
  "abs",
  "acos",
  "acosh",
  "asin",
  "asinh",
  "atan",
  "atanh",
  "atan2",
  "ceil",
  "clamp",
  "cos",
  "cosh",
  "countLeadingZeros",
  "countOneBits",
  "countTrailingZeros",
  "cross",
  "degrees",
  "determinant",
  "distance",
  "dot",
  "dot4U8Packed",
  "dot4I8Packed",
  "exp",
  "exp2",
  "extractBits",
  "faceForward",
  "firstLeadingBit",
  "firstTrailingBit",
  "floor",
  "fma",
  "fract",
  "frexp",
  "insertBits",
  "inverseSqrt",
  "ldexp",
  "length",
  "log",
  "log2",
  "max",
  "min",
  "mix",
  "modf",
  "normalize",
  "pow",
  "quantizeToF16",
  "radians",
  "reflect",
  "refract",
  "reverseBits",
  "round",
  "saturate",
  "sign",
  "sin",
  "sinh",
  "smoothstep",
  "sqrt",
  "step",
  "tan",
  "tanh",
  "transpose",
  "trunc",
  // derivative
  "dpdx",
  "dpdxCoarse",
  "dpdxFine",
  "dpdy",
  "dpdyCoarse",
  "dpdyFine",
  "fwidth",
  "fwidthCoarse",
  "fwidthFine",
  // texture
  "textureDimensions",
  "textureGather",
  "textureGatherCompare",
  "textureLoad",
  "textureNumLayers",
  "textureNumLevels",
  "textureNumSamples",
  "textureSample",
  "textureSampleBias",
  "textureSampleCompare",
  "textureSampleCompareLevel",
  "textureSampleGrad",
  "textureSampleLevel",
  "textureSampleBaseClampToEdge",
  "textureStore",
  // atomic
  "atomicLoad",
  "atomicStore",
  "atomicAdd",
  "atomicSub",
  "atomicMax",
  "atomicMin",
  "atomicAnd",
  "atomicOr",
  "atomicXor",
  "atomicExchange",
  "atomicCompareExchangeWeak",
  // data packing
  "pack4x8snorm",
  "pack4x8unorm",
  "pack4xI8",
  "pack4xU8",
  "pack4xI8Clamp",
  "pack4xU8Clamp",
  "pack2x16snorm",
  "pack2x16unorm",
  "pack2x16float",
  // data unpacking
  "unpack4x8snorm",
  "unpack4x8unorm",
  "unpack4xI8",
  "unpack4xU8",
  "unpack2x16snorm",
  "unpack2x16unorm",
  "unpack2x16float",
  // synchronization
  "storageBarrier",
  "textureBarrier",
  "workgroupBarrier",
  "workgroupUniformLoad",
  // subgroup
  "subgroupAdd",
  "subgroupExclusiveAdd",
  "subgroupInclusiveAdd",
  "subgroupAll",
  "subgroupAnd",
  "subgroupAny",
  "subgroupBallot",
  "subgroupBroadcast",
  "subgroupBroadcastFirst",
  "subgroupElect",
  "subgroupMax",
  "subgroupMin",
  "subgroupMul",
  "subgroupExclusiveMul",
  "subgroupInclusiveMul",
  "subgroupOr",
  "subgroupShuffle",
  "subgroupShuffleDown",
  "subgroupShuffleUp",
  "subgroupShuffleXor",
  "subgroupXor",
  // quad operations
  "quadBroadcast",
  "quadSwapDiagonal",
  "quadSwapX",
  "quadSwapY"
]);
// @__NO_SIDE_EFFECTS__
function sanitizePrimer(primer) {
  if (primer) {
    const base = primer.replaceAll(/\s/g, "_").replaceAll(/[^\w]/g, "");
    if (!(/* @__PURE__ */ validateIdentifier(base)).success) {
      return "item";
    }
    return base;
  }
  return "item";
}
// @__NO_SIDE_EFFECTS__
function validateIdentifier(ident) {
  if (ident === "_" || ident === "") {
    return {
      success: false,
      error: `Identifiers cannot be equal to '' or '_'`
    };
  }
  if (/\s/.test(ident)) {
    return {
      success: false,
      error: `Identifiers cannot contain whitespace.`
    };
  }
  if (ident.startsWith("__")) {
    return {
      success: false,
      error: `Identifiers cannot start with double underscores.`
    };
  }
  if (!/^(([_\p{XID_Start}][\p{XID_Continue}]+)|([\p{XID_Start}]))$/u.test(ident)) {
    return {
      success: false,
      error: `Not compliant with WGSL guidelines.`
    };
  }
  return {
    success: true
  };
}
// @__NO_SIDE_EFFECTS__
function validateProp(ident) {
  const identResult = /* @__PURE__ */ validateIdentifier(ident);
  if (!identResult.success) {
    return identResult;
  }
  if (bannedTokens.has(ident)) {
    return {
      success: false,
      error: `Identifiers cannot start with reserved keywords.`
    };
  }
  return {
    success: true
  };
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/struct.ts
// @__NO_SIDE_EFFECTS__
function struct(props) {
  if (Object.keys(props).length === 0) {
    throw new Error("Cannot create struct schema with no properties.");
  }
  return INTERNAL_createStruct(props, false);
}
// @__NO_SIDE_EFFECTS__
function abstruct(props) {
  return INTERNAL_createStruct(props, true);
}
function INTERNAL_createStruct(props, isAbstruct) {
  Object.keys(props).forEach((key) => {
    const result = validateProp(key);
    if (!result.success) {
      throw new Error(`Invalid property key '${key}'${result.error ? `: ${result.error}` : ""}`);
    }
  });
  const structSchema = (instanceProps) => Object.fromEntries(
    Object.entries(props).map(([key, schema]) => [
      key,
      schemaCallWrapper(schema, instanceProps?.[key])
    ])
  );
  Object.setPrototypeOf(structSchema, WgslStructImpl);
  structSchema.propTypes = props;
  Object.defineProperty(structSchema, $internal, {
    value: {
      isAbstruct
    }
  });
  return structSchema;
}
var WgslStructImpl = {
  type: "struct",
  $name(label) {
    setName(this, label);
    return this;
  },
  toString() {
    return `struct:${getName(this) ?? "<unnamed>"}`;
  },
  get [$gpuCallableStrictSignature]() {
    return { argTypes: [this], returnType: this };
  },
  [$gpuCallable](ctx, args) {
    if (args.length > 1) {
      throw new WgslTypeError("Struct schemas should always be called with at most 1 argument");
    }
    if (!args[0]) {
      return ctx.gen.typeInstantiation(this, []);
    }
    const arg = tryConvertSnippet(ctx, args[0], this);
    return snip(
      ctx.resolveSnippet(arg).value,
      this,
      // A new struct, so not a reference.
      /* origin */
      fallthroughCopyOrigin(arg.origin),
      arg.possibleSideEffects
    );
  }
};
Object.setPrototypeOf(WgslStructImpl, Function.prototype);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/ioSchema.ts
function withLocations(members, locations = {}, autoInterpolateIntegers = false) {
  let nextLocation = 0;
  const usedCustomLocations = /* @__PURE__ */ new Set([
    ...Object.values(locations),
    ...Object.values(members ?? {}).map(getCustomLocation).filter((v) => v !== void 0)
  ]);
  const entries = Object.entries(members ?? {}).map(([key, member]) => {
    const interpolated = autoInterpolateIntegers ? withFlatInterpolationForInteger(member) : member;
    return [key, interpolated];
  }).map(([key, member]) => {
    if (isBuiltin(member)) {
      return [key, member];
    }
    if (getCustomLocation(member) !== void 0) {
      return [key, member];
    }
    if (locations[key] !== void 0) {
      return [key, location(locations[key], member)];
    }
    while (usedCustomLocations.has(nextLocation)) {
      nextLocation++;
    }
    return [key, location(nextLocation++, member)];
  });
  const used = /* @__PURE__ */ new Map();
  entries.forEach(([key, member]) => {
    const location2 = getCustomLocation(member);
    if (location2 !== void 0) {
      if (used.has(location2)) {
        throw new Error(
          `Location '${location2}' is used by multiple keys: '${used.get(location2)}', '${key}'.`
        );
      }
      used.set(location2, key);
    }
  });
  return Object.fromEntries(entries);
}
function separateBuiltins(schema, locations = {}) {
  const positionalArgs = [];
  const dataFields = {};
  for (const [key, type] of Object.entries(schema)) {
    if (isBuiltin(type)) {
      positionalArgs.push({ schemaKey: key, type });
    } else {
      dataFields[key] = type;
    }
  }
  const dataSchema = Object.keys(dataFields).length > 0 ? INTERNAL_createStruct(
    withLocations(dataFields, locations),
    /* isAbstruct */
    false
  ) : void 0;
  return { dataSchema, positionalArgs };
}
function separateAllAsPositional(schema) {
  const withLocs = withLocations(schema);
  const positionalArgs = Object.entries(withLocs).map(([key, type]) => ({ schemaKey: key, type }));
  return { dataSchema: void 0, positionalArgs };
}
function createIoSchema(layout, locations = {}, autoInterpolateIntegers = false) {
  if (isData(layout)) {
    if (isVoid(layout) || isBuiltin(layout)) {
      return layout;
    }
    return getCustomLocation(layout) !== void 0 ? layout : location(0, layout);
  }
  return INTERNAL_createStruct(
    withLocations(layout, locations, autoInterpolateIntegers),
    /* isAbstruct */
    false
  );
}
function needsFlatInterpolation(data) {
  if (isBuiltin(data) || isDecorated(data) && data.attribs.some(isInterpolateAttrib)) {
    return false;
  }
  const inner = isDecorated(data) ? data.inner : data;
  return isInteger(inner) || isIntegerVec(inner);
}
function withFlatInterpolationForInteger(data) {
  return needsFlatInterpolation(data) ? interpolate("flat", data) : data;
}
function assertIntegerVaryingsInterpolated(layout, location2) {
  if (layout === void 0 || isData(layout)) {
    return;
  }
  for (const [key, member] of Object.entries(layout)) {
    if (needsFlatInterpolation(member)) {
      throw new Error(
        `Integer value "${key}" in ${location2} requires flat interpolation. Wrap its schema in d.interpolate('flat', ...) or d.interpolate('flat, either', ...).`
      );
    }
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/autoStruct.ts
var AutoStruct = class _AutoStruct {
  // ---
  /**
   * js key -> data type
   */
  #validProps;
  /**
   * js key -> { prop: 'wgsl key', type: ... }
   * @example '$position' -> { prop: 'position', type: ... }
   */
  #allocated;
  #usedWgslKeys;
  #locations;
  #cachedStruct;
  #typeForExtraProps;
  #autoInterpolateIntegers;
  static {
    _AutoStruct.prototype[$internal] = {};
    _AutoStruct.prototype.type = "auto-struct";
  }
  constructor(validProps, typeForExtraProps, locations, autoInterpolateIntegers = false) {
    this.#validProps = validProps;
    this.#typeForExtraProps = typeForExtraProps;
    this.#allocated = {};
    this.#locations = locations;
    this.#autoInterpolateIntegers = autoInterpolateIntegers;
    this.#usedWgslKeys = /* @__PURE__ */ new Set();
  }
  /**
   * Used for accessing builtins, varying and attributes in code.
   */
  accessProp(key) {
    const dataType = this.#validProps[key] ?? this.#typeForExtraProps;
    if (!dataType) {
      return void 0;
    }
    return this.provideProp(key, dataType);
  }
  /**
   * Used for providing new varyings.
   *
   * @privateRemarks
   * Internally used by `accessProp`.
   */
  provideProp(key, dataType) {
    let alloc = this.#allocated[key];
    if (!alloc) {
      const wgslKey = key.replaceAll("$", "");
      if (this.#usedWgslKeys.has(wgslKey)) {
        throw new Error(
          `Property name '${wgslKey}' causes naming clashes. Choose a different name.`
        );
      }
      const result = validateProp(wgslKey);
      if (!result.success) {
        throw new Error(`Invalid property key '${key}'${result.error ? `: ${result.error}` : ""}`);
      }
      this.#usedWgslKeys.add(wgslKey);
      alloc = { prop: wgslKey, type: dataType };
      this.#allocated[key] = alloc;
    }
    return alloc;
  }
  get completeStruct() {
    if (!this.#cachedStruct) {
      this.#cachedStruct = createIoSchema(
        Object.fromEntries(
          Object.values(this.#allocated).map((alloc) => {
            return [alloc.prop, alloc.type];
          })
        ),
        this.#locations,
        this.#autoInterpolateIntegers
      );
      const ownName = getName(this);
      if (ownName) {
        setName(this.#cachedStruct, ownName);
      }
    }
    return this.#cachedStruct;
  }
  [$resolve](ctx) {
    return ctx.resolve(this.completeStruct);
  }
  toString() {
    return `auto-struct:${getName(this) ?? "<unnamed>"}`;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/entryInputRouter.ts
var EntryInputRouter = class {
  [$internal] = {};
  type = "entry-input-router";
  structArg;
  /** Maps schemaKey → { WGSL arg name, type } */
  positionalArgsMap;
  constructor(structArg, positionalArgs) {
    this.structArg = structArg;
    this.positionalArgsMap = new Map(positionalArgs.map((a) => [a.schemaKey, a.arg]));
  }
  toString() {
    return "entry-input-router";
  }
  accessProp(propName) {
    const positionalEntry = this.positionalArgsMap.get(propName);
    if (positionalEntry) {
      return positionalEntry();
    }
    const structSnippet = this.structArg?.();
    if (structSnippet && isWgslStruct(structSnippet.dataType)) {
      return { target: structSnippet, prop: propName };
    }
    return void 0;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/swizzle.ts
var Swizzle = class {
  [$internal] = true;
  base;
  components;
  dataType;
  /**
   * This origin only applies when swizzle is NOT assigned to.
   * When assigned to, {@link base}'s origin should be checked instead.
   */
  origin;
  constructor(base, components) {
    this.base = base;
    this.components = sanitizeComponents(components);
    this.dataType = getDataType(base, this.components.length);
    this.origin = this.components.length === 1 ? base.origin : base.origin === "constant" || base.origin === "constant-immutable-def" ? "constant" : "runtime";
  }
  toString() {
    return "swizzle";
  }
  [$comptimeValueOf]() {
    const baseComptime = asComptime(this.base);
    if (baseComptime) {
      return {
        comptime: true,
        value: baseComptime.value[this.components]
      };
    }
    return { comptime: false };
  }
  [$resolve](ctx) {
    const comptime2 = this[$comptimeValueOf]();
    if (comptime2.comptime) {
      return ctx.resolveSnippet(
        snip(comptime2.value, this.dataType, this.origin, this.base.possibleSideEffects)
      );
    }
    return ctx.resolveSnippet(
      snip(
        stitch`${this.base}.${this.components}`,
        this.dataType,
        this.origin,
        this.base.possibleSideEffects
      )
    );
  }
};
function sanitizeComponents(components) {
  if (typeof components === "string") {
    if (!isValidSwizzle(components)) {
      throw new Error(`The swizzle '${components}' is invalid.`);
    }
    return components;
  } else {
    const component = "xyzw"[components];
    if (!component) {
      throw new Error(`Cannot index vector with '${components}'.`);
    }
    return component;
  }
}
var swizzleLenToType = {
  f: {
    1: f32,
    2: vec2f,
    3: vec3f,
    4: vec4f
  },
  h: {
    1: f16,
    2: vec2h,
    3: vec3h,
    4: vec4h
  },
  i: {
    1: i32,
    2: vec2i,
    3: vec3i,
    4: vec4i
  },
  u: {
    1: u32,
    2: vec2u,
    3: vec3u,
    4: vec4u
  },
  b: {
    1: bool,
    2: vec2b,
    3: vec3b,
    4: vec4b
  }
};
function getDataType(base, length2) {
  const baseDataType = base.dataType;
  invariant(isVec(baseDataType));
  const swizzleTypeChar = baseDataType.type.includes("bool") ? "b" : baseDataType.type[4];
  return swizzleLenToType[swizzleTypeChar][length2];
}
function isValidSwizzle(prop) {
  return prop.length >= 1 && prop.length <= 4 && /^[xyzw]+$|^[rgba]+$/.test(prop);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/dualImpl.ts
var MissingCpuImplError = class extends Error {
  constructor(message) {
    super(message);
    this.name = this.constructor.name;
  }
};
// @__NO_SIDE_EFFECTS__
function dualImpl(options) {
  const impl2 = ((...args) => {
    if (typeof options.normalImpl === "string") {
      throw new MissingCpuImplError(options.normalImpl);
    }
    return options.normalImpl(...args);
  });
  if (options.name) {
    setName(impl2, options.name);
  }
  impl2.toString = () => options.name ?? "<unknown>";
  Object.defineProperty(impl2, $gpuCallableStrictSignature, {
    get() {
      return typeof options.signature !== "function" ? options.signature : void 0;
    }
  });
  impl2[$gpuCallable] = (ctx, args) => {
    const { argTypes, returnType } = typeof options.signature === "function" ? options.signature(
      ...args.map((s) => {
        if (isPtr(s.dataType) && s.dataType.implicit) {
          return s.dataType.inner;
        }
        return s.dataType;
      })
    ) : options.signature;
    const converted = args.map((s, idx) => {
      const argType = argTypes[idx];
      if (!argType) {
        throw new Error("Function called with invalid arguments");
      }
      return tryConvertSnippet(ctx, s, argType, !options.ignoreImplicitCastWarning);
    });
    if (!options.noComptime && typeof options.normalImpl === "function") {
      const comptimeArgs = converted.map((s) => asComptime(s));
      if (comptimeArgs.every((s) => s !== void 0)) {
        ctx.pushMode(new NormalState());
        try {
          return snip(
            options.normalImpl(...comptimeArgs.map((s) => s.value)),
            returnType,
            // Functions give up ownership of their return value
            /* origin */
            "constant",
            options.sideEffects
          );
        } catch (e) {
          if (!(e instanceof MissingCpuImplError)) {
            throw e;
          }
        } finally {
          ctx.popMode("normal");
        }
      }
    }
    const possibleSideEffects = options.sideEffects || args.some((a) => a.possibleSideEffects);
    const concreteReturnType = concretize(returnType);
    return snip(
      options.codegenImpl(ctx, converted, concreteReturnType),
      concreteReturnType,
      // Functions give up ownership of their return value
      /* origin */
      "runtime",
      possibleSideEffects
    );
  };
  return impl2;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/matrix.ts
var MatBase = class {
};
function createMatSchema(options) {
  const construct = callableSchema({
    name: options.type,
    schema: () => schema,
    normalImpl: (...args) => {
      const elements = [];
      for (const arg of args) {
        if (isMatInstance(arg)) {
          for (const column of arg.columns) {
            for (const elem of column) {
              elements.push(elem);
            }
          }
        } else if (typeof arg === "number") {
          elements.push(arg);
        } else {
          for (let i = 0; i < arg.length; ++i) {
            elements.push(arg[i]);
          }
        }
      }
      if (elements.length !== 0 && elements.length !== options.columns * options.rows) {
        throw new Error(`'${options.type}' constructor called with invalid number of arguments.`);
      }
      for (let i = elements.length; i < options.columns * options.rows; ++i) {
        elements.push(0);
      }
      return new options.MatImpl(...elements);
    },
    argTypes: (...args) => args.map((arg) => isVec(arg) || isMat(arg) ? arg : f32),
    codegenImpl: (ctx, args) => ctx.gen.typeInstantiation(schema, args)
  });
  const schema = Object.assign(construct, {
    [$internal]: {},
    type: options.type,
    primitive: f32,
    identity: identityFunctions[options.columns],
    translation: options.columns === 4 ? translation4 : void 0,
    scaling: options.columns === 4 ? scaling4 : void 0,
    rotationX: options.columns === 4 ? rotationX4 : void 0,
    rotationY: options.columns === 4 ? rotationY4 : void 0,
    rotationZ: options.columns === 4 ? rotationZ4 : void 0
  });
  options.MatImpl.prototype.schema = schema;
  return schema;
}
var VALID_MAT2x2_ELEMENTS = [0, 1, 2, 3];
var mat2x2Impl = class extends MatBase {
  [$internal] = true;
  columns;
  length = 4;
  constructor(...elements) {
    super();
    this.columns = [
      this.makeColumn(elements[0], elements[1]),
      this.makeColumn(elements[2], elements[3])
    ];
  }
  get 0() {
    return this.columns[0].x;
  }
  get 1() {
    return this.columns[0].y;
  }
  get 2() {
    return this.columns[1].x;
  }
  get 3() {
    return this.columns[1].y;
  }
  set 0(value) {
    this.columns[0].x = value;
  }
  set 1(value) {
    this.columns[0].y = value;
  }
  set 2(value) {
    this.columns[1].x = value;
  }
  set 3(value) {
    this.columns[1].y = value;
  }
  *[Symbol.iterator]() {
    yield this[0];
    yield this[1];
    yield this[2];
    yield this[3];
  }
  [$resolve](ctx) {
    return ctx.gen.typeInstantiation(
      mat2x2f,
      // oxlint-disable-next-line typescript-eslint(no-non-null-assertion)
      VALID_MAT2x2_ELEMENTS.map((i) => numericLiteralToSnippet(this[i]))
    );
  }
  toString() {
    return `${this.kind}(${VALID_MAT2x2_ELEMENTS.map((i) => this[i]).join(", ")})`;
  }
};
var mat2x2fImpl = class extends mat2x2Impl {
  kind = "mat2x2f";
  makeColumn(e0, e1) {
    return vec2f(e0, e1);
  }
};
var VALID_MAT3x3_ELEMENTS = [0, 1, 2, 4, 5, 6, 8, 9, 10];
var mat3x3Impl = class extends MatBase {
  [$internal] = true;
  columns;
  length = 12;
  constructor(...elements) {
    super();
    this.columns = [
      this.makeColumn(elements[0], elements[1], elements[2]),
      this.makeColumn(elements[3], elements[4], elements[5]),
      this.makeColumn(elements[6], elements[7], elements[8])
    ];
  }
  get 0() {
    return this.columns[0].x;
  }
  get 1() {
    return this.columns[0].y;
  }
  get 2() {
    return this.columns[0].z;
  }
  get 3() {
    return 0;
  }
  get 4() {
    return this.columns[1].x;
  }
  get 5() {
    return this.columns[1].y;
  }
  get 6() {
    return this.columns[1].z;
  }
  get 7() {
    return 0;
  }
  get 8() {
    return this.columns[2].x;
  }
  get 9() {
    return this.columns[2].y;
  }
  get 10() {
    return this.columns[2].z;
  }
  get 11() {
    return 0;
  }
  set 0(value) {
    this.columns[0].x = value;
  }
  set 1(value) {
    this.columns[0].y = value;
  }
  set 2(value) {
    this.columns[0].z = value;
  }
  set 3(_) {
  }
  set 4(value) {
    this.columns[1].x = value;
  }
  set 5(value) {
    this.columns[1].y = value;
  }
  set 6(value) {
    this.columns[1].z = value;
  }
  set 7(_) {
  }
  set 8(value) {
    this.columns[2].x = value;
  }
  set 9(value) {
    this.columns[2].y = value;
  }
  set 10(value) {
    this.columns[2].z = value;
  }
  set 11(_) {
  }
  *[Symbol.iterator]() {
    for (let i = 0; i < 12; i++) {
      yield this[i];
    }
  }
  [$resolve](ctx) {
    return ctx.gen.typeInstantiation(
      mat3x3f,
      // oxlint-disable-next-line typescript-eslint(no-non-null-assertion)
      VALID_MAT3x3_ELEMENTS.map((i) => numericLiteralToSnippet(this[i]))
    );
  }
  toString() {
    return `${this.kind}(${VALID_MAT3x3_ELEMENTS.map((i) => this[i]).join(", ")})`;
  }
};
var mat3x3fImpl = class extends mat3x3Impl {
  kind = "mat3x3f";
  makeColumn(x, y, z) {
    return vec3f(x, y, z);
  }
};
var VALID_MAT4x4_ELEMENTS = Array.from({ length: 16 }, (_, i) => i);
var mat4x4Impl = class extends MatBase {
  [$internal] = true;
  columns;
  constructor(...elements) {
    super();
    this.columns = [
      this.makeColumn(
        elements[0],
        elements[1],
        elements[2],
        elements[3]
      ),
      this.makeColumn(
        elements[4],
        elements[5],
        elements[6],
        elements[7]
      ),
      this.makeColumn(
        elements[8],
        elements[9],
        elements[10],
        elements[11]
      ),
      this.makeColumn(
        elements[12],
        elements[13],
        elements[14],
        elements[15]
      )
    ];
  }
  length = 16;
  get 0() {
    return this.columns[0].x;
  }
  get 1() {
    return this.columns[0].y;
  }
  get 2() {
    return this.columns[0].z;
  }
  get 3() {
    return this.columns[0].w;
  }
  get 4() {
    return this.columns[1].x;
  }
  get 5() {
    return this.columns[1].y;
  }
  get 6() {
    return this.columns[1].z;
  }
  get 7() {
    return this.columns[1].w;
  }
  get 8() {
    return this.columns[2].x;
  }
  get 9() {
    return this.columns[2].y;
  }
  get 10() {
    return this.columns[2].z;
  }
  get 11() {
    return this.columns[2].w;
  }
  get 12() {
    return this.columns[3].x;
  }
  get 13() {
    return this.columns[3].y;
  }
  get 14() {
    return this.columns[3].z;
  }
  get 15() {
    return this.columns[3].w;
  }
  set 0(value) {
    this.columns[0].x = value;
  }
  set 1(value) {
    this.columns[0].y = value;
  }
  set 2(value) {
    this.columns[0].z = value;
  }
  set 3(value) {
    this.columns[0].w = value;
  }
  set 4(value) {
    this.columns[1].x = value;
  }
  set 5(value) {
    this.columns[1].y = value;
  }
  set 6(value) {
    this.columns[1].z = value;
  }
  set 7(value) {
    this.columns[1].w = value;
  }
  set 8(value) {
    this.columns[2].x = value;
  }
  set 9(value) {
    this.columns[2].y = value;
  }
  set 10(value) {
    this.columns[2].z = value;
  }
  set 11(value) {
    this.columns[2].w = value;
  }
  set 12(value) {
    this.columns[3].x = value;
  }
  set 13(value) {
    this.columns[3].y = value;
  }
  set 14(value) {
    this.columns[3].z = value;
  }
  set 15(value) {
    this.columns[3].w = value;
  }
  *[Symbol.iterator]() {
    for (let i = 0; i < 16; i++) {
      yield this[i];
    }
  }
  [$resolve](ctx) {
    return ctx.gen.typeInstantiation(
      mat4x4f,
      // oxlint-disable-next-line typescript-eslint(no-non-null-assertion)
      VALID_MAT4x4_ELEMENTS.map((i) => numericLiteralToSnippet(this[i]))
    );
  }
  toString() {
    return `${this.kind}(${VALID_MAT4x4_ELEMENTS.map((i) => this[i]).join(", ")})`;
  }
};
var mat4x4fImpl = class extends mat4x4Impl {
  kind = "mat4x4f";
  makeColumn(x, y, z, w) {
    return vec4f(x, y, z, w);
  }
};
var identity2 = comptime(() => mat2x2f(1, 0, 0, 1)).$name("identity2");
var identity3 = comptime(() => mat3x3f(1, 0, 0, 0, 1, 0, 0, 0, 1)).$name("identity3");
var identity4 = comptime(
  () => mat4x4f(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)
).$name("identity4");
var identityFunctions = {
  2: identity2,
  3: identity3,
  4: identity4
};
var translation4 = dualImpl({
  name: "translation4",
  normalImpl: (vector) => (
    // oxfmt-ignore
    mat4x4f(
      1,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      1,
      0,
      vector.x,
      vector.y,
      vector.z,
      1
    )
  ),
  get signature() {
    return { argTypes: [vec3f], returnType: mat4x4f };
  },
  codegenImpl: (_ctx, [v]) => stitch`mat4x4f(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, ${v}.x, ${v}.y, ${v}.z, 1)`,
  sideEffects: false
});
var scaling4 = dualImpl({
  name: "scaling4",
  normalImpl: (vector) => (
    // oxfmt-ignore
    mat4x4f(
      vector.x,
      0,
      0,
      0,
      0,
      vector.y,
      0,
      0,
      0,
      0,
      vector.z,
      0,
      0,
      0,
      0,
      1
    )
  ),
  get signature() {
    return { argTypes: [vec3f], returnType: mat4x4f };
  },
  codegenImpl: (_ctx, [v]) => stitch`mat4x4f(${v}.x, 0, 0, 0, 0, ${v}.y, 0, 0, 0, 0, ${v}.z, 0, 0, 0, 0, 1)`,
  sideEffects: false
});
var rotationX4 = dualImpl({
  name: "rotationX4",
  normalImpl: (a) => (
    // oxfmt-ignore
    mat4x4f(
      1,
      0,
      0,
      0,
      0,
      Math.cos(a),
      Math.sin(a),
      0,
      0,
      -Math.sin(a),
      Math.cos(a),
      0,
      0,
      0,
      0,
      1
    )
  ),
  get signature() {
    return { argTypes: [f32], returnType: mat4x4f };
  },
  codegenImpl: (_ctx, [a]) => stitch`mat4x4f(1, 0, 0, 0, 0, cos(${a}), sin(${a}), 0, 0, -sin(${a}), cos(${a}), 0, 0, 0, 0, 1)`,
  sideEffects: false
});
var rotationY4 = dualImpl({
  name: "rotationY4",
  normalImpl: (a) => (
    // oxfmt-ignore
    mat4x4f(
      Math.cos(a),
      0,
      -Math.sin(a),
      0,
      0,
      1,
      0,
      0,
      Math.sin(a),
      0,
      Math.cos(a),
      0,
      0,
      0,
      0,
      1
    )
  ),
  get signature() {
    return { argTypes: [f32], returnType: mat4x4f };
  },
  codegenImpl: (_ctx, [a]) => stitch`mat4x4f(cos(${a}), 0, -sin(${a}), 0, 0, 1, 0, 0, sin(${a}), 0, cos(${a}), 0, 0, 0, 0, 1)`,
  sideEffects: false
});
var rotationZ4 = dualImpl({
  name: "rotationZ4",
  normalImpl: (a) => (
    // oxfmt-ignore
    mat4x4f(
      Math.cos(a),
      Math.sin(a),
      0,
      0,
      -Math.sin(a),
      Math.cos(a),
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      1
    )
  ),
  get signature() {
    return { argTypes: [f32], returnType: mat4x4f };
  },
  codegenImpl: (_ctx, [a]) => stitch`mat4x4f(cos(${a}), sin(${a}), 0, 0, -sin(${a}), cos(${a}), 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)`,
  sideEffects: false
});
var mat2x2f = createMatSchema({
  type: "mat2x2f",
  rows: 2,
  columns: 2,
  MatImpl: mat2x2fImpl
});
var mat3x3f = createMatSchema({
  type: "mat3x3f",
  rows: 3,
  columns: 3,
  MatImpl: mat3x3fImpl
});
var mat4x4f = createMatSchema({
  type: "mat4x4f",
  rows: 4,
  columns: 4,
  MatImpl: mat4x4fImpl
});
function matToArray(mat) {
  if (mat.kind === "mat3x3f") {
    return [mat[0], mat[1], mat[2], mat[4], mat[5], mat[6], mat[8], mat[9], mat[10]];
  }
  return Array.from({ length: mat.length }).map((_, idx) => mat[idx]);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/numberOps.ts
var smoothstepScalar = (edge0, edge1, x) => {
  if (edge0 === edge1) {
    return 0;
  }
  const t = clampScalar((x - edge0) / (edge1 - edge0), 0, 1);
  return t * t * (3 - 2 * t);
};
var clampScalar = (value, low, high) => Math.min(Math.max(low, value), high);
var buf322 = new ArrayBuffer(4);
var f32arr2 = new Float32Array(buf322);
var u32arr2 = new Uint32Array(buf322);
var i32arr = new Int32Array(buf322);
function bitcastU32toF32Impl(n) {
  u32arr2[0] = n;
  return f32arr2[0];
}
function bitcastU32toI32Impl(n) {
  u32arr2[0] = n;
  return i32arr[0];
}
function bitcastF32toU32Impl(n) {
  f32arr2[0] = n;
  return u32arr2[0];
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/vectorOps.ts
var lengthVec2 = (v) => Math.sqrt(v.x ** 2 + v.y ** 2);
var lengthVec3 = (v) => Math.sqrt(v.x ** 2 + v.y ** 2 + v.z ** 2);
var lengthVec4 = (v) => Math.sqrt(v.x ** 2 + v.y ** 2 + v.z ** 2 + v.w ** 2);
var dotVec2 = (lhs, rhs) => lhs.x * rhs.x + lhs.y * rhs.y;
var dotVec3 = (lhs, rhs) => lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z;
var dotVec4 = (lhs, rhs) => lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z + lhs.w * rhs.w;
var binaryComponentWise2u = (op) => (a, b) => vec2u(op(a.x, b.x), op(a.y, b.y));
var binaryComponentWise3u = (op) => (a, b) => vec3u(op(a.x, b.x), op(a.y, b.y), op(a.z, b.z));
var binaryComponentWise4u = (op) => (a, b) => vec4u(op(a.x, b.x), op(a.y, b.y), op(a.z, b.z), op(a.w, b.w));
var binaryComponentWise2i2u = (op) => (a, b) => vec2i(op(a.x, b.x), op(a.y, b.y));
var binaryComponentWise3i3u = (op) => (a, b) => vec3i(op(a.x, b.x), op(a.y, b.y), op(a.z, b.z));
var binaryComponentWise4i4u = (op) => (a, b) => vec4i(op(a.x, b.x), op(a.y, b.y), op(a.z, b.z), op(a.w, b.w));
var VectorOps = {
  all: {
    "vec2<bool>": (e) => e.x && e.y,
    "vec3<bool>": (e) => e.x && e.y && e.z,
    "vec4<bool>": (e) => e.x && e.y && e.z && e.w
  },
  length: {
    vec2f: lengthVec2,
    vec2h: lengthVec2,
    vec3f: lengthVec3,
    vec3h: lengthVec3,
    vec4f: lengthVec4,
    vec4h: lengthVec4
  },
  mulMxM: {
    mat2x2f: (a, b) => {
      const a_ = a.columns;
      const b_ = b.columns;
      return mat2x2f(
        a_[0].x * b_[0].x + a_[1].x * b_[0].y,
        a_[0].y * b_[0].x + a_[1].y * b_[0].y,
        a_[0].x * b_[1].x + a_[1].x * b_[1].y,
        a_[0].y * b_[1].x + a_[1].y * b_[1].y
      );
    },
    mat3x3f: (a, b) => {
      const a_ = a.columns;
      const b_ = b.columns;
      return mat3x3f(
        a_[0].x * b_[0].x + a_[1].x * b_[0].y + a_[2].x * b_[0].z,
        a_[0].y * b_[0].x + a_[1].y * b_[0].y + a_[2].y * b_[0].z,
        a_[0].z * b_[0].x + a_[1].z * b_[0].y + a_[2].z * b_[0].z,
        a_[0].x * b_[1].x + a_[1].x * b_[1].y + a_[2].x * b_[1].z,
        a_[0].y * b_[1].x + a_[1].y * b_[1].y + a_[2].y * b_[1].z,
        a_[0].z * b_[1].x + a_[1].z * b_[1].y + a_[2].z * b_[1].z,
        a_[0].x * b_[2].x + a_[1].x * b_[2].y + a_[2].x * b_[2].z,
        a_[0].y * b_[2].x + a_[1].y * b_[2].y + a_[2].y * b_[2].z,
        a_[0].z * b_[2].x + a_[1].z * b_[2].y + a_[2].z * b_[2].z
      );
    },
    mat4x4f: (a, b) => {
      const a_ = a.columns;
      const b_ = b.columns;
      return mat4x4f(
        a_[0].x * b_[0].x + a_[1].x * b_[0].y + a_[2].x * b_[0].z + a_[3].x * b_[0].w,
        a_[0].y * b_[0].x + a_[1].y * b_[0].y + a_[2].y * b_[0].z + a_[3].y * b_[0].w,
        a_[0].z * b_[0].x + a_[1].z * b_[0].y + a_[2].z * b_[0].z + a_[3].z * b_[0].w,
        a_[0].w * b_[0].x + a_[1].w * b_[0].y + a_[2].w * b_[0].z + a_[3].w * b_[0].w,
        a_[0].x * b_[1].x + a_[1].x * b_[1].y + a_[2].x * b_[1].z + a_[3].x * b_[1].w,
        a_[0].y * b_[1].x + a_[1].y * b_[1].y + a_[2].y * b_[1].z + a_[3].y * b_[1].w,
        a_[0].z * b_[1].x + a_[1].z * b_[1].y + a_[2].z * b_[1].z + a_[3].z * b_[1].w,
        a_[0].w * b_[1].x + a_[1].w * b_[1].y + a_[2].w * b_[1].z + a_[3].w * b_[1].w,
        a_[0].x * b_[2].x + a_[1].x * b_[2].y + a_[2].x * b_[2].z + a_[3].x * b_[2].w,
        a_[0].y * b_[2].x + a_[1].y * b_[2].y + a_[2].y * b_[2].z + a_[3].y * b_[2].w,
        a_[0].z * b_[2].x + a_[1].z * b_[2].y + a_[2].z * b_[2].z + a_[3].z * b_[2].w,
        a_[0].w * b_[2].x + a_[1].w * b_[2].y + a_[2].w * b_[2].z + a_[3].w * b_[2].w,
        a_[0].x * b_[3].x + a_[1].x * b_[3].y + a_[2].x * b_[3].z + a_[3].x * b_[3].w,
        a_[0].y * b_[3].x + a_[1].y * b_[3].y + a_[2].y * b_[3].z + a_[3].y * b_[3].w,
        a_[0].z * b_[3].x + a_[1].z * b_[3].y + a_[2].z * b_[3].z + a_[3].z * b_[3].w,
        a_[0].w * b_[3].x + a_[1].w * b_[3].y + a_[2].w * b_[3].z + a_[3].w * b_[3].w
      );
    }
  },
  mulMxV: {
    mat2x2f: (m, v) => {
      const m_ = m.columns;
      return vec2f(m_[0].x * v.x + m_[1].x * v.y, m_[0].y * v.x + m_[1].y * v.y);
    },
    mat3x3f: (m, v) => {
      const m_ = m.columns;
      return vec3f(
        m_[0].x * v.x + m_[1].x * v.y + m_[2].x * v.z,
        m_[0].y * v.x + m_[1].y * v.y + m_[2].y * v.z,
        m_[0].z * v.x + m_[1].z * v.y + m_[2].z * v.z
      );
    },
    mat4x4f: (m, v) => {
      const m_ = m.columns;
      return vec4f(
        m_[0].x * v.x + m_[1].x * v.y + m_[2].x * v.z + m_[3].x * v.w,
        m_[0].y * v.x + m_[1].y * v.y + m_[2].y * v.z + m_[3].y * v.w,
        m_[0].z * v.x + m_[1].z * v.y + m_[2].z * v.z + m_[3].z * v.w,
        m_[0].w * v.x + m_[1].w * v.y + m_[2].w * v.z + m_[3].w * v.w
      );
    }
  },
  mulVxM: {
    mat2x2f: (v, m) => {
      const m_ = m.columns;
      return vec2f(v.x * m_[0].x + v.y * m_[0].y, v.x * m_[1].x + v.y * m_[1].y);
    },
    mat3x3f: (v, m) => {
      const m_ = m.columns;
      return vec3f(
        v.x * m_[0].x + v.y * m_[0].y + v.z * m_[0].z,
        v.x * m_[1].x + v.y * m_[1].y + v.z * m_[1].z,
        v.x * m_[2].x + v.y * m_[2].y + v.z * m_[2].z
      );
    },
    mat4x4f: (v, m) => {
      const m_ = m.columns;
      return vec4f(
        v.x * m_[0].x + v.y * m_[0].y + v.z * m_[0].z + v.w * m_[0].w,
        v.x * m_[1].x + v.y * m_[1].y + v.z * m_[1].z + v.w * m_[1].w,
        v.x * m_[2].x + v.y * m_[2].y + v.z * m_[2].z + v.w * m_[2].w,
        v.x * m_[3].x + v.y * m_[3].y + v.z * m_[3].z + v.w * m_[3].w
      );
    }
  },
  dot: {
    vec2f: dotVec2,
    vec2h: dotVec2,
    vec2i: dotVec2,
    vec2u: dotVec2,
    vec3f: dotVec3,
    vec3h: dotVec3,
    vec3i: dotVec3,
    vec3u: dotVec3,
    vec4f: dotVec4,
    vec4h: dotVec4,
    vec4i: dotVec4,
    vec4u: dotVec4
  },
  cross: {
    vec3f: (a, b) => {
      return vec3f(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
    },
    vec3h: (a, b) => {
      return vec3h(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
    }
  },
  bitShiftLeft: {
    vec2i: binaryComponentWise2i2u((a, b) => a << b),
    vec2u: binaryComponentWise2u((a, b) => a << b),
    vec3i: binaryComponentWise3i3u((a, b) => a << b),
    vec3u: binaryComponentWise3u((a, b) => a << b),
    vec4i: binaryComponentWise4i4u((a, b) => a << b),
    vec4u: binaryComponentWise4u((a, b) => a << b)
  },
  bitShiftRight: {
    vec2i: binaryComponentWise2i2u((a, b) => a >> b),
    vec2u: binaryComponentWise2u((a, b) => a >>> b),
    vec3i: binaryComponentWise3i3u((a, b) => a >> b),
    vec3u: binaryComponentWise3u((a, b) => a >>> b),
    vec4i: binaryComponentWise4i4u((a, b) => a >> b),
    vec4u: binaryComponentWise4u((a, b) => a >>> b)
  },
  bitcastU32toF32: {
    vec2u: (n) => vec2f(bitcastU32toF32Impl(n.x), bitcastU32toF32Impl(n.y)),
    vec3u: (n) => vec3f(bitcastU32toF32Impl(n.x), bitcastU32toF32Impl(n.y), bitcastU32toF32Impl(n.z)),
    vec4u: (n) => vec4f(
      bitcastU32toF32Impl(n.x),
      bitcastU32toF32Impl(n.y),
      bitcastU32toF32Impl(n.z),
      bitcastU32toF32Impl(n.w)
    )
  },
  bitcastU32toI32: {
    vec2u: (n) => vec2i(bitcastU32toI32Impl(n.x), bitcastU32toI32Impl(n.y)),
    vec3u: (n) => vec3i(bitcastU32toI32Impl(n.x), bitcastU32toI32Impl(n.y), bitcastU32toI32Impl(n.z)),
    vec4u: (n) => vec4i(
      bitcastU32toI32Impl(n.x),
      bitcastU32toI32Impl(n.y),
      bitcastU32toI32Impl(n.z),
      bitcastU32toI32Impl(n.w)
    )
  },
  bitcastF32toU32: {
    vec2f: (n) => vec2u(bitcastF32toU32Impl(n.x), bitcastF32toU32Impl(n.y)),
    vec3f: (n) => vec3u(bitcastF32toU32Impl(n.x), bitcastF32toU32Impl(n.y), bitcastF32toU32Impl(n.z)),
    vec4f: (n) => vec4u(
      bitcastF32toU32Impl(n.x),
      bitcastF32toU32Impl(n.y),
      bitcastF32toU32Impl(n.z),
      bitcastF32toU32Impl(n.w)
    )
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/generalizeFn.ts
var booleanFor = {
  vec2f: vec2b,
  vec2h: vec2b,
  vec2i: vec2b,
  vec2u: vec2b,
  "vec2<bool>": vec2b,
  vec3f: vec3b,
  vec3h: vec3b,
  vec3i: vec3b,
  vec3u: vec3b,
  "vec3<bool>": vec3b,
  vec4f: vec4b,
  vec4h: vec4b,
  vec4i: vec4b,
  vec4u: vec4b,
  "vec4<bool>": vec4b
};
var constructorFor = {
  ...vecTypeToConstructor,
  mat2x2f,
  mat3x3f,
  mat4x4f
};
function getConstructorFor(mode, kind) {
  const map2 = mode === "boolean" ? booleanFor : constructorFor;
  if (kind in map2) {
    return map2[kind];
  }
  throw new Error(`No corresponding vector/matrix type for '${kind}' kind in '${mode}' mode.`);
}
function makeIterable(item) {
  if (item.kind.startsWith("vec")) {
    return item;
  }
  return item.columns.flat();
}
function applyArgs(fn2, args, mode) {
  const kinds = args.map(kindOf);
  if (kinds.every((type) => type === "boolean" || type === "number")) {
    return fn2(...args);
  }
  const kind = kinds[0];
  invariant(kind, `Expected kind of the first argument to be present.`);
  const constructor = getConstructorFor(mode, kind);
  const iterableArgs = args.map(makeIterable);
  const length2 = iterableArgs[0]?.length;
  invariant(length2 !== void 0, `Expected constructor to have at least one argument.`);
  const constructorArgs = Array.from({ length: length2 }, (_, i) => {
    const args2 = iterableArgs.map((arg) => arg[i]);
    return fn2(...args2);
  });
  return constructor(...constructorArgs);
}
function generalizeFn(fn2, args) {
  return applyArgs(fn2, args, "first");
}
function generalizeBoolFn(fn2, args) {
  return applyArgs(fn2, args, "boolean");
}
function kindOf(v) {
  if (typeof v === "number") {
    return "number";
  }
  if (typeof v === "boolean") {
    return "boolean";
  }
  return v.kind;
}
var i32Kind = /* @__PURE__ */ new Set(["number", "vec2i", "vec3i", "vec4i"]);
var u32Kind = /* @__PURE__ */ new Set(["number", "vec2u", "vec3u", "vec4u"]);
var f32Kind = /* @__PURE__ */ new Set(["number", "vec2f", "vec3f", "vec4f"]);
var f16Kind = /* @__PURE__ */ new Set(["number", "vec2h", "vec3h", "vec4h"]);
var matrixKind = /* @__PURE__ */ new Set(["mat2x2f", "mat3x3f", "mat4x4f"]);
var booleanKind = /* @__PURE__ */ new Set([
  "boolean",
  "vec2<bool>",
  "vec3<bool>",
  "vec4<bool>"
]);
var floatKind = /* @__PURE__ */ new Set([...f32Kind, ...f16Kind]);
var signedKind = /* @__PURE__ */ new Set([...i32Kind, ...f32Kind, ...f16Kind]);
var numericKind = /* @__PURE__ */ new Set([...signedKind, ...u32Kind]);
var numericOrBooleanKind = /* @__PURE__ */ new Set([...numericKind, ...booleanKind]);
var numericOrMatrixKind = /* @__PURE__ */ new Set([...numericKind, ...matrixKind]);
var crossKind = /* @__PURE__ */ new Set(["vec3f", "vec3h"]);
function assertKind(v, valid, excludeScalar = false) {
  if (!isVecInstance(v) && Array.isArray(v)) {
    v.forEach((item) => assertKind(item, valid, excludeScalar));
    return;
  }
  const kind = kindOf(v);
  if (!valid.has(kind)) {
    throw new WgslTypeError(
      `Unsupported signature. Expected one of '${[...valid].join(", ")}', got '${kind}'.`
    );
  }
  if (excludeScalar && (kind === "number" || kind === "boolean")) {
    throw new WgslTypeError(
      `Unsupported signature. Expected kind to not be scalar, got '${kind}'.`
    );
  }
}
function assertEqualKinds(...values) {
  const kinds = new Set(values.map(kindOf));
  if (kinds.size !== 1) {
    throw new WgslTypeError(
      `Unsupported signature. Expected the following kinds to be equal: '${[...kinds].join(", ")}'.`
    );
  }
}
function upCast(args) {
  const [lhs, rhs] = args;
  if (typeof lhs === "number" && isVecInstance(rhs)) {
    const schema = constructorFor[rhs.kind];
    return [schema(lhs), rhs];
  } else if (isVecInstance(lhs) && typeof rhs === "number") {
    const schema = constructorFor[lhs.kind];
    return [lhs, schema(rhs)];
  }
  return [lhs, rhs];
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/operators.ts
var getPrimitive = (t) => "primitive" in t ? t.primitive : t;
var makeBinarySignature = (opts) => (lhs, rhs) => {
  const { restrict } = opts ?? {};
  const fail = (msg) => {
    if (restrict) {
      throw new SignatureNotSupportedError([lhs, rhs], restrict);
    }
    throw new Error(`Cannot apply operator to ${lhs.type} and ${rhs.type}: ${msg}`);
  };
  if (opts?.noMat && (isMat(lhs) || isMat(rhs))) {
    return fail("matrices not supported");
  }
  const lhsC = isVec(lhs) || isMat(lhs);
  const rhsC = isVec(rhs) || isMat(rhs);
  if (!lhsC && !rhsC) {
    const unified2 = unify([lhs, rhs], restrict);
    if (!unified2) return fail("incompatible scalar types");
    return { argTypes: unified2, returnType: unified2[0] };
  }
  if (lhsC && rhsC) {
    if (opts?.matVecProduct && isVec(lhs) !== isVec(rhs)) {
      return { argTypes: [lhs, rhs], returnType: isVec(lhs) ? lhs : rhs };
    }
    if (lhs.type !== rhs.type) return fail("operands must have the same type");
    return { argTypes: [lhs, rhs], returnType: lhs };
  }
  const [scalar, composite] = lhsC ? [rhs, lhs] : [lhs, rhs];
  const unified = unify([scalar], [getPrimitive(composite)]);
  if (!unified) {
    return fail(`scalar not convertible to ${getPrimitive(composite).type}`);
  }
  return {
    argTypes: lhsC ? [lhs, unified[0]] : [unified[0], rhs],
    returnType: composite
  };
};
var binaryArithmeticSignature = makeBinarySignature();
var binaryMulSignature = makeBinarySignature({ matVecProduct: true });
var binaryDivSignature = makeBinarySignature({
  noMat: true,
  restrict: [f32, f16, abstractFloat]
});
function cpuAdd(lhs, rhs) {
  assertKind([lhs, rhs], numericOrMatrixKind);
  if (isMatInstance(lhs) !== isMatInstance(rhs)) {
    throw new WgslTypeError("There is no matrix/non-matrix addition or subtraction in WGSL.");
  }
  if (typeof lhs === "number" === (typeof rhs === "number")) {
    assertEqualKinds(lhs, rhs);
  }
  return generalizeFn((a, b) => a + b, upCast([lhs, rhs]));
}
var add2 = dualImpl({
  name: "add",
  signature: binaryArithmeticSignature,
  normalImpl: cpuAdd,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "+", rhs),
  sideEffects: false
});
function cpuSub(lhs, rhs) {
  return cpuAdd(lhs, cpuMul(-1, rhs));
}
var sub2 = dualImpl({
  name: "sub",
  signature: binaryArithmeticSignature,
  normalImpl: cpuSub,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "-", rhs),
  sideEffects: false
});
function cpuMul(lhs, rhs) {
  assertKind([lhs, rhs], numericOrMatrixKind);
  if (typeof lhs === "number" && typeof rhs === "number") {
    return lhs * rhs;
  }
  if (typeof lhs === "number" && (isVecInstance(rhs) || isMatInstance(rhs))) {
    return generalizeFn((e) => lhs * e, [rhs]);
  }
  if ((isVecInstance(lhs) || isMatInstance(lhs)) && typeof rhs === "number") {
    return generalizeFn((e) => e * rhs, [lhs]);
  }
  if (isVecInstance(lhs) && isVecInstance(rhs)) {
    assertEqualKinds(lhs, rhs);
    return generalizeFn((a, b) => a * b, [lhs, rhs]);
  }
  if (isFloat32VecInstance(lhs) && isMatInstance(rhs)) {
    if (lhs.length !== rhs.columns.length) {
      throw new WgslTypeError(
        `Unsupported signature. Kind '${kindOf(lhs)}' cannot be multiplied by '${kindOf(rhs)}'.`
      );
    }
    return VectorOps.mulVxM[rhs.kind](lhs, rhs);
  }
  if (isMatInstance(lhs) && isFloat32VecInstance(rhs)) {
    if (lhs.columns.length !== rhs.length) {
      throw new WgslTypeError(
        `Unsupported signature. Kind '${kindOf(lhs)}' cannot be multiplied by '${kindOf(rhs)}'.`
      );
    }
    return VectorOps.mulMxV[lhs.kind](lhs, rhs);
  }
  if (isMatInstance(lhs) && isMatInstance(rhs)) {
    assertEqualKinds(lhs, rhs);
    return VectorOps.mulMxM[lhs.kind](lhs, rhs);
  }
  throw new WgslTypeError(
    `Unsupported signature. Kind '${kindOf(lhs)}' cannot be multiplied by '${kindOf(rhs)}'.`
  );
}
var mul2 = dualImpl({
  name: "mul",
  signature: binaryMulSignature,
  normalImpl: cpuMul,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "*", rhs),
  sideEffects: false
});
function cpuDiv(lhs, rhs) {
  assertKind([lhs, rhs], numericKind);
  const cast = upCast([lhs, rhs]);
  assertEqualKinds(...cast);
  return generalizeFn((a, b) => a / b, cast);
}
var div2 = dualImpl({
  name: "div",
  signature: binaryDivSignature,
  normalImpl: cpuDiv,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "/", rhs),
  ignoreImplicitCastWarning: true,
  sideEffects: false
});
var mod2 = dualImpl({
  name: "mod",
  signature: binaryDivSignature,
  normalImpl: ((a, b) => {
    assertKind([a, b], numericKind);
    const cast = upCast([a, b]);
    assertEqualKinds(...cast);
    return generalizeFn((a2, b2) => a2 % b2, cast);
  }),
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "%", rhs),
  sideEffects: false
});
function cpuNeg(value) {
  assertKind(value, signedKind);
  return generalizeFn((value2) => -value2, [value]);
}
var neg = dualImpl({
  name: "neg",
  signature: (arg) => {
    if (getPrimitive(arg) === u32) {
      throw new WgslTypeError(
        `Unsupported signature. Unary operator - cannot be applied to argument of kind '${arg.type}'.`
      );
    }
    return {
      argTypes: [arg],
      returnType: arg
    };
  },
  normalImpl: cpuNeg,
  codegenImpl: (_ctx, [arg]) => stitch`-(${arg})`,
  sideEffects: false
});
var intVecToUnsignedVec = {
  vec2i: vec2u,
  vec2u,
  vec3i: vec3u,
  vec3u,
  vec4i: vec4u,
  vec4u
};
var bitShiftSignature = (lhs, rhs) => {
  const lhsUnified = unify([lhs], [vec2i, vec3i, vec4i, vec2u, vec3u, vec4u])?.[0];
  if (!lhsUnified || !isVec(lhsUnified)) {
    throw new SignatureNotSupportedError([lhs], [vec2i, vec3i, vec4i, vec2u, vec3u, vec4u]);
  }
  const cc = lhsUnified.componentCount;
  const vecU = cc === 2 ? vec2u : cc === 3 ? vec3u : vec4u;
  const rhsUnified = unify([rhs], [u32, vecU])?.[0];
  if (!rhsUnified) {
    throw new SignatureNotSupportedError([rhs], [u32, vecU]);
  }
  return {
    argTypes: [lhsUnified, rhsUnified],
    returnType: lhsUnified
  };
};
function cpuBitShiftLeft(lhs, rhs) {
  if (isInteger32VecInstance(lhs) && isUint32VecInstance(rhs) && lhs.length == rhs.length) {
    return VectorOps.bitShiftLeft[lhs.kind](lhs, rhs);
  }
  if (isInteger32VecInstance(lhs) && typeof rhs === "number") {
    const rhsVec = intVecToUnsignedVec[lhs.kind](rhs);
    return VectorOps.bitShiftLeft[lhs.kind](lhs, rhsVec);
  }
  throw new Error(
    "'bitShiftLeft' called with invalid arguments, expected: left-hand side to be an integer vector, right-hand side to be a number or unsigned integer vector of the same arity as the left-hand side."
  );
}
var bitShiftLeft = dualImpl({
  name: "bitShiftLeft",
  signature: bitShiftSignature,
  normalImpl: cpuBitShiftLeft,
  codegenImpl: (ctx, [lhs, rhs]) => {
    if (isVec(lhs.dataType) && !isVec(rhs.dataType)) {
      const cc = lhs.dataType.componentCount;
      const schema = cc === 2 ? vec2u : cc === 3 ? vec3u : vec4u;
      return ctx.gen.emitBinaryOp(lhs, "<<", ctx.gen.typeInstantiation(schema, [rhs]));
    }
    return ctx.gen.emitBinaryOp(lhs, "<<", rhs);
  },
  sideEffects: false
});
function cpuBitShiftRight(lhs, rhs) {
  if (isInteger32VecInstance(lhs) && isUint32VecInstance(rhs) && lhs.length == rhs.length) {
    return VectorOps.bitShiftRight[lhs.kind](lhs, rhs);
  }
  if (isInteger32VecInstance(lhs) && typeof rhs === "number") {
    const rhsVec = intVecToUnsignedVec[lhs.kind](rhs);
    return VectorOps.bitShiftRight[lhs.kind](lhs, rhsVec);
  }
  throw new Error(
    "'bitShiftRight' called with invalid arguments, expected: left-hand side to be an integer vector, right-hand side to be a number or unsigned integer vector of the same arity as the left-hand side."
  );
}
var bitShiftRight = dualImpl({
  name: "bitShiftRight",
  signature: bitShiftSignature,
  normalImpl: cpuBitShiftRight,
  codegenImpl: (ctx, [lhs, rhs]) => {
    if (isVec(lhs.dataType) && !isVec(rhs.dataType)) {
      const cc = lhs.dataType.componentCount;
      const schema = cc === 2 ? vec2u : cc === 3 ? vec3u : vec4u;
      return ctx.gen.emitBinaryOp(lhs, ">>", ctx.gen.typeInstantiation(schema, [rhs]));
    }
    return ctx.gen.emitBinaryOp(lhs, ">>", rhs);
  },
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/infixDispatch.ts
var infixOperators = {
  add: add2,
  sub: sub2,
  mul: mul2,
  div: div2,
  mod: mod2,
  bitShiftLeft,
  bitShiftRight
};
var InfixDispatch = class {
  lhs;
  operator;
  constructor(lhs, operator) {
    this.lhs = lhs;
    this.operator = operator;
  }
  [$comptimeValueOf]() {
    const known = isSnippet(this.lhs) ? asComptime(this.lhs) : { value: this.lhs };
    if (!known) {
      return { comptime: false };
    }
    const lhs = known.value;
    const operator = this.operator;
    return { comptime: true, value: (rhs) => operator(lhs, rhs) };
  }
};
function isInfixDispatch(o) {
  return o instanceof InfixDispatch;
}
function assignInfixOperator(base, operator, operatorSymbol) {
  const opImpl = infixOperators[operator];
  Object.defineProperty(base.prototype, operatorSymbol, { value: opImpl });
  function jsInfixDispatchFor(arg) {
    return opImpl(this, arg);
  }
  Object.defineProperty(base.prototype, operator, {
    get() {
      if (inCodegenMode()) {
        return new InfixDispatch(this, opImpl);
      }
      return jsInfixDispatchFor;
    }
  });
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/accessProp.ts
var infixKinds = [
  "vec2f",
  "vec3f",
  "vec4f",
  "vec2h",
  "vec3h",
  "vec4h",
  "vec2i",
  "vec3i",
  "vec4i",
  "vec2u",
  "vec3u",
  "vec4u",
  "mat2x2f",
  "mat3x3f",
  "mat4x4f"
];
function accessProp(target, propName) {
  if (infixKinds.includes(target.dataType.type) && propName in infixOperators) {
    const operator = infixOperators[propName];
    return snip(
      new InfixDispatch(target, operator),
      UnknownData,
      /* origin */
      target.origin,
      target.possibleSideEffects
    );
  }
  if (isWgslArray(target.dataType) && propName === "length") {
    if (target.dataType.elementCount === 0) {
      return snip(
        stitch`arrayLength(&${target})`,
        u32,
        /* origin */
        "runtime",
        target.possibleSideEffects
      );
    }
    return numericLiteralToSnippet(target.dataType.elementCount);
  }
  if (isMat(target.dataType) && propName === "columns") {
    return snip(
      new MatrixColumnsAccess(target),
      UnknownData,
      /* origin */
      target.origin,
      target.possibleSideEffects
    );
  }
  if (isWgslStruct(target.dataType) || isUnstruct(target.dataType)) {
    return accessStructProp(target, propName);
  }
  if (target.dataType instanceof AutoStruct) {
    const result = target.dataType.accessProp(propName);
    if (!result) {
      return void 0;
    }
    return snip(
      stitch`${target}.${result.prop}`,
      result.type,
      "argument",
      target.possibleSideEffects
    );
  }
  if (target.dataType instanceof EntryInputRouter) {
    const result = target.dataType.accessProp(propName);
    if (isSnippet(result)) {
      return result;
    }
    if (result) {
      return accessProp(result.target, result.prop);
    }
    return void 0;
  }
  if (isPtr(target.dataType)) {
    const derefed = derefSnippet(target);
    if (propName === "$") {
      return derefed;
    }
    return accessProp(derefed, propName);
  }
  if (isVec(target.dataType)) {
    if (propName === "kind") {
      return snip(
        target.dataType.type,
        UnknownData,
        "constant",
        /* possibleSideEffects */
        false
      );
    }
  }
  if (isVec(target.dataType) && isValidSwizzle(propName)) {
    const swizzle = new Swizzle(target, propName);
    return snip(swizzle, swizzle.dataType, swizzle.origin, target.possibleSideEffects);
  }
  const knownTarget = asComptime(target);
  if (knownTarget) {
    const prop = knownTarget.value[propName];
    if (isNamable(prop) && getName(prop) === void 0) {
      setName(prop, propName);
    }
    return coerceToSnippet(prop);
  }
  return void 0;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/accessIndex.ts
var indexableTypeToResult = {
  mat2x2f: vec2f,
  mat3x3f: vec3f,
  mat4x4f: vec4f
};
function deriveIndexAccessOrigin(targetOrigin, indexOrigin) {
  if (targetOrigin === "constant-immutable-def") {
    return indexOrigin === "constant" || indexOrigin === "constant-immutable-def" ? "constant-immutable-def" : "runtime-immutable-def";
  }
  if (targetOrigin === "constant") {
    return indexOrigin === "constant" || indexOrigin === "constant-immutable-def" ? "constant" : "runtime";
  }
  return targetOrigin;
}
function accessIndex(target, indexArg) {
  const index = typeof indexArg === "number" ? coerceToSnippet(indexArg) : indexArg;
  const knownIndex = asComptime(index);
  const possibleSideEffects = target.possibleSideEffects || index.possibleSideEffects;
  if (isWgslArray(target.dataType) || isDisarray(target.dataType)) {
    const elementType = target.dataType.elementType;
    if (target.value instanceof ArrayExpression && knownIndex) {
      return target.value.elements[knownIndex.value];
    }
    const origin = deriveIndexAccessOrigin(target.origin, index.origin);
    const knownTarget2 = knownIndex && asComptime(target);
    return snip(
      knownTarget2 && knownIndex ? (
        // oxlint-disable-next-line typescript/no-explicit-any -- it's fine, it's there
        knownTarget2.value[knownIndex.value]
      ) : stitch`${target}[${index}]`,
      elementType,
      /* origin */
      origin,
      possibleSideEffects
    );
  }
  if (isVec(target.dataType)) {
    const comptimeIndex = knownIndex?.value;
    if (typeof comptimeIndex === "number" || typeof comptimeIndex === "string") {
      const swizzle = new Swizzle(target, comptimeIndex);
      return snip(swizzle, swizzle.dataType, swizzle.origin, possibleSideEffects);
    }
    return snip(
      stitch`${target}[${index}]`,
      target.dataType.primitive,
      deriveIndexAccessOrigin(target.origin, index.origin),
      possibleSideEffects
    );
  }
  if (isPtr(target.dataType)) {
    return accessIndex(derefSnippet(target), index);
  }
  if (target.value instanceof MatrixColumnsAccess) {
    const propType = indexableTypeToResult[target.value.matrix.dataType.type];
    return snip(
      stitch`${target.value.matrix}[${index}]`,
      propType,
      deriveIndexAccessOrigin(target.origin, index.origin),
      possibleSideEffects
    );
  }
  if (target.dataType.type in indexableTypeToResult) {
    throw new Error(
      "The only way of accessing matrix elements in TypeGPU functions is through the 'columns' property."
    );
  }
  const knownTarget = knownIndex && asComptime(target);
  if (knownTarget && knownIndex) {
    return coerceToSnippet(
      // oxlint-disable-next-line typescript/no-explicit-any -- we're inspecting the value, and it could be any value
      knownTarget.value[knownIndex.value]
    );
  }
  if (typeof knownIndex?.value === "string") {
    return accessProp(target, knownIndex.value);
  }
  return void 0;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/valueProxyUtils.ts
var valueProxyHandler = {
  get(target, prop) {
    if (prop in target) {
      return Reflect.get(target, prop);
    }
    if (prop === "toString" || prop === Symbol.toStringTag || prop === Symbol.toPrimitive) {
      return () => target.toString();
    }
    if (typeof prop === "symbol") {
      return void 0;
    }
    const targetSnippet = getOwnSnippet(target);
    const index = Number(prop);
    if (!Number.isNaN(index)) {
      const accessed2 = accessIndex(targetSnippet, index);
      if (!accessed2) {
        return void 0;
      }
      return new Proxy(
        {
          [$internal]: true,
          [$resolve]: (ctx) => ctx.resolveSnippet(accessed2),
          [$ownSnippet]: accessed2,
          [$comptimeValueOf]: runtimeOnly,
          toString: () => `${String(target)}[${prop}]`
        },
        valueProxyHandler
      );
    }
    const accessed = accessProp(targetSnippet, String(prop));
    if (!accessed) {
      return void 0;
    }
    return new Proxy(
      {
        [$internal]: true,
        [$resolve]: (ctx) => ctx.resolveSnippet(accessed),
        [$ownSnippet]: accessed,
        [$comptimeValueOf]: runtimeOnly,
        toString: () => `${String(target)}.${prop}`
      },
      valueProxyHandler
    );
  }
};
function getGpuValueRecursively(value) {
  let unwrapped = value;
  while (true) {
    const gpuValue = getGPUValue(unwrapped);
    if (!gpuValue) {
      break;
    }
    unwrapped = gpuValue;
  }
  return unwrapped;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/makeDereferenceable.ts
function makeDereferenceable(value, options) {
  Object.defineProperty(value, $gpuValueOf, {
    get() {
      if ("get" in options.codegenMode) {
        return options.codegenMode.get.apply(this);
      }
      const resource = this;
      return new Proxy(
        {
          [$internal]: true,
          get [$ownSnippet]() {
            if (!("getBaseSnippet" in options.codegenMode)) {
              throw new Error(`Expected 'getBaseSnippet' to be defined.`);
            }
            return options.codegenMode.getBaseSnippet.apply(resource, [this]);
          },
          [$comptimeValueOf]: runtimeOnly,
          [$resolve]: (ctx) => ctx.resolve(resource),
          toString: () => `${resource.toString()}.$`
        },
        valueProxyHandler
      );
    }
  });
  Object.defineProperty(value, "$", {
    get() {
      const mode = getExecMode();
      if (mode.type === "codegen") {
        return this[$gpuValueOf];
      }
      if (mode.type === "simulate") {
        if (options.simulateMode?.get) {
          return options.simulateMode.get.apply(this, [mode]);
        }
        return options.normalMode.get.apply(this);
      }
      if (mode.type === "normal") {
        return options.normalMode.get.apply(this);
      }
      return assertExhaustive2(mode, "makeDereferenceable.ts#$ (get)");
    },
    set(value2) {
      const mode = getExecMode();
      if (mode.type === "normal") {
        if (!options.normalMode.set) {
          throw new Error(`'${this.toString()}' cannot be set in normal mode`);
        }
        options.normalMode.set.apply(this, [value2]);
        return;
      }
      if (mode.type === "simulate") {
        if (options.simulateMode?.set) {
          options.simulateMode.set.apply(this, [mode, value2]);
        } else if (options.normalMode.set) {
          options.normalMode.set.apply(this, [value2]);
        } else {
          throw new Error(`'${this.toString()}' cannot be set in simulate mode`);
        }
        return;
      }
      if (mode.type === "codegen") {
        throw new Error("Unreachable makeDerefenceable.ts#$ (set)");
      }
      return assertExhaustive2(mode, "makeDereferenceable.ts#$ (set)");
    }
  });
  return value;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/makeResolvable.ts
function makeResolvable(value, options) {
  if (!isMarkedInternal(value)) {
    Object.defineProperty(value, $internal, {
      value: true,
      writable: true
    });
  }
  Object.defineProperty(value, "toString", {
    value() {
      return options.asString.apply(this);
    }
  });
  Object.defineProperty(value, $resolve, {
    value(ctx) {
      return options.resolve.apply(this, [ctx]);
    }
  });
  return value;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/constant/tgpuConstant.ts
function constant(dataType, value) {
  if (!isData(dataType)) {
    if (!Array.isArray(value)) {
      throw new Error(
        `Expected an array value for a partially-applied array schema, but received: ${typeof value}.`
      );
    }
    return new TgpuConstImpl(dataType(value.length), value);
  }
  return new TgpuConstImpl(dataType, value);
}
function deepFreeze(object) {
  const propNames = Reflect.ownKeys(object);
  for (const name of propNames) {
    const value = object[name];
    if (value && typeof value === "object" || typeof value === "function") {
      deepFreeze(value);
    }
  }
  return Object.freeze(object);
}
var TgpuConstImpl = class _TgpuConstImpl {
  [$soul];
  static {
    _TgpuConstImpl.prototype[$internal] = {};
    _TgpuConstImpl.prototype.resourceType = "const";
    makeDereferenceable(
      makeResolvable(_TgpuConstImpl.prototype, {
        asString() {
          return `const:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          return ctx.gen.declareGlobalConst({
            id,
            dataType: this.dataType,
            init: snip(this[$soul].value, this.dataType, "constant")
          });
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this.dataType,
              "constant-immutable-def",
              /* possibleSideEffects */
              false
            );
          }
        },
        normalMode: {
          get() {
            return this[$soul].value;
          }
        }
      }
    );
  }
  constructor(dataType, value) {
    this[$soul] = {
      type: "const",
      dataType,
      value: value && typeof value === "object" ? deepFreeze(value) : value,
      label: void 0
    };
  }
  get dataType() {
    return this[$soul].dataType;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/texture.ts
function textureDescriptorToSchema(desc) {
  if ("multisampled" in desc) {
    if (desc.multisampled) {
      if (desc.dimension === "2d") {
        return textureMultisampled2d(desc.sampleType);
      }
      throw new Error(`Multisampled textures only support '2d' dimension, got '${desc.dimension}'`);
    }
    switch (desc.dimension) {
      case "1d":
        return texture1d(desc.sampleType);
      case "2d":
        return texture2d(desc.sampleType);
      case "2d-array":
        return texture2dArray(desc.sampleType);
      case "3d":
        return texture3d(desc.sampleType);
      case "cube":
        return textureCube(desc.sampleType);
      case "cube-array":
        return textureCubeArray(desc.sampleType);
      default:
        throw new Error(
          // @ts-expect-error
          `Unsupported texture dimension: '${desc.dimension}'`
        );
    }
  }
  if (!("access" in desc)) {
    throw new Error("Descriptor is neither a sampled nor a storage texture");
  }
  switch (desc.dimension) {
    case "1d":
      return textureStorage1d(desc.format, desc.access);
    case "2d":
      return textureStorage2d(desc.format, desc.access);
    case "2d-array":
      return textureStorage2dArray(desc.format, desc.access);
    case "3d":
      return textureStorage3d(desc.format, desc.access);
    default:
      throw new Error(
        // @ts-expect-error
        `Unsupported storage texture dimension: '${desc.dimension}'`
      );
  }
}
function createTexture(type, props) {
  const isDepth = type.startsWith("texture_depth");
  const sampleTypes = isDepth ? ["depth", "float", "unfilterable-float"] : props.sampleType.type === "i32" ? ["sint"] : props.sampleType.type === "u32" ? ["uint"] : ["float", "unfilterable-float"];
  return {
    [$internal]: {},
    [$repr]: void 0,
    type,
    bindingSampleType: sampleTypes,
    ...props
  };
}
function createStorageTexture(type, props) {
  return {
    [$internal]: {},
    [$repr]: void 0,
    type,
    ...props
  };
}
var textureCache = /* @__PURE__ */ new Map();
var accessModeMap = {
  "write-only": "write",
  "read-only": "read",
  "read-write": "read_write"
};
function getOrCreate(key, factory) {
  let cached2 = textureCache.get(key);
  if (!cached2) {
    cached2 = factory();
    textureCache.set(key, cached2);
  }
  return cached2;
}
function texture1d(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_1d<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_1d", {
      dimension: "1d",
      sampleType: actualSampleType,
      multisampled: false
    })
  );
}
function texture2d(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_2d<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_2d", {
      dimension: "2d",
      sampleType: actualSampleType,
      multisampled: false
    })
  );
}
function textureMultisampled2d(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_multisampled_2d<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_multisampled_2d", {
      dimension: "2d",
      sampleType: actualSampleType,
      multisampled: true
    })
  );
}
function texture2dArray(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_2d_array<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_2d_array", {
      dimension: "2d-array",
      sampleType: actualSampleType,
      multisampled: false
    })
  );
}
function textureCube(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_cube<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_cube", {
      dimension: "cube",
      sampleType: actualSampleType,
      multisampled: false
    })
  );
}
function textureCubeArray(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_cube_array<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_cube_array", {
      dimension: "cube-array",
      sampleType: actualSampleType,
      multisampled: false
    })
  );
}
function texture3d(sampleType) {
  const actualSampleType = sampleType || f32;
  const key = `texture_3d<${actualSampleType.type}>`;
  return getOrCreate(
    key,
    () => createTexture("texture_3d", {
      dimension: "3d",
      sampleType: actualSampleType,
      multisampled: false
    })
  );
}
function textureStorage1d(format, access) {
  const actualAccess = access || "write-only";
  const key = `texture_storage_1d<${format}, ${accessModeMap[actualAccess]}>`;
  return getOrCreate(
    key,
    () => createStorageTexture("texture_storage_1d", {
      dimension: "1d",
      format,
      access: actualAccess
    })
  );
}
function textureStorage2d(format, access) {
  const actualAccess = access || "write-only";
  const key = `texture_storage_2d<${format}, ${accessModeMap[actualAccess]}>`;
  return getOrCreate(
    key,
    () => createStorageTexture("texture_storage_2d", {
      dimension: "2d",
      format,
      access: actualAccess
    })
  );
}
function textureStorage2dArray(format, access) {
  const actualAccess = access || "write-only";
  const key = `texture_storage_2d_array<${format}, ${accessModeMap[actualAccess]}>`;
  return getOrCreate(
    key,
    () => createStorageTexture("texture_storage_2d_array", {
      dimension: "2d-array",
      format,
      access: actualAccess
    })
  );
}
function textureStorage3d(format, access) {
  const actualAccess = access || "write-only";
  const key = `texture_storage_3d<${format}, ${accessModeMap[actualAccess]}>`;
  return getOrCreate(
    key,
    () => createStorageTexture("texture_storage_3d", {
      dimension: "3d",
      format,
      access: actualAccess
    })
  );
}
function textureDepth2d() {
  const key = "texture_depth_2d";
  return getOrCreate(
    key,
    () => createTexture("texture_depth_2d", {
      dimension: "2d",
      sampleType: f32,
      multisampled: false
    })
  );
}
function textureDepthMultisampled2d() {
  const key = "texture_depth_multisampled_2d";
  return getOrCreate(
    key,
    () => createTexture("texture_depth_multisampled_2d", {
      dimension: "2d",
      sampleType: f32,
      multisampled: true
    })
  );
}
function textureDepth2dArray() {
  const key = "texture_depth_2d_array";
  return getOrCreate(
    key,
    () => createTexture("texture_depth_2d_array", {
      dimension: "2d-array",
      sampleType: f32,
      multisampled: false
    })
  );
}
function textureDepthCube() {
  const key = "texture_depth_cube";
  return getOrCreate(
    key,
    () => createTexture("texture_depth_cube", {
      dimension: "cube",
      sampleType: f32,
      multisampled: false
    })
  );
}
function textureDepthCubeArray() {
  const key = "texture_depth_cube_array";
  return getOrCreate(
    key,
    () => createTexture("texture_depth_cube_array", {
      dimension: "cube-array",
      sampleType: f32,
      multisampled: false
    })
  );
}
function textureExternal() {
  const key = "texture_external";
  return getOrCreate(key, () => ({
    [$internal]: {},
    [$repr]: void 0,
    type: "texture_external",
    dimension: "2d"
  }));
}
function isWgslTexture(value) {
  return !!value[$internal] && typeof value.multisampled === "boolean";
}
function isWgslStorageTexture(value) {
  return !!value[$internal] && typeof value.format === "string" && typeof value.access === "string";
}
function isWgslExternalTexture(value) {
  return !!value[$internal] && value.type === "texture_external";
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/schemasEqual.ts
var schemasEqualStructurally = comptime(
  (a, b) => schemasEqual(a, b, true)
).$name("schemasEqualStructurally");
var schemasEqualNominally = comptime(
  (a, b) => schemasEqual(a, b, false)
).$name("schemasEqualNominally");
function schemasEqual(a, b, structural) {
  if (a === b) {
    return true;
  }
  if (a.type !== b.type) {
    return false;
  }
  if (isWgslStruct(a) && isWgslStruct(b) || isUnstruct(a) && isUnstruct(b)) {
    if (!structural) {
      return false;
    }
    const aProps = a.propTypes;
    const bProps = b.propTypes;
    const aKeys = Object.keys(aProps);
    const bKeys = Object.keys(bProps);
    if (aKeys.length !== bKeys.length) {
      return false;
    }
    for (let i = 0; i < aKeys.length; i++) {
      const keyA = aKeys[i];
      const keyB = bKeys[i];
      if (keyA !== keyB || !keyA || !keyB || !schemasEqual(aProps[keyA], bProps[keyB], structural)) {
        return false;
      }
    }
    return true;
  }
  if (isWgslArray(a) && isWgslArray(b) || isDisarray(a) && isDisarray(b)) {
    return a.elementCount === b.elementCount && schemasEqual(a.elementType, b.elementType, structural);
  }
  if (isPtr(a) && isPtr(b)) {
    return a.addressSpace === b.addressSpace && a.access === b.access && a.implicit === b.implicit && schemasEqual(a.inner, b.inner, structural);
  }
  if (isAtomic(a) && isAtomic(b)) {
    return schemasEqual(a.inner, b.inner, structural);
  }
  if (isWgslTexture(a) && isWgslTexture(b)) {
    return schemasEqual(a.sampleType, b.sampleType, structural);
  }
  if (isWgslStorageTexture(a) && isWgslStorageTexture(b)) {
    return a.format === b.format && a.access === b.access;
  }
  if (isDecorated(a) && isDecorated(b) || isLooseDecorated(a) && isLooseDecorated(b)) {
    if (!schemasEqual(a.inner, b.inner, structural)) {
      return false;
    }
    const attribsA = a.attribs;
    const attribsB = b.attribs;
    if (attribsA.length !== attribsB.length) {
      return false;
    }
    for (const attrA of attribsA) {
      const attrB = attribsB.find((attr) => attr.type === attrA.type);
      if (!attrB) {
        return false;
      }
      const paramsA = attrA.params ?? [];
      const paramsB = attrB.params ?? [];
      if (paramsA.length !== paramsB.length || paramsA.some((param, idx) => param !== paramsB[idx])) {
        return false;
      }
    }
    return true;
  }
  return true;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/resolve/externals.ts
function isResolvable(value) {
  return isWgsl(value) || isLooseData(value) || hasTinyestMetadata(value);
}
function mergeFunctionExternals(fnExternals) {
  const base = fnExternals.pluginProvided ?? fnExternals.userProvided ?? {};
  if (fnExternals.args === void 0 && fnExternals.out === void 0) {
    return base;
  }
  const result = Object.defineProperties({}, Object.getOwnPropertyDescriptors(base));
  for (const flatExternal of [fnExternals.args, fnExternals.out].filter((e) => e !== void 0)) {
    for (const [key, value] of Object.entries(flatExternal)) {
      if (key in result && result[key] !== value) {
        throw new Error(
          `Key '${key}' appears in externals despite already being used for argument/return type. Please rename this external.`
        );
      }
      result[key] = value;
    }
  }
  return result;
}
function addArgTypesToExternals(implementation, argTypes, core) {
  const argTypeNames = [...implementation.matchAll(/:\s*(?<arg>.*?)\s*[,)]/g)].map(
    (found) => found?.[1]
  );
  const args = Object.fromEntries(
    argTypes.flatMap((argType, i) => {
      const argTypeName = argTypeNames?.[i];
      return isWgslStruct(argType) && argTypeName !== void 0 ? [[argTypeName, argType]] : [];
    })
  );
  core.setExternals("args", args);
}
function addReturnTypeToExternals(implementation, returnType, core) {
  const matched = implementation.match(/->\s(?<output>[\w\d_]+)\s{/);
  const outputName = matched ? matched[1]?.trim() : void 0;
  if (isWgslStruct(returnType) && outputName && !/\s/g.test(outputName)) {
    core.setExternals("out", { [outputName]: returnType });
  }
}
var anyIdent = /([$_\p{XID_Start}][$\p{XID_Continue}]*)/u;
var anyPropChain = new RegExp(`(${anyIdent.source})(\\.${anyIdent.source})*`, "ug");
var boundedPropChain = new RegExp(
  `(?<![\\p{XID_Continue}\\$.])${anyPropChain.source}(?![\\p{XID_Continue}\\$])`,
  "ug"
);
function replaceExternalsInWgsl(ctx, externalMap, wgsl) {
  const keys = Object.keys(externalMap);
  if (keys.length === 0) {
    return wgsl;
  }
  const maybeInvalidKey = keys.find((key) => key.includes("."));
  if (maybeInvalidKey) {
    throw new Error(`External key '${maybeInvalidKey}' contains invalid character '.'`);
  }
  return wgsl.replaceAll(boundedPropChain, (match) => {
    const chain = match.split(".");
    if (!Object.hasOwn(externalMap, chain.at(0))) {
      return match;
    }
    let currentItem = externalMap;
    let suffix = "";
    for (const [i, elem] of chain.entries()) {
      currentItem = currentItem[elem];
      if (isResolvable(currentItem) || typeof currentItem === "string") {
        suffix = chain.slice(i + 1).map((s) => `.${s}`).join("");
        if (isNamable(currentItem) && getName(currentItem) === void 0) {
          setName(currentItem, chain.slice(0, i + 1).join("_"));
        }
        break;
      }
      if (typeof currentItem !== "object" || currentItem === null || i === chain.length - 1) {
        logger.warn(
          "external-omitted",
          `During resolution, the external '${chain.slice(0, i + 1).join(".")}' has been omitted. Only TGPU resources, 'use gpu' functions, primitives, and plain JS objects can be used as externals.`
        );
        return match;
      }
    }
    return ctx.resolve(currentItem).value + suffix;
  });
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/resolve/resolvableString.ts
var ResolvableString = class {
  [$internal] = true;
  #value;
  constructor(value) {
    this.#value = value;
  }
  [$resolve]() {
    return snip(this.#value, UnknownData, "runtime", true);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/whitespaces.ts
var lineBreaks = /* @__PURE__ */ new Set([
  "\n",
  // line feed
  "\v",
  // vertical tab
  "\f",
  // form feed
  "\r",
  // carriage return
  "\x85",
  // next line
  "\u2028",
  // line separator
  "\u2029"
  // paragraph separator
]);
var blankSpaces = /* @__PURE__ */ new Set([
  ...lineBreaks,
  " ",
  // space
  "	",
  // horizontal tab
  "\u200E",
  // left-to-right mark
  "\u200F"
  // right-to-left mark
]);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/extractArgs.ts
function extractArgs(rawCode) {
  const { strippedCode, argRange: range2 } = strip(rawCode);
  const code = new ParsableString(strippedCode);
  code.consume("(");
  const args = [];
  while (!code.isAt(")")) {
    const attributes = [];
    while (code.isAt("@")) {
      code.parseUntil(closingParenthesis, parentheses);
      code.consume(")");
      attributes.push(code.lastParsed);
    }
    code.parseUntil(identifierEndSymbols);
    const identifier = code.lastParsed;
    let maybeType;
    if (code.isAt(":")) {
      code.consume(":");
      code.parseUntil(typeEndSymbols, angleBrackets);
      maybeType = code.lastParsed;
    }
    args.push({
      identifier,
      attributes,
      type: maybeType
    });
    if (code.isAt(",")) {
      code.consume(",");
    }
  }
  code.consume(")");
  let maybeRet;
  if (code.isAt("->")) {
    code.consume("->");
    const attributes = [];
    while (code.isAt("@")) {
      code.parseUntil(closingParenthesis, parentheses);
      code.consume(")");
      attributes.push(code.lastParsed);
    }
    maybeRet = { type: code.str.slice(code.pos), attributes };
  }
  return {
    args,
    ret: maybeRet,
    range: { begin: range2[0], end: range2[1] }
  };
}
function strip(rawCode) {
  const code = new ParsableString(rawCode);
  let strippedCode = "";
  let argsStart;
  while (!code.isFinished()) {
    if (code.isAt(blankSpaces)) {
      code.advanceBy(1);
      continue;
    }
    if (code.isAt("//")) {
      code.consume("//");
      code.parseUntil(lineBreaks);
      code.advanceBy(1);
      continue;
    }
    if (code.isAt("/*")) {
      code.parseUntil(openingCommentBlock, commentBlocks);
      code.consume("*/");
      continue;
    }
    if (code.isAt("{")) {
      return {
        strippedCode,
        argRange: [argsStart, code.pos]
      };
    }
    if (code.isAt("(") && argsStart === void 0) {
      argsStart = code.pos;
    }
    if (argsStart !== void 0) {
      strippedCode += code.str[code.pos];
    }
    code.advanceBy(1);
  }
  throw new Error("Invalid wgsl code!");
}
var ParsableString = class {
  str;
  #parseStartPos;
  #pos;
  constructor(str) {
    this.str = str;
    this.#pos = 0;
  }
  get pos() {
    return this.#pos;
  }
  /**
   * This property is equivalent to the substring of `this.str`
   * from the position of the last `parseUntil` call, to the current position.
   */
  get lastParsed() {
    if (this.#parseStartPos === void 0) {
      throw new Error("Parse was not called yet!");
    }
    return this.str.slice(this.#parseStartPos, this.pos);
  }
  isFinished() {
    return this.#pos >= this.str.length;
  }
  isAt(substr) {
    if (typeof substr === "string") {
      for (let i = 0; i < substr.length; i++) {
        if (this.str[this.#pos + i] !== substr[i]) {
          return false;
        }
      }
      return true;
    }
    for (const elem of substr) {
      if (this.isAt(elem)) {
        return true;
      }
    }
    return false;
  }
  /**
   * @param toFind a set of strings either of which satisfy the search.
   * @param brackets a pair of brackets that has to be closed for result to be valid. This includes the found character(s).
   * @example
   * // internal state:
   * // '(@attribute(0) identifier: type)'
   * //   ^
   * this.parse(new Set(')'), ['(', ')']);
   * // internal state:
   * // '(@attribute(0) identifier: type)'
   * //               ^
   */
  parseUntil(toFind, brackets) {
    this.#parseStartPos = this.#pos;
    let openedBrackets = 0;
    while (this.#pos < this.str.length) {
      if (brackets && this.isAt(brackets[0])) {
        openedBrackets += 1;
      }
      if (brackets && this.isAt(brackets[1])) {
        openedBrackets -= 1;
      }
      if (openedBrackets === 0) {
        if (this.isAt(toFind)) {
          return this.#pos;
        }
      }
      this.#pos += 1;
    }
    throw new Error("Reached the end of the string without finding a match!");
  }
  advanceBy(steps) {
    this.#pos += steps;
  }
  consume(str) {
    if (!this.isAt(str)) {
      throw new Error(
        `Expected '${str}' at position ${this.#pos}, but found '${this.str.slice(
          this.#pos,
          this.#pos + str.length
        )}'`
      );
    }
    this.advanceBy(str.length);
  }
};
var closingParenthesis = /* @__PURE__ */ new Set([")"]);
var identifierEndSymbols = /* @__PURE__ */ new Set([":", ",", ")"]);
var typeEndSymbols = /* @__PURE__ */ new Set([",", ")"]);
var openingCommentBlock = /* @__PURE__ */ new Set(["*/"]);
var parentheses = ["(", ")"];
var angleBrackets = ["<", ">"];
var commentBlocks = ["/*", "*/"];

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/fnCore.ts
function createFnCore(implementation, functionType, workgroupSize) {
  const externals = {};
  const core = {
    // Making the implementation the holder of the name, as long as it's
    // a function (and not a string implementation)
    [$getNameForward]: typeof implementation === "function" ? implementation : void 0,
    setExternals(key, newExternal) {
      if (key === "userProvided" && "userProvided" in externals) {
        throw new Error(
          "Cannot call '$uses' multiple times. If you wish to override dependencies, use slots or accessors instead."
        );
      }
      externals[key] = newExternal;
      if (externals.userProvided && externals.pluginProvided) {
        throw new Error(
          "Cannot call '$uses' on functions whose metadata was provided by unplugin-typegpu."
        );
      }
    },
    resolve(ctx, argTypes, returnType, entryInput) {
      let attributes = "";
      if (functionType === "compute") {
        attributes = `@compute @workgroup_size(${workgroupSize?.join(", ")}) `;
      } else if (functionType === "vertex") {
        attributes = `@vertex `;
      } else if (functionType === "fragment") {
        attributes = `@fragment `;
      }
      const id = ctx.makeUniqueIdentifier(getName(this), "global");
      if (typeof implementation === "string") {
        if (!returnType) {
          throw new Error("Explicit return type is required for string implementation");
        }
        if (entryInput) {
          for (const arg of entryInput.positionalArgs) {
            const result = validateIdentifier(arg.schemaKey);
            if (!result.success) {
              throw new Error(
                `Invalid argument name "${arg.schemaKey}"${result.error ? `: ${result.error}` : ""}`
              );
            }
            if (ctx.isIdentifierBanned(arg.schemaKey)) {
              throw new Error(
                `Invalid argument name "${arg.schemaKey}", the identifier is a reserved keyword.`
              );
            }
          }
          this.setExternals("args", {
            in: Object.fromEntries(
              entryInput.positionalArgs.map((a) => [
                a.schemaKey,
                new ResolvableString(a.schemaKey)
              ])
            )
          });
        }
        const replacedImpl = replaceExternalsInWgsl(
          ctx,
          mergeFunctionExternals(externals),
          implementation
        );
        let header = "";
        let body = "";
        if (functionType !== "normal" && entryInput) {
          const { dataSchema, positionalArgs } = entryInput;
          const parts = [];
          if (dataSchema && isArgUsedInBody("in", replacedImpl)) {
            parts.push(`in: ${ctx.resolve(dataSchema).value}`);
          }
          for (const a of positionalArgs) {
            const argName = a.schemaKey;
            if (isArgUsedInBody(argName, replacedImpl)) {
              parts.push(`${getAttributesString(a.type)}${argName}: ${ctx.resolve(a.type).value}`);
            }
          }
          const input = `(${parts.join(", ")})`;
          const attributes2 = isWgslData(returnType) ? getAttributesString(returnType) : "";
          const output = returnType !== Void ? isWgslStruct(returnType) ? ` -> ${ctx.resolve(returnType).value} ` : ` -> ${attributes2 !== "" ? attributes2 : "@location(0)"} ${ctx.resolve(returnType).value} ` : " ";
          header = `${input}${output}`;
          body = replacedImpl;
        } else {
          const providedArgs = extractArgs(replacedImpl);
          if (providedArgs.args.length !== argTypes.length) {
            throw new Error(
              `WGSL implementation has ${providedArgs.args.length} arguments, while the shell has ${argTypes.length} arguments.`
            );
          }
          const input = providedArgs.args.map(
            (argInfo, i) => `${argInfo.identifier}: ${checkAndReturnType(
              ctx,
              `parameter ${argInfo.identifier}`,
              argInfo.type,
              argTypes[i]
            )}`
          ).join(", ");
          const output = returnType === Void ? " " : ` -> ${checkAndReturnType(ctx, "return type", providedArgs.ret?.type, returnType)} `;
          header = `(${input})${output}`;
          body = replacedImpl.slice(providedArgs.range.end);
        }
        ctx.addDeclaration(`${attributes}fn ${id}${header}${body}`, id);
        return snip(
          id,
          returnType,
          /* origin */
          "runtime"
        );
      }
      const pluginData = getFunctionMetadata(implementation);
      const pluginExternals = pluginData?.externals();
      if (pluginExternals) {
        this.setExternals("pluginProvided", pluginExternals);
      }
      const ast = pluginData?.ast;
      if (!ast) {
        throw new Error(
          "Missing metadata for tgpu.fn function body (either missing 'use gpu' directive, or misconfigured `unplugin-typegpu`)"
        );
      }
      const maybeSecondArg = ast.params[1];
      if (maybeSecondArg && maybeSecondArg.type === "i" && functionType !== "normal") {
        this.setExternals("out", {
          // oxlint-disable-next-line typescript/no-non-null-assertion -- entry functions cannot be shellless
          [maybeSecondArg.name]: undecorate(returnType)
        });
      }
      const { code, returnType: actualReturnType } = ctx.resolveFunction({
        functionType,
        name: id,
        workgroupSize,
        argTypes,
        entryInput,
        params: ast.params,
        returnType,
        body: ast.body,
        externalMap: mergeFunctionExternals(externals)
      });
      ctx.addDeclaration(code, id);
      return snip(
        id,
        actualReturnType,
        /* origin */
        "runtime"
      );
    }
  };
  return core;
}
function isArgUsedInBody(argName, body) {
  return new RegExp(`\\b${argName}\\b`).test(body);
}
function checkAndReturnType(ctx, name, wgslType, jsType) {
  const resolvedJsType = ctx.resolve(jsType).value.replace(/\s/g, "");
  if (!wgslType) {
    return resolvedJsType;
  }
  const resolvedWgslType = wgslType.replace(/\s/g, "");
  if (resolvedWgslType !== resolvedJsType) {
    throw new Error(
      `Type mismatch between TGPU shell and WGSL code string: ${name}, JS type "${resolvedJsType}", WGSL type "${resolvedWgslType}".`
    );
  }
  return wgslType;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/templateUtils.ts
function stripTemplate(arg, ...values) {
  return isTemplateStringsArray(arg) ? templateLiteralIdentity(arg, ...values) : arg;
}
function isTemplateStringsArray(value) {
  return Array.isArray(value) && "raw" in value && Array.isArray(value.raw) && value.raw.every((item) => typeof item === "string");
}
function templateLiteralIdentity(strings, ...values) {
  return strings.slice(1).reduce((acc, elem, index) => `${acc}${values[index]}${elem}`, strings[0]);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/root/configurableImpl.ts
var ConfigurableImpl = class _ConfigurableImpl {
  bindings;
  constructor(bindings) {
    this.bindings = bindings;
  }
  with(slot2, value) {
    return new _ConfigurableImpl([
      ...this.bindings,
      [isAccessor(slot2) || isMutableAccessor(slot2) ? slot2.slot : slot2, value]
    ]);
  }
  pipe(transform) {
    return transform(this);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/tgpuFn.ts
function fn(argTypesOrCallback, returnType) {
  if (typeof argTypesOrCallback === "function") {
    return createGenericFn(argTypesOrCallback, []);
  }
  const argTypes = argTypesOrCallback;
  const shell = {
    [$internal]: true,
    argTypes,
    returnType: returnType ?? Void
  };
  const call = (arg, ...values) => createFn(shell, stripTemplate(arg, ...values));
  return Object.assign(call, shell);
}
function isTgpuFn(value) {
  return value?.resourceType === "function" && isMarkedInternal(value);
}
function isGenericFn(value) {
  return value?.resourceType === "generic-function" && isMarkedInternal(value);
}
function stringifyPair([slot2, value]) {
  return `${getName(slot2) ?? "<unnamed>"}=${value}`;
}
function bindingsOf(transform) {
  return transform(new ConfigurableImpl([])).bindings;
}
function createFn(shell, _implementation) {
  if (isTgpuFn(_implementation)) {
    const innerShell = _implementation.shell;
    if (!schemasEqualNominally(innerShell.returnType, shell.returnType) || innerShell.argTypes.length !== shell.argTypes.length || !shell.argTypes.every(
      (type, index) => schemasEqualNominally(type, innerShell.argTypes[index])
    )) {
      throw new Error("Cannot wrap a shelled function with a different signature");
    }
    return _implementation;
  }
  let pairs = [];
  let implementation;
  if (isGenericFn(_implementation)) {
    pairs = _implementation[$providing]?.pairs ?? [];
    implementation = _implementation[$internal].inner;
  } else {
    implementation = _implementation;
  }
  const core = createFnCore(implementation, "normal");
  const fnBase = {
    shell,
    resourceType: "function",
    [$internal]: { implementation },
    $uses(newExternals) {
      core.setExternals("userProvided", newExternals);
      return this;
    },
    [$getNameForward]: core,
    $name(label) {
      setName(this, label);
      return this;
    },
    with: comptime(
      (slot2, value) => {
        const s = isAccessor(slot2) || isMutableAccessor(slot2) ? slot2.slot : slot2;
        return createBoundFunction(fn2, [[s, value]]);
      }
    ),
    pipe: comptime(
      (transform) => createBoundFunction(fn2, bindingsOf(transform))
    ),
    [$resolve](ctx) {
      if (typeof implementation === "string") {
        addArgTypesToExternals(implementation, shell.argTypes, core);
        addReturnTypeToExternals(implementation, shell.returnType, core);
      }
      return core.resolve(ctx, shell.argTypes, shell.returnType);
    }
  };
  const call = dualImpl({
    name: void 0,
    // the name is forwarded to the core anyway
    noComptime: true,
    signature: { argTypes: shell.argTypes, returnType: shell.returnType },
    normalImpl: (...args) => provideInsideTgpuFn(() => {
      try {
        if (typeof implementation === "string") {
          throw new Error("Cannot execute on the CPU functions constructed with raw WGSL");
        }
        const castAndCopiedArgs = args.map(
          (arg, index) => schemaCallWrapper(shell.argTypes[index], arg)
        );
        const result = implementation(...castAndCopiedArgs);
        return schemaCallWrapper(shell.returnType, result);
      } catch (err) {
        if (err instanceof ExecutionError) {
          throw err.appendToTrace(fn2);
        }
        throw new ExecutionError(err, [fn2]);
      }
    }),
    codegenImpl: (ctx, args) => ctx.withResetIndentLevel(() => stitch`${ctx.resolve(fn2).value}(${args})`),
    sideEffects: true
  });
  const fn2 = Object.assign(call, fnBase);
  Object.defineProperty(fn2, "toString", {
    value() {
      return `fn:${getName(core) ?? "<unnamed>"}`;
    }
  });
  if (pairs.length > 0) {
    return createBoundFunction(fn2, pairs);
  }
  return fn2;
}
function createBoundFunction(innerFn, pairs) {
  const fnBase = {
    resourceType: "function",
    shell: innerFn.shell,
    [$internal]: { implementation: innerFn[$internal].implementation },
    [$providing]: { inner: innerFn, pairs },
    $uses(newExternals) {
      innerFn.$uses(newExternals);
      return this;
    },
    $name(label) {
      setName(this, label);
      return this;
    },
    with: comptime(
      (slot2, value) => {
        const s = isAccessor(slot2) || isMutableAccessor(slot2) ? slot2.slot : slot2;
        return createBoundFunction(innerFn, [...pairs, [s, value]]);
      }
    ),
    pipe: comptime(
      (transform) => createBoundFunction(innerFn, [...pairs, ...bindingsOf(transform)])
    )
  };
  const call = dualImpl({
    name: void 0,
    // setting name here would override autonaming
    noComptime: true,
    signature: {
      argTypes: innerFn.shell.argTypes,
      returnType: innerFn.shell.returnType
    },
    normalImpl: innerFn,
    codegenImpl: (ctx, args) => ctx.withResetIndentLevel(() => stitch`${ctx.resolve(fn2).value}(${args})`),
    sideEffects: true
  });
  const fn2 = Object.assign(call, fnBase);
  Object.defineProperty(fn2, "toString", {
    value() {
      const fnLabel = getName(this) ?? "<unnamed>";
      return `fn:${fnLabel}[${pairs.map(stringifyPair).join(", ")}]`;
    }
  });
  const innerName = getName(innerFn);
  if (innerName) {
    setName(fn2, innerName);
  }
  return fn2;
}
function createGenericFn(inner, pairs) {
  const fnBase = {
    [$internal]: { inner },
    resourceType: "generic-function",
    [$providing]: pairs.length > 0 ? { inner, pairs } : void 0,
    $name(label) {
      setName(this, label);
      if (!getName(inner)) {
        setName(inner, label);
      }
      return this;
    },
    [$resolve](ctx) {
      return ctx.resolve(inner);
    },
    with: comptime(
      (slot2, value) => {
        const s = isAccessor(slot2) || isMutableAccessor(slot2) ? slot2.slot : slot2;
        return createGenericFn(inner, [...pairs, [s, value]]);
      }
    ),
    pipe: comptime(
      (transform) => createGenericFn(inner, [...pairs, ...bindingsOf(transform)])
    )
  };
  const call = (...args) => {
    return inner(...args);
  };
  const genericFn = Object.assign(call, fnBase);
  const innerName = getName(inner);
  if (innerName) {
    setName(genericFn, innerName);
  }
  Object.defineProperty(genericFn, "toString", {
    value() {
      const fnLabel = getName(genericFn) ?? "<unnamed>";
      if (pairs.length > 0) {
        return `fn*:${fnLabel}[${pairs.map(stringifyPair).join(", ")}]`;
      }
      return `fn*:${fnLabel}`;
    }
  });
  return genericFn;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/array.ts
var arrayOf = comptime(((elementType, elementCount) => {
  if (isDecorated(elementType) && !elementType.attribs.every(isLocationAttrib)) {
    throw new Error(
      "Arrays cannot hold decorated types other than @location. Wrap it in a struct instead, e.g. d.arrayOf(d.struct({ value: d.align(16, d.u32) }), n)."
    );
  }
  if (elementCount === void 0) {
    return comptime((count) => cpu_arrayOf(elementType, count));
  }
  return cpu_arrayOf(elementType, elementCount);
})).$name("arrayOf");
function cpu_arrayOf(elementType, elementCount) {
  const arraySchema = (elements) => {
    if (elements && elements.length !== elementCount) {
      throw new Error(
        `Array schema of ${elementCount} elements of type ${elementType.type} called with ${elements.length} argument(s).`
      );
    }
    return Array.from(
      { length: elementCount },
      (_, i) => schemaCallWrapper(elementType, elements?.[i])
    );
  };
  Object.setPrototypeOf(arraySchema, WgslArrayImpl);
  if (Number.isNaN(sizeOf(elementType))) {
    throw new Error("Cannot nest runtime sized arrays.");
  }
  arraySchema.elementType = elementType;
  if (!Number.isInteger(elementCount) || elementCount < 0) {
    throw new Error(`Cannot create array schema with invalid element count: ${elementCount}.`);
  }
  arraySchema.elementCount = elementCount;
  return arraySchema;
}
var WgslArrayImpl = {
  [$internal]: {},
  type: "array",
  toString() {
    return `arrayOf(${String(this.elementType)}, ${this.elementCount})`;
  },
  get [$gpuCallableStrictSignature]() {
    return { argTypes: [this], returnType: this };
  },
  [$gpuCallable](ctx, args) {
    if (args.length > 1) {
      throw new WgslTypeError("Array schemas should always be called with at most 1 argument");
    }
    if (!args[0]) {
      return ctx.gen.typeInstantiation(this, []);
    }
    const arg = tryConvertSnippet(ctx, args[0], this);
    if (arg.value instanceof ArrayExpression) {
      return ctx.gen.typeInstantiation(this, arg.value.elements);
    }
    return snip(
      ctx.resolveSnippet(arg).value,
      this,
      // A new array, so not a reference.
      /* origin */
      fallthroughCopyOrigin(arg.origin),
      arg.possibleSideEffects
    );
  }
};
Object.setPrototypeOf(WgslArrayImpl, Function.prototype);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/numeric.ts
var unaryIdentitySignature = (arg) => {
  return {
    argTypes: [arg],
    returnType: arg
  };
};
var variadicUnifySignature = (...args) => {
  const uargs = unify(args) ?? args;
  return {
    argTypes: uargs,
    returnType: uargs[0]
  };
};
// @__NO_SIDE_EFFECTS__
function unifyRestrictedSignature(restrict) {
  return (...args) => {
    const uargs = unify(args, restrict);
    if (!uargs) {
      throw new SignatureNotSupportedError(args, restrict);
    }
    return {
      argTypes: uargs,
      returnType: uargs[0]
    };
  };
}
function variadicReduce(fn2) {
  return (fst, ...rest) => {
    let acc = fst;
    for (const r of rest) {
      acc = fn2(acc, r);
    }
    return acc;
  };
}
function variadicStitch(wrapper) {
  return (_ctx, [fst, ...rest]) => {
    let acc = stitch`${fst}`;
    for (const r of rest) {
      acc = stitch`${wrapper}(${acc}, ${r})`;
    }
    return acc;
  };
}
var anyFloatPrimitive = [f32, f16, abstractFloat];
var anyFloatVec = [vec2f, vec3f, vec4f, vec2h, vec3h, vec4h];
var anyFloat = [...anyFloatPrimitive, ...anyFloatVec];
var anyConcreteIntegerPrimitive = [i32, u32];
var anyConcreteIntegerVec = [vec2i, vec3i, vec4i, vec2u, vec3u, vec4u];
var anyConcreteInteger = [...anyConcreteIntegerPrimitive, ...anyConcreteIntegerVec];
function cpuAbs(value) {
  assertKind(value, numericKind);
  return generalizeFn(Math.abs, [value]);
}
var abs = dualImpl({
  name: "abs",
  signature: unaryIdentitySignature,
  normalImpl: cpuAbs,
  codegenImpl: (_ctx, [value]) => stitch`abs(${value})`,
  sideEffects: false
});
function cpuAcos(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.acos, [value]);
}
var acos = dualImpl({
  name: "acos",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAcos,
  codegenImpl: (_ctx, [value]) => stitch`acos(${value})`,
  sideEffects: false
});
function cpuAcosh(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.acosh, [value]);
}
var acosh = dualImpl({
  name: "acosh",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAcosh,
  codegenImpl: (_ctx, [value]) => stitch`acosh(${value})`,
  sideEffects: false
});
function cpuAsin(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.asin, [value]);
}
var asin = dualImpl({
  name: "asin",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAsin,
  codegenImpl: (_ctx, [value]) => stitch`asin(${value})`,
  sideEffects: false
});
function cpuAsinh(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.asinh, [value]);
}
var asinh = dualImpl({
  name: "asinh",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAsinh,
  codegenImpl: (_ctx, [value]) => stitch`asinh(${value})`,
  sideEffects: false
});
function cpuAtan(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.atan, [value]);
}
var atan = dualImpl({
  name: "atan",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAtan,
  codegenImpl: (_ctx, [value]) => stitch`atan(${value})`,
  sideEffects: false
});
function cpuAtanh(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.atanh, [value]);
}
var atanh = dualImpl({
  name: "atanh",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAtanh,
  codegenImpl: (_ctx, [value]) => stitch`atanh(${value})`,
  sideEffects: false
});
function cpuAtan2(y, x) {
  assertKind([y, x], floatKind);
  assertEqualKinds(y, x);
  return generalizeFn(Math.atan2, [y, x]);
}
var atan2 = dualImpl({
  name: "atan2",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuAtan2,
  codegenImpl: (_ctx, [y, x]) => stitch`atan2(${y}, ${x})`,
  sideEffects: false
});
function cpuCeil(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.ceil, [value]);
}
var ceil = dualImpl({
  name: "ceil",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuCeil,
  codegenImpl: (_ctx, [value]) => stitch`ceil(${value})`,
  sideEffects: false
});
function cpuClamp(value, low, high) {
  assertKind([value, low, high], numericKind);
  assertEqualKinds(value, low, high);
  return generalizeFn(clampScalar, [value, low, high]);
}
var clamp = dualImpl({
  name: "clamp",
  signature: variadicUnifySignature,
  normalImpl: cpuClamp,
  codegenImpl: (_ctx, [value, low, high]) => stitch`clamp(${value}, ${low}, ${high})`,
  sideEffects: false
});
function cpuCos(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.cos, [value]);
}
var cos = dualImpl({
  name: "cos",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuCos,
  codegenImpl: (_ctx, [value]) => stitch`cos(${value})`,
  sideEffects: false
});
function cpuCosh(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.cosh, [value]);
}
var cosh = dualImpl({
  name: "cosh",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuCosh,
  codegenImpl: (_ctx, [value]) => stitch`cosh(${value})`,
  sideEffects: false
});
var countLeadingZeros = dualImpl({
  name: "countLeadingZeros",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyConcreteInteger),
  normalImpl: "CPU implementation for countLeadingZeros not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`countLeadingZeros(${value})`,
  sideEffects: false
});
var countOneBits = dualImpl({
  name: "countOneBits",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyConcreteInteger),
  normalImpl: "CPU implementation for countOneBits not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`countOneBits(${value})`,
  sideEffects: false
});
var countTrailingZeros = dualImpl({
  name: "countTrailingZeros",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyConcreteInteger),
  normalImpl: "CPU implementation for countTrailingZeros not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`countTrailingZeros(${value})`,
  sideEffects: false
});
var cross = dualImpl({
  name: "cross",
  signature: /* @__PURE__ */ unifyRestrictedSignature([vec3f, vec3h]),
  normalImpl: (a, b) => {
    assertKind([a, b], crossKind);
    assertEqualKinds(a, b);
    return VectorOps.cross[a.kind](a, b);
  },
  codegenImpl: (_ctx, [a, b]) => stitch`cross(${a}, ${b})`,
  sideEffects: false
});
function cpuDegrees(value) {
  assertKind(value, floatKind);
  if (typeof value === "number") {
    return value * 180 / Math.PI;
  }
  throw new MissingCpuImplError(
    "CPU implementation for degrees on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var degrees = dualImpl({
  name: "degrees",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuDegrees,
  codegenImpl: (_ctx, [value]) => stitch`degrees(${value})`,
  sideEffects: false
});
var determinant = dualImpl({
  name: "determinant",
  signature: (arg) => {
    if (!(arg.type === "mat2x2f" || arg.type === "mat3x3f" || arg.type === "mat4x4f")) {
      throw new SignatureNotSupportedError([arg], [mat2x2f, mat3x3f, mat4x4f]);
    }
    return { argTypes: [arg], returnType: f32 };
  },
  normalImpl: "CPU implementation for determinant not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`determinant(${value})`,
  sideEffects: false
});
function cpuDistance(a, b) {
  assertKind([a, b], floatKind);
  assertEqualKinds(a, b);
  if (typeof a === "number" && typeof b === "number") {
    return Math.abs(a - b);
  }
  return length(sub2(a, b));
}
var distance = dualImpl({
  name: "distance",
  signature: (...args) => {
    const uargs = unify(args, anyFloat);
    if (!uargs) {
      throw new SignatureNotSupportedError(args, anyFloat);
    }
    return {
      argTypes: uargs,
      returnType: isHalfPrecisionSchema(uargs[0]) ? f16 : f32
    };
  },
  normalImpl: cpuDistance,
  codegenImpl: (_ctx, [a, b]) => stitch`distance(${a}, ${b})`,
  sideEffects: false
});
var dot = dualImpl({
  name: "dot",
  signature: (...args) => ({
    argTypes: args,
    returnType: args[0].primitive
  }),
  normalImpl: (lhs, rhs) => {
    assertKind([lhs, rhs], numericKind, true);
    assertEqualKinds(lhs, rhs);
    return VectorOps.dot[lhs.kind](lhs, rhs);
  },
  codegenImpl: (_ctx, [lhs, rhs]) => stitch`dot(${lhs}, ${rhs})`,
  sideEffects: false
});
var dot4U8Packed = dualImpl({
  name: "dot4U8Packed",
  signature: { argTypes: [u32, u32], returnType: u32 },
  normalImpl: "CPU implementation for dot4U8Packed not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e1, e2]) => stitch`dot4U8Packed(${e1}, ${e2})`,
  sideEffects: false
});
var dot4I8Packed = dualImpl({
  name: "dot4I8Packed",
  signature: { argTypes: [u32, u32], returnType: i32 },
  normalImpl: "CPU implementation for dot4I8Packed not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e1, e2]) => stitch`dot4I8Packed(${e1}, ${e2})`,
  sideEffects: false
});
function cpuExp(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.exp, [value]);
}
var exp = dualImpl({
  name: "exp",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuExp,
  codegenImpl: (_ctx, [value]) => stitch`exp(${value})`,
  sideEffects: false
});
function cpuExp2(value) {
  assertKind(value, floatKind);
  return generalizeFn((val) => 2 ** val, [value]);
}
var exp2 = dualImpl({
  name: "exp2",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuExp2,
  codegenImpl: (_ctx, [value]) => stitch`exp2(${value})`,
  sideEffects: false
});
var extractBits = dualImpl({
  name: "extractBits",
  signature: (arg, _offset, _count) => {
    const argRestricted = unify([arg], anyConcreteInteger)?.[0];
    if (!argRestricted) {
      throw new SignatureNotSupportedError([arg], anyConcreteInteger);
    }
    return {
      argTypes: [argRestricted, u32, u32],
      returnType: argRestricted
    };
  },
  normalImpl: "CPU implementation for extractBits not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e, offset, count]) => stitch`extractBits(${e}, ${offset}, ${count})`,
  sideEffects: false
});
var faceForward = dualImpl({
  name: "faceForward",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloatVec),
  normalImpl: "CPU implementation for faceForward not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e1, e2, e3]) => stitch`faceForward(${e1}, ${e2}, ${e3})`,
  sideEffects: false
});
var firstLeadingBit = dualImpl({
  name: "firstLeadingBit",
  signature: unaryIdentitySignature,
  normalImpl: "CPU implementation for firstLeadingBit not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`firstLeadingBit(${value})`,
  sideEffects: false
});
var firstTrailingBit = dualImpl({
  name: "firstTrailingBit",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyConcreteInteger),
  normalImpl: "CPU implementation for firstTrailingBit not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`firstTrailingBit(${value})`,
  sideEffects: false
});
function cpuFloor(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.floor, [value]);
}
var floor = dualImpl({
  name: "floor",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuFloor,
  codegenImpl: (_ctx, [arg]) => stitch`floor(${arg})`,
  sideEffects: false
});
function cpuFma(e1, e2, e3) {
  assertKind([e1, e2, e3], floatKind);
  assertEqualKinds(e1, e2, e3);
  if (typeof e1 === "number") {
    return e1 * e2 + e3;
  }
  throw new MissingCpuImplError(
    "CPU implementation for fma on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var fma = dualImpl({
  name: "fma",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuFma,
  codegenImpl: (_ctx, [e1, e2, e3]) => stitch`fma(${e1}, ${e2}, ${e3})`,
  sideEffects: false
});
function cpuFract(value) {
  assertKind(value, floatKind);
  return generalizeFn((value2) => value2 - Math.floor(value2), [value]);
}
var fract = dualImpl({
  name: "fract",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuFract,
  codegenImpl: (_ctx, [a]) => stitch`fract(${a})`,
  sideEffects: false
});
var FrexpResults = {
  f32: abstruct({ fract: f32, exp: i32 }),
  f16: abstruct({ fract: f16, exp: i32 }),
  abstractFloat: abstruct({ fract: abstractFloat, exp: abstractInt }),
  vec2f: abstruct({ fract: vec2f, exp: vec2i }),
  vec3f: abstruct({ fract: vec3f, exp: vec3i }),
  vec4f: abstruct({ fract: vec4f, exp: vec4i }),
  vec2h: abstruct({ fract: vec2h, exp: vec2i }),
  vec3h: abstruct({ fract: vec3h, exp: vec3i }),
  vec4h: abstruct({ fract: vec4h, exp: vec4i })
};
var frexp = dualImpl({
  name: "frexp",
  normalImpl: "CPU implementation for frexp not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  signature: (value) => {
    const returnType = FrexpResults[value.type];
    if (!returnType) {
      throw new SignatureNotSupportedError([value], anyFloat);
    }
    return { argTypes: [value], returnType };
  },
  codegenImpl: (_ctx, [value]) => stitch`frexp(${value})`,
  sideEffects: false
});
var insertBits = dualImpl({
  name: "insertBits",
  signature: (e, newbits, _offset, _count) => {
    const uargs = unify([e, newbits], anyConcreteInteger);
    if (!uargs) {
      throw new SignatureNotSupportedError([e, newbits], anyConcreteInteger);
    }
    return {
      argTypes: [...uargs, u32, u32],
      returnType: uargs[0]
    };
  },
  normalImpl: "CPU implementation for insertBits not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e, newbits, offset, count]) => stitch`insertBits(${e}, ${newbits}, ${offset}, ${count})`,
  sideEffects: false
});
function cpuInverseSqrt(value) {
  assertKind(value, floatKind);
  if (typeof value === "number") {
    return 1 / Math.sqrt(value);
  }
  throw new MissingCpuImplError(
    "CPU implementation for inverseSqrt on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var inverseSqrt = dualImpl({
  name: "inverseSqrt",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuInverseSqrt,
  codegenImpl: (ctx, [value]) => ctx.gen.emitCall("inverseSqrt", [], [value]),
  sideEffects: false
});
var ldexp = dualImpl({
  name: "ldexp",
  signature: (e1, _e2) => {
    switch (e1.type) {
      case "abstractFloat":
        return { argTypes: [e1, abstractInt], returnType: e1 };
      case "f32":
      case "f16":
        return { argTypes: [e1, i32], returnType: e1 };
      case "vec2f":
      case "vec2h":
        return { argTypes: [e1, vec2i], returnType: e1 };
      case "vec3f":
      case "vec3h":
        return { argTypes: [e1, vec3i], returnType: e1 };
      case "vec4f":
      case "vec4h":
        return { argTypes: [e1, vec4i], returnType: e1 };
      default:
        throw new Error(
          `Unsupported data type for ldexp: ${e1.type}. Supported types are abstractFloat, f32, f16, vec2f, vec2h, vec3f, vec3h, vec4f, vec4h.`
        );
    }
  },
  normalImpl: "CPU implementation for ldexp not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e1, e2]) => stitch`ldexp(${e1}, ${e2})`,
  sideEffects: false
});
function cpuLength(value) {
  assertKind(value, floatKind);
  if (typeof value === "number") {
    return Math.abs(value);
  }
  return VectorOps.length[value.kind](value);
}
var length = dualImpl({
  name: "length",
  signature: (arg) => {
    const uarg = unify([arg], anyFloat);
    if (!uarg) {
      throw new SignatureNotSupportedError([arg], anyFloat);
    }
    return {
      argTypes: uarg,
      returnType: isHalfPrecisionSchema(uarg[0]) ? f16 : f32
    };
  },
  normalImpl: cpuLength,
  codegenImpl: (_ctx, [arg]) => stitch`length(${arg})`,
  sideEffects: false
});
function cpuLog(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.log, [value]);
}
var log = dualImpl({
  name: "log",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuLog,
  codegenImpl: (_ctx, [value]) => stitch`log(${value})`,
  sideEffects: false
});
function cpuLog2(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.log2, [value]);
}
var log2 = dualImpl({
  name: "log2",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuLog2,
  codegenImpl: (_ctx, [value]) => stitch`log2(${value})`,
  sideEffects: false
});
function cpuMax(a, b) {
  assertKind([a, b], numericKind);
  assertEqualKinds(a, b);
  return generalizeFn(Math.max, [a, b]);
}
var max = dualImpl({
  name: "max",
  signature: variadicUnifySignature,
  normalImpl: variadicReduce(cpuMax),
  codegenImpl: variadicStitch("max"),
  sideEffects: false
});
function cpuMin(a, b) {
  assertKind([a, b], numericKind);
  assertEqualKinds(a, b);
  return generalizeFn(Math.min, [a, b]);
}
var min = dualImpl({
  name: "min",
  signature: variadicUnifySignature,
  normalImpl: variadicReduce(cpuMin),
  codegenImpl: variadicStitch("min"),
  sideEffects: false
});
function cpuMix(e1, e2, e3) {
  assertKind([e1, e2, e3], floatKind);
  if (typeof e3 === "number") {
    assertEqualKinds(e1, e2);
  } else {
    assertEqualKinds(e1, e2, e3);
  }
  return generalizeFn((e12, e22, e32) => e12 * (1 - e32) + e22 * e32, [e1, ...upCast([e2, e3])]);
}
var mix = dualImpl({
  name: "mix",
  signature: (e1, e2, e3) => {
    if (e1.type.startsWith("vec") && !e3.type.startsWith("vec")) {
      const uarg = unify([e3], [e1.primitive]);
      if (!uarg) {
        throw new SignatureNotSupportedError([e3], [e1.primitive]);
      }
      return { argTypes: [e1, e2, uarg[0]], returnType: e1 };
    }
    const uargs = unify([e1, e2, e3], anyFloat);
    if (!uargs) {
      throw new SignatureNotSupportedError([e1, e2, e3], anyFloat);
    }
    return { argTypes: uargs, returnType: uargs[0] };
  },
  normalImpl: cpuMix,
  codegenImpl: (_ctx, [e1, e2, e3]) => stitch`mix(${e1}, ${e2}, ${e3})`,
  sideEffects: false
});
var ModfResult = {
  f32: abstruct({ fract: f32, whole: f32 }),
  f16: abstruct({ fract: f16, whole: f16 }),
  abstractFloat: abstruct({ fract: abstractFloat, whole: abstractFloat }),
  vec2f: abstruct({ fract: vec2f, whole: vec2f }),
  vec3f: abstruct({ fract: vec3f, whole: vec3f }),
  vec4f: abstruct({ fract: vec4f, whole: vec4f }),
  vec2h: abstruct({ fract: vec2h, whole: vec2h }),
  vec3h: abstruct({ fract: vec3h, whole: vec3h }),
  vec4h: abstruct({ fract: vec4h, whole: vec4h })
};
var modf = dualImpl({
  name: "modf",
  signature: (e) => {
    const returnType = ModfResult[e.type];
    if (!returnType) {
      throw new Error(
        `Unsupported data type for modf: ${e.type}. Supported types are f32, f16, abstractFloat, vec2f, vec3f, vec4f, vec2h, vec3h, vec4h.`
      );
    }
    return { argTypes: [e], returnType };
  },
  normalImpl: "CPU implementation for modf not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`modf(${value})`,
  sideEffects: false
});
var normalize = dualImpl({
  name: "normalize",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloatVec),
  normalImpl: (v) => {
    assertKind(v, floatKind);
    const len = length(v);
    return generalizeFn((e) => e / len, [v]);
  },
  codegenImpl: (_ctx, [value]) => stitch`normalize(${value})`,
  sideEffects: false
});
function powCpu(base, exponent) {
  assertKind([base, exponent], floatKind);
  assertEqualKinds(base, exponent);
  return generalizeFn((a, b) => a ** b, [base, exponent]);
}
var pow2 = dualImpl({
  name: "pow",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: powCpu,
  codegenImpl: (_ctx, [lhs, rhs]) => stitch`pow(${lhs}, ${rhs})`,
  sideEffects: false
});
var powOperator = dualImpl({
  name: "pow",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: powCpu,
  codegenImpl: (ctx, [lhs, rhs], returnType) => {
    const call = (name, ...args) => snip(
      ctx.gen.emitCall(name, [], args),
      returnType,
      "runtime",
      args.some((a) => a.possibleSideEffects)
    );
    const exponent = asComptime(rhs)?.value ?? NaN;
    const k = isVecInstance(exponent) && exponent.every((e) => e === exponent[0]) ? exponent[0] : exponent;
    if (typeof k !== "number" || !Number.isInteger(k)) {
      return ctx.gen.emitCall("pow", [], [lhs, rhs]);
    }
    if (lhs.possibleSideEffects) {
      return ctx.gen.emitCall("pow", [], [k % 2 === 0 ? call("abs", lhs) : lhs, rhs]);
    }
    if (k === 0) {
      return ctx.resolveSnippet(
        withValue(
          generalizeFn(() => 1, [exponent]),
          rhs
        )
      ).value;
    }
    if (k === 1) {
      return ctx.resolveSnippet(lhs).value;
    }
    if (k === 2) {
      return ctx.gen.emitBinaryOp(lhs, "*", lhs);
    }
    const magnitude = call("pow", call("abs", lhs), rhs);
    if (k % 2 === 0) {
      return magnitude.value;
    }
    return ctx.gen.emitBinaryOp(call("sign", lhs), "*", magnitude);
  },
  sideEffects: false
});
var quantizeToF16 = dualImpl({
  name: "quantizeToF16",
  signature: (arg) => {
    const candidates = [vec2f, vec3f, vec4f, f32];
    const uarg = unify([arg], candidates)?.[0];
    if (!uarg) {
      throw new SignatureNotSupportedError([arg], candidates);
    }
    return { argTypes: [uarg], returnType: uarg };
  },
  normalImpl: "CPU implementation for quantizeToF16 not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`quantizeToF16(${value})`,
  sideEffects: false
});
function cpuRadians(value) {
  assertKind(value, floatKind);
  if (typeof value === "number") {
    return value * Math.PI / 180;
  }
  throw new MissingCpuImplError(
    "CPU implementation for radians on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var radians = dualImpl({
  name: "radians",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuRadians,
  codegenImpl: (_ctx, [value]) => stitch`radians(${value})`,
  sideEffects: false
});
var reflect = dualImpl({
  name: "reflect",
  signature: (...args) => {
    const uargs = unify(args, anyFloatVec);
    if (!uargs) {
      throw new SignatureNotSupportedError(args, anyFloatVec);
    }
    return {
      argTypes: uargs,
      returnType: uargs[0]
    };
  },
  normalImpl: (e1, e2) => {
    assertKind([e1, e2], floatKind, true);
    assertEqualKinds(e1, e2);
    return sub2(e1, mul2(2 * dot(e2, e1), e2));
  },
  codegenImpl: (_ctx, [e1, e2]) => stitch`reflect(${e1}, ${e2})`,
  sideEffects: false
});
var refract = dualImpl({
  name: "refract",
  normalImpl: "CPU implementation for refract not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [e1, e2, e3]) => stitch`refract(${e1}, ${e2}, ${e3})`,
  signature: (e1, e2, _e3) => ({
    argTypes: [e1, e2, isHalfPrecisionSchema(e1) ? f16 : f32],
    returnType: e1
  }),
  sideEffects: false
});
var reverseBits = dualImpl({
  name: "reverseBits",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyConcreteInteger),
  normalImpl: "CPU implementation for reverseBits not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`reverseBits(${value})`,
  sideEffects: false
});
function cpuRound(value) {
  assertKind(value, floatKind);
  if (typeof value === "number") {
    const floor2 = Math.floor(value);
    if (value === floor2 + 0.5) {
      if (floor2 % 2 === 0) {
        return floor2;
      }
      return floor2 + 1;
    }
    return Math.round(value);
  }
  throw new MissingCpuImplError(
    "CPU implementation for round on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var round = dualImpl({
  name: "round",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuRound,
  codegenImpl: (_ctx, [value]) => stitch`round(${value})`,
  sideEffects: false
});
function cpuSaturate(value) {
  assertKind(value, floatKind);
  return generalizeFn((value2) => clampScalar(value2, 0, 1), [value]);
}
var saturate = dualImpl({
  name: "saturate",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuSaturate,
  codegenImpl: (ctx, [value]) => ctx.gen.emitCall("saturate", [], [value]),
  sideEffects: false
});
function cpuSign(e) {
  assertKind(e, signedKind);
  return generalizeFn(Math.sign, [e]);
}
var sign = dualImpl({
  name: "sign",
  signature: (arg) => {
    const candidates = [...anyFloat, i32, vec2i, vec3i, vec4i];
    const uarg = unify([arg], candidates)?.[0];
    if (!uarg) {
      throw new SignatureNotSupportedError([arg], candidates);
    }
    return { argTypes: [uarg], returnType: uarg };
  },
  normalImpl: cpuSign,
  codegenImpl: (_ctx, [e]) => stitch`sign(${e})`,
  sideEffects: false
});
function cpuSin(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.sin, [value]);
}
var sin = dualImpl({
  name: "sin",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuSin,
  codegenImpl: (_ctx, [value]) => stitch`sin(${value})`,
  sideEffects: false
});
function cpuSinh(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.sinh, [value]);
}
var sinh = dualImpl({
  name: "sinh",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuSinh,
  codegenImpl: (_ctx, [value]) => stitch`sinh(${value})`,
  sideEffects: false
});
function cpuSmoothstep(edge0, edge1, x) {
  assertKind([edge0, edge1, x], floatKind);
  assertEqualKinds(edge0, edge1, x);
  return generalizeFn(smoothstepScalar, [edge0, edge1, x]);
}
var smoothstep = dualImpl({
  name: "smoothstep",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuSmoothstep,
  codegenImpl: (_ctx, [edge0, edge1, x]) => stitch`smoothstep(${edge0}, ${edge1}, ${x})`,
  sideEffects: false
});
function cpuSqrt(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.sqrt, [value]);
}
var sqrt = dualImpl({
  name: "sqrt",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuSqrt,
  codegenImpl: (_ctx, [value]) => stitch`sqrt(${value})`,
  sideEffects: false
});
function cpuStep(edge, x) {
  assertKind([edge, x], floatKind);
  assertEqualKinds(edge, x);
  if (typeof edge === "number") {
    return edge <= x ? 1 : 0;
  }
  throw new MissingCpuImplError(
    "CPU implementation for step on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var step = dualImpl({
  name: "step",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuStep,
  codegenImpl: (_ctx, [edge, x]) => stitch`step(${edge}, ${x})`,
  sideEffects: false
});
function cpuTan(value) {
  assertKind(value, floatKind);
  if (typeof value === "number") {
    return Math.tan(value);
  }
  throw new MissingCpuImplError(
    "CPU implementation for tan on vectors not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues"
  );
}
var tan = dualImpl({
  name: "tan",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuTan,
  codegenImpl: (_ctx, [value]) => stitch`tan(${value})`,
  sideEffects: false
});
function cpuTanh(value) {
  assertKind(value, floatKind);
  return generalizeFn(Math.tanh, [value]);
}
var tanh = dualImpl({
  name: "tanh",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: cpuTanh,
  codegenImpl: (_ctx, [value]) => stitch`tanh(${value})`,
  sideEffects: false
});
function cpuTranspose(value) {
  assertKind(value, matrixKind);
  const schema = WORKAROUND_getSchema(value);
  const transposed = schema();
  const src = value.columns;
  const dst = transposed.columns;
  if (src.length === 2) {
    dst[0][0] = src[0][0];
    dst[0][1] = src[1][0];
    dst[1][0] = src[0][1];
    dst[1][1] = src[1][1];
  } else if (src.length === 3) {
    dst[0][0] = src[0][0];
    dst[0][1] = src[1][0];
    dst[0][2] = src[2][0];
    dst[1][0] = src[0][1];
    dst[1][1] = src[1][1];
    dst[1][2] = src[2][1];
    const dst2 = dst[2];
    dst2[0] = src[0][2];
    dst2[1] = src[1][2];
    dst2[2] = src[2][2];
  } else if (src.length === 4) {
    dst[0][0] = src[0][0];
    dst[0][1] = src[1][0];
    dst[0][2] = src[2][0];
    dst[0][3] = src[3][0];
    dst[1][0] = src[0][1];
    dst[1][1] = src[1][1];
    dst[1][2] = src[2][1];
    dst[1][3] = src[3][1];
    const dst2 = dst[2];
    dst2[0] = src[0][2];
    dst2[1] = src[1][2];
    dst2[2] = src[2][2];
    dst2[3] = src[3][2];
    const dst3 = dst[3];
    dst3[0] = src[0][3];
    dst3[1] = src[1][3];
    dst3[2] = src[2][3];
    dst3[3] = src[3][3];
  } else {
    assertExhaustive2(src, "std/numeric.ts#cpuTranspose");
  }
  return transposed;
}
var transpose = dualImpl({
  name: "transpose",
  signature: unaryIdentitySignature,
  normalImpl: cpuTranspose,
  codegenImpl: (_ctx, [e]) => stitch`transpose(${e})`,
  sideEffects: false
});
var trunc = dualImpl({
  name: "trunc",
  signature: /* @__PURE__ */ unifyRestrictedSignature(anyFloat),
  normalImpl: "CPU implementation for trunc not implemented yet. Please submit an issue at https://github.com/software-mansion/TypeGPU/issues",
  codegenImpl: (_ctx, [value]) => stitch`trunc(${value})`,
  sideEffects: false
});
function cpuIntdiv(lhs, rhs) {
  if (typeof lhs !== "number" || typeof rhs !== "number") {
    throw new Error("std.intdiv called with invalid arguments.");
  }
  return Math.trunc(Math.trunc(lhs) / Math.trunc(rhs));
}
var intdiv = dualImpl({
  name: "intdiv",
  signature: (lhs, rhs) => {
    const unified = unify([lhs, rhs], [i32, u32]);
    if (!unified) {
      throw new SignatureNotSupportedError([lhs, rhs], [i32, u32, abstractInt]);
    }
    return { argTypes: unified, returnType: unified[0] };
  },
  normalImpl: cpuIntdiv,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "/", rhs),
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/copy.ts
function cpuCopy(e) {
  if (isVecInstance(e) || isMatInstance(e)) {
    const schema = WORKAROUND_getSchema(e);
    return schema(e);
  }
  if (Array.isArray(e)) {
    return e.map(cpuCopy);
  }
  if (typeof e === "object" && e !== null) {
    return Object.fromEntries(Object.entries(e).map(([key, value]) => [key, cpuCopy(value)]));
  }
  return e;
}
var copy = dualImpl({
  name: "copy",
  signature: (arg) => {
    return {
      argTypes: [arg],
      returnType: arg
    };
  },
  normalImpl: cpuCopy,
  codegenImpl(_ctx, [a]) {
    return stitch`${a}`;
  },
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/boolean.ts
function correspondingBooleanVectorSchema(dataType) {
  if (dataType.type.includes("2")) {
    return vec2b;
  }
  if (dataType.type.includes("3")) {
    return vec3b;
  }
  return vec4b;
}
var allEq = dualImpl({
  name: "allEq",
  signature: (...argTypes) => ({ argTypes, returnType: bool }),
  normalImpl: (lhs, rhs) => cpuAll(cpuEq(lhs, rhs)),
  codegenImpl: (ctx, [lhs, rhs]) => stitch`all(${ctx.gen.emitBinaryOp(lhs, "==", rhs)})`,
  sideEffects: false
});
var cpuEq = (lhs, rhs) => {
  assertKind([lhs, rhs], numericOrBooleanKind);
  assertEqualKinds(lhs, rhs);
  return generalizeBoolFn((a, b) => a === b, [lhs, rhs]);
};
var eq = dualImpl({
  name: "eq",
  signature: (...argTypes) => ({
    argTypes,
    returnType: correspondingBooleanVectorSchema(argTypes[0])
  }),
  normalImpl: cpuEq,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "==", rhs),
  sideEffects: false
});
var ne = dualImpl({
  name: "ne",
  signature: (...argTypes) => ({
    argTypes,
    returnType: correspondingBooleanVectorSchema(argTypes[0])
  }),
  normalImpl: (lhs, rhs) => cpuNot(cpuEq(lhs, rhs)),
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "!=", rhs),
  sideEffects: false
});
var cpuLt = (lhs, rhs) => {
  assertKind([lhs, rhs], numericKind);
  assertEqualKinds(lhs, rhs);
  return generalizeBoolFn((a, b) => a < b, [lhs, rhs]);
};
var lt = dualImpl({
  name: "lt",
  signature: (...argTypes) => ({
    argTypes,
    returnType: correspondingBooleanVectorSchema(argTypes[0])
  }),
  normalImpl: cpuLt,
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "<", rhs),
  sideEffects: false
});
var le = dualImpl({
  name: "le",
  signature: (...argTypes) => ({
    argTypes,
    returnType: correspondingBooleanVectorSchema(argTypes[0])
  }),
  normalImpl: (lhs, rhs) => cpuOr(cpuLt(lhs, rhs), cpuEq(lhs, rhs)),
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, "<=", rhs),
  sideEffects: false
});
var gt = dualImpl({
  name: "gt",
  signature: (...argTypes) => ({
    argTypes,
    returnType: correspondingBooleanVectorSchema(argTypes[0])
  }),
  normalImpl: (lhs, rhs) => cpuAnd(cpuNot(cpuLt(lhs, rhs)), cpuNot(cpuEq(lhs, rhs))),
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, ">", rhs),
  sideEffects: false
});
var ge = dualImpl({
  name: "ge",
  signature: (...argTypes) => ({
    argTypes,
    returnType: correspondingBooleanVectorSchema(argTypes[0])
  }),
  normalImpl: (lhs, rhs) => cpuNot(cpuLt(lhs, rhs)),
  codegenImpl: (ctx, [lhs, rhs]) => ctx.gen.emitBinaryOp(lhs, ">=", rhs),
  sideEffects: false
});
function cpuNot(value) {
  assertKind(value, booleanKind);
  return generalizeBoolFn((a) => !a, [value]);
}
var not = dualImpl({
  name: "not",
  signature: (arg) => {
    if (!isBool(arg) && !isVecBool(arg)) {
      throw new SignatureNotSupportedError([arg], [bool, vec2b, vec3b, vec4b]);
    }
    return {
      argTypes: [arg],
      returnType: arg
    };
  },
  normalImpl: cpuNot,
  codegenImpl: (_ctx, [arg]) => stitch`!(${arg})`,
  sideEffects: false
});
var cpuOr = (lhs, rhs) => {
  assertKind([lhs, rhs], booleanKind);
  assertEqualKinds(lhs, rhs);
  return generalizeBoolFn((a, b) => a || b, [lhs, rhs]);
};
var or = dualImpl({
  name: "or",
  signature: (...argTypes) => ({ argTypes, returnType: argTypes[0] }),
  normalImpl: cpuOr,
  codegenImpl: (_ctx, [lhs, rhs]) => stitch`(${lhs} | ${rhs})`,
  sideEffects: false
});
var cpuAnd = (lhs, rhs) => cpuNot(cpuOr(cpuNot(lhs), cpuNot(rhs)));
var and = dualImpl({
  name: "and",
  signature: (...argTypes) => ({ argTypes, returnType: argTypes[0] }),
  normalImpl: cpuAnd,
  codegenImpl: (_ctx, [lhs, rhs]) => stitch`(${lhs} & ${rhs})`,
  sideEffects: false
});
var cpuAll = (value) => {
  assertKind(value, booleanKind);
  if (typeof value === "boolean") {
    return value;
  }
  return VectorOps.all[value.kind](value);
};
var all = dualImpl({
  name: "all",
  signature: (...argTypes) => ({ argTypes, returnType: bool }),
  normalImpl: cpuAll,
  codegenImpl: (_ctx, [value]) => stitch`all(${value})`,
  sideEffects: false
});
var any = dualImpl({
  name: "any",
  signature: (...argTypes) => ({ argTypes, returnType: bool }),
  normalImpl: (value) => !cpuAll(cpuNot(value)),
  codegenImpl: (_ctx, [arg]) => stitch`any(${arg})`,
  sideEffects: false
});
var isCloseTo = dualImpl({
  name: "isCloseTo",
  signature: (...args) => ({
    argTypes: args,
    returnType: bool
  }),
  // CPU implementation
  normalImpl: (lhs, rhs, precision = 0.01) => {
    assertKind([lhs, rhs], floatKind);
    assertEqualKinds(lhs, rhs);
    const componentResult = generalizeBoolFn(
      (lhs2, rhs2) => Math.abs(lhs2 - rhs2) < precision,
      [lhs, rhs]
    );
    return typeof componentResult === "boolean" ? componentResult : all(componentResult);
  },
  // GPU implementation
  codegenImpl: (_ctx, [lhs, rhs, precision = snip(
    0.01,
    f32,
    /* origin */
    "constant",
    false
  )]) => {
    if (isSnippetNumeric(lhs) && isSnippetNumeric(rhs)) {
      return stitch`(abs(f32(${lhs}) - f32(${rhs})) <= ${precision})`;
    }
    if (!isSnippetNumeric(lhs) && !isSnippetNumeric(rhs)) {
      return stitch`all(abs(${lhs} - ${rhs}) <= ${_ctx.gen.typeInstantiation(lhs.dataType, [coerceToSnippet(precision)])})`;
    }
    return "false";
  },
  sideEffects: false
});
function cpuSelect(f, t, cond) {
  assertKind([f, t], numericOrBooleanKind);
  assertEqualKinds(f, t);
  assertKind(cond, booleanKind);
  if (typeof cond === "boolean") {
    return cpuCopy(cond ? t : f);
  }
  if (!isVecInstance(f) || f.length !== cond.length) {
    throw new WgslTypeError(
      `Select shape '(${kindOf(f)}, ${kindOf(t)}, ${kindOf(cond)})' is invalid.`
    );
  }
  return generalizeFn((f2, t2, c) => c ? t2 : f2, [f, t, cond]);
}
var validSelectBranchTypes = [
  f32,
  f16,
  i32,
  u32,
  bool,
  vec2f,
  vec3f,
  vec4f,
  vec2h,
  vec3h,
  vec4h,
  vec2i,
  vec3i,
  vec4i,
  vec2u,
  vec3u,
  vec4u,
  vec2b,
  vec3b,
  vec4b
];
var select = dualImpl({
  name: "select",
  signature: (f, t, cond) => {
    const [uf, ut] = unify([f, t], validSelectBranchTypes) ?? [f, t];
    return { argTypes: [uf, ut, cond], returnType: uf };
  },
  normalImpl: cpuSelect,
  codegenImpl: (ctx, [f, t, cond]) => {
    const result = ctx.gen.emitCall("select", [], [f, t, cond]);
    if (!validSelectBranchTypes.includes(f.dataType) || !validSelectBranchTypes.includes(t.dataType)) {
      throw new Error(
        `'${result}' is invalid, std.select requires both branches to be either scalars or vectors.`
      );
    }
    if (f.dataType !== t.dataType) {
      const fStr = ctx.resolve(f.dataType);
      const tStr = ctx.resolve(t.dataType);
      throw new Error(
        `'${result}' is invalid, std.select requires both branches to be the same type, got [${fStr.value}, ${tStr.value}].`
      );
    }
    return result;
  },
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/sampler.ts
function sampler() {
  return {
    [$internal]: {},
    type: "sampler",
    [$repr]: void 0
  };
}
function comparisonSampler() {
  return {
    [$internal]: {},
    type: "sampler_comparison",
    [$repr]: void 0
  };
}
function isWgslSampler(value) {
  return !!value[$internal] && value.type === "sampler";
}
function isWgslComparisonSampler(value) {
  return !!value[$internal] && value.type === "sampler_comparison";
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/vertexLayout/connectAttributesToShader.ts
function isAttribute(value) {
  return typeof value?.format === "string";
}
function connectAttributesToShader(shaderInputLayout, attributes) {
  const usedVertexLayouts = [];
  if (isData(shaderInputLayout)) {
    if (!isAttribute(attributes)) {
      throw new Error(
        "Shader expected a single attribute, not a record of attributes to be passed in."
      );
    }
    usedVertexLayouts.push(attributes._layout);
    return {
      usedVertexLayouts,
      bufferDefinitions: [
        {
          arrayStride: attributes._layout.stride,
          stepMode: attributes._layout.stepMode,
          attributes: [
            {
              format: attributes.format,
              offset: attributes.offset,
              shaderLocation: getCustomLocation(shaderInputLayout) ?? 0
            }
          ]
        }
      ]
    };
  }
  const bufferDefinitions = [];
  const layoutToAttribListMap = /* @__PURE__ */ new WeakMap();
  let nextShaderLocation = 0;
  for (const [key, member] of Object.entries(shaderInputLayout)) {
    if (isBuiltin(member)) {
      continue;
    }
    const matchingAttribute = attributes[key];
    if (!matchingAttribute) {
      throw new Error(`An attribute by the name of '${key}' was not provided to the shader.`);
    }
    const layout = matchingAttribute._layout;
    let attribList = layoutToAttribListMap.get(layout);
    if (!attribList) {
      usedVertexLayouts.push(layout);
      attribList = [];
      bufferDefinitions.push({
        arrayStride: layout.stride,
        stepMode: layout.stepMode,
        attributes: attribList
      });
      layoutToAttribListMap.set(layout, attribList);
    }
    nextShaderLocation = getCustomLocation(member) ?? nextShaderLocation;
    attribList.push({
      format: matchingAttribute.format,
      offset: matchingAttribute.offset,
      shaderLocation: nextShaderLocation++
    });
  }
  return { usedVertexLayouts, bufferDefinitions };
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/resolve/resolveData.ts
var identityTypes = [
  "bool",
  "f32",
  "f16",
  "i32",
  "u32",
  "vec2f",
  "vec3f",
  "vec4f",
  "vec2h",
  "vec3h",
  "vec4h",
  "vec2i",
  "vec3i",
  "vec4i",
  "vec2u",
  "vec3u",
  "vec4u",
  "vec2<bool>",
  "vec3<bool>",
  "vec4<bool>",
  "mat2x2f",
  "mat3x3f",
  "mat4x4f",
  "texture_external"
];
function isIdentityType(data) {
  return identityTypes.includes(data.type);
}
function resolveStructProperty(ctx, [key, property]) {
  return `  ${getAttributesString(property)}${key}: ${ctx.resolve(property).value},
`;
}
function resolveStruct(ctx, struct2) {
  if (struct2[$internal].isAbstruct) {
    throw new Error("Cannot resolve abstract struct types to WGSL.");
  }
  const id = ctx.makeUniqueIdentifier(getName(struct2), "global");
  ctx.addDeclaration(
    `struct ${id} {
${Object.entries(struct2.propTypes).map((prop) => resolveStructProperty(ctx, prop)).join("")}}`,
    id
  );
  return id;
}
function resolveUnstruct(ctx, unstruct2) {
  const id = ctx.makeUniqueIdentifier(getName(unstruct2), "global");
  ctx.addDeclaration(
    `struct ${id} {
${Object.entries(unstruct2.propTypes).map(
      (prop) => isAttribute(prop[1]) ? resolveStructProperty(ctx, [prop[0], formatToWGSLType[prop[1].format]]) : resolveStructProperty(ctx, prop)
    ).join("")}
}`,
    id
  );
  return id;
}
function resolveArray(ctx, array) {
  const element = ctx.resolve(array.elementType).value;
  return array.elementCount === 0 ? `array<${element}>` : `array<${element}, ${array.elementCount}>`;
}
function resolveDisarray(ctx, disarray) {
  const element = ctx.resolve(
    isAttribute(disarray.elementType) ? formatToWGSLType[disarray.elementType.format] : disarray.elementType
  ).value;
  return disarray.elementCount === 0 ? `array<${element}>` : `array<${element}, ${disarray.elementCount}>`;
}
function resolveData(ctx, data) {
  if (isLooseData(data)) {
    if (data.type === "unstruct") {
      return resolveUnstruct(ctx, data);
    }
    if (data.type === "disarray") {
      return resolveDisarray(ctx, data);
    }
    if (data.type === "loose-decorated") {
      return ctx.resolve(isAttribute(data.inner) ? formatToWGSLType[data.inner.format] : data.inner).value;
    }
    return ctx.resolve(formatToWGSLType[data.type]).value;
  }
  if (isIdentityType(data)) {
    return data.type;
  }
  if (data.type === "struct") {
    return resolveStruct(ctx, data);
  }
  if (data.type === "array") {
    return resolveArray(ctx, data);
  }
  if (data.type === "atomic") {
    return `atomic<${resolveData(ctx, data.inner)}>`;
  }
  if (data.type === "decorated") {
    return ctx.resolve(data.inner).value;
  }
  if (data.type === "ptr") {
    if (data.addressSpace === "storage") {
      return `ptr<storage, ${ctx.resolve(data.inner).value}, ${data.access === "read-write" ? "read_write" : data.access}>`;
    }
    return `ptr<${data.addressSpace}, ${ctx.resolve(data.inner).value}>`;
  }
  if (data.type === "abstractInt" || data.type === "abstractFloat" || data.type === "void" || data.type === "u16") {
    throw new Error(`${data.type} has no representation in WGSL`);
  }
  if (isWgslStorageTexture(data)) {
    return `${data.type}<${data.format}, ${accessModeMap[data.access]}>`;
  }
  if (isWgslTexture(data)) {
    return data.type.startsWith("texture_depth") ? data.type : `${data.type}<${data.sampleType.type}>`;
  }
  if (isWgslComparisonSampler(data) || isWgslSampler(data)) {
    return data.type;
  }
  assertExhaustive2(data, "resolveData");
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/unroll/tgpuUnroll.ts
var UnrollableIterable = class {
  [$internal] = true;
  snippet;
  constructor(snippet) {
    this.snippet = snippet;
  }
  [$comptimeValueOf]() {
    const known = asComptime(this.snippet);
    return known ? { comptime: true, value: known.value } : { comptime: false };
  }
  [$resolve](ctx) {
    return ctx.resolveSnippet(this.snippet);
  }
};
var unroll = (() => {
  function jsImpl(iterable) {
    return iterable;
  }
  const impl2 = jsImpl;
  setName(impl2, "unroll");
  impl2.toString = () => "unroll";
  impl2[$internal] = true;
  impl2[$gpuCallable] = (_ctx, [value]) => {
    return withValue(new UnrollableIterable(value), value);
  };
  return impl2;
})();

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/jsPolyfills.ts
var mathToStd = /* @__PURE__ */ new Map([
  // -- one to one Math to WGSL correlation --
  [Math.abs, abs],
  [Math.acos, acos],
  [Math.acosh, acosh],
  [Math.asin, asin],
  [Math.asinh, asinh],
  [Math.atan, atan],
  [Math.atan2, atan2],
  [Math.atanh, atanh],
  [Math.ceil, ceil],
  [Math.cos, cos],
  [Math.cosh, cosh],
  [Math.exp, exp],
  [Math.floor, floor],
  [Math.fround, f32],
  [Math.clz32, countLeadingZeros],
  [Math.trunc, trunc],
  [Math.log, log],
  [Math.log2, log2],
  [Math.pow, pow2],
  [Math.sign, sign],
  [Math.sin, sin],
  [Math.sinh, sinh],
  [Math.sqrt, sqrt],
  [Math.tan, tan],
  [Math.tanh, tanh],
  // -- varying in Math and two arg in WGSL, but we support varying in std --
  [Math.max, max],
  [Math.min, min]
  // -- possible if we extend std --
  // [Math.cbrt, ???],
  // [Math.log10, ???],
  // [Math.log1p, ???],
  // [Math.f16round, ???],
  // [Math.hypot, ???],
  // [Math.expm1, ???],
  // -- skipped --
  // [Math.random, ???],
  // [Math.imul, ???],
  // [Math.round, ???], // round(2.5) is 3 in JS and 2 in WGSL
]);
var supportedLogOps = () => [console.log, console.debug, console.info, console.warn, console.error, console.clear];

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/array.ts
var sizeOfPointedToArray = (dataType) => isPtr(dataType) && isWgslArray(dataType.inner) ? dataType.inner.elementCount : 0;
var arrayLength = dualImpl({
  name: "arrayLength",
  signature: (arg) => {
    const ptrArg = isPtr(arg) ? arg : ptrFn(arg);
    return {
      argTypes: [ptrArg],
      returnType: sizeOfPointedToArray(ptrArg) > 0 ? abstractInt : u32
    };
  },
  normalImpl: (a) => isRef(a) ? a.$.length : a.length,
  codegenImpl(ctx, [a]) {
    const length2 = sizeOfPointedToArray(a.dataType);
    return length2 > 0 ? `${length2}` : ctx.gen.emitCall("arrayLength", [], [a]);
  },
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/range.ts
var range = comptime((start, end, step2 = 1) => {
  if (end === void 0) {
    end = start;
    start = 0;
  }
  if (!Number.isInteger(start)) {
    throw new Error(`'start' must be an integer, got ${start}`);
  }
  if (!Number.isInteger(end)) {
    throw new Error(`'end' must be an integer, got ${end}`);
  }
  if (!Number.isInteger(step2) || step2 === 0) {
    throw new Error(`'step' must be a non-zero integer, got ${step2}`);
  }
  const result = [];
  result.start = start;
  result.end = end;
  result.step = step2;
  if (Math.sign(step2) !== Math.sign(end - start)) {
    return result;
  }
  if (step2 > 0) {
    for (let i = start; i < end; i += step2) {
      result.push(i);
    }
  }
  if (step2 < 0) {
    for (let i = start; i > end; i += step2) {
      result.push(i);
    }
  }
  return result;
});
function isTgpuRange(value) {
  return Array.isArray(value) && "start" in value && "end" in value && "step" in value;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/forOfUtils.ts
function getLoopVarKind(elementSnippet) {
  return elementSnippet.origin === "constant-immutable-def" ? "const" : "let";
}
function getElementSnippet(iterableSnippet, index) {
  const elementSnippet = accessIndex(iterableSnippet, index);
  if (!elementSnippet) {
    throw new WgslTypeError("`for ... of ...` loops only support array or vector iterables");
  }
  return elementSnippet;
}
function getElementType(elementSnippet, iterableSnippet) {
  let elementType = elementSnippet.dataType;
  if (elementType === UnknownData) {
    throw new WgslTypeError(
      `The elements in iterable '${stringifySnippet(iterableSnippet)}' are of unknown type`
    );
  }
  if (isNaturallyEphemeral(elementSnippet.dataType) || !isAddressableOrigin(elementSnippet.origin)) {
    return elementType;
  }
  if (!isPtr(elementType)) {
    const ptrType = createPtrFromOrigin(
      elementSnippet.origin,
      concretize(elementType)
    );
    invariant(ptrType !== void 0, `Creating pointer type from origin ${elementSnippet.origin}`);
    elementType = ptrType;
  }
  return implicitFrom(elementType);
}
function getRangeSnippets(ctx, iterableSnippet, unroll2 = false) {
  const { value, dataType } = iterableSnippet;
  if (isTgpuRange(value)) {
    const { start, end, step: step2 } = value;
    const dataType2 = [start, end, step2].every((v) => v >= 0) ? u32 : i32;
    return {
      start: snip(start, dataType2, "constant", false),
      end: snip(end, dataType2, "constant", false),
      step: snip(step2, dataType2, "constant", false),
      comparison: step2 < 0 ? ">" : "<"
    };
  }
  if (iterableSnippet.possibleSideEffects) {
    throw new Error(
      "`for ... of ...` loops do not support iterables with possible side effects. Store the iterable in a variable first."
    );
  }
  if (!unroll2 && !isStoredInMemory(iterableSnippet)) {
    throw new Error(
      `\`for ... of ...\` loops only support std.range or iterables stored in variables.
-----
You can wrap iterable with \`tgpu.unroll(...)\`. If iterable is known at comptime, the loop will be unrolled.
-----`
    );
  }
  const defaults = {
    start: snip(0, u32, "constant", false),
    step: snip(1, u32, "constant", false),
    comparison: "<"
  };
  if (isWgslArray(dataType)) {
    return {
      ...defaults,
      end: dataType.elementCount > 0 ? snip(dataType.elementCount, u32, "constant", false) : arrayLength[$gpuCallable](ctx, [iterableSnippet])
    };
  }
  if (isVec(dataType)) {
    return {
      ...defaults,
      end: snip(dataType.componentCount, u32, "constant", false)
    };
  }
  if (unroll2) {
    if (Array.isArray(value)) {
      return {
        ...defaults,
        end: snip(value.length, u32, "constant", false)
      };
    }
    if (value instanceof ArrayExpression) {
      return {
        ...defaults,
        end: snip(value.elements.length, u32, "constant", false)
      };
    }
  }
  throw new WgslTypeError("`for ... of ...` loops only support array or vector iterables");
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/declare/tgpuDeclare.ts
function declare(declaration) {
  return new TgpuDeclareImpl(declaration);
}
var TgpuDeclareImpl = class _TgpuDeclareImpl {
  #externals;
  #declaration;
  constructor(declaration) {
    this.#declaration = declaration;
  }
  static {
    _TgpuDeclareImpl.prototype[$internal] = true;
    makeDereferenceable(
      makeResolvable(_TgpuDeclareImpl.prototype, {
        asString() {
          return `declare: ${this.#declaration}`;
        },
        resolve(ctx) {
          const replacedDeclaration = replaceExternalsInWgsl(
            ctx,
            this.#externals ?? {},
            this.#declaration
          );
          ctx.addDeclaration(replacedDeclaration);
          return snip(
            "",
            Void,
            /* origin */
            "constant"
          );
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              Void,
              /* origin */
              "constant",
              /* possibleSideEffects */
              false
            );
          }
        },
        normalMode: { get() {
        } }
      }
    );
  }
  $uses(dependencyMap) {
    if (this.#externals !== void 0) {
      throw new Error(
        "Cannot call '$uses' multiple times. If you wish to override dependencies, use slots or accessors instead."
      );
    }
    this.#externals = dependencyMap;
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/wgslGenerator.ts
var { NodeTypeCatalog: NODE2 } = src_exports;
var parenthesizedOps = [
  "==",
  "!=",
  "===",
  "!==",
  "<",
  "<=",
  ">",
  ">=",
  "<<",
  ">>",
  ">>>",
  "+",
  "-",
  "*",
  "/",
  "%",
  "|",
  "^",
  "&"
];
var binaryLogicalOps = ["&&", "||", "==", "!=", "===", "!==", "<", "<=", ">", ">="];
var binaryRelationalOpToStdMap = {
  "===": eq.toString(),
  "!==": ne.toString(),
  "<": lt.toString(),
  "<=": le.toString(),
  ">": gt.toString(),
  ">=": ge.toString()
};
var bitShiftOps = ["<<", ">>", "<<=", ">>=", ">>>", ">>>="];
var OP_MAP = {
  //
  // binary
  //
  "===": "==",
  "!==": "!=",
  ">>>": ">>",
  get in() {
    throw new Error("The `in` operator is unsupported in TypeGPU functions.");
  },
  get instanceof() {
    throw new Error("The `instanceof` operator is unsupported in TypeGPU functions.");
  },
  get "|>"() {
    throw new Error("The `|>` operator is unsupported in TypeGPU functions.");
  },
  //
  // logical
  //
  get "??"() {
    throw new Error("The `??` operator is unsupported in TypeGPU functions.");
  },
  //
  // assignment
  //
  ">>>=": ">>=",
  get "**="() {
    throw new Error("The `**=` operator is unsupported in TypeGPU functions.");
  },
  get "??="() {
    throw new Error("The `??=` operator is unsupported in TypeGPU functions.");
  },
  get "&&="() {
    throw new Error("The `&&=` operator is unsupported in TypeGPU functions.");
  },
  get "||="() {
    throw new Error("The `||=` operator is unsupported in TypeGPU functions.");
  }
};
function operatorToType(lhs, op, rhs) {
  if (!rhs) {
    if (op === "!") {
      return bool;
    }
    return lhs;
  }
  if (binaryLogicalOps.includes(op)) {
    return bool;
  }
  if (op === "=") {
    return rhs;
  }
  return lhs;
}
var unaryOpCodeToCodegen = {
  "-": neg[$gpuCallable].bind(neg),
  void: () => snip(void 0, Void, "constant", false),
  "!": (ctx, [argExpr]) => {
    if (argExpr === void 0) {
      throw new Error("The unary operator `!` expects 1 argument, but 0 were provided.");
    }
    const knownArg = asComptime(argExpr);
    if (knownArg) {
      return snip(!knownArg.value, bool, "constant", false);
    }
    const argStr = ctx.resolveSnippet(argExpr).value;
    if (!isBool(argExpr.dataType)) {
      throw new WgslTypeError(
        `Unary operator ! requires boolean operand. Got '${stringifySnippet(argExpr)}' of type ${String(argExpr.dataType)}.${isVecBool(argExpr.dataType) ? ` For component-wise negation, use 'std.${not.toString()}'.` : ""}`
      );
    }
    return snip(`!(${argStr})`, bool, "runtime", argExpr.possibleSideEffects);
  }
};
var binaryOpCodeToCodegen = {
  "+": add2[$gpuCallable].bind(add2),
  "-": sub2[$gpuCallable].bind(sub2),
  "*": mul2[$gpuCallable].bind(mul2),
  "/": div2[$gpuCallable].bind(div2),
  "**": powOperator[$gpuCallable].bind(powOperator)
};
var usageToVarTemplateMap = {
  private: "private",
  workgroup: "workgroup",
  uniform: "uniform",
  mutable: "storage, read_write",
  readonly: "storage, read",
  immediate: "immediate"
};
var functionInitialBlockDepth = 2;
var switchDefault = snip("default", UnknownData, "constant");
function schemaWrappingSuggestion(declaration, rhs, value) {
  if (value === null || value === void 0 || typeof value === "string") {
    return "";
  }
  return `
-----
- Try using or defining a schema that matches your desired value the most, and wrap the value with it: '${declaration} = Schema(${rhs})'
-----`;
}
var WgslGenerator = class _WgslGenerator {
  #ctx = void 0;
  // used to detect `continue` and `break` nodes in loop body, as well as label
  // unrolled blocks with comments
  #unrollingChain = [];
  static {
    _WgslGenerator.prototype.languageKey = "wgsl";
  }
  initGenerator(ctx) {
    if (this.#ctx !== void 0) {
      throw new Error(
        `Cannot initialize shader generators twice. Create one generator per resolution.`
      );
    }
    this.#ctx = ctx;
  }
  get ctx() {
    if (!this.#ctx) {
      throw new Error(
        "WGSL Generator has not yet been initialized. Please call initialize(ctx) before using the generator."
      );
    }
    return this.#ctx;
  }
  _block([_, statementNodes], allowInlining, externalMap) {
    this.ctx.pushBlockScope();
    try {
      if (externalMap) {
        const externals = Object.fromEntries(
          Object.entries(externalMap).map(([id, value]) => [id, coerceToSnippet(value)])
        );
        this.ctx.setBlockExternals(externals);
      }
      let body = "";
      let definesInNearestScope = false;
      let endsWithControlFlow;
      this.ctx.indent();
      for (const statementNode of statementNodes) {
        const statement = this._statement(statementNode);
        if (statement.code.length > 0) {
          body += `${statement.code}
`;
        }
        definesInNearestScope ||= statement.definesInNearestScope ?? false;
        if (statement.endsWithControlFlow !== void 0) {
          endsWithControlFlow = statement.endsWithControlFlow;
          break;
        }
      }
      this.ctx.dedent();
      const willInline = allowInlining && !definesInNearestScope;
      if (this.ctx.blockDepth === functionInitialBlockDepth) {
        body = body.replace(/[ ]*return\s*;\s*$/u, "");
      }
      if (body === "") {
        return { code: "", endsWithControlFlow, definesInNearestScope: false };
      }
      if (willInline) {
        return {
          code: this.ctx.getDedented(body.trim()),
          endsWithControlFlow,
          definesInNearestScope
        };
      }
      return {
        code: `{
${body}${this.ctx.pre}}`,
        endsWithControlFlow,
        // all defines will be scoped to the newly generated block
        definesInNearestScope: false
      };
    } finally {
      this.ctx.popBlockScope();
    }
  }
  _blockStatement(block, externalMap) {
    const { code, ...properties } = this._block(
      block,
      /* allowInlining */
      true,
      externalMap
    );
    if (code === "") {
      return { ...properties, code: "" };
    }
    return { ...properties, code: `${this.ctx.pre}${code}` };
  }
  refVariable(id, dataType) {
    const varName = this.ctx.makeUniqueIdentifier(id, "block");
    const ptrType = ptrFn(dataType);
    const snippet = snip(
      new RefOperator(snip(varName, dataType, "function", false), ptrType),
      ptrType,
      "function",
      false
    );
    this.ctx.defineVariable(id, snippet);
    return varName;
  }
  /**
   * Creates a variable declaration string.
   * `keyword` may be a placeholder filled in later.
   */
  _emitVarDecl(keyword, name, _dataType, rhsStr) {
    return `${this.ctx.pre}${keyword} ${name} = ${rhsStr};`;
  }
  _identifier(id) {
    if (!id) {
      throw new Error("Cannot resolve an empty identifier");
    }
    if (id === "undefined") {
      return snip(void 0, Void, "constant", false);
    }
    const res = this.ctx.getById(id);
    if (!res) {
      throw new Error(`Identifier ${id} not found`);
    }
    return res;
  }
  _emitSwitchStatement(discriminantExpr, groupedCaseExprs) {
    const cases = groupedCaseExprs.map(([tests, consequent]) => {
      const last = consequent.at(-1);
      if (last && /^\s*break\s*;\s*$/.test(last.code) && last.endsWithControlFlow === "break") {
        consequent.pop();
      }
      const resolvedConsequent = consequent.map((s) => s.code).join("\n");
      return { tests, resolvedConsequent };
    });
    if (cases.flatMap(({ tests }) => tests).every((test) => test !== switchDefault)) {
      cases.push({ tests: [switchDefault], resolvedConsequent: "" });
    }
    const onlyCase = cases.length === 1 ? cases.at(0) : void 0;
    if (asComptime(discriminantExpr) !== void 0 && onlyCase && onlyCase.tests.length === 1 && onlyCase.tests.at(0) === switchDefault) {
      const { resolvedConsequent } = onlyCase;
      if (!/\bbreak\b/.test(resolvedConsequent)) {
        return `${this.ctx.pre}{
${this.ctx.getDedented(resolvedConsequent)}
${this.ctx.pre}}`;
      }
    }
    this.ctx.indent();
    const resolvedCases = cases.map(({ tests, resolvedConsequent }) => {
      const resolvedTests = tests.map((test) => test.value === "default" ? "default" : this.ctx.resolveSnippet(test).value).join(", ");
      return `${this.ctx.pre}case ${resolvedTests}: {
${resolvedConsequent}
${this.ctx.pre}}`;
    });
    this.ctx.dedent();
    const body = resolvedCases.join("\n");
    return stitch`${this.ctx.pre}switch ${discriminantExpr} {\n${body}\n${this.ctx.pre}}`;
  }
  _callShellless(callee, args) {
    const isGeneric = isGenericFn(callee);
    const slotPairs = isGeneric ? callee[$providing]?.pairs ?? [] : [];
    const callback = isGeneric ? callee[$internal].inner : callee;
    const shelllessCall = this.ctx.withRenamed(
      callback,
      getName(callee),
      () => this.ctx.withSlots(slotPairs, () => {
        const shellless = this.ctx.shelllessRepo.get(callback, args);
        if (!shellless) {
          return void 0;
        }
        const converted = args.map((s, idx) => {
          const argType = shellless.argTypes[idx];
          return tryConvertSnippet(
            this.ctx,
            s,
            argType,
            /* verbose */
            false
          );
        });
        return this.ctx.withResetIndentLevel(() => {
          const snippet = this.ctx.resolve(shellless);
          return snip(
            stitch`${snippet.value}(${converted})`,
            snippet.dataType,
            /* origin */
            "runtime"
          );
        });
      })
    );
    return shelllessCall;
  }
  /**
   * A wrapper for `_expression` that updates `ctx.expectedType` while generating.
   * The result is NOT converted to the expected type.
   */
  _expressionWithTypeSuggestion(expression, expectedType) {
    const prevExpectedType = this.ctx.expectedType;
    this.ctx.expectedType = expectedType;
    try {
      return this._expression(expression);
    } finally {
      this.ctx.expectedType = prevExpectedType;
    }
  }
  /**
   * Like `_expressionWithTypeSuggestion`, but also tries to convert the result
   * when it does not match the expected type.
   */
  _expressionWithTypeConversion(expression, expectedType) {
    const result = this._expressionWithTypeSuggestion(expression, expectedType);
    if (expectedType instanceof AutoStruct) {
      return result;
    }
    return setSourceNode(tryConvertSnippet(this.ctx, result, expectedType), expression);
  }
  /**
   * @param calleeSnippet The snippet the callee was produced from, used for more descriptive errors.
   */
  call(_callee, args, calleeSnippet) {
    const callee = mathToStd.get(_callee) ?? _callee;
    if (supportedLogOps().includes(callee)) {
      return this.ctx.generateLog(callee, args);
    }
    if (callee === constant) {
      throw new Error(
        "Constants cannot be defined within TypeGPU function scope. To address this, move the constant definition outside the function scope."
      );
    }
    if (isInfixDispatch(callee)) {
      if (!args[0]) {
        throw new WgslTypeError(
          `An infix operator '${getName(callee.operator)}' was called without any arguments`
        );
      }
      const lhs = coerceToSnippet(callee.lhs);
      const rhs = args[0];
      return callee.operator[$gpuCallable](this.ctx, [lhs, rhs]);
    }
    if (isGPUCallable(callee)) {
      const strictSignature = callee[$gpuCallableStrictSignature];
      let convertedArguments;
      if (strictSignature) {
        convertedArguments = args.map((arg, i) => {
          const argType = strictSignature.argTypes[i];
          if (!argType) {
            return arg;
          }
          const converted = tryConvertSnippet(this.ctx, arg, argType);
          const sourceNode = getSourceNode(arg);
          return sourceNode !== void 0 ? setSourceNode(converted, sourceNode) : converted;
        });
      } else {
        convertedArguments = args;
      }
      try {
        return callee[$gpuCallable](this.ctx, convertedArguments);
      } catch (err) {
        if (err instanceof ResolutionError) {
          throw err;
        }
        throw new ResolutionError(err, [
          {
            toString: () => `fn:${getName(callee)}`
          }
        ]);
      }
    }
    if (!isMarkedInternal(callee) || isGenericFn(callee)) {
      const result = this._callShellless(callee, args);
      if (result) {
        return result;
      }
    }
    const maybeMathMethod = Object.getOwnPropertyNames(Math).find(
      (prop) => Math[prop] === callee
    );
    if (maybeMathMethod) {
      throw new Error(
        `Unsupported Math functionality 'Math.${maybeMathMethod}()'. Use an std alternative, or implement the function manually.`
      );
    }
    const maybeConsoleMethod = Object.getOwnPropertyNames(console).find(
      (prop) => console[prop] === callee
    );
    if (maybeConsoleMethod) {
      throw new Error(`Unsupported console functionality 'console.${maybeConsoleMethod}()'.`);
    }
    throw new Error(
      `Function '${getName(callee) ?? (calleeSnippet ? stringifySnippet(calleeSnippet) : String(callee))}' is not marked with the 'use gpu' directive and cannot be used in a shader`
    );
  }
  _expression(expression) {
    return setSourceNode(this._expressionImpl(expression), expression);
  }
  _expressionImpl(expression) {
    if (isId(expression)) {
      return this._identifier(extractId(expression));
    }
    if (isBool2(expression)) {
      return snip(
        extractBool(expression),
        bool,
        /* origin */
        "constant",
        false
      );
    }
    if (expression[0] === NODE2.logicalExpr) {
      const [_, lhs, op, rhs] = expression;
      const lhsExpr = this._expression(lhs);
      const knownLhs = asComptime(lhsExpr);
      if (knownLhs) {
        const castToBool = isBool(this.ctx.expectedType);
        const evalRhs = op === "&&" ? knownLhs.value : !knownLhs.value;
        if (!evalRhs) {
          return castToBool ? snip(op === "||", bool, "constant", false) : coerceToSnippet(knownLhs.value);
        }
        const rhsExpr2 = this._expression(rhs);
        const knownRhs = asComptime(rhsExpr2);
        if (knownRhs) {
          const rhsSnippet = coerceToSnippet(knownRhs.value);
          return castToBool ? tryConvertSnippet(this.ctx, rhsSnippet, bool, false) : rhsSnippet;
        }
        if (rhsExpr2.dataType === UnknownData) {
          throw new WgslTypeError(
            `Right-hand side '${stringifySnippet(rhsExpr2)}' of '${op}' is of unknown type.`
          );
        }
        return castToBool ? tryConvertSnippet(this.ctx, rhsExpr2, bool, false) : rhsExpr2;
      }
      const rhsExpr = this._expression(rhs);
      if (lhsExpr.dataType === UnknownData) {
        throw new WgslTypeError(
          `Left-hand side '${stringifySnippet(lhsExpr)}' of '${op}' is of unknown type.`
        );
      }
      if (!asComptime(rhsExpr) && rhsExpr.dataType === UnknownData) {
        throw new WgslTypeError(
          `Right-hand side '${stringifySnippet(rhsExpr)}' of '${op}' is of unknown type.`
        );
      }
      if (!isBool(lhsExpr.dataType) || !isBool(rhsExpr.dataType)) {
        throw new WgslTypeError(
          `Logical expression '${stringifyNode(expression)}' requires boolean operands. Got '${String(lhsExpr.dataType)}' and '${String(rhsExpr.dataType)}'.`
        );
      }
      const lhsStr = this.ctx.resolveSnippet(lhsExpr).value;
      const rhsStr = this.ctx.resolveSnippet(rhsExpr).value;
      return snip(
        `(${lhsStr} ${op} ${rhsStr})`,
        bool,
        "runtime",
        lhsExpr.possibleSideEffects || rhsExpr.possibleSideEffects
      );
    }
    if (expression[0] === NODE2.binaryExpr || expression[0] === NODE2.assignmentExpr) {
      const [exprType, lhs, op, rhs] = expression;
      const lhsExpr = this._expression(lhs);
      const rhsExpr = this._expression(rhs);
      if (rhsExpr.value instanceof RefOperator) {
        throw new WgslTypeError(
          `Cannot assign a ref to an existing variable '${stringifyNode(lhs)}', define a new variable instead.`
        );
      }
      if (op === "==") {
        throw new Error("Please use the === operator instead of ==");
      }
      if (op === "!=") {
        throw new Error("Please use the !== operator instead of !=");
      }
      const stdBinaryRelationalOp = binaryRelationalOpToStdMap[op];
      const knownLhs = stdBinaryRelationalOp && asComptime(lhsExpr);
      const knownRhs = knownLhs && asComptime(rhsExpr);
      if (stdBinaryRelationalOp && knownLhs && knownRhs) {
        const left = knownLhs.value;
        const right = knownRhs.value;
        switch (op) {
          case "===":
            return snip(left === right, bool, "constant", false);
          case "!==":
            return snip(left !== right, bool, "constant", false);
        }
        if (typeof left !== "number" || typeof right !== "number") {
          const bothVectors = isVec(lhsExpr.dataType) && isVec(rhsExpr.dataType);
          throw new WgslTypeError(
            `Comparison '${stringifyNode(expression)}' requires numeric operands.${bothVectors ? ` For component-wise comparison, use 'std.${stdBinaryRelationalOp}'.` : ""}`
          );
        }
        switch (op) {
          case "<":
            return snip(left < right, bool, "constant", false);
          case "<=":
            return snip(left <= right, bool, "constant", false);
          case ">":
            return snip(left > right, bool, "constant", false);
          case ">=":
            return snip(left >= right, bool, "constant", false);
        }
      }
      if (lhsExpr.dataType === UnknownData) {
        throw new WgslTypeError(
          `Left-hand side '${stringifySnippet(lhsExpr)}' of '${op}' is of unknown type.`
        );
      }
      if (rhsExpr.dataType === UnknownData) {
        throw new WgslTypeError(
          `Right-hand side '${stringifySnippet(rhsExpr)}' of '${op}' is of unknown type.`
        );
      }
      const codegen = binaryOpCodeToCodegen[op];
      if (codegen) {
        return codegen(this.ctx, [lhsExpr, rhsExpr]);
      }
      let convLhs;
      let convRhs;
      if (bitShiftOps.includes(op)) {
        const lhsDataType = lhsExpr.dataType;
        if (!isInteger(lhsDataType) && !isIntegerVec(lhsDataType)) {
          throw new WgslTypeError(
            `Expression: ${stringifyNode(expression)}
Left-hand side of '${op}' must be an integer or vector of integers.
Got ${this.ctx.resolve(lhsDataType).value}.`
          );
        }
        const lhsPrimitive = isVec(lhsDataType) ? lhsDataType.primitive : lhsDataType;
        if ([">>>", ">>>="].includes(op) && lhsPrimitive.type !== "u32") {
          throw new WgslTypeError(
            `Expression: ${stringifyNode(expression)}
Left-hand side of '${op}' must be an unsigned integer or vector of unsigned integers.
Got ${this.ctx.resolve(lhsDataType).value}.
Use ${op.slice(1)} instead.`
          );
        }
        if ([">>", ">>="].includes(op) && lhsPrimitive.type === "u32") {
          logger.warn(
            "deprecated",
            `
Expression: ${stringifyNode(expression)}
Using u32 or vecN<u32> as left-hand side of ${op} is deprecated.
Use >${op} instead.`
          );
        }
        let rhsTarget;
        if (isVec(lhsDataType)) {
          const cc = lhsDataType.componentCount;
          rhsTarget = cc === 2 ? vec2u : cc === 3 ? vec3u : vec4u;
        } else {
          rhsTarget = u32;
        }
        convRhs = tryConvertSnippet(this.ctx, rhsExpr, rhsTarget, false);
        convLhs = lhsExpr;
      } else {
        const forcedType = exprType === NODE2.assignmentExpr ? [lhsExpr.dataType] : void 0;
        [convLhs, convRhs] = convertToCommonType(this.ctx, [lhsExpr, rhsExpr], forcedType) ?? [
          lhsExpr,
          rhsExpr
        ];
      }
      const type = operatorToType(convLhs.dataType, op, convRhs.dataType);
      if (exprType === NODE2.assignmentExpr) {
        this.validateSnippetMutation(convLhs, expression);
        this.tryMarkModified(lhs);
        if (op === "=" && isStoredInMemory(rhsExpr) && !isNaturallyEphemeral(rhsExpr.dataType)) {
          throw new WgslTypeError(
            `'${stringifyNode(expression)}' is invalid, because references cannot be assigned.
-----
Try '${stringifyNode(lhs)} = ${this.ctx.resolve(unptr(rhsExpr.dataType)).value}(${stringifyNode(rhs)})' to copy the value instead.
-----`
          );
        }
      }
      if (stdBinaryRelationalOp) {
        const equalityCheck = ["===", "!=="].includes(op);
        const correctOperandTypes = isNumericSchema(convLhs.dataType) && isNumericSchema(convRhs.dataType) || equalityCheck && isBool(convLhs.dataType) && isBool(convRhs.dataType);
        if (!correctOperandTypes) {
          const bothVectors = isVec(convLhs.dataType) && isVec(convRhs.dataType);
          throw new WgslTypeError(
            `Comparison '${stringifyNode(expression)}' requires numeric${equalityCheck ? " or boolean" : ""} operands. Got '${String(convLhs.dataType)}' and '${String(convRhs.dataType)}'.${bothVectors ? ` For component-wise comparison, use 'std.${stdBinaryRelationalOp}'.` : ""}`
          );
        }
      }
      return snip(
        this.emitBinaryOp(convLhs, OP_MAP[op] ?? op, convRhs),
        type,
        // Result of an operation, so not a reference to anything
        /* origin */
        "runtime",
        exprType === NODE2.assignmentExpr || lhsExpr.possibleSideEffects || rhsExpr.possibleSideEffects
      );
    }
    if (expression[0] === NODE2.postUpdate) {
      throw new Error(
        `'${stringifyNode(expression)}' is invalid because update is only allowed as a statement.`
      );
    }
    if (expression[0] === NODE2.unaryExpr) {
      const [_, op, arg] = expression;
      const argExpr = this._expression(arg);
      const codegen = unaryOpCodeToCodegen[op];
      if (codegen) {
        return codegen(this.ctx, [argExpr]);
      }
      const argStr = this.ctx.resolveSnippet(argExpr).value;
      const type = operatorToType(argExpr.dataType, op);
      return snip(
        `${op}${argStr}`,
        type,
        /* origin */
        "runtime",
        argExpr.possibleSideEffects
      );
    }
    if (expression[0] === NODE2.memberAccess) {
      const [_, targetNode, propertyNode] = expression;
      const target = this._expression(targetNode);
      const property = extractId(propertyNode);
      const accessed = accessProp(target, property);
      if (!accessed) {
        throw new Error(`Property '${property}' not found on '${stringifyNode(targetNode)}'`);
      }
      return accessed;
    }
    if (expression[0] === NODE2.indexAccess) {
      const [_, targetNode, propertyNode] = expression;
      const target = this._expression(targetNode);
      const inProperty = this._expression(propertyNode);
      const property = convertToCommonType(
        this.ctx,
        [inProperty],
        [u32, i32],
        /* verbose */
        false
      )?.[0] ?? inProperty;
      const accessed = accessIndex(target, property);
      if (!accessed) {
        throw new Error(
          `Index access '${stringifyNode(expression)}' is invalid. If the value is an array, to address this, consider one of the following approaches: (1) declare the array using 'tgpu.const', (2) store the array in a buffer, or (3) define the array within the GPU function scope.`
        );
      }
      return accessed;
    }
    if (expression[0] === NODE2.numericLiteral) {
      const type = typeof expression[1] === "string" ? numericLiteralToSnippet(parseNumericString(expression[1])) : numericLiteralToSnippet(expression[1]);
      invariant(type, () => `Expected ${stringifyNode(expression)} to be valid numeric literal`);
      return type;
    }
    if (expression[0] === NODE2.call) {
      const [_, calleeNode, argNodes] = expression;
      const _callee = this._expression(calleeNode);
      const callee = mathToStd.get(_callee.value) ?? _callee.value;
      if ((callee === _ref || callee === unroll) && argNodes[0]) {
        this.tryMarkModified(argNodes[0]);
      }
      let args;
      if (isGPUCallable(callee) && callee[$gpuCallableStrictSignature]) {
        const strictSignature = callee[$gpuCallableStrictSignature];
        args = argNodes.map((arg, i) => {
          const argType = strictSignature.argTypes[i];
          if (!argType) {
            const length2 = strictSignature.argTypes.length;
            throw new WgslTypeError(
              `Call '${stringifyNode(expression)}' is invalid, the function expected at most ${length2} argument${length2 === 1 ? "" : "s"}`
            );
          }
          return this._expressionWithTypeSuggestion(arg, argType);
        });
      } else {
        args = argNodes.map((arg) => this._expression(arg));
      }
      return this.call(callee, args, _callee);
    }
    if (expression[0] === NODE2.objectExpr) {
      const properties = Array.isArray(expression[1]) ? expression[1] : Object.entries(expression[1]).map(
        ([key, value]) => [key, value, false]
      );
      const seenKeys = /* @__PURE__ */ new Map();
      const resolveUniqueKey = (prop) => {
        const key = this._resolveObjectPropertyKey(prop);
        const dupProp = seenKeys.get(key);
        if (dupProp) {
          throw new WgslTypeError(
            `Duplicate object property key found: '${stringifyObjectProperty(dupProp)}' and '${stringifyObjectProperty(prop)}'.`
          );
        }
        seenKeys.set(key, prop);
        return key;
      };
      const structType = this.ctx.expectedType;
      if (structType instanceof AutoStruct) {
        const keySnippetPairs = properties.map((prop) => {
          const key = resolveUniqueKey(prop);
          const value = prop[1];
          let accessed = structType.accessProp(key);
          let expr;
          if (accessed) {
            expr = this._expressionWithTypeConversion(value, accessed.type);
          } else {
            expr = this._expression(value);
            if (expr.dataType === UnknownData) {
              throw new WgslTypeError(
                `Value '${stringifySnippet(expr)}' of property '${key}' in object literal is of unknown type.`
              );
            }
            accessed = structType.provideProp(key, unptr(concretize(expr.dataType)));
          }
          return [accessed.prop, expr];
        });
        const entries = Object.fromEntries(keySnippetPairs);
        const completeStruct = structType.completeStruct;
        const convertedSnippets = convertStructValues(this.ctx, completeStruct, entries);
        return snip(
          stitch`${this.ctx.resolve(structType).value}(${convertedSnippets})`,
          completeStruct,
          /* origin */
          "runtime"
        );
      }
      if (isWgslStruct(structType)) {
        const entries = {};
        const keysWithSideEffectsInSourceOrder = [];
        for (const prop of properties) {
          const key = resolveUniqueKey(prop);
          const value = prop[1];
          const propType = structType.propTypes[key];
          if (propType === void 0) {
            const expr2 = this._expression(value);
            if (expr2.possibleSideEffects) {
              logger.warn(
                "suspicious",
                `Object property '${stringifyObjectProperty(prop)}' in '${stringifyNode(expression)}' does not exist on type '${String(structType)}'.
The generated shader will omit it, so its runtime side effects will not occur.`
              );
            }
            continue;
          }
          const expr = this._expressionWithTypeConversion(value, propType);
          entries[key] = expr;
          if (expr.possibleSideEffects) {
            keysWithSideEffectsInSourceOrder.push(key);
          }
        }
        for (const key of Object.keys(structType.propTypes)) {
          if (entries[key] === void 0) {
            throw new WgslTypeError(
              `Missing property ${key} in object literal for struct ${structType}`
            );
          }
        }
        const keysWithSideEffectsInSchemaOrder = Object.keys(structType.propTypes).filter(
          (key) => entries[key].possibleSideEffects
        );
        const changesSideEffectsOrder = keysWithSideEffectsInSourceOrder.some(
          (key, index) => key !== keysWithSideEffectsInSchemaOrder[index]
        );
        if (changesSideEffectsOrder) {
          logger.warn(
            "suspicious",
            `Properties with possible side effects in '${stringifyNode(expression)}' do not match '${String(structType)}' declaration order:

  Source order:           [${keysWithSideEffectsInSourceOrder.join(", ")}]
  Declaration order:      [${keysWithSideEffectsInSchemaOrder.join(", ")}]

The generated shader will evaluate them in declaration order.`
          );
        }
        const convertedSnippets = convertStructValues(this.ctx, structType, entries);
        return snip(
          stitch`${this.ctx.resolve(structType).value}(${convertedSnippets})`,
          structType,
          /* origin */
          "runtime",
          convertedSnippets.some((s) => s.possibleSideEffects)
        );
      }
      throw new WgslTypeError(
        `No target type could be inferred for object '${stringifyNode(expression)}', please wrap the object in the corresponding schema.`
      );
    }
    if (expression[0] === NODE2.arrayExpr) {
      const [_, valueNodes] = expression;
      const arrType = this.ctx.expectedType;
      let elemType;
      let values;
      if (isWgslArray(arrType)) {
        elemType = arrType.elementType;
        values = valueNodes.map((value) => this._expressionWithTypeConversion(value, elemType));
        if (values.length !== arrType.elementCount) {
          throw new WgslTypeError(
            `Cannot create value of type '${arrType}' from an array of length: ${values.length}`
          );
        }
      } else {
        const valuesSnippets = valueNodes.map((value) => this._expression(value));
        if (valuesSnippets.length === 0) {
          throw new WgslTypeError("Cannot infer the type of an empty array literal.");
        }
        const converted = convertToCommonType(this.ctx, valuesSnippets);
        if (!converted) {
          throw new WgslTypeError(
            `Values '${stringifyNode(expression)}' cannot be automatically converted to a common type. Consider wrapping the array in an appropriate schema`
          );
        }
        values = converted;
        elemType = concretize(values[0]?.dataType);
      }
      const arrayType = arrayOf(elemType, values.length);
      const allConstant = values.every((value) => value.origin === "constant");
      return snip(
        new ArrayExpression(arrayType, values),
        arrayType,
        /* origin */
        allConstant ? "constant" : "runtime",
        values.some((v) => v.possibleSideEffects)
      );
    }
    if (expression[0] === NODE2.conditionalExpr) {
      const [_, testNode, consequentNode, alternativeNode] = expression;
      const test = this._expression(testNode);
      const knownTest = asComptime(test);
      if (knownTest) {
        return knownTest.value ? this._expression(consequentNode) : this._expression(alternativeNode);
      } else {
        const convertedTest = tryConvertSnippet(this.ctx, test, bool, false);
        const consequent = this._expression(consequentNode);
        const alternative = this._expression(alternativeNode);
        const [con, alt] = convertToCommonType(this.ctx, [consequent, alternative], validSelectBranchTypes) ?? [];
        if (!con || !alt || consequent.possibleSideEffects || alternative.possibleSideEffects || isStoredInMemory(consequent) && !isNaturallyEphemeral(consequent.dataType) || isStoredInMemory(alternative) && !isNaturallyEphemeral(alternative.dataType)) {
          throw new Error(
            `Ternary operator '${stringifyNode(expression)}' is invalid. For more complex branching, please use 'std.select' or if/else statements.`
          );
        }
        return snip(
          stitch`select(${alt}, ${con}, ${convertedTest})`,
          con.dataType,
          "runtime",
          // this select has side-effects only if the condition has side-effects
          test.possibleSideEffects
        );
      }
    }
    if (expression[0] === NODE2.stringLiteral) {
      return snip(
        expression[1],
        UnknownData,
        /* origin */
        "constant",
        false
      );
    }
    if (expression[0] === NODE2.preUpdate) {
      throw new Error("Cannot use pre-updates in TypeGPU functions.");
    }
    if (expression[0] === NODE2.nullLiteral) {
      return snip(null, UnknownData, "constant", false);
    }
    assertExhaustive3(expression);
  }
  declareGlobalConst(options) {
    const resolvedDataType = this.ctx.resolve(options.dataType).value;
    const resolvedValue = this.ctx.resolveSnippet(options.init).value;
    this.ctx.addDeclaration(
      `const ${options.id}: ${resolvedDataType} = ${resolvedValue};`,
      options.id
    );
    return snip(options.id, options.dataType, "constant-immutable-def");
  }
  declareGlobalVar(options) {
    let pre = "";
    if (options.group !== void 0) {
      pre += `@group(${options.group}) `;
    }
    if (options.binding !== void 0) {
      pre += `@binding(${options.binding}) `;
    }
    if (options.scope in usageToVarTemplateMap) {
      pre += `var<${usageToVarTemplateMap[options.scope]}> `;
    } else {
      pre += `var `;
    }
    pre += `${options.id}: ${this.ctx.resolve(options.dataType).value}`;
    this.ctx.addDeclaration(
      options.init ? `${pre} = ${this.ctx.resolveSnippet(options.init).value};` : `${pre};`,
      options.id
    );
    return snip(options.id, options.dataType, options.scope);
  }
  functionDefinition(options) {
    invariant(
      this.ctx.blockDepth === functionInitialBlockDepth - 1,
      `Expecting exactly ${functionInitialBlockDepth - 1} block(s) before going into the first function block scope`
    );
    let body = this._block(
      options.body,
      /* allowInlining */
      false
    );
    const scope = this.ctx.topFunctionScope;
    invariant(scope, "Expected function scope to be present");
    if (scope.placeholderForVariable.size > 0) {
      const keywordForPlaceholder = /* @__PURE__ */ new Map();
      for (const [variable, placeholder] of scope.placeholderForVariable) {
        keywordForPlaceholder.set(
          placeholder,
          scope.modifiedVariables.has(variable) ? "var" : "let"
        );
      }
      body.code = body.code.replace(
        /#VAR_\d+#/g,
        (match) => keywordForPlaceholder.get(match) ?? "#ERR"
      );
    }
    const returnType = options.determineReturnType();
    const argList = options.args.filter((arg) => arg.used || options.functionType === "normal").map((arg) => {
      return `${getAttributesString(arg.decoratedType)}${arg.name}: ${this.ctx.resolve(arg.decoratedType).value}`;
    }).join(", ");
    const head = returnType.type !== "void" ? `(${argList}) -> ${getAttributesString(returnType)}${this.ctx.resolve(returnType).value} ` : `(${argList}) `;
    let attributes = "";
    if (options.functionType === "compute") {
      if (!options.workgroupSize) {
        throw new Error("Compute shaders must have a workgroup size");
      }
      attributes = `@compute @workgroup_size(${options.workgroupSize.join(", ")}) `;
    } else if (options.functionType === "vertex") {
      attributes = `@vertex `;
    } else if (options.functionType === "fragment") {
      attributes = `@fragment `;
    }
    return `${attributes}fn ${options.name}${head}${body.code || "{}"}`;
  }
  /**
   * Generates a WGSL type string for the given data type, and adds necessary
   * definitions to the shader preamble. This shouldn't be called directly, only
   * through `ctx.resolve` to properly cache the result.
   */
  emitTypeAnnotation(data) {
    return resolveData(this.ctx, data);
  }
  typeInstantiation(schema, args) {
    if (args.length === 1 && args[0]?.dataType === schema) {
      return snip(
        stitch`${args[0]}`,
        schema,
        fallthroughCopyOrigin(args[0].origin),
        args[0].possibleSideEffects
      );
    }
    return snip(
      stitch`${this.ctx.resolve(schema).value}(${args})`,
      schema,
      args.every((arg) => arg.origin === "constant") ? "constant" : "runtime",
      args.some((s) => s.possibleSideEffects)
    );
  }
  numericLiteral(value, schema) {
    if (!Number.isFinite(value)) {
      throw new Error(
        `Value '${value}' (${schema.type}) cannot be resolved due to WGSL's Finite Math Assumption (see: https://www.w3.org/TR/WGSL/#finite-math-assumption). This value might be a result of a comptime-evaluated operation.`
      );
    }
    if (schema.type === "abstractInt") {
      return snip(
        `${value}`,
        schema,
        /* origin */
        "constant",
        false
      );
    }
    if (schema.type === "u32") {
      return snip(
        `${value}u`,
        schema,
        /* origin */
        "constant",
        false
      );
    }
    if (schema.type === "i32") {
      return snip(
        `${value}i`,
        schema,
        /* origin */
        "constant",
        false
      );
    }
    const exp3 = value.toExponential();
    const decimal = schema.type === "abstractFloat" && Number.isInteger(value) ? `${value}.` : `${value}`;
    const base = exp3.length < decimal.length ? exp3 : decimal;
    if (schema.type === "f32") {
      return snip(
        `${base}f`,
        schema,
        /* origin */
        "constant",
        false
      );
    }
    if (schema.type === "f16") {
      return snip(
        `${base}h`,
        schema,
        /* origin */
        "constant",
        false
      );
    }
    return snip(
      base,
      schema,
      /* origin */
      "constant",
      false
    );
  }
  emitCall(name, templateParams, args) {
    const resolvedTemplateParams = templateParams.map((arg) => this.ctx.resolveSnippet(arg).value).join(", ");
    const resolvedArgs = args.map((arg) => this.ctx.resolveSnippet(arg).value).join(", ");
    if (resolvedTemplateParams.length > 0) {
      return `${name}<${resolvedTemplateParams}>(${resolvedArgs})`;
    }
    return `${name}(${resolvedArgs})`;
  }
  emitBinaryOp(lhs, op, rhs) {
    const lhsStr = this.ctx.resolveSnippet(lhs).value;
    const rhsStr = this.ctx.resolveSnippet(rhs).value;
    return parenthesizedOps.includes(op) ? `(${lhsStr} ${op} ${rhsStr})` : `${lhsStr} ${op} ${rhsStr}`;
  }
  _return(statement) {
    const returnNode = statement[1];
    if (returnNode !== void 0) {
      const expectedReturnType = this.ctx.topFunctionReturnType;
      let returnSnippet = expectedReturnType ? this._expressionWithTypeConversion(returnNode, expectedReturnType) : this._expression(returnNode);
      if (returnSnippet.value === void 0 && isVoid(returnSnippet.dataType)) {
        this.ctx.reportReturnType(Void);
        return `${this.ctx.pre}return;`;
      }
      if (returnSnippet.value instanceof RefOperator) {
        throw new WgslTypeError(
          `Cannot return '${stringifyNode(returnNode)}' because it is a d.ref`
        );
      }
      if (returnSnippet.origin === "argument" && !isNaturallyEphemeral(returnSnippet.dataType) && // Only restricting this use in non-entry functions, as the function
      // is giving up ownership of all references anyway.
      this.ctx.topFunctionScope?.functionType === "normal") {
        throw new WgslTypeError(
          `'${stringifyNode(statement)}' is invalid, cannot return references to arguments. Copy the argument before returning it.`
        );
      }
      if (
        // The existence of `expectedReturnType` implies a function shell, which in turn implies that the
        // value will be copied on return anyway
        !expectedReturnType && isStoredInMemory(returnSnippet) && !isNaturallyEphemeral(returnSnippet.dataType) && returnSnippet.origin !== "local-def"
      ) {
        const str = stringifyNode(returnNode);
        const typeStr = this.ctx.resolve(unptr(returnSnippet.dataType)).value;
        throw new WgslTypeError(
          `'return ${str};' is invalid, cannot return references.
-----
Try 'return ${typeStr}(${str});' instead.
-----`
        );
      }
      returnSnippet = tryConvertSnippet(
        this.ctx,
        returnSnippet,
        unptr(returnSnippet.dataType),
        false
      );
      invariant(returnSnippet.dataType !== UnknownData, "Return type should be known");
      this.ctx.reportReturnType(returnSnippet.dataType);
      return stitch`${this.ctx.pre}return ${returnSnippet};`;
    }
    this.ctx.reportReturnType(Void);
    return `${this.ctx.pre}return;`;
  }
  _letStatement(statement) {
    const [_, rawIdNode, eqNode] = statement;
    const rawId = extractId(rawIdNode);
    if (eqNode === void 0) {
      throw new Error(
        `'${stringifyNode(statement)}' is invalid because all variables need initializers.`
      );
    }
    const eq2 = this._expression(eqNode);
    if (eq2.value instanceof RefOperator) {
      const rhsStr2 = stringifyNode(eqNode);
      throw new WgslTypeError(
        `'let ${rawId} = ${rhsStr2}' is invalid, cannot initialize 'let' variables with d.ref()
-----
- Try 'const ${rawId} = ${rhsStr2}'.
-----`
      );
    }
    const definitionDataType = eq2.dataType;
    if (definitionDataType === UnknownData || isVoid(definitionDataType)) {
      const rhsStr2 = stringifyNode(eqNode);
      const declaration = `let ${rawId}`;
      throw new WgslTypeError(
        `'${declaration} = ${rhsStr2}' is invalid, cannot determine WGSL type of '${rhsStr2}'${schemaWrappingSuggestion(declaration, rhsStr2, eq2.value)}`
      );
    }
    if (isStoredInMemory(eq2) && !isNaturallyEphemeral(eq2.dataType)) {
      const rhsStr2 = stringifyNode(eqNode);
      const rhsTypeStr = this.ctx.resolve(unptr(eq2.dataType)).value;
      throw new WgslTypeError(
        `'let ${rawId} = ${rhsStr2}' is invalid, because references cannot be assigned to 'let' variable declarations.
-----
- Try 'let ${rawId} = ${rhsTypeStr}(${rhsStr2})' if you need to reassign '${rawId}' later
- Try 'const ${rawId} = ${rhsStr2}' if you won't reassign '${rawId}' later.
-----`
      );
    }
    const concreteType = concretize(definitionDataType);
    const snippet = snip(
      this.ctx.makeUniqueIdentifier(rawId, "block"),
      concreteType,
      /* origin */
      "local-def",
      false
    );
    this.ctx.defineVariable(rawId, snippet);
    const rhsSnippet = tryConvertSnippet(this.ctx, eq2, definitionDataType, false);
    const rhsStr = this.ctx.resolveSnippet(rhsSnippet).value;
    const scope = this.ctx.topFunctionScope;
    invariant(scope, `Expected function scope to be present for ${rawId}`);
    const emittedVarType = `#VAR_${scope.placeholderForVariable.size}#`;
    scope.placeholderForVariable.set(snippet, emittedVarType);
    return {
      code: this._emitVarDecl(emittedVarType, snippet.value, concreteType, rhsStr),
      definesInNearestScope: true
    };
  }
  _constStatement(statement) {
    const [_, rawIdNode, eqNode] = statement;
    const rawId = extractId(rawIdNode);
    if (eqNode === void 0) {
      throw new Error(
        `'${stringifyNode(statement)}' is invalid because all variables need initializers.`
      );
    }
    const eq2 = this._expression(eqNode);
    if (eq2.value instanceof RefOperator) {
      if (eq2.value.addressable) {
        const refStr = stringifyNode(eqNode);
        throw new WgslTypeError(
          `'const ${rawId} = ${refStr}' is invalid, cannot store ${refStr} in a variable if it references another value. Copy the value passed into d.ref() instead, or inline ${refStr}.`
        );
      }
      const refSnippet = eq2.value.snippet;
      const varName = this.refVariable(
        rawId,
        concretize(refSnippet.dataType)
      );
      return {
        code: stitch`${this.ctx.pre}var ${varName} = ${tryConvertSnippet(
          this.ctx,
          refSnippet,
          refSnippet.dataType,
          false
        )};`,
        definesInNearestScope: true
      };
    }
    const rhsNaturallyEphemeral = isNaturallyEphemeral(eq2.dataType);
    let varOrigin = "local-def";
    let varType = "<deferred>";
    let definitionDataType = eq2.dataType;
    if (definitionDataType === UnknownData || isVoid(definitionDataType)) {
      const rhsStr2 = stringifyNode(eqNode);
      const declaration = `const ${rawId}`;
      throw new WgslTypeError(
        `'${declaration} = ${rhsStr2}' is invalid, cannot determine WGSL type of '${rhsStr2}'${schemaWrappingSuggestion(declaration, rhsStr2, eq2.value)}`
      );
    }
    if (eq2.origin === "argument") {
      varType = "let";
      varOrigin = rhsNaturallyEphemeral ? "local-def" : "argument";
    } else if (eq2.origin === "constant-immutable-def") {
      varType = "const";
      varOrigin = "constant-immutable-def";
    } else if (eq2.origin === "runtime-immutable-def") {
      varType = "let";
      varOrigin = "runtime-immutable-def";
    } else if (rhsNaturallyEphemeral) {
      varType = eq2.origin === "constant" ? "const" : "let";
      varOrigin = "local-def";
    } else if (!isStoredInMemory(eq2)) {
      varType = "<deferred>";
      varOrigin = "local-def";
    } else {
      return this._aliasConstStatement(rawId, eqNode, eq2);
    }
    const concreteType = concretize(definitionDataType);
    const snippet = snip(
      this.ctx.makeUniqueIdentifier(rawId, "block"),
      concreteType,
      /* origin */
      varOrigin,
      false
    );
    this.ctx.defineVariable(rawId, snippet);
    const rhsSnippet = tryConvertSnippet(this.ctx, eq2, definitionDataType, false);
    const rhsStr = this.ctx.resolveSnippet(rhsSnippet).value;
    let emittedVarType;
    if (varType === "<deferred>") {
      const scope = this.ctx.topFunctionScope;
      invariant(scope, `Expected function scope to be present for ${rawId}`);
      emittedVarType = `#VAR_${scope.placeholderForVariable.size}#`;
      scope.placeholderForVariable.set(snippet, emittedVarType);
    } else {
      emittedVarType = varType;
    }
    return {
      code: this._emitVarDecl(emittedVarType, snippet.value, concreteType, rhsStr),
      definesInNearestScope: true
    };
  }
  /**
   * Handles `const x = <rhs>;` declarations in which the right-hand side aliases memory
   * that outlives the expression (a buffer, a local variable, an array element, ...).
   *
   * In WGSL we store an *implicit* pointer to that memory, so mutations done through `x`
   * affect the original. Languages without pointers (e.g. GLSL) override this.
   */
  _aliasConstStatement(rawId, eqNode, eq2) {
    let definitionDataType = eq2.dataType;
    if (!isPtr(definitionDataType)) {
      const ptrType = createPtrFromOrigin(
        eq2.origin,
        concretize(definitionDataType)
      );
      invariant(ptrType !== void 0, `Creating pointer type from origin ${eq2.origin}`);
      definitionDataType = ptrType;
    }
    definitionDataType = implicitFrom(definitionDataType);
    this.tryMarkModified(eqNode);
    const concreteType = concretize(definitionDataType);
    const snippet = snip(
      this.ctx.makeUniqueIdentifier(rawId, "block"),
      concreteType,
      // we pass on the origin
      /* origin */
      eq2.origin,
      false
    );
    this.ctx.defineVariable(rawId, snippet);
    const rhsSnippet = tryConvertSnippet(this.ctx, eq2, definitionDataType, false);
    const rhsStr = this.ctx.resolveSnippet(rhsSnippet).value;
    return {
      code: this._emitVarDecl("let", snippet.value, concreteType, rhsStr),
      definesInNearestScope: true
    };
  }
  _statement(statement) {
    if (isId(statement)) {
      const item = this.ctx.getById(extractId(statement));
      if (item?.value instanceof TgpuDeclareImpl) {
        this.ctx.resolveSnippet(item);
        return { code: "", definesInNearestScope: false };
      }
    }
    if (isId(statement) || isBool2(statement)) {
      throw new WgslForbiddenStatementError(statement);
    }
    if (statement[0] === NODE2.return) {
      return {
        code: this._return(statement),
        endsWithControlFlow: "return",
        definesInNearestScope: false
      };
    }
    if (statement[0] === NODE2.if) {
      const [_, condNode, consNode, altNode] = statement;
      const condition = this._expressionWithTypeConversion(condNode, bool);
      const comptimeCondition = asComptime(condition);
      if (typeof comptimeCondition?.value === "boolean") {
        let node = comptimeCondition.value ? consNode : altNode;
        if (node === void 0) {
          return { code: "", definesInNearestScope: false };
        }
        if (!Array.isArray(node)) {
          node = blockifySingleStatement(node);
        }
        if (node[0] === NODE2.block && node[1].length === 1 && node[1][0][0] === NODE2.if) {
          return this._statement(node[1][0]);
        }
        if (node[0] === NODE2.if) {
          return this._statement(node);
        }
        return this._blockStatement(blockifySingleStatement(node));
      }
      const consequent = this._block(
        blockifySingleStatement(consNode),
        /* allowInlining */
        false
      );
      const alternate = !altNode ? void 0 : this._block(
        blockifySingleStatement(altNode),
        /* allowInlining */
        false
      ).code;
      if (!alternate) {
        return {
          code: stitch`${this.ctx.pre}if (${condition}) ${consequent.code || "{}"}`,
          definesInNearestScope: false
        };
      }
      return {
        code: stitch`\
${this.ctx.pre}if (${condition}) ${consequent.code || "{}"}
${this.ctx.pre}else ${alternate}`,
        definesInNearestScope: false
      };
    }
    if (statement[0] === NODE2.let) {
      return this._letStatement(statement);
    }
    if (statement[0] === NODE2.const) {
      return this._constStatement(statement);
    }
    if (statement[0] === NODE2.block) {
      return this._blockStatement(statement);
    }
    if (statement[0] === NODE2.for) {
      const [_, init2, condition, update, body] = statement;
      const prevUnrollingChain = this.#unrollingChain;
      this.#unrollingChain = [];
      try {
        this.ctx.pushBlockScope();
        const [initStatement, conditionExpr, updateStatement] = this.ctx.withResetIndentLevel(
          () => [
            init2 ? this._statement(init2).code : void 0,
            condition ? this._expressionWithTypeConversion(condition, bool) : void 0,
            update ? this._statement(update).code : void 0
          ]
        );
        const initStr = initStatement ? initStatement.slice(0, -1) : "";
        const updateStr = updateStatement ? updateStatement.slice(0, -1) : "";
        const bodyStr = this._block(
          blockifySingleStatement(body),
          /* allowInlining */
          false
        ).code;
        return {
          code: stitch`${this.ctx.pre}for (${initStr}; ${conditionExpr}; ${updateStr}) ${bodyStr || "{}"}`,
          definesInNearestScope: false
        };
      } finally {
        this.#unrollingChain = prevUnrollingChain;
        this.ctx.popBlockScope();
      }
    }
    if (statement[0] === NODE2.while) {
      const prevUnrollingChain = this.#unrollingChain;
      this.#unrollingChain = [];
      try {
        const [_, condition, body] = statement;
        const condSnippet = this._expressionWithTypeConversion(condition, bool);
        const conditionStr = this.ctx.resolveSnippet(condSnippet).value;
        const bodyStr = this._block(
          blockifySingleStatement(body),
          /* allowInlining */
          false
        ).code;
        return {
          code: `${this.ctx.pre}while (${conditionStr}) ${bodyStr || "{}"}`,
          definesInNearestScope: false
        };
      } finally {
        this.#unrollingChain = prevUnrollingChain;
      }
    }
    if (statement[0] === NODE2.forOf) {
      const [_, loopVar, iterable, body] = statement;
      if (loopVar[0] !== NODE2.const) {
        throw new WgslTypeError("Only `for (const ... of ... )` loops are supported");
      }
      this.tryMarkModified(iterable);
      let ctxIndent = false;
      const prevUnrollingChain = this.#unrollingChain;
      try {
        this.ctx.pushBlockScope();
        const iterableExpr = this._expression(iterable);
        const shouldUnroll = iterableExpr.value instanceof UnrollableIterable;
        const iterableSnippet = shouldUnroll ? iterableExpr.value.snippet : iterableExpr;
        const range2 = getRangeSnippets(this.ctx, iterableSnippet, shouldUnroll);
        const originalLoopVarName = extractId(loopVar[1]);
        const blockified = blockifySingleStatement(body);
        if (shouldUnroll) {
          const knownEnd = asComptime(range2.end);
          if (!knownEnd) {
            throw new Error("Cannot unroll loop. Length of iterable is unknown at comptime.");
          }
          const { value } = iterableSnippet;
          const elements = isTgpuRange(value) ? value.map((i) => coerceToSnippet(i)) : value instanceof ArrayExpression ? value.elements : Array.from(
            { length: knownEnd.value },
            (_2, i) => getElementSnippet(iterableSnippet, snip(i, u32, "constant", false))
          );
          if (elements.length === 0) {
            return { code: "", definesInNearestScope: false };
          }
          const firstElement = elements[0];
          if (!isStoredInMemory(firstElement) && !isNaturallyEphemeral(firstElement.dataType)) {
            throw new WgslTypeError(
              `Cannot unroll '${stringifyNode(iterable)}'. The elements of iterable are constructed in place but are not value types.`
            );
          }
          let blocksCode = "";
          let endsWithControlFlow;
          let definesInNearestScope = false;
          for (let i = 0; i < elements.length; i++) {
            const e = elements[i];
            this.#unrollingChain = [...prevUnrollingChain, i];
            const resolvedBlock = this._blockStatement(blockified, {
              [originalLoopVarName]: e
            });
            definesInNearestScope ||= resolvedBlock.definesInNearestScope;
            blocksCode += `${this.ctx.pre}// unrolled iteration ${this.#unrollingChain.map((idx) => `#${idx}`).join(" / ")}
${resolvedBlock.code}
`;
            if (resolvedBlock.endsWithControlFlow !== void 0) {
              endsWithControlFlow = resolvedBlock.endsWithControlFlow;
              break;
            }
          }
          return {
            code: `${blocksCode}${this.ctx.pre}// ---`,
            endsWithControlFlow,
            definesInNearestScope
          };
        }
        this.#unrollingChain = [];
        const index = this.ctx.makeUniqueIdentifier("i", "block");
        const forHeaderStr = stitch`${this.ctx.pre}for (var ${index} = ${range2.start}; ${index} ${range2.comparison} ${range2.end}; ${index} += ${range2.step})`;
        let bodyStr = "";
        if (isTgpuRange(iterableSnippet.value)) {
          bodyStr = this._block(
            blockified,
            /* allowInlining */
            false,
            {
              [originalLoopVarName]: snip(index, range2.start.dataType, "runtime", false)
              // range.start, .end , .step have the same dataType
            }
          ).code;
        } else {
          this.ctx.indent();
          ctxIndent = true;
          const loopVarName = this.ctx.makeUniqueIdentifier(originalLoopVarName, "block");
          const elementSnippet = getElementSnippet(
            iterableSnippet,
            snip(index, u32, "runtime")
          );
          const loopVarKind = getLoopVarKind(elementSnippet);
          const elementType = getElementType(elementSnippet, iterableSnippet);
          const loopVarDeclStr = stitch`${this.ctx.pre}${loopVarKind} ${loopVarName} = ${tryConvertSnippet(
            this.ctx,
            elementSnippet,
            elementType,
            false
          )};`;
          bodyStr = `{
${loopVarDeclStr}
${this._blockStatement(blockified, {
            [originalLoopVarName]: snip(loopVarName, elementType, elementSnippet.origin, false)
          }).code}
`;
          this.ctx.dedent();
          bodyStr += `${this.ctx.pre}}`;
          ctxIndent = false;
        }
        return {
          code: stitch`${forHeaderStr} ${bodyStr.trim() || "{}"}`,
          definesInNearestScope: false
        };
      } finally {
        if (ctxIndent) {
          this.ctx.dedent();
        }
        this.#unrollingChain = prevUnrollingChain;
        this.ctx.popBlockScope();
      }
    }
    if (statement[0] === NODE2.switch) {
      const [_, discriminant, cases] = statement;
      let discriminantExpr = this._expression(discriminant);
      let caseExprs = cases.map(
        ([test, consequent]) => {
          const testExpr = test === null ? switchDefault : this._expression(test);
          return [testExpr, consequent];
        }
      );
      let matchedCaseWasNotLast = false;
      const knownDiscriminant = asComptime(discriminantExpr);
      const knownTests = knownDiscriminant && caseExprs.map(([test]) => asComptime(test));
      if (knownDiscriminant && knownTests?.every((test) => test !== void 0)) {
        let matchedCaseIndex = knownTests.findIndex(
          (test) => test !== switchDefault && test?.value === knownDiscriminant.value
        );
        if (matchedCaseIndex === -1) {
          matchedCaseIndex = caseExprs.findIndex(([test]) => test === switchDefault);
        }
        if (matchedCaseIndex === -1) {
          return { code: "", definesInNearestScope: false };
        }
        const matchedConsequent = caseExprs.slice(matchedCaseIndex).find(([, consequent]) => consequent.length !== 0)?.[1];
        if (matchedConsequent === void 0) {
          return { code: "", definesInNearestScope: false };
        }
        if (matchedConsequent !== caseExprs.at(-1)?.[1]) {
          matchedCaseWasNotLast = true;
        }
        discriminantExpr = snip(0, u32, "constant", false);
        caseExprs = [[switchDefault, matchedConsequent]];
      }
      discriminantExpr = tryConvertSnippet(this.ctx, discriminantExpr, [i32, u32]);
      const switchType = discriminantExpr.dataType;
      invariant(switchType !== UnknownData);
      caseExprs = caseExprs.map(([test, consequent]) => {
        if (test !== switchDefault && test.dataType === UnknownData) {
          throw new Error(`Failed to convert one of the switch tests to '${switchType.type}'`);
        }
        const convertedTest = test === switchDefault ? test : tryConvertSnippet(this.ctx, test, [switchType]);
        return [convertedTest, consequent];
      });
      const resolvedCaseExprs = caseExprs.map(
        ([test, consequent]) => {
          this.ctx.pushBlockScope();
          this.ctx.indent();
          this.ctx.indent();
          try {
            const consequentStmts = consequent.map((s) => this._statement(s));
            return [test, consequentStmts];
          } finally {
            this.ctx.dedent();
            this.ctx.dedent();
            this.ctx.popBlockScope();
          }
        }
      );
      const groupedCaseExprs = [];
      let currentGroup = [];
      for (const [index, [test, consequent]] of resolvedCaseExprs.entries()) {
        currentGroup.push(test);
        if (consequent.length > 0 || index === caseExprs.length - 1) {
          groupedCaseExprs.push([currentGroup, consequent]);
          currentGroup = [];
        }
      }
      {
        caseExprs.forEach(([testExpr], i) => {
          if (!isConstant(testExpr)) {
            const testNode = cases[i]?.[0];
            invariant(testNode, `Expected node to be not nullish.`);
            throw new Error(`All of switch tests must be constant.
Test '${stringifyNode(testNode)}' is not constant, making the following switch statement invalid. 
This error may be caused by an implicit conversion.
${stringifyNode(statement)}`);
          }
        });
        resolvedCaseExprs.slice(0, matchedCaseWasNotLast ? void 0 : -1).forEach(([_2, consequent]) => {
          const last = consequent.at(-1);
          if (last && !last.endsWithControlFlow) {
            throw new Error(`Switch statement cannot have non-trivial fallthrough.
The following switch statement is invalid:
${stringifyNode(statement)}`);
          }
        });
      }
      return {
        code: this._emitSwitchStatement(discriminantExpr, groupedCaseExprs),
        definesInNearestScope: false
      };
    }
    if (statement[0] === NODE2.postUpdate) {
      const [_, op, arg] = statement;
      const argExpr = this._expression(arg);
      const argStr = this.ctx.resolveSnippet(argExpr).value;
      this.validateSnippetMutation(argExpr, statement);
      this.tryMarkModified(arg);
      return { code: `${this.ctx.pre}${argStr}${op};`, definesInNearestScope: false };
    }
    if (statement[0] === NODE2.continue) {
      if (this.#unrollingChain.length > 0) {
        throw new WgslTypeError("Cannot unroll loop containing `continue`");
      }
      return {
        code: `${this.ctx.pre}continue;`,
        endsWithControlFlow: "continue",
        definesInNearestScope: false
      };
    }
    if (statement[0] === NODE2.break) {
      if (this.#unrollingChain.length > 0) {
        throw new WgslTypeError("Cannot unroll loop containing `break`");
      }
      return {
        code: `${this.ctx.pre}break;`,
        endsWithControlFlow: "break",
        definesInNearestScope: false
      };
    }
    if (statement[0] === NODE2.numericLiteral || statement[0] === NODE2.binaryExpr || statement[0] === NODE2.unaryExpr || statement[0] === NODE2.logicalExpr || statement[0] === NODE2.arrayExpr || statement[0] === NODE2.objectExpr || statement[0] === NODE2.nullLiteral) {
      throw new WgslForbiddenStatementError(statement);
    }
    const expr = this._expression(statement);
    const resolved = expr.value !== void 0 && expr.value !== null ? this.ctx.resolveSnippet(expr).value : "";
    return { code: resolved ? `${this.ctx.pre}${resolved};` : "", definesInNearestScope: false };
  }
  /**
   * Resolves the key of an object property. Handles both computed and non-computed keys.
   */
  _resolveObjectPropertyKey(property) {
    const computed = property[2];
    if (!computed) {
      return property[0];
    }
    const key = asComptime(this._expression(property[0]));
    if (!key) {
      throw new WgslTypeError(
        `Computed object property key '${stringifyObjectProperty(property)}' must be known at comptime.`
      );
    }
    if (typeof key.value !== "string") {
      throw new WgslTypeError("Object property keys must be strings in TypeGPU functions.");
    }
    return key.value;
  }
  /**
   * Attempts a member access lookup to mark a variable as modified.
   * @example
   * // given `let a; a = 1;`
   * tryMarkModified('a') // `a` is marked in the function scope
   *
   * // given `const obj; obj.prop = 1;`
   * tryMarkModified('obj.prop') // `obj` is marked in the function scope
   *
   * // given `this.buffer.$;`
   * tryMarkModified('this.buffer.$') // `this` is not marked, since there is no placeholder for it
   */
  tryMarkModified(expr) {
    if (!expr) {
      return;
    }
    const maybeObject = extractObject(expr);
    if (maybeObject !== void 0) {
      const snippet = this.ctx.getById(maybeObject);
      const scope = this.ctx.topFunctionScope;
      if (snippet && scope && scope.placeholderForVariable.has(snippet)) {
        scope.modifiedVariables.add(snippet);
      }
    }
  }
  validateSnippetMutation(mutated, expr) {
    if (mutated.value instanceof Swizzle) {
      if (mutated.value.base.value instanceof Swizzle) {
        throw new Error(
          `'${stringifyNode(expr)}' is invalid. Nested swizzle mutation is disallowed for JS consistency.`
        );
      }
      throwIfImmutable(
        mutated.value.base.origin,
        expr,
        asComptime(mutated.value.base) !== void 0
      );
    } else {
      throwIfImmutable(mutated.origin, expr, asComptime(mutated) !== void 0);
    }
  }
};
var immutabilityReasons = {
  constant: "the left side is a constant",
  "constant-immutable-def": "the left side is a constant",
  "runtime-immutable-def": "the left side is immutable",
  uniform: "uniform buffers cannot be mutated",
  readonly: "readonly buffers cannot be mutated",
  immediate: "immediate variables cannot be mutated",
  argument: "non-pointer arguments cannot be mutated",
  handle: "textures and samplers cannot be mutated"
};
function throwIfImmutable(origin, expr, knownAtComptime) {
  if (isMutableOrigin(origin)) {
    return;
  }
  const reason = knownAtComptime ? "the left side is immutable during shader execution. Try using tgpu.privateVar or buffers" : immutabilityReasons[origin] ?? "the left side is not a reference to an existing value";
  throw new WgslTypeError(`'${stringifyNode(expr)}' is invalid, because ${reason}.`);
}
function assertExhaustive3(value) {
  throw new Error(`'${safeStringify(value)}' was not handled by the WGSL generator.`);
}
function parseNumericString(str) {
  if (/^0x[0-9a-f]+$/i.test(str)) {
    return Number.parseInt(str);
  }
  if (/^0b[01]+$/i.test(str)) {
    return Number.parseInt(str.slice(2), 2);
  }
  return Number.parseFloat(str);
}
function blockifySingleStatement(statement) {
  return typeof statement !== "object" || statement[0] !== NODE2.block ? [NODE2.block, [statement]] : statement;
}
function extractObject(expr) {
  let object = expr;
  while (Array.isArray(object) && (object[0] === NODE2.memberAccess || object[0] === NODE2.indexAccess)) {
    object = object[1];
  }
  if (isId(object)) {
    return extractId(object);
  }
}
function isId(expr) {
  return typeof expr === "string" || Array.isArray(expr) && expr[0] === NODE2.identifier;
}
function extractId(ident) {
  if (typeof ident === "string") {
    return ident;
  }
  return ident[1];
}
function isBool2(expr) {
  return typeof expr === "boolean" || Array.isArray(expr) && expr[0] === NODE2.booleanLiteral;
}
function extractBool(ident) {
  if (typeof ident === "boolean") {
    return ident;
  }
  return ident[1];
}

// node_modules/typed-binary/dist/io/measurer.js
var Measurer = class _Measurer {
  size = 0;
  isUnbounded = false;
  /**
   * Marks this measurer as unbounded. Mutates the measurer itself (instead of returning
   * a separate one), so that containers that ignore the return value of `.measure()`
   * still end up unbounded.
   */
  get unbounded() {
    this.size = Number.NaN;
    this.isUnbounded = true;
    return this;
  }
  add(bytes) {
    this.size += bytes;
    return this;
  }
  fork() {
    const forked = new _Measurer();
    forked.size = this.size;
    forked.isUnbounded = this.isUnbounded;
    return forked;
  }
};

// node_modules/typed-binary/dist/util.js
// @__NO_SIDE_EFFECTS__
function isSystemBigEndian() {
  const array = new Uint8Array(4);
  const view = new Uint32Array(array.buffer);
  view[0] = 1;
  return array[0] === 0;
}
// @__NO_SIDE_EFFECTS__
function getSystemEndianness() {
  return /* @__PURE__ */ isSystemBigEndian() ? "big" : "little";
}

// node_modules/typed-binary/dist/io/unwrapBuffer.js
// @__NO_SIDE_EFFECTS__
function unwrapBuffer(buffer2) {
  let byteOffset = 0;
  let innerBuffer = buffer2;
  if (!!innerBuffer && "buffer" in innerBuffer && "byteOffset" in innerBuffer) {
    byteOffset += innerBuffer.byteOffset;
    innerBuffer = innerBuffer.buffer;
  }
  return { buffer: innerBuffer, byteOffset, byteLength: buffer2.byteLength };
}

// node_modules/typed-binary/dist/io/bufferIOBase.js
var BufferIOBase = class {
  dataView;
  littleEndian;
  needsByteSwap;
  byteOffset = 0;
  endianness;
  /**
   * @param buffer The buffer to read from/write to, or a view over it (e.g. a Node.js `Buffer`).
   */
  constructor(buffer2, options) {
    const { byteOffset = 0, endianness: endianness2 = "system" } = options ?? {};
    this.byteOffset = byteOffset;
    const systemEndianness = getSystemEndianness();
    this.endianness = endianness2 === "system" ? systemEndianness : endianness2;
    this.littleEndian = this.endianness === "little";
    this.needsByteSwap = this.endianness !== systemEndianness;
    const unwrapped = unwrapBuffer(buffer2);
    this.byteOffset += unwrapped.byteOffset;
    this.dataView = new DataView(unwrapped.buffer);
  }
  get currentByteOffset() {
    return this.byteOffset;
  }
  seekTo(offset) {
    this.byteOffset = offset;
  }
  skipBytes(bytes) {
    this.byteOffset += bytes;
  }
};

// node_modules/typed-binary/dist/io/bufferReader.js
var BufferReader = class extends BufferIOBase {
  _cachedTextDecoder;
  get _textDecoder() {
    if (!this._cachedTextDecoder) {
      this._cachedTextDecoder = new TextDecoder(void 0, { fatal: true });
    }
    return this._cachedTextDecoder;
  }
  readBool() {
    return this.dataView.getUint8(this.byteOffset++) !== 0;
  }
  readByte() {
    return this.dataView.getUint8(this.byteOffset++);
  }
  readInt8() {
    return this.dataView.getInt8(this.byteOffset++);
  }
  readUint8() {
    return this.dataView.getUint8(this.byteOffset++);
  }
  readInt16() {
    const value = this.dataView.getInt16(this.byteOffset, this.littleEndian);
    this.byteOffset += 2;
    return value;
  }
  readUint16() {
    const value = this.dataView.getUint16(this.byteOffset, this.littleEndian);
    this.byteOffset += 2;
    return value;
  }
  readInt32() {
    const value = this.dataView.getInt32(this.byteOffset, this.littleEndian);
    this.byteOffset += 4;
    return value;
  }
  readUint32() {
    const value = this.dataView.getUint32(this.byteOffset, this.littleEndian);
    this.byteOffset += 4;
    return value;
  }
  readFloat16() {
    const value = this.dataView.getFloat16(this.byteOffset, this.littleEndian);
    this.byteOffset += 2;
    return value;
  }
  readFloat32() {
    const value = this.dataView.getFloat32(this.byteOffset, this.littleEndian);
    this.byteOffset += 4;
    return value;
  }
  readString() {
    let strLength = 0;
    while (this.byteOffset + strLength < this.dataView.byteLength) {
      if (this.dataView.getUint8(this.byteOffset + strLength++) === 0) {
        break;
      }
    }
    const result = this._textDecoder.decode(new Uint8Array(this.dataView.buffer, this.byteOffset, strLength - 1));
    this.byteOffset += strLength;
    return result;
  }
  readSlice(bufferView, offset, byteLength) {
    const unwrapped = unwrapBuffer(bufferView);
    const destU8 = new Uint8Array(unwrapped.buffer, unwrapped.byteOffset + offset);
    const bytesPerElement = bufferView.BYTES_PER_ELEMENT;
    if (this.needsByteSwap && bytesPerElement > 1) {
      for (let i = 0; i < byteLength; i += bytesPerElement) {
        for (let j = bytesPerElement - 1; j >= 0; j--) {
          destU8[i + j] = this.dataView.getUint8(this.byteOffset++);
        }
      }
    } else {
      destU8.set(new Uint8Array(this.dataView.buffer, this.byteOffset, byteLength));
      this.byteOffset += byteLength;
    }
  }
};

// node_modules/typed-binary/dist/io/bufferWriter.js
var BufferWriter = class extends BufferIOBase {
  _cachedTextEncoder;
  get _textEncoder() {
    if (!this._cachedTextEncoder) {
      this._cachedTextEncoder = new TextEncoder();
    }
    return this._cachedTextEncoder;
  }
  writeBool(value) {
    this.dataView.setUint8(this.byteOffset++, value ? 1 : 0);
  }
  writeByte(value) {
    this.dataView.setUint8(this.byteOffset++, value);
  }
  writeInt8(value) {
    this.dataView.setInt8(this.byteOffset++, value);
  }
  writeUint8(value) {
    this.dataView.setUint8(this.byteOffset++, value);
  }
  writeInt16(value) {
    this.dataView.setInt16(this.byteOffset, value, this.littleEndian);
    this.byteOffset += 2;
  }
  writeUint16(value) {
    this.dataView.setUint16(this.byteOffset, value, this.littleEndian);
    this.byteOffset += 2;
  }
  writeInt32(value) {
    this.dataView.setInt32(this.byteOffset, value, this.littleEndian);
    this.byteOffset += 4;
  }
  writeUint32(value) {
    this.dataView.setUint32(this.byteOffset, value, this.littleEndian);
    this.byteOffset += 4;
  }
  writeFloat16(value) {
    this.dataView.setFloat16(this.byteOffset, value, this.littleEndian);
    this.byteOffset += 2;
  }
  writeFloat32(value) {
    this.dataView.setFloat32(this.byteOffset, value, this.littleEndian);
    this.byteOffset += 4;
  }
  writeString(value) {
    const result = this._textEncoder.encodeInto(value, new Uint8Array(this.dataView.buffer, this.byteOffset));
    this.byteOffset += result.written;
    this.dataView.setUint8(this.byteOffset++, 0);
  }
  writeSlice(bufferView) {
    const unwrapped = unwrapBuffer(bufferView);
    const srcU8 = new Uint8Array(unwrapped.buffer, unwrapped.byteOffset, unwrapped.byteLength);
    const bytesPerElement = bufferView.BYTES_PER_ELEMENT;
    if (this.needsByteSwap && bytesPerElement > 1) {
      for (let i = 0; i < srcU8.length; i += bytesPerElement) {
        for (let j = bytesPerElement - 1; j >= 0; j--) {
          this.dataView.setUint8(this.byteOffset++, srcU8[i + j]);
        }
      }
    } else {
      new Uint8Array(this.dataView.buffer, this.byteOffset).set(srcU8);
      this.byteOffset += srcU8.length;
    }
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/alignIO.ts
function alignIO(io, baseAlignment) {
  const currentPos = "size" in io ? io.size : io.currentByteOffset;
  const bitMask = baseAlignment - 1;
  const offset = currentPos & bitMask;
  if ("skipBytes" in io) {
    io.skipBytes(baseAlignment - offset & bitMask);
  } else {
    io.add(baseAlignment - offset & bitMask);
  }
}
var alignIO_default = alignIO;

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/offsets.ts
var cachedOffsets = /* @__PURE__ */ new WeakMap();
function offsetsForProps(struct2) {
  const cached2 = cachedOffsets.get(struct2);
  if (cached2) {
    return cached2;
  }
  const measurer = new Measurer();
  const offsets = {};
  let lastEntry;
  for (const key in struct2.propTypes) {
    const prop = struct2.propTypes[key];
    if (prop === void 0) {
      throw new Error(`Property ${key} is undefined in struct`);
    }
    const beforeAlignment = measurer.size;
    alignIO_default(measurer, isUnstruct(struct2) ? customAlignmentOf(prop) : alignmentOf(prop));
    if (lastEntry) {
      lastEntry.padding = measurer.size - beforeAlignment;
    }
    const propSize = sizeOf(prop);
    offsets[key] = { offset: measurer.size, size: propSize };
    lastEntry = offsets[key];
    measurer.add(propSize);
  }
  if (lastEntry) {
    lastEntry.padding = sizeOf(struct2) - measurer.size;
  }
  cachedOffsets.set(struct2, offsets);
  return offsets;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/compiledIO.ts
var EVAL_ALLOWED_IN_ENV = (() => {
  try {
    new Function("return true");
    return true;
  } catch {
    return false;
  }
})();
var compiledWriters = /* @__PURE__ */ new WeakMap();
var didWarnAboutEvalFallback = false;
var typeToPrimitive = {
  u32: "u32",
  vec2u: "u32",
  vec3u: "u32",
  vec4u: "u32",
  u16: "u16",
  i32: "i32",
  vec2i: "i32",
  vec3i: "i32",
  vec4i: "i32",
  f32: "f32",
  vec2f: "f32",
  vec3f: "f32",
  vec4f: "f32",
  f16: "f16",
  vec2h: "f16",
  vec3h: "f16",
  vec4h: "f16",
  mat2x2f: "f32",
  mat3x3f: "f32",
  mat4x4f: "f32"
};
var vertexFormatToPrimitive = {
  uint8: "u8",
  uint8x2: "u8",
  uint8x4: "u8",
  sint8: "i8",
  sint8x2: "i8",
  sint8x4: "i8",
  unorm8: "u8",
  unorm8x2: "u8",
  unorm8x4: "u8",
  snorm8: "i8",
  snorm8x2: "i8",
  snorm8x4: "i8",
  uint16: "u16",
  uint16x2: "u16",
  uint16x4: "u16",
  sint16: "i16",
  sint16x2: "i16",
  sint16x4: "i16",
  unorm16: "u16",
  unorm16x2: "u16",
  unorm16x4: "u16",
  snorm16: "i16",
  snorm16x2: "i16",
  snorm16x4: "i16",
  float16: "f16",
  float16x2: "f16",
  float16x4: "f16",
  float32: "f32",
  float32x2: "f32",
  float32x3: "f32",
  float32x4: "f32",
  uint32: "u32",
  uint32x2: "u32",
  uint32x3: "u32",
  uint32x4: "u32",
  sint32: "i32",
  sint32x2: "i32",
  sint32x3: "i32",
  sint32x4: "i32"
};
var primitiveToWriteFunction = {
  u32: "setUint32",
  i32: "setInt32",
  f32: "setFloat32",
  u16: "setUint16",
  i16: "setInt16",
  f16: "setFloat16",
  u8: "setUint8",
  i8: "setInt8"
};
var vertexFormatValueTransform = {
  unorm8: (value) => `Math.round(${value} * 255)`,
  unorm8x2: (value) => `Math.round(${value} * 255)`,
  unorm8x4: (value) => `Math.round(${value} * 255)`,
  snorm8: (value) => `Math.round(${value} * 127)`,
  snorm8x2: (value) => `Math.round(${value} * 127)`,
  snorm8x4: (value) => `Math.round(${value} * 127)`,
  unorm16: (value) => `Math.round(${value} * 65535)`,
  unorm16x2: (value) => `Math.round(${value} * 65535)`,
  unorm16x4: (value) => `Math.round(${value} * 65535)`,
  snorm16: (value) => `Math.round(${value} * 32767)`,
  snorm16x2: (value) => `Math.round(${value} * 32767)`,
  snorm16x4: (value) => `Math.round(${value} * 32767)`
};
var specialPackedFormats = {
  "unorm10-10-10-2": {
    writeFunction: "setUint32",
    generator: (offsetExpr, valueExpr) => `output.setUint32(${offsetExpr}, ((Math.round(${valueExpr}.x*1023)&0x3FF)<<22)|((Math.round(${valueExpr}.y*1023)&0x3FF)<<12)|((Math.round(${valueExpr}.z*1023)&0x3FF)<<2)|(Math.round(${valueExpr}.w*3)&3), littleEndian);
`
  },
  "unorm8x4-bgra": {
    writeFunction: "setUint8",
    generator: (offsetExpr, valueExpr) => {
      const bgraComponents = ["z", "y", "x", "w"];
      return bgraComponents.map(
        (c, idx) => `output.setUint8((${offsetExpr} + ${idx}), Math.round(${valueExpr}.${c} * 255), littleEndian);
`
      ).join("");
    }
  }
};
function buildWriter(node, offsetExpr, valueExpr, depth = 0, partial = false) {
  const emitWrite = (writeFunc, addr, value) => partial ? `if (${addr} < endOffset) { output.${writeFunc}(${addr}, ${value}, littleEndian); }
` : `output.${writeFunc}(${addr}, ${value}, littleEndian);
`;
  const emitBlock = (addr, block) => partial ? `if (${addr} < endOffset) {
${block}}
` : block;
  function go(node2, offsetExpr2, valueExpr2, depth2) {
    const loopVar = ["i", "j", "k"][depth2] || `i${depth2}`;
    if (isAtomic(node2) || isDecorated(node2) || isLooseDecorated(node2)) {
      return go(node2.inner, offsetExpr2, valueExpr2, depth2);
    }
    if (isWgslStruct(node2) || isUnstruct(node2)) {
      return Object.entries(offsetsForProps(node2)).map(([key, propOffset]) => {
        const subSchema = node2.propTypes[key];
        return subSchema ? go(subSchema, `(${offsetExpr2} + ${propOffset.offset})`, `${valueExpr2}.${key}`, depth2) : "";
      }).join("");
    }
    if (isWgslArray(node2) || isDisarray(node2)) {
      if (node2.elementCount === 0) {
        throw new Error("Cannot write using a runtime-sized schema.");
      }
      const elementSize = strideOf(node2);
      const totalSize = node2.elementCount * elementSize;
      const copyLen = partial ? `Math.min(${valueExpr2}.byteLength, Math.max(0, endOffset - (${offsetExpr2})))` : `Math.min(${valueExpr2}.byteLength, ${totalSize})`;
      let code = `if (ArrayBuffer.isView(${valueExpr2})) {
`;
      code += `  new Uint8Array(output.buffer).set(new Uint8Array(${valueExpr2}.buffer, ${valueExpr2}.byteOffset, ${copyLen}), output.byteOffset + (${offsetExpr2}));
`;
      code += `} else {
`;
      code += `for (let ${loopVar} = 0; ${loopVar} < ${node2.elementCount}; ${loopVar}++) {
`;
      if (partial) {
        code += `if ((${offsetExpr2} + ${loopVar} * ${elementSize}) >= endOffset) return;
`;
      }
      code += go(
        node2.elementType,
        `(${offsetExpr2} + ${loopVar} * ${elementSize})`,
        `${valueExpr2}[${loopVar}]`,
        depth2 + 1
      );
      code += "}\n";
      code += "}\n";
      return code;
    }
    if (isVec(node2)) {
      if (isVecBool(node2)) {
        throw new Error("Compiled writers do not support boolean vectors");
      }
      const primitive2 = typeToPrimitive[node2.type];
      const componentSize = sizeOf(node2.primitive);
      const writeFunc = primitiveToWriteFunction[primitive2];
      return Array.from(
        { length: node2.componentCount },
        (_, i) => emitWrite(writeFunc, `(${offsetExpr2} + ${i * componentSize})`, `${valueExpr2}[${i}]`)
      ).join("");
    }
    if (isMat(node2)) {
      const primitive2 = typeToPrimitive[node2.type];
      const writeFunc = primitiveToWriteFunction[primitive2];
      const matSize = isMat2x2f(node2) ? 2 : isMat3x3f(node2) ? 3 : 4;
      const components = ["x", "y", "z", "w"];
      const wgslElementStride = roundUp(matSize, 2);
      return Array.from({ length: matSize * wgslElementStride }, (_, idx) => {
        const col = Math.floor(idx / wgslElementStride);
        const row = idx % wgslElementStride;
        const addr = `(${offsetExpr2} + ${idx * 4})`;
        if (row >= matSize) {
          return emitWrite(writeFunc, addr, "0");
        }
        const packedIndex = col * matSize + row;
        return emitWrite(
          writeFunc,
          addr,
          `ArrayBuffer.isView(${valueExpr2}) ? ${valueExpr2}[${idx}] : Array.isArray(${valueExpr2}) ? ${valueExpr2}[${packedIndex}] : ${valueExpr2}.columns[${col}].${components[row]}`
        );
      }).join("");
    }
    if (isPackedData(node2)) {
      const formatName = node2.type;
      if (formatName in specialPackedFormats) {
        const handler = specialPackedFormats[formatName];
        return emitBlock(`(${offsetExpr2})`, handler.generator(offsetExpr2, valueExpr2));
      }
      const primitive2 = vertexFormatToPrimitive[formatName];
      const writeFunc = primitiveToWriteFunction[primitive2];
      const wgslType = formatToWGSLType[formatName];
      const componentCount = isVec(wgslType) ? wgslType.componentCount : 1;
      const componentSize = primitive2 === "u8" || primitive2 === "i8" ? 1 : primitive2 === "u16" || primitive2 === "i16" || primitive2 === "f16" ? 2 : 4;
      const components = ["x", "y", "z", "w"];
      const transform = vertexFormatValueTransform[formatName];
      return Array.from({ length: componentCount }, (_, idx) => {
        const accessor2 = componentCount === 1 ? valueExpr2 : `${valueExpr2}.${components[idx]}`;
        const value = transform ? transform(accessor2) : accessor2;
        return emitWrite(writeFunc, `(${offsetExpr2} + ${idx * componentSize})`, value);
      }).join("");
    }
    if (!Object.hasOwn(typeToPrimitive, node2.type)) {
      throw new Error(`Primitive ${node2.type} is unsupported by compiled writer`);
    }
    const primitive = typeToPrimitive[node2.type];
    return emitWrite(primitiveToWriteFunction[primitive], offsetExpr2, valueExpr2);
  }
  return go(node, offsetExpr, valueExpr, depth);
}
function getCompiledWriter(schema) {
  if (!EVAL_ALLOWED_IN_ENV) {
    if (!didWarnAboutEvalFallback) {
      logger.warn(
        "fallback",
        "This environment does not allow eval - using default writer as fallback"
      );
      didWarnAboutEvalFallback = true;
    }
    return void 0;
  }
  const cached2 = compiledWriters.get(schema);
  if (cached2) {
    return cached2;
  }
  try {
    const fullBody = buildWriter(schema, "offset", "value", 0, false);
    const partialBody = buildWriter(schema, "offset", "value", 0, true);
    const body = `if (offset > 0 || endOffset < output.byteLength) {
${partialBody}} else {
${fullBody}}
`;
    const fn2 = new Function(
      "output",
      "offset",
      "value",
      "littleEndian=true",
      "endOffset=output.byteLength",
      body
    );
    compiledWriters.set(schema, fn2);
    return fn2;
  } catch (error) {
    logger.warn(
      "fallback",
      `Failed to compile writer for schema: ${schema}
Reason: ${error instanceof Error ? error.message : String(error)}
Falling back to default writer`
    );
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/float16Conversion.ts
function writeFloat16(output, value) {
  output.writeUint16(toHalfBits(value));
}
function readFloat16(input) {
  return fromHalfBits(input.readUint16());
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/dataIO.ts
function writeStructLike(output, schema, value) {
  const beginning = output.currentByteOffset;
  for (const [key, { offset }] of Object.entries(offsetsForProps(schema))) {
    const property = schema.propTypes[key];
    output.seekTo(beginning + offset);
    writeData(output, property, value[key]);
  }
  output.seekTo(beginning + sizeOf(schema));
}
function writeArrayLike(output, schema, value) {
  if (schema.elementCount === 0) {
    throw new Error("Cannot write using a runtime-sized schema.");
  }
  const beginning = output.currentByteOffset;
  const stride = strideOf(schema);
  for (let i = 0; i < Math.min(schema.elementCount, value.length); i++) {
    output.seekTo(beginning + i * stride);
    writeData(output, schema.elementType, value[i]);
  }
  output.seekTo(beginning + sizeOf(schema));
}
function readStructLike(input, schema) {
  const beginning = input.currentByteOffset;
  const result = {};
  for (const [key, { offset }] of Object.entries(offsetsForProps(schema))) {
    input.seekTo(beginning + offset);
    result[key] = readData(input, schema.propTypes[key]);
  }
  input.seekTo(beginning + sizeOf(schema));
  return result;
}
function readArrayLike(input, schema) {
  if (schema.elementCount === 0) {
    throw new Error("Cannot read using a runtime-sized schema.");
  }
  const beginning = input.currentByteOffset;
  const stride = strideOf(schema);
  const elements = [];
  for (let i = 0; i < schema.elementCount; i++) {
    input.seekTo(beginning + i * stride);
    const value = readData(input, schema.elementType);
    elements.push(value);
  }
  input.seekTo(beginning + sizeOf(schema));
  return elements;
}
var dataWriters = {
  bool() {
    throw new Error("Booleans are not host-shareable");
  },
  f32(output, _schema, value) {
    output.writeFloat32(value);
  },
  f16(output, _schema, value) {
    writeFloat16(output, value);
  },
  i32(output, _schema, value) {
    output.writeInt32(value);
  },
  u32(output, _schema, value) {
    output.writeUint32(value);
  },
  u16(output, _schema, value) {
    output.writeUint16(value);
  },
  vec2f(output, _, value) {
    output.writeFloat32(value[0]);
    output.writeFloat32(value[1]);
  },
  vec2h(output, _, value) {
    writeFloat16(output, value[0]);
    writeFloat16(output, value[1]);
  },
  vec2i(output, _, value) {
    output.writeInt32(value[0]);
    output.writeInt32(value[1]);
  },
  vec2u(output, _, value) {
    output.writeUint32(value[0]);
    output.writeUint32(value[1]);
  },
  "vec2<bool>"() {
    throw new Error("Booleans are not host-shareable");
  },
  vec3f(output, _, value) {
    output.writeFloat32(value[0]);
    output.writeFloat32(value[1]);
    output.writeFloat32(value[2]);
  },
  vec3h(output, _, value) {
    writeFloat16(output, value[0]);
    writeFloat16(output, value[1]);
    writeFloat16(output, value[2]);
  },
  vec3i(output, _, value) {
    output.writeInt32(value[0]);
    output.writeInt32(value[1]);
    output.writeInt32(value[2]);
  },
  vec3u(output, _, value) {
    output.writeUint32(value[0]);
    output.writeUint32(value[1]);
    output.writeUint32(value[2]);
  },
  "vec3<bool>"() {
    throw new Error("Booleans are not host-shareable");
  },
  vec4f(output, _, value) {
    output.writeFloat32(value[0]);
    output.writeFloat32(value[1]);
    output.writeFloat32(value[2]);
    output.writeFloat32(value[3]);
  },
  vec4h(output, _, value) {
    writeFloat16(output, value[0]);
    writeFloat16(output, value[1]);
    writeFloat16(output, value[2]);
    writeFloat16(output, value[3]);
  },
  vec4i(output, _, value) {
    output.writeInt32(value[0]);
    output.writeInt32(value[1]);
    output.writeInt32(value[2]);
    output.writeInt32(value[3]);
  },
  vec4u(output, _, value) {
    output.writeUint32(value[0]);
    output.writeUint32(value[1]);
    output.writeUint32(value[2]);
    output.writeUint32(value[3]);
  },
  "vec4<bool>"() {
    throw new Error("Booleans are not host-shareable");
  },
  mat2x2f(output, _, value) {
    for (let i = 0; i < value.length; ++i) {
      output.writeFloat32(value[i]);
    }
  },
  mat3x3f(output, _, value) {
    if (value instanceof Float32Array || isMatInstance(value)) {
      for (let i = 0; i < value.length; ++i) {
        output.writeFloat32(value[i]);
      }
    } else {
      for (let i = 0; i < 3; ++i) {
        for (let j = 0; j < 3; ++j) {
          output.writeFloat32(value[3 * i + j]);
        }
        output.writeFloat32(0);
      }
    }
  },
  mat4x4f(output, _, value) {
    for (let i = 0; i < value.length; ++i) {
      output.writeFloat32(value[i]);
    }
  },
  struct: writeStructLike,
  array: writeArrayLike,
  ptr() {
    throw new Error("Pointers are not host-shareable");
  },
  atomic(output, schema, value) {
    dataWriters[schema.inner.type]?.(output, schema, value);
  },
  decorated(output, schema, value) {
    const beginning = output.currentByteOffset;
    dataWriters[schema.inner?.type]?.(output, schema.inner, value);
    output.seekTo(beginning + sizeOf(schema));
  },
  // Loose Types
  uint8(output, _, value) {
    output.writeUint8(value);
  },
  uint8x2(output, _, value) {
    output.writeUint8(value.x);
    output.writeUint8(value.y);
  },
  uint8x4(output, _, value) {
    output.writeUint8(value.x);
    output.writeUint8(value.y);
    output.writeUint8(value.z);
    output.writeUint8(value.w);
  },
  sint8(output, _, value) {
    output.writeInt8(value);
  },
  sint8x2(output, _, value) {
    output.writeInt8(value.x);
    output.writeInt8(value.y);
  },
  sint8x4(output, _, value) {
    output.writeInt8(value.x);
    output.writeInt8(value.y);
    output.writeInt8(value.z);
    output.writeInt8(value.w);
  },
  unorm8(output, _, value) {
    output.writeUint8(Math.round(value * 255));
  },
  unorm8x2(output, _, value) {
    output.writeUint8(Math.round(value.x * 255));
    output.writeUint8(Math.round(value.y * 255));
  },
  unorm8x4(output, _, value) {
    output.writeUint8(Math.round(value.x * 255));
    output.writeUint8(Math.round(value.y * 255));
    output.writeUint8(Math.round(value.z * 255));
    output.writeUint8(Math.round(value.w * 255));
  },
  snorm8(output, _, value) {
    output.writeInt8(Math.round(value * 127));
  },
  snorm8x2(output, _, value) {
    output.writeInt8(Math.round(value.x * 127));
    output.writeInt8(Math.round(value.y * 127));
  },
  snorm8x4(output, _, value) {
    output.writeInt8(Math.round(value.x * 127));
    output.writeInt8(Math.round(value.y * 127));
    output.writeInt8(Math.round(value.z * 127));
    output.writeInt8(Math.round(value.w * 127));
  },
  uint16(output, _, value) {
    output.writeUint16(value);
  },
  uint16x2(output, _, value) {
    output.writeUint16(value.x);
    output.writeUint16(value.y);
  },
  uint16x4(output, _, value) {
    output.writeUint16(value.x);
    output.writeUint16(value.y);
    output.writeUint16(value.z);
    output.writeUint16(value.w);
  },
  sint16(output, _, value) {
    output.writeInt16(value);
  },
  sint16x2(output, _, value) {
    output.writeInt16(value.x);
    output.writeInt16(value.y);
  },
  sint16x4(output, _, value) {
    output.writeInt16(value.x);
    output.writeInt16(value.y);
    output.writeInt16(value.z);
    output.writeInt16(value.w);
  },
  unorm16(output, _, value) {
    output.writeUint16(Math.round(value * 65535));
  },
  unorm16x2(output, _, value) {
    output.writeUint16(Math.round(value.x * 65535));
    output.writeUint16(Math.round(value.y * 65535));
  },
  unorm16x4(output, _, value) {
    output.writeUint16(Math.round(value.x * 65535));
    output.writeUint16(Math.round(value.y * 65535));
    output.writeUint16(Math.round(value.z * 65535));
    output.writeUint16(Math.round(value.w * 65535));
  },
  snorm16(output, _, value) {
    output.writeInt16(Math.round(value * 32767));
  },
  snorm16x2(output, _, value) {
    output.writeInt16(Math.round(value.x * 32767));
    output.writeInt16(Math.round(value.y * 32767));
  },
  snorm16x4(output, _, value) {
    output.writeInt16(Math.round(value.x * 32767));
    output.writeInt16(Math.round(value.y * 32767));
    output.writeInt16(Math.round(value.z * 32767));
    output.writeInt16(Math.round(value.w * 32767));
  },
  float16(output, _, value) {
    writeFloat16(output, value);
  },
  float16x2(output, _, value) {
    writeFloat16(output, value.x);
    writeFloat16(output, value.y);
  },
  float16x4(output, _, value) {
    writeFloat16(output, value.x);
    writeFloat16(output, value.y);
    writeFloat16(output, value.z);
    writeFloat16(output, value.w);
  },
  float32(output, _, value) {
    output.writeFloat32(value);
  },
  float32x2(output, _, value) {
    output.writeFloat32(value.x);
    output.writeFloat32(value.y);
  },
  float32x3(output, _, value) {
    output.writeFloat32(value.x);
    output.writeFloat32(value.y);
    output.writeFloat32(value.z);
  },
  float32x4(output, _, value) {
    output.writeFloat32(value.x);
    output.writeFloat32(value.y);
    output.writeFloat32(value.z);
    output.writeFloat32(value.w);
  },
  uint32(output, _, value) {
    output.writeUint32(value);
  },
  uint32x2(output, _, value) {
    output.writeUint32(value.x);
    output.writeUint32(value.y);
  },
  uint32x3(output, _, value) {
    output.writeUint32(value.x);
    output.writeUint32(value.y);
    output.writeUint32(value.z);
  },
  uint32x4(output, _, value) {
    output.writeUint32(value.x);
    output.writeUint32(value.y);
    output.writeUint32(value.z);
    output.writeUint32(value.w);
  },
  sint32(output, _, value) {
    output.writeInt32(value);
  },
  sint32x2(output, _, value) {
    output.writeInt32(value.x);
    output.writeInt32(value.y);
  },
  sint32x3(output, _, value) {
    output.writeInt32(value.x);
    output.writeInt32(value.y);
    output.writeInt32(value.z);
  },
  sint32x4(output, _, value) {
    output.writeInt32(value.x);
    output.writeInt32(value.y);
    output.writeInt32(value.z);
    output.writeInt32(value.w);
  },
  "unorm10-10-10-2"(output, _, value) {
    let packed = 0;
    packed |= (Math.round(value.x * 1023) & 1023) << 22;
    packed |= (Math.round(value.y * 1023) & 1023) << 12;
    packed |= (Math.round(value.z * 1023) & 1023) << 2;
    packed |= Math.round(value.w * 3) & 3;
    output.writeUint32(packed);
  },
  "unorm8x4-bgra"(output, _, value) {
    output.writeUint8(Math.round(value.z * 255));
    output.writeUint8(Math.round(value.y * 255));
    output.writeUint8(Math.round(value.x * 255));
    output.writeUint8(Math.round(value.w * 255));
  },
  disarray: writeArrayLike,
  unstruct: writeStructLike,
  "loose-decorated"(output, schema, value) {
    const beginning = output.currentByteOffset;
    const writer = dataWriters[schema.inner?.type];
    writer?.(output, schema.inner, value);
    output.seekTo(beginning + sizeOf(schema));
    return value;
  }
  // TODO: Move texture IO logic here after we expand repr to have in/out variants
};
function writeData(output, schema, value) {
  if (ArrayBuffer.isView(value)) {
    const src = value;
    const expected = sizeOf(schema);
    if (src.byteLength !== expected) {
      logger.warn(
        "suspicious",
        `TypedArray size mismatch: schema expects ${expected} bytes, got ${src.byteLength}. ` + (src.byteLength < expected ? "Data truncated." : "Excess ignored.")
      );
    }
    const start = output.currentByteOffset;
    output.writeSlice(
      new Uint8Array(src.buffer, src.byteOffset, Math.min(src.byteLength, expected))
    );
    output.seekTo(start + expected);
    return;
  }
  const writer = dataWriters[schema.type];
  if (!writer) {
    throw new Error(`Cannot write data of type '${schema.type}'.`);
  }
  writer(output, schema, value);
}
var dataReaders = {
  bool() {
    throw new Error("Booleans are not host-shareable");
  },
  f32(input) {
    return input.readFloat32();
  },
  f16(input) {
    return readFloat16(input);
  },
  i32(input) {
    return input.readInt32();
  },
  u32(input) {
    return input.readUint32();
  },
  u16(input) {
    return input.readUint16();
  },
  vec2f(input) {
    return vec2f(input.readFloat32(), input.readFloat32());
  },
  vec3f(input) {
    return vec3f(input.readFloat32(), input.readFloat32(), input.readFloat32());
  },
  vec4f(input) {
    return vec4f(
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32()
    );
  },
  vec2h(input) {
    return vec2h(readFloat16(input), readFloat16(input));
  },
  vec3h(input) {
    return vec3h(readFloat16(input), readFloat16(input), readFloat16(input));
  },
  vec4h(input) {
    return vec4h(readFloat16(input), readFloat16(input), readFloat16(input), readFloat16(input));
  },
  vec2i(input) {
    return vec2i(input.readInt32(), input.readInt32());
  },
  vec3i(input) {
    return vec3i(input.readInt32(), input.readInt32(), input.readInt32());
  },
  vec4i(input) {
    return vec4i(input.readInt32(), input.readInt32(), input.readInt32(), input.readInt32());
  },
  vec2u(input) {
    return vec2u(input.readUint32(), input.readUint32());
  },
  vec3u(input) {
    return vec3u(input.readUint32(), input.readUint32(), input.readUint32());
  },
  vec4u(input) {
    return vec4u(input.readUint32(), input.readUint32(), input.readUint32(), input.readUint32());
  },
  "vec2<bool>"() {
    throw new Error("Booleans are not host-shareable");
  },
  "vec3<bool>"() {
    throw new Error("Booleans are not host-shareable");
  },
  "vec4<bool>"() {
    throw new Error("Booleans are not host-shareable");
  },
  mat2x2f(input) {
    return mat2x2f(
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32()
    );
  },
  mat3x3f(input) {
    const skipOneAfter = () => {
      const value = input.readFloat32();
      input.readFloat32();
      return value;
    };
    return mat3x3f(
      input.readFloat32(),
      input.readFloat32(),
      skipOneAfter(),
      //
      input.readFloat32(),
      input.readFloat32(),
      skipOneAfter(),
      //
      input.readFloat32(),
      input.readFloat32(),
      skipOneAfter()
    );
  },
  mat4x4f(input) {
    return mat4x4f(
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      //
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      //
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      //
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32(),
      input.readFloat32()
    );
  },
  struct: readStructLike,
  array: readArrayLike,
  ptr() {
    throw new Error("Pointers are not host-shareable");
  },
  atomic(input, schema) {
    return readData(input, schema.inner);
  },
  decorated(input, schema) {
    const beginning = input.currentByteOffset;
    const value = readData(input, schema.inner);
    input.seekTo(beginning + sizeOf(schema));
    return value;
  },
  // Loose Types
  uint8: (i) => i.readUint8(),
  uint8x2: (i) => vec2u(i.readUint8(), i.readUint8()),
  uint8x4: (i) => vec4u(i.readUint8(), i.readUint8(), i.readUint8(), i.readUint8()),
  sint8: (i) => i.readInt8(),
  sint8x2: (i) => {
    return vec2i(i.readInt8(), i.readInt8());
  },
  sint8x4: (i) => vec4i(i.readInt8(), i.readInt8(), i.readInt8(), i.readInt8()),
  unorm8: (i) => i.readUint8() / 255,
  unorm8x2: (i) => vec2f(i.readUint8() / 255, i.readUint8() / 255),
  unorm8x4: (i) => vec4f(i.readUint8() / 255, i.readUint8() / 255, i.readUint8() / 255, i.readUint8() / 255),
  snorm8: (i) => i.readInt8() / 127,
  snorm8x2: (i) => vec2f(i.readInt8() / 127, i.readInt8() / 127),
  snorm8x4: (i) => vec4f(i.readInt8() / 127, i.readInt8() / 127, i.readInt8() / 127, i.readInt8() / 127),
  uint16: (i) => i.readUint16(),
  uint16x2: (i) => vec2u(i.readUint16(), i.readUint16()),
  uint16x4: (i) => vec4u(i.readUint16(), i.readUint16(), i.readUint16(), i.readUint16()),
  sint16: (i) => i.readInt16(),
  sint16x2: (i) => vec2i(i.readInt16(), i.readInt16()),
  sint16x4: (i) => vec4i(i.readInt16(), i.readInt16(), i.readInt16(), i.readInt16()),
  unorm16: (i) => i.readUint16() / 65535,
  unorm16x2: (i) => vec2f(i.readUint16() / 65535, i.readUint16() / 65535),
  unorm16x4: (i) => vec4f(
    i.readUint16() / 65535,
    i.readUint16() / 65535,
    i.readUint16() / 65535,
    i.readUint16() / 65535
  ),
  snorm16: (i) => i.readInt16() / 32767,
  snorm16x2: (i) => vec2f(i.readInt16() / 32767, i.readInt16() / 32767),
  snorm16x4: (i) => vec4f(
    i.readInt16() / 32767,
    i.readInt16() / 32767,
    i.readInt16() / 32767,
    i.readInt16() / 32767
  ),
  float16(i) {
    return readFloat16(i);
  },
  float16x2: (i) => vec2f(readFloat16(i), readFloat16(i)),
  float16x4: (i) => vec4f(readFloat16(i), readFloat16(i), readFloat16(i), readFloat16(i)),
  float32: (i) => i.readFloat32(),
  float32x2: (i) => vec2f(i.readFloat32(), i.readFloat32()),
  float32x3: (i) => vec3f(i.readFloat32(), i.readFloat32(), i.readFloat32()),
  float32x4: (i) => vec4f(i.readFloat32(), i.readFloat32(), i.readFloat32(), i.readFloat32()),
  uint32: (i) => i.readUint32(),
  uint32x2: (i) => vec2u(i.readUint32(), i.readUint32()),
  uint32x3: (i) => vec3u(i.readUint32(), i.readUint32(), i.readUint32()),
  uint32x4: (i) => vec4u(i.readUint32(), i.readUint32(), i.readUint32(), i.readUint32()),
  sint32: (i) => i.readInt32(),
  sint32x2: (i) => vec2i(i.readInt32(), i.readInt32()),
  sint32x3: (i) => vec3i(i.readInt32(), i.readInt32(), i.readInt32()),
  sint32x4: (i) => vec4i(i.readInt32(), i.readInt32(), i.readInt32(), i.readInt32()),
  "unorm10-10-10-2"(i) {
    const packed = i.readUint32();
    const r = (packed >>> 22) / 1023;
    const g = (packed >> 12 & 1023) / 1023;
    const b = (packed >> 2 & 1023) / 1023;
    const a = (packed & 3) / 3;
    return vec4f(r, g, b, a);
  },
  "unorm8x4-bgra"(i) {
    const b = i.readByte() / 255;
    const g = i.readByte() / 255;
    const r = i.readByte() / 255;
    const a = i.readByte() / 255;
    return vec4f(r, g, b, a);
  },
  unstruct: readStructLike,
  disarray: readArrayLike,
  "loose-decorated"(input, schema) {
    const beginning = input.currentByteOffset;
    const value = readData(input, schema.inner);
    input.seekTo(beginning + sizeOf(schema));
    return value;
  }
  // TODO: Move texture IO logic here after we expand repr to have in/out variants
};
function readData(input, schema) {
  const reader = dataReaders[schema.type];
  if (!reader) {
    throw new Error(`Cannot read data of type '${schema.type}'.`);
  }
  return reader(input, schema);
}
var endianness = getSystemEndianness();
function calculateOffsets(options, schema, data) {
  const bufferSize = sizeOf(schema);
  const startOffset = options?.startOffset ?? 0;
  let naturalSize = void 0;
  if (isWgslArray(schema) && Array.isArray(data)) {
    const arrayData = data;
    naturalSize = arrayData.length * strideOf(schema);
  } else if (ArrayBuffer.isView(data) || data instanceof ArrayBuffer) {
    naturalSize = data.byteLength;
  }
  const naturalEndOffset = naturalSize !== void 0 ? Math.min(startOffset + naturalSize, bufferSize) : void 0;
  const endOffset = options?.endOffset ?? naturalEndOffset ?? bufferSize;
  return { startOffset, endOffset };
}
function writeToArrayBuffer(buffer2, schema, data, options) {
  const { startOffset, endOffset } = calculateOffsets(options, schema, data);
  if (data instanceof ArrayBuffer || ArrayBuffer.isView(data)) {
    const src = data instanceof ArrayBuffer ? new Uint8Array(data) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    const regionSize = endOffset - startOffset;
    if (src.byteLength !== regionSize) {
      logger.warn(
        "suspicious",
        `Buffer size mismatch: expected ${regionSize} bytes, got ${src.byteLength}. ` + (src.byteLength < regionSize ? "Data truncated." : "Excess ignored.")
      );
    }
    const copyLen = Math.min(src.byteLength, regionSize);
    new Uint8Array(buffer2).set(src.subarray(0, copyLen), startOffset);
    return;
  }
  const dataView = new DataView(buffer2);
  const isLittleEndian2 = endianness === "little";
  const compiledWriter = getCompiledWriter(schema);
  if (compiledWriter) {
    try {
      compiledWriter(dataView, startOffset, data, isLittleEndian2, endOffset);
      return;
    } catch (error) {
      logger.warn(
        "fallback",
        `Error when using compiled writer for data type '${schema.type}' (${getName(schema) ?? "unnamed"}) - this is likely a bug, please submit an issue at https://github.com/software-mansion/TypeGPU/issues
Using fallback writer instead.`,
        error
      );
    }
  }
  const writer = new BufferWriter(buffer2);
  writer.seekTo(startOffset);
  writeData(writer, schema, data);
}
function readFromArrayBuffer(buffer2, schema) {
  return readData(new BufferReader(buffer2), schema);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/partialIO.ts
function convertPartialToPatch(schema, data) {
  if (data === void 0 || data === null) {
    return data;
  }
  if (isWgslStruct(schema) || isUnstruct(schema)) {
    const result = {};
    const record = data;
    for (const key of Object.keys(schema.propTypes)) {
      const subSchema = schema.propTypes[key];
      const value = record[key];
      if (value !== void 0 && subSchema) {
        result[key] = convertPartialToPatch(subSchema, value);
      }
    }
    return result;
  }
  if (isWgslArray(schema) || isDisarray(schema)) {
    const arrSchema = schema;
    const result = {};
    for (const { idx, value } of data) {
      result[idx] = convertPartialToPatch(arrSchema.elementType, value);
    }
    return result;
  }
  return data;
}
var isLittleEndian = getSystemEndianness() === "little";
function getPatchInstructions(schema, data, targetBuffer, validateRange) {
  const totalSize = sizeOf(schema);
  if (totalSize === 0 || data === void 0 || data === null) {
    return [];
  }
  const buf = targetBuffer ?? new ArrayBuffer(totalSize);
  const writer = new BufferWriter(buf);
  const compiledView = new DataView(buf);
  const segments = [];
  const pendingWrites = [];
  function collect(node, value, offset, padding) {
    if (value === void 0 || value === null) {
      return;
    }
    if (isWgslStruct(node) || isUnstruct(node)) {
      const propOffsets = offsetsForProps(node);
      for (const [key, propOffset] of Object.entries(propOffsets)) {
        const childValue = value[key];
        const subSchema = node.propTypes[key];
        if (childValue !== void 0 && subSchema) {
          collect(subSchema, childValue, offset + propOffset.offset, propOffset.padding ?? padding);
        }
      }
      return;
    }
    if (isWgslArray(node) || isDisarray(node)) {
      const arrSchema = node;
      const elementSize = strideOf(arrSchema);
      const elementPadding = elementSize - sizeOf(arrSchema.elementType);
      if (ArrayBuffer.isView(value)) {
        const copyLen = Math.min(value.byteLength, arrSchema.elementCount * elementSize);
        pendingWrites.push(() => {
          new Uint8Array(buf, offset, copyLen).set(
            new Uint8Array(value.buffer, value.byteOffset, copyLen)
          );
        });
        segments.push({ start: offset, end: offset + copyLen, padding });
        return;
      }
      if (Array.isArray(value)) {
        for (let i = 0; i < Math.min(arrSchema.elementCount, value.length); i++) {
          collect(arrSchema.elementType, value[i], offset + i * elementSize, elementPadding);
        }
        return;
      }
      const sparse = value;
      for (const key of Object.keys(sparse)) {
        const idx = Number(key);
        if (!Number.isNaN(idx)) {
          collect(arrSchema.elementType, sparse[key], offset + idx * elementSize, elementPadding);
        }
      }
      return;
    }
    const leafSize = sizeOf(node);
    const compiledWriter = getCompiledWriter(node);
    pendingWrites.push(() => {
      if (compiledWriter) {
        compiledWriter(compiledView, offset, value, isLittleEndian, offset + leafSize);
      } else {
        writer.seekTo(offset);
        writeData(writer, node, value);
      }
    });
    segments.push({ start: offset, end: offset + leafSize, padding });
  }
  collect(schema, data, 0);
  const runs = [];
  let run = null;
  for (const seg of segments) {
    if (run && seg.start === run.end + (run.padding ?? 0)) {
      run = { start: run.start, end: seg.end, padding: seg.padding };
    } else {
      if (run) {
        runs.push(run);
      }
      run = seg;
    }
  }
  if (run) {
    runs.push(run);
  }
  const uploads = runs.map(({ start, end }) => ({
    start,
    end,
    uploadSize: validateRange?.(start, end) ?? end - start
  }));
  for (const write of pendingWrites) {
    write();
  }
  return uploads.map(({ start, end, uploadSize }) => ({
    gpuOffset: start,
    data: new Uint8Array(buf, start, end - start).slice(),
    uploadSize
  }));
}
function patchArrayBuffer(buffer2, schema, data) {
  const instructions = getPatchInstructions(schema, data, buffer2);
  const mappedView = new Uint8Array(buffer2);
  for (const { data: data2, gpuOffset } of instructions) {
    mappedView.set(data2, gpuOffset);
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/extension.ts
var NotStorageError = class _NotStorageError extends Error {
  constructor(value) {
    super(
      `Resource '${getName(value) ?? "<unnamed>"}' cannot be bound as 'storage'. Use .$usage('storage') to allow it.`
    );
    Object.setPrototypeOf(this, _NotStorageError.prototype);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/buffer/bufferBinding.ts
function isBufferBinding(value) {
  return value instanceof TgpuBufferBindingImpl;
}
function isUniformBinding(value) {
  return isBufferBinding(value) && value.resourceType === "uniform";
}
function isMutableBinding(value) {
  return isBufferBinding(value) && value.resourceType === "mutable";
}
function isReadonlyBinding(value) {
  return isBufferBinding(value) && value.resourceType === "readonly";
}
var isBufferShorthand = isBufferBinding;
var TgpuBufferBindingImpl = class _TgpuBufferBindingImpl {
  [$soul];
  [$getNameForward];
  resourceType;
  static {
    _TgpuBufferBindingImpl.prototype[$internal] = true;
    makeDereferenceable(
      makeResolvable(_TgpuBufferBindingImpl.prototype, {
        asString() {
          return `${this.resourceType}BufferBinding:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          const dataType = this.buffer.dataType;
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          const { group, binding } = ctx.allocateFixedEntry(
            this.resourceType === "uniform" ? { uniform: dataType } : { storage: dataType, access: this.resourceType },
            this.buffer
          );
          return ctx.gen.declareGlobalVar({
            group,
            binding,
            scope: this.resourceType,
            id,
            dataType,
            init: void 0
          });
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this.buffer.dataType,
              /* origin */
              this.resourceType,
              /* possibleSideEffects */
              false
            );
          }
        },
        simulateMode: {
          get(state) {
            if (!state.buffers.has(this.buffer)) {
              state.buffers.set(
                this.buffer,
                schemaCallWrapper(this.buffer.dataType, this.buffer.initial)
              );
            }
            return state.buffers.get(this.buffer);
          },
          set(state, value) {
            state.buffers.set(this.buffer, value);
          }
        },
        normalMode: {
          get() {
            throw new IllegalBufferAccessError(
              isInsideTgpuFn() ? `Cannot access ${String(
                this.buffer
              )}. TypeGPU functions that depends on GPU resources need to be part of a compute dispatch, draw call or simulation` : ".$ is inaccessible during normal JS execution. Try `.read()`"
            );
          },
          set() {
            throw new IllegalBufferAccessError(
              isInsideTgpuFn() ? `Cannot access ${String(
                this.buffer
              )}. TypeGPU functions that depends on GPU resources need to be part of a compute dispatch, draw call or simulation` : ".$ is inaccessible during normal JS execution. Try `.write()`"
            );
          }
        }
      }
    );
  }
  constructor(usage, buffer2) {
    this.resourceType = usage;
    this[$getNameForward] = buffer2;
    this[$soul] = {
      type: usage,
      buffer: buffer2,
      label: void 0
    };
  }
  get buffer() {
    return this[$soul].buffer;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
  write(data, options) {
    this.buffer.write(data, options);
  }
  /** @deprecated Use {@link patch} instead. */
  writePartial(data) {
    this.buffer.writePartial(data);
  }
  patch(data) {
    this.buffer.patch(data);
  }
  read() {
    return this.buffer.read();
  }
};
var mutableUsageMap = /* @__PURE__ */ new WeakMap();
function mutable(buffer2) {
  if (!isUsableAsStorage(buffer2)) {
    throw new Error(
      `Cannot call as('mutable') on ${buffer2}, as it is not allowed to be used as storage. To allow it, call .$usage('storage') when creating the buffer.`
    );
  }
  let usage = mutableUsageMap.get(buffer2);
  if (!usage) {
    usage = new TgpuBufferBindingImpl("mutable", buffer2);
    mutableUsageMap.set(buffer2, usage);
  }
  return usage;
}
var readonlyUsageMap = /* @__PURE__ */ new WeakMap();
function readonly(buffer2) {
  if (!isUsableAsStorage(buffer2)) {
    throw new Error(
      `Cannot call as('readonly') on ${buffer2}, as it is not allowed to be used as storage. To allow it, call .$usage('storage') when creating the buffer.`
    );
  }
  let usage = readonlyUsageMap.get(buffer2);
  if (!usage) {
    usage = new TgpuBufferBindingImpl("readonly", buffer2);
    readonlyUsageMap.set(buffer2, usage);
  }
  return usage;
}
var uniformUsageMap = /* @__PURE__ */ new WeakMap();
function uniform(buffer2) {
  if (!isUsableAsUniform(buffer2)) {
    throw new Error(
      `Cannot call as('uniform') on ${buffer2}, as it is not allowed to be used as a uniform. To allow it, call .$usage('uniform') when creating the buffer.`
    );
  }
  let usage = uniformUsageMap.get(buffer2);
  if (!usage) {
    usage = new TgpuBufferBindingImpl("uniform", buffer2);
    uniformUsageMap.set(buffer2, usage);
  }
  return usage;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/isContiguous.ts
function isContiguous(schema) {
  return getLayoutInfo(schema, "isContiguous");
}
function PUBLIC_isContiguous(schema) {
  return isContiguous(schema);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/getLongestContiguousPrefix.ts
function getLongestContiguousPrefix(schema) {
  return getLayoutInfo(schema, "longestContiguousPrefix");
}
function PUBLIC_getLongestContiguousPrefix(schema) {
  return getLongestContiguousPrefix(schema);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/offsetUtils.ts
var OFFSET_MARKER = /* @__PURE__ */ Symbol("indirectOffset");
var CONTIGUOUS_MARKER = /* @__PURE__ */ Symbol("indirectContiguous");
function minContiguous(a, b) {
  return Number.isNaN(a) ? b : Math.min(a, b);
}
function isOffsetProxy(value) {
  return typeof value === "object" && value !== null && OFFSET_MARKER in value && CONTIGUOUS_MARKER in value;
}
function scalarNode(offset, contiguous) {
  return { [OFFSET_MARKER]: offset, [CONTIGUOUS_MARKER]: contiguous };
}
function getMarker(target, prop) {
  if (prop === OFFSET_MARKER) {
    return target[OFFSET_MARKER];
  }
  if (prop === CONTIGUOUS_MARKER) {
    return target[CONTIGUOUS_MARKER];
  }
  return void 0;
}
function makeProxy(schema, baseOffset, contiguous) {
  const unwrapped = undecorate(schema);
  if (isVec(unwrapped)) {
    return makeVecProxy(unwrapped, scalarNode(baseOffset, contiguous));
  }
  if (isMat(unwrapped)) {
    return makeMatProxy(unwrapped, scalarNode(baseOffset, contiguous));
  }
  if (isWgslStruct(unwrapped) || isUnstruct(unwrapped)) {
    return makeStructProxy(unwrapped, scalarNode(baseOffset, contiguous));
  }
  if (isWgslArray(unwrapped) || isDisarray(unwrapped)) {
    return makeArrayProxy(unwrapped, scalarNode(baseOffset, contiguous));
  }
  if (isPackedData(unwrapped)) {
    return makePackedProxy(unwrapped, scalarNode(baseOffset, contiguous));
  }
  return scalarNode(baseOffset, contiguous);
}
function createOffsetProxy(schema, baseOffset = 0) {
  return makeProxy(schema, baseOffset, sizeOf(undecorate(schema)));
}
var vecPropToIndex = {
  x: 0,
  y: 1,
  z: 2,
  w: 3,
  r: 0,
  g: 1,
  b: 2,
  a: 3,
  "0": 0,
  "1": 1,
  "2": 2,
  "3": 3
};
function makeVecProxy(vec, parent) {
  const baseOffset = parent[OFFSET_MARKER];
  const componentCount = vec.componentCount;
  const componentSize = sizeOf(vec.primitive);
  return new Proxy(parent, {
    get(t, prop) {
      const marker = getMarker(t, prop);
      if (marker !== void 0) {
        return marker;
      }
      if (typeof prop !== "string") {
        return void 0;
      }
      const index = vecPropToIndex[prop] ?? -1;
      if (index < 0 || index >= componentCount) {
        return void 0;
      }
      const byteOffset = index * componentSize;
      const contiguous = Math.max(0, t[CONTIGUOUS_MARKER] - byteOffset);
      return scalarNode(baseOffset + byteOffset, contiguous);
    }
  });
}
function makePackedProxy(packed, parent) {
  return new Proxy(parent, {
    get(t, prop) {
      const marker = getMarker(t, prop);
      if (marker !== void 0) {
        return marker;
      }
      if (typeof prop === "string" && vecPropToIndex[prop] !== void 0) {
        throw new Error(
          `memoryLayoutOf: accessing components of packed vertex format '${packed.type}' is not supported.`
        );
      }
      return void 0;
    }
  });
}
function makeMatProxy(mat, parent) {
  const [columnCount, columnSchema] = mat.type === "mat2x2f" ? [2, vec2f] : mat.type === "mat3x3f" ? [3, vec3f] : [4, vec4f];
  const elementSize = 4;
  const columnSize = columnCount * elementSize;
  const columnStride = columnCount === 2 ? 8 : 16;
  const hasPadding = columnCount === 3;
  const remainingFromParent = parent[CONTIGUOUS_MARKER];
  const ownProxy = !hasPadding ? parent : scalarNode(parent[OFFSET_MARKER], minContiguous(remainingFromParent, columnSize));
  const columns = new Proxy(ownProxy, {
    get(t, prop) {
      const marker = getMarker(t, prop);
      if (marker !== void 0) {
        return marker;
      }
      if (typeof prop !== "string") {
        return void 0;
      }
      if (prop === "length") {
        return columnCount;
      }
      const idx = Number(prop);
      if (!Number.isInteger(idx) || idx < 0 || idx >= columnCount) {
        return void 0;
      }
      const columnOffset = idx * columnStride;
      const contiguous = hasPadding ? columnSize : Math.max(0, remainingFromParent - columnOffset);
      return makeVecProxy(
        columnSchema,
        scalarNode(parent[OFFSET_MARKER] + columnOffset, contiguous)
      );
    }
  });
  return new Proxy(ownProxy, {
    get(t, prop) {
      const marker = getMarker(t, prop);
      if (marker !== void 0) {
        return marker;
      }
      if (typeof prop !== "string") {
        return void 0;
      }
      if (prop === "columns") {
        return columns;
      }
      const index = Number(prop);
      if (!Number.isInteger(index) || index < 0 || index * elementSize >= columnCount * columnStride) {
        return void 0;
      }
      const byteOffset = elementSize * index;
      if (byteOffset % columnStride === columnSize) {
        return void 0;
      }
      const remaining = Math.max(0, remainingFromParent - byteOffset);
      const columnEnd = Math.floor(byteOffset / columnStride) * columnStride + columnSize;
      const localRemaining = columnEnd - byteOffset;
      return scalarNode(t[OFFSET_MARKER] + byteOffset, hasPadding ? localRemaining : remaining);
    }
  });
}
function makeArrayProxy(array, parent) {
  const elementType = array.elementType;
  const elementSize = sizeOf(undecorate(elementType));
  const stride = strideOf(array);
  const hasPadding = stride > elementSize;
  const elementLCP = getLongestContiguousPrefix(elementType);
  const remainingFromParent = parent[CONTIGUOUS_MARKER];
  const ownProxy = isContiguous(array) ? parent : scalarNode(
    parent[OFFSET_MARKER],
    minContiguous(remainingFromParent, getLongestContiguousPrefix(array))
  );
  return new Proxy(ownProxy, {
    get(t, prop) {
      const marker = getMarker(t, prop);
      if (marker !== void 0) {
        return marker;
      }
      if (typeof prop !== "string") {
        return void 0;
      }
      if (prop === "length") {
        return array.elementCount;
      }
      const index = Number(prop);
      if (!Number.isInteger(index) || index < 0 || index >= array.elementCount) {
        return void 0;
      }
      const elementOffset = index * stride;
      const remaining = Math.max(0, remainingFromParent - elementOffset);
      let childContiguous;
      if (hasPadding) {
        childContiguous = minContiguous(remaining, elementSize);
      } else if (!isContiguous(elementType) && index < array.elementCount - 1) {
        childContiguous = elementSize + elementLCP;
      } else {
        childContiguous = remaining;
      }
      return makeProxy(elementType, t[OFFSET_MARKER] + elementOffset, childContiguous);
    }
  });
}
function makeStructProxy(struct2, parent) {
  const offsets = offsetsForProps(struct2);
  const propTypes = struct2.propTypes;
  const props = Object.entries(propTypes);
  const structSize = sizeOf(struct2);
  const remainingFromParent = parent[CONTIGUOUS_MARKER];
  const ownProxy = isContiguous(struct2) ? parent : scalarNode(
    parent[OFFSET_MARKER],
    minContiguous(remainingFromParent, getLongestContiguousPrefix(struct2))
  );
  const meta = /* @__PURE__ */ new Map();
  let nextPropLocalRemainingData = 0;
  let nextPropRunReachesEnd = false;
  for (let i = props.length - 1; i >= 0; i--) {
    const [name, type] = props[i];
    const info = offsets[name];
    const dataSize = sizeOf(undecorate(type));
    const noGapAfter = (info.padding ?? 0) === 0 && sizeOf(type) === dataSize;
    let dataAfter = 0;
    let runReachesEnd = false;
    if (noGapAfter) {
      if (i === props.length - 1) {
        runReachesEnd = true;
      } else {
        const [, nextType] = props[i + 1];
        if (isContiguous(nextType)) {
          dataAfter = sizeOf(nextType) + nextPropLocalRemainingData;
          runReachesEnd = nextPropRunReachesEnd;
        } else {
          dataAfter = getLongestContiguousPrefix(nextType);
        }
      }
    }
    meta.set(name, {
      offset: info.offset,
      localRemaining: dataSize + dataAfter,
      runReachesEnd
    });
    nextPropLocalRemainingData = dataAfter;
    nextPropRunReachesEnd = runReachesEnd;
  }
  return new Proxy(ownProxy, {
    get(t, prop) {
      const marker = getMarker(t, prop);
      if (marker !== void 0) {
        return marker;
      }
      if (typeof prop !== "string") {
        return void 0;
      }
      const m = meta.get(prop);
      const propSchema = propTypes[prop];
      if (!m || !propSchema) {
        return void 0;
      }
      const childContiguous = m.runReachesEnd ? m.localRemaining + Math.max(0, remainingFromParent - structSize) : m.localRemaining;
      return makeProxy(propSchema, t[OFFSET_MARKER] + m.offset, childContiguous);
    }
  });
}
function memoryLayoutOf(schema, accessor2) {
  if (!accessor2) {
    return {
      offset: 0,
      contiguous: getLongestContiguousPrefix(schema)
    };
  }
  const proxy = createOffsetProxy(schema);
  const result = accessor2(proxy);
  if (isOffsetProxy(result)) {
    return {
      offset: result[OFFSET_MARKER],
      contiguous: result[CONTIGUOUS_MARKER]
    };
  }
  throw new Error(
    "memoryLayoutOf: accessor did not return a schema element. Make sure the accessor navigates to a field or element of the schema (e.g. `(s) => s.position.x`)."
  );
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/webgpuLimitations.ts
function warnIfOverflow(layouts, limits) {
  const entries = Object.values(layouts).flatMap((layout) => Object.values(layout.entries)).filter((entry) => entry !== null);
  const uniform2 = entries.filter((entry) => "uniform" in entry).length;
  const storage = entries.filter((entry) => "storage" in entry).length;
  if (uniform2 > limits.maxUniformBuffersPerShaderStage) {
    logger.warn(
      "webgpu-limits-exceeded",
      `Total number of uniform buffers (${uniform2}) exceeds maxUniformBuffersPerShaderStage (${limits.maxUniformBuffersPerShaderStage}). Consider:
1. Grouping some of the uniforms into one using 'd.struct',
2. Increasing the limit when requesting a device or creating a root.`
    );
  }
  if (storage > limits.maxStorageBuffersPerShaderStage) {
    logger.warn(
      "webgpu-limits-exceeded",
      `Total number of storage buffers (${storage}) exceeds maxStorageBuffersPerShaderStage (${limits.maxStorageBuffersPerShaderStage}).`
    );
  }
}
function requiredAlignOf(schema) {
  if (isWgslStruct(schema) || isWgslArray(schema)) {
    return roundUp(alignmentOf(schema), 16);
  }
  return alignmentOf(schema);
}
function warnIfNotUniformAligned(schema) {
  if (!logger.isEnabled("uniform-schema-misaligned")) {
    return;
  }
  checkUniformAlignment(schema);
}
function checkUniformAlignment(schema) {
  if (isWgslArray(schema)) {
    checkUniformAlignment(schema.elementType);
    const stride = strideOf(schema);
    if (stride % 16 !== 0) {
      logger.warn(
        "uniform-schema-misaligned",
        `Schema '${getName(schema.elementType) ?? "<unnamed>"}' is used in an array in a uniform buffer, and its stride (${stride}) is not a multiple of 16.
This is not portable (see https://www.w3.org/TR/WGSL/#address-space-layout-constraints), and will break on some devices.
To address this, put the element schema in a struct and wrap the prop in 'd.align(16, ...)', or use a different schema like 'vec4f'.`
      );
    }
  }
  if (isWgslStruct(schema)) {
    Object.values(schema.propTypes).forEach(checkUniformAlignment);
    Object.entries(schema.propTypes).forEach(([key, value]) => {
      const offset = memoryLayoutOf(schema, (schema2) => schema2[key]).offset;
      const requiredAlignment = requiredAlignOf(value);
      if (offset % requiredAlignment) {
        logger.warn(
          "uniform-schema-misaligned",
          `Schema '${getName(schema) ?? "<unnamed>"}' is used in a uniform buffer, and its property '${key}' does not meet required alignment (offset is ${offset}, required alignment is ${requiredAlignment}).
This is not portable (see https://www.w3.org/TR/WGSL/#address-space-layout-constraints), and will break on some devices.
To address this, wrap the property '${key}' in 'd.align(${requiredAlignment}, ...)'.`
        );
      }
    });
    const keys = Object.keys(schema.propTypes);
    for (let i = 0; i < keys.length - 1; i++) {
      const thisKey = keys[i];
      const nextKey = keys[i + 1];
      invariant(thisKey && nextKey);
      const thisValue = schema.propTypes[thisKey];
      invariant(thisValue);
      if (!isWgslStruct(thisValue)) {
        continue;
      }
      const minimumDifference = roundUp(sizeOf(thisValue), 16);
      const thisKeyOffset = memoryLayoutOf(schema, (schema2) => schema2[thisKey]).offset;
      const nextKeyOffset = memoryLayoutOf(schema, (schema2) => schema2[nextKey]).offset;
      const difference = nextKeyOffset - thisKeyOffset;
      if (minimumDifference > difference) {
        logger.warn(
          "uniform-schema-misaligned",
          `Schema '${getName(schema) ?? "<unnamed>"}' is used in a uniform buffer, and the difference between memory offsets of '${thisKey}' and '${nextKey}' props (${difference}) is less than recommended (${minimumDifference}).
This is not portable (see https://www.w3.org/TR/WGSL/#address-space-layout-constraints), and will break on some devices.
To address this, wrap the '${thisKey}' prop in 'd.size(${minimumDifference}, ...)'.`
        );
      }
    }
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/buffer/buffer.ts
var usageToUsageConstructor = { uniform, mutable, readonly };
function physicalSizeOf(schema) {
  return roundUp(sizeOf(schema), 4);
}
function INTERNAL_createBuffer(group, typeSchema, initialOrBuffer) {
  if (!isWgslData(typeSchema)) {
    return new TgpuBufferImpl(group, typeSchema, initialOrBuffer, ["storage", "uniform"]);
  }
  return new TgpuBufferImpl(group, typeSchema, initialOrBuffer);
}
var TgpuBufferImpl = class {
  [$internal];
  [$soul];
  resourceType = "buffer";
  #ownBuffer;
  #destroyed = false;
  #internalBuffer;
  get #hostBuffer() {
    return this.#internalBuffer ??= new ArrayBuffer(physicalSizeOf(this.dataType));
  }
  #mappedRange;
  #initialCallback;
  #disallowedUsages;
  initial;
  usableAsUniform = false;
  usableAsStorage = false;
  usableAsVertex = false;
  usableAsIndex = false;
  usableAsIndirect = false;
  constructor(root, dataType, initialOrBuffer, disallowedUsages) {
    this[$soul] = {
      type: "buffer",
      device: root.device,
      dataType,
      flags: GPUBufferUsage.COPY_DST | GPUBufferUsage.COPY_SRC,
      usages: [],
      raw: void 0,
      label: void 0
    };
    this.#disallowedUsages = disallowedUsages;
    if (isGPUBuffer(initialOrBuffer)) {
      this.#ownBuffer = false;
      this[$soul].raw = initialOrBuffer;
    } else {
      this.#ownBuffer = true;
      if (typeof initialOrBuffer === "function") {
        this.#initialCallback = initialOrBuffer;
      } else {
        this.initial = initialOrBuffer;
      }
    }
    this[$internal] = {
      root,
      materialize: () => {
        if (this.#destroyed) {
          throw new Error("This buffer has been destroyed");
        }
        const soul = this[$soul];
        if (!soul.raw) {
          soul.raw = soul.device.createBuffer({
            size: physicalSizeOf(soul.dataType),
            usage: soul.flags,
            mappedAtCreation: !!this.initial || !!this.#initialCallback,
            label: getName(this) ?? "<unnamed>"
          });
          if (this.initial || this.#initialCallback) {
            if (this.#initialCallback) {
              this.#initialCallback(this);
            } else if (this.initial) {
              writeToArrayBuffer(this.#getMappedRange(), this.dataType, this.initial);
            }
            this.#unmapBuffer();
          }
        }
        return soul.raw;
      }
    };
  }
  get dataType() {
    return this[$soul].dataType;
  }
  get flags() {
    return this[$soul].flags;
  }
  set flags(value) {
    this[$soul].flags = value;
  }
  get buffer() {
    return this[$internal].materialize();
  }
  get destroyed() {
    return this.#destroyed;
  }
  get arrayBuffer() {
    const gpuBuffer = this.buffer;
    if (gpuBuffer.mapState === "mapped") {
      return this.#getMappedRange();
    }
    return this.#hostBuffer;
  }
  #getMappedRange() {
    const raw = this[$soul].raw;
    if (!raw || raw.mapState !== "mapped") {
      throw new Error("Buffer is not mapped.");
    }
    this.#mappedRange ??= raw.getMappedRange();
    return this.#mappedRange;
  }
  #unmapBuffer() {
    const raw = this[$soul].raw;
    if (!raw || raw.mapState !== "mapped") {
      return;
    }
    this.#mappedRange = void 0;
    raw.unmap();
  }
  $name(label) {
    setName(this, label);
    const raw = this[$soul].raw;
    if (raw) {
      raw.label = label;
    }
    return this;
  }
  $usage(...usages) {
    for (const usage of usages) {
      if (this.#disallowedUsages?.includes(usage)) {
        throw new Error(`Buffer of type ${this.dataType.type} cannot be used as ${usage}`);
      }
      if (usage === "uniform") {
        warnIfNotUniformAligned(this.dataType);
      }
      this.flags |= usage === "uniform" ? GPUBufferUsage.UNIFORM : 0;
      this.flags |= usage === "storage" ? GPUBufferUsage.STORAGE : 0;
      this.flags |= usage === "vertex" ? GPUBufferUsage.VERTEX : 0;
      this.flags |= usage === "index" ? GPUBufferUsage.INDEX : 0;
      this.flags |= usage === "indirect" ? GPUBufferUsage.INDIRECT : 0;
      this.usableAsUniform = this.usableAsUniform || usage === "uniform";
      this.usableAsStorage = this.usableAsStorage || usage === "storage";
      this.usableAsVertex = this.usableAsVertex || usage === "vertex";
      this.usableAsIndex = this.usableAsIndex || usage === "index";
      this.usableAsIndirect = this.usableAsIndirect || usage === "indirect";
      if (!this[$soul].usages.includes(usage)) {
        this[$soul].usages.push(usage);
      }
    }
    return this;
  }
  $addFlags(flags) {
    if (!this.#ownBuffer) {
      throw new Error("Cannot add flags to a buffer that is not managed by TypeGPU.");
    }
    if (flags & GPUBufferUsage.MAP_READ) {
      this.flags = GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ;
      return this;
    }
    if (flags & GPUBufferUsage.MAP_WRITE) {
      this.flags = GPUBufferUsage.COPY_SRC | GPUBufferUsage.MAP_WRITE;
      return this;
    }
    this.flags |= flags;
    return this;
  }
  compileWriter() {
    getCompiledWriter(this.dataType);
  }
  write(data, options) {
    const gpuBuffer = this.buffer;
    if (gpuBuffer.mapState === "mapped") {
      const mapped = this.#getMappedRange();
      if (data instanceof ArrayBuffer && data === mapped) {
        return;
      }
      writeToArrayBuffer(mapped, this.dataType, data, options);
      return;
    }
    const { startOffset, endOffset } = calculateOffsets(options, this.dataType, data);
    const size2 = this.#alignedWriteSize(startOffset, endOffset);
    if (!(data instanceof ArrayBuffer && data === this.#hostBuffer)) {
      writeToArrayBuffer(this.#hostBuffer, this.dataType, data, options);
    }
    this[$soul].device.queue.writeBuffer(
      gpuBuffer,
      startOffset,
      this.#hostBuffer,
      startOffset,
      size2
    );
  }
  /**
   * Returns the number of bytes to upload when writing to `[startOffset, endOffset)`.
   * Writes that reach the end of the schema also cover the trailing padding (see {@link physicalSizeOf}).
   * Other writes have to be 4-byte aligned already, since filling in the neighboring bytes
   * from the host could overwrite data that was changed on the GPU.
   */
  #alignedWriteSize(startOffset, endOffset) {
    const paddedEndOffset = endOffset === sizeOf(this.dataType) ? physicalSizeOf(this.dataType) : endOffset;
    const size2 = paddedEndOffset - startOffset;
    if (startOffset % 4 !== 0 || size2 % 4 !== 0) {
      throw new Error(
        `Cannot write to bytes ${startOffset}-${endOffset} of buffer '${getName(this) ?? "<unnamed>"}'. WebGPU requires writes to start and end at a multiple of 4 bytes. Align the range to 4 bytes, write the whole buffer, or use 4-byte elements (e.g. d.u32 instead of d.u16).`
      );
    }
    return size2;
  }
  /** @deprecated Use {@link patch} instead. */
  writePartial(data) {
    this.patch(convertPartialToPatch(this.dataType, data));
  }
  patch(data) {
    const gpuBuffer = this.buffer;
    if (gpuBuffer.mapState === "mapped") {
      patchArrayBuffer(this.#getMappedRange(), this.dataType, data);
    } else {
      const instructions = getPatchInstructions(
        this.dataType,
        data,
        this.#hostBuffer,
        (start, end) => this.#alignedWriteSize(start, end)
      );
      for (const { data: data2, gpuOffset, uploadSize } of instructions) {
        if (uploadSize === data2.byteLength) {
          this[$soul].device.queue.writeBuffer(gpuBuffer, gpuOffset, data2);
        } else {
          const padded = new Uint8Array(uploadSize);
          padded.set(data2);
          this[$soul].device.queue.writeBuffer(gpuBuffer, gpuOffset, padded);
        }
      }
    }
  }
  clear(encoder) {
    const gpuBuffer = this.buffer;
    if (encoder) {
      encoder[$internal].rawEncoder.clearBuffer(gpuBuffer);
      return;
    }
    if (gpuBuffer.mapState === "mapped") {
      new Uint8Array(this.#getMappedRange()).fill(0);
      return;
    }
    const rawEncoder = this[$soul].device.createCommandEncoder();
    rawEncoder.clearBuffer(gpuBuffer);
    this[$soul].device.queue.submit([rawEncoder.finish()]);
  }
  copyFrom(srcBuffer, encoder) {
    if (this.buffer.mapState === "mapped") {
      throw new Error("Cannot copy to a mapped buffer.");
    }
    const size2 = physicalSizeOf(this.dataType);
    if (encoder) {
      encoder[$internal].rawEncoder.copyBufferToBuffer(srcBuffer.buffer, 0, this.buffer, 0, size2);
      return;
    }
    const rawEncoder = this[$soul].device.createCommandEncoder();
    rawEncoder.copyBufferToBuffer(srcBuffer.buffer, 0, this.buffer, 0, size2);
    this[$soul].device.queue.submit([rawEncoder.finish()]);
  }
  async read() {
    const gpuBuffer = this.buffer;
    if (gpuBuffer.mapState === "mapped") {
      return readFromArrayBuffer(this.#getMappedRange(), this.dataType);
    }
    if (gpuBuffer.usage & GPUBufferUsage.MAP_READ) {
      await gpuBuffer.mapAsync(GPUMapMode.READ);
      const res2 = readFromArrayBuffer(this.#getMappedRange(), this.dataType);
      this.#unmapBuffer();
      return res2;
    }
    const size2 = physicalSizeOf(this.dataType);
    const stagingBuffer = this[$soul].device.createBuffer({
      size: size2,
      usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ
    });
    const commandEncoder = this[$soul].device.createCommandEncoder();
    commandEncoder.copyBufferToBuffer(gpuBuffer, 0, stagingBuffer, 0, size2);
    this[$soul].device.queue.submit([commandEncoder.finish()]);
    await stagingBuffer.mapAsync(GPUMapMode.READ, 0, size2);
    const res = readFromArrayBuffer(stagingBuffer.getMappedRange(), this.dataType);
    stagingBuffer.unmap();
    stagingBuffer.destroy();
    return res;
  }
  as(usage) {
    return usageToUsageConstructor[usage](this);
  }
  destroy() {
    if (this.#destroyed) {
      return;
    }
    this.#destroyed = true;
    this.#mappedRange = void 0;
    if (this.#ownBuffer) {
      this[$soul].raw?.destroy();
    }
  }
  toString() {
    return `buffer:${getName(this) ?? "<unnamed>"}`;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/immediate/immediateVar.ts
function immediateVar(dataType, defaultValue) {
  assertValidImmediateSchema(dataType);
  return new TgpuImmediateVarImpl(dataType, defaultValue);
}
function isImmediateVar(value) {
  return value?.resourceType === "immediate-var" && isMarkedInternal(value);
}
function assertValidImmediateSchema(schema, rootSchema = schema) {
  if (isWgslStruct(schema)) {
    for (const propType of Object.values(schema.propTypes)) {
      assertValidImmediateSchema(undecorate(propType), rootSchema);
    }
    return;
  }
  if (isBool(schema) || isVecBool(schema)) {
    throw new Error(
      `Invalid schema '${rootSchema.type}' for immediateVar: immediates cannot contain booleans (found '${schema.type}'), use u32 or i32 instead`
    );
  }
  if (isDecorated(schema)) {
    throw new Error(`Invalid schema for immediateVar: immediates cannot be decorated types`);
  }
  if (!isNumericSchema(schema) && !isVec(schema) && !isMat(schema)) {
    throw new Error(
      `Invalid schema '${rootSchema.type}' for immediateVar: immediates can only hold scalars, vectors, matrices and structs of those (found '${schema.type}')`
    );
  }
}
function validateImmediateUsage(immediate, root) {
  if (!root.enabledWgslLanguageFeatures.has("immediate_address_space")) {
    throw new Error(
      `Immediate variable '${getName(immediate) ?? "<unnamed>"}' cannot be used, because the 'immediate_address_space' WGSL language extension is not supported in this environment. Check support with root.enabledWgslLanguageFeatures and fall back to a uniform buffer (e.g. via tgpu.accessor) when unavailable.`
    );
  }
  return sizeOf(immediate.dataType);
}
var defaultSnapshots = /* @__PURE__ */ new WeakMap();
function createImmediateSnapshot(immediate, value) {
  const bytes = new Uint8Array(sizeOf(immediate.dataType));
  writeToArrayBuffer(bytes.buffer, immediate.dataType, value);
  return bytes;
}
var ImmediatePassState = class {
  #snapshots = /* @__PURE__ */ new Map();
  #lastWritten;
  set(immediate, value) {
    this.#snapshots.set(immediate, createImmediateSnapshot(immediate, value));
  }
  invalidate() {
    this.#lastWritten = void 0;
  }
  /** Pass overrides take precedence over pipeline values and the variable's default. */
  write(pass, immediate, pipelineSnapshots, deduplicate) {
    const snapshot = this.#snapshots.get(immediate) ?? pipelineSnapshots?.get(immediate) ?? defaultSnapshots.get(immediate);
    if (snapshot === void 0) {
      throw new MissingImmediatesError(getName(immediate));
    }
    if (deduplicate && this.#lastWritten === snapshot) {
      return;
    }
    pass.setImmediates(0, snapshot.buffer);
    this.#lastWritten = snapshot;
  }
};
var TgpuImmediateVarImpl = class _TgpuImmediateVarImpl {
  [$soul];
  static {
    const prototype = _TgpuImmediateVarImpl.prototype;
    prototype.resourceType = "immediate-var";
    makeDereferenceable(
      makeResolvable(prototype, {
        asString() {
          return `immediateVar:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          ctx.registerImmediate(this);
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          return ctx.gen.declareGlobalVar({
            scope: "immediate",
            id,
            dataType: this[$soul].dataType,
            init: void 0
          });
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this[$soul].dataType,
              "immediate",
              /* possibleSideEffects */
              false
            );
          }
        },
        normalMode: {
          get() {
            throw new IllegalVarAccessError(
              isInsideTgpuFn() ? `Cannot access immediate variable '${getName(this) ?? "<unnamed>"}'. TypeGPU functions that depend on GPU resources need to be part of a compute dispatch or draw call` : "Immediate variables are inaccessible during normal JS execution"
            );
          }
        }
      }
    );
  }
  constructor(dataType, defaultValue) {
    this[$soul] = {
      type: "immediate-var",
      dataType,
      defaultValue,
      label: void 0
    };
    if (defaultValue !== void 0) {
      defaultSnapshots.set(this, createImmediateSnapshot(this, defaultValue));
    }
  }
  get dataType() {
    return this[$soul].dataType;
  }
  get defaultValue() {
    return this[$soul].defaultValue;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/shared/generators.ts
function* naturalsExcept(excluded) {
  let next = 0;
  while (true) {
    if (!excluded.has(next)) {
      yield next;
    }
    next++;
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/sampler/sampler.ts
function INTERNAL_createSampler(props, root) {
  return new TgpuFixedSamplerImpl(sampler(), props, root);
}
function INTERNAL_createComparisonSampler(props, root) {
  return new TgpuFixedSamplerImpl(
    comparisonSampler(),
    props,
    root
  );
}
function isSampler(resource) {
  const maybe = resource;
  return maybe?.resourceType === "sampler" && !!maybe[$internal];
}
function isComparisonSampler(resource) {
  const maybe = resource;
  return maybe?.resourceType === "sampler-comparison" && !!maybe[$internal];
}
var TgpuLaidOutSamplerImpl = class _TgpuLaidOutSamplerImpl {
  [$internal] = { materialize: void 0 };
  resourceType;
  schema;
  #membership;
  static {
    makeDereferenceable(
      makeResolvable(_TgpuLaidOutSamplerImpl.prototype, {
        asString() {
          return `${this.resourceType}:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          const group = ctx.allocateLayoutEntry(this.#membership.layout);
          ctx.addDeclaration(
            `@group(${group}) @binding(${this.#membership.idx}) var ${id}: ${ctx.resolve(this.schema).value};`,
            id
          );
          return snip(
            id,
            this.schema,
            /* origin */
            "handle"
          );
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this.schema,
              /* origin */
              "handle",
              false
            );
          }
        },
        normalMode: {
          get() {
            throw new Error(
              "Direct access to sampler values is possible only as part of a compute dispatch or draw call."
            );
          }
        }
      }
    );
  }
  constructor(schema, membership) {
    this.schema = schema;
    this.#membership = membership;
    this.resourceType = schema.type === "sampler_comparison" ? "sampler-comparison" : "sampler";
    setName(this, membership.key);
  }
};
var TgpuFixedSamplerImpl = class _TgpuFixedSamplerImpl {
  [$internal];
  [$soul];
  resourceType;
  schema;
  #filtering;
  static {
    makeDereferenceable(
      makeResolvable(_TgpuFixedSamplerImpl.prototype, {
        asString() {
          return `${this.resourceType}:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          const { group, binding } = ctx.allocateFixedEntry(
            this.schema.type === "sampler_comparison" ? { sampler: "comparison" } : { sampler: this.#filtering ? "filtering" : "non-filtering" },
            this
          );
          ctx.addDeclaration(
            `@group(${group}) @binding(${binding}) var ${id}: ${ctx.resolve(this.schema).value};`,
            id
          );
          return snip(
            id,
            this.schema,
            /* origin */
            "handle"
          );
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this.schema,
              /* origin */
              "handle",
              false
            );
          }
        },
        normalMode: {
          get() {
            throw new Error(
              "Direct access to sampler values is possible only as part of a compute dispatch or draw call."
            );
          }
        }
      }
    );
  }
  constructor(schema, props, root) {
    this.schema = schema;
    this.resourceType = schema.type === "sampler_comparison" ? "sampler-comparison" : "sampler";
    this[$soul] = {
      type: this.resourceType,
      device: root.device,
      props,
      raw: void 0,
      label: void 0
    };
    this[$internal] = {
      root,
      materialize: () => {
        const soul = this[$soul];
        if (!soul.raw) {
          soul.raw = soul.device.createSampler({
            ...soul.props,
            label: getName(this) ?? "<unnamed>"
          });
        }
        return soul.raw;
      }
    };
    this.#filtering = props.minFilter === "linear" || props.magFilter === "linear" || props.mipmapFilter === "linear";
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/texture/externalTexture.ts
var TgpuExternalTextureImpl = class {
  resourceType = "external-texture";
  [$internal] = true;
  schema;
  #membership;
  constructor(schema, membership) {
    this.schema = schema;
    this.#membership = membership;
    setName(this, membership.key);
  }
  [$resolve](ctx) {
    const id = ctx.makeUniqueIdentifier(getName(this), "global");
    const group = ctx.allocateLayoutEntry(this.#membership.layout);
    ctx.addDeclaration(
      `@group(${group}) @binding(${this.#membership.idx}) var ${id}: ${ctx.resolve(this.schema).value};`,
      id
    );
    return snip(id, textureExternal(), "handle");
  }
  get [$gpuValueOf]() {
    const schema = this.schema;
    return new Proxy(
      {
        [$internal]: true,
        get [$ownSnippet]() {
          return snip(this, schema, "handle", false);
        },
        [$comptimeValueOf]: runtimeOnly,
        [$resolve]: (ctx) => ctx.resolve(this),
        toString: () => `textureExternal:${getName(this) ?? "<unnamed>"}.$`
      },
      valueProxyHandler
    );
  }
  get $() {
    if (inCodegenMode()) {
      return this[$gpuValueOf];
    }
    throw new Error(
      "Direct access to texture views values is possible only as part of a compute dispatch or draw call. Try .read() or .write() instead"
    );
  }
  toString() {
    return `textureExternal:${getName(this) ?? "<unnamed>"}`;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/texture/textureFormats.ts
var DEPTH_ASPECT_NON_COPYABLE = {
  channelType: f32,
  vectorType: vec4f,
  sampleTypes: ["depth", "unfilterable-float"],
  texelBlockSize: "non-copyable"
};
var DEPTH_ASPECT_16 = {
  channelType: f32,
  vectorType: vec4f,
  sampleTypes: ["depth", "unfilterable-float"],
  texelBlockSize: 2
};
var DEPTH_ASPECT_32 = {
  channelType: f32,
  vectorType: vec4f,
  sampleTypes: ["depth", "unfilterable-float"],
  texelBlockSize: 4
};
var STENCIL_ASPECT = {
  channelType: u32,
  vectorType: vec4u,
  sampleTypes: ["uint"],
  texelBlockSize: 1
};
var formatInfoCache = /* @__PURE__ */ new Map();
function getTextureFormatInfo(format) {
  let info = formatInfoCache.get(format);
  if (info === void 0) {
    info = createFormatInfo(format);
    formatInfoCache.set(format, info);
  }
  return info;
}
function createFormatInfo(format) {
  const channelType = parseChannelType(format);
  const depthAspect = getDepthAspect(format);
  const hasStencil = format.includes("stencil");
  return {
    channelType,
    vectorType: channelType === u32 ? vec4u : channelType === i32 ? vec4i : vec4f,
    texelBlockSize: parseTexelBlockSize(format),
    blockDimensions: parseBlockDimensions(format),
    sampleTypes: parseSampleTypes(format),
    canRenderAttachment: canRenderAttachment(format),
    ...depthAspect && { depthAspect },
    ...hasStencil && { stencilAspect: STENCIL_ASPECT }
  };
}
function getDepthAspect(format) {
  if (format === "depth16unorm") return DEPTH_ASPECT_16;
  if (format === "depth32float" || format === "depth32float-stencil8") {
    return DEPTH_ASPECT_32;
  }
  if (format === "depth24plus" || format === "depth24plus-stencil8") {
    return DEPTH_ASPECT_NON_COPYABLE;
  }
  return void 0;
}
function canRenderAttachment(format) {
  if (format.startsWith("bc") || format.startsWith("etc2") || format.startsWith("eac") || format.startsWith("astc")) {
    return false;
  }
  if (format === "rgb9e5ufloat") return false;
  return true;
}
function parseChannelType(format) {
  if (format === "stencil8") return u32;
  if (format.includes("uint")) return u32;
  if (format.includes("sint")) return i32;
  return f32;
}
function parseTexelBlockSize(format) {
  const [, channels, bits] = format.match(/^(rgba|bgra|rg|r)(8|16|32)/) ?? [];
  if (channels && bits) {
    return channels.length * Number(bits) / 8;
  }
  if (format === "stencil8") return 1;
  if (format === "depth16unorm") return 2;
  if (format === "depth32float") return 4;
  if (format === "depth32float-stencil8") return 5;
  if (format === "depth24plus" || format === "depth24plus-stencil8") {
    return "non-copyable";
  }
  if (/^(bc[14]-|etc2-rgb8|eac-r11)/.test(format)) return 8;
  if (/^(bc|astc-|etc2-rgba|eac-rg)/.test(format)) return 16;
  return 4;
}
function parseBlockDimensions(format) {
  const astc = /^astc-(\d+)x(\d+)-/.exec(format);
  if (astc) {
    return [Number(astc[1]), Number(astc[2])];
  }
  if (format.startsWith("bc") || format.startsWith("etc2-") || format.startsWith("eac-")) {
    return [4, 4];
  }
  return [1, 1];
}
function parseSampleTypes(format) {
  if (format === "stencil8") return ["uint"];
  if (format.includes("uint")) return ["uint"];
  if (format.includes("sint")) return ["sint"];
  if (format.includes("depth")) return ["depth", "unfilterable-float"];
  if (/^(r|rg|rgba)16(u|s)norm$/.test(format)) return ["unfilterable-float"];
  return ["float", "unfilterable-float"];
}
var FLOAT32_FORMATS = /* @__PURE__ */ new Set(["r32float", "rg32float", "rgba32float"]);
function getEffectiveSampleTypes(device, format) {
  if (FLOAT32_FORMATS.has(format) && !device.features.has("float32-filterable")) {
    return ["unfilterable-float"];
  }
  return getTextureFormatInfo(format).sampleTypes;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/texture/textureWrite.ts
function origin3d([x = 0, y = 0, z = 0] = []) {
  return { x, y, z };
}
function mipLevelSize({ size: size2, dimension }, mipLevel) {
  const scale = (value = 1) => Math.max(1, value >> mipLevel);
  return [scale(size2[0]), scale(size2[1]), dimension === "3d" ? scale(size2[2]) : size2[2] ?? 1];
}
function getTextureCopyLayout([width, height, depth], {
  blockDimensions: [blockWidth, blockHeight],
  texelBlockSize
}) {
  const blocksAcross = Math.ceil(width / blockWidth);
  const blockRows = Math.ceil(height / blockHeight);
  const extent = [
    blocksAcross * blockWidth,
    blockRows * blockHeight,
    depth
  ];
  if (texelBlockSize === "non-copyable") {
    return { extent, dataLayout: void 0 };
  }
  const bytesPerRow = blocksAcross * texelBlockSize;
  return {
    extent,
    dataLayout: {
      bytesPerRow,
      rowsPerImage: blockRows,
      byteSize: bytesPerRow * blockRows * depth
    }
  };
}
function writeRegionSize(texture, options) {
  const [mipWidth, mipHeight] = mipLevelSize(texture, options.mipLevel ?? 0);
  const [x = 0, y = 0] = options.origin ?? [];
  const [width = mipWidth - x, height = mipHeight - y] = options.size ?? [];
  return [width, height];
}
function imageSize(source) {
  const { videoWidth, videoHeight } = source;
  if (videoWidth && videoHeight) {
    return [videoWidth, videoHeight];
  }
  const { naturalWidth, naturalHeight } = source;
  if (naturalWidth && naturalHeight) {
    return [naturalWidth, naturalHeight];
  }
  const { codedWidth, codedHeight } = source;
  if (codedWidth && codedHeight) {
    return [codedWidth, codedHeight];
  }
  const { width, height } = source;
  if (width && height) {
    return [width, height];
  }
  throw new Error("Cannot determine dimensions of the provided image source.");
}
function sameSize(a, b) {
  return a[0] === b[0] && a[1] === b[1];
}
function resolveImageWrite(texture, source, options, layer = options.origin?.[2] ?? 0) {
  const [x = 0, y = 0] = options.origin ?? [];
  const [sourceX = 0, sourceY = 0] = options.sourceOrigin ?? [];
  const [imageWidth, imageHeight] = imageSize(source);
  const [sourceWidth = imageWidth - sourceX, sourceHeight = imageHeight - sourceY] = options.sourceSize ?? [];
  let sourceSize = [sourceWidth, sourceHeight];
  let size2 = writeRegionSize(texture, options);
  if (options.fit === "clip") {
    sourceSize = size2 = [Math.min(sourceSize[0], size2[0]), Math.min(sourceSize[1], size2[1])];
  } else if (options.fit !== "stretch" && !sameSize(sourceSize, size2)) {
    throw new Error(
      `Texture write source size ${sourceSize.join("x")} does not match target size ${size2.join("x")}. Pass fit: 'stretch' to scale the source or fit: 'clip' to copy the overlapping region.`
    );
  }
  return {
    source,
    sourceOrigin: { x: sourceX, y: sourceY },
    sourceSize,
    origin: { x, y, z: layer },
    size: size2,
    mipLevel: options.mipLevel ?? 0,
    options
  };
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/texture/textureUtils.ts
var FULLSCREEN_VERTEX_SHADER = `
struct VertexOutput {
  @builtin(position) pos: vec4f,
  @location(0) uv: vec2f,
}

@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> VertexOutput {
  const pos = array(vec2f(-1, -1), vec2f(3, -1), vec2f(-1, 3));
  const uv = array(vec2f(0, 1), vec2f(2, 1), vec2f(0, -1));
  return VertexOutput(vec4f(pos[i], 0, 1), uv[i]);
}`;
var sampleFragmentShader = (channel) => `
@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  return textureSample(src, samp, uv)${channel ? `.${channel.repeat(4)}` : ""};
}`;
var GATHER_FRAGMENT_SHADER = `
@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let r = textureGather(0, src, samp, uv);
  let g = textureGather(1, src, samp, uv);
  let b = textureGather(2, src, samp, uv);
  let a = textureGather(3, src, samp, uv);
  return vec4f(dot(r, vec4f(0.25)), dot(g, vec4f(0.25)), dot(b, vec4f(0.25)), dot(a, vec4f(0.25)));
}`;
var CHANNEL_WRITE_MASKS = { r: 1, g: 2, b: 4, a: 8 };
var deviceCaches = /* @__PURE__ */ new WeakMap();
function cached(device, key, create) {
  let cache = deviceCaches.get(device);
  if (!cache) {
    cache = /* @__PURE__ */ new Map();
    deviceCaches.set(device, cache);
  }
  if (!cache.has(key)) {
    cache.set(key, create());
  }
  return cache.get(key);
}
function clearTextureUtilsCache(device) {
  deviceCaches.delete(device);
}
function blit(device, encoder, { format, filterable, filter = "linear", channel }, source, attachment, viewport) {
  const sampleType = filterable ? "float" : "unfilterable-float";
  const bindGroupLayout2 = cached(
    device,
    `layout:${sampleType}`,
    () => device.createBindGroupLayout({
      entries: [
        { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType } },
        {
          binding: 1,
          visibility: GPUShaderStage.FRAGMENT,
          sampler: { type: filterable ? "filtering" : "non-filtering" }
        }
      ]
    })
  );
  const channelKey = channel ? `${channel.from}${channel.to}` : "";
  const pipeline = cached(
    device,
    `pipeline:${format}:${sampleType}:${channelKey}`,
    () => device.createRenderPipeline({
      layout: cached(
        device,
        `pipelineLayout:${sampleType}`,
        () => device.createPipelineLayout({ bindGroupLayouts: [bindGroupLayout2] })
      ),
      vertex: {
        module: cached(
          device,
          "vertex",
          () => device.createShaderModule({ code: FULLSCREEN_VERTEX_SHADER })
        )
      },
      fragment: {
        module: cached(
          device,
          `fragment:${sampleType}:${channel?.from ?? ""}`,
          () => device.createShaderModule({
            code: filterable ? sampleFragmentShader(channel?.from) : GATHER_FRAGMENT_SHADER
          })
        ),
        targets: [channel ? { format, writeMask: CHANNEL_WRITE_MASKS[channel.to] } : { format }]
      }
    })
  );
  const sampler2 = cached(
    device,
    `sampler:${filterable && filter}`,
    () => device.createSampler(filterable ? { magFilter: filter, minFilter: filter } : {})
  );
  const bindGroup = device.createBindGroup({
    layout: bindGroupLayout2,
    entries: [
      { binding: 0, resource: source },
      { binding: 1, resource: sampler2 }
    ]
  });
  const pass = encoder.beginRenderPass({ colorAttachments: [attachment] });
  if (viewport) {
    pass.setViewport(...viewport, 0, 1);
    pass.setScissorRect(...viewport);
  }
  pass.setPipeline(pipeline);
  pass.setBindGroup(0, bindGroup);
  pass.draw(3);
  pass.end();
}
function layerView(texture, mipLevel, layer) {
  const is3d = texture.dimension === "3d";
  return texture.createView({
    dimension: is3d ? "3d" : "2d",
    baseMipLevel: mipLevel,
    mipLevelCount: 1,
    baseArrayLayer: is3d ? 0 : layer,
    arrayLayerCount: 1
  });
}
function layerAttachment(texture, mipLevel, layer, loadOp) {
  return {
    view: layerView(texture, mipLevel, layer),
    ...texture.dimension === "3d" && { depthSlice: layer },
    loadOp,
    storeOp: "store"
  };
}
function generateTextureMipmaps(device, texture, baseMipLevel = 0, mipLevels) {
  if (texture.dimension !== "2d") {
    throw new Error("Mipmap generation only supports 2D textures.");
  }
  const { format } = texture;
  const sampleTypes = getEffectiveSampleTypes(device, format);
  const filterable = sampleTypes.includes("float");
  if (!filterable && !sampleTypes.includes("unfilterable-float")) {
    throw new Error(
      `Cannot generate mipmaps for format '${format}': only float formats are supported.`
    );
  }
  if (!getTextureFormatInfo(format).canRenderAttachment) {
    throw new Error(
      `Cannot generate mipmaps for format '${format}': format does not support render attachments.`
    );
  }
  const levels = mipLevels ?? texture.mipLevelCount - baseMipLevel;
  const encoder = device.createCommandEncoder();
  for (let layer = 0; layer < texture.depthOrArrayLayers; layer++) {
    for (let mip = baseMipLevel; mip < baseMipLevel + levels - 1; mip++) {
      blit(
        device,
        encoder,
        { format, filterable },
        layerView(texture, mip, layer),
        layerAttachment(texture, mip + 1, layer, "clear")
      );
    }
  }
  device.queue.submit([encoder.finish()]);
}
function clearTextureWithColor(device, texture, color, mipLevels) {
  const encoder = device.createCommandEncoder();
  for (const mipLevel of mipLevels) {
    const layers = texture.dimension === "3d" ? Math.max(1, texture.depthOrArrayLayers >> mipLevel) : texture.depthOrArrayLayers;
    for (let layer = 0; layer < layers; layer++) {
      encoder.beginRenderPass({
        colorAttachments: [
          { ...layerAttachment(texture, mipLevel, layer, "clear"), clearValue: [...color] }
        ]
      }).end();
    }
  }
  device.queue.submit([encoder.finish()]);
}
function copyImage(device, write, destination, size2) {
  const { flipY = false, premultipliedAlpha = false, colorSpace = "srgb" } = write.options;
  device.queue.copyExternalImageToTexture(
    { source: write.source, origin: write.sourceOrigin, flipY },
    { ...destination, premultipliedAlpha, colorSpace },
    size2
  );
}
function stageImage(device, write, format) {
  const texture = device.createTexture({
    size: write.sourceSize,
    format,
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT
  });
  copyImage(device, write, { texture }, write.sourceSize);
  return texture;
}
function stagingFormat(format) {
  if (format.endsWith("-srgb")) {
    return format;
  }
  return format.endsWith("8unorm") ? "rgba8unorm" : "rgba16float";
}
function writeImages(device, texture, writes) {
  const isCopy = (write) => !write.channel && sameSize(write.sourceSize, write.size);
  const bySource = /* @__PURE__ */ new Map();
  for (const write of writes) {
    if (isCopy(write) && texture.dimension === "2d") {
      copyImage(
        device,
        write,
        { texture, mipLevel: write.mipLevel, origin: write.origin },
        write.size
      );
    } else {
      bySource.set(write.source, [...bySource.get(write.source) ?? [], write]);
    }
  }
  for (const group of bySource.values()) {
    const encoder = device.createCommandEncoder();
    let staged;
    for (const write of group) {
      if (isCopy(write)) {
        staged ??= stageImage(device, write, texture.format);
        encoder.copyTextureToTexture(
          { texture: staged },
          { texture, mipLevel: write.mipLevel, origin: write.origin },
          [...write.size, 1]
        );
      } else {
        staged ??= stageImage(device, write, stagingFormat(texture.format));
        blit(
          device,
          encoder,
          {
            format: texture.format,
            filterable: true,
            filter: write.options.filter,
            channel: write.channel
          },
          staged.createView(),
          layerAttachment(texture, write.mipLevel, write.origin.z, "load"),
          [write.origin.x, write.origin.y, ...write.size]
        );
      }
    }
    device.queue.submit([encoder.finish()]);
    staged?.destroy();
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/texture/texture.ts
function getDescriptorForProps(props) {
  return {
    dimension: props.dimension ?? "2d",
    sampleType: getTextureFormatInfo(props.format).channelType,
    multisampled: !((props.sampleCount ?? 1) === 1)
  };
}
function INTERNAL_createTexture(props, root, rawTexture) {
  return new TgpuTextureImpl(props, root, rawTexture);
}
function isTexture(value) {
  return value?.resourceType === "texture" && !!value[$internal];
}
function isTextureView(value) {
  return value?.resourceType === "texture-view" && !!value[$internal];
}
var TgpuTextureImpl = class {
  [$internal];
  [$soul];
  resourceType = "texture";
  usableAsSampled = false;
  usableAsStorage = false;
  usableAsRender = false;
  #formatInfo;
  #destroyed = false;
  #ownTexture;
  constructor(props, root, rawTexture) {
    this.#ownTexture = rawTexture === void 0;
    this[$soul] = {
      type: "texture",
      device: root.device,
      props,
      flags: GPUTextureUsage.COPY_DST | GPUTextureUsage.COPY_SRC,
      flagsOverridden: false,
      usages: [],
      raw: rawTexture,
      label: void 0
    };
    this.#formatInfo = getTextureFormatInfo(props.format);
    this[$internal] = {
      root,
      materialize: () => {
        if (this.#destroyed) {
          throw new Error("This texture has been destroyed");
        }
        const soul = this[$soul];
        if (!soul.raw) {
          const props2 = soul.props;
          soul.raw = soul.device.createTexture({
            label: getName(this) ?? "<unnamed>",
            format: props2.format,
            // The WebGPU types accept only mutable arrays, which is too loosely typed
            size: props2.size,
            usage: soul.flags,
            dimension: props2.dimension ?? "2d",
            viewFormats: props2.viewFormats ?? [],
            mipLevelCount: props2.mipLevelCount ?? 1,
            sampleCount: props2.sampleCount ?? 1
          });
        }
        return soul.raw;
      }
    };
  }
  get props() {
    return this[$soul].props;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
  $usage(...usages) {
    const soul = this[$soul];
    if (soul.flagsOverridden) {
      throw new Error("Cannot call $usage() after $overrideFlags().");
    }
    const hasStorage = usages.includes("storage");
    const hasSampled = usages.includes("sampled");
    const hasRender = usages.includes("render");
    const hasTransient = usages.includes("transient");
    const bindingFlags = (hasSampled ? GPUTextureUsage.TEXTURE_BINDING : 0) | (hasStorage ? GPUTextureUsage.STORAGE_BINDING : 0);
    const transientFlags = GPUTextureUsage.TRANSIENT_ATTACHMENT | GPUTextureUsage.RENDER_ATTACHMENT;
    const nextFlags = soul.flags | bindingFlags | (hasRender ? GPUTextureUsage.RENDER_ATTACHMENT : 0);
    const hasTransientUsage = hasTransient || !!(soul.flags & GPUTextureUsage.TRANSIENT_ATTACHMENT);
    const hasSampledOrStorageUsage = !!(nextFlags & (GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.STORAGE_BINDING));
    if (hasTransientUsage && hasSampledOrStorageUsage) {
      throw new Error("Transient texture usage cannot be combined with 'sampled' or 'storage'.");
    }
    soul.flags = hasTransient ? transientFlags : nextFlags;
    this.usableAsStorage ||= hasStorage;
    this.usableAsSampled ||= hasSampled;
    this.usableAsRender ||= hasRender || hasTransient;
    for (const usage of usages) {
      if (!soul.usages.includes(usage)) {
        soul.usages.push(usage);
      }
    }
    return this;
  }
  $overrideFlags(flags) {
    const soul = this[$soul];
    soul.flags = flags;
    soul.flagsOverridden = true;
    this.usableAsSampled = true;
    this.usableAsStorage = true;
    this.usableAsRender = true;
    return this;
  }
  createView(schema, viewDescriptor) {
    const descriptor = viewDescriptor;
    const soul = { type: "texture-view", texture: this, descriptor };
    if (schema === "render") {
      return new TgpuTextureRenderViewImpl({ ...soul, schema });
    }
    return new TgpuFixedTextureViewImpl({
      ...soul,
      schema: schema ?? textureDescriptorToSchema(getDescriptorForProps(this.props))
    });
  }
  #clearMipLevel(mip = 0) {
    const { extent, dataLayout } = getTextureCopyLayout(
      mipLevelSize(this.props, mip),
      this.#formatInfo
    );
    if (!dataLayout) {
      throw new Error(
        `Cannot clear texture with format '${this.props.format}': this format has no defined byte layout.`
      );
    }
    const { bytesPerRow, rowsPerImage, byteSize } = dataLayout;
    this[$soul].device.queue.writeTexture(
      { texture: this[$internal].materialize(), mipLevel: mip },
      new Uint8Array(byteSize),
      { bytesPerRow, rowsPerImage },
      extent
    );
  }
  clear(colorOrMipLevel = "all", mipLevel = "all") {
    const mipLevels = (level) => level === "all" ? [...Array(this.props.mipLevelCount ?? 1).keys()] : [level];
    if (typeof colorOrMipLevel !== "object") {
      for (const mip of mipLevels(colorOrMipLevel)) {
        this.#clearMipLevel(mip);
      }
      return;
    }
    if (!this.usableAsRender) {
      throw new Error(
        "texture.clear(color) requires 'render' usage. Add it via the $usage('render') method."
      );
    }
    clearTextureWithColor(
      this[$soul].device,
      this[$internal].materialize(),
      colorOrMipLevel,
      mipLevels(mipLevel)
    );
  }
  generateMipmaps(baseMipLevel = 0, mipLevels) {
    if (!this.usableAsRender) {
      throw new Error(
        "generateMipmaps called without specifying 'render' usage. Add it via the $usage('render') method."
      );
    }
    const actualMipLevels = mipLevels ?? (this.props.mipLevelCount ?? 1) - baseMipLevel;
    if (actualMipLevels <= 1) {
      logger.warn(
        "suspicious",
        `generateMipmaps is a no-op: would generate ${actualMipLevels} mip levels (base: ${baseMipLevel}, total: ${this.props.mipLevelCount ?? 1})`
      );
      return;
    }
    if (baseMipLevel >= (this.props.mipLevelCount ?? 1)) {
      throw new Error(
        `Base mip level ${baseMipLevel} is out of range. Texture has ${this.props.mipLevelCount ?? 1} mip levels.`
      );
    }
    generateTextureMipmaps(
      this[$soul].device,
      this[$internal].materialize(),
      baseMipLevel,
      actualMipLevels
    );
  }
  write(source, options = {}) {
    if (source instanceof ArrayBuffer || ArrayBuffer.isView(source)) {
      this.#writeBufferData(source, typeof options === "number" ? { mipLevel: options } : options);
      return;
    }
    if (!this.usableAsRender) {
      throw new Error(
        "texture.write(...) with image sources requires 'render' usage. Add it via the $usage('render') method."
      );
    }
    const imageOptions = options;
    const sources = Array.isArray(source) ? source : [source];
    const baseLayer = imageOptions.origin?.[2] ?? 0;
    const layerCount = mipLevelSize(this.props, imageOptions.mipLevel ?? 0)[2];
    if (baseLayer + sources.length > layerCount) {
      logger.warn(
        "suspicious",
        `Too many image sources provided. Texture has ${layerCount} layers, got ${sources.length} sources starting at layer ${baseLayer}. Extra sources will be ignored.`
      );
    }
    writeImages(
      this[$soul].device,
      this[$internal].materialize(),
      sources.slice(0, layerCount - baseLayer).map((image, i) => resolveImageWrite(this.props, image, imageOptions, baseLayer + i))
    );
  }
  async writeAsync(source, options = {}) {
    const [resizeWidth, resizeHeight] = writeRegionSize(this.props, options);
    const bitmap = await createImageBitmap(
      source,
      options.fit === "stretch" ? {
        resizeWidth,
        resizeHeight,
        resizeQuality: options.filter === "nearest" ? "pixelated" : "high"
      } : void 0
    );
    try {
      this.write(bitmap, options);
    } finally {
      bitmap.close();
    }
  }
  #writeBufferData(source, options) {
    const mipLevel = options.mipLevel ?? 0;
    const [mipWidth, mipHeight, mipDepth] = mipLevelSize(this.props, mipLevel);
    const origin = origin3d(options.origin);
    const width = options.size?.[0] ?? mipWidth - origin.x;
    const height = options.size?.[1] ?? mipHeight - origin.y;
    const depth = options.size?.[2] ?? mipDepth - origin.z;
    const { extent, dataLayout } = getTextureCopyLayout([width, height, depth], this.#formatInfo);
    if (!dataLayout) {
      throw new Error(
        `Cannot write raw data to texture with format '${this.props.format}': this format has no defined byte layout.`
      );
    }
    const [blockWidth, blockHeight] = this.#formatInfo.blockDimensions;
    if (options.size?.[0] !== void 0 && width % blockWidth !== 0 || options.size?.[1] !== void 0 && height % blockHeight !== 0) {
      throw new Error(
        `Write size ${width}x${height} is not a multiple of the ${blockWidth}x${blockHeight} block size of format '${this.props.format}'.`
      );
    }
    const { bytesPerRow, rowsPerImage, byteSize: expectedSize } = dataLayout;
    if (source.byteLength !== expectedSize) {
      throw new Error(
        `Buffer size mismatch. Expected ${expectedSize} bytes for mip level ${mipLevel}, got ${source.byteLength} bytes.`
      );
    }
    this[$soul].device.queue.writeTexture(
      {
        texture: this[$internal].materialize(),
        mipLevel,
        origin
      },
      source,
      {
        bytesPerRow,
        rowsPerImage
      },
      [options.size?.[0] ?? extent[0], options.size?.[1] ?? extent[1], depth]
    );
  }
  copyFrom(source, options) {
    if (source.props.format !== this.props.format) {
      throw new Error(
        `Texture format mismatch. Source texture has format ${source.props.format}, target texture has format ${this.props.format}`
      );
    }
    if (!options && (source.props.size[0] !== this.props.size[0] || (source.props.size[1] ?? 1) !== (this.props.size[1] ?? 1) || (source.props.size[2] ?? 1) !== (this.props.size[2] ?? 1))) {
      throw new Error(
        `Texture size mismatch. Source texture has size ${source.props.size.join(
          "x"
        )}, target texture has size ${this.props.size.join("x")}. Pass copy options to copy a region.`
      );
    }
    const sourceMipLevel = options?.sourceMipLevel ?? 0;
    const sourceOrigin = origin3d(options?.sourceOrigin);
    const { extent } = getTextureCopyLayout(
      mipLevelSize(source.props, sourceMipLevel),
      this.#formatInfo
    );
    const commandEncoder = this[$soul].device.createCommandEncoder();
    commandEncoder.copyTextureToTexture(
      { texture: source[$internal].materialize(), mipLevel: sourceMipLevel, origin: sourceOrigin },
      {
        texture: this[$internal].materialize(),
        mipLevel: options?.mipLevel ?? 0,
        origin: origin3d(options?.origin)
      },
      [
        options?.size?.[0] ?? extent[0] - sourceOrigin.x,
        options?.size?.[1] ?? extent[1] - sourceOrigin.y,
        options?.size?.[2] ?? extent[2] - sourceOrigin.z
      ]
    );
    this[$soul].device.queue.submit([commandEncoder.finish()]);
  }
  toString() {
    return `${this.resourceType}:${getName(this) ?? "<unnamed>"}`;
  }
  get destroyed() {
    return this.#destroyed;
  }
  destroy() {
    if (this.#destroyed) {
      return;
    }
    this.#destroyed = true;
    if (this.#ownTexture) {
      this[$soul].raw?.destroy();
    }
  }
};
var TgpuFixedTextureViewImpl = class {
  [$internal];
  [$soul];
  resourceType = "texture-view";
  constructor(soul) {
    this[$soul] = { ...soul };
    const { texture, schema, descriptor } = soul;
    this[$internal] = {
      unwrap: () => {
        const soul2 = this[$soul];
        if (!soul2.raw) {
          const schema2 = soul2.schema;
          const format = isWgslStorageTexture(schema2) ? schema2.format : soul2.texture.props.format;
          soul2.raw = soul2.texture[$internal].materialize().createView({
            ...soul2.descriptor,
            label: getName(this) ?? "<unnamed>",
            format: soul2.descriptor?.format ?? format,
            dimension: schema2.dimension
          });
        }
        return soul2.raw;
      },
      format: descriptor?.format ?? (isWgslStorageTexture(schema) ? schema.format : texture.props.format),
      aspect: descriptor?.aspect
    };
  }
  get schema() {
    return this[$soul].schema;
  }
  $name(label) {
    setName(this, label);
    if (this[$soul].raw) {
      this[$soul].raw.label = label;
    }
    return this;
  }
  // Created once, since shader code can access a view many times
  #valueProxy;
  get [$gpuValueOf]() {
    if (this.#valueProxy) {
      return this.#valueProxy;
    }
    const schema = this.schema;
    this.#valueProxy = new Proxy(
      {
        [$internal]: true,
        get [$ownSnippet]() {
          return snip(
            this,
            schema,
            /* origin */
            "handle",
            false
          );
        },
        [$comptimeValueOf]: runtimeOnly,
        [$resolve]: (ctx) => ctx.resolve(this),
        toString: () => `${this.toString()}.$`
      },
      valueProxyHandler
    );
    return this.#valueProxy;
  }
  get $() {
    if (inCodegenMode()) {
      return this[$gpuValueOf];
    }
    throw new Error(
      "Direct access to texture view values is possible only as part of a compute dispatch or draw call. Try .read() or .write() instead"
    );
  }
  get size() {
    return this[$soul].texture.props.size;
  }
  toString() {
    return `textureView:${getName(this) ?? "<unnamed>"}`;
  }
  [$resolve](ctx) {
    const id = ctx.makeUniqueIdentifier(getName(this), "global");
    const { group, binding } = ctx.allocateFixedEntry(
      isWgslStorageTexture(this.schema) ? {
        storageTexture: this.schema
      } : {
        texture: this.schema,
        sampleType: this[$soul].descriptor?.sampleType ?? this.schema.bindingSampleType[0]
      },
      this
    );
    return ctx.gen.declareGlobalVar({
      group,
      binding,
      id,
      dataType: this.schema,
      scope: "handle",
      init: void 0
    });
  }
};
var TgpuLaidOutTextureViewImpl = class {
  [$internal] = { unwrap: void 0 };
  resourceType = "texture-view";
  #membership;
  schema;
  constructor(schema, membership) {
    this.schema = schema;
    this.#membership = membership;
    setName(this, membership.key);
  }
  toString() {
    return `textureView:${getName(this) ?? "<unnamed>"}`;
  }
  [$resolve](ctx) {
    const id = ctx.makeUniqueIdentifier(getName(this), "global");
    const group = ctx.allocateLayoutEntry(this.#membership.layout);
    ctx.addDeclaration(
      `@group(${group}) @binding(${this.#membership.idx}) var ${id}: ${ctx.resolve(this.schema).value};`,
      id
    );
    return snip(
      id,
      this.schema,
      /* origin */
      "handle"
    );
  }
  // Created once, since shader code can access a view many times
  #valueProxy;
  get [$gpuValueOf]() {
    if (this.#valueProxy) {
      return this.#valueProxy;
    }
    const schema = this.schema;
    this.#valueProxy = new Proxy(
      {
        [$internal]: true,
        get [$ownSnippet]() {
          return snip(
            this,
            schema,
            /* origin */
            "handle",
            false
          );
        },
        [$comptimeValueOf]: runtimeOnly,
        [$resolve]: (ctx) => ctx.resolve(this),
        toString: () => `${this.toString()}.$`
      },
      valueProxyHandler
    );
    return this.#valueProxy;
  }
  get $() {
    if (inCodegenMode()) {
      return this[$gpuValueOf];
    }
    throw new Error(
      `Accessed view '${getName(this) ?? "<unnamed>"}' outside of codegen mode. Direct access to texture views values is possible only as part of a compute dispatch or draw call. Try .read() or .write() instead`
    );
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};
var TgpuTextureRenderViewImpl = class {
  [$internal];
  [$soul];
  resourceType = "texture-view";
  constructor(soul) {
    this[$soul] = { ...soul };
    const { texture, descriptor } = soul;
    this[$internal] = {
      unwrap: () => {
        const soul2 = this[$soul];
        if (!soul2.raw) {
          soul2.raw = soul2.texture[$internal].materialize().createView({
            label: getName(this) ?? "<unnamed>",
            ...soul2.descriptor
          });
        }
        return soul2.raw;
      },
      format: descriptor?.format ?? texture.props.format,
      aspect: descriptor?.aspect
    };
  }
  get descriptor() {
    return this[$soul].descriptor ?? {};
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/texture/usageExtension.ts
function isUsableAsSampled(value) {
  return !!value?.usableAsSampled;
}
function isUsableAsRender(value) {
  return !!value?.usableAsRender;
}
var NotSampledError = class _NotSampledError extends Error {
  constructor(value) {
    super(
      `Resource '${getName(value) ?? "<unnamed>"}' cannot be bound as 'sampled'. Use .$usage('sampled') to allow it.`
    );
    Object.setPrototypeOf(this, _NotSampledError.prototype);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/buffer/laidOutBuffer.ts
var TgpuLaidOutBufferImpl = class _TgpuLaidOutBufferImpl {
  [$internal];
  usage;
  dataType;
  #membership;
  static {
    _TgpuLaidOutBufferImpl.prototype.resourceType = "laid-out-buffer";
    makeDereferenceable(
      makeResolvable(_TgpuLaidOutBufferImpl.prototype, {
        asString() {
          return `${this.usage}:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          const group = ctx.allocateLayoutEntry(this.#membership.layout);
          return ctx.gen.declareGlobalVar({
            group,
            binding: this.#membership.idx,
            scope: this.usage,
            id,
            dataType: this.dataType,
            init: void 0
          });
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this.dataType,
              this.usage,
              /* possibleSideEffects */
              false
            );
          }
        },
        normalMode: {
          get() {
            throw new Error(
              "Direct access to buffer values is possible only as part of a compute dispatch or draw call. Try .read() or .write() instead"
            );
          }
        }
      }
    );
  }
  constructor(usage, dataType, membership) {
    this[$internal] = { dataType };
    this.usage = usage;
    this.dataType = dataType;
    this.#membership = membership;
    setName(this, membership.key);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgpuBindGroupLayout.ts
function bindGroupLayout(entries) {
  return new TgpuBindGroupLayoutImpl({ ...entries });
}
function isBindGroupLayout(value) {
  return !!value && value.resourceType === "bind-group-layout";
}
function isBindGroup(value) {
  return !!value && value.resourceType === "bind-group";
}
var MissingBindingError = class _MissingBindingError extends Error {
  constructor(groupLabel, key) {
    super(`Bind group '${groupLabel ?? "<unnamed>"}' is missing a required binding '${key}'`);
    Object.setPrototypeOf(this, _MissingBindingError.prototype);
  }
};
var DEFAULT_MUTABLE_VISIBILITY = ["compute", "fragment"];
var DEFAULT_READONLY_VISIBILITY = ["compute", "vertex", "fragment"];
var TgpuBindGroupLayoutImpl = class {
  [$internal];
  [$soul];
  resourceType = "bind-group-layout";
  $ = {};
  entries;
  get [$gpuValueOf]() {
    return this.$;
  }
  constructor(entries) {
    this.entries = entries;
    this[$internal] = [];
    const normalizedEntries = {};
    this[$soul] = {
      type: "bind-group-layout",
      entries: normalizedEntries,
      index: void 0,
      label: void 0
    };
    let idx = 0;
    for (const [key, entry] of Object.entries(entries)) {
      if (entry === null) {
        normalizedEntries[key] = null;
        idx++;
        continue;
      }
      const membership = { layout: this, key, idx };
      let item = void 0;
      normalizedEntries[key] = entry;
      if ("uniform" in entry) {
        item = new TgpuLaidOutBufferImpl("uniform", entry.uniform, membership);
      }
      if ("storage" in entry) {
        const dataType = "type" in entry.storage ? entry.storage : entry.storage(0);
        item = new TgpuLaidOutBufferImpl(entry.access ?? "readonly", dataType, membership);
        normalizedEntries[key] = { ...entry, storage: dataType };
      }
      if ("texture" in entry) {
        item = new TgpuLaidOutTextureViewImpl(entry.texture, membership);
      }
      if ("storageTexture" in entry) {
        item = new TgpuLaidOutTextureViewImpl(entry.storageTexture, membership);
      }
      if ("externalTexture" in entry) {
        item = new TgpuExternalTextureImpl(entry.externalTexture, membership);
      }
      if ("sampler" in entry) {
        item = new TgpuLaidOutSamplerImpl(
          entry.sampler === "comparison" ? comparisonSampler() : sampler(),
          membership
        );
      }
      invariant(item !== void 0, "Internal error, expected item to be defined");
      Object.defineProperty(this.$, key, {
        get: () => {
          return item.$;
        }
      });
      this[$internal].push(item);
      idx++;
    }
  }
  toString() {
    return `bindGroupLayout:${getName(this) ?? "<unnamed>"}`;
  }
  get index() {
    return this[$soul].index;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
  $idx(index) {
    this[$soul].index = index;
    return this;
  }
  unwrap(unwrapper) {
    const unwrapped = unwrapper.device.createBindGroupLayout({
      label: getName(this) ?? "<unnamed>",
      entries: Object.values(this.entries).map((entry, idx) => {
        if (entry === null) {
          return null;
        }
        let visibility = entry.visibility;
        const binding = {
          binding: idx,
          visibility: 0
        };
        if ("uniform" in entry) {
          visibility = visibility ?? DEFAULT_READONLY_VISIBILITY;
          binding.buffer = {
            type: "uniform"
          };
        } else if ("storage" in entry) {
          visibility = visibility ?? (entry.access === "mutable" ? DEFAULT_MUTABLE_VISIBILITY : DEFAULT_READONLY_VISIBILITY);
          binding.buffer = {
            type: entry.access === "mutable" ? "storage" : "read-only-storage"
          };
        } else if ("sampler" in entry) {
          visibility = visibility ?? DEFAULT_READONLY_VISIBILITY;
          binding.sampler = {
            type: entry.sampler
          };
        } else if ("texture" in entry) {
          visibility = visibility ?? DEFAULT_READONLY_VISIBILITY;
          const { multisampled, dimension, bindingSampleType } = entry.texture;
          binding.texture = {
            sampleType: entry.sampleType ?? bindingSampleType[0],
            viewDimension: dimension,
            multisampled
          };
        } else if ("storageTexture" in entry) {
          visibility = visibility ?? DEFAULT_MUTABLE_VISIBILITY;
          const { dimension, access, format } = entry.storageTexture;
          binding.storageTexture = {
            access,
            format,
            viewDimension: dimension
          };
        } else if ("externalTexture" in entry) {
          visibility = visibility ?? DEFAULT_READONLY_VISIBILITY;
          binding.externalTexture = {};
        }
        if (visibility?.includes("compute")) {
          binding.visibility |= GPUShaderStage.COMPUTE;
        }
        if (visibility?.includes("vertex")) {
          binding.visibility |= GPUShaderStage.VERTEX;
        }
        if (visibility?.includes("fragment")) {
          binding.visibility |= GPUShaderStage.FRAGMENT;
        }
        return binding;
      }).filter((v) => v !== null)
    });
    return unwrapped;
  }
};
var TgpuBindGroupImpl = class {
  [$internal];
  [$soul];
  resourceType = "bind-group";
  #entries;
  constructor(root, layout, entries, raw) {
    this.#entries = entries;
    this[$soul] = {
      type: "bind-group",
      // Undefined only in rootless `tgpu.resolve()`, where the group is never unwrapped
      device: root?.device,
      layout,
      raw,
      label: void 0
    };
    this[$internal] = {
      materialize: () => {
        const soul = this[$soul];
        if (!soul.raw) {
          invariant(root, "Cannot unwrap a bind group created outside of a root.");
          soul.raw = root.unwrap(this);
        }
        return soul.raw;
      }
    };
    if (!raw) {
      for (const key of Object.keys(layout.entries)) {
        if (layout.entries[key] !== null && !(key in entries)) {
          throw new MissingBindingError(getName(layout), key);
        }
      }
    }
  }
  get layout() {
    return this[$soul].layout;
  }
  get entries() {
    return this.#entries;
  }
  unwrap(unwrapper) {
    const raw = this[$soul].raw;
    if (raw) {
      return raw;
    }
    const unwrapped = unwrapper.device.createBindGroup({
      label: getName(this.layout) ?? "<unnamed>",
      layout: unwrapper.unwrap(this.layout),
      entries: Object.entries(this.layout.entries).map(([key, entry], idx) => {
        if (entry === null) {
          return null;
        }
        const value = this.entries[key];
        if (value === void 0) {
          throw new Error(
            `'${key}' is a resource required to populate bind group layout '${getName(this.layout) ?? "<unnamed>"}'.`
          );
        }
        if ("uniform" in entry) {
          let resource;
          if (isBuffer(value)) {
            if (!isUsableAsUniform(value)) {
              throw new NotUniformError(value);
            }
            resource = { buffer: unwrapper.unwrap(value) };
          } else if (isUniformBinding(value)) {
            resource = { buffer: unwrapper.unwrap(value) };
          } else {
            resource = { buffer: value };
          }
          return {
            binding: idx,
            resource
          };
        }
        if ("storage" in entry) {
          let resource;
          if (isBuffer(value)) {
            if (!isUsableAsStorage(value)) {
              throw new NotStorageError(value);
            }
            resource = { buffer: unwrapper.unwrap(value) };
          } else if (isMutableBinding(value) || isReadonlyBinding(value)) {
            invariant(
              entry.access === "mutable" === (value.resourceType === "mutable"),
              "Invalid buffer access mode."
            );
            resource = { buffer: unwrapper.unwrap(value) };
          } else {
            resource = { buffer: value };
          }
          return {
            binding: idx,
            resource
          };
        }
        if ("texture" in entry) {
          let resource;
          if (isTexture(value)) {
            if (!isUsableAsSampled(value)) {
              throw new NotSampledError(value);
            }
            resource = unwrapper.unwrap(
              value.createView(entry.texture)
            );
          } else if (isTextureView(value)) {
            resource = unwrapper.unwrap(value);
          } else {
            resource = value;
          }
          return {
            binding: idx,
            resource
          };
        }
        if ("storageTexture" in entry) {
          let resource;
          if (isTexture(value)) {
            if (!isUsableAsStorage(value)) {
              throw new NotStorageError(value);
            }
            resource = unwrapper.unwrap(
              value.createView(entry.storageTexture)
            );
          } else if (isTextureView(value)) {
            resource = unwrapper.unwrap(value);
          } else {
            resource = value;
          }
          return {
            binding: idx,
            resource
          };
        }
        if ("sampler" in entry) {
          if (isComparisonSampler(value) || isSampler(value)) {
            return {
              binding: idx,
              resource: unwrapper.unwrap(value)
            };
          }
          return {
            binding: idx,
            resource: value
          };
        }
        if ("externalTexture" in entry) {
          let resource;
          if (isTexture(value)) {
            if (!isUsableAsSampled(value)) {
              throw new NotSampledError(value);
            }
            resource = unwrapper.unwrap(
              value.createView(texture2d(), { mipLevelCount: 1 })
            );
          } else if (isTextureView(value)) {
            resource = unwrapper.unwrap(value);
          } else {
            resource = value;
          }
          return {
            binding: idx,
            resource
          };
        }
        throw new Error(`Malformed bind group entry: ${safeStringify(value)}`);
      }).filter((v) => v !== null)
    });
    return unwrapped;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/slot/slot.ts
function slot(defaultValue) {
  return new TgpuSlotImpl(defaultValue);
}
var TgpuSlotImpl = class {
  [$internal] = true;
  [$soul];
  resourceType = "slot";
  constructor(defaultValue = void 0) {
    this[$soul] = {
      type: "slot",
      defaultValue,
      label: void 0
    };
  }
  get defaultValue() {
    return this[$soul].defaultValue;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
  areEqual(a, b) {
    return Object.is(a, b);
  }
  toString() {
    return `slot:${getName(this) ?? "<unnamed>"}`;
  }
  get [$gpuValueOf]() {
    const ctx = getResolutionCtx();
    if (!ctx) {
      throw new Error(`Cannot access tgpu.slot's value outside of resolution.`);
    }
    return getGpuValueRecursively(ctx.unwrap(this));
  }
  get $() {
    return this[$gpuValueOf];
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/slot/internalSlots.ts
var shaderStageSlot = slot(null);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/atomic.ts
function atomic(data) {
  return new AtomicImpl(data);
}
var AtomicImpl = class {
  [$internal] = {};
  type = "atomic";
  inner;
  // ---
  constructor(inner) {
    this.inner = inner;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/variable/tgpuVariable.ts
function privateVar(dataType, initialValue) {
  return new TgpuVarImpl("private", dataType, initialValue);
}
function workgroupVar(dataType) {
  return new TgpuVarImpl("workgroup", dataType);
}
function isVariable(value) {
  return value instanceof TgpuVarImpl;
}
var TgpuVarImpl = class _TgpuVarImpl {
  [$soul];
  static {
    const prototype = _TgpuVarImpl.prototype;
    prototype.resourceType = "var";
    prototype[$internal] = {};
    makeDereferenceable(
      makeResolvable(prototype, {
        asString() {
          return `var:${getName(this) ?? "<unnamed>"}`;
        },
        resolve(ctx) {
          const id = ctx.makeUniqueIdentifier(getName(this), "global");
          const init2 = this[$soul].initialValue ? snip(this[$soul].initialValue, this[$soul].dataType, "constant") : void 0;
          return ctx.gen.declareGlobalVar({
            scope: this[$soul].scope,
            id,
            dataType: this[$soul].dataType,
            init: init2
          });
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(
              trackingProxy,
              this[$soul].dataType,
              this[$soul].scope,
              /* possibleSideEffects */
              false
            );
          }
        },
        simulateMode: {
          get(state) {
            if (!state.vars[this[$soul].scope].has(this)) {
              state.vars[this[$soul].scope].set(this, this[$soul].initialValue);
            }
            return state.vars[this[$soul].scope].get(this);
          },
          set(state, value) {
            state.vars[this[$soul].scope].set(this, value);
          }
        },
        normalMode: {
          get() {
            throw new IllegalVarAccessError(
              isInsideTgpuFn() ? `Cannot access variable '${getName(this) ?? "<unnamed>"}'. TypeGPU functions that depends on GPU resources need to be part of a compute dispatch, draw call or simulation` : "TypeGPU variables are inaccessible during normal JS execution. If you wanted to simulate GPU behavior, try `tgpu.simulate()`"
            );
          },
          set(_value) {
            throw new IllegalVarAccessError(
              isInsideTgpuFn() ? `Cannot access variable ${getName(this) ?? "<unnamed>"}. TypeGPU functions that depends on GPU resources need to be part of a compute dispatch, draw call or simulation` : "TypeGPU variables are inaccessible during normal JS execution. If you wanted to simulate GPU behavior, try `tgpu.simulate()`"
            );
          }
        }
      }
    );
  }
  constructor(scope, dataType, initialValue) {
    this[$soul] = {
      type: "var",
      scope,
      dataType,
      initialValue,
      label: void 0
    };
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/consoleLog/serializers.ts
function createSerializerState() {
  const dataBlockIndex = privateVar(u32, 0).$name("dataBlockIndex");
  const dataByteIndex = privateVar(u32, 0).$name("dataByteIndex");
  const dataBufferSlot = slot().$name("dataBuffer");
  const nextByteIndex = fn([], u32)`() {
  let i = dataByteIndex;
  dataByteIndex = dataByteIndex + 1u;
  return i;
}`.$uses({ dataByteIndex }).$name("nextByteIndex");
  const nextU32 = "dataBuffer[dataBlockIndex].serializedData[nextByteIndex()]";
  const serializerMap = {
    f32: fn([f32])`(n) {
  ${nextU32} = bitcast<u32>(n);
}`,
    f16: fn([f16])`(n) {
  ${nextU32} = pack2x16float(vec2f(f32(n), 0.0));
}`,
    i32: fn([i32])`(n) {
  ${nextU32} = bitcast<u32>(n);
}`,
    u32: fn([u32])`(n) {
  ${nextU32} = n;
}`,
    bool: fn([bool])`(b) {
  ${nextU32} = u32(b);
}`,
    vec2f: fn([vec2f])`(v) {
  ${nextU32} = bitcast<u32>(v.x);
  ${nextU32} = bitcast<u32>(v.y);
}`,
    vec3f: fn([vec3f])`(v) {
  ${nextU32} = bitcast<u32>(v.x);
  ${nextU32} = bitcast<u32>(v.y);
  ${nextU32} = bitcast<u32>(v.z);
}`,
    vec4f: fn([vec4f])`(v) {
  ${nextU32} = bitcast<u32>(v.x);
  ${nextU32} = bitcast<u32>(v.y);
  ${nextU32} = bitcast<u32>(v.z);
  ${nextU32} = bitcast<u32>(v.w);
}`,
    vec2h: fn([vec2h])`(v) {
  ${nextU32} = pack2x16float(vec2f(f32(v.x), f32(v.y)));
}`,
    vec3h: fn([vec3h])`(v) {
  ${nextU32} = pack2x16float(vec2f(f32(v.x), f32(v.y)));
  ${nextU32} = pack2x16float(vec2f(f32(v.z), 0.0));
}`,
    vec4h: fn([vec4h])`(v) {
  ${nextU32} = pack2x16float(vec2f(f32(v.x), f32(v.y)));
  ${nextU32} = pack2x16float(vec2f(f32(v.z), f32(v.w)));
}`,
    vec2i: fn([vec2i])`(v) {
  ${nextU32} = bitcast<u32>(v.x);
  ${nextU32} = bitcast<u32>(v.y);
}`,
    vec3i: fn([vec3i])`(v) {
  ${nextU32} = bitcast<u32>(v.x);
  ${nextU32} = bitcast<u32>(v.y);
  ${nextU32} = bitcast<u32>(v.z);
}`,
    vec4i: fn([vec4i])`(v) {
  ${nextU32} = bitcast<u32>(v.x);
  ${nextU32} = bitcast<u32>(v.y);
  ${nextU32} = bitcast<u32>(v.z);
  ${nextU32} = bitcast<u32>(v.w);
}`,
    vec2u: fn([vec2u])`(v) {
  ${nextU32} = v.x;
  ${nextU32} = v.y;
}`,
    vec3u: fn([vec3u])`(v) {
  ${nextU32} = v.x;
  ${nextU32} = v.y;
  ${nextU32} = v.z;
}`,
    vec4u: fn([vec4u])`(v) {
  ${nextU32} = v.x;
  ${nextU32} = v.y;
  ${nextU32} = v.z;
  ${nextU32} = v.w;
}`,
    "vec2<bool>": fn([vec2b])`(v) {
  ${nextU32} = u32(v.x);
  ${nextU32} = u32(v.y);
}`,
    "vec3<bool>": fn([vec3b])`(v) {
  ${nextU32} = u32(v.x);
  ${nextU32} = u32(v.y);
  ${nextU32} = u32(v.z);
}`,
    "vec4<bool>": fn([vec4b])`(v) {
  ${nextU32} = u32(v.x);
  ${nextU32} = u32(v.y);
  ${nextU32} = u32(v.z);
  ${nextU32} = u32(v.w);
}`,
    mat2x2f: fn([mat2x2f])`(m) {
  ${nextU32} = bitcast<u32>(m[0][0]);
  ${nextU32} = bitcast<u32>(m[0][1]);
  ${nextU32} = bitcast<u32>(m[1][0]);
  ${nextU32} = bitcast<u32>(m[1][1]);
}`,
    mat3x3f: fn([mat3x3f])`(m) {
  ${nextU32} = bitcast<u32>(m[0][0]);
  ${nextU32} = bitcast<u32>(m[0][1]);
  ${nextU32} = bitcast<u32>(m[0][2]);
  ${nextU32} = 0u;
  ${nextU32} = bitcast<u32>(m[1][0]);
  ${nextU32} = bitcast<u32>(m[1][1]);
  ${nextU32} = bitcast<u32>(m[1][2]);
  ${nextU32} = 0u;
  ${nextU32} = bitcast<u32>(m[2][0]);
  ${nextU32} = bitcast<u32>(m[2][1]);
  ${nextU32} = bitcast<u32>(m[2][2]);
  ${nextU32} = 0u;
}`,
    mat4x4f: fn([mat4x4f])`(m) {
  ${nextU32} = bitcast<u32>(m[0][0]);
  ${nextU32} = bitcast<u32>(m[0][1]);
  ${nextU32} = bitcast<u32>(m[0][2]);
  ${nextU32} = bitcast<u32>(m[0][3]);
  ${nextU32} = bitcast<u32>(m[1][0]);
  ${nextU32} = bitcast<u32>(m[1][1]);
  ${nextU32} = bitcast<u32>(m[1][2]);
  ${nextU32} = bitcast<u32>(m[1][3]);
  ${nextU32} = bitcast<u32>(m[2][0]);
  ${nextU32} = bitcast<u32>(m[2][1]);
  ${nextU32} = bitcast<u32>(m[2][2]);
  ${nextU32} = bitcast<u32>(m[2][3]);
  ${nextU32} = bitcast<u32>(m[3][0]);
  ${nextU32} = bitcast<u32>(m[3][1]);
  ${nextU32} = bitcast<u32>(m[3][2]);
  ${nextU32} = bitcast<u32>(m[3][3]);
}`
  };
  for (const [name, serializer] of Object.entries(serializerMap)) {
    serializer.$name(`serialize${name[0].toLocaleUpperCase()}${name.slice(1)}`).$uses({ dataBlockIndex, nextByteIndex, dataBuffer: dataBufferSlot });
  }
  return { dataBlockIndex, dataByteIndex, dataBufferSlot, serializerMap };
}
var serializerState;
function getSerializerState() {
  if (!serializerState) {
    serializerState = createSerializerState();
  }
  return serializerState;
}
function generateHeader(argTypes) {
  return `(${argTypes.map((_, i) => `_arg_${i}`).join(", ")})`;
}
function getSerializer(dataType, dataBuffer) {
  const { serializerMap, dataBufferSlot } = getSerializerState();
  const maybeSerializer = serializerMap[dataType.type];
  if (maybeSerializer) {
    return maybeSerializer.with(dataBufferSlot, dataBuffer);
  }
  if (isWgslStruct(dataType)) {
    const props = Object.keys(dataType.propTypes);
    const propTypes = Object.values(dataType.propTypes);
    const propsSerializer = createCompoundSerializer(propTypes, dataBuffer);
    return fn([dataType])`(arg) {\n  propsSerializer(${props.map((prop) => `arg.${prop}`).join(", ")});\n}`.$uses({ propsSerializer }).$name(`${getName(dataType) ?? "struct"}Serializer`);
  }
  if (isWgslArray(dataType)) {
    const elementType = dataType.elementType;
    const length2 = dataType.elementCount;
    const elementSerializer = getSerializer(elementType, dataBuffer);
    return fn([dataType])`(arg) {\n${Array.from(
      { length: length2 },
      (_, i) => `  elementSerializer(arg[${i}]);`
    ).join("\n")}\n}`.$uses({ elementSerializer }).$name("arraySerializer");
  }
  throw new Error(`Cannot serialize data of type ${dataType.type}`);
}
function createCompoundSerializer(dataTypes, dataBuffer) {
  const usedSerializers = {};
  const shell = fn(dataTypes);
  const header = generateHeader(dataTypes);
  const body = dataTypes.map((arg, i) => {
    usedSerializers[`serializer${i}`] = getSerializer(arg, dataBuffer);
    return `  serializer${i}(_arg_${i});`;
  }).join("\n");
  return shell`${header} {\n${body}\n}`.$uses(usedSerializers).$name("compoundSerializer");
}
function createLoggingFunction(id, dataTypes, dataBuffer, indexBuffer, logOptions) {
  const serializedSize = dataTypes.map(sizeOf).reduce((a, b) => a + b, 0);
  if (serializedSize > logOptions.logSizeLimit) {
    throw new Error(
      `Logged data needs to fit in ${logOptions.logSizeLimit} bytes (one of the logs requires ${serializedSize} bytes). Consider increasing the limit by passing appropriate options to tgpu.init().`
    );
  }
  const { dataBlockIndex, dataByteIndex } = getSerializerState();
  const compoundSerializer = createCompoundSerializer(dataTypes, dataBuffer).$name(
    `log${id}serializer`
  );
  const header = generateHeader(dataTypes);
  return fn(dataTypes)`${header} {
  dataBlockIndex = atomicAdd(&indexBuffer, 1);
  if (dataBlockIndex >= ${logOptions.logCountLimit}) {
    return;
  }
  dataBuffer[dataBlockIndex].id = ${id};
  dataByteIndex = 0;

  compoundSerializer${header};
}`.$uses({
    indexBuffer,
    dataBuffer,
    dataBlockIndex,
    dataByteIndex,
    compoundSerializer
  }).$name(`log${id}`);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/consoleLog/logGenerator.ts
var defaultOptions = {
  logCountLimit: 64,
  logSizeLimit: 252,
  messagePrefix: " GPU "
};
var fallbackSnippet = snip(
  "/* console.log() */",
  Void,
  /* origin */
  "runtime"
);
var LogGeneratorNullImpl = class {
  get logResources() {
    return void 0;
  }
  generateLog() {
    logger.warn("fallback", "'console.log' is only supported when resolving pipelines.");
    return fallbackSnippet;
  }
};
var LogGeneratorImpl = class {
  #options;
  #logIdToMeta;
  #firstUnusedId = 1;
  #indexBuffer;
  #dataBuffer;
  constructor(root) {
    this.#options = { ...defaultOptions, ...root[$internal].logOptions };
    this.#logIdToMeta = /* @__PURE__ */ new Map();
    const SerializedLogData = struct({
      id: u32,
      serializedData: arrayOf(u32, Math.ceil(this.#options.logSizeLimit / 4))
    }).$name("SerializedLogData");
    this.#dataBuffer = root.createMutable(arrayOf(SerializedLogData, this.#options.logCountLimit)).$name("dataBuffer");
    this.#indexBuffer = root.createMutable(atomic(u32)).$name("indexBuffer");
  }
  /**
   * Generates all necessary resources for serializing arguments for logging purposes.
   *
   * @param ctx Resolution context.
   * @param args Argument snippets. Snippets of UnknownType will be treated as string literals.
   * @returns A snippet containing the call to the logging function.
   */
  generateLog(ctx, op, args) {
    if (shaderStageSlot.$ === "vertex") {
      logger.warn("suspicious", `'console' operations are not supported in vertex shaders.`);
      return fallbackSnippet;
    }
    const id = this.#firstUnusedId++;
    const concreteArgsWithStrings = args.map((arg) => {
      if (arg.dataType === UnknownData) {
        return arg;
      }
      const converted = convertToCommonType(ctx, [arg], [unptr(arg.dataType)])?.[0];
      invariant(
        converted,
        `Internal error. Expected type ${arg.dataType} to be convertible to ${unptr(arg.dataType)}`
      );
      return converted;
    }).map(concretizeSnippet);
    const concreteArgs = concreteArgsWithStrings.filter((arg) => arg.dataType !== UnknownData);
    const logFn = createLoggingFunction(
      id,
      concreteArgs.map((e) => e.dataType),
      this.#dataBuffer,
      this.#indexBuffer,
      this.#options
    );
    const functionSnippet = snip(
      stitch`${ctx.resolve(logFn).value}(${concreteArgs})`,
      Void,
      /* origin */
      "runtime"
    );
    this.#logIdToMeta.set(id, {
      op,
      argTypes: concreteArgsWithStrings.map(
        (e) => e?.dataType === UnknownData ? e?.value : e?.dataType
      )
    });
    return functionSnippet;
  }
  get logResources() {
    return this.#firstUnusedId === 1 ? void 0 : {
      dataBuffer: this.#dataBuffer,
      indexBuffer: this.#indexBuffer,
      options: this.#options,
      logIdToMeta: this.#logIdToMeta
    };
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/shelllessImpl.ts
function isShelllessImpl(value) {
  return value?.resourceType === "shellless-impl";
}
function createShelllessImpl(argTypes, implementation) {
  const core = createFnCore(implementation, "normal");
  return {
    [$internal]: true,
    [$getNameForward]: core,
    resourceType: "shellless-impl",
    argTypes,
    [$resolve](ctx) {
      return core.resolve(ctx, argTypes, void 0);
    },
    toString() {
      return `fn*:${getName(core) ?? "<unnamed>"}(${argTypes.map((t) => t.toString()).join(", ")})`;
    }
  };
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/minify.ts
var splitRegex = new RegExp(`[${[...blankSpaces].join("")}]+`, "ug");
var separatorNeededRegex = /[.\p{XID_Continue}]/u;
function minify(code) {
  const codeWithoutComments = stripWGSLComments(code);
  const tokens = codeWithoutComments.split(splitRegex).filter((token) => token !== "");
  let result = "";
  for (let i = 0; i < tokens.length; i++) {
    const current = tokens[i];
    const next = tokens[i + 1];
    invariant(current);
    result += current;
    if (isSpaceRequired(current, next)) {
      result += " ";
    }
  }
  return result;
}
function isSpaceRequired(current, next) {
  if (next === void 0) {
    return false;
  }
  const currentLast = current.at(-1);
  const nextFirst = next.at(0);
  invariant(
    currentLast?.length === 1 && nextFirst?.length === 1,
    `Expected tokens during minification to not be empty.`
  );
  if (separatorNeededRegex.test(currentLast) && separatorNeededRegex.test(nextFirst)) {
    return true;
  }
  if (["//", "/*", "*/"].includes(`${currentLast}${nextFirst}`)) {
    return true;
  }
  return false;
}
function stripWGSLComments(code) {
  let result = "";
  let copiedUpTo = 0;
  let offset = 0;
  while (offset < code.length) {
    if (code.startsWith("//", offset)) {
      result += `${code.slice(copiedUpTo, offset)} `;
      offset += 2;
      while (offset < code.length && !lineBreaks.has(code.charAt(offset))) {
        offset += 1;
      }
      copiedUpTo = offset;
      continue;
    }
    if (code.startsWith("/*", offset)) {
      result += `${code.slice(copiedUpTo, offset)} `;
      let depth = 1;
      offset += 2;
      while (offset < code.length && depth > 0) {
        if (code.startsWith("/*", offset)) {
          depth += 1;
          offset += 2;
        } else if (code.startsWith("*/", offset)) {
          depth -= 1;
          offset += 2;
        } else {
          offset += 1;
        }
      }
      if (depth > 0) {
        throw new SyntaxError(
          `Block comment opening without corresponding closing found during minification.`
        );
      }
      copiedUpTo = offset;
      continue;
    }
    if (code.startsWith("*/", offset)) {
      throw new SyntaxError(
        `Block comment closing without corresponding opening found during minification.`
      );
    }
    offset += 1;
  }
  return result + code.slice(copiedUpTo);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/resolutionCtx.ts
var CATCHALL_BIND_GROUP_IDX_MARKER = "#CATCHALL#";
var ItemStateStackImpl = class {
  _stack = [];
  _itemDepth = 0;
  get itemDepth() {
    return this._itemDepth;
  }
  get topItem() {
    const state = this._stack[this._stack.length - 1];
    if (!state || state.type !== "item") {
      throw new Error("Internal error, expected item layer to be on top.");
    }
    return state;
  }
  get topFunctionScope() {
    return this._stack.findLast((e) => e.type === "functionScope");
  }
  get topBlockScope() {
    return this._stack.findLast((e) => e.type === "blockScope");
  }
  get blockDepth() {
    let depth = 0;
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "functionScope") {
        break;
      }
      if (layer?.type === "blockScope") {
        depth++;
      }
    }
    return depth;
  }
  pushItem() {
    this._itemDepth++;
    this._stack.push({
      type: "item",
      usedSlots: /* @__PURE__ */ new Set()
    });
  }
  pushSlotBindings(pairs) {
    this._stack.push({
      type: "slotBinding",
      bindingMap: new WeakMap(pairs)
    });
  }
  pushFunctionScope(functionType, argAccess, returnType, externalMap) {
    const scope = {
      type: "functionScope",
      functionType,
      argAccess,
      returnType,
      externalMap,
      externalSnippets: /* @__PURE__ */ new Map(),
      reportedReturnTypes: /* @__PURE__ */ new Set(),
      placeholderForVariable: /* @__PURE__ */ new Map(),
      modifiedVariables: /* @__PURE__ */ new Set()
    };
    this._stack.push(scope);
    return scope;
  }
  pushBlockScope() {
    this._stack.push({
      type: "blockScope",
      takenLocalIdentifiers: /* @__PURE__ */ new Set(),
      declarations: /* @__PURE__ */ new Map(),
      externals: /* @__PURE__ */ new Map()
    });
  }
  pop(type) {
    const layer = this._stack[this._stack.length - 1];
    if (!layer || type && layer.type !== type) {
      throw new Error(`Internal error, expected a ${type} layer to be on top.`);
    }
    const poppedValue = this._stack.pop();
    if (type === "item") {
      this._itemDepth--;
    }
    return poppedValue;
  }
  readSlot(slot2) {
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "item") {
        layer.usedSlots.add(slot2);
      } else if (layer?.type === "slotBinding") {
        const boundValue = layer.bindingMap.get(slot2);
        if (boundValue !== void 0) {
          return boundValue;
        }
      } else if (layer?.type === "functionScope" || layer?.type === "blockScope") {
      } else {
        throw new Error("Unknown layer type.");
      }
    }
    return slot2.defaultValue;
  }
  getSnippetById(id) {
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "functionScope") {
        const access = layer.argAccess[id];
        if (access) {
          return access();
        }
        const cached2 = layer.externalSnippets.get(id);
        if (cached2) {
          return cached2;
        }
        if (Object.hasOwn(layer.externalMap, id)) {
          const external = layer.externalMap[id];
          if (isNamable(external) && getName(external) === void 0) {
            setName(external, id.replaceAll(".", "_"));
          }
          const snippet = coerceToSnippet(external);
          layer.externalSnippets.set(id, snippet);
          return snippet;
        }
        return void 0;
      }
      if (layer?.type === "blockScope") {
        const snippet = layer.declarations.get(id) ?? layer.externals.get(id);
        if (snippet !== void 0) {
          return snippet;
        }
      } else {
      }
    }
    return void 0;
  }
  /**
   * Returns whether the given identifier is taken in any block scope up to the nearest function scope.
   */
  isIdentifierTakenLocally(id) {
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "functionScope") {
        return false;
      }
      if (layer?.type === "blockScope") {
        if (layer.takenLocalIdentifiers.has(id)) {
          return true;
        }
      }
    }
    return false;
  }
  /**
   * Returns whether the given identifier is taken in any block scope on the stack.
   *
   * This is useful when resolving a global identifier for the first time within a nested function.
   */
  isIdentifierTakenInCallStack(id) {
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "blockScope") {
        if (layer.takenLocalIdentifiers.has(id)) {
          return true;
        }
      }
    }
    return false;
  }
  defineBlockVariable(id, snippet) {
    if (snippet.dataType === UnknownData) {
      throw Error(`Tried to define variable '${id}' of unknown type`);
    }
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "blockScope") {
        layer.declarations.set(id, snippet);
        return;
      }
    }
    throw new Error("No block scope found to define a variable in.");
  }
  setBlockExternals(externals) {
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "blockScope") {
        Object.entries(externals).forEach(([id, snippet]) => {
          layer.externals.set(id, snippet);
        });
        return;
      }
    }
    throw new Error("No block scope found to set externals in.");
  }
  clearBlockExternals() {
    for (let i = this._stack.length - 1; i >= 0; --i) {
      const layer = this._stack[i];
      if (layer?.type === "blockScope") {
        layer.externals.clear();
        return;
      }
    }
    throw new Error("No block scope found to clear externals in.");
  }
};
var INDENT = [
  "",
  // 0
  "  ",
  // 1
  "    ",
  // 2
  "      ",
  // 3
  "        ",
  // 4
  "          ",
  // 5
  "            ",
  // 6
  "              ",
  // 7
  "                "
  // 8
];
var N = INDENT.length - 1;
var IndentController = class {
  identLevel = 0;
  get pre() {
    return INDENT[this.identLevel] ?? INDENT[N].repeat(this.identLevel / N) + INDENT[this.identLevel % N];
  }
  indent() {
    const str = this.pre;
    this.identLevel++;
    return str;
  }
  dedent() {
    this.identLevel--;
    return this.pre;
  }
  withResetLevel(callback) {
    const savedLevel = this.identLevel;
    this.identLevel = 0;
    try {
      return callback();
    } finally {
      this.identLevel = savedLevel;
    }
  }
};
function createArgument(name, type, origin = "argument") {
  let used = false;
  return {
    name,
    access: () => {
      used = true;
      return snip(
        name,
        type,
        origin,
        /* possibleSideEffects */
        false
      );
    },
    decoratedType: type,
    get used() {
      return used;
    }
  };
}
function createArgumentPropAccess(argAccess, prop) {
  return () => {
    const argSnippet = argAccess();
    if (!argSnippet) {
      return void 0;
    }
    return accessProp(argSnippet, prop);
  };
}
var ResolutionCtxImpl = class {
  #namespaceInternal;
  _indentController = new IndentController();
  _itemStateStack = new ItemStateStackImpl();
  #modeStack = [];
  _declarations = [];
  _varyingLocations;
  /**
   * Holds a set of base (slot-less) functions that have started their resolution process.
   * Used for recursion detection check - a function is recursive if:
   * - it was passed to ctx.resolve while already present in this set,
   * - it never finished resolution (<=> it does not appear in `memoizedResolves`).
   * The set is NOT cleared after the resolution finishes.
   */
  #startedFunctionResolves = /* @__PURE__ */ new WeakSet();
  #logGenerator;
  gen;
  get varyingLocations() {
    return this._varyingLocations;
  }
  [$internal] = {
    itemStateStack: this._itemStateStack
  };
  // -- Bindings
  /**
   * A map from registered bind group layouts to random strings put in
   * place of their group index. The whole tree has to be traversed to
   * collect every use of a typed bind group layout, since they can be
   * explicitly imposed group indices, and they cannot collide.
   */
  bindGroupLayoutsToPlaceholderMap = /* @__PURE__ */ new Map();
  _nextFreeLayoutPlaceholderIdx = 0;
  fixedBindings = [];
  // --
  enableExtensions;
  expectedType;
  #usedImmediate;
  /**
   * A counter used to generate unique identifiers for globally-scoped definitions in the 'random' strategy.
   */
  #lastUniqueId = 0;
  constructor(opts) {
    this.enableExtensions = opts.enableExtensions;
    this.#logGenerator = opts.root ? new LogGeneratorImpl(opts.root) : new LogGeneratorNullImpl();
    this.#namespaceInternal = opts.namespace[$internal];
    this.gen = opts.shaderGenerator ?? new WgslGenerator();
    this.gen.initGenerator(this);
  }
  registerImmediate(immediate) {
    if (this.#usedImmediate !== void 0 && this.#usedImmediate !== immediate) {
      throw new Error(
        `Cannot use both immediate variables '${getName(this.#usedImmediate) ?? "<unnamed>"}' and '${getName(immediate) ?? "<unnamed>"}' in a single shader. At most one immediate variable is allowed per resolution.`
      );
    }
    this.#usedImmediate = immediate;
  }
  get usedImmediate() {
    return this.#usedImmediate;
  }
  isIdentifierBanned(name) {
    return bannedTokens.has(name);
  }
  isIdentifierTaken(name, scope) {
    return bannedTokens.has(name) || builtins.has(name) || templateEnumerants.has(name) || this.#namespaceInternal.takenGlobalIdentifiers.has(name) || (scope === "block" ? this._itemStateStack.isIdentifierTakenLocally(name) : this._itemStateStack.isIdentifierTakenInCallStack(name));
  }
  makeUniqueIdentifier(primer = "item", scope) {
    if (scope === "block" && validateIdentifier(primer).success && !this.isIdentifierTaken(primer, scope)) {
      this.reserveIdentifier(primer, "block");
      return primer;
    }
    const base = sanitizePrimer(primer);
    let index = 0;
    const random = this.#namespaceInternal.strategy === "random";
    let name = random ? `${base}_${this.#lastUniqueId++}` : base;
    while (this.isIdentifierTaken(name, scope)) {
      name = random ? `${base}_${this.#lastUniqueId++}` : `${base}_${++index}`;
    }
    this.reserveIdentifier(name, scope);
    return name;
  }
  reserveIdentifier(name, scope) {
    if (scope === "block") {
      const blockScope = this._itemStateStack.topBlockScope;
      if (blockScope) {
        blockScope.takenLocalIdentifiers.add(name);
        return;
      }
    }
    this.#namespaceInternal.takenGlobalIdentifiers.add(name);
  }
  get pre() {
    return this._indentController.pre;
  }
  get topFunctionScope() {
    return this._itemStateStack.topFunctionScope;
  }
  get topFunctionReturnType() {
    const scope = this._itemStateStack.topFunctionScope;
    invariant(scope, "Internal error, expected function scope to be present.");
    return scope.returnType;
  }
  get shelllessRepo() {
    return this.#namespaceInternal.shelllessRepo;
  }
  get blockDepth() {
    return this._itemStateStack.blockDepth;
  }
  indent() {
    return this._indentController.indent();
  }
  dedent() {
    return this._indentController.dedent();
  }
  getDedented(code) {
    return code.replaceAll(`
${INDENT[1]}`, "\n").replaceAll(new RegExp(`^${INDENT[1]}`, "g"), "");
  }
  withResetIndentLevel(callback) {
    return this._indentController.withResetLevel(callback);
  }
  getById(id) {
    const item = this._itemStateStack.getSnippetById(id);
    if (item === void 0) {
      return null;
    }
    return item;
  }
  defineVariable(id, snippet) {
    this._itemStateStack.defineBlockVariable(id, snippet);
  }
  reportReturnType(dataType) {
    const scope = this._itemStateStack.topFunctionScope;
    invariant(scope, "Internal error, expected function scope to be present.");
    scope.reportedReturnTypes.add(dataType);
  }
  pushBlockScope() {
    this._itemStateStack.pushBlockScope();
  }
  popBlockScope() {
    this._itemStateStack.pop("blockScope");
  }
  setBlockExternals(externals) {
    this._itemStateStack.setBlockExternals(externals);
  }
  clearBlockExternals() {
    this._itemStateStack.clearBlockExternals();
  }
  generateLog(op, args) {
    return this.#logGenerator.generateLog(this, op, args);
  }
  get logResources() {
    return this.#logGenerator.logResources;
  }
  resolveFunction(options) {
    try {
      const scope = this._itemStateStack.pushFunctionScope(
        options.functionType,
        {},
        options.returnType,
        options.externalMap
      );
      this._itemStateStack.pushBlockScope();
      const args = [];
      if (options.entryInput) {
        const { dataSchema, positionalArgs } = options.entryInput;
        const firstParam = options.params[0];
        const structArg = dataSchema ? createArgument(this.makeUniqueIdentifier("_arg_0", "block"), dataSchema) : void 0;
        if (structArg) {
          args.push(structArg);
        }
        if (firstParam?.type === FuncParameterType.destructuredObject) {
          for (const { name, alias } of firstParam.props) {
            const argInfo = positionalArgs.find((a) => a.schemaKey === name);
            if (argInfo) {
              const arg = createArgument(this.makeUniqueIdentifier(alias, "block"), argInfo.type);
              args.push(arg);
              scope.argAccess[alias] = arg.access;
            } else if (structArg) {
              scope.argAccess[alias] = createArgumentPropAccess(structArg.access, name);
            }
          }
        } else if (firstParam?.type === FuncParameterType.identifier) {
          const proxyEntries = [];
          for (const a of positionalArgs) {
            const argName = this.makeUniqueIdentifier(a.schemaKey, "block");
            const arg = createArgument(argName, a.type);
            args.push(arg);
            proxyEntries.push({ schemaKey: a.schemaKey, arg: arg.access });
          }
          const router = new EntryInputRouter(structArg?.access, proxyEntries);
          scope.argAccess[firstParam.name] = () => snip("N/A", router, "argument");
        } else {
          for (const a of positionalArgs) {
            const argName = this.makeUniqueIdentifier(`_arg_${a.schemaKey}`, "block");
            const arg = createArgument(argName, a.type);
            args.push(arg);
            scope.argAccess[argName] = arg.access;
          }
        }
      } else {
        for (const [i, argType] of options.argTypes.entries()) {
          const astParam = options.params[i];
          const origin = isPtr(argType) ? argType.addressSpace === "storage" ? argType.access === "read" ? "readonly" : "mutable" : argType.addressSpace : "argument";
          switch (astParam?.type) {
            case FuncParameterType.identifier: {
              const arg = createArgument(
                this.makeUniqueIdentifier(astParam.name, "block"),
                argType,
                origin
              );
              args.push(arg);
              scope.argAccess[astParam.name] = arg.access;
              break;
            }
            case FuncParameterType.destructuredObject: {
              const objArg = createArgument(
                this.makeUniqueIdentifier(`_arg_${i}`, "block"),
                argType,
                origin
              );
              args.push(objArg);
              for (const { name, alias } of astParam.props) {
                scope.argAccess[alias] = createArgumentPropAccess(objArg.access, name);
              }
              break;
            }
            case void 0: {
              if (!(argType instanceof AutoStruct)) {
                args.push({
                  name: this.makeUniqueIdentifier(`_arg_${i}`, "block"),
                  access: () => {
                    throw new Error(
                      `Unreachable: Accessing an argument that wasn't named in the function signature`
                    );
                  },
                  decoratedType: argType,
                  used: false
                });
              }
            }
          }
        }
      }
      let returnType;
      const code = this.gen.functionDefinition({
        functionType: options.functionType,
        name: options.name,
        workgroupSize: options.workgroupSize,
        args,
        body: options.body,
        determineReturnType: () => {
          if (returnType) {
            return returnType;
          }
          returnType = options.returnType;
          if (returnType instanceof AutoStruct) {
            if (isWgslStruct(scope.reportedReturnTypes.values().next().value)) {
              returnType = returnType.completeStruct;
            } else {
              returnType = void 0;
            }
          }
          if (!returnType) {
            const returnTypes = [...scope.reportedReturnTypes];
            if (returnTypes.length === 0) {
              returnType = Void;
            } else {
              const conversion = getBestConversion(returnTypes);
              if (conversion && !conversion.hasImplicitConversions) {
                returnType = conversion.targetType;
              }
            }
            if (!returnType) {
              throw new Error(
                `Expected function to have a single return type, got [${returnTypes.join(
                  ", "
                )}]. Cast explicitly to the desired type.`
              );
            }
            returnType = concretize(returnType);
            if (options.functionType === "vertex" || options.functionType === "fragment") {
              returnType = createIoSchema(returnType);
            }
          }
          return returnType;
        }
      });
      if (!returnType) {
        throw new Error(`Failed to determine return type`);
      }
      return {
        code,
        returnType
      };
    } finally {
      this._itemStateStack.pop("blockScope");
      this._itemStateStack.pop("functionScope");
    }
  }
  addDeclaration(declaration, name) {
    this._declarations.push({ name, code: declaration });
  }
  get declarations() {
    return this._declarations;
  }
  allocateLayoutEntry(layout) {
    const memoMap = this.bindGroupLayoutsToPlaceholderMap;
    let placeholderKey = memoMap.get(layout);
    if (!placeholderKey) {
      placeholderKey = `#BIND_GROUP_LAYOUT_${this._nextFreeLayoutPlaceholderIdx++}#`;
      memoMap.set(layout, placeholderKey);
    }
    return placeholderKey;
  }
  allocateFixedEntry(layoutEntry, resource) {
    const binding = this.fixedBindings.length;
    this.fixedBindings.push({ layoutEntry, resource });
    return {
      group: CATCHALL_BIND_GROUP_IDX_MARKER,
      binding
    };
  }
  readSlot(slot2) {
    const value = this._itemStateStack.readSlot(slot2);
    if (value === void 0) {
      throw new MissingSlotValueError(slot2);
    }
    return value;
  }
  withSlots(pairs, callback) {
    if (pairs.length === 0) {
      return callback();
    }
    this._itemStateStack.pushSlotBindings(pairs);
    try {
      return callback();
    } finally {
      this._itemStateStack.pop("slotBinding");
    }
  }
  withVaryingLocations(locations, callback) {
    this._varyingLocations = locations;
    try {
      return callback();
    } finally {
      this._varyingLocations = void 0;
    }
  }
  withRenamed(item, name, callback) {
    if (!name) {
      return callback();
    }
    const oldName = getName(item);
    try {
      setName(item, name);
      return callback();
    } finally {
      if (oldName) {
        setName(item, oldName);
      }
    }
  }
  unwrap(eventual) {
    if (isProviding(eventual)) {
      return this.withRenamed(
        eventual[$providing].inner,
        getName(eventual),
        () => this.withSlots(
          eventual[$providing].pairs,
          () => this.unwrap(eventual[$providing].inner)
        )
      );
    }
    let maybeEventual = eventual;
    while (true) {
      if (isSlot(maybeEventual)) {
        maybeEventual = this.readSlot(maybeEventual);
      } else if (isLazy(maybeEventual)) {
        maybeEventual = this._getOrCompute(maybeEventual);
      } else {
        break;
      }
    }
    return maybeEventual;
  }
  /**
   * Whether every slot in the map currently has a value equal to the one recorded in it.
   */
  #slotsHaveValues(slotToValueMap) {
    for (const [slot2, expectedValue] of slotToValueMap) {
      if (!slot2.areEqual(this._itemStateStack.readSlot(slot2), expectedValue)) {
        return false;
      }
    }
    return true;
  }
  _getOrCompute(lazy2) {
    const instances = this.#namespaceInternal.memoizedLazy.get(lazy2) ?? [];
    this._itemStateStack.pushItem();
    try {
      for (const instance of instances) {
        if (this.#slotsHaveValues(instance.slotToValueMap)) {
          return instance.result;
        }
      }
      this.pushMode(new NormalState());
      let result;
      try {
        result = lazy2[$internal].compute();
      } finally {
        this.popMode("normal");
      }
      const slotToValueMap = /* @__PURE__ */ new Map();
      for (const usedSlot of this._itemStateStack.topItem.usedSlots) {
        slotToValueMap.set(usedSlot, this._itemStateStack.readSlot(usedSlot));
      }
      instances.push({ slotToValueMap, result });
      this.#namespaceInternal.memoizedLazy.set(lazy2, instances);
      return result;
    } catch (err) {
      if (err instanceof ResolutionError) {
        throw err.appendToTrace(lazy2);
      }
      throw new ResolutionError(err, [lazy2]);
    } finally {
      this._itemStateStack.pop("item");
    }
  }
  /**
   * @param item The item whose resolution should be either retrieved from the cache (if there is a cache hit), or resolved.
   */
  _getOrInstantiate(item) {
    const instances = this.#namespaceInternal.memoizedResolves.get(item) ?? [];
    this._itemStateStack.pushItem();
    try {
      for (const instance of instances) {
        if (this.#slotsHaveValues(instance.slotToValueMap)) {
          return instance.result;
        }
      }
      let result;
      if (isData(item)) {
        result = snip(
          this.gen.emitTypeAnnotation(item),
          Void,
          /* origin */
          "runtime"
        );
      } else if (isLazy(item) || isSlot(item)) {
        result = this.resolve(this.unwrap(item));
      } else if (isSelfResolvable(item)) {
        result = item[$resolve](this);
      } else if (hasTinyestMetadata(item)) {
        const shellless = this.#namespaceInternal.shelllessRepo.get(
          item,
          /* no arguments */
          void 0
        );
        if (!shellless) {
          throw new Error(
            `Couldn't resolve ${item.name}. Make sure it's a function that accepts no arguments, or call it from another TypeGPU function.`
          );
        }
        return this.withResetIndentLevel(() => this.resolve(shellless));
      } else {
        throw new TypeError(`Unresolvable internal value: ${safeStringify(item)}`);
      }
      const slotToValueMap = /* @__PURE__ */ new Map();
      for (const usedSlot of this._itemStateStack.topItem.usedSlots) {
        slotToValueMap.set(usedSlot, this._itemStateStack.readSlot(usedSlot));
      }
      instances.push({ slotToValueMap, result });
      this.#namespaceInternal.memoizedResolves.set(item, instances);
      return result;
    } catch (err) {
      if (err instanceof ResolutionError) {
        throw err.appendToTrace(item);
      }
      throw new ResolutionError(err, [item]);
    } finally {
      this._itemStateStack.pop("item");
    }
  }
  resolve(item, schema) {
    if (typeof item === "string") {
      if (!schema || schema === UnknownData) {
        throw new Error(
          `Strings cannot be injected into WGSL directly (tried to inject '${item}'). Look for TypeGPU APIs that cover your use-case, or resort to using tgpu['~unstable'].rawCodeSnippet for raw code injection.`
        );
      }
      return snip(
        item,
        schema,
        /* origin */
        "runtime"
      );
    }
    if ((isTgpuFn(item) || isShelllessImpl(item)) && !isProviding(item)) {
      if (this.#startedFunctionResolves.has(item) && !this.#namespaceInternal.memoizedResolves.has(item)) {
        throw new Error(
          `Recursive function ${item} detected. Recursion is not allowed on the GPU.`
        );
      }
      this.#startedFunctionResolves.add(item);
    }
    if (isProviding(item)) {
      return this.withRenamed(
        item[$providing].inner,
        getName(item),
        () => this.withSlots(item[$providing].pairs, () => this.resolve(item[$providing].inner, schema))
      );
    }
    if (isMarkedInternal(item) || hasTinyestMetadata(item)) {
      if (this._itemStateStack.itemDepth === 0) {
        try {
          this.pushMode(new CodegenState());
          const result = provideCtx(this, () => this._getOrInstantiate(item));
          return snip(
            `${this._declarations.map((decl) => decl.code).join("\n\n")}${result.value}`,
            Void,
            /* origin */
            "runtime"
            // arbitrary
          );
        } finally {
          this.popMode("codegen");
        }
      }
      return this._getOrInstantiate(item);
    }
    if (typeof item === "number") {
      const realSchema = schema ?? numericLiteralToSnippet(item).dataType;
      invariant(realSchema !== UnknownData, "Schema has to be known for resolving numbers");
      return this.gen.numericLiteral(item, realSchema);
    }
    if (typeof item === "boolean") {
      return snip(
        item ? "true" : "false",
        bool,
        /* origin */
        "constant",
        false
      );
    }
    if (schema && isWgslArray(schema)) {
      if (!Array.isArray(item)) {
        throw new WgslTypeError(`Cannot coerce ${item} into value of type '${schema}'`);
      }
      if (schema.elementCount !== item.length) {
        throw new WgslTypeError(
          `Cannot create value of type '${schema}' from an array of length: ${item.length}`
        );
      }
      return this.gen.typeInstantiation(
        schema,
        item.map((element) => snip(
          element,
          schema.elementType,
          /* origin */
          "runtime"
        ))
      );
    }
    if (schema && isWgslStruct(schema)) {
      return this.gen.typeInstantiation(
        schema,
        Object.entries(schema.propTypes).map(
          ([key, propType]) => snip(
            item[key],
            propType,
            /* origin */
            "runtime"
          )
        )
      );
    }
    if (item === null) {
      throw new WgslTypeError(
        `'null' is not resolvable. 'null' is only allowed in comptime checks.`
      );
    }
    throw new WgslTypeError(
      `Value ${safeStringify(item)} is not resolvable${schema && schema !== UnknownData ? ` to type ${safeStringify(schema)}` : ""}`
    );
  }
  resolveSnippet(snippet) {
    return withValue(this.resolve(snippet.value, snippet.dataType).value, snippet);
  }
  pushMode(mode) {
    this.#modeStack.push(mode);
  }
  popMode(expected) {
    const mode = this.#modeStack.pop();
    if (expected !== void 0) {
      invariant(mode?.type === expected, "Unexpected mode");
    }
  }
  get mode() {
    return this.#modeStack[this.#modeStack.length - 1] ?? topLevelState;
  }
};
function resolve(item, options) {
  const ctx = new ResolutionCtxImpl(options);
  const snippet = options.config ? ctx.withSlots(options.config(new ConfigurableImpl([])).bindings, () => ctx.resolve(item)) : ctx.resolve(item);
  let code = snippet.value;
  const memoMap = ctx.bindGroupLayoutsToPlaceholderMap;
  const usedBindGroupLayouts = [];
  const takenIndices = new Set(
    [...memoMap.keys()].map((layout) => layout.index).filter((v) => v !== void 0)
  );
  const automaticIds = naturalsExcept(takenIndices);
  const layoutEntries = ctx.fixedBindings.map(
    (binding, idx) => [String(idx), binding.layoutEntry]
  );
  const bindingReplacements = [];
  const createCatchallGroup = () => {
    const catchallIdx = automaticIds.next().value;
    const catchallLayout = bindGroupLayout(Object.fromEntries(layoutEntries));
    usedBindGroupLayouts[catchallIdx] = catchallLayout;
    code = code.replaceAll(CATCHALL_BIND_GROUP_IDX_MARKER, String(catchallIdx));
    bindingReplacements.push([CATCHALL_BIND_GROUP_IDX_MARKER, String(catchallIdx)]);
    return [
      catchallIdx,
      new TgpuBindGroupImpl(
        // Undefined only in rootless `tgpu.resolve()`, where the group is never unwrapped
        options.root,
        catchallLayout,
        Object.fromEntries(
          // oxlint-disable-next-line typescript/no-explicit-any -- it's fine
          ctx.fixedBindings.map((binding, idx) => [String(idx), binding.resource])
        )
      )
    ];
  };
  const catchall = layoutEntries.length > 0 ? createCatchallGroup() : void 0;
  for (const [layout, placeholder] of memoMap.entries()) {
    const idx = layout.index ?? automaticIds.next().value;
    usedBindGroupLayouts[idx] = layout;
    code = code.replaceAll(placeholder, String(idx));
    bindingReplacements.push([placeholder, String(idx)]);
  }
  if (options.enableExtensions && options.enableExtensions.length > 0) {
    const extensions = options.enableExtensions.map((ext) => `enable ${ext};`);
    code = `${extensions.join("\n")}

${code}`;
  }
  let declarations = ctx.declarations.map(({ name, code: declarationCode }) => ({
    name,
    code: bindingReplacements.reduce(
      (acc, [placeholder, idx]) => acc.replaceAll(placeholder, idx),
      declarationCode
    )
  }));
  if (options.minify) {
    code = minify(code);
    declarations = declarations.map((entry) => ({ ...entry, code: minify(entry.code) }));
  }
  return {
    code,
    declarations,
    usedBindGroupLayouts,
    catchall,
    logResources: ctx.logResources,
    usedImmediate: ctx.usedImmediate
  };
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/pipelineUtils.ts
var DISPATCH_INDIRECT_SIZE = 12;
var DRAW_INDIRECT_SIZE = 16;
var DRAW_INDEXED_INDIRECT_SIZE = 20;
function collectBindGroupPairs(layouts, catchall, map2) {
  return layouts.flatMap((layout, idx) => {
    const resource = catchall && idx === catchall[0] ? catchall[1] : map2?.get(layout);
    return resource ? [[layout, resource]] : [];
  });
}
function collectVertexBufferPairs(layouts, map2) {
  return layouts.flatMap((layout) => {
    const resource = map2?.get(layout);
    return resource ? [[layout, resource]] : [];
  });
}
var IndirectOperationToRequiredData = {
  dispatchWorkgroupsIndirect: "3 x u32",
  drawIndirect: "4 x u32",
  drawIndexedIndirect: "3 x u32, i32, u32"
};
function validateIndirectBufferSize(bufferSize, offset, requiredBytes, operation) {
  if (offset + requiredBytes > bufferSize) {
    throw new Error(
      `Buffer too small for ${operation}. Required: ${requiredBytes} bytes at offset ${offset}, but buffer is only ${bufferSize} bytes.`
    );
  }
  if (offset % 4 !== 0) {
    throw new Error(`Indirect buffer offset must be a multiple of 4. Got: ${offset}`);
  }
}
function resolveIndirectOffset(indirectBuffer, start, requiredSize, operation) {
  if (isGPUBuffer(indirectBuffer)) {
    const offset2 = typeof start === "number" ? start : start?.offset ?? 0;
    validateIndirectBufferSize(indirectBuffer.size, offset2, requiredSize, operation);
    return offset2;
  }
  const offsetInfo = start ? typeof start === "number" ? { offset: start, contiguous: requiredSize } : start : memoryLayoutOf(indirectBuffer.dataType);
  const { offset, contiguous } = offsetInfo;
  validateIndirectBufferSize(sizeOf(indirectBuffer.dataType), offset, requiredSize, operation);
  if (contiguous < requiredSize) {
    logger.warn(
      "suspicious",
      `${operation}: Starting at offset ${offset}, only ${contiguous} contiguous bytes are available before padding. '${operation}' requires ${requiredSize} bytes (${IndirectOperationToRequiredData[operation]}). Reading across padding may result in undefined behavior.`
    );
  }
  return offset;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/bitcast.ts
var u32AllowedSchemas = [u32, vec2u, vec3u, vec4u];
var bitcastU32toF32 = dualImpl({
  name: "bitcastU32toF32",
  normalImpl: ((value) => {
    assertKind(value, u32Kind);
    if (typeof value === "number") {
      return bitcastU32toF32Impl(value);
    }
    return VectorOps.bitcastU32toF32[value.kind](value);
  }),
  codegenImpl: (ctx, [n], returnType) => {
    return ctx.gen.emitCall("bitcast", [coerceToSnippet(returnType)], [n]);
  },
  signature: (...arg) => {
    const uargs = unifyStrict(arg, u32AllowedSchemas);
    if (!uargs) {
      throw new SignatureNotSupportedError(arg, u32AllowedSchemas);
    }
    return {
      argTypes: uargs,
      returnType: isVec(uargs[0]) ? uargs[0].type === "vec2u" ? vec2f : uargs[0].type === "vec3u" ? vec3f : vec4f : f32
    };
  },
  sideEffects: false
});
var bitcastU32toI32 = dualImpl({
  name: "bitcastU32toI32",
  normalImpl: ((value) => {
    assertKind(value, u32Kind);
    if (typeof value === "number") {
      return bitcastU32toI32Impl(value);
    }
    return VectorOps.bitcastU32toI32[value.kind](value);
  }),
  codegenImpl: (ctx, [n], returnType) => {
    return ctx.gen.emitCall("bitcast", [coerceToSnippet(returnType)], [n]);
  },
  signature: (...arg) => {
    const uargs = unifyStrict(arg, u32AllowedSchemas);
    if (!uargs) {
      throw new SignatureNotSupportedError(arg, u32AllowedSchemas);
    }
    return {
      argTypes: uargs,
      returnType: isVec(uargs[0]) ? uargs[0].type === "vec2u" ? vec2i : uargs[0].type === "vec3u" ? vec3i : vec4i : i32
    };
  },
  sideEffects: false
});
var f32AllowedSchemas = [f32, vec2f, vec3f, vec4f];
var bitcastF32toU32 = dualImpl({
  name: "bitcastF32toU32",
  normalImpl: ((value) => {
    assertKind(value, f32Kind);
    if (typeof value === "number") {
      return bitcastF32toU32Impl(value);
    }
    return VectorOps.bitcastF32toU32[value.kind](value);
  }),
  codegenImpl: (ctx, [n], returnType) => {
    return ctx.gen.emitCall("bitcast", [coerceToSnippet(returnType)], [n]);
  },
  signature: (...arg) => {
    const uargs = unifyStrict(arg, f32AllowedSchemas);
    if (!uargs) {
      throw new SignatureNotSupportedError(arg, f32AllowedSchemas);
    }
    return {
      argTypes: uargs,
      returnType: isVec(uargs[0]) ? uargs[0].type === "vec2f" ? vec2u : uargs[0].type === "vec3f" ? vec3u : vec4u : u32
    };
  },
  sideEffects: false
});
var buffer = new ArrayBuffer(16);
var bufViews = {
  f32: new Float32Array(buffer),
  u32: new Uint32Array(buffer),
  i32: new Int32Array(buffer),
  u16: new Uint16Array(buffer)
};
function writeToBuffer(item, target) {
  if (typeof item === "number") {
    target[0] = item;
  } else {
    for (let i = 0; i < item.length; i++) {
      target[i] = item[i];
    }
  }
}
function writeFloat16ToBuffer(item, target) {
  if (typeof item === "number") {
    target[0] = toHalfBits(item);
  } else {
    for (let i = 0; i < item.length; i++) {
      target[i] = toHalfBits(item[i]);
    }
  }
}
function readFromBuffer(buf, schema) {
  const length2 = "componentCount" in schema ? schema.componentCount : 1;
  const items = [];
  for (let i = 0; i < length2; i++) {
    items.push(buf[i]);
  }
  return schema(...items);
}
function readFloat16FromBuffer(buf, schema) {
  const length2 = "componentCount" in schema ? schema.componentCount : 1;
  const items = [];
  for (let i = 0; i < length2; i++) {
    items.push(fromHalfBits(buf[i]));
  }
  return schema(...items);
}
var getCpuBitcast = (inType, outType) => {
  const writeToPrimitive = "primitive" in inType ? inType.primitive : inType;
  const readFromPrimitive = "primitive" in outType ? outType.primitive : outType;
  return (value) => {
    if (writeToPrimitive.type === "f16") {
      writeFloat16ToBuffer(value, bufViews["u16"]);
    } else {
      writeToBuffer(value, bufViews[writeToPrimitive.type]);
    }
    if (readFromPrimitive.type === "f16") {
      return readFloat16FromBuffer(bufViews["u16"], outType);
    }
    return readFromBuffer(bufViews[readFromPrimitive.type], outType);
  };
};
function bitcastFor(inType, outType) {
  return dualImpl({
    name: "bitcast",
    normalImpl: getCpuBitcast(inType, outType),
    codegenImpl: (ctx, [n]) => ctx.gen.emitCall("bitcast", [coerceToSnippet(outType)], [n]),
    signature: (arg) => {
      const uarg = unifyStrict([arg], [inType]);
      if (!uarg) {
        throw new SignatureNotSupportedError([arg], [inType]);
      }
      return {
        argTypes: uarg,
        returnType: outType
      };
    },
    sideEffects: false
  });
}
var casts = {
  /* 2 bytes */
  f16: {
    f16: bitcastFor(f16, f16)
  },
  /* 4 bytes */
  f32: {
    f32: bitcastFor(f32, f32),
    i32: bitcastFor(f32, i32),
    u32: bitcastFor(f32, u32),
    vec2h: bitcastFor(f32, vec2h)
  },
  i32: {
    f32: bitcastFor(i32, f32),
    i32: bitcastFor(i32, i32),
    u32: bitcastFor(i32, u32),
    vec2h: bitcastFor(i32, vec2h)
  },
  u32: {
    f32: bitcastFor(u32, f32),
    i32: bitcastFor(u32, i32),
    u32: bitcastFor(u32, u32),
    vec2h: bitcastFor(u32, vec2h)
  },
  vec2h: {
    f32: bitcastFor(vec2h, f32),
    i32: bitcastFor(vec2h, i32),
    u32: bitcastFor(vec2h, u32),
    vec2h: bitcastFor(vec2h, vec2h)
  },
  /* 6 bytes */
  vec3h: {
    vec3h: bitcastFor(vec3h, vec3h)
  },
  /* 8 bytes */
  vec2f: {
    vec2f: bitcastFor(vec2f, vec2f),
    vec2i: bitcastFor(vec2f, vec2i),
    vec2u: bitcastFor(vec2f, vec2u),
    vec4h: bitcastFor(vec2f, vec4h)
  },
  vec2i: {
    vec2f: bitcastFor(vec2i, vec2f),
    vec2i: bitcastFor(vec2i, vec2i),
    vec2u: bitcastFor(vec2i, vec2u),
    vec4h: bitcastFor(vec2i, vec4h)
  },
  vec2u: {
    vec2f: bitcastFor(vec2u, vec2f),
    vec2i: bitcastFor(vec2u, vec2i),
    vec2u: bitcastFor(vec2u, vec2u),
    vec4h: bitcastFor(vec2u, vec4h)
  },
  vec4h: {
    vec2f: bitcastFor(vec4h, vec2f),
    vec2i: bitcastFor(vec4h, vec2i),
    vec2u: bitcastFor(vec4h, vec2u),
    vec4h: bitcastFor(vec4h, vec4h)
  },
  /* 12 bytes */
  vec3f: {
    vec3f: bitcastFor(vec3f, vec3f),
    vec3i: bitcastFor(vec3f, vec3i),
    vec3u: bitcastFor(vec3f, vec3u)
  },
  vec3i: {
    vec3f: bitcastFor(vec3i, vec3f),
    vec3i: bitcastFor(vec3i, vec3i),
    vec3u: bitcastFor(vec3i, vec3u)
  },
  vec3u: {
    vec3f: bitcastFor(vec3u, vec3f),
    vec3i: bitcastFor(vec3u, vec3i),
    vec3u: bitcastFor(vec3u, vec3u)
  },
  /* 16 bytes */
  vec4f: {
    vec4f: bitcastFor(vec4f, vec4f),
    vec4i: bitcastFor(vec4f, vec4i),
    vec4u: bitcastFor(vec4f, vec4u)
  },
  vec4i: {
    vec4f: bitcastFor(vec4i, vec4f),
    vec4i: bitcastFor(vec4i, vec4i),
    vec4u: bitcastFor(vec4i, vec4u)
  },
  vec4u: {
    vec4f: bitcastFor(vec4u, vec4f),
    vec4i: bitcastFor(vec4u, vec4i),
    vec4u: bitcastFor(vec4u, vec4u)
  }
};
function getBitcast(from, to) {
  if ("type" in from && from.type in casts) {
    const intermediate = casts[from.type];
    if ("type" in to && to.type in intermediate) {
      return intermediate[to.type];
    }
  }
  throw new Error(`Incorrect bitcast from ${getName(from)} to ${getName(to)}.`);
}
var bitcast = comptime(getBitcast);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/packing.ts
var littleEndian = { endianness: "little" };
var packedBuffer = new ArrayBuffer(4);
var packedWriter = new BufferWriter(packedBuffer, littleEndian);
var packedReader = new BufferReader(packedBuffer, littleEndian);
function readPacked(value) {
  packedWriter.seekTo(0);
  packedWriter.writeUint32(value);
  packedReader.seekTo(0);
  return packedReader;
}
function writePacked(write) {
  packedWriter.seekTo(0);
  write(packedWriter);
  packedReader.seekTo(0);
  return u32(packedReader.readUint32());
}
var unpack2x16float = dualImpl({
  name: "unpack2x16float",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec2f(readFloat16(reader), readFloat16(reader));
  },
  signature: { argTypes: [u32], returnType: vec2f },
  codegenImpl: (_ctx, [e]) => stitch`unpack2x16float(${e})`,
  sideEffects: false
});
var pack2x16float = dualImpl({
  name: "pack2x16float",
  normalImpl: (e) => writePacked((writer) => {
    writeFloat16(writer, e.x);
    writeFloat16(writer, e.y);
  }),
  signature: { argTypes: [vec2f], returnType: u32 },
  codegenImpl: (_ctx, [e]) => stitch`pack2x16float(${e})`,
  sideEffects: false
});
var pack2x16snorm = dualImpl({
  name: "pack2x16snorm",
  normalImpl: (e) => {
    const x = Math.floor(0.5 + 32767 * clampScalar(e.x, -1, 1));
    const y = Math.floor(0.5 + 32767 * clampScalar(e.y, -1, 1));
    return writePacked((writer) => {
      writer.writeInt16(x);
      writer.writeInt16(y);
    });
  },
  signature: { argTypes: [vec2f], returnType: u32 },
  codegenImpl: (_ctx, [e]) => stitch`pack2x16snorm(${e})`,
  sideEffects: false
});
var pack2x16unorm = dualImpl({
  name: "pack2x16unorm",
  normalImpl: (e) => {
    const x = Math.floor(0.5 + 65535 * clampScalar(e.x, 0, 1));
    const y = Math.floor(0.5 + 65535 * clampScalar(e.y, 0, 1));
    return writePacked((writer) => {
      writer.writeUint16(x);
      writer.writeUint16(y);
    });
  },
  signature: { argTypes: [vec2f], returnType: u32 },
  codegenImpl: (_ctx, [e]) => stitch`pack2x16unorm(${e})`,
  sideEffects: false
});
var unpack4x8unorm = dualImpl({
  name: "unpack4x8unorm",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec4f(
      reader.readUint8() / 255,
      reader.readUint8() / 255,
      reader.readUint8() / 255,
      reader.readUint8() / 255
    );
  },
  signature: { argTypes: [u32], returnType: vec4f },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("unpack4x8unorm", [], [e]),
  sideEffects: false
});
var unpack4x8snorm = dualImpl({
  name: "unpack4x8snorm",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec4f(
      Math.max(reader.readInt8() / 127, -1),
      Math.max(reader.readInt8() / 127, -1),
      Math.max(reader.readInt8() / 127, -1),
      Math.max(reader.readInt8() / 127, -1)
    );
  },
  signature: { argTypes: [u32], returnType: vec4f },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("unpack4x8snorm", [], [e]),
  sideEffects: false
});
var unpack4xI8 = dualImpl({
  name: "unpack4xI8",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec4i(reader.readInt8(), reader.readInt8(), reader.readInt8(), reader.readInt8());
  },
  signature: { argTypes: [u32], returnType: vec4i },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("unpack4xI8", [], [e]),
  sideEffects: false
});
var unpack4xU8 = dualImpl({
  name: "unpack4xU8",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec4u(reader.readUint8(), reader.readUint8(), reader.readUint8(), reader.readUint8());
  },
  signature: { argTypes: [u32], returnType: vec4u },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("unpack4xU8", [], [e]),
  sideEffects: false
});
var unpack2x16snorm = dualImpl({
  name: "unpack2x16snorm",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec2f(
      Math.max(reader.readInt16() / 32767, -1),
      Math.max(reader.readInt16() / 32767, -1)
    );
  },
  signature: { argTypes: [u32], returnType: vec2f },
  codegenImpl: (_ctx, [e]) => stitch`unpack2x16snorm(${e})`,
  sideEffects: false
});
var unpack2x16unorm = dualImpl({
  name: "unpack2x16unorm",
  normalImpl: (e) => {
    const reader = readPacked(e);
    return vec2f(reader.readUint16() / 65535, reader.readUint16() / 65535);
  },
  signature: { argTypes: [u32], returnType: vec2f },
  codegenImpl: (_ctx, [e]) => stitch`unpack2x16unorm(${e})`,
  sideEffects: false
});
var pack4x8unorm = dualImpl({
  name: "pack4x8unorm",
  normalImpl: (e) => writePacked((writer) => {
    writer.writeUint8(Math.floor(0.5 + 255 * clampScalar(e.x, 0, 1)));
    writer.writeUint8(Math.floor(0.5 + 255 * clampScalar(e.y, 0, 1)));
    writer.writeUint8(Math.floor(0.5 + 255 * clampScalar(e.z, 0, 1)));
    writer.writeUint8(Math.floor(0.5 + 255 * clampScalar(e.w, 0, 1)));
  }),
  signature: { argTypes: [vec4f], returnType: u32 },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("pack4x8unorm", [], [e]),
  sideEffects: false
});
var pack4x8snorm = dualImpl({
  name: "pack4x8snorm",
  normalImpl: (e) => writePacked((writer) => {
    writer.writeInt8(Math.floor(0.5 + 127 * clampScalar(e.x, -1, 1)));
    writer.writeInt8(Math.floor(0.5 + 127 * clampScalar(e.y, -1, 1)));
    writer.writeInt8(Math.floor(0.5 + 127 * clampScalar(e.z, -1, 1)));
    writer.writeInt8(Math.floor(0.5 + 127 * clampScalar(e.w, -1, 1)));
  }),
  signature: { argTypes: [vec4f], returnType: u32 },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("pack4x8snorm", [], [e]),
  sideEffects: false
});
var pack4xI8 = dualImpl({
  name: "pack4xI8",
  normalImpl: (e) => writePacked((writer) => {
    writer.writeInt8(e.x);
    writer.writeInt8(e.y);
    writer.writeInt8(e.z);
    writer.writeInt8(e.w);
  }),
  signature: { argTypes: [vec4i], returnType: u32 },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("pack4xI8", [], [e]),
  sideEffects: false
});
var pack4xU8 = dualImpl({
  name: "pack4xU8",
  normalImpl: (e) => writePacked((writer) => {
    writer.writeUint8(e.x);
    writer.writeUint8(e.y);
    writer.writeUint8(e.z);
    writer.writeUint8(e.w);
  }),
  signature: { argTypes: [vec4u], returnType: u32 },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("pack4xU8", [], [e]),
  sideEffects: false
});
var pack4xI8Clamp = dualImpl({
  name: "pack4xI8Clamp",
  normalImpl: (e) => writePacked((writer) => {
    writer.writeInt8(clampScalar(e.x, -128, 127));
    writer.writeInt8(clampScalar(e.y, -128, 127));
    writer.writeInt8(clampScalar(e.z, -128, 127));
    writer.writeInt8(clampScalar(e.w, -128, 127));
  }),
  signature: { argTypes: [vec4i], returnType: u32 },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("pack4xI8Clamp", [], [e]),
  sideEffects: false
});
var pack4xU8Clamp = dualImpl({
  name: "pack4xU8Clamp",
  normalImpl: (e) => writePacked((writer) => {
    writer.writeUint8(clampScalar(e.x, 0, 255));
    writer.writeUint8(clampScalar(e.y, 0, 255));
    writer.writeUint8(clampScalar(e.z, 0, 255));
    writer.writeUint8(clampScalar(e.w, 0, 255));
  }),
  signature: { argTypes: [vec4u], returnType: u32 },
  codegenImpl: (ctx, [e]) => ctx.gen.emitCall("pack4xU8Clamp", [], [e]),
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/consoleLog/deserializers.ts
var toF = (n) => bitcast(u32, f32)(n ?? 0);
var toI = (n) => bitcast(u32, i32)(n ?? 0);
var unpack = (n) => unpack2x16float(n ?? 0);
var deserializerMap = {
  f32: (d) => toF(d[0]),
  f16: (d) => unpack(d[0]).x,
  i32: (d) => toI(d[0]),
  u32: (d) => d[0] ?? 0,
  bool: (d) => !!d[0],
  vec2f: (d) => vec2f(toF(d[0]), toF(d[1])),
  vec3f: (d) => vec3f(toF(d[0]), toF(d[1]), toF(d[2])),
  vec4f: (d) => vec4f(toF(d[0]), toF(d[1]), toF(d[2]), toF(d[3])),
  vec2h(d) {
    const xyVec = unpack(d[0]);
    return vec2h(xyVec.x, xyVec.y);
  },
  vec3h(d) {
    const xyVec = unpack(d[0]);
    const zVec = unpack(d[1]);
    return vec3h(xyVec.x, xyVec.y, zVec.x);
  },
  vec4h(d) {
    const xyVec = unpack(d[0]);
    const zwVec = unpack(d[1]);
    return vec4h(xyVec.x, xyVec.y, zwVec.x, zwVec.y);
  },
  vec2i: (d) => vec2i(toI(d[0]), toI(d[1])),
  vec3i: (d) => vec3i(toI(d[0]), toI(d[1]), toI(d[2])),
  vec4i: (d) => vec4i(toI(d[0]), toI(d[1]), toI(d[2]), toI(d[3])),
  vec2u: (d) => vec2u(d[0] ?? 0, d[1] ?? 0),
  vec3u: (d) => vec3u(d[0] ?? 0, d[1] ?? 0, d[2] ?? 0),
  vec4u: (d) => vec4u(d[0] ?? 0, d[1] ?? 0, d[2] ?? 0, d[3] ?? 0),
  "vec2<bool>": (d) => vec2b(!!d[0], !!d[1]),
  "vec3<bool>": (d) => vec3b(!!d[0], !!d[1], !!d[2]),
  "vec4<bool>": (d) => vec4b(!!d[0], !!d[1], !!d[2], !!d[3]),
  mat2x2f: (d) => mat2x2f(toF(d[0]), toF(d[1]), toF(d[2]), toF(d[3])),
  mat3x3f: (d) => (
    // oxfmt-ignore
    mat3x3f(
      toF(d[0]),
      toF(d[1]),
      toF(d[2]),
      toF(d[4]),
      toF(d[5]),
      toF(d[6]),
      toF(d[8]),
      toF(d[9]),
      toF(d[10])
    )
  ),
  mat4x4f: (d) => (
    // oxfmt-ignore
    mat4x4f(
      toF(d[0]),
      toF(d[1]),
      toF(d[2]),
      toF(d[3]),
      toF(d[4]),
      toF(d[5]),
      toF(d[6]),
      toF(d[7]),
      toF(d[8]),
      toF(d[9]),
      toF(d[10]),
      toF(d[11]),
      toF(d[12]),
      toF(d[13]),
      toF(d[14]),
      toF(d[15])
    )
  )
};
function deserialize(data, dataType) {
  const maybeDeserializer = deserializerMap[dataType.type];
  if (maybeDeserializer) {
    return maybeDeserializer(data);
  }
  if (isWgslStruct(dataType)) {
    const props = Object.keys(dataType.propTypes);
    const propTypes = Object.values(dataType.propTypes);
    const decodedProps = deserializeCompound(data, propTypes);
    return Object.fromEntries(props.map((key, index) => [key, decodedProps[index]]));
  }
  if (isWgslArray(dataType)) {
    const elementType = dataType.elementType;
    const length2 = dataType.elementCount;
    const result = deserializeCompound(
      data,
      Array.from({ length: length2 }, () => elementType)
    );
    return result;
  }
  throw new Error(`Cannot deserialize data of type ${dataType.type}`);
}
function deserializeCompound(data, dataTypes) {
  let index = 0;
  return dataTypes.map((info) => {
    if (!isWgslData(info)) {
      return info;
    }
    const size2 = Math.ceil(sizeOf(info) / 4);
    const value = deserialize(data.subarray(index, index + size2), info);
    index += size2;
    return value;
  });
}
function deserializeAndStringify(serializedData, argTypes) {
  return deserializeCompound(serializedData, argTypes).map(niceStringify);
}
function logDataFromGPU(resources) {
  const { indexBuffer, dataBuffer, logIdToMeta, options } = resources;
  void dataBuffer.read().then((data) => {
    data.filter((e) => e.id).forEach(({ id, serializedData }) => {
      const { argTypes, op } = logIdToMeta.get(id);
      const results = deserializeAndStringify(new Uint32Array(serializedData), argTypes);
      if (results.length === 0) {
        results.push("");
      }
      op.bind(console)(
        `%c${options.messagePrefix}%c ${results[0]}`,
        "background: #936ff5; color: white;",
        "color: inherit; background: none",
        ...results.slice(1)
      );
    });
  });
  void indexBuffer.read().then((totalCalls) => {
    if (totalCalls > options.logCountLimit) {
      logger.warn(
        "log-limit-exceeded",
        `Log count limit per dispatch (${options.logCountLimit}) exceeded by ${totalCalls - options.logCountLimit} calls. Consider increasing the limit by passing appropriate options to tgpu.init().`
      );
    }
  });
  dataBuffer.buffer.clear();
  indexBuffer.buffer.clear();
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/querySet/querySet.ts
function INTERNAL_createQuerySet(group, type, count, rawQuerySet) {
  return new TgpuQuerySetImpl(group, type, count, rawQuerySet);
}
function isQuerySet(value) {
  const maybe = value;
  return maybe?.resourceType === "query-set" && !!maybe[$internal];
}
var TgpuQuerySetImpl = class {
  resourceType = "query-set";
  #ownQuerySet;
  #destroyed = false;
  #available = true;
  #readBuffer = void 0;
  #resolveBuffer = void 0;
  [$soul];
  [$internal];
  constructor(root, type, count, rawQuerySet) {
    this.#ownQuerySet = !rawQuerySet;
    this[$soul] = {
      type: "query-set",
      device: root.device,
      queryType: type,
      count,
      raw: rawQuerySet,
      label: void 0
    };
    const self = this;
    this[$internal] = {
      get readBuffer() {
        if (!self.#readBuffer) {
          self.#readBuffer = self[$soul].device.createBuffer({
            size: self.count * BigUint64Array.BYTES_PER_ELEMENT,
            usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ
          });
        }
        return self.#readBuffer;
      },
      get resolveBuffer() {
        if (!self.#resolveBuffer) {
          self.#resolveBuffer = self[$soul].device.createBuffer({
            size: self.count * BigUint64Array.BYTES_PER_ELEMENT,
            usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC
          });
        }
        return self.#resolveBuffer;
      },
      materialize: () => {
        if (this.#destroyed) {
          throw new Error("This QuerySet has been destroyed.");
        }
        const soul = this[$soul];
        if (!soul.raw) {
          soul.raw = soul.device.createQuerySet({
            type: soul.queryType,
            count: soul.count
          });
        }
        return soul.raw;
      }
    };
  }
  get type() {
    return this[$soul].queryType;
  }
  get count() {
    return this[$soul].count;
  }
  get querySet() {
    return this[$internal].materialize();
  }
  get destroyed() {
    return this.#destroyed;
  }
  get available() {
    return this.#available;
  }
  $name(label) {
    setName(this, label);
    const raw = this[$soul].raw;
    if (raw) {
      raw.label = label;
    }
    return this;
  }
  resolve() {
    if (this.#destroyed) {
      throw new Error("This QuerySet has been destroyed.");
    }
    if (!this.#available) {
      throw new Error("This QuerySet is busy resolving or reading.");
    }
    const commandEncoder = this[$soul].device.createCommandEncoder();
    commandEncoder.resolveQuerySet(this.querySet, 0, this.count, this[$internal].resolveBuffer, 0);
    this[$soul].device.queue.submit([commandEncoder.finish()]);
  }
  async read() {
    if (!this.#resolveBuffer) {
      throw new Error("QuerySet must be resolved before reading.");
    }
    this.#available = false;
    try {
      const commandEncoder = this[$soul].device.createCommandEncoder();
      commandEncoder.copyBufferToBuffer(
        this[$internal].resolveBuffer,
        0,
        this[$internal].readBuffer,
        0,
        this.count * BigUint64Array.BYTES_PER_ELEMENT
      );
      this[$soul].device.queue.submit([commandEncoder.finish()]);
      const readBuffer = this[$internal].readBuffer;
      await readBuffer.mapAsync(GPUMapMode.READ);
      const data = new BigUint64Array(readBuffer.getMappedRange().slice());
      readBuffer.unmap();
      return Array.from(data);
    } finally {
      this.#available = true;
    }
  }
  destroy() {
    if (this.#destroyed) {
      return;
    }
    this.#destroyed = true;
    if (this[$soul].raw && this.#ownQuerySet) {
      this[$soul].raw.destroy();
    }
    this.#readBuffer?.destroy();
    this.#resolveBuffer?.destroy();
    this.#readBuffer = this.#resolveBuffer = void 0;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/timeable.ts
function createWithPerformanceCallback(currentPriors, callback, querySet) {
  if (!currentPriors.timestampWrites) {
    return {
      ...currentPriors,
      performanceCallback: callback,
      timestampWrites: {
        querySet,
        beginningOfPassWriteIndex: 0,
        endOfPassWriteIndex: 1
      }
    };
  }
  return {
    ...currentPriors,
    performanceCallback: callback
  };
}
function createWithTimestampWrites(currentPriors, options, root) {
  if (!root.enabledFeatures.has("timestamp-query")) {
    throw new Error(
      'Timestamp writes require the "timestamp-query" feature to be enabled on GPU device.'
    );
  }
  const timestampWrites = {
    querySet: options.querySet
  };
  if (options.beginningOfPassWriteIndex !== void 0) {
    timestampWrites.beginningOfPassWriteIndex = options.beginningOfPassWriteIndex;
  }
  if (options.endOfPassWriteIndex !== void 0) {
    timestampWrites.endOfPassWriteIndex = options.endOfPassWriteIndex;
  }
  return {
    ...currentPriors,
    timestampWrites
  };
}
var pendingTimestampReads = /* @__PURE__ */ new WeakMap();
async function readTimestamps(querySet, registrations) {
  if (!querySet.available) {
    return;
  }
  let result;
  try {
    result = await querySet.read();
  } catch {
    return;
  }
  for (const { priors, callback } of registrations) {
    const start = result[priors.timestampWrites?.beginningOfPassWriteIndex ?? 0];
    const end = result[priors.timestampWrites?.endOfPassWriteIndex ?? 1];
    if (start === void 0 || end === void 0) {
      throw new Error("QuerySet did not return valid timestamps.");
    }
    try {
      await callback(start, end);
    } catch (err) {
      console.error(
        "An error was thrown from a performance callback (withPerformanceCallback). Errors thrown here cannot be caught by the caller, so handle them within the callback itself.",
        err
      );
    }
  }
}
function queueTimestampResolve(encoder, priors) {
  const querySet = priors.timestampWrites?.querySet;
  const callback = priors.performanceCallback;
  if (!querySet) {
    throw new Error("Cannot dispatch workgroups with performance callback without a query set.");
  }
  if (!isQuerySet(querySet)) {
    throw new Error(
      "Performance callback with raw GPUQuerySet is not supported. Use TgpuQuerySet instead."
    );
  }
  const internals = encoder[$internal];
  if (internals.adopted) {
    return false;
  }
  const { root } = internals;
  internals.beforeFinish.set(querySet, (rawEncoder) => {
    rawEncoder.resolveQuerySet(
      root.unwrap(querySet),
      0,
      querySet.count,
      querySet[$internal].resolveBuffer,
      0
    );
  });
  let byQuerySet = pendingTimestampReads.get(encoder);
  if (!byQuerySet) {
    byQuerySet = /* @__PURE__ */ new Map();
    pendingTimestampReads.set(encoder, byQuerySet);
  }
  let registrations = byQuerySet.get(querySet);
  if (!registrations) {
    const regs = [];
    registrations = regs;
    byQuerySet.set(querySet, regs);
    internals.afterSubmit.set(querySet, () => {
      byQuerySet.delete(querySet);
      void readTimestamps(querySet, regs);
    });
  }
  if (registrations.some((reg) => reg.priors === priors)) {
    logger.warnOnce(
      "suspicious",
      querySet,
      "repeated-timed-execution",
      "Repeated executions of a timed pipeline within one command encoder write to the same query set indices, so the performance callback reports only the last execution."
    );
  } else {
    registrations.push({ priors, callback });
  }
  return true;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/drawState.ts
var RenderDrawState = class {
  bindGroups = /* @__PURE__ */ new Map();
  vertexBuffers = /* @__PURE__ */ new Map();
  immediates = new ImmediatePassState();
  currentPipeline;
  indexBuffer;
  stencilReference;
  /** What the raw pass holds, starting at the WebGPU default; survives executeBundles */
  appliedStencilReference = 0;
  version = 0;
  /** Raw access via `root.unwrap(pass)` can mutate state invisibly, disabling deduplication */
  rawAccessed = false;
};
var ComputeDrawState = class {
  bindGroups = /* @__PURE__ */ new Map();
  immediates = new ImmediatePassState();
  currentPipeline;
  version = 0;
  rawAccessed = false;
};
function recordBindGroup(state, first, bindGroup) {
  if (isBindGroup(first)) {
    state.bindGroups.set(first.layout, first);
  } else {
    state.bindGroups.set(first, bindGroup);
  }
  state.version++;
}
function selectPipeline(state, pipeline) {
  if (state.currentPipeline !== pipeline) {
    state.currentPipeline = pipeline;
    state.version++;
  }
}
function applyIndexBuffer(encoder, root, entry) {
  const { buffer: buffer2, indexFormat, offsetBytes, sizeBytes } = entry;
  if (isBuffer(buffer2)) {
    encoder.setIndexBuffer(root.unwrap(buffer2), indexFormat, offsetBytes, sizeBytes);
  } else {
    encoder.setIndexBuffer(buffer2, indexFormat, offsetBytes, sizeBytes);
  }
}
function applyBindGroups(encoder, root, usedBindGroupLayouts, catchall, resolveBindGroup) {
  const missingBindGroups = new Set(usedBindGroupLayouts);
  usedBindGroupLayouts.forEach((layout, idx) => {
    if (catchall && idx === catchall[0]) {
      encoder.setBindGroup(idx, root.unwrap(catchall[1]));
      missingBindGroups.delete(layout);
    } else {
      const bindGroup = resolveBindGroup(layout);
      if (bindGroup !== void 0) {
        missingBindGroups.delete(layout);
        if (isBindGroup(bindGroup)) {
          encoder.setBindGroup(idx, root.unwrap(bindGroup));
        } else {
          encoder.setBindGroup(idx, bindGroup);
        }
      }
    }
  });
  if (missingBindGroups.size > 0) {
    throw new MissingBindGroupsError(missingBindGroups);
  }
}
function applyVertexBuffers(encoder, root, usedVertexLayouts, resolveVertexBuffer) {
  const missingVertexLayouts = /* @__PURE__ */ new Set();
  usedVertexLayouts.forEach((vertexLayout2, idx) => {
    const entry = resolveVertexBuffer(vertexLayout2);
    if (!entry || !entry.buffer) {
      missingVertexLayouts.add(vertexLayout2);
    } else if (isBuffer(entry.buffer)) {
      encoder.setVertexBuffer(idx, root.unwrap(entry.buffer), entry.offset, entry.size);
    } else {
      encoder.setVertexBuffer(idx, entry.buffer, entry.offset, entry.size);
    }
  });
  if (missingVertexLayouts.size > 0) {
    throw new MissingVertexBuffersError(missingVertexLayouts);
  }
}
function applyRenderPipelineState(encoder, root, pipeline, passState) {
  const { core, priors } = pipeline[$internal];
  const memo = core.unwrap();
  encoder.setPipeline(memo.pipeline);
  applyBindGroups(
    encoder,
    root,
    memo.usedBindGroupLayouts,
    memo.catchall,
    (layout) => passState.bindGroups.get(layout) ?? priors.bindGroupLayoutMap?.get(layout)
  );
  applyVertexBuffers(encoder, root, memo.usedVertexLayouts, (vertexLayout2) => {
    const passEntry = passState.vertexBuffers.get(vertexLayout2);
    if (passEntry !== void 0) {
      return passEntry;
    }
    const buffer2 = priors.vertexLayoutMap?.get(vertexLayout2);
    return buffer2 !== void 0 ? { buffer: buffer2 } : void 0;
  });
  const indexBuffer = passState.indexBuffer ?? priors.indexBuffer;
  if (indexBuffer !== void 0) {
    applyIndexBuffer(encoder, root, indexBuffer);
  }
  if (typeof encoder.setStencilReference === "function") {
    const stencilReference = passState.stencilReference ?? priors.stencilReference ?? 0;
    const dirty = passState.rawAccessed || stencilReference !== passState.appliedStencilReference;
    if (dirty) {
      encoder.setStencilReference(stencilReference);
      passState.appliedStencilReference = stencilReference;
    }
  }
}
function applyComputePipelineState(encoder, root, pipeline, passState) {
  const { core, priors } = pipeline[$internal];
  const memo = core.unwrap();
  encoder.setPipeline(memo.pipeline);
  applyBindGroups(
    encoder,
    root,
    memo.usedBindGroupLayouts,
    memo.catchall,
    (layout) => passState.bindGroups.get(layout) ?? priors.bindGroupLayoutMap?.get(layout)
  );
}
function requireIndexBuffer(indexBuffer) {
  if (!indexBuffer) {
    throw new Error(
      "No index buffer is set. Call pipeline.withIndexBuffer or pass.setIndexBuffer before drawing indexed geometry."
    );
  }
}
function warnAboutUnreachableSubmission(core, what) {
  logger.warnOnce(
    "suspicious",
    core,
    what,
    `${what} is ignored when recording into a raw GPUCommandEncoder, since there is no submission to report after. Use root.createCommandEncoder() instead.`
  );
}
function queueLogDrain(encoder, logResources) {
  if (!encoder || encoder[$internal].adopted) {
    return false;
  }
  encoder[$internal].afterSubmit.set(logResources, () => logDataFromGPU(logResources));
  return true;
}
function finalizeOwnEncoder(encoder, core, logResources, priors) {
  if (logResources && !queueLogDrain(encoder, logResources)) {
    warnAboutUnreachableSubmission(core, "Shader console.log output");
  }
  if (priors.performanceCallback && !queueTimestampResolve(encoder, priors)) {
    warnAboutUnreachableSubmission(core, "The performance callback");
  }
  if (priors.encoder === void 0) {
    encoder.submit();
  }
}
var PassKindWording = {
  render: {
    into: "drawing into a render pass",
    intoRaw: "drawing into a raw render pass",
    begin: "beginRenderPass"
  },
  compute: {
    into: "dispatching into a compute pass",
    intoRaw: "dispatching into a raw compute pass",
    begin: "beginComputePass"
  }
};
function reportIgnoredPriors(core, owner, hasTimestampWrites, logResources, passKind, hasAttachments = false) {
  const wording = PassKindWording[passKind];
  if (hasAttachments) {
    logger.warnOnce(
      "suspicious",
      core,
      "attachments",
      `Pipeline-level attachments are ignored when ${wording.into}. Pass \`colorAttachments\` and \`depthStencilAttachment\` to encoder.${wording.begin} instead.`
    );
  }
  if (hasTimestampWrites) {
    logger.warnOnce(
      "suspicious",
      core,
      "timestampWrites",
      `Pipeline-level timestamp writes are ignored when ${wording.into}. Pass \`timestampWrites\` to encoder.${wording.begin} instead.`
    );
  }
  if (logResources && !queueLogDrain(owner, logResources)) {
    logger.warnOnce(
      "suspicious",
      core,
      "logs",
      `Shader console.log output is ignored when ${wording.intoRaw} encoder, since there is no submission to read it back after.`
    );
  }
}
function emitRenderDraw(root, passInternals, pipeline, usesIndexBuffer, emit, ownsPass = false) {
  const { state, rawPass } = passInternals;
  const { core, priors } = pipeline[$internal];
  selectPipeline(state, pipeline);
  if (usesIndexBuffer) {
    requireIndexBuffer(state.indexBuffer ?? priors.indexBuffer);
  }
  const memo = core.unwrap();
  if (!ownsPass) {
    reportIgnoredPriors(
      core,
      passInternals.owner,
      !!priors.timestampWrites,
      memo.logResources,
      "render",
      !!priors.colorAttachment || !!priors.depthStencilAttachment
    );
  }
  if (state.rawAccessed || passInternals.appliedVersion !== state.version) {
    applyRenderPipelineState(rawPass, root, pipeline, state);
    passInternals.appliedVersion = state.version;
  }
  if (memo.usedImmediate !== void 0) {
    state.immediates.write(rawPass, memo.usedImmediate, priors.immediatesMap, !state.rawAccessed);
  }
  emit(rawPass);
}
function emitComputeDispatch(root, passInternals, pipeline, emit, ownsPass = false) {
  const { state, rawPass } = passInternals;
  const { core, priors } = pipeline[$internal];
  selectPipeline(state, pipeline);
  const memo = core.unwrap();
  if (!ownsPass) {
    reportIgnoredPriors(
      core,
      passInternals.owner,
      !!priors.timestampWrites,
      memo.logResources,
      "compute"
    );
  }
  if (state.rawAccessed || passInternals.appliedVersion !== state.version) {
    applyComputePipelineState(rawPass, root, pipeline, state);
    passInternals.appliedVersion = state.version;
  }
  if (memo.usedImmediate !== void 0) {
    state.immediates.write(rawPass, memo.usedImmediate, priors.immediatesMap, !state.rawAccessed);
  }
  emit(rawPass);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/memo.ts
var WeakMemo = class {
  #map = /* @__PURE__ */ new WeakMap();
  #make;
  constructor(make) {
    this.#make = make;
  }
  getOrMake(key, ...args) {
    if (this.#map.has(key)) {
      return this.#map.get(key);
    }
    const value = this.#make(key, ...args);
    this.#map.set(key, value);
    return value;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/typeGuards.ts
function isComputePipeline(value) {
  const maybe = value;
  return maybe?.resourceType === "compute-pipeline" && isMarkedInternal(maybe);
}
function isRenderPipeline(value) {
  const maybe = value;
  return maybe?.resourceType === "render-pipeline" && isMarkedInternal(maybe);
}
function isPipeline(value) {
  return isRenderPipeline(value) || isComputePipeline(value);
}
function isTgpuCommandEncoder(value) {
  const maybe = value;
  return maybe?.resourceType === "command-encoder" && isMarkedInternal(maybe);
}
function isTgpuRenderCommands(value) {
  const maybe = value;
  return (maybe?.resourceType === "render-pass" || maybe?.resourceType === "render-bundle-encoder") && isMarkedInternal(maybe);
}
function isTgpuComputePass(value) {
  const maybe = value;
  return maybe?.resourceType === "compute-pass" && isMarkedInternal(maybe);
}
function isGPUCanvasContext(value) {
  return typeof value?.getCurrentTexture === "function";
}
function isGPUCommandEncoder(value) {
  const maybe = value;
  return !isMarkedInternal(maybe) && typeof maybe?.beginRenderPass === "function" && typeof maybe?.beginComputePass === "function";
}
function isGPUComputePassEncoder(value) {
  const maybe = value;
  return !isMarkedInternal(maybe) && typeof maybe?.dispatchWorkgroups === "function" && maybe?.beginRenderPass === void 0;
}
function isGPURenderPassEncoder(value) {
  const maybe = value;
  return !isMarkedInternal(maybe) && typeof maybe?.executeBundles === "function" && typeof maybe?.draw === "function";
}
function isGPURenderBundleEncoder(value) {
  const maybe = value;
  return !isMarkedInternal(maybe) && typeof maybe?.draw === "function" && typeof maybe?.finish === "function" && maybe?.executeBundles === void 0 && maybe?.beginRenderPass === void 0 && maybe?.dispatchWorkgroups === void 0;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/commandEncoder/attachments.ts
var defaultAttachmentViews = new WeakMemo((texture) => texture.createView());
function unwrapAttachmentView(root, view) {
  if (isTexture(view)) {
    return defaultAttachmentViews.getOrMake(root.unwrap(view));
  }
  if (isTextureView(view)) {
    return root.unwrap(view);
  }
  if (isGPUCanvasContext(view)) {
    return defaultAttachmentViews.getOrMake(view.getCurrentTexture());
  }
  return view;
}
function unwrapTimestampWrites(root, timestampWrites) {
  const { querySet, beginningOfPassWriteIndex, endOfPassWriteIndex } = timestampWrites;
  const result = {
    querySet: isQuerySet(querySet) ? root.unwrap(querySet) : querySet
  };
  if (beginningOfPassWriteIndex !== void 0) {
    result.beginningOfPassWriteIndex = beginningOfPassWriteIndex;
  }
  if (endOfPassWriteIndex !== void 0) {
    result.endOfPassWriteIndex = endOfPassWriteIndex;
  }
  return result;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/commandEncoder/computePass.ts
function INTERNAL_beginComputePass(encoder, descriptor) {
  const { rawEncoder, root } = encoder[$internal];
  const rawDescriptor = {};
  if (descriptor?.label !== void 0) {
    rawDescriptor.label = descriptor.label;
  }
  if (descriptor?.timestampWrites !== void 0) {
    rawDescriptor.timestampWrites = unwrapTimestampWrites(root, descriptor.timestampWrites);
  }
  return new TgpuComputePassImpl(root, rawEncoder.beginComputePass(rawDescriptor), encoder);
}
function INTERNAL_adoptComputePass(root, rawPass) {
  const adopted = new TgpuComputePassImpl(root, rawPass, void 0);
  adopted[$internal].state.rawAccessed = true;
  return adopted;
}
var TgpuComputePassImpl = class {
  [$internal];
  resourceType = "compute-pass";
  #root;
  constructor(root, rawPass, owner) {
    this.#root = root;
    this[$internal] = {
      rawPass,
      state: new ComputeDrawState(),
      owner,
      appliedVersion: void 0
    };
  }
  #emit(emit) {
    const internals = this[$internal];
    const pipeline = internals.state.currentPipeline;
    if (!pipeline) {
      throw new Error("Cannot dispatch without a call to pass.setPipeline");
    }
    emitComputeDispatch(this.#root, internals, pipeline, emit);
  }
  setPipeline(pipeline) {
    selectPipeline(this[$internal].state, pipeline);
  }
  setBindGroup(first, bindGroup) {
    recordBindGroup(this[$internal].state, first, bindGroup);
  }
  setImmediates(immediate, value) {
    this[$internal].state.immediates.set(immediate, value);
  }
  dispatchWorkgroups(x, y, z) {
    this.#emit((rawPass) => rawPass.dispatchWorkgroups(x, y, z));
  }
  dispatchWorkgroupsIndirect(indirectBuffer, start) {
    const rawBuffer = isGPUBuffer(indirectBuffer) ? indirectBuffer : indirectBuffer.buffer;
    const offset = resolveIndirectOffset(
      indirectBuffer,
      start,
      DISPATCH_INDIRECT_SIZE,
      "dispatchWorkgroupsIndirect"
    );
    this.#emit((rawPass) => rawPass.dispatchWorkgroupsIndirect(rawBuffer, offset));
  }
  end() {
    this[$internal].rawPass.end();
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/commandEncoder/renderPass.ts
function attachmentAspects(view) {
  let format;
  let aspect = "all";
  if (isTexture(view)) {
    format = view.props.format;
  } else if (isTextureView(view)) {
    format = view[$internal].format;
    aspect = view[$internal].aspect ?? "all";
  }
  if (format === void 0) {
    return void 0;
  }
  return {
    hasDepth: format.includes("depth") && aspect !== "stencil-only",
    hasStencil: format.includes("stencil") && aspect !== "depth-only"
  };
}
function withDepthStencilDefaults(attachment, view) {
  const rawAttachment = { ...attachment, view };
  const aspects = attachmentAspects(attachment.view);
  if (aspects === void 0) {
    const hasExplicitOps = attachment.depthLoadOp !== void 0 || attachment.depthStoreOp !== void 0 || attachment.stencilLoadOp !== void 0 || attachment.stencilStoreOp !== void 0;
    if (hasExplicitOps) {
      return rawAttachment;
    }
  }
  const { hasDepth, hasStencil } = aspects ?? { hasDepth: true, hasStencil: false };
  if (hasDepth && !attachment.depthReadOnly) {
    rawAttachment.depthLoadOp ??= "clear";
    rawAttachment.depthStoreOp ??= "store";
    rawAttachment.depthClearValue ??= 1;
  }
  if (hasStencil && !attachment.stencilReadOnly) {
    rawAttachment.stencilLoadOp ??= "clear";
    rawAttachment.stencilStoreOp ??= "store";
  }
  return rawAttachment;
}
function INTERNAL_beginRenderPass(encoder, descriptor) {
  const { rawEncoder, root } = encoder[$internal];
  const colorAttachments = descriptor.colorAttachments === void 0 ? [] : Array.isArray(descriptor.colorAttachments) ? descriptor.colorAttachments : [descriptor.colorAttachments];
  const rawDescriptor = {
    colorAttachments: colorAttachments.map((attachment) => {
      if (attachment === null) {
        return null;
      }
      const rawAttachment = {
        ...attachment,
        loadOp: attachment.loadOp ?? "clear",
        storeOp: attachment.storeOp ?? "store",
        view: unwrapAttachmentView(root, attachment.view)
      };
      if (attachment.resolveTarget !== void 0) {
        rawAttachment.resolveTarget = unwrapAttachmentView(root, attachment.resolveTarget);
      }
      return rawAttachment;
    })
  };
  if (descriptor.label !== void 0) {
    rawDescriptor.label = descriptor.label;
  }
  if (descriptor.depthStencilAttachment !== void 0) {
    rawDescriptor.depthStencilAttachment = withDepthStencilDefaults(
      descriptor.depthStencilAttachment,
      unwrapAttachmentView(root, descriptor.depthStencilAttachment.view)
    );
  }
  if (descriptor.occlusionQuerySet !== void 0) {
    rawDescriptor.occlusionQuerySet = isQuerySet(descriptor.occlusionQuerySet) ? root.unwrap(descriptor.occlusionQuerySet) : descriptor.occlusionQuerySet;
  }
  if (descriptor.timestampWrites !== void 0) {
    rawDescriptor.timestampWrites = unwrapTimestampWrites(root, descriptor.timestampWrites);
  }
  if (descriptor.maxDrawCount !== void 0) {
    rawDescriptor.maxDrawCount = descriptor.maxDrawCount;
  }
  return new TgpuRenderPassImpl(root, rawEncoder.beginRenderPass(rawDescriptor), encoder);
}
function INTERNAL_createRenderBundleEncoder(root, descriptor) {
  return new TgpuRenderBundleEncoderImpl(
    root,
    root.device.createRenderBundleEncoder(descriptor),
    void 0
  );
}
function INTERNAL_adoptRenderCommands(root, rawPass) {
  const adopted = typeof rawPass.executeBundles === "function" ? new TgpuRenderPassImpl(root, rawPass, void 0) : new TgpuRenderCommandsImpl(root, rawPass, void 0);
  adopted[$internal].state.rawAccessed = true;
  return adopted;
}
var TgpuRenderCommandsImpl = class {
  [$internal];
  resourceType = "render-bundle-encoder";
  #root;
  constructor(root, rawPass, owner) {
    this.#root = root;
    this[$internal] = {
      rawPass,
      state: new RenderDrawState(),
      owner,
      appliedVersion: void 0
    };
  }
  #emit(usesIndexBuffer, emit) {
    const internals = this[$internal];
    const pipeline = internals.state.currentPipeline;
    if (!pipeline) {
      throw new Error("Cannot draw without a call to pass.setPipeline");
    }
    emitRenderDraw(this.#root, internals, pipeline, usesIndexBuffer, emit);
  }
  setPipeline(pipeline) {
    selectPipeline(this[$internal].state, pipeline);
  }
  setBindGroup(first, bindGroup) {
    recordBindGroup(this[$internal].state, first, bindGroup);
  }
  setVertexBuffer(vertexLayout2, buffer2, offset, size2) {
    const { state } = this[$internal];
    state.vertexBuffers.set(vertexLayout2, { buffer: buffer2, offset, size: size2 });
    state.version++;
  }
  setIndexBuffer(buffer2, indexFormat, offset, size2) {
    const { state } = this[$internal];
    state.indexBuffer = { buffer: buffer2, indexFormat, offsetBytes: offset, sizeBytes: size2 };
    state.version++;
  }
  setImmediates(immediate, value) {
    this[$internal].state.immediates.set(immediate, value);
  }
  draw(vertexCount, instanceCount, firstVertex, firstInstance) {
    this.#emit(
      false,
      (rawPass) => rawPass.draw(vertexCount, instanceCount, firstVertex, firstInstance)
    );
  }
  drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance) {
    this.#emit(
      true,
      (rawPass) => rawPass.drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance)
    );
  }
  drawIndirect(indirectBuffer, indirectOffset) {
    const rawBuffer = isGPUBuffer(indirectBuffer) ? indirectBuffer : indirectBuffer.buffer;
    const offset = resolveIndirectOffset(
      indirectBuffer,
      indirectOffset,
      DRAW_INDIRECT_SIZE,
      "drawIndirect"
    );
    this.#emit(false, (rawPass) => rawPass.drawIndirect(rawBuffer, offset));
  }
  drawIndexedIndirect(indirectBuffer, indirectOffset) {
    const rawBuffer = isGPUBuffer(indirectBuffer) ? indirectBuffer : indirectBuffer.buffer;
    const offset = resolveIndirectOffset(
      indirectBuffer,
      indirectOffset,
      DRAW_INDEXED_INDIRECT_SIZE,
      "drawIndexedIndirect"
    );
    this.#emit(true, (rawPass) => rawPass.drawIndexedIndirect(rawBuffer, offset));
  }
};
var TgpuRenderBundleEncoderImpl = class extends TgpuRenderCommandsImpl {
  resourceType = "render-bundle-encoder";
  finish(descriptor) {
    return this[$internal].rawPass.finish(descriptor);
  }
};
var TgpuRenderPassImpl = class extends TgpuRenderCommandsImpl {
  resourceType = "render-pass";
  setViewport(x, y, width, height, minDepth, maxDepth) {
    this[$internal].rawPass.setViewport(x, y, width, height, minDepth, maxDepth);
  }
  setScissorRect(x, y, width, height) {
    this[$internal].rawPass.setScissorRect(x, y, width, height);
  }
  setBlendConstant(color) {
    this[$internal].rawPass.setBlendConstant(color);
  }
  setStencilReference(reference) {
    const { state } = this[$internal];
    state.stencilReference = reference;
    state.version++;
  }
  beginOcclusionQuery(queryIndex) {
    this[$internal].rawPass.beginOcclusionQuery(queryIndex);
  }
  endOcclusionQuery() {
    this[$internal].rawPass.endOcclusionQuery();
  }
  executeBundles(bundles) {
    const internals = this[$internal];
    internals.rawPass.executeBundles(bundles);
    internals.appliedVersion = void 0;
    internals.state.immediates.invalidate();
  }
  end() {
    this[$internal].rawPass.end();
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/commandEncoder/commandEncoder.ts
function INTERNAL_createCommandEncoder(root, descriptor) {
  return new TgpuCommandEncoderImpl(root, root.device.createCommandEncoder(descriptor), false);
}
function INTERNAL_adoptCommandEncoder(root, rawEncoder) {
  return new TgpuCommandEncoderImpl(root, rawEncoder, true);
}
var TgpuCommandEncoderImpl = class {
  [$internal];
  resourceType = "command-encoder";
  constructor(root, rawEncoder, adopted) {
    this[$internal] = {
      rawEncoder,
      root,
      adopted,
      beforeFinish: /* @__PURE__ */ new Map(),
      afterSubmit: /* @__PURE__ */ new Map()
    };
  }
  beginRenderPass(descriptor) {
    return INTERNAL_beginRenderPass(this, descriptor);
  }
  beginComputePass(descriptor) {
    return INTERNAL_beginComputePass(this, descriptor);
  }
  #recordPendingCommands() {
    const { rawEncoder, beforeFinish } = this[$internal];
    for (const record of beforeFinish.values()) {
      record(rawEncoder);
    }
    beforeFinish.clear();
  }
  submit() {
    const { rawEncoder, root, afterSubmit } = this[$internal];
    this.#recordPendingCommands();
    root.device.queue.submit([rawEncoder.finish()]);
    for (const hook of afterSubmit.values()) {
      hook();
    }
    afterSubmit.clear();
  }
  finish(descriptor) {
    const { rawEncoder, root, afterSubmit } = this[$internal];
    this.#recordPendingCommands();
    if (afterSubmit.size > 0) {
      logger.warnOnce(
        "suspicious",
        root,
        "finishWithPendingWork",
        "Shader console.log output and performance callbacks do not fire for command buffers produced by encoder.finish(). Use encoder.submit() instead."
      );
    }
    return rawEncoder.finish(descriptor);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/wgslExtensions.ts
var wgslEnableExtensions = [
  "f16",
  "clip_distances",
  "dual_source_blending",
  "subgroups",
  "primitive_index"
];
var wgslEnableExtensionToFeatureName = {
  f16: "shader-f16",
  clip_distances: "clip-distances",
  dual_source_blending: "dual-source-blending",
  subgroups: "subgroups",
  primitive_index: "primitive-index"
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgsl/shellless.ts
var ShelllessRepository = class {
  cache = /* @__PURE__ */ new Map();
  get(fn2, argSnippets) {
    const meta = getFunctionMetadata(fn2);
    if (!meta) {
      return void 0;
    }
    if (!argSnippets && meta.ast.params.length > 0) {
      throw new Error(
        `Cannot resolve '${getName(
          fn2
        )}' directly, because it expects arguments. Either call it from another function, or wrap it in a shell`
      );
    }
    const argTypes = (argSnippets ?? []).map((s, index) => {
      if (s.dataType === UnknownData) {
        const snippetStr = stringifySnippet(s);
        const valueStr = String(s.value);
        const description = snippetStr === valueStr ? `'${snippetStr}'` : `'${snippetStr}' (${valueStr})`;
        throw new Error(
          `Passed illegal value ${description} as the #${index} argument to ${getName(fn2) ?? "<unnamed>"}(...)
Shellless functions can only accept arguments representing WGSL resources: constructible WGSL types, d.refs, samplers or texture views.
Remember, that arguments such as samplers, texture views, accessors, slots etc. should be dereferenced via '.$' first.`
        );
      }
      let type = concretize(s.dataType);
      if (isPtr(type) && type.implicit) {
        type = type.inner;
      }
      return type;
    });
    let cache = this.cache.get(fn2);
    if (cache) {
      const variant = cache.find(
        (v) => v.argTypes.length === argTypes.length && v.argTypes.every((t, i) => schemasEqualNominally(t, argTypes[i]))
      );
      if (variant) {
        return variant;
      }
    } else {
      cache = [];
      this.cache.set(fn2, cache);
    }
    const shellless = createShelllessImpl(argTypes, fn2);
    cache.push(shellless);
    return shellless;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/resolve/namespace.ts
var NamespaceImpl = class {
  [$internal];
  constructor(strategy) {
    this[$internal] = {
      strategy,
      takenGlobalIdentifiers: /* @__PURE__ */ new Set(),
      shelllessRepo: new ShelllessRepository(),
      memoizedResolves: /* @__PURE__ */ new WeakMap(),
      memoizedLazy: /* @__PURE__ */ new WeakMap()
    };
  }
};
function namespace(options) {
  const { names = "strict" } = options ?? {};
  return new NamespaceImpl(names);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/priors.ts
var TRANSFERABLE_PRIORS = /* @__PURE__ */ new Set([
  "bindGroupLayoutMap",
  "immediatesMap",
  "vertexLayoutMap",
  "indexBuffer",
  "stencilReference",
  "timestampWrites",
  "performanceCallback"
]);
function nonTransferablePriorsOf(priors) {
  return Object.keys(priors).filter(
    (key) => !TRANSFERABLE_PRIORS.has(key) && priors[key] !== void 0
  );
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/performanceTracker.ts
var PerformanceTrackerImpl = class {
  #resolveMeasure;
  #wgslSize;
  measureResolve(callback) {
    const resolveStart = performance.mark("typegpu:resolution:start");
    const result = callback();
    this.#resolveMeasure = performance.measure("typegpu:resolution", {
      start: resolveStart.name
    });
    this.#wgslSize = result.code.length;
    return result;
  }
  measureCompile(device) {
    void (async () => {
      const start = performance.mark("typegpu:compile-start");
      await device.queue.onSubmittedWorkDone();
      const compileMeasure = performance.measure("typegpu:compiled", {
        start: start.name
      });
      PERF?.record("resolution", {
        resolveDuration: this.#resolveMeasure?.duration,
        compileDuration: compileMeasure.duration,
        wgslSize: this.#wgslSize
      });
    })();
  }
};
var NullPerformanceTracker = class {
  measureResolve(callback) {
    return callback();
  }
  measureCompile() {
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/computePipeline.ts
function INTERNAL_createComputePipeline(root, slotBindings, descriptor) {
  return new TgpuComputePipelineImpl(new ComputePipelineCore(root, slotBindings, descriptor), {});
}
var TgpuComputePipelineImpl = class _TgpuComputePipelineImpl {
  [$internal];
  #unbound;
  [$soul];
  resourceType = "compute-pipeline";
  [$getNameForward];
  constructor(core, priors) {
    this[$soul] = {
      type: "compute-pipeline",
      device: core.root.device,
      raw: void 0,
      label: void 0
    };
    this[$internal] = {
      core,
      priors,
      root: core.root,
      materialize: () => {
        const soul = this[$soul];
        if (!soul.raw) {
          const memo = core.unwrap();
          soul.raw = memo.pipeline;
          soul.usedBindGroupLayouts = memo.usedBindGroupLayouts;
          soul.bindGroups = collectBindGroupPairs(
            memo.usedBindGroupLayouts,
            memo.catchall,
            priors.bindGroupLayoutMap
          );
          soul.usedImmediate = memo.usedImmediate;
          soul.immediates = [...priors.immediatesMap ?? []];
          soul.timestampWrites = priors.timestampWrites;
          soul.performanceCallback = priors.performanceCallback;
          soul.nonTransferablePriors = nonTransferablePriorsOf(priors);
        }
        return soul.raw;
      }
    };
    this[$getNameForward] = core;
  }
  [$resolve](ctx) {
    return ctx.resolve(this[$internal].core);
  }
  toString() {
    return `computePipeline:${getName(this) ?? "<unnamed>"}`;
  }
  #withPriors(patch) {
    const { core, priors } = this[$internal];
    return new _TgpuComputePipelineImpl(core, { ...priors, ...patch });
  }
  with(first, resource) {
    const internals = this[$internal];
    if (isTgpuComputePass(first)) {
      const bound = this.#withPriors({ pass: first, encoder: void 0 });
      bound.#unbound = this.#unbound ?? this;
      return bound;
    }
    if (isTgpuCommandEncoder(first)) {
      return this.#withPriors({ pass: void 0, encoder: first });
    }
    if (isGPUComputePassEncoder(first)) {
      return this.#withPriors({
        pass: INTERNAL_adoptComputePass(internals.root, first),
        encoder: void 0
      });
    }
    if (isGPUCommandEncoder(first)) {
      return this.#withPriors({
        pass: void 0,
        encoder: INTERNAL_adoptCommandEncoder(internals.root, first)
      });
    }
    if (isImmediateVar(first)) {
      return this.#withPriors({
        immediatesMap: new Map(internals.priors.immediatesMap).set(
          first,
          createImmediateSnapshot(first, resource)
        )
      });
    }
    if (isBindGroup(first) || isBindGroupLayout(first)) {
      const [layout, group] = isBindGroup(first) ? [first.layout, first] : [first, resource];
      return this.#withPriors({
        bindGroupLayoutMap: new Map([
          ...internals.priors.bindGroupLayoutMap ?? [],
          [layout, group]
        ])
      });
    }
    throw new Error("Unsupported value passed into .with()");
  }
  pipe(transform) {
    return transform(this);
  }
  withPerformanceCallback(callback) {
    const internals = this[$internal];
    if (internals.priors.timestampWrites) {
      return this.#withPriors({ performanceCallback: callback });
    }
    const querySet = internals.core.performanceCallbackQuerySet;
    if (!querySet) {
      logger.warn(
        "webgpu-feature-missing",
        "Performance callback cannot be used because the timestamp-query feature is not enabled on the root."
      );
      return this;
    }
    return this.#withPriors(createWithPerformanceCallback(internals.priors, callback, querySet));
  }
  withTimestampWrites(options) {
    const internals = this[$internal];
    return this.#withPriors(createWithTimestampWrites(internals.priors, options, internals.root));
  }
  dispatchWorkgroups(x, y, z) {
    this.#execute((pass) => pass.dispatchWorkgroups(x, y, z));
  }
  dispatchWorkgroupsIndirect(indirectBuffer, start) {
    const rawBuffer = isGPUBuffer(indirectBuffer) ? indirectBuffer : indirectBuffer.buffer;
    const offset = resolveIndirectOffset(
      indirectBuffer,
      start,
      DISPATCH_INDIRECT_SIZE,
      "dispatchWorkgroupsIndirect"
    );
    this.#execute((pass) => pass.dispatchWorkgroupsIndirect(rawBuffer, offset));
  }
  initAsync() {
    return this[$internal].core.initAsync();
  }
  initSync() {
    this[$internal].core.initSync();
  }
  #execute(dispatch) {
    const { core, priors, root } = this[$internal];
    if (priors.pass) {
      emitComputeDispatch(root, priors.pass[$internal], this.#unbound ?? this, dispatch);
      return;
    }
    const encoder = priors.encoder ?? INTERNAL_createCommandEncoder(root);
    const pass = encoder.beginComputePass({
      label: getName(core) ?? "<unnamed>",
      timestampWrites: priors.timestampWrites
    });
    emitComputeDispatch(
      root,
      pass[$internal],
      this,
      dispatch,
      /* ownsPass */
      true
    );
    pass.end();
    finalizeOwnEncoder(encoder, core, core.unwrap().logResources, priors);
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};
var ComputePipelineCore = class _ComputePipelineCore {
  [$internal] = true;
  root;
  #performanceTracker;
  #initAsyncPromise;
  #memo;
  #slotBindings;
  #descriptor;
  #performanceCallbackQuerySet;
  constructor(root, slotBindings, descriptor) {
    this.root = root;
    this.#slotBindings = slotBindings;
    this.#descriptor = descriptor;
    this.#performanceTracker = PERF?.enabled ? new PerformanceTrackerImpl() : new NullPerformanceTracker();
  }
  static precompiled(root, memo) {
    const core = new _ComputePipelineCore(root, [], void 0);
    core.#memo = memo;
    return core;
  }
  [$resolve](ctx) {
    const descriptor = this.#descriptor;
    if (!descriptor) {
      return snip(
        "",
        Void,
        /* origin */
        "runtime"
      );
    }
    return ctx.withSlots(this.#slotBindings, () => {
      ctx.resolve(descriptor.compute);
      return snip(
        "",
        Void,
        /* origin */
        "runtime"
      );
    });
  }
  toString() {
    return "computePipelineCore";
  }
  get performanceCallbackQuerySet() {
    if (!this.root.enabledFeatures.has("timestamp-query")) {
      return void 0;
    }
    return this.#performanceCallbackQuerySet ??= this.root.createQuerySet("timestamp", 2);
  }
  /**
   * @privateRemarks
   * This function cannot be a regular async function
   * because when called multiple times before the promise finishes,
   * we want it to return the same promise each time.
   */
  initAsync() {
    if (this.#memo !== void 0) {
      return Promise.resolve();
    }
    if (this.#initAsyncPromise === void 0) {
      const device = this.root.device;
      const { resolutionResult, module, immediateSize } = this.resolveAndCreateShaderModule();
      const { usedBindGroupLayouts, catchall, logResources, usedImmediate } = resolutionResult;
      this.#initAsyncPromise = device.createComputePipelineAsync({
        label: getName(this) ?? "<unnamed>",
        layout: device.createPipelineLayout({
          label: `${getName(this) ?? "<unnamed>"} - Pipeline Layout`,
          bindGroupLayouts: usedBindGroupLayouts.map((l) => this.root.unwrap(l)),
          immediateSize
        }),
        compute: { module }
      }).then((pipeline) => {
        this.#memo = { pipeline, usedBindGroupLayouts, catchall, logResources, usedImmediate };
        this.#performanceTracker.measureCompile(device);
      }).finally(() => {
        this.#initAsyncPromise = void 0;
      });
    }
    return this.#initAsyncPromise;
  }
  initSync() {
    if (this.#memo !== void 0) {
      return;
    }
    if (this.#initAsyncPromise !== void 0) {
      throw new Error("'pipeline.initAsync()' was called and is not yet resolved.");
    }
    const device = this.root.device;
    const { resolutionResult, module, immediateSize } = this.resolveAndCreateShaderModule();
    const { usedBindGroupLayouts, catchall, logResources, usedImmediate } = resolutionResult;
    this.#memo = {
      pipeline: device.createComputePipeline({
        label: getName(this) ?? "<unnamed>",
        layout: device.createPipelineLayout({
          label: `${getName(this) ?? "<unnamed>"} - Pipeline Layout`,
          bindGroupLayouts: usedBindGroupLayouts.map((l) => this.root.unwrap(l)),
          immediateSize
        }),
        compute: { module }
      }),
      usedBindGroupLayouts,
      catchall,
      logResources,
      usedImmediate
    };
    this.#performanceTracker.measureCompile(device);
  }
  unwrap() {
    this.initSync();
    return this.#memo;
  }
  resolveAndCreateShaderModule() {
    const device = this.root.device;
    const enableExtensions = wgslEnableExtensions.filter(
      (extension) => this.root.enabledFeatures.has(wgslEnableExtensionToFeatureName[extension])
    );
    const ns = namespace({ names: this.root.nameRegistrySetting });
    const resolutionResult = this.#performanceTracker.measureResolve(
      () => resolve(this, {
        namespace: ns,
        minify: this.root.minify,
        enableExtensions,
        shaderGenerator: this.root.shaderGeneratorClass ? new this.root.shaderGeneratorClass() : void 0,
        root: this.root
      })
    );
    const { code, usedBindGroupLayouts, catchall, usedImmediate } = resolutionResult;
    if (catchall !== void 0) {
      usedBindGroupLayouts[catchall[0]]?.$name(
        `${getName(this) ?? "<unnamed>"} - Automatic Bind Group & Layout`
      );
    }
    warnIfOverflow(usedBindGroupLayouts, device.limits);
    const immediateSize = usedImmediate ? validateImmediateUsage(usedImmediate, this.root) : 0;
    const module = device.createShaderModule({
      label: `${getName(this) ?? "<unnamed>"} - Shader`,
      code
    });
    return { resolutionResult, module, immediateSize };
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/builtin.ts
function defineBuiltin(dataType, value) {
  return attribute(dataType, {
    [$internal]: true,
    type: "@builtin",
    // oxlint-disable-next-line typescript/no-explicit-any -- it's fine
    params: [value]
  });
}
var builtin = {
  vertexIndex: defineBuiltin(u32, "vertex_index"),
  instanceIndex: defineBuiltin(u32, "instance_index"),
  clipDistances: defineBuiltin(arrayOf(u32, 8), "clip_distances"),
  position: defineBuiltin(vec4f, "position"),
  frontFacing: defineBuiltin(bool, "front_facing"),
  fragDepth: defineBuiltin(f32, "frag_depth"),
  primitiveIndex: defineBuiltin(u32, "primitive_index"),
  sampleIndex: defineBuiltin(u32, "sample_index"),
  sampleMask: defineBuiltin(u32, "sample_mask"),
  localInvocationId: defineBuiltin(vec3u, "local_invocation_id"),
  localInvocationIndex: defineBuiltin(u32, "local_invocation_index"),
  globalInvocationId: defineBuiltin(vec3u, "global_invocation_id"),
  globalInvocationIndex: defineBuiltin(
    u32,
    "global_invocation_index"
  ),
  workgroupId: defineBuiltin(vec3u, "workgroup_id"),
  workgroupIndex: defineBuiltin(u32, "workgroup_index"),
  numWorkgroups: defineBuiltin(vec3u, "num_workgroups"),
  subgroupInvocationId: defineBuiltin(u32, "subgroup_invocation_id"),
  subgroupSize: defineBuiltin(u32, "subgroup_size"),
  subgroupId: defineBuiltin(u32, "subgroup_id"),
  numSubgroups: defineBuiltin(u32, "num_subgroups")
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/autoIO.ts
var builtinVertexIn = {
  $vertexIndex: builtin.vertexIndex,
  $instanceIndex: builtin.instanceIndex
};
var builtinVertexOut = {
  $clipDistances: builtin.clipDistances,
  $position: builtin.position
};
var builtinFragmentIn = {
  $position: builtin.position,
  $frontFacing: builtin.frontFacing,
  $primitiveIndex: builtin.primitiveIndex,
  $sampleIndex: builtin.sampleIndex,
  $sampleMask: builtin.sampleMask,
  $subgroupInvocationId: builtin.subgroupInvocationId,
  $subgroupSize: builtin.subgroupSize
};
var builtinFragmentOut = {
  $fragDepth: builtin.fragDepth,
  $sampleMask: builtin.sampleMask
};
var AutoFragmentFn = class {
  #core;
  autoIn;
  autoOut;
  constructor(impl2, varyings, locations) {
    if (!getName(impl2)) {
      setName(impl2, "fragmentFn");
    }
    this.#core = createFnCore(impl2, "fragment");
    this.autoIn = new AutoStruct(
      { ...builtinFragmentIn, ...varyings },
      void 0,
      locations,
      /* autoInterpolateIntegers */
      true
    );
    setName(this.autoIn, "FragmentIn");
    this.autoOut = new AutoStruct(builtinFragmentOut, vec4f);
    setName(this.autoOut, "FragmentOut");
  }
  toString() {
    return "autoFragmentFn";
  }
  [$resolve](ctx) {
    return ctx.withSlots(
      [[shaderStageSlot, "fragment"]],
      () => this.#core.resolve(ctx, [this.autoIn], this.autoOut)
    );
  }
};
AutoFragmentFn.prototype[$internal] = true;
AutoFragmentFn.prototype.resourceType = "auto-fragment-fn";
var AutoVertexFn = class {
  #core;
  autoIn;
  autoOut;
  constructor(impl2, attribs, locations) {
    if (!getName(impl2)) {
      setName(impl2, "vertexFn");
    }
    this.#core = createFnCore(impl2, "vertex");
    this.autoIn = new AutoStruct({ ...builtinVertexIn, ...attribs }, void 0);
    setName(this.autoIn, "VertexIn");
    this.autoOut = new AutoStruct(
      builtinVertexOut,
      void 0,
      locations,
      /* autoInterpolateIntegers */
      true
    );
    setName(this.autoOut, "VertexOut");
  }
  toString() {
    return "autoVertexFn";
  }
  [$resolve](ctx) {
    return ctx.withSlots(
      [[shaderStageSlot, "vertex"]],
      () => this.#core.resolve(ctx, [this.autoIn], this.autoOut)
    );
  }
};
AutoVertexFn.prototype[$internal] = true;
AutoVertexFn.prototype.resourceType = "auto-vertex-fn";

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/vertexLayout/vertexLayout.ts
function vertexLayout(schemaForCount, stepMode = "vertex") {
  return new TgpuVertexLayoutImpl(schemaForCount, stepMode);
}
function isVertexLayout(value) {
  return value?.resourceType === "vertex-layout";
}
var defaultAttribEntry = /* @__PURE__ */ Symbol("defaultAttribEntry");
function dataToContainedAttribs(layout, data, offset, customLocationMap, key) {
  if (isDecorated(data) || isLooseDecorated(data)) {
    const customLocation = getCustomLocation(data);
    if (customLocation !== void 0) {
      customLocationMap[key ?? defaultAttribEntry] = customLocation;
    }
    return dataToContainedAttribs(layout, data.inner, offset, customLocationMap);
  }
  if (isWgslStruct(data) || isUnstruct(data)) {
    const offsets = offsetsForProps(data);
    return Object.fromEntries(
      Object.entries(data.propTypes).map(([key2, value]) => [
        key2,
        dataToContainedAttribs(
          layout,
          value,
          offset + offsets[key2].offset,
          customLocationMap,
          key2
        )
      ])
    );
  }
  if ("type" in data && typeof data.type === "string") {
    if (vertexFormats.includes(data.type)) {
      return {
        _layout: layout,
        // hidden property, used to determine which buffers to apply when executing the pipeline
        format: data.type,
        offset
        // oxlint-disable-next-line typescript/no-explicit-any -- too many type shenanigans
      };
    }
    const format = kindToDefaultFormatMap[data.type];
    if (format) {
      return {
        _layout: layout,
        // hidden property, used to determine which buffers to apply when executing the pipeline
        format,
        offset
        // oxlint-disable-next-line typescript/no-explicit-any -- too many type shenanigans
      };
    }
  }
  throw new Error(`Unsupported data used in vertex layout: ${String(data)}`);
}
var TgpuVertexLayoutImpl = class {
  [$internal] = true;
  [$soul];
  resourceType = "vertex-layout";
  stride;
  attrib;
  schemaForCount;
  #customLocationMap = {};
  constructor(schemaForCount, stepMode) {
    this.schemaForCount = schemaForCount;
    const arraySchema = schemaForCount(0);
    this[$soul] = {
      type: "vertex-layout",
      schema: arraySchema,
      stepMode,
      label: void 0
    };
    this.stride = strideOf(arraySchema);
    this.attrib = dataToContainedAttribs(this, arraySchema.elementType, 0, this.#customLocationMap);
  }
  get stepMode() {
    return this[$soul].stepMode;
  }
  get vertexLayout() {
    if (this.#customLocationMap[defaultAttribEntry] !== void 0) {
      if (typeof this.attrib.format !== "string" || typeof this.attrib.offset !== "number") {
        throw new Error("Single attribute vertex layouts must have a format and offset.");
      }
      return {
        arrayStride: this.stride,
        stepMode: this.stepMode,
        attributes: [
          {
            format: this.attrib.format,
            offset: this.attrib.offset,
            shaderLocation: this.#customLocationMap[defaultAttribEntry]
          }
        ]
      };
    }
    const allAttributesHaveCustomLocations = Object.keys(this.attrib).every(
      (key) => this.#customLocationMap[key] !== void 0
    );
    if (!allAttributesHaveCustomLocations) {
      throw new Error(
        "All attributes must have custom locations in order to unwrap a vertex layout."
      );
    }
    return {
      arrayStride: this.stride,
      stepMode: this.stepMode,
      attributes: Object.entries(this.attrib).map(([key, attrib]) => ({
        format: attrib.format,
        offset: attrib.offset,
        shaderLocation: this.#customLocationMap[key]
      }))
    };
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/connectAttachmentToShader.ts
function isColorAttachment(value) {
  return !!value?.view;
}
function connectAttachmentToShader(connectedTargets, attachment) {
  if (!connectedTargets) {
    return [];
  }
  return connectedTargets.map((target) => {
    if (!target) {
      return null;
    }
    if (target.key === void 0) {
      if (!isColorAttachment(attachment)) {
        throw new Error("Expected a single color attachment, not a record.");
      }
      return attachment;
    }
    const matching = attachment[target.key];
    if (!matching) {
      throw new Error(
        `A color attachment by the name of '${target.key}' was not provided to the shader.`
      );
    }
    return matching;
  });
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/connectTargetsToShader.ts
function connectTargetsToShader(fragmentOut, targets) {
  if (isVoid(fragmentOut) || isBuiltin(fragmentOut)) {
    return [];
  }
  const result = [];
  function putInResult(index, key, target) {
    while (index > result.length) {
      result.push(null);
    }
    result[index] = { key, target };
  }
  if (isWgslStruct(fragmentOut)) {
    const varyings = Object.entries(fragmentOut.propTypes).filter(([, value]) => !isBuiltin(value));
    for (const [key, outputValue] of varyings) {
      const matchingTarget = targets?.[key];
      const location2 = getCustomLocation(outputValue);
      invariant(location2 !== void 0, `'withLocations' failed or was not called.`);
      putInResult(location2, key, {
        ...matchingTarget,
        format: matchingTarget?.format ?? navigator.gpu.getPreferredCanvasFormat()
      });
    }
  } else {
    const singleTarget = targets;
    putInResult(getCustomLocation(fragmentOut) ?? 0, void 0, {
      ...singleTarget,
      format: singleTarget?.format ?? navigator.gpu.getPreferredCanvasFormat()
    });
  }
  return result;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/pipeline/renderPipeline.ts
function INTERNAL_createRenderPipeline(options) {
  return new TgpuRenderPipelineImpl(new RenderPipelineCore(options), {});
}
var TgpuRenderPipelineImpl = class _TgpuRenderPipelineImpl {
  [$internal];
  #unbound;
  [$soul];
  resourceType = "render-pipeline";
  [$getNameForward];
  constructor(core, priors) {
    this[$soul] = {
      type: "render-pipeline",
      device: core.options.root.device,
      raw: void 0,
      label: void 0
    };
    this[$internal] = {
      core,
      priors,
      root: core.options.root,
      materialize: () => {
        const soul = this[$soul];
        if (!soul.raw) {
          const memo = core.unwrap();
          soul.raw = memo.pipeline;
          soul.usedBindGroupLayouts = memo.usedBindGroupLayouts;
          soul.usedVertexLayouts = memo.usedVertexLayouts;
          soul.connectedTargets = memo.connectedTargets;
          soul.bindGroups = collectBindGroupPairs(
            memo.usedBindGroupLayouts,
            memo.catchall,
            priors.bindGroupLayoutMap
          );
          soul.usedImmediate = memo.usedImmediate;
          soul.immediates = [...priors.immediatesMap ?? []];
          soul.vertexBuffers = collectVertexBufferPairs(
            memo.usedVertexLayouts,
            priors.vertexLayoutMap
          );
          soul.indexBuffer = priors.indexBuffer;
          soul.stencilReference = priors.stencilReference;
          soul.timestampWrites = priors.timestampWrites;
          soul.performanceCallback = priors.performanceCallback;
          soul.nonTransferablePriors = nonTransferablePriorsOf(priors);
        }
        return soul.raw;
      }
    };
    this[$getNameForward] = core;
  }
  [$resolve](ctx) {
    return ctx.resolve(this[$internal].core);
  }
  toString() {
    return `renderPipeline:${getName(this) ?? "<unnamed>"}`;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
  #withPriors(patch) {
    const { core, priors } = this[$internal];
    return new _TgpuRenderPipelineImpl(core, { ...priors, ...patch });
  }
  with(first, resource) {
    const internals = this[$internal];
    if (isTgpuRenderCommands(first)) {
      const bound = this.#withPriors({ pass: first, encoder: void 0 });
      bound.#unbound = this.#unbound ?? this;
      return bound;
    }
    if (isTgpuCommandEncoder(first)) {
      return this.#withPriors({ pass: void 0, encoder: first });
    }
    if (isGPURenderPassEncoder(first) || isGPURenderBundleEncoder(first)) {
      return this.#withPriors({
        pass: INTERNAL_adoptRenderCommands(internals.root, first),
        encoder: void 0
      });
    }
    if (isGPUCommandEncoder(first)) {
      return this.#withPriors({
        pass: void 0,
        encoder: INTERNAL_adoptCommandEncoder(internals.root, first)
      });
    }
    if (isBindGroup(first) || isBindGroupLayout(first)) {
      const [layout, group] = isBindGroup(first) ? [first.layout, first] : [first, resource];
      return this.#withPriors({
        bindGroupLayoutMap: new Map([
          ...internals.priors.bindGroupLayoutMap ?? [],
          [layout, group]
        ])
      });
    }
    if (isVertexLayout(first)) {
      return this.#withPriors({
        vertexLayoutMap: new Map([
          ...internals.priors.vertexLayoutMap ?? [],
          [first, resource]
        ])
      });
    }
    if (isImmediateVar(first)) {
      return this.#withPriors({
        immediatesMap: new Map(internals.priors.immediatesMap).set(
          first,
          createImmediateSnapshot(first, resource)
        )
      });
    }
    throw new Error("Unsupported value passed into .with()");
  }
  pipe(transform) {
    return transform(this);
  }
  withPerformanceCallback(callback) {
    const internals = this[$internal];
    if (internals.priors.timestampWrites) {
      return this.#withPriors({ performanceCallback: callback });
    }
    const querySet = internals.core.performanceCallbackQuerySet;
    if (!querySet) {
      logger.warn(
        "webgpu-feature-missing",
        "Performance callback cannot be used because the timestamp-query feature is not enabled on the root."
      );
      return this;
    }
    return this.#withPriors(createWithPerformanceCallback(internals.priors, callback, querySet));
  }
  withTimestampWrites(options) {
    const internals = this[$internal];
    return this.#withPriors(createWithTimestampWrites(internals.priors, options, internals.root));
  }
  withColorAttachment(attachment) {
    return this.#withPriors({ colorAttachment: attachment });
  }
  withDepthStencilAttachment(attachment) {
    return this.#withPriors({ depthStencilAttachment: attachment });
  }
  withStencilReference(reference) {
    return this.#withPriors({ stencilReference: reference });
  }
  withIndexBuffer(buffer2, indexFormatOrOffset, offsetBytesOrSizeElements, sizeBytesOrUndefined) {
    if (isGPUBuffer(buffer2)) {
      if (typeof indexFormatOrOffset !== "string") {
        throw new Error("If a GPUBuffer is passed, indexFormat must be provided.");
      }
      return this.#withPriors({
        indexBuffer: {
          buffer: buffer2,
          indexFormat: indexFormatOrOffset,
          offsetBytes: offsetBytesOrSizeElements,
          sizeBytes: sizeBytesOrUndefined
        }
      });
    }
    const dataTypeToIndexFormat = {
      u32: "uint32",
      u16: "uint16"
    };
    const elementType = buffer2.dataType.elementType;
    return this.#withPriors({
      indexBuffer: {
        buffer: buffer2,
        indexFormat: dataTypeToIndexFormat[elementType.type],
        offsetBytes: indexFormatOrOffset !== void 0 ? indexFormatOrOffset * sizeOf(elementType) : void 0,
        sizeBytes: offsetBytesOrSizeElements !== void 0 ? offsetBytesOrSizeElements * sizeOf(elementType) : void 0
      }
    });
  }
  initAsync() {
    return this[$internal].core.initAsync();
  }
  initSync() {
    this[$internal].core.initSync();
  }
  get hasIndexBuffer() {
    return this[$internal].priors.indexBuffer !== void 0;
  }
  #ownPassDescriptor() {
    const { core, priors } = this[$internal];
    const { connectedTargets } = core.unwrap();
    return {
      label: getName(core) ?? "<unnamed>",
      colorAttachments: connectAttachmentToShader(connectedTargets, priors.colorAttachment ?? {}),
      depthStencilAttachment: priors.depthStencilAttachment,
      timestampWrites: priors.timestampWrites
    };
  }
  #execute(usesIndexBuffer, emit) {
    const { core, priors, root } = this[$internal];
    if (priors.pass) {
      emitRenderDraw(root, priors.pass[$internal], this.#unbound ?? this, usesIndexBuffer, emit);
      return;
    }
    if (usesIndexBuffer) {
      requireIndexBuffer(priors.indexBuffer);
    }
    const encoder = priors.encoder ?? INTERNAL_createCommandEncoder(root);
    const pass = encoder.beginRenderPass(this.#ownPassDescriptor());
    emitRenderDraw(
      root,
      pass[$internal],
      this,
      usesIndexBuffer,
      emit,
      /* ownsPass */
      true
    );
    pass.end();
    finalizeOwnEncoder(encoder, core, core.unwrap().logResources, priors);
  }
  draw(vertexCount, instanceCount, firstVertex, firstInstance) {
    this.#execute(
      false,
      (rawPass) => rawPass.draw(vertexCount, instanceCount, firstVertex, firstInstance)
    );
  }
  drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance) {
    this.#execute(
      true,
      (rawPass) => rawPass.drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance)
    );
  }
  drawIndirect(indirectBuffer, indirectOffset) {
    const rawBuffer = isGPUBuffer(indirectBuffer) ? indirectBuffer : indirectBuffer.buffer;
    const offset = resolveIndirectOffset(
      indirectBuffer,
      indirectOffset,
      DRAW_INDIRECT_SIZE,
      "drawIndirect"
    );
    this.#execute(false, (rawPass) => rawPass.drawIndirect(rawBuffer, offset));
  }
  drawIndexedIndirect(indirectBuffer, indirectOffset) {
    const rawBuffer = isGPUBuffer(indirectBuffer) ? indirectBuffer : indirectBuffer.buffer;
    const offset = resolveIndirectOffset(
      indirectBuffer,
      indirectOffset,
      DRAW_INDEXED_INDIRECT_SIZE,
      "drawIndexedIndirect"
    );
    this.#execute(true, (rawPass) => rawPass.drawIndexedIndirect(rawBuffer, offset));
  }
};
var RenderPipelineCore = class _RenderPipelineCore {
  [$internal] = true;
  options;
  #performanceTracker;
  #initAsyncPromise;
  #memo;
  #latestAutoVertexIn;
  #latestAutoFragmentOut;
  #performanceCallbackQuerySet;
  constructor(options) {
    this.options = options;
    this.#performanceTracker = PERF?.enabled ? new PerformanceTrackerImpl() : new NullPerformanceTracker();
  }
  static precompiled(root, memo) {
    const core = new _RenderPipelineCore({
      root,
      slotBindings: [],
      descriptor: void 0
    });
    core.#memo = memo;
    return core;
  }
  [$resolve](ctx) {
    const { slotBindings } = this.options;
    const { vertex, fragment, attribs = {} } = this.options.descriptor ?? {};
    if (!vertex) {
      return snip(
        "",
        Void,
        /* origin */
        "runtime"
      );
    }
    this.#latestAutoVertexIn = void 0;
    this.#latestAutoFragmentOut = void 0;
    const locations = matchUpVaryingLocations(
      vertex?.shell?.out,
      fragment?.shell?.in,
      getName(vertex) ?? "<unnamed>",
      getName(fragment) ?? "<unnamed>"
    );
    return ctx.withVaryingLocations(
      locations,
      () => ctx.withSlots(slotBindings, () => {
        let vertexOut;
        if (typeof vertex === "function") {
          const defaultAttribData = Object.fromEntries(
            Object.entries(attribs).map(([key, value]) => [
              key,
              formatToWGSLType[value.format]
            ])
          );
          const autoFn = new AutoVertexFn(vertex, defaultAttribData, locations);
          ctx.resolve(autoFn);
          this.#latestAutoVertexIn = autoFn.autoIn.completeStruct.propTypes;
          vertexOut = autoFn.autoOut.completeStruct;
        } else {
          vertexOut = ctx.resolve(vertex).dataType;
        }
        if (fragment) {
          if (typeof fragment === "function") {
            const varyings = Object.fromEntries(
              Object.entries(vertexOut.propTypes).filter(([, dataType]) => !isBuiltin(dataType))
            );
            const fragOut = ctx.resolve(new AutoFragmentFn(fragment, varyings, locations));
            this.#latestAutoFragmentOut = fragOut.dataType;
          } else {
            ctx.resolve(fragment);
          }
        }
        return snip(
          "",
          Void,
          /* origin */
          "runtime"
        );
      })
    );
  }
  toString() {
    return "renderPipelineCore";
  }
  get performanceCallbackQuerySet() {
    if (!this.options.root.enabledFeatures.has("timestamp-query")) {
      return void 0;
    }
    return this.#performanceCallbackQuerySet ??= this.options.root.createQuerySet("timestamp", 2);
  }
  initAsync() {
    if (this.#memo !== void 0) {
      return Promise.resolve();
    }
    if (this.#initAsyncPromise === void 0) {
      const device = this.options.root.device;
      const { resolutionResult, descriptor, connectedTargets, connectedAttribs } = this.resolveAndCreateShaderModule();
      const { usedBindGroupLayouts, catchall, logResources } = resolutionResult;
      this.#initAsyncPromise = device.createRenderPipelineAsync(descriptor).then((pipeline) => {
        this.#memo = {
          pipeline,
          usedBindGroupLayouts,
          catchall,
          logResources,
          usedVertexLayouts: connectedAttribs.usedVertexLayouts,
          connectedTargets,
          usedImmediate: resolutionResult.usedImmediate
        };
        this.#performanceTracker.measureCompile(device);
      }).finally(() => {
        this.#initAsyncPromise = void 0;
      });
    }
    return this.#initAsyncPromise;
  }
  initSync() {
    if (this.#memo !== void 0) {
      return;
    }
    if (this.#initAsyncPromise !== void 0) {
      throw new Error("'pipeline.initAsync()' was called and is not yet resolved.");
    }
    const device = this.options.root.device;
    const { resolutionResult, descriptor, connectedTargets, connectedAttribs } = this.resolveAndCreateShaderModule();
    const { usedBindGroupLayouts, catchall, logResources } = resolutionResult;
    this.#memo = {
      pipeline: device.createRenderPipeline(descriptor),
      usedBindGroupLayouts,
      catchall,
      logResources,
      usedVertexLayouts: connectedAttribs.usedVertexLayouts,
      connectedTargets,
      usedImmediate: resolutionResult.usedImmediate
    };
    this.#performanceTracker.measureCompile(device);
  }
  unwrap() {
    this.initSync();
    return this.#memo;
  }
  resolveAndCreateShaderModule() {
    const { root, descriptor: tgpuDescriptor } = this.options;
    if (!tgpuDescriptor) {
      throw new Error("Precompiled pipelines are never resolved again.");
    }
    const device = root.device;
    const enableExtensions = wgslEnableExtensions.filter(
      (extension) => root.enabledFeatures.has(wgslEnableExtensionToFeatureName[extension])
    );
    const ns = namespace({ names: root.nameRegistrySetting });
    const resolutionResult = this.#performanceTracker.measureResolve(
      () => resolve(this, {
        namespace: ns,
        minify: root.minify,
        enableExtensions,
        shaderGenerator: root.shaderGeneratorClass ? new root.shaderGeneratorClass() : void 0,
        root
      })
    );
    const { code, usedBindGroupLayouts, catchall, usedImmediate } = resolutionResult;
    if (catchall !== void 0) {
      usedBindGroupLayouts[catchall[0]]?.$name(
        `${getName(this) ?? "<unnamed>"} - Automatic Bind Group & Layout`
      );
    }
    warnIfOverflow(usedBindGroupLayouts, device.limits);
    const immediateSize = usedImmediate ? validateImmediateUsage(usedImmediate, root) : 0;
    const module = device.createShaderModule({
      label: `${getName(this) ?? "<unnamed>"} - Shader`,
      code
    });
    const { vertex, fragment, attribs = {}, targets } = tgpuDescriptor;
    const connectedAttribs = connectAttributesToShader(
      vertex?.shell?.in ?? this.#latestAutoVertexIn ?? {},
      attribs
    );
    const fragmentOut = fragment?.shell?.returnType ?? this.#latestAutoFragmentOut;
    const connectedTargets = fragmentOut ? connectTargetsToShader(fragmentOut, targets) : [];
    const descriptor = {
      layout: device.createPipelineLayout({
        label: `${getName(this) ?? "<unnamed>"} - Pipeline Layout`,
        bindGroupLayouts: usedBindGroupLayouts.map((l) => root.unwrap(l)),
        immediateSize
      }),
      vertex: {
        module,
        buffers: connectedAttribs.bufferDefinitions
      }
    };
    const label = getName(this);
    if (label !== void 0) {
      descriptor.label = label;
    }
    if (tgpuDescriptor.fragment) {
      descriptor.fragment = {
        module,
        targets: connectedTargets.map((target) => target ? target.target : null)
      };
    }
    if (tgpuDescriptor.primitive) {
      if (isWgslData(tgpuDescriptor.primitive.stripIndexFormat)) {
        descriptor.primitive = {
          ...tgpuDescriptor.primitive,
          stripIndexFormat: {
            u32: "uint32",
            u16: "uint16"
          }[tgpuDescriptor.primitive.stripIndexFormat.type]
        };
      } else {
        descriptor.primitive = tgpuDescriptor.primitive;
      }
    }
    if (tgpuDescriptor.depthStencil) {
      descriptor.depthStencil = tgpuDescriptor.depthStencil;
    }
    if (tgpuDescriptor.multisample) {
      descriptor.multisample = tgpuDescriptor.multisample;
    }
    return { resolutionResult, descriptor, connectedTargets, connectedAttribs };
  }
};
function matchUpVaryingLocations(vertexOut = {}, fragmentIn = {}, vertexFnName, fragmentFnName) {
  const locations = {};
  const usedLocations = /* @__PURE__ */ new Set();
  function saveLocation(key, location2) {
    locations[key] = location2;
    usedLocations.add(location2);
  }
  for (const [key, value] of Object.entries(vertexOut)) {
    const customLocation = getCustomLocation(value);
    if (customLocation !== void 0) {
      saveLocation(key, customLocation);
    }
  }
  for (const [key, value] of Object.entries(fragmentIn)) {
    const customLocation = getCustomLocation(value);
    if (customLocation === void 0) {
      continue;
    }
    if (locations[key] === void 0) {
      saveLocation(key, customLocation);
    } else if (locations[key] !== customLocation) {
      throw new Error(
        `Mismatched location between vertexFn (${vertexFnName}) output (${locations[key]}) and fragmentFn (${fragmentFnName}) input (${customLocation}) for the key "${key}".`
      );
    }
  }
  let nextLocation = 0;
  for (const [key, value] of [...Object.entries(vertexOut), ...Object.entries(fragmentIn)]) {
    if (isBuiltin(value) || locations[key] !== void 0) {
      continue;
    }
    while (usedLocations.has(nextLocation)) {
      nextLocation++;
    }
    saveLocation(key, nextLocation);
  }
  return locations;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/tgpuComputeFn.ts
function computeFn(options) {
  const shell = {
    argTypes: Object.values(options.in ?? {}),
    returnType: Void,
    workgroupSize: options.workgroupSize,
    entryPoint: "compute"
  };
  const entryInput = separateBuiltins(options.in ?? {});
  const call = (arg, ...values) => createComputeFn(shell, options.workgroupSize, stripTemplate(arg, ...values), entryInput);
  return Object.assign(call, shell);
}
function isTgpuComputeFn(value) {
  return value?.shell?.entryPoint === "compute";
}
function createComputeFn(shell, workgroupSize, implementation, entryInput) {
  const core = createFnCore(implementation, "compute", workgroupSize);
  const result = {
    shell,
    $uses(newExternals) {
      core.setExternals("userProvided", newExternals);
      return this;
    },
    [$internal]: true,
    [$getNameForward]: core,
    $name(newLabel) {
      setName(this, newLabel);
      return this;
    },
    [$resolve](ctx) {
      return ctx.withSlots(
        [[shaderStageSlot, "compute"]],
        () => core.resolve(ctx, [], shell.returnType, entryInput)
      );
    },
    toString() {
      return `computeFn:${getName(core) ?? "<unnamed>"}`;
    }
  };
  return result;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/root/init.ts
function toVec3(arr) {
  if (arr.includes(0)) {
    throw new Error("Size and workgroupSize cannot contain zeroes.");
  }
  return vec3u(arr[0] ?? 1, arr[1] ?? 1, arr[2] ?? 1);
}
var workgroupSizeConfigs = [
  vec3u(1, 1, 1),
  vec3u(256, 1, 1),
  vec3u(16, 16, 1),
  vec3u(8, 8, 4)
];
var TgpuGuardedComputePipelineImpl = class _TgpuGuardedComputePipelineImpl {
  resourceType = "guarded-compute-pipeline";
  [$soul];
  #root;
  constructor(root, pipeline, size2, workgroupSize) {
    this.#root = root;
    this[$soul] = {
      type: "guarded-compute-pipeline",
      device: root.device,
      pipeline,
      size: size2,
      workgroupSize,
      label: void 0
    };
  }
  with(bindGroup) {
    if (!isBindGroup(bindGroup)) {
      throw new Error(
        "Guarded pipelines only accept bind groups in .with(). To record into passes or encoders, use a regular compute pipeline."
      );
    }
    return new _TgpuGuardedComputePipelineImpl(
      this.#root,
      this[$soul].pipeline.with(bindGroup),
      this[$soul].size,
      this[$soul].workgroupSize
    );
  }
  withPerformanceCallback(callback) {
    return new _TgpuGuardedComputePipelineImpl(
      this.#root,
      this[$soul].pipeline.withPerformanceCallback(callback),
      this[$soul].size,
      this[$soul].workgroupSize
    );
  }
  withTimestampWrites(options) {
    return new _TgpuGuardedComputePipelineImpl(
      this.#root,
      this[$soul].pipeline.withTimestampWrites(options),
      this[$soul].size,
      this[$soul].workgroupSize
    );
  }
  dispatchThreads(...threads) {
    const sanitizedSize = toVec3(threads);
    const workgroupCount = ceil(vec3f(sanitizedSize).div(vec3f(this[$soul].workgroupSize)));
    const { size: size2 } = this[$soul];
    if (!allEq(sanitizedSize, size2.lastValue)) {
      size2.lastValue = sanitizedSize;
      size2.uniform.write(sanitizedSize);
    }
    this[$soul].pipeline.dispatchWorkgroups(workgroupCount.x, workgroupCount.y, workgroupCount.z);
  }
  initAsync() {
    return this[$soul].pipeline.initAsync();
  }
  initSync() {
    this[$soul].pipeline.initSync();
  }
  get pipeline() {
    return this[$soul].pipeline;
  }
  get sizeUniform() {
    return this[$soul].size.uniform;
  }
  [$internal] = true;
  get [$getNameForward]() {
    return this[$soul].pipeline;
  }
  $name(label) {
    setName(this, label);
    return this;
  }
};
var WithBindingImpl = class _WithBindingImpl {
  #getRoot;
  #slotBindings;
  constructor(getRoot, slotBindings) {
    this.#getRoot = getRoot;
    this.#slotBindings = slotBindings;
  }
  with(slot2, value) {
    return new _WithBindingImpl(this.#getRoot, [
      ...this.#slotBindings,
      [isAccessor(slot2) || isMutableAccessor(slot2) ? slot2.slot : slot2, value]
    ]);
  }
  createComputePipeline(descriptor) {
    return INTERNAL_createComputePipeline(
      this.#getRoot(),
      this.#slotBindings,
      descriptor
    );
  }
  createRenderPipeline(descriptor) {
    return INTERNAL_createRenderPipeline({
      root: this.#getRoot(),
      slotBindings: this.#slotBindings,
      descriptor
    });
  }
  createGuardedComputePipeline(callback) {
    const root = this.#getRoot();
    if (callback.length >= 4) {
      throw new Error("Guarded compute callback only supports up to three dimensions.");
    }
    const workgroupSize = workgroupSizeConfigs[callback.length];
    const wrappedCallback = fn([u32, u32, u32])(callback);
    if (getName(wrappedCallback) === void 0) {
      wrappedCallback.$name("wrappedCallback");
    }
    const sizeUniform = root.createUniform(vec3u);
    const mainCompute = computeFn({
      workgroupSize,
      in: { id: builtin.globalInvocationId }
    })`{
  if (any(in.id >= sizeUniform)) {
    return;
  }
  wrappedCallback(in.id.x, in.id.y, in.id.z);
}`.$uses({ sizeUniform, wrappedCallback });
    const pipeline = (() => this.createComputePipeline({ compute: mainCompute }))();
    return new TgpuGuardedComputePipelineImpl(
      root,
      pipeline,
      { uniform: sizeUniform, lastValue: vec3u() },
      workgroupSize
    );
  }
  pipe(transform) {
    const newCfg = transform(new ConfigurableImpl([]));
    return new _WithBindingImpl(this.#getRoot, [...this.#slotBindings, ...newCfg.bindings]);
  }
};
var TgpuRootImpl = class extends WithBindingImpl {
  "~unstable";
  resourceType = "root";
  [$soul];
  device;
  nameRegistrySetting;
  shaderGeneratorClass;
  #unwrappedBindGroupLayouts = new WeakMemo((key) => key.unwrap(this));
  #unwrappedBindGroups = new WeakMemo((key) => key.unwrap(this));
  #ownDevice;
  [$internal];
  constructor(device, nameRegistrySetting, minify2, ownDevice, logOptions, shaderGeneratorClass) {
    super(() => this, []);
    this.device = device;
    this.nameRegistrySetting = nameRegistrySetting;
    this.#ownDevice = ownDevice;
    this.shaderGeneratorClass = shaderGeneratorClass;
    this["~unstable"] = this;
    this[$soul] = {
      type: "root",
      device,
      nameRegistrySetting,
      logOptions,
      minify: minify2,
      nonTransferablePriors: shaderGeneratorClass ? ["shaderGeneratorClass"] : void 0,
      label: void 0
    };
    this[$internal] = {
      logOptions
    };
  }
  configureContext(options) {
    const context = options.canvas.getContext("webgpu");
    if (!context) {
      throw new Error("Unable to initialize 'webgpu' context on the provided canvas.");
    }
    context.configure({
      ...options,
      device: this.device,
      format: options.format ?? navigator.gpu.getPreferredCanvasFormat()
    });
    return context;
  }
  get enabledFeatures() {
    return new Set(this.device.features);
  }
  get minify() {
    return this[$soul].minify;
  }
  get enabledWgslLanguageFeatures() {
    return navigator.gpu?.wgslLanguageFeatures ?? /* @__PURE__ */ new Set();
  }
  createBuffer(typeSchema, initialOrBuffer) {
    return INTERNAL_createBuffer(this, typeSchema, initialOrBuffer);
  }
  createUniform(typeSchema, initialOrBuffer) {
    const buffer2 = INTERNAL_createBuffer(this, typeSchema, initialOrBuffer).$usage("uniform");
    return new TgpuBufferBindingImpl("uniform", buffer2);
  }
  createMutable(typeSchema, initialOrBuffer) {
    const buffer2 = INTERNAL_createBuffer(this, typeSchema, initialOrBuffer).$usage("storage");
    return new TgpuBufferBindingImpl("mutable", buffer2);
  }
  createReadonly(typeSchema, initialOrBuffer) {
    const buffer2 = INTERNAL_createBuffer(this, typeSchema, initialOrBuffer).$usage("storage");
    return new TgpuBufferBindingImpl("readonly", buffer2);
  }
  createQuerySet(type, count, rawQuerySet) {
    return INTERNAL_createQuerySet(this, type, count, rawQuerySet);
  }
  createBindGroup(layout, entries) {
    return new TgpuBindGroupImpl(this, layout, entries);
  }
  destroy() {
    clearTextureUtilsCache(this.device);
    if (this.#ownDevice) {
      this.device.destroy();
    }
  }
  createTexture(props) {
    const texture = INTERNAL_createTexture(props, this);
    return texture;
  }
  createSampler(props) {
    return INTERNAL_createSampler(props, this);
  }
  createComparisonSampler(props) {
    return INTERNAL_createComparisonSampler(props, this);
  }
  unwrap(resource) {
    if (isTgpuCommandEncoder(resource)) {
      return resource[$internal].rawEncoder;
    }
    if (isTgpuRenderCommands(resource) || isTgpuComputePass(resource)) {
      resource[$internal].state.rawAccessed = true;
      return resource[$internal].rawPass;
    }
    if (isBindGroupLayout(resource)) {
      return this.#unwrappedBindGroupLayouts.getOrMake(resource);
    }
    if (isBindGroup(resource)) {
      return this.#unwrappedBindGroups.getOrMake(resource);
    }
    if (isBufferBinding(resource)) {
      return resource.buffer.buffer;
    }
    if (isTextureView(resource)) {
      if (!resource[$internal].unwrap) {
        throw new Error("Cannot unwrap laid-out texture view as it has no underlying resource.");
      }
      return resource[$internal].unwrap();
    }
    if (isVertexLayout(resource)) {
      return resource.vertexLayout;
    }
    const internals = resource[$internal];
    if (internals?.materialize) {
      return internals.materialize();
    }
    if (isSampler(resource) || isComparisonSampler(resource)) {
      throw new Error("Cannot unwrap laid-out sampler.");
    }
    throw new Error(`Unknown resource type: ${safeStringify(resource)}`);
  }
  createCommandEncoder(descriptor) {
    return INTERNAL_createCommandEncoder(this, descriptor);
  }
  createRenderBundleEncoder(descriptor) {
    return INTERNAL_createRenderBundleEncoder(this, descriptor);
  }
};
async function init(options) {
  const {
    adapter: adapterOpt,
    device: deviceOpt,
    unstable_names: names = "strict",
    unstable_minify: minify2 = false,
    unstable_logOptions: logOptions,
    unstable_shaderGeneratorClass: shaderGeneratorClass
  } = options ?? {};
  const { optionalFeatures, ...deviceDescriptor } = deviceOpt ?? {};
  if (!navigator.gpu) {
    throw new Error("WebGPU is not supported by this browser.");
  }
  const adapter = await navigator.gpu.requestAdapter(adapterOpt);
  if (!adapter) {
    throw new Error("Could not find a compatible GPU");
  }
  const availableFeatures = [];
  for (const feature of deviceDescriptor.requiredFeatures ?? []) {
    if (!adapter.features.has(feature)) {
      throw new Error(`Requested feature "${feature}" is not supported by the adapter.`);
    }
    availableFeatures.push(feature);
  }
  for (const feature of optionalFeatures ?? []) {
    if (adapter.features.has(feature)) {
      availableFeatures.push(feature);
    } else {
      logger.warn(
        "webgpu-feature-missing",
        `Optional feature "${feature}" is not supported by the adapter.`
      );
    }
  }
  const device = await adapter.requestDevice({
    ...deviceDescriptor,
    requiredFeatures: availableFeatures
  });
  return new TgpuRootImpl(device, names, minify2, true, logOptions ?? {}, shaderGeneratorClass);
}
function initFromDevice(options) {
  const {
    device,
    unstable_names: names = "strict",
    unstable_minify: minify2 = false,
    unstable_logOptions: logOptions,
    unstable_shaderGeneratorClass: shaderGeneratorClass
  } = options ?? {};
  return new TgpuRootImpl(device, names, minify2, false, logOptions ?? {}, shaderGeneratorClass);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/slot/accessor.ts
function accessor(schemaOrConstructor, defaultValue) {
  return new TgpuAccessorImpl(schemaOrConstructor, defaultValue);
}
function mutableAccessor(schemaOrConstructor, defaultValue) {
  return new TgpuMutableAccessorImpl(
    schemaOrConstructor,
    defaultValue
  );
}
function concretizeSchema(accessorSchema, value) {
  if (isWgslArray(accessorSchema) && accessorSchema.elementCount === 0 && Array.isArray(value)) {
    if (value.length === 0) {
      throw new Error(
        `Cannot use empty array as an accessor value. Empty arrays aren't representable in shader code.`
      );
    }
    return arrayOf(accessorSchema.elementType, value.length);
  }
  return accessorSchema;
}
var mutableOrigins = /* @__PURE__ */ new Set(["mutable", "workgroup", "private", "handle"]);
function matchesSchema(accessorSchema, providedType) {
  if (providedType === UnknownData) {
    return false;
  }
  const expected = undecorate(accessorSchema);
  const provided = undecorate(providedType);
  if (isWgslArray(expected) && expected.elementCount === 0 && isWgslArray(provided)) {
    return schemasEqualStructurally(
      expected.elementType,
      provided.elementType
    );
  }
  return schemasEqualStructurally(expected, provided);
}
function validateAccessorSnippet(accessor2, snippet) {
  const isMutable = accessor2.resourceType === "mutable-accessor";
  const description = `${isMutable ? "mutable accessor" : "accessor"} '${getName(accessor2) ?? "<unnamed>"}'`;
  if (isMutable && !mutableOrigins.has(snippet.origin)) {
    throw new Error(
      `Values provided to ${description} must be mutable (e.g. mutable buffers, private or workgroup variables), got a value with origin '${snippet.origin}'. Use tgpu.accessor for read-only access.`
    );
  }
  if (!matchesSchema(accessor2.schema, snippet.dataType)) {
    throw new Error(
      `Value of type '${String(snippet.dataType)}' does not match the schema of ${description}: '${String(accessor2.schema)}'.`
    );
  }
}
function createAccessorSnippet(accessor2) {
  const snippet = createUnvalidatedAccessorSnippet(accessor2);
  validateAccessorSnippet(accessor2, snippet);
  return snippet;
}
function createUnvalidatedAccessorSnippet(accessor2) {
  const ctx = getResolutionCtx();
  let value = getGpuValueRecursively(ctx.unwrap(accessor2.slot));
  while (typeof value === "function" && !isTgpuFn(value) && !isGPUCallable(value) && !hasTinyestMetadata(value)) {
    value = value();
    if (isSnippet(value)) {
      value = value.value;
    }
    value = getGpuValueRecursively(value);
  }
  const ownSnippet = getOwnSnippet(value);
  if (ownSnippet) {
    return ownSnippet;
  }
  if (isGPUCallable(value)) {
    const result = value[$gpuCallable](ctx, []);
    if (result.dataType !== UnknownData && !isAbstract(result.dataType)) {
      return result;
    }
    value = result.value;
  }
  if (isTgpuFn(value) || hasTinyestMetadata(value)) {
    const fn2 = ctx.resolve(value);
    return ctx.withResetIndentLevel(
      () => snip(
        `${fn2.value}()`,
        fn2.dataType,
        /* origin */
        "runtime",
        fn2.possibleSideEffects
      )
    );
  }
  ctx.pushMode(new NormalState());
  try {
    const schema = concretizeSchema(accessor2.schema, value);
    const cloned = schemaCallWrapper(schema, value);
    return snip(
      cloned,
      schema,
      "constant",
      /* possibleSideEffects */
      false
    );
  } finally {
    ctx.popMode("normal");
  }
}
var AccessorBase = class _AccessorBase {
  [$getNameForward];
  [$soul];
  slot;
  static {
    _AccessorBase.prototype[$internal] = true;
    makeResolvable(_AccessorBase.prototype, {
      asString() {
        return `${this.resourceType}:${getName(this) ?? "<unnamed>"}`;
      },
      resolve(ctx) {
        return ctx.resolveSnippet(createAccessorSnippet(this));
      }
    });
  }
  constructor(type, schemaOrConstructor, defaultValue = void 0) {
    this[$soul] = {
      type,
      schema: isData(schemaOrConstructor) ? schemaOrConstructor : schemaOrConstructor(0),
      defaultValue,
      label: void 0
    };
    this.slot = (() => slot(defaultValue))();
    this[$getNameForward] = this.slot;
  }
  get schema() {
    return this[$soul].schema;
  }
  get defaultValue() {
    return this[$soul].defaultValue;
  }
  $name(label) {
    setName(this, label);
    if (this.defaultValue && typeof this.defaultValue === "function" && !getName(this.defaultValue)) {
      setName(this.defaultValue, label);
    }
    return this;
  }
};
var TgpuAccessorImpl = class _TgpuAccessorImpl extends AccessorBase {
  static {
    _TgpuAccessorImpl.prototype.resourceType = "accessor";
    makeDereferenceable(_TgpuAccessorImpl.prototype, {
      codegenMode: {
        get() {
          return createAccessorSnippet(this);
        }
      },
      normalMode: {
        get() {
          throw new Error(
            "`tgpu.accessor` relies on GPU resources and cannot be accessed outside of a compute dispatch or draw call. Use `tgpu.slot` for non-WGSL values instead."
          );
        }
      }
    });
  }
  constructor(schemaOrConstructor, defaultValue = void 0) {
    super("accessor", schemaOrConstructor, defaultValue);
  }
};
var TgpuMutableAccessorImpl = class _TgpuMutableAccessorImpl extends AccessorBase {
  static {
    _TgpuMutableAccessorImpl.prototype.resourceType = "mutable-accessor";
    makeDereferenceable(_TgpuMutableAccessorImpl.prototype, {
      codegenMode: {
        get() {
          return createAccessorSnippet(this);
        }
      },
      normalMode: {
        get() {
          throw new Error(
            "`tgpu.mutableAccessor` relies on GPU resources and cannot be accessed outside of a compute dispatch or draw call. Use `tgpu.slot` for non-WGSL values instead."
          );
        }
      }
    });
  }
  constructor(schemaOrConstructor, defaultValue = void 0) {
    super("mutable-accessor", schemaOrConstructor, defaultValue);
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/disarray.ts
var disarrayOf = comptime(((elementType, elementCount) => {
  if (elementCount === void 0) {
    return (count) => cpu_disarrayOf(elementType, count);
  }
  return cpu_disarrayOf(elementType, elementCount);
})).$name("disarrayOf");
function cpu_disarrayOf(elementType, elementCount) {
  const disarraySchema = (elements) => {
    if (elements && elements.length !== elementCount) {
      throw new Error(
        `Disarray schema of ${elementCount} elements of type ${elementType.type} called with ${elements.length} argument(s).`
      );
    }
    return Array.from(
      { length: elementCount },
      (_, i) => schemaCallWrapper(elementType, elements?.[i])
    );
  };
  Object.setPrototypeOf(disarraySchema, DisarrayImpl);
  disarraySchema.elementType = elementType;
  if (!Number.isInteger(elementCount) || elementCount < 0) {
    throw new Error(`Cannot create disarray schema with invalid element count: ${elementCount}.`);
  }
  disarraySchema.elementCount = elementCount;
  return disarraySchema;
}
var DisarrayImpl = {
  [$internal]: true,
  type: "disarray",
  toString() {
    return `disarrayOf(${this.elementType}, ${this.elementCount})`;
  }
};
Object.setPrototypeOf(DisarrayImpl, Function.prototype);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/index.ts
var data_exports = {};
__export(data_exports, {
  Void: () => Void,
  abstractFloat: () => abstractFloat,
  abstractInt: () => abstractInt,
  align: () => align,
  alignmentOf: () => PUBLIC_alignmentOf,
  arrayOf: () => arrayOf,
  atomic: () => atomic,
  bool: () => bool,
  builtin: () => builtin,
  comparisonSampler: () => comparisonSampler,
  deepEqual: () => schemasEqualStructurally,
  disarrayOf: () => disarrayOf,
  f16: () => f16,
  f32: () => f32,
  float16: () => float16,
  float16x2: () => float16x2,
  float16x4: () => float16x4,
  float32: () => float32,
  float32x2: () => float32x2,
  float32x3: () => float32x3,
  float32x4: () => float32x4,
  formatToWGSLType: () => formatToWGSLType,
  getLongestContiguousPrefix: () => PUBLIC_getLongestContiguousPrefix,
  i32: () => i32,
  interpolate: () => interpolate,
  invariant: () => invariant2,
  isAlignAttrib: () => isAlignAttrib,
  isAtomic: () => isAtomic,
  isBuiltin: () => isBuiltin,
  isBuiltinAttrib: () => isBuiltinAttrib,
  isContiguous: () => PUBLIC_isContiguous,
  isData: () => isData,
  isDecorated: () => isDecorated,
  isDisarray: () => isDisarray,
  isInterpolateAttrib: () => isInterpolateAttrib,
  isInvariantAttrib: () => isInvariantAttrib,
  isLocationAttrib: () => isLocationAttrib,
  isLooseData: () => isLooseData,
  isLooseDecorated: () => isLooseDecorated,
  isPackedData: () => isPackedData,
  isPtr: () => isPtr,
  isSizeAttrib: () => isSizeAttrib,
  isUnstruct: () => isUnstruct,
  isWgslArray: () => isWgslArray,
  isWgslData: () => isWgslData,
  isWgslStruct: () => isWgslStruct,
  location: () => location,
  mat2x2f: () => mat2x2f2,
  mat3x3f: () => mat3x3f2,
  mat4x4f: () => mat4x4f2,
  matToArray: () => matToArray,
  memoryLayoutOf: () => memoryLayoutOf,
  packedFormats: () => packedFormats,
  ptrFn: () => ptrFn,
  ptrHandle: () => ptrHandle,
  ptrPrivate: () => ptrPrivate,
  ptrStorage: () => ptrStorage,
  ptrUniform: () => ptrUniform,
  ptrWorkgroup: () => ptrWorkgroup,
  ref: () => _ref,
  sampler: () => sampler,
  schemasEqualNominally: () => schemasEqualNominally,
  schemasEqualStructurally: () => schemasEqualStructurally,
  sint16: () => sint16,
  sint16x2: () => sint16x2,
  sint16x4: () => sint16x4,
  sint32: () => sint32,
  sint32x2: () => sint32x2,
  sint32x3: () => sint32x3,
  sint32x4: () => sint32x4,
  sint8: () => sint8,
  sint8x2: () => sint8x2,
  sint8x4: () => sint8x4,
  size: () => size,
  sizeOf: () => PUBLIC_sizeOf,
  snorm16: () => snorm16,
  snorm16x2: () => snorm16x2,
  snorm16x4: () => snorm16x4,
  snorm8: () => snorm8,
  snorm8x2: () => snorm8x2,
  snorm8x4: () => snorm8x4,
  struct: () => struct,
  texture1d: () => texture1d,
  texture2d: () => texture2d,
  texture2dArray: () => texture2dArray,
  texture3d: () => texture3d,
  textureCube: () => textureCube,
  textureCubeArray: () => textureCubeArray,
  textureDepth2d: () => textureDepth2d,
  textureDepth2dArray: () => textureDepth2dArray,
  textureDepthCube: () => textureDepthCube,
  textureDepthCubeArray: () => textureDepthCubeArray,
  textureDepthMultisampled2d: () => textureDepthMultisampled2d,
  textureExternal: () => textureExternal,
  textureMultisampled2d: () => textureMultisampled2d,
  textureStorage1d: () => textureStorage1d,
  textureStorage2d: () => textureStorage2d,
  textureStorage2dArray: () => textureStorage2dArray,
  textureStorage3d: () => textureStorage3d,
  u16: () => u16,
  u32: () => u32,
  uint16: () => uint16,
  uint16x2: () => uint16x2,
  uint16x4: () => uint16x4,
  uint32: () => uint32,
  uint32x2: () => uint32x2,
  uint32x3: () => uint32x3,
  uint32x4: () => uint32x4,
  uint8: () => uint8,
  uint8x2: () => uint8x2,
  uint8x4: () => uint8x4,
  unorm10_10_10_2: () => unorm10_10_10_2,
  unorm16: () => unorm16,
  unorm16x2: () => unorm16x2,
  unorm16x4: () => unorm16x4,
  unorm8: () => unorm8,
  unorm8x2: () => unorm8x2,
  unorm8x4: () => unorm8x4,
  unorm8x4_bgra: () => unorm8x4_bgra,
  unstruct: () => unstruct,
  vec2b: () => vec2b2,
  vec2f: () => vec2f2,
  vec2h: () => vec2h2,
  vec2i: () => vec2i2,
  vec2u: () => vec2u2,
  vec3b: () => vec3b2,
  vec3f: () => vec3f2,
  vec3h: () => vec3h2,
  vec3i: () => vec3i2,
  vec3u: () => vec3u2,
  vec4b: () => vec4b2,
  vec4f: () => vec4f2,
  vec4h: () => vec4h2,
  vec4i: () => vec4i2,
  vec4u: () => vec4u2
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/assignInfixOperators.ts
var infixOperatorsAssigned = false;
function assignInfixOperators() {
  if (infixOperatorsAssigned) {
    return;
  }
  infixOperatorsAssigned = true;
  assignInfixOperator(VecBase, "add", Operator.plus);
  assignInfixOperator(MatBase, "add", Operator.plus);
  assignInfixOperator(VecBase, "sub", Operator.minus);
  assignInfixOperator(MatBase, "sub", Operator.minus);
  assignInfixOperator(VecBase, "mul", Operator.star);
  assignInfixOperator(MatBase, "mul", Operator.star);
  assignInfixOperator(VecBase, "div", Operator.slash);
  assignInfixOperator(VecBase, "mod", Operator.percent);
  assignInfixOperator(VecBase, "bitShiftLeft", /* @__PURE__ */ Symbol());
  assignInfixOperator(VecBase, "bitShiftRight", /* @__PURE__ */ Symbol());
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/unstruct.ts
function unstruct(properties) {
  const unstructSchema = (instanceProps) => Object.fromEntries(
    Object.entries(properties).map(([key, schema]) => [
      key,
      schemaCallWrapper(schema, instanceProps?.[key])
    ])
  );
  Object.setPrototypeOf(unstructSchema, UnstructImpl);
  unstructSchema.propTypes = properties;
  return unstructSchema;
}
var UnstructImpl = {
  [$internal]: true,
  type: "unstruct",
  $name(label) {
    setName(this, label);
    return this;
  },
  toString() {
    return `unstruct:${getName(this) ?? "<unnamed>"}`;
  }
};
Object.setPrototypeOf(UnstructImpl, Function.prototype);

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/data/index.ts
var vec2b2 = (() => (assignInfixOperators(), vec2b))();
var vec2f2 = (() => (assignInfixOperators(), vec2f))();
var vec2h2 = (() => (assignInfixOperators(), vec2h))();
var vec2i2 = (() => (assignInfixOperators(), vec2i))();
var vec2u2 = (() => (assignInfixOperators(), vec2u))();
var vec3b2 = (() => (assignInfixOperators(), vec3b))();
var vec3f2 = (() => (assignInfixOperators(), vec3f))();
var vec3h2 = (() => (assignInfixOperators(), vec3h))();
var vec3i2 = (() => (assignInfixOperators(), vec3i))();
var vec3u2 = (() => (assignInfixOperators(), vec3u))();
var vec4b2 = (() => (assignInfixOperators(), vec4b))();
var vec4f2 = (() => (assignInfixOperators(), vec4f))();
var vec4h2 = (() => (assignInfixOperators(), vec4h))();
var vec4i2 = (() => (assignInfixOperators(), vec4i))();
var vec4u2 = (() => (assignInfixOperators(), vec4u))();
var mat2x2f2 = (() => (assignInfixOperators(), mat2x2f))();
var mat3x3f2 = (() => (assignInfixOperators(), mat3x3f))();
var mat4x4f2 = (() => (assignInfixOperators(), mat4x4f))();

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/resolve/tgpuResolve.ts
function resolveWithContext(arg0, options) {
  if (Array.isArray(arg0)) {
    return resolveFromArray(arg0, options);
  }
  return resolveFromTemplate(arg0);
}
function resolve2(arg, options) {
  if (Array.isArray(arg)) {
    return resolveWithContext(arg, options).code;
  }
  return resolveWithContext(arg).code;
}
function resolveFromTemplate(options) {
  const {
    template,
    externals,
    unstable_shaderGenerator: shaderGenerator,
    names = "strict",
    unstable_minify,
    config,
    enableExtensions
  } = options;
  if (!template) {
    logger.warn(
      "deprecated",
      "Calling resolve with an empty template is deprecated and will soon return an empty string. Consider using the 'tgpu.resolve(resolvableArray, options)' API instead."
    );
  }
  const resolutionObj = {
    [$internal]: true,
    [$resolve](ctx) {
      return snip(
        replaceExternalsInWgsl(ctx, externals, template ?? ""),
        Void,
        /* origin */
        "runtime"
      );
    },
    toString: () => "<root>"
  };
  const maybeRoot = tryFindRoot(Object.values(externals));
  return resolve(resolutionObj, {
    namespace: typeof names === "string" ? namespace({ names }) : names,
    minify: unstable_minify ?? maybeRoot?.minify ?? false,
    enableExtensions,
    shaderGenerator,
    config,
    root: maybeRoot
  });
}
function resolveFromArray(items, options) {
  const {
    unstable_shaderGenerator: shaderGenerator,
    names = "strict",
    unstable_minify,
    config,
    enableExtensions
  } = options ?? {};
  const resolutionObj = {
    [$internal]: true,
    [$resolve](ctx) {
      for (const item of items) {
        if (isBindGroupLayout(item)) {
          for (const binding of Object.values(item[$internal])) {
            ctx.resolve(binding);
          }
        } else {
          ctx.resolve(item);
        }
      }
      return snip("", Void, "runtime");
    },
    toString: () => "<root>"
  };
  const maybeRoot = tryFindRoot(items);
  return resolve(resolutionObj, {
    namespace: typeof names === "string" ? namespace({ names }) : names,
    minify: unstable_minify ?? maybeRoot?.minify ?? false,
    enableExtensions,
    shaderGenerator,
    config,
    root: maybeRoot
  });
}
function tryFindRoot(items) {
  const buckets = /* @__PURE__ */ new Map();
  for (const item of items) {
    const root = extractRoot(item);
    if (root) {
      const bucket = buckets.get(root) ?? /* @__PURE__ */ new Set();
      buckets.set(root, bucket);
      bucket.add(item);
    }
  }
  if (buckets.size > 1) {
    const bucketsString = [...buckets.values()].map(
      (bucket, i) => `root ${i + 1}: ${[...bucket].map((item) => getName(item) ?? "<unnamed>").join(", ")}`
    ).join("; ");
    throw new Error(
      `Found resources originating from different roots in a single resolve (${bucketsString}).`
    );
  }
  return [...buckets.keys()][0];
}
function extractRoot(item) {
  if (isPipeline(item) || isBuffer(item) || isTexture(item) || isSampler(item) || isComparisonSampler(item)) {
    return item[$internal].root;
  }
  if (isBufferBinding(item)) {
    return extractRoot(item.buffer);
  }
  if (isTextureView(item)) {
    return extractRoot(item?.[$soul]?.texture);
  }
  return void 0;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/slot/lazy.ts
function lazy(compute) {
  if (getResolutionCtx()) {
    throw new Error("Cannot create tgpu.lazy objects during shader resolution.");
  }
  return new TgpuLazyImpl(compute, void 0);
}
var TgpuLazyImpl = class _TgpuLazyImpl {
  [$internal];
  [$providing];
  static {
    _TgpuLazyImpl.prototype.resourceType = "lazy";
    makeDereferenceable(
      makeResolvable(_TgpuLazyImpl.prototype, {
        asString: () => "lazy",
        resolve(_ctx) {
          throw new Error(`Unreachable, is never resolved directly`);
        }
      }),
      {
        codegenMode: {
          get() {
            return this.#getValue();
          }
        },
        normalMode: {
          get() {
            return this.#getValue();
          }
        }
      }
    );
  }
  constructor(compute, providing) {
    this[$internal] = {
      compute
    };
    this[$providing] = providing;
  }
  get [$gpuValueOf]() {
    const ctx = getResolutionCtx();
    if (!ctx) {
      throw new Error(`Cannot access tgpu.lazy's value outside of resolution.`);
    }
    return getGpuValueRecursively(ctx.unwrap(this));
  }
  get $() {
    return this[$gpuValueOf];
  }
  #getValue() {
    const ctx = getResolutionCtx();
    if (!ctx) {
      throw new Error(`Cannot access tgpu.lazy's value outside of resolution.`);
    }
    return getGpuValueRecursively(ctx.unwrap(this));
  }
  with(slot2, value) {
    return new _TgpuLazyImpl(this[$internal].compute.bind(this), {
      inner: this[$providing]?.inner ?? this,
      pairs: [
        ...this[$providing]?.pairs ?? [],
        [isAccessor(slot2) || isMutableAccessor(slot2) ? slot2.slot : slot2, value]
      ]
    });
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/tgpuFragmentFn.ts
function fragmentFn(options) {
  const shell = {
    in: options.in,
    out: options.out,
    returnType: createIoSchema(options.out),
    entryPoint: "fragment"
  };
  const call = (arg, ...values) => createFragmentFn(shell, stripTemplate(arg, ...values));
  return Object.assign(call, shell);
}
function isTgpuFragmentFn(value) {
  return value?.shell?.entryPoint === "fragment";
}
function createFragmentFn(shell, implementation) {
  const core = createFnCore(implementation, "fragment");
  const outputType = shell.returnType;
  if (typeof implementation === "string") {
    addReturnTypeToExternals(implementation, outputType, core);
  }
  const result = {
    shell,
    outputType,
    $uses(newExternals) {
      core.setExternals("userProvided", newExternals);
      return this;
    },
    [$internal]: true,
    [$getNameForward]: core,
    $name(newLabel) {
      setName(this, newLabel);
      if (isNamable(outputType)) {
        outputType.$name(`${newLabel}_Output`);
      }
      return this;
    },
    [$resolve](ctx) {
      assertIntegerVaryingsInterpolated(
        shell.in,
        `fragmentFn (${getName(this) ?? "<unnamed>"}) input`
      );
      const entryInput = separateBuiltins(shell.in ?? {}, ctx.varyingLocations ?? {});
      if (entryInput.dataSchema && isNamable(entryInput.dataSchema)) {
        entryInput.dataSchema.$name(`${getName(this) ?? ""}_Input`);
      }
      if (typeof implementation === "string") {
        core.setExternals("out", { Out: outputType });
      }
      return ctx.withSlots(
        [[shaderStageSlot, "fragment"]],
        () => core.resolve(ctx, [], shell.returnType, entryInput)
      );
    },
    toString() {
      return `fragmentFn:${getName(core) ?? "<unnamed>"}`;
    }
  };
  return result;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/function/tgpuVertexFn.ts
function vertexFn(options) {
  if (Object.keys(options.out).length === 0) {
    throw new Error(
      `A vertexFn output cannot be empty since it must include the 'position' builtin.`
    );
  }
  const shell = {
    in: options.in,
    out: options.out,
    argTypes: options.in && Object.keys(options.in).length !== 0 ? [createIoSchema(options.in)] : [],
    entryPoint: "vertex"
  };
  const call = (arg, ...values) => createVertexFn(shell, stripTemplate(arg, ...values));
  return Object.assign(call, shell);
}
function isTgpuVertexFn(value) {
  return value?.shell?.entryPoint === "vertex";
}
function createVertexFn(shell, implementation) {
  const core = createFnCore(implementation, "vertex");
  const entryInput = separateAllAsPositional(shell.in ?? {});
  const result = {
    shell,
    $uses(newExternals) {
      core.setExternals("userProvided", newExternals);
      return this;
    },
    [$internal]: true,
    [$getNameForward]: core,
    $name(newLabel) {
      setName(this, newLabel);
      return this;
    },
    [$resolve](ctx) {
      assertIntegerVaryingsInterpolated(
        shell.out,
        `vertexFn (${getName(this) ?? "<unnamed>"}) output`
      );
      const outputWithLocation = createIoSchema(shell.out, ctx.varyingLocations).$name(
        `${getName(this) ?? ""}_Output`
      );
      if (typeof implementation === "string") {
        core.setExternals("out", { Out: outputWithLocation });
      }
      return ctx.withSlots(
        [[shaderStageSlot, "vertex"]],
        () => core.resolve(ctx, [], outputWithLocation, entryInput)
      );
    },
    toString() {
      return `vertexFn:${getName(core) ?? "<unnamed>"}`;
    }
  };
  return result;
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgpuUnstable.ts
var tgpuUnstable_exports = {};
__export(tgpuUnstable_exports, {
  accessor: () => _accessor,
  comptime: () => _comptime,
  computeFn: () => _computeFn,
  const: () => _constant,
  declare: () => declare,
  derived: () => _lazy,
  fn: () => _fn,
  fragmentFn: () => _fragmentFn,
  immediateVar: () => immediateVar,
  mutableAccessor: () => _mutableAccessor,
  namespace: () => namespace,
  privateVar: () => _privateVar,
  rawCodeSnippet: () => rawCodeSnippet,
  simulate: () => simulate,
  slot: () => _slot,
  vertexFn: () => _vertexFn,
  vertexLayout: () => _vertexLayout,
  workgroupVar: () => _workgroupVar
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/rawCodeSnippet/tgpuRawCodeSnippet.ts
function rawCodeSnippet(expression, type, origin = "runtime", possibleSideEffects = true) {
  return new TgpuRawCodeSnippetImpl(expression, type, origin, possibleSideEffects);
}
var TgpuRawCodeSnippetImpl = class _TgpuRawCodeSnippetImpl {
  dataType;
  origin;
  possibleSideEffects;
  #expression;
  #externals;
  static {
    _TgpuRawCodeSnippetImpl.prototype[$internal] = true;
    makeDereferenceable(
      makeResolvable(_TgpuRawCodeSnippetImpl.prototype, {
        asString() {
          return `raw(${String(this.dataType)}): "${this.#expression}"`;
        },
        resolve(ctx) {
          const replacedExpression = replaceExternalsInWgsl(
            ctx,
            this.#externals ?? {},
            this.#expression
          );
          return snip(replacedExpression, this.dataType, this.origin, this.possibleSideEffects);
        }
      }),
      {
        codegenMode: {
          getBaseSnippet(trackingProxy) {
            return snip(trackingProxy, this.dataType, this.origin, this.possibleSideEffects);
          }
        },
        normalMode: {
          get() {
            throw new Error("Raw code snippets can only be used on the GPU.");
          }
        }
      }
    );
  }
  constructor(expression, type, origin, possibleSideEffects) {
    this.dataType = type;
    this.origin = origin;
    this.possibleSideEffects = possibleSideEffects;
    this.#expression = expression;
  }
  $uses(dependencyMap) {
    if (this.#externals !== void 0) {
      throw new Error(
        "Cannot call '$uses' multiple times. If you wish to override dependencies, use slots or accessors instead."
      );
    }
    this.#externals = dependencyMap;
    return this;
  }
};

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/core/simulate/tgpuSimulate.ts
function simulate(callback) {
  const ctx = getResolutionCtx() ?? new ResolutionCtxImpl({
    // Not relevant
    minify: false,
    namespace: namespace()
  });
  const workgroups = [1, 1, 1];
  const workgroupSize = [1, 1, 1];
  const threads = [
    workgroups[0] * workgroupSize[0],
    workgroups[1] * workgroupSize[1],
    workgroups[2] * workgroupSize[2]
  ];
  const buffers = /* @__PURE__ */ new Map();
  const workgroupVars = Array.from(
    { length: workgroups[0] },
    () => Array.from(
      { length: workgroups[1] },
      () => Array.from({ length: workgroups[2] }, () => /* @__PURE__ */ new Map())
    )
  );
  const privateVars = Array.from(
    { length: threads[0] },
    () => Array.from({ length: threads[1] }, () => Array.from({ length: threads[2] }, () => /* @__PURE__ */ new Map()))
  );
  const simStates = Array.from(
    { length: threads[0] },
    (_, i) => Array.from(
      { length: threads[1] },
      (_2, j) => Array.from({ length: threads[2] }, (_3, k) => {
        const wi = Math.floor(i / workgroupSize[0]);
        const wj = Math.floor(j / workgroupSize[1]);
        const wk = Math.floor(k / workgroupSize[2]);
        return new SimulationState(buffers, {
          // oxlint-disable-next-line typescript/no-non-null-assertion -- it's there, trust me
          private: privateVars[i][j][k],
          // oxlint-disable-next-line typescript/no-non-null-assertion -- it's there, trust me
          workgroup: workgroupVars[wi][wj][wk]
        });
      })
    )
  );
  ctx.pushMode(simStates[0][0][0]);
  try {
    const value = provideCtx(ctx, callback);
    return {
      value,
      buffers,
      privateVars,
      workgroupVars
    };
  } finally {
    ctx.popMode("simulate");
  }
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/tgpuUnstable.ts
var _constant = constant;
var _comptime = comptime;
var _computeFn = computeFn;
var _fn = fn;
var _fragmentFn = fragmentFn;
var _vertexFn = vertexFn;
var _accessor = accessor;
var _mutableAccessor = mutableAccessor;
var _lazy = lazy;
var _slot = slot;
var _privateVar = privateVar;
var _workgroupVar = workgroupVar;
var _vertexLayout = vertexLayout;

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/index.ts
var std_exports = {};
__export(std_exports, {
  abs: () => abs,
  acos: () => acos,
  acosh: () => acosh,
  add: () => add2,
  all: () => all,
  allEq: () => allEq,
  and: () => and,
  any: () => any,
  arrayLength: () => arrayLength,
  asin: () => asin,
  asinh: () => asinh,
  atan: () => atan,
  atan2: () => atan2,
  atanh: () => atanh,
  atomicAdd: () => atomicAdd,
  atomicAnd: () => atomicAnd,
  atomicCompareExchangeWeak: () => atomicCompareExchangeWeak,
  atomicExchange: () => atomicExchange,
  atomicLoad: () => atomicLoad,
  atomicMax: () => atomicMax,
  atomicMin: () => atomicMin,
  atomicOr: () => atomicOr,
  atomicStore: () => atomicStore,
  atomicSub: () => atomicSub,
  atomicXor: () => atomicXor,
  bitShiftLeft: () => bitShiftLeft,
  bitShiftRight: () => bitShiftRight,
  bitcast: () => bitcast,
  bitcastF32toU32: () => bitcastF32toU32,
  bitcastU32toF32: () => bitcastU32toF32,
  bitcastU32toI32: () => bitcastU32toI32,
  ceil: () => ceil,
  clamp: () => clamp,
  copy: () => copy,
  cos: () => cos,
  cosh: () => cosh,
  countLeadingZeros: () => countLeadingZeros,
  countOneBits: () => countOneBits,
  countTrailingZeros: () => countTrailingZeros,
  cross: () => cross,
  degrees: () => degrees,
  determinant: () => determinant,
  discard: () => discard,
  distance: () => distance,
  div: () => div2,
  dot: () => dot,
  dot4I8Packed: () => dot4I8Packed,
  dot4U8Packed: () => dot4U8Packed,
  dpdx: () => dpdx,
  dpdxCoarse: () => dpdxCoarse,
  dpdxFine: () => dpdxFine,
  dpdy: () => dpdy,
  dpdyCoarse: () => dpdyCoarse,
  dpdyFine: () => dpdyFine,
  eq: () => eq,
  exp: () => exp,
  exp2: () => exp2,
  extensionEnabled: () => extensionEnabled,
  extractBits: () => extractBits,
  faceForward: () => faceForward,
  firstLeadingBit: () => firstLeadingBit,
  firstTrailingBit: () => firstTrailingBit,
  floor: () => floor,
  fma: () => fma,
  fract: () => fract,
  frexp: () => frexp,
  fwidth: () => fwidth,
  fwidthCoarse: () => fwidthCoarse,
  fwidthFine: () => fwidthFine,
  ge: () => ge,
  getShaderStage: () => getShaderStage,
  getTargetShaderLanguage: () => getTargetShaderLanguage,
  gt: () => gt,
  identity2: () => identity2,
  identity3: () => identity3,
  identity4: () => identity4,
  insertBits: () => insertBits,
  intdiv: () => intdiv,
  inverseSqrt: () => inverseSqrt,
  isBeingTranspiled: () => isBeingTranspiled,
  isCloseTo: () => isCloseTo,
  isKnownAtComptime: () => isKnownAtComptime,
  ldexp: () => ldexp,
  le: () => le,
  length: () => length,
  log: () => log,
  log2: () => log2,
  lt: () => lt,
  max: () => max,
  min: () => min,
  mix: () => mix,
  mod: () => mod2,
  modf: () => modf,
  mul: () => mul2,
  ne: () => ne,
  neg: () => neg,
  normalize: () => normalize,
  not: () => not,
  or: () => or,
  pack2x16float: () => pack2x16float,
  pack2x16snorm: () => pack2x16snorm,
  pack2x16unorm: () => pack2x16unorm,
  pack4x8snorm: () => pack4x8snorm,
  pack4x8unorm: () => pack4x8unorm,
  pack4xI8: () => pack4xI8,
  pack4xI8Clamp: () => pack4xI8Clamp,
  pack4xU8: () => pack4xU8,
  pack4xU8Clamp: () => pack4xU8Clamp,
  pow: () => pow2,
  quadBroadcast: () => quadBroadcast,
  quadSwapDiagonal: () => quadSwapDiagonal,
  quadSwapX: () => quadSwapX,
  quadSwapY: () => quadSwapY,
  quantizeToF16: () => quantizeToF16,
  radians: () => radians,
  range: () => range,
  reflect: () => reflect,
  refract: () => refract,
  reverseBits: () => reverseBits,
  rotateX4: () => rotateX4,
  rotateY4: () => rotateY4,
  rotateZ4: () => rotateZ4,
  rotationX4: () => rotationX4,
  rotationY4: () => rotationY4,
  rotationZ4: () => rotationZ4,
  round: () => round,
  saturate: () => saturate,
  scale4: () => scale4,
  scaling4: () => scaling4,
  select: () => select,
  sign: () => sign,
  sin: () => sin,
  sinh: () => sinh,
  smoothstep: () => smoothstep,
  sqrt: () => sqrt,
  step: () => step,
  storageBarrier: () => storageBarrier,
  sub: () => sub2,
  subgroupAdd: () => subgroupAdd,
  subgroupAll: () => subgroupAll,
  subgroupAnd: () => subgroupAnd,
  subgroupAny: () => subgroupAny,
  subgroupBallot: () => subgroupBallot,
  subgroupBroadcast: () => subgroupBroadcast,
  subgroupBroadcastFirst: () => subgroupBroadcastFirst,
  subgroupElect: () => subgroupElect,
  subgroupExclusiveAdd: () => subgroupExclusiveAdd,
  subgroupExclusiveMul: () => subgroupExclusiveMul,
  subgroupInclusiveAdd: () => subgroupInclusiveAdd,
  subgroupInclusiveMul: () => subgroupInclusiveMul,
  subgroupMax: () => subgroupMax,
  subgroupMin: () => subgroupMin,
  subgroupMul: () => subgroupMul,
  subgroupOr: () => subgroupOr,
  subgroupShuffle: () => subgroupShuffle,
  subgroupShuffleDown: () => subgroupShuffleDown,
  subgroupShuffleUp: () => subgroupShuffleUp,
  subgroupShuffleXor: () => subgroupShuffleXor,
  subgroupXor: () => subgroupXor,
  tan: () => tan,
  tanh: () => tanh,
  textureBarrier: () => textureBarrier,
  textureDimensions: () => textureDimensions,
  textureGather: () => textureGather,
  textureGatherCompare: () => textureGatherCompare,
  textureLoad: () => textureLoad,
  textureNumLayers: () => textureNumLayers,
  textureNumLevels: () => textureNumLevels,
  textureNumSamples: () => textureNumSamples,
  textureSample: () => textureSample,
  textureSampleBaseClampToEdge: () => textureSampleBaseClampToEdge,
  textureSampleBias: () => textureSampleBias,
  textureSampleCompare: () => textureSampleCompare,
  textureSampleCompareLevel: () => textureSampleCompareLevel,
  textureSampleGrad: () => textureSampleGrad,
  textureSampleLevel: () => textureSampleLevel,
  textureStore: () => textureStore,
  translate4: () => translate4,
  translation4: () => translation4,
  transpose: () => transpose,
  trunc: () => trunc,
  typeOf: () => typeOf,
  unpack2x16float: () => unpack2x16float,
  unpack2x16snorm: () => unpack2x16snorm,
  unpack2x16unorm: () => unpack2x16unorm,
  unpack4x8snorm: () => unpack4x8snorm,
  unpack4x8unorm: () => unpack4x8unorm,
  unpack4xI8: () => unpack4xI8,
  unpack4xU8: () => unpack4xU8,
  workgroupBarrier: () => workgroupBarrier,
  workgroupUniformLoad: () => workgroupUniformLoad
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/discard.ts
var discard = dualImpl({
  name: "discard",
  normalImpl: "`discard` relies on GPU resources and cannot be executed outside of a draw call",
  signature: { argTypes: [], returnType: Void },
  codegenImpl: () => "discard;",
  sideEffects: true
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/matrix.ts
var gpuTranslation4 = translation4[$gpuCallable].bind(translation4);
var gpuScaling4 = scaling4[$gpuCallable].bind(scaling4);
var gpuRotationX4 = rotationX4[$gpuCallable].bind(rotationX4);
var gpuRotationY4 = rotationY4[$gpuCallable].bind(rotationY4);
var gpuRotationZ4 = rotationZ4[$gpuCallable].bind(rotationZ4);
var translate4 = dualImpl({
  name: "translate4",
  normalImpl: (matrix, vector) => mul2(translation4(vector), matrix),
  signature: { argTypes: [mat4x4f, vec3f], returnType: mat4x4f },
  codegenImpl: (ctx, [matrix, vector]) => stitch`(${gpuTranslation4(ctx, [vector])} * ${matrix})`,
  sideEffects: false
});
var scale4 = dualImpl({
  name: "scale4",
  normalImpl: (matrix, vector) => mul2(scaling4(vector), matrix),
  signature: { argTypes: [mat4x4f, vec3f], returnType: mat4x4f },
  codegenImpl: (ctx, [matrix, vector]) => stitch`(${gpuScaling4(ctx, [vector])} * ${matrix})`,
  sideEffects: false
});
var rotateSignature = { argTypes: [mat4x4f, f32], returnType: mat4x4f };
var rotateX4 = dualImpl({
  name: "rotateX4",
  normalImpl: (matrix, angle) => mul2(rotationX4(angle), matrix),
  signature: rotateSignature,
  codegenImpl: (ctx, [matrix, angle]) => stitch`(${gpuRotationX4(ctx, [angle])} * ${matrix})`,
  sideEffects: false
});
var rotateY4 = dualImpl({
  name: "rotateY4",
  normalImpl: (matrix, angle) => mul2(rotationY4(angle), matrix),
  signature: rotateSignature,
  codegenImpl: (ctx, [matrix, angle]) => stitch`(${gpuRotationY4(ctx, [angle])} * ${matrix})`,
  sideEffects: false
});
var rotateZ4 = dualImpl({
  name: "rotateZ4",
  normalImpl: (matrix, angle) => mul2(rotationZ4(angle), matrix),
  signature: rotateSignature,
  codegenImpl: (ctx, [matrix, angle]) => stitch`(${gpuRotationZ4(ctx, [angle])} * ${matrix})`,
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/atomic.ts
var workgroupBarrier = dualImpl({
  name: "workgroupBarrier",
  normalImpl: "workgroupBarrier is a no-op outside of CODEGEN mode.",
  signature: { argTypes: [], returnType: Void },
  codegenImpl: () => "workgroupBarrier()",
  sideEffects: true
});
var storageBarrier = dualImpl({
  name: "storageBarrier",
  normalImpl: "storageBarrier is a no-op outside of CODEGEN mode.",
  signature: { argTypes: [], returnType: Void },
  codegenImpl: () => "storageBarrier()",
  sideEffects: true
});
var textureBarrier = dualImpl({
  name: "textureBarrier",
  normalImpl: "textureBarrier is a no-op outside of CODEGEN mode.",
  signature: { argTypes: [], returnType: Void },
  codegenImpl: () => "textureBarrier()",
  sideEffects: true
});
var workgroupUniformLoad = dualImpl({
  name: "workgroupUniformLoad",
  normalImpl: "workgroupUniformLoad is not supported outside of CODEGEN mode.",
  signature: (value) => {
    const inner = unptr(value);
    return {
      argTypes: [value],
      returnType: isAtomic(inner) ? inner.inner : inner
    };
  },
  codegenImpl: (_ctx, [value]) => stitch`workgroupUniformLoad(&${derefSnippet(value)})`,
  sideEffects: true
});
var atomicNormalError = "Atomic operations are not supported outside of CODEGEN mode.";
var unwrapAtomic = (a) => {
  const inner = unptr(a);
  if (!isAtomic(inner)) {
    throw new Error(`Invalid atomic type: ${safeStringify(a)}`);
  }
  return inner;
};
var atomicLoad = dualImpl({
  name: "atomicLoad",
  normalImpl: atomicNormalError,
  signature: (a) => ({ argTypes: [a], returnType: unwrapAtomic(a).inner }),
  codegenImpl: (_ctx, [a]) => stitch`atomicLoad(&${derefSnippet(a)})`,
  sideEffects: true
});
var atomicActionSignature = (a) => ({
  argTypes: [a, unwrapAtomic(a).inner.type === "u32" ? u32 : i32],
  returnType: Void
});
var atomicOpSignature = (a) => {
  const paramType = unwrapAtomic(a).inner.type === "u32" ? u32 : i32;
  return {
    argTypes: [a, paramType],
    returnType: paramType
  };
};
var atomicStore = dualImpl({
  name: "atomicStore",
  normalImpl: atomicNormalError,
  signature: atomicActionSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicStore(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicAdd = dualImpl({
  name: "atomicAdd",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicAdd(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicSub = dualImpl({
  name: "atomicSub",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicSub(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicMax = dualImpl({
  name: "atomicMax",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicMax(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicMin = dualImpl({
  name: "atomicMin",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicMin(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicAnd = dualImpl({
  name: "atomicAnd",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicAnd(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicOr = dualImpl({
  name: "atomicOr",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicOr(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicXor = dualImpl({
  name: "atomicXor",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicXor(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var atomicExchange = dualImpl({
  name: "atomicExchange",
  normalImpl: atomicNormalError,
  signature: atomicOpSignature,
  codegenImpl: (_ctx, [a, value]) => stitch`atomicExchange(&${derefSnippet(a)}, ${value})`,
  sideEffects: true
});
var AtomicCompareExchangeResults = {
  i32: abstruct({ old_value: i32, exchanged: bool }),
  u32: abstruct({ old_value: u32, exchanged: bool })
};
var atomicCompareExchangeWeak = dualImpl({
  name: "atomicCompareExchangeWeak",
  normalImpl: atomicNormalError,
  signature: (a) => {
    const inner = unwrapAtomic(a).inner.type === "u32" ? u32 : i32;
    return {
      argTypes: [a, inner, inner],
      returnType: AtomicCompareExchangeResults[inner.type]
    };
  },
  codegenImpl: (_ctx, [a, compare, value]) => stitch`atomicCompareExchangeWeak(&${derefSnippet(a)}, ${compare}, ${value})`,
  sideEffects: true
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/derivative.ts
var derivativeNormalError = "Derivative builtins are not allowed on the CPU";
var derivativeSignature = unifyRestrictedSignature([f32, vec2f, vec3f, vec4f]);
var dpdx = dualImpl({
  name: "dpdx",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (ctx, [value]) => ctx.gen.emitCall("dpdx", [], [value]),
  sideEffects: false
});
var dpdxCoarse = dualImpl({
  name: "dpdxCoarse",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (_ctx, [value]) => stitch`dpdxCoarse(${value})`,
  sideEffects: false
});
var dpdxFine = dualImpl({
  name: "dpdxFine",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (_ctx, [value]) => stitch`dpdxFine(${value})`,
  sideEffects: false
});
var dpdy = dualImpl({
  name: "dpdy",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (ctx, [value]) => ctx.gen.emitCall("dpdy", [], [value]),
  sideEffects: false
});
var dpdyCoarse = dualImpl({
  name: "dpdyCoarse",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (_ctx, [value]) => stitch`dpdyCoarse(${value})`,
  sideEffects: false
});
var dpdyFine = dualImpl({
  name: "dpdyFine",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (_ctx, [value]) => stitch`dpdyFine(${value})`,
  sideEffects: false
});
var fwidth = dualImpl({
  name: "fwidth",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (ctx, [value]) => ctx.gen.emitCall("fwidth", [], [value]),
  sideEffects: false
});
var fwidthCoarse = dualImpl({
  name: "fwidthCoarse",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (_ctx, [value]) => stitch`fwidthCoarse(${value})`,
  sideEffects: false
});
var fwidthFine = dualImpl({
  name: "fwidthFine",
  normalImpl: derivativeNormalError,
  signature: derivativeSignature,
  codegenImpl: (_ctx, [value]) => stitch`fwidthFine(${value})`,
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/texture.ts
function compactSnippetArgs(args) {
  return args.filter((arg) => arg !== void 0);
}
function sampleCpu(_texture, _sampler, _coords, _offsetOrArrayIndex, _maybeOffset) {
  throw new MissingCpuImplError(
    "Texture sampling relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureSample = dualImpl({
  name: "textureSample",
  normalImpl: sampleCpu,
  codegenImpl: (ctx, args) => ctx.gen.emitCall("textureSample", [], compactSnippetArgs(args)),
  signature: (...args) => {
    const isDepth = args[0].type.startsWith("texture_depth");
    return {
      argTypes: args,
      returnType: isDepth ? f32 : vec4f
    };
  },
  sideEffects: false
});
function sampleBiasCpu(_texture, _sampler, _coords, _biasOrArrayIndex, _biasOrOffset, _maybeOffset) {
  throw new MissingCpuImplError(
    "Texture sampling with bias relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureSampleBias = dualImpl({
  name: "textureSampleBias",
  normalImpl: sampleBiasCpu,
  codegenImpl: (ctx, args) => ctx.gen.emitCall("textureSampleBias", [], compactSnippetArgs(args)),
  signature: (...args) => ({
    argTypes: args,
    returnType: vec4f
  }),
  sideEffects: false
});
function sampleLevelCpu(_texture, _sampler, _coords, _level, _offsetOrArrayIndex, _maybeOffset) {
  throw new MissingCpuImplError(
    "Texture sampling relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureSampleLevel = dualImpl({
  name: "textureSampleLevel",
  normalImpl: sampleLevelCpu,
  codegenImpl: (ctx, args) => ctx.gen.emitCall("textureSampleLevel", [], compactSnippetArgs(args)),
  signature: (...args) => {
    const isDepth = args[0].type.startsWith("texture_depth");
    return {
      argTypes: args,
      returnType: isDepth ? f32 : vec4f
    };
  },
  sideEffects: false
});
function textureLoadCpu(_texture, _coords, _levelOrArrayIndex) {
  throw new MissingCpuImplError(
    "`textureLoad` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureLoad = dualImpl({
  name: "textureLoad",
  normalImpl: textureLoadCpu,
  codegenImpl: (ctx, args) => ctx.gen.emitCall("textureLoad", [], compactSnippetArgs(args)),
  signature: (...args) => {
    const texture = args[0];
    if (isWgslTexture(texture)) {
      const isDepth = texture.type.startsWith("texture_depth");
      const sampleType = texture.sampleType;
      return {
        argTypes: args,
        returnType: isDepth ? f32 : sampleType.type === "f32" ? vec4f : sampleType.type === "u32" ? vec4u : vec4i
      };
    }
    if (isWgslExternalTexture(texture)) {
      return {
        argTypes: args,
        returnType: vec4f
      };
    }
    const format = texture.format;
    const dataType = getTextureFormatInfo(format).vectorType;
    return {
      argTypes: args,
      returnType: dataType
    };
  },
  sideEffects: false
});
function textureStoreCpu(_texture, _coords, _arrayIndexOrValue, _maybeValue) {
  throw new MissingCpuImplError(
    "`textureStore` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureStore = dualImpl({
  name: "textureStore",
  normalImpl: textureStoreCpu,
  codegenImpl: (_ctx, args) => stitch`textureStore(${args})`,
  signature: (...args) => ({ argTypes: args, returnType: Void }),
  sideEffects: true
});
function textureDimensionsCpu(_texture, _level) {
  throw new MissingCpuImplError(
    "`textureDimensions` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureDimensions = dualImpl({
  name: "textureDimensions",
  normalImpl: textureDimensionsCpu,
  codegenImpl: (ctx, args) => ctx.gen.emitCall("textureDimensions", [], compactSnippetArgs(args)),
  signature: (...args) => {
    const dim = args[0].dimension;
    if (dim === "1d") {
      return {
        argTypes: args,
        returnType: u32
      };
    }
    if (dim === "3d") {
      return {
        argTypes: args,
        returnType: vec3u
      };
    }
    return {
      argTypes: args,
      returnType: vec2u
    };
  },
  sideEffects: false
});
function textureNumLayersCpu(_texture) {
  throw new MissingCpuImplError(
    "`textureNumLayers` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureNumLayers = dualImpl({
  name: "textureNumLayers",
  normalImpl: textureNumLayersCpu,
  codegenImpl: (_ctx, [texture]) => stitch`textureNumLayers(${texture})`,
  signature: (texture) => ({ argTypes: [texture], returnType: u32 }),
  sideEffects: false
});
function textureNumLevelsCpu(_texture) {
  throw new MissingCpuImplError(
    "`textureNumLevels` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureNumLevels = dualImpl({
  name: "textureNumLevels",
  normalImpl: textureNumLevelsCpu,
  codegenImpl: (_ctx, [texture]) => stitch`textureNumLevels(${texture})`,
  signature: (texture) => ({ argTypes: [texture], returnType: u32 }),
  sideEffects: false
});
function textureNumSamplesCpu(_texture) {
  throw new MissingCpuImplError(
    "`textureNumSamples` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureNumSamples = dualImpl({
  name: "textureNumSamples",
  normalImpl: textureNumSamplesCpu,
  codegenImpl: (_ctx, [texture]) => stitch`textureNumSamples(${texture})`,
  signature: (texture) => ({ argTypes: [texture], returnType: u32 }),
  sideEffects: false
});
var textureGatherCpu = (..._args) => {
  throw new Error(
    "Texture gather relies on GPU resources and cannot be executed outside of a draw call"
  );
};
var sampleTypeToVecType = {
  f32: vec4f,
  i32: vec4i,
  u32: vec4u
};
var textureGather = dualImpl({
  name: "textureGather",
  normalImpl: textureGatherCpu,
  codegenImpl: (_ctx, args) => stitch`textureGather(${args})`,
  signature: (...args) => {
    if (args[0].type.startsWith("texture")) {
      const [texture2, sampler3, coords2, _2, ...rest2] = args;
      const isArrayTexture2 = texture2.type === "texture_depth_2d_array" || texture2.type === "texture_depth_cube_array";
      const argTypes2 = isArrayTexture2 ? [texture2, sampler3, coords2, [u32, i32], ...rest2] : args;
      return { argTypes: argTypes2, returnType: vec4f };
    }
    const [_, texture, sampler2, coords, ...rest] = args;
    const isArrayTexture = texture.type === "texture_2d_array" || texture.type === "texture_cube_array";
    const argTypes = isArrayTexture ? [[u32, i32], texture, sampler2, coords, [u32, i32], ...rest] : [[u32, i32], texture, sampler2, coords, ...rest];
    return {
      argTypes,
      returnType: sampleTypeToVecType[texture.sampleType.type]
    };
  },
  sideEffects: false
});
function textureGatherCompareCpu(_texture, _sampler, _coords, _depthRefOrArrayIndex, _depthRefOrOffset, _maybeOffset) {
  throw new MissingCpuImplError(
    "`textureGatherCompare` relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureGatherCompare = dualImpl({
  name: "textureGatherCompare",
  normalImpl: textureGatherCompareCpu,
  codegenImpl: (_ctx, args) => stitch`textureGatherCompare(${args})`,
  signature: (...args) => {
    const texture = args[0];
    const isArrayTexture = texture.type === "texture_depth_2d_array" || texture.type === "texture_depth_cube_array";
    const [tex, sampler2, coords, _arrayIndex, ...rest] = args;
    return {
      argTypes: isArrayTexture ? [tex, sampler2, coords, [u32, i32], ...rest] : args,
      returnType: vec4f
    };
  },
  sideEffects: false
});
function textureSampleCompareCpu(_texture, _sampler, _coords, _depthRefOrArrayIndex, _depthRefOrOffset, _maybeOffset) {
  throw new MissingCpuImplError(
    "Texture comparison sampling relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureSampleCompare = dualImpl({
  name: "textureSampleCompare",
  normalImpl: textureSampleCompareCpu,
  codegenImpl: (_ctx, args) => stitch`textureSampleCompare(${args})`,
  signature: (...args) => ({
    argTypes: args,
    returnType: f32
  }),
  sideEffects: false
});
function textureSampleCompareLevelCpu(_texture, _sampler, _coords, _depthRefOrArrayIndex, _depthRefOrOffset, _maybeOffset) {
  throw new MissingCpuImplError(
    "Texture comparison sampling with level relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureSampleCompareLevel = dualImpl({
  name: "textureSampleCompareLevel",
  normalImpl: textureSampleCompareLevelCpu,
  codegenImpl: (ctx, args) => stitch`textureSampleCompareLevel(${args})`,
  signature: (...args) => ({
    argTypes: args,
    returnType: f32
  }),
  sideEffects: false
});
function textureSampleBaseClampToEdgeCpu(_texture, _sampler, _coords) {
  throw new MissingCpuImplError(
    "Texture sampling with base clamp to edge is not supported outside of GPU mode."
  );
}
function sampleGradCpu(_texture, _sampler, _coords, _ddxOrArrayIndex, _ddyOrDdx, _offsetOrDdy, _maybeOffset) {
  throw new MissingCpuImplError(
    "Texture sampling with gradients relies on GPU resources and cannot be executed outside of a draw call"
  );
}
var textureSampleGrad = dualImpl({
  name: "textureSampleGrad",
  normalImpl: sampleGradCpu,
  codegenImpl: (_ctx, args) => stitch`textureSampleGrad(${args})`,
  signature: (...args) => ({
    argTypes: args,
    returnType: vec4f
  }),
  sideEffects: false
});
var textureSampleBaseClampToEdge = dualImpl({
  name: "textureSampleBaseClampToEdge",
  normalImpl: textureSampleBaseClampToEdgeCpu,
  codegenImpl: (_ctx, args) => stitch`textureSampleBaseClampToEdge(${args})`,
  signature: (...args) => ({
    argTypes: args,
    returnType: vec4f
  }),
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/subgroup.ts
var errorMessage = "Subgroup operations can only be used in the GPU context.";
var subgroupAdd = dualImpl({
  name: "subgroupAdd",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupAdd(${arg})`,
  sideEffects: false
});
var subgroupExclusiveAdd = dualImpl({
  name: "subgroupExclusiveAdd",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupExclusiveAdd(${arg})`,
  sideEffects: false
});
var subgroupInclusiveAdd = dualImpl({
  name: "subgroupInclusiveAdd",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupInclusiveAdd(${arg})`,
  sideEffects: false
});
var subgroupAll = dualImpl({
  name: "subgroupAll",
  signature: { argTypes: [bool], returnType: bool },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupAll(${e})`,
  sideEffects: false
});
var subgroupAnd = dualImpl({
  name: "subgroupAnd",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupAnd(${e})`,
  sideEffects: false
});
var subgroupAny = dualImpl({
  name: "subgroupAny",
  signature: { argTypes: [bool], returnType: bool },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupAny(${e})`,
  sideEffects: false
});
var subgroupBallot = dualImpl({
  name: "subgroupBallot",
  signature: { argTypes: [bool], returnType: vec4u },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupBallot(${e})`,
  sideEffects: false
});
var subgroupBroadcast = dualImpl({
  name: "subgroupBroadcast",
  signature: (...args) => {
    const id = unify([args[1]], [i32, u32]);
    if (!id) {
      throw new Error(
        `subgroupBroadcast's second argument has to be compatible with i32 or u32. Got: ${args[1].type}`
      );
    }
    return { argTypes: [args[0], id[0]], returnType: args[0] };
  },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e, index]) => stitch`subgroupBroadcast(${e}, ${index})`,
  sideEffects: false
});
var subgroupBroadcastFirst = dualImpl({
  name: "subgroupBroadcastFirst",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupBroadcastFirst(${e})`,
  sideEffects: false
});
var subgroupElect = dualImpl({
  name: "subgroupElect",
  signature: { argTypes: [], returnType: bool },
  normalImpl: errorMessage,
  codegenImpl: () => stitch`subgroupElect()`,
  sideEffects: false
});
var subgroupMax = dualImpl({
  name: "subgroupMax",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupMax(${arg})`,
  sideEffects: false
});
var subgroupMin = dualImpl({
  name: "subgroupMin",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupMin(${arg})`,
  sideEffects: false
});
var subgroupMul = dualImpl({
  name: "subgroupMul",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupMul(${arg})`,
  sideEffects: false
});
var subgroupExclusiveMul = dualImpl({
  name: "subgroupExclusiveMul",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupExclusiveMul(${arg})`,
  sideEffects: false
});
var subgroupInclusiveMul = dualImpl({
  name: "subgroupInclusiveMul",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [arg]) => stitch`subgroupInclusiveMul(${arg})`,
  sideEffects: false
});
var subgroupOr = dualImpl({
  name: "subgroupOr",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupOr(${e})`,
  sideEffects: false
});
var subgroupShuffle = dualImpl({
  name: "subgroupShuffle",
  signature: (...args) => {
    const id = unify([args[1]], [i32, u32]);
    if (!id) {
      throw new Error(
        `subgroupShuffle's second argument has to be compatible with i32 or u32. Got: ${args[1].type}`
      );
    }
    return { argTypes: [args[0], id[0]], returnType: args[0] };
  },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e, index]) => stitch`subgroupShuffle(${e}, ${index})`,
  sideEffects: false
});
var subgroupShuffleDown = dualImpl({
  name: "subgroupShuffleDown",
  signature: (...args) => {
    const delta = unify([args[1]], [u32]);
    if (!delta) {
      throw new Error(
        `subgroupShuffleDown's second argument has to be compatible with u32. Got: ${args[1].type}`
      );
    }
    return { argTypes: [args[0], delta[0]], returnType: args[0] };
  },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e, delta]) => stitch`subgroupShuffleDown(${e}, ${delta})`,
  sideEffects: false
});
var subgroupShuffleUp = dualImpl({
  name: "subgroupShuffleUp",
  signature: (...args) => {
    const delta = unify([args[1]], [u32]);
    if (!delta) {
      throw new Error(
        `subgroupShuffleUp's second argument has to be compatible with u32. Got: ${args[1].type}`
      );
    }
    return { argTypes: [args[0], delta[0]], returnType: args[0] };
  },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e, delta]) => stitch`subgroupShuffleUp(${e}, ${delta})`,
  sideEffects: false
});
var subgroupShuffleXor = dualImpl({
  name: "subgroupShuffleXor",
  signature: (...args) => {
    const mask = unify([args[1]], [u32]);
    if (!mask) {
      throw new Error(
        `subgroupShuffleXor's second argument has to be compatible with u32. Got: ${args[1].type}`
      );
    }
    return { argTypes: [args[0], mask[0]], returnType: args[0] };
  },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e, mask]) => stitch`subgroupShuffleXor(${e}, ${mask})`,
  sideEffects: false
});
var subgroupXor = dualImpl({
  name: "subgroupXor",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`subgroupXor(${e})`,
  sideEffects: false
});
var quadBroadcast = dualImpl({
  name: "quadBroadcast",
  signature: (...args) => {
    const id = unify([args[1]], [i32, u32]);
    if (!id) {
      throw new Error(
        `quadBroadcast's second argument has to be compatible with i32 or u32. Got: ${args[1].type}`
      );
    }
    return { argTypes: [args[0], id[0]], returnType: args[0] };
  },
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e, id]) => stitch`quadBroadcast(${e}, ${id})`,
  sideEffects: false
});
var quadSwapDiagonal = dualImpl({
  name: "quadSwapDiagonal",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`quadSwapDiagonal(${e})`,
  sideEffects: false
});
var quadSwapX = dualImpl({
  name: "quadSwapX",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`quadSwapX(${e})`,
  sideEffects: false
});
var quadSwapY = dualImpl({
  name: "quadSwapY",
  signature: (arg) => ({ argTypes: [arg], returnType: arg }),
  normalImpl: errorMessage,
  codegenImpl: (_ctx, [e]) => stitch`quadSwapY(${e})`,
  sideEffects: false
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/extensions.ts
var extensionEnabled = comptime((extensionName) => {
  const resolutionCtx2 = getResolutionCtx();
  if (!resolutionCtx2) {
    throw new Error(
      "Functions using `extensionEnabled` cannot be called directly. Either generate WGSL from them, or use tgpu['~unstable'].simulate(...)"
    );
  }
  if (typeof extensionName !== "string" || !wgslEnableExtensions.includes(extensionName)) {
    throw new Error(
      `extensionEnabled has to be called with a string literal representing a valid WGSL extension name. Got: '${extensionName}'`
    );
  }
  return (resolutionCtx2.enableExtensions ?? []).includes(extensionName);
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/environment.ts
var impl = (() => false);
impl.toString = () => "isBeingTranspiled";
impl[$gpuCallable] = (_ctx, _args) => {
  return coerceToSnippet(true);
};
var isBeingTranspiled = impl;
var getTargetShaderLanguage = comptime((() => {
  const ctx = getResolutionCtx();
  if (!ctx) {
    return void 0;
  }
  return getExecMode().type !== "simulate" ? ctx.gen.languageKey : void 0;
}));
var getShaderStage = comptime(() => {
  const ctx = getResolutionCtx();
  if (!ctx) {
    return void 0;
  }
  return shaderStageSlot.$ ?? void 0;
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/typeOf.ts
var typeOf = (() => {
  const impl2 = (() => {
    throw new Error(
      "std.typeOf() cannot be called in JS, it can only be used in the GPU context. You can use std.isBeingTranspiled() to branch off and provide a fallback."
    );
  });
  setName(impl2, "typeOf");
  impl2.toString = () => "typeOf";
  impl2[$gpuCallable] = (_ctx, args) => {
    const [arg] = args;
    if (!arg || args.length > 1) {
      throw new Error(`std.typeOf() expects exactly one argument, got ${args.length}`);
    }
    const type = arg.dataType;
    if (!isWgslData(type)) {
      return coerceToSnippet(void 0);
    }
    return coerceToSnippet(type);
  };
  Object.defineProperty(impl2, $internal, { value: true });
  return impl2;
})();

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/std/comptime.ts
var isKnownAtComptime = /* @__PURE__ */ (() => {
  const impl2 = ((_value) => true);
  impl2.toString = () => "isKnownAtComptime";
  setName(impl2, "isKnownAtComptime");
  impl2[$gpuCallable] = (_ctx, [value]) => {
    if (!value) {
      throw new WgslTypeError("`std.isKnownAtComptime` was called without any arguments");
    }
    if (value.possibleSideEffects) {
      throw new WgslTypeError(
        "`std.isKnownAtComptime` received an argument with possible side effects. The expression is never emitted into the shader, so its side effects would silently not happen, and a side-effectful expression is never known at comptime anyway, so the result would always be `false`. Remove the check, and run the side effect as a separate statement if it is needed."
      );
    }
    return snip(
      asComptime(value) !== void 0,
      bool,
      /* origin */
      "constant",
      /* possibleSideEffects */
      false
    );
  };
  return impl2;
})();

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/common/index.ts
var common_exports = {};
__export(common_exports, {
  attachAutoResizer: () => attachAutoResizer,
  fullScreenTriangle: () => fullScreenTriangle,
  writeChannels: () => writeChannels,
  writeSoA: () => writeSoA
});

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/common/fullScreenTriangle.ts
var fullScreenTriangle = vertexFn({
  in: { vertexIndex: builtin.vertexIndex },
  out: { pos: builtin.position, uv: vec2f }
})`{
  const pos = array<vec2f, 3>(vec2f(-1, -1), vec2f(3, -1), vec2f(-1, 3));
  const uv = array<vec2f, 3>(vec2f(0, 1), vec2f(2, 1), vec2f(0, -1));

  return Out(vec4f(pos[in.vertexIndex], 0, 1), uv[in.vertexIndex]);
}`;

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/common/writeChannels.ts
function writeChannels(texture, channels, options = {}) {
  const writes = [];
  for (const to of ["r", "g", "b", "a"]) {
    const entry = channels[to];
    if (entry) {
      writes.push({
        ...resolveImageWrite(texture.props, entry.source, options),
        channel: { from: entry.from, to }
      });
    }
  }
  writeImages(texture[$soul].device, texture[$internal].materialize(), writes);
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/common/attachAutoResizer.ts
function getPhysicalSize(entry) {
  const dpcb = entry.devicePixelContentBoxSize?.[0];
  if (dpcb) {
    return [dpcb.inlineSize, dpcb.blockSize];
  }
  const dpr = window.devicePixelRatio || 1;
  const contentBoxSize = entry.contentBoxSize;
  const cb = Array.isArray(contentBoxSize) ? contentBoxSize[0] : contentBoxSize;
  if (cb) {
    return [cb.inlineSize * dpr, cb.blockSize * dpr];
  }
  return [entry.contentRect.width * dpr, entry.contentRect.height * dpr];
}
function getMaxCanvasSize(root) {
  try {
    return root.device.limits.maxTextureDimension2D;
  } catch {
    return 8192;
  }
}
function attachAutoResizer({
  root,
  canvas,
  onResize
}) {
  const maxSize = getMaxCanvasSize(root);
  const observer = new ResizeObserver((entries) => {
    for (const entry of entries) {
      const [width, height] = getPhysicalSize(entry);
      const target = entry.target;
      target.width = Math.max(1, Math.min(Math.round(width), maxSize));
      target.height = Math.max(1, Math.min(Math.round(height), maxSize));
      onResize?.();
    }
  });
  try {
    observer.observe(canvas, { box: "device-pixel-content-box" });
  } catch {
    try {
      observer.observe(canvas, { box: "content-box" });
    } catch {
      observer.observe(canvas);
    }
  }
  return {
    detach: () => {
      observer.disconnect();
    }
  };
}

// ../../third_party/tsl/software-mansion__TypeGPU/packages/typegpu/src/common/writeSoA.ts
function packedSchemaOf(schema) {
  const unpackedSchema = undecorate(schema);
  return isAtomic(unpackedSchema) ? unpackedSchema.inner : unpackedSchema;
}
function packedMatrixDimOf(schema) {
  return isMat3x3f(schema) ? 3 : isMat2x2f(schema) ? 2 : isMat(schema) ? 4 : void 0;
}
function packedSizeOf(schema) {
  const packedSchema = packedSchemaOf(schema);
  const matrixDim = packedMatrixDimOf(packedSchema);
  if (matrixDim) {
    return matrixDim * matrixDim * 4;
  }
  if (isWgslArray(packedSchema)) {
    return packedSchema.elementCount * packedSizeOf(packedSchema.elementType);
  }
  return sizeOf(packedSchema);
}
function computeSoAByteLength(arraySchema, soaData) {
  const structSchema = arraySchema.elementType;
  let inferredCount;
  for (const key in structSchema.propTypes) {
    const srcArray = soaData[key];
    const fieldSchema = structSchema.propTypes[key];
    if (srcArray === void 0 || fieldSchema === void 0) {
      continue;
    }
    const packedFieldSize = packedSizeOf(fieldSchema);
    if (packedFieldSize === 0) {
      continue;
    }
    const fieldElementCount = Math.floor(srcArray.byteLength / packedFieldSize);
    inferredCount = inferredCount === void 0 ? fieldElementCount : Math.min(inferredCount, fieldElementCount);
  }
  if (inferredCount === void 0) {
    return void 0;
  }
  const elementStride = strideOf(arraySchema);
  return inferredCount * elementStride;
}
function writePackedValue(target, schema, srcBytes, dstOffset, srcOffset) {
  const unpackedSchema = undecorate(schema);
  const packedSchema = isAtomic(unpackedSchema) ? unpackedSchema.inner : unpackedSchema;
  const matrixDim = packedMatrixDimOf(packedSchema);
  if (matrixDim) {
    const packedColumnSize = matrixDim * 4;
    const gpuColumnStride = roundUp(packedColumnSize, alignmentOf(schema));
    for (let col = 0; col < matrixDim; col++) {
      target.set(
        srcBytes.subarray(
          srcOffset + col * packedColumnSize,
          srcOffset + col * packedColumnSize + packedColumnSize
        ),
        dstOffset + col * gpuColumnStride
      );
    }
    return;
  }
  if (isWgslArray(unpackedSchema)) {
    const packedElementSize = packedSizeOf(unpackedSchema.elementType);
    const gpuElementStride = strideOf(unpackedSchema);
    for (let i = 0; i < unpackedSchema.elementCount; i++) {
      writePackedValue(
        target,
        unpackedSchema.elementType,
        srcBytes,
        dstOffset + i * gpuElementStride,
        srcOffset + i * packedElementSize
      );
    }
    return;
  }
  target.set(srcBytes.subarray(srcOffset, srcOffset + sizeOf(packedSchema)), dstOffset);
}
function scatterSoA(target, arraySchema, soaData, startOffset, endOffset) {
  const structSchema = arraySchema.elementType;
  const elementStride = strideOf(arraySchema);
  invariant(
    startOffset % elementStride === 0,
    `startOffset (${startOffset}) must be aligned to the element stride (${elementStride})`
  );
  const startElement = Math.floor(startOffset / elementStride);
  const endElement = Math.min(arraySchema.elementCount, Math.ceil(endOffset / elementStride));
  const elementCount = Math.max(0, endElement - startElement);
  const offsets = offsetsForProps(structSchema);
  for (const key in structSchema.propTypes) {
    const fieldSchema = structSchema.propTypes[key];
    if (fieldSchema === void 0) {
      continue;
    }
    const srcArray = soaData[key];
    invariant(srcArray !== void 0, `Missing SoA data for field '${key}'`);
    const fieldOffset = offsets[key]?.offset;
    invariant(fieldOffset !== void 0, `Field ${key} not found in struct schema`);
    const packedFieldSize = packedSizeOf(fieldSchema);
    const srcBytes = new Uint8Array(srcArray.buffer, srcArray.byteOffset, srcArray.byteLength);
    for (let i = 0; i < elementCount; i++) {
      writePackedValue(
        target,
        fieldSchema,
        srcBytes,
        (startElement + i) * elementStride + fieldOffset,
        i * packedFieldSize
      );
    }
  }
}
function assertAlignedWrite(buffer2, startOffset, endOffset) {
  const paddedEndOffset = endOffset === sizeOf(buffer2.dataType) ? roundUp(endOffset, 4) : endOffset;
  if (startOffset % 4 !== 0 || (paddedEndOffset - startOffset) % 4 !== 0) {
    throw new Error(
      `Cannot write to bytes ${startOffset}-${endOffset} of buffer '${getName(buffer2) ?? "<unnamed>"}'. WebGPU requires writes to start and end at a multiple of 4 bytes. Align the range to 4 bytes, write the whole buffer, or use 4-byte elements (e.g. d.u32 instead of d.u16).`
    );
  }
}
function writeSoA(buffer2, data, options) {
  const arrayBuffer = buffer2.arrayBuffer;
  const startOffset = options?.startOffset ?? 0;
  const bufferSize = sizeOf(buffer2.dataType);
  const naturalSize = computeSoAByteLength(
    buffer2.dataType,
    data
  );
  const endOffset = options?.endOffset ?? (naturalSize === void 0 ? bufferSize : Math.min(startOffset + naturalSize, bufferSize));
  if (buffer2.buffer.mapState !== "mapped") {
    assertAlignedWrite(buffer2, startOffset, endOffset);
  }
  scatterSoA(
    new Uint8Array(arrayBuffer),
    buffer2.dataType,
    data,
    startOffset,
    endOffset
  );
  buffer2.write(arrayBuffer, { startOffset, endOffset });
}

// entry.mjs
var entry_default = tgpu_exports;
export {
  MissingBindGroupsError,
  MissingImmediatesError,
  MissingSlotValueError,
  MissingVertexBuffersError,
  NotUniformError,
  ResolutionError,
  WgslGenerator,
  common_exports as common,
  data_exports as d,
  entry_default as default,
  isAccessor,
  isBindGroup,
  isBindGroupLayout,
  isBuffer,
  isBufferBinding,
  isBufferShorthand,
  isComparisonSampler,
  isComputePipeline,
  isImmediateVar,
  isLazy,
  isMutableAccessor,
  isMutableBinding,
  isPipeline,
  isQuerySet,
  isReadonlyBinding,
  isRenderPipeline,
  isSampler,
  isSlot,
  isTexture,
  isTgpuComputeFn,
  isTgpuFn,
  isTgpuFragmentFn,
  isTgpuVertexFn,
  isUniformBinding,
  isUsableAsIndex,
  isUsableAsRender,
  isUsableAsSampled,
  isUsableAsStorage,
  isUsableAsUniform,
  isUsableAsVertex,
  isVariable,
  isVertexLayout,
  patchArrayBuffer,
  readFromArrayBuffer,
  std_exports as std,
  tgpu_exports as tgpu,
  warn,
  writeToArrayBuffer
};
