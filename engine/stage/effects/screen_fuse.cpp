// Automatic single-pass WGSL fusion and static spill/bypass analysis powered by
// Dawn's Tint WGSL AST/Sem frontend (zero regex).
// 詳細: docs/design/effect_pipeline.md
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "base/hash.h"
#include "community/isf/wgsl_frontend.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"

namespace motolii {

namespace {

FusedScreen* get_or_build_fused(Stage& s, ScreenFx* const* nodes, size_t count,
                                bool foldToSrgb, bool foldToLinear,
                                bool foldFlat) {
  StageFxCache& cache = screen_cache(s);
  const uint8_t flags = (foldFlat ? 4u : (foldToSrgb ? 1u : 0u)) |
                        (foldToLinear ? 2u : 0u);
  uint64_t hash = fnv1a64(&flags, sizeof(flags));
  for (size_t k = 0; k < count; ++k) {
    hash = fnv1a64(nodes[k]->file, hash);
    hash = fnv1a64_mix(hash, 0xffu);
  }

  const auto [first, last] = cache.fused.equal_range(hash);
  for (auto it = first; it != last; ++it) {
    FusedScreen& cand = it->second;
    if (cand.flags != flags || cand.files.size() != count) continue;
    bool same = true;
    for (size_t k = 0; k < count; ++k) {
      if (cand.files[k] != nodes[k]->file) {
        same = false;
        break;
      }
    }
    if (same) return cand.pass ? &cand : nullptr;
  }

  FusedScreen& entry = cache.fused.emplace(hash, FusedScreen{})->second;
  entry.flags = flags;
  entry.files.reserve(count);
  for (size_t k = 0; k < count; ++k) entry.files.push_back(nodes[k]->file);

  std::string wgsl =
      "diagnostic(off, derivative_uniformity);\n"
      "diagnostic(off, chromium.unreachable_code);\n"
      "@group(0) @binding(0) var _m_tex: texture_2d<f32>;\n"
      "@group(0) @binding(1) var _m_samp: sampler;\n"
      "var<private> _m_in: vec4<f32>;\n";

  if (foldToSrgb || foldFlat) {
    wgsl +=
        "fn _m_to_srgb(p: vec4<f32>) -> vec4<f32> {\n"
        "  if (p.a <= 0.0) { return vec4<f32>(0.0); }\n"
        "  let c = clamp(p.rgb / p.a, vec3<f32>(0.0), vec3<f32>(1.0));\n"
        "  let t = select(1.055 * pow(c, vec3<f32>(1.0 / 2.4)) - 0.055, c * "
        "12.92, c <= vec3<f32>(0.0031308));\n"
        "  return vec4<f32>(t * p.a, p.a);\n"
        "}\n";
  }
  if (foldToLinear || foldFlat) {
    wgsl +=
        "fn _m_to_linear(p: vec4<f32>) -> vec4<f32> {\n"
        "  if (p.a <= 0.0) { return vec4<f32>(0.0); }\n"
        "  let c = clamp(p.rgb / p.a, vec3<f32>(0.0), vec3<f32>(1.0));\n"
        "  let t = select(pow((c + 0.055) / 1.055, vec3<f32>(2.4)), c / 12.92, "
        "c <= vec3<f32>(0.04045));\n"
        "  return vec4<f32>(t * p.a, p.a);\n"
        "}\n";
  }

  std::string bodies;
  std::string uniformFields;
  entry.offsets.assign(count, 0u);
  uint32_t offset = 0;
  if (foldFlat) {
    uniformFields +=
        "  @align(16) _flat_rect: vec4<f32>,\n"
        "  @align(16) _flat_wash: vec4<f32>,\n";
    offset = 32u;
  }

  for (size_t k = 0; k < count; ++k) {
    const ScreenFx& node = *nodes[k];
    std::string nodeBody, structType;
    if (!wgsl_emit_fused_node(node.wgsl, k, node.pointwiseSksl, node.sampleExpr,
                              node.uniformVar, node.uniformStruct, node.bytes,
                              nodeBody, structType)) {
      entry.failed = true;
      return nullptr;
    }
    bodies += nodeBody;
    if (!structType.empty() && node.bytes > 0) {
      offset = (offset + 15u) & ~15u;
      entry.offsets[k] = offset;
      uniformFields +=
          "  @align(16) _n" + std::to_string(k) + ": " + structType + ",\n";
      offset += node.bytes;
    }
  }
  entry.totalBytes = (offset + 15u) & ~15u;

  wgsl += bodies;
  if (entry.totalBytes > 0) {
    wgsl += "struct _M_U {\n" + uniformFields +
            "};\n@group(0) @binding(2) var<uniform> _m_u: _M_U;\n";
  }
  wgsl +=
      "@fragment fn main(@builtin(position) _frag: vec4<f32>, @location(0) "
      "_uv: vec2<f32>) -> @location(0) vec4<f32> {\n";
  if (foldFlat) {
    wgsl +=
        "  let _luv = (_uv - _m_u._flat_rect.xy) * _m_u._flat_rect.zw;\n"
        "  var _c: vec4<f32> = vec4<f32>(0.0);\n"
        "  if (_luv.x >= 0.0 && _luv.x <= 1.0 && _luv.y >= 0.0 && _luv.y <= "
        "1.0) {\n"
        "    let _d = textureSampleLevel(_m_tex, _m_samp, _luv, 0.0);\n"
        "    if (_d.a >= 0.004) {\n"
        "      if (_m_u._flat_wash.a > 0.0) {\n"
        "        let _lin = _m_to_linear(vec4<f32>(_d.rgb * _d.a, _d.a));\n"
        "        let _mix = mix(_lin.rgb, _m_u._flat_wash.rgb * _d.a, "
        "_m_u._flat_wash.a);\n"
        "        _c = _m_to_srgb(vec4<f32>(_mix, _d.a));\n"
        "      } else {\n"
        "        _c = vec4<f32>(_d.rgb * _d.a, _d.a);\n"
        "      }\n"
        "    }\n"
        "  }\n";
  } else {
    wgsl +=
        "  var _c: vec4<f32> = textureSampleLevel(_m_tex, _m_samp, _uv, "
        "0.0);\n";
    if (foldToSrgb) wgsl += "  _c = _m_to_srgb(_c);\n";
  }
  for (size_t k = 0; k < count; ++k) {
    wgsl += "  _m_in = _c; _c = _n" + std::to_string(k) +
            "_run(_frag, _uv);\n";
  }
  if (foldToLinear) wgsl += "  _c = _m_to_linear(_c);\n";
  wgsl += "  return _c;\n}\n";

  std::string why;
  if (!s.dawn) return nullptr;
  entry.pass = DawnPass::create(*s.dawn, "fused_fx", wgsl.c_str(), 1,
                                entry.totalBytes, {}, &why);
  if (!entry.pass) {
    std::fprintf(stderr, "fused fx fallback (%zu nodes): %s\n", count,
                 why.c_str());
    entry.failed = true;
    return nullptr;
  }
  return &entry;
}

}  // namespace

void screen_analyze_pointwise(ScreenFx& fx, const std::string& wgsl,
                              const WgslAnalysis* precomputed) {
  fx.fillsAlpha = false;
  WgslAnalysis localInfo;
  bool parsed = false;
  if (precomputed) {
    localInfo = *precomputed;
    parsed = true;
  } else {
    parsed = wgsl_analyze_shader(wgsl, fx.source, fx.spill, fx.alpha,
                                 (int)fx.passes.size(), fx.others, localInfo);
  }
  const WgslAnalysis& info = localInfo;
  if (fx.sampler != 0) {
    fx.fillsAlpha = parsed ? info.fillsAlpha : fx.source;
    return;
  }

  fx.pointwise = false;
  fx.pointwiseSksl = false;
  fx.preservesZeroAlpha = false;
  fx.preservesAlpha = false;
  fx.usesTime = false;
  fx.spillKind = ScreenFx::SpillKind::Unbounded;
  fx.spillField = -1;
  fx.spillScale = 1.f;
  fx.spillBase = 0.f;
  fx.spillCap = 0.f;
  fx.bypassField = -1;
  fx.bypassBelow = 0.f;
  fx.strengthField = -1;
  fx.strengthNeutral = 0.f;
  fx.strengthScale = 1.f;
  fx.sampleExpr.clear();

  if (parsed) {
    fx.usesTime = info.usesTime;
    if (fx.hasFrameRect && !info.usesFrameRect) fx.hasFrameRect = false;
  }

  // Explicit author directives (`// --pad:...`, `// --bypass:<param>`) take
  // priority so any custom WGSL/ISF/TSL shader can opt in with one line.
  const auto find_param_field = [&](const char* name) -> int {
    for (size_t i = 0; i < fx.fields.size(); ++i)
      if (fx.fields[i].kind == ScreenFx::FieldKind::Param &&
          fx.fields[i].floats == 1 && fx.fields[i].name == name)
        return (int)i;
    return -1;
  };
  if (!fx.bypassParam.empty()) {
    const int idx = find_param_field(fx.bypassParam.c_str());
    if (idx >= 0) fx.bypassField = idx, fx.bypassBelow = 0.f;
  }
  // Auto-resolve primary physical strength field & neutral value from shader
  // metadata (`// --bypass:` or `@range` min) for zero-ghost serial cascades.
  if (fx.bypassField >= 0) {
    fx.strengthField = fx.bypassField;
    fx.strengthNeutral = fx.bypassBelow;
  } else {
    auto lower_str = [](std::string s) {
      for (char& c : s)
        if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
      return s;
    };
    static const char* const kStrengthHints[] = {
        "amount",    "strength", "intensity", "radius",  "blocksize",
        "size",      "cell",     "segments",  "blur",    "scale",
        "spread",    "distance", "amplitude", "distort", "warp",
        "mix",       "factor",   "power",     "width",   "weight"};
    int bestField = -1;
    int bestRank = 1000;
    float bestNeutral = 0.f;
    for (const ScriptParameter& sp : fx.parameters) {
      const bool nonNeg = (sp.low >= 0.0 && sp.low < sp.high);
      const bool bipolar = (sp.low < 0.0 && sp.high > 0.0);
      if (sp.kind != "track" || (!nonNeg && !bipolar)) continue;
      const int idx = find_param_field(sp.name.c_str());
      if (idx < 0) continue;
      const std::string lowName = lower_str(sp.name);
      for (int r = 0; r < (int)(sizeof(kStrengthHints) / sizeof(kStrengthHints[0]));
           ++r) {
        if (lowName.find(kStrengthHints[r]) != std::string::npos) {
          if (r < bestRank) {
            bestRank = r;
            bestField = idx;
            bestNeutral = bipolar ? 0.f : (float)sp.low;
          }
          break;
        }
      }
    }
    if (bestField >= 0) {
      fx.strengthField = bestField;
      fx.strengthNeutral = bestNeutral;
    }
  }
  if (!fx.padSpec.empty()) {
    // Supported forms: "0", "<px>", "<param>", "<param>*<scale>+<base>:<cap>"
    std::string spec = fx.padSpec;
    float cap = 0.f;
    if (const size_t colon = spec.find(':'); colon != std::string::npos) {
      cap = (float)std::atof(spec.c_str() + colon + 1);
      spec.resize(colon);
    }
    char* endNum = nullptr;
    const double fixed = std::strtod(spec.c_str(), &endNum);
    if (endNum && *endNum == '\0') {
      if (fixed <= 0.0) {
        fx.spillKind = ScreenFx::SpillKind::Zero;
        fx.preservesZeroAlpha = true;
      } else {
        fx.spillKind = ScreenFx::SpillKind::FixedPx;
        fx.spillBase = (float)fixed;
        fx.spillCap = cap;
      }
    } else {
      float scale = 1.f, base = 0.f;
      std::string pname = spec;
      if (const size_t plus = pname.find('+'); plus != std::string::npos) {
        base = (float)std::atof(pname.c_str() + plus + 1);
        pname.resize(plus);
      }
      if (const size_t mul = pname.find('*'); mul != std::string::npos) {
        scale = (float)std::atof(pname.c_str() + mul + 1);
        pname.resize(mul);
      }
      const int idx = find_param_field(pname.c_str());
      if (idx >= 0) {
        fx.spillKind = ScreenFx::SpillKind::ParamPx;
        fx.spillField = idx;
        fx.spillScale = scale;
        fx.spillBase = base;
        fx.spillCap = cap;
      }
    }
  }

  if (!parsed) {
    fx.fillsAlpha = fx.source;
    return;
  }

  if (!fx.spill && !fx.alpha && !fx.source && fx.historyFrames == 0 &&
      fx.others.empty() && fx.layered == 0 &&
      fx.spillKind == ScreenFx::SpillKind::Unbounded && !fx.hasFrameRect &&
      fx.passes.empty() && fx.textureCount == 1) {
    if (info.earlyZeroFilter && info.premulReturn) {
      fx.preservesZeroAlpha = true;
      fx.spillKind = ScreenFx::SpillKind::Zero;
    }
  }

  if (!fx.passes.empty() || fx.historyFrames != 0 || !fx.others.empty() ||
      fx.textureCount != 1 || fx.source || fx.layered != 0 ||
      info.hasForbiddenTextureOp) {
    fx.fillsAlpha = info.fillsAlpha;
    return;
  }

  if (info.pointwise) {
    fx.pointwise = true;
    fx.pointwiseSksl = info.pointwiseSksl;
    fx.sampleExpr = info.sampleExpr;
    if (!fx.spill && !fx.alpha && !fx.source) {
      if (info.preservesAlpha) fx.preservesAlpha = true;
      if (info.preservesZeroAlpha &&
          fx.spillKind == ScreenFx::SpillKind::Unbounded) {
        fx.preservesZeroAlpha = true;
        fx.spillKind = ScreenFx::SpillKind::Zero;
      }
    }
  }
  fx.fillsAlpha = info.fillsAlpha && !fx.preservesZeroAlpha &&
                  !fx.preservesAlpha;
}

bool screen_draw_fused(Stage& s, ScreenStack& st, ScreenFx* const* nodes,
                       size_t count, bool foldToSrgb, bool foldToLinear,
                       filament::Texture* from, filament::RenderTarget* to,
                       const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                       bool over, const float* flatRect,
                       const float* flatWash) {
  if (count == 0 || !s.dawn) return false;
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  WGPUTexture fromW = stage_wgpu_of(s, from);
  WGPUTexture toW = stage_wgpu_of(s, to);
  if (!fromW || !toW) return false;
  const bool foldFlat = flatRect != nullptr;
  FusedScreen* fused =
      get_or_build_fused(s, nodes, count, foldToSrgb, foldToLinear, foldFlat);
  if (!fused || !fused->pass) return false;

  float stackPacked[256];
  std::vector<float> heapPacked;
  float* packedPtr = nullptr;
  if (fused->totalBytes > 0) {
    if (fused->totalBytes <= sizeof(stackPacked)) {
      std::memset(stackPacked, 0, fused->totalBytes);
      packedPtr = stackPacked;
    } else {
      heapPacked.assign(fused->totalBytes / 4, 0.f);
      packedPtr = heapPacked.data();
    }
    if (foldFlat) {
      std::memcpy(packedPtr, flatRect, 4 * sizeof(float));
      if (flatWash) std::memcpy(packedPtr + 4, flatWash, 4 * sizeof(float));
    }
    for (size_t k = 0; k < count; ++k) {
      ScreenFx& fx = *nodes[k];
      std::copy(fx.source ? st.own : st.frame,
                (fx.source ? st.own : st.frame) + 4, fx.frame);
      std::copy(fx.frame, fx.frame + 4, fx.pass);
      if (fx.bytes > 0) {
        if (fx.paramBufFrame == s.frameCount && fx.paramBufW == w &&
            fx.paramBufH == h && fx.paramBufPass == 0 &&
            fx.paramBuf.size() == fx.bytes / 4) {
          std::memcpy(packedPtr + fused->offsets[k] / 4, fx.paramBuf.data(),
                      fx.bytes);
        } else {
          screen_fill_parameters(s, fx, numbers,
                                 packedPtr + fused->offsets[k] / 4, 0, w, h);
        }
      }
    }
  }
  DawnDrawOptions opts{};
  opts.uniform_data = packedPtr;
  opts.uniform_bytes = fused->totalBytes;
  opts.blend_override = (int)(over ? DawnBlend::AlphaOver : DawnBlend::Replace);
  opts.clear_target = !over;
  return fused->pass->draw_ex(*s.dawn, &fromW, 1, toW, opts);
}

}  // namespace motolii
