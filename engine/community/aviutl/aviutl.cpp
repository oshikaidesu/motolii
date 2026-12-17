// AviUtl/AviUtl2 script parsing and HLSL/GLSL-to-WGSL compilation (glslang + Tint, zero regex).
#include "community/aviutl/aviutl.h"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <iconv.h>
#endif

#include "SPIRV/GlslangToSpv.h"
#include "base/file_read.h"
#include "base/text_util.h"
#include "community/isf/tint_edit.h"
#include "glslang/Public/ShaderLang.h"
#include "sca/builtinResource.h"
#include "spirv-tools/optimizer.hpp"
#include "src/tint/lang/core/ir/module.h"
#include "src/tint/lang/core/type/array.h"
#include "src/tint/lang/core/type/i32.h"
#include "src/tint/lang/core/type/matrix.h"
#include "src/tint/lang/core/type/sampler.h"
#include "src/tint/lang/core/type/struct.h"
#include "src/tint/lang/core/type/u32.h"
#include "src/tint/lang/core/type/vector.h"
#include "src/tint/lang/spirv/reader/reader.h"
#include "src/tint/lang/wgsl/ast/binding_attribute.h"
#include "src/tint/lang/wgsl/ast/call_expression.h"
#include "src/tint/lang/wgsl/ast/function.h"
#include "src/tint/lang/wgsl/ast/group_attribute.h"
#include "src/tint/lang/wgsl/ast/identifier.h"
#include "src/tint/lang/wgsl/ast/identifier_expression.h"
#include "src/tint/lang/wgsl/ast/module.h"
#include "src/tint/lang/wgsl/ast/var.h"
#include "src/tint/lang/wgsl/program/program.h"
#include "src/tint/lang/wgsl/reader/reader.h"
#include "src/tint/lang/wgsl/sem/builtin_fn.h"
#include "src/tint/lang/wgsl/sem/call.h"
#include "src/tint/lang/wgsl/sem/variable.h"
#include "src/tint/lang/wgsl/writer/writer.h"

namespace motolii {
namespace {

namespace ast = tint::ast;
namespace sem = tint::sem;
namespace ty = tint::core::type;
using tint_edit::apply_edits;
using tint_edit::attr_span;
using tint_edit::Edit;
using tint_edit::LineIndex;

std::vector<std::string> split_csv(const std::string& s, bool trim) {
  std::vector<std::string> out;
  std::stringstream ss(s);
  for (std::string part; std::getline(ss, part, ',');)
    out.push_back(trim ? trim_ascii(part) : part);
  return out;
}

std::string strip_suffix(std::string s, std::string_view suf) {
  if (s.size() > suf.size() && s.compare(s.size() - suf.size(), suf.size(), suf) == 0)
    s.resize(s.size() - suf.size());
  return s;
}

// Parses `--<kind>(@<ident>|<digit>):<rest>` directive header without regex.
bool parse_aviutl_directive(const std::string& line,
                            const std::vector<std::string_view>& allowedKinds,
                            std::string& kind, std::string& varName,
                            bool& named, std::string& rest) {
  if (line.size() < 4 || line[0] != '-' || line[1] != '-') return false;
  std::string_view sv(line);
  if (!sv.empty() && sv.back() == '\r') sv.remove_suffix(1);
  for (std::string_view k : allowedKinds) {
    const size_t p0 = 2 + k.size();
    if (sv.size() <= p0 || sv.substr(2, k.size()) != k) continue;
    if (sv[p0] == '@') {
      size_t p = p0 + 1;
      while (p < sv.size() && is_ident_char(sv[p])) ++p;
      if (p == p0 + 1 || p >= sv.size() || sv[p] != ':') continue;
      kind = std::string(k);
      varName = std::string(sv.substr(p0 + 1, p - p0 - 1));
      named = true;
      rest = std::string(sv.substr(p + 1));
      return true;
    }
    if (std::isdigit((unsigned char)sv[p0]) && p0 + 1 < sv.size() && sv[p0 + 1] == ':') {
      kind = std::string(k);
      varName = std::string(k) + sv[p0];
      named = false;
      rest = std::string(sv.substr(p0 + 2));
      return true;
    }
  }
  return false;
}

// Strips trailing `(_\d+)+` suffixes that Tint appends to unique struct names.
std::string strip_numeric_suffixes(std::string name) {
  for (size_t u = name.rfind('_'); u != std::string::npos && u + 1 < name.size();
       u = name.rfind('_')) {
    if (!std::all_of(name.begin() + (ptrdiff_t)u + 1, name.end(),
                     [](unsigned char c) { return std::isdigit(c) != 0; }))
      break;
    name.resize(u);
  }
  return name;
}

bool is_valid_utf8(const std::string& s) {
  const auto* p = (const unsigned char*)s.data();
  for (size_t i = 0, n = s.size(); i < n;) {
    const unsigned char c = p[i];
    if (c < 0x80) {
      ++i;
      continue;
    }
    const size_t len = (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 0;
    if (!len || i + len > n) return false;
    uint32_t cp = c & (0xFFu >> (len + 1));
    for (size_t k = 1; k < len; ++k) {
      if ((p[i + k] & 0xC0) != 0x80) return false;
      cp = (cp << 6) | (p[i + k] & 0x3F);
    }
    if ((len == 2 && cp < 0x80) || (len == 3 && cp < 0x800) ||
        (len == 4 && (cp < 0x10000 || cp > 0x10FFFF)) || (cp >= 0xD800 && cp <= 0xDFFF))
      return false;
    i += len;
  }
  return true;
}

bool is_plain_number(const std::string& s, double* out) {
  if (s.empty()) return false;
  char* end = nullptr;
  const double v = std::strtod(s.c_str(), &end);
  if (end == s.c_str() || !std::isfinite(v)) return false;
  while (*end && std::isspace((unsigned char)*end)) ++end;
  if (*end != '\0') return false;
  if (out) *out = v;
  return true;
}

ScriptParameter make_param(std::string name, std::string label, std::string kind,
                           double low, double high, double usual, double step,
                           std::string group, std::string words = "") {
  ScriptParameter p;
  p.name = std::move(name);
  p.label = std::move(label);
  p.kind = std::move(kind);
  p.low = low;
  p.high = high;
  p.usual = usual;
  p.step = step;
  p.words = std::move(words);
  p.group = std::move(group);
  return p;
}

struct ParsedWgsl {
  std::string code;
  std::unique_ptr<tint::Source::File> file;
  tint::Program prog;
};

// Shared glslang -> SPIR-V -> legalized SPIR-V pipeline for HLSL and GLSL.
bool compile_fragment_spv(const std::string& source, glslang::EShSource lang,
                          int version, const char* entry, bool hlslShifts,
                          bool validatePreLegal, std::vector<uint32_t>& spv,
                          std::string& why) {
  static std::once_flag once;
  std::call_once(once, [] { glslang::InitializeProcess(); });
  const char* tag = lang == glslang::EShSourceHlsl ? "HLSL: " : "GLSL: ";
  glslang::TShader s(EShLangFragment);
  const char* src = source.c_str();
  s.setStrings(&src, 1);
  s.setEntryPoint(entry);
  s.setSourceEntryPoint(entry);
  s.setEnvInput(lang, EShLangFragment, glslang::EShClientVulkan, version);
  s.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_1);
  s.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_3);
  if (hlslShifts) {
    s.setShiftBinding(glslang::EResTexture, 0);
    s.setShiftBinding(glslang::EResSampler, 128);
    s.setShiftBinding(glslang::EResUbo, 144);
  }
  s.setAutoMapBindings(true);
  s.setAutoMapLocations(true);
  const EShMessages msg = EShMessages(
      EShMsgSpvRules | EShMsgVulkanRules |
      (lang == glslang::EShSourceHlsl ? EShMsgReadHlsl : EShMsgDefault));
  if (!s.parse(&DefaultTBuiltInResource, version, false, msg))
    return why = std::string(tag) + s.getInfoLog(), false;
  glslang::TProgram program;
  program.addShader(&s);
  if (!program.link(msg) || !program.mapIO())
    return why = std::string(tag) + program.getInfoLog(), false;
  glslang::GlslangToSpv(*program.getIntermediate(EShLangFragment), spv);
  if (validatePreLegal) {
    spvtools::SpirvTools check(SPV_ENV_VULKAN_1_1);
    std::string said;
    check.SetMessageConsumer([&](spv_message_level_t, const char*,
                                 const spv_position_t&, const char* m) {
      if (said.empty()) said = m;
    });
    spvtools::ValidatorOptions before;
    before.SetBeforeHlslLegalization(true);
    if (!check.Validate(spv.data(), spv.size(), before))
      return why = "SPIR-V: " + said.substr(0, said.find('\n')), false;
  }
  spvtools::Optimizer legal(SPV_ENV_VULKAN_1_1);
  legal.RegisterLegalizationPasses();
  spvtools::OptimizerOptions unchecked;
  unchecked.set_run_validator(false);
  std::vector<uint32_t> built;
  if (legal.Run(spv.data(), spv.size(), &built, unchecked)) spv.swap(built);
  return true;
}

bool spv_to_tint_program(const std::vector<uint32_t>& spv, tint::Program& out,
                         tint::wgsl::writer::Options& opts, std::string& why) {
  auto ir = tint::spirv::reader::ReadIR(spv);
  if (ir != tint::Success) return why = "SPIR-V: " + ir.Failure().reason, false;
  opts.allow_non_uniform_derivatives = true;
  auto built = tint::wgsl::writer::ProgramFromIR(ir.Get(), opts);
  if (built != tint::Success) return why = "WGSL: " + built.Failure().reason, false;
  out = std::move(built.Get());
  return true;
}

bool generate_and_parse_wgsl(const tint::Program& p,
                             const tint::wgsl::writer::Options& opts,
                             const char* fileName, ParsedWgsl& out,
                             std::string& why) {
  auto wgsl = tint::wgsl::writer::Generate(p, opts);
  if (wgsl != tint::Success) return why = "WGSL: " + wgsl.Failure().reason, false;
  out.code = std::move(wgsl->wgsl);
  out.file = std::make_unique<tint::Source::File>(fileName, out.code);
  out.prog = tint::wgsl::reader::Parse(out.file.get());
  if (!out.prog.IsValid())
    return why = "WGSL: " + out.prog.Diagnostics().Str(), false;
  return true;
}

const sem::GlobalVariable* find_uniform_var(const tint::Program& p, uint32_t binding) {
  for (const auto* g : p.AST().GlobalVariables()) {
    const auto* v = p.Sem().Get<sem::GlobalVariable>(g);
    if (v && v->AddressSpace() == tint::core::AddressSpace::kUniform &&
        v->Attributes().binding_point &&
        v->Attributes().binding_point->binding == binding)
      return v;
  }
  return nullptr;
}

void rewrite_binding_attrs(const std::string& code, const LineIndex& idx,
                           const ast::Variable* g, int newBinding,
                           std::vector<Edit>& edits) {
  for (const auto* attr : g->attributes) {
    if (attr->Is<ast::GroupAttribute>()) {
      auto [ab, ae] = attr_span(code, idx, attr);
      edits.push_back({ab, ae, newBinding < 0 ? "" : "@group(0) "});
    } else if (attr->Is<ast::BindingAttribute>()) {
      auto [ab, ae] = attr_span(code, idx, attr);
      edits.push_back({ab, ae,
                       newBinding < 0 ? "" : "@binding(" + std::to_string(newBinding) + ") "});
    }
  }
}

void rename_fragment_main(const tint::Program& wp, const LineIndex& idx,
                          std::vector<Edit>& edits) {
  for (const auto* fn : wp.AST().Functions()) {
    if (fn->PipelineStage() == ast::PipelineStage::kFragment) {
      auto [fb, fe] = idx.span(fn->name->source.range);
      edits.push_back({fb, fe, "main"});
      break;
    }
  }
}

using AviutlOffsets = std::map<std::string, std::vector<uint32_t>>;

bool aviutl_place(const ty::Type* t, uint32_t from, uint32_t to,
                  const AviutlOffsets& hlsl, AviutlShader& sh) {
  if (t->Is<ty::Vector>() || t->IsScalar()) {
    sh.from.push_back(from);
    sh.to.push_back(to);
    sh.count.push_back(t->Is<ty::Vector>() ? t->As<ty::Vector>()->Width() : 1);
    return true;
  }
  if (const auto* m = t->As<ty::Matrix>()) {
    for (uint32_t c = 0; c < m->Columns(); ++c)
      aviutl_place(m->ColumnType(), from + 16 * c, to + m->ColumnStride() * c, hlsl, sh);
    return true;
  }
  if (const auto* a = t->As<ty::Array>(); a && a->ConstantCount()) {
    for (uint32_t i = 0; i < *a->ConstantCount(); ++i)
      if (!aviutl_place(a->ElemType(), from + 16 * i, to + a->ImplicitStride() * i, hlsl, sh))
        return false;
    return true;
  }
  if (const auto* st = t->As<ty::Struct>()) {
    const std::string name = st->Name().Name();
    if (name.rfind("tint_", 0) == 0 && st->Members().Length() == 1)
      return aviutl_place(st->Members()[0]->Type(), from,
                          to + st->Members()[0]->Offset(), hlsl, sh);
    auto at = hlsl.find(name);
    if (at == hlsl.end()) at = hlsl.find(strip_numeric_suffixes(name));
    if (at == hlsl.end() || at->second.size() != st->Members().Length()) return false;
    for (const auto* m : st->Members())
      if (!aviutl_place(m->Type(), from + at->second[m->Index()], to + m->Offset(), hlsl, sh))
        return false;
    return true;
  }
  return false;
}

AviutlShader aviutl_make(const std::string& hlsl, const std::string& entry, bool clip) {
  AviutlShader sh;
  std::vector<uint32_t> spv;
  if (!compile_fragment_spv(hlsl, glslang::EShSourceHlsl, 100, entry.c_str(),
                            true, true, spv, sh.why))
    return sh;

  std::map<uint32_t, std::string> names;
  std::map<uint32_t, std::map<uint32_t, uint32_t>> offsets;
  for (size_t i = 5; i < spv.size() && spv[i] >> 16;) {
    const uint32_t n = spv[i] >> 16, op = spv[i] & 0xffff;
    if (i + n > spv.size()) break;
    if (op == 5 && n > 2)
      names[spv[i + 1]] = std::string((const char*)&spv[i + 2],
                                      strnlen((const char*)&spv[i + 2], 4 * (n - 2)));
    if (op == 72 && n > 4 && spv[i + 3] == 35)
      offsets[spv[i + 1]][spv[i + 2]] = spv[i + 4];
    if (op == 30 && n == 2) return sh.why = "not yet: an empty struct", sh;
    i += n;
  }
  AviutlOffsets hlslAt;
  for (const auto& [id, at] : offsets)
    for (const auto& [k, o] : at) hlslAt[names[id]].resize(k + 1), hlslAt[names[id]][k] = o;

  tint::Program p;
  tint::wgsl::writer::Options o;
  if (!spv_to_tint_program(spv, p, o, sh.why)) return sh;
  if (const auto* uv = find_uniform_var(p, 144)) {
    const auto* st = uv->Type()->UnwrapRef()->As<ty::Struct>();
    sh.bytes = st ? st->Size() : 0;
    if (!st || !aviutl_place(st, 0, 0, hlslAt, sh))
      return sh.why = "not yet: constants of their kind", sh;
  }

  ParsedWgsl parsed;
  if (!generate_and_parse_wgsl(p, o, "aviutl.wgsl", parsed, sh.why)) return sh;
  const LineIndex idx(parsed.code);

  int most = 0;
  for (const auto* g : parsed.prog.AST().GlobalVariables()) {
    const auto* v = parsed.prog.Sem().Get<sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point ||
        v->AddressSpace() == tint::core::AddressSpace::kUniform)
      continue;
    const int b = (int)v->Attributes().binding_point->binding;
    if (b >= 144)
      return sh.why = "not yet: a resource of its kind (binding " + std::to_string(b) + ")", sh;
    most = std::max(most, b % 128 + 1);
  }
  sh.textureCount = std::max(1, most);
  if (sh.textureCount > 16)
    return sh.why = "not yet: " + std::to_string(sh.textureCount) +
                    " textures read at once, Filament's WebGPU takes 16",
           sh;

  std::vector<Edit> edits;
  for (const auto* g : parsed.prog.AST().GlobalVariables()) {
    const auto* v = parsed.prog.Sem().Get<sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point) continue;
    const bool isUniform = v->AddressSpace() == tint::core::AddressSpace::kUniform;
    const int b = (int)v->Attributes().binding_point->binding;
    if (isUniform && b != 144) {
      // Unbound secondary cbuffer (e.g. $Global) -> zero-initialized private var.
      rewrite_binding_attrs(parsed.code, idx, g, -1, edits);
      auto [vb, ve] = idx.span(g->source.range);
      if (const size_t uPos = parsed.code.find("uniform", vb);
          uPos != std::string::npos && uPos < ve)
        edits.push_back({uPos, uPos + 7, "private"});
      continue;
    }
    const int newBinding =
        isUniform ? 2 * sh.textureCount : (b < 128 ? 2 * b : 2 * (b - 128) + 1);
    rewrite_binding_attrs(parsed.code, idx, g, newBinding, edits);
  }
  rename_fragment_main(parsed.prog, idx, edits);

  if (clip) {
    for (const auto* node : parsed.prog.ASTNodes().Objects()) {
      const auto* call = node->As<ast::CallExpression>();
      const auto* semCall =
          call && call->target ? parsed.prog.Sem().Get<sem::Call>(call) : nullptr;
      const auto* bi = semCall ? semCall->Target()->As<sem::BuiltinFn>() : nullptr;
      if (!bi) continue;
      if (bi->Fn() == tint::wgsl::BuiltinFn::kTextureSample ||
          bi->Fn() == tint::wgsl::BuiltinFn::kTextureSampleLevel) {
        auto [tb, te] = idx.span(call->target->source.range);
        edits.push_back({tb, te,
                         bi->Fn() == tint::wgsl::BuiltinFn::kTextureSample
                             ? "aviutl_clip"
                             : "aviutl_clipLevel"});
      }
    }
  }

  sh.wgsl = apply_edits(parsed.code, std::move(edits));
  if (clip) {
    sh.wgsl +=
        "\nfn aviutl_clipLevel(t: texture_2d<f32>, s: sampler, c: vec2f, l: f32) -> vec4f {\n"
        "  let n = vec2f(textureDimensions(t, 0));\n"
        "  let w = clamp(c * n + 0.5, vec2f(0.0), vec2f(1.0)) * "
        "clamp((1.0 - c) * n + 0.5, vec2f(0.0), vec2f(1.0));\n"
        "  return textureSampleLevel(t, s, c, l) * w.x * w.y;\n}\n"
        "fn aviutl_clip(t: texture_2d<f32>, s: sampler, c: vec2f) -> vec4f { "
        "return aviutl_clipLevel(t, s, c, 0.0); }\n";
  }
  return sh;
}

// Rewrites desktop GLSL 460 (GLShaderKit) into Vulkan GLSL 460 by packing bare
// non-sampler uniforms into std140 UBO binding=144 and assigning explicit bindings.
std::string glsk_to_vulkan_glsl(const std::string& raw) {
  std::string src = raw;
  if (src.rfind("\xEF\xBB\xBF", 0) == 0) src.erase(0, 3);
  std::string out;
  out.reserve(src.size() + 256);
  std::vector<std::string> uboDecls;
  int nextTexBinding = 0, braceDepth = 0;
  size_t versionInsertPos = std::string::npos;

  auto skipWs = [&](size_t i) {
    while (i < src.size() && std::isspace((unsigned char)src[i])) ++i;
    return i;
  };
  auto isWord = [&](size_t i, std::string_view w) {
    return i + w.size() <= src.size() && src.compare(i, w.size(), w) == 0 &&
           (i == 0 || !is_ident_char(src[i - 1])) &&
           (i + w.size() == src.size() || !is_ident_char(src[i + w.size()]));
  };
  auto copySpan = [&](size_t i, size_t end) { return out.append(src, i, end - i), end; };

  for (size_t i = 0; i < src.size();) {
    if (i + 1 < src.size() && src[i] == '/' && (src[i + 1] == '/' || src[i + 1] == '*')) {
      const bool line = src[i + 1] == '/';
      const size_t e = line ? src.find('\n', i) : src.find("*/", i + 2);
      i = copySpan(i, e == std::string::npos ? src.size() : e + (line ? 1 : 2));
      continue;
    }
    if (src[i] == '#' && (i == 0 || src[i - 1] == '\n')) {
      const size_t e = src.find('\n', i);
      const size_t end = e == std::string::npos ? src.size() : e + 1;
      const bool isVer = std::string_view(src).substr(i, end - i).find("#version") !=
                         std::string_view::npos;
      i = copySpan(i, end);
      if (isVer && versionInsertPos == std::string::npos) versionInsertPos = out.size();
      continue;
    }
    if (src[i] == '{' || src[i] == '}') {
      braceDepth = src[i] == '{' ? braceDepth + 1 : std::max(0, braceDepth - 1);
      out.push_back(src[i++]);
      continue;
    }
    if (braceDepth == 0 && isWord(i, "in")) {
      const size_t semi = src.find(';', i), open = src.find('{', i);
      if (semi != std::string::npos && (open == std::string::npos || semi < open)) {
        const std::string stmt = src.substr(i, semi - i + 1);
        if (stmt.find("TexCoord") != std::string::npos &&
            out.rfind("layout") < (out.size() > 32 ? out.size() - 32 : 0)) {
          out += "layout(location = 0) " + stmt;
          i = semi + 1;
          continue;
        }
      }
    }
    if (braceDepth == 0 && (isWord(i, "uniform") || isWord(i, "layout"))) {
      const size_t start = i;
      int explicitBinding = -1;
      bool isLayoutUniform = false;
      if (isWord(i, "layout")) {
        const size_t p = skipWs(i + 6);
        const size_t close =
            (p < src.size() && src[p] == '(') ? src.find(')', p) : std::string::npos;
        if (close != std::string::npos) {
          const std::string lay = src.substr(p + 1, close - p - 1);
          if (const size_t bp = lay.find("binding"); bp != std::string::npos)
            if (const size_t eq = lay.find('=', bp); eq != std::string::npos)
              explicitBinding = std::atoi(lay.c_str() + eq + 1);
          if (const size_t after = skipWs(close + 1); isWord(after, "uniform")) {
            isLayoutUniform = true;
            i = after;
          }
        }
      }
      const size_t semi = isWord(i, "uniform") ? src.find(';', i) : std::string::npos;
      const size_t open = semi != std::string::npos ? src.find('{', i) : std::string::npos;
      if (semi != std::string::npos && (open == std::string::npos || semi < open)) {
        const std::string body = trim_ascii(src.substr(i + 7, semi - (i + 7)));
        if (body.find("sampler") != std::string::npos ||
            body.find("image2D") != std::string::npos) {
          int bind = explicitBinding >= 0 ? explicitBinding : nextTexBinding;
          if (explicitBinding < 0) {
            if (const size_t tp = body.find("texture");
                tp != std::string::npos && tp + 7 < body.size() &&
                std::isdigit((unsigned char)body[tp + 7]))
              bind = body[tp + 7] - '0';
          }
          nextTexBinding = std::max(nextTexBinding, bind + 1);
          out += "layout(binding = " + std::to_string(bind) + ") uniform " + body + ";";
        } else if (body.find('=') != std::string::npos) {
          out += "const " + body + ";";
        } else {
          uboDecls.push_back("  " + body + ";");
        }
        i = semi + 1;
        continue;
      }
      if (isLayoutUniform) i = start;
    }
    out.push_back(src[i++]);
  }

  if (versionInsertPos == std::string::npos) {
    constexpr std::string_view kVer = "#version 460 core\n";
    out.insert(0, kVer);
    versionInsertPos = kVer.size();
  }
  if (!uboDecls.empty()) {
    std::string block = "\nlayout(std140, binding = 144) uniform _GlskUbo {\n";
    for (const auto& d : uboDecls) block += d + "\n";
    out.insert(versionInsertPos, block + "};\n");
  }
  return out;
}

AviutlGlslShader aviutl_glsl_make(const std::string& rawGlsl) {
  AviutlGlslShader sh;
  std::vector<uint32_t> spv;
  if (!compile_fragment_spv(glsk_to_vulkan_glsl(rawGlsl), glslang::EShSourceGlsl,
                            460, "main", false, false, spv, sh.why))
    return sh;

  tint::Program p;
  tint::wgsl::writer::Options o;
  if (!spv_to_tint_program(spv, p, o, sh.why)) return sh;

  auto scalarKind = [](const ty::Type* t) -> uint8_t {
    return t->Is<ty::I32>() ? 1 : t->Is<ty::U32>() ? 2 : 0;
  };
  if (const auto* uv = find_uniform_var(p, 144)) {
    if (const auto* st = uv->Type()->UnwrapRef()->As<ty::Struct>()) {
      sh.uboBytes = (st->Size() + 15u) & ~15u;
      for (const auto* m : st->Members()) {
        AviutlGlslUniform u;
        u.name = m->Name().Name();
        u.offset = m->Offset();
        u.bytes = m->Size();
        const ty::Type* t = m->Type();
        const ty::Type* leaf = t;
        if (const auto* mat = t->As<ty::Matrix>()) {
          leaf = mat->Type();
          u.cols = (uint8_t)mat->Columns();
          u.rows = (uint8_t)mat->Rows();
          u.colStride = mat->ColumnStride();
        } else if (const auto* arr = t->As<ty::Array>()) {
          leaf = arr->ElemType();
          // Tint wraps std140 strided matrix columns / array elements in a 1-member struct.
          if (const auto* wrap = leaf->As<ty::Struct>();
              wrap && wrap->Members().Length() == 1)
            leaf = wrap->Members()[0]->Type();
          u.cols = (uint8_t)std::min<uint32_t>(64u, arr->ConstantCount().value_or(1u));
          u.colStride = arr->ImplicitStride();
        }
        if (const auto* vec = leaf->As<ty::Vector>()) {
          u.kind = scalarKind(vec->Type());
          u.rows = (uint8_t)vec->Width();
          if (leaf == t) u.colStride = vec->Size();
        } else {
          u.kind = scalarKind(leaf);
        }
        sh.uniforms.push_back(std::move(u));
      }
    }
  }

  ParsedWgsl parsed;
  if (!generate_and_parse_wgsl(p, o, "glshaderkit.wgsl", parsed, sh.why)) return sh;
  const LineIndex idx(parsed.code);

  // Pair split combined sampler2D onto DawnPass's (2*unit, 2*unit+1) layout.
  struct TexEntry {
    int origBinding;
    const ast::Variable* var;
    std::string baseName;
  };
  std::vector<TexEntry> texVars, smpVars;
  for (const auto* g : parsed.prog.AST().GlobalVariables()) {
    const auto* v = parsed.prog.Sem().Get<sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point ||
        v->AddressSpace() == tint::core::AddressSpace::kUniform)
      continue;
    const int b = (int)v->Attributes().binding_point->binding;
    const std::string vname = g->name->symbol.Name();
    const bool isSamp = v->Type()->UnwrapRef()->Is<ty::Sampler>();
    (isSamp ? smpVars : texVars)
        .push_back({b, g, strip_suffix(vname, isSamp ? "_sampler" : "_image")});
  }
  auto byOrig = [](const TexEntry& a, const TexEntry& b) {
    return a.origBinding < b.origBinding;
  };
  std::sort(texVars.begin(), texVars.end(), byOrig);
  std::sort(smpVars.begin(), smpVars.end(), byOrig);
  sh.textureCount = (int)texVars.size();
  if (sh.textureCount > 16)
    return sh.why = "too many textures in GLShaderKit shader", sh;

  std::map<const ast::Variable*, int> assigned;
  std::map<std::string, int> unitByBase;
  for (int i = 0; i < (int)texVars.size(); ++i)
    assigned[texVars[i].var] = 2 * i, unitByBase[texVars[i].baseName] = i;
  for (int i = 0; i < (int)smpVars.size(); ++i) {
    const auto it = unitByBase.find(smpVars[i].baseName);
    assigned[smpVars[i].var] = 2 * (it != unitByBase.end() ? it->second : i) + 1;
  }

  std::vector<Edit> edits;
  for (const auto* g : parsed.prog.AST().GlobalVariables()) {
    const auto* v = parsed.prog.Sem().Get<sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point) continue;
    int newBinding = 2 * sh.textureCount;
    if (v->AddressSpace() != tint::core::AddressSpace::kUniform) {
      const auto it = assigned.find(g);
      if (it == assigned.end()) continue;
      newBinding = it->second;
    }
    rewrite_binding_attrs(parsed.code, idx, g, newBinding, edits);
  }
  rename_fragment_main(parsed.prog, idx, edits);
  sh.wgsl = apply_edits(parsed.code, std::move(edits));
  return sh;
}

}  // namespace

std::string aviutl_read_file(const std::string& path) {
  std::string raw = read_text(path);
  if (raw.empty() || raw.rfind("\xEF\xBB\xBF", 0) == 0 || is_valid_utf8(raw))
    return raw;
#ifdef _WIN32
  const int wlen = MultiByteToWideChar(932, 0, raw.data(), (int)raw.size(), nullptr, 0);
  if (wlen <= 0) return raw;
  std::wstring wide((size_t)wlen, L'\0');
  MultiByteToWideChar(932, 0, raw.data(), (int)raw.size(), wide.data(), wlen);
  const int ulen =
      WideCharToMultiByte(CP_UTF8, 0, wide.data(), wlen, nullptr, 0, nullptr, nullptr);
  if (ulen <= 0) return raw;
  std::string out((size_t)ulen, '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), wlen, out.data(), ulen, nullptr, nullptr);
  return out;
#else
  iconv_t cd = iconv_open("UTF-8//IGNORE", "CP932");
  if (cd == (iconv_t)-1) cd = iconv_open("UTF-8", "SHIFT_JIS");
  if (cd == (iconv_t)-1) return raw;
  std::string out(raw.size() * 3 + 16, '\0');
  char *inPtr = raw.data(), *outPtr = out.data();
  size_t inLeft = raw.size(), outLeft = out.size();
  while (inLeft > 0) {
    if (iconv(cd, &inPtr, &inLeft, &outPtr, &outLeft) == (size_t)-1) {
      if (errno == E2BIG) {
        const size_t used = (size_t)(outPtr - out.data());
        out.resize(out.size() * 2);
        outPtr = out.data() + used;
        outLeft = out.size() - used;
      } else {
        ++inPtr;
        --inLeft;
      }
    }
  }
  out.resize((size_t)(outPtr - out.data()));
  iconv_close(cd);
  return out;
#endif
}

bool aviutl_is(const std::string& file) {
  for (std::string_view e : {".anm2", ".obj2", ".anm", ".obj"}) {
    if (const size_t at = file.rfind(e);
        at != std::string::npos &&
        (at + e.size() == file.size() || file[at + e.size()] == '#'))
      return true;
  }
  return false;
}

bool aviutl_text(const std::string& file, std::string& own, std::string& all,
                 std::string& why) {
  const std::string path = aviutl_path(file);
  std::error_code wrong;
  if (!std::filesystem::is_regular_file(path, wrong))
    return why = "there is no such file: " + file, false;
  own = all = aviutl_read_file(path);
  if (std::filesystem::path(path).filename().generic_string()[0] != '@') return true;
  const size_t hash = file.find('#', file.rfind('/') + 1);
  const std::string name =
      hash == std::string::npos ? "" : aviutl_unword(file.substr(hash + 1));
  size_t from = std::string::npos;
  for (size_t i = 0; i < all.size();) {
    const size_t lineEnd = all.find('\n', i);
    const size_t next = lineEnd == std::string::npos ? all.size() : lineEnd + 1;
    std::string_view line(all.data() + i,
                          (lineEnd == std::string::npos ? all.size() : lineEnd) - i);
    if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
    if (!line.empty() && line[0] == '@') {
      if (name.empty()) {
        from = lineEnd == std::string::npos ? all.size() : lineEnd;
        break;
      }
      std::string_view hdr = line.substr(1);
      while (!hdr.empty() && (hdr.back() == ' ' || hdr.back() == '\t'))
        hdr.remove_suffix(1);
      if (hdr == name && lineEnd != std::string::npos) {
        from = next;
        break;
      }
    }
    i = next;
  }
  if (from == std::string::npos)
    return why = "no script @" + name + " in " + file, false;
  const size_t next = all.find("\n@", from);
  own = all.substr(from, next == std::string::npos ? std::string::npos : next - from);
  return true;
}

std::vector<AviutlVar> aviutl_vars(const std::string& text) {
  static const std::vector<std::string_view> kAllKinds = {
      "track", "checksection", "check",  "color",  "select", "value",
      "file",  "folder",       "font",   "figure", "text",   "string"};
  std::vector<AviutlVar> vars;
  std::istringstream lines(text);
  for (std::string line; std::getline(lines, line);) {
    if (line.rfind("--dialog:", 0) == 0) {
      const std::string body = line.substr(9);
      std::vector<std::string> items(1);
      for (size_t i = 0; i < body.size(); ++i) {
        const char c = body[i];
        if (c == '"' || c == '\'') {
          size_t j = i + 1;
          while (j < body.size() && body[j] != c) j += body[j] == '\\' ? 2 : 1;
          const size_t end = std::min(j, body.size() - 1);
          items.back() += body.substr(i, end - i + 1);
          i = end;
        } else if (body.compare(i, 2, "[[") == 0) {
          const size_t end = body.find("]]", i);
          items.back() +=
              body.substr(i, end == std::string::npos ? std::string::npos : end + 2 - i);
          i = end == std::string::npos ? body.size() : end + 1;
        } else if (c == ';') {
          items.emplace_back();
        } else if (c != '\r') {
          items.back() += c;
        }
      }
      for (const std::string& item : items) {
        const size_t comma = item.find(',');
        const size_t eq = comma == std::string::npos ? comma : item.find('=', comma);
        if (eq == std::string::npos) continue;
        AviutlVar v;
        std::string rawVar =
            trim_ascii(std::string_view(item).substr(comma + 1, eq - comma - 1));
        if (rawVar.rfind("local", 0) == 0 && rawVar.size() > 5 &&
            std::isspace((unsigned char)rawVar[5]))
          rawVar = trim_ascii(std::string_view(rawVar).substr(5));
        v.var = rawVar;
        v.expr = trim_ascii(std::string_view(item).substr(eq + 1));
        if (v.var.empty() || v.expr.empty() || v.expr == "nil") continue;
        v.named = true;
        const std::string label = item.substr(0, comma);
        v.label = label.substr(0, label.find('/'));
        if (label.find("/chk") != std::string::npos) {
          v.kind = "check", v.usual = std::atof(v.expr.c_str()) != 0;
        } else if (label.find("/col") != std::string::npos &&
                   (v.expr.empty() || v.expr[0] != '{')) {
          std::string rawCol = v.expr;
          if (rawCol.size() >= 2 &&
              ((rawCol.front() == '"' && rawCol.back() == '"') ||
               (rawCol.front() == '\'' && rawCol.back() == '\'')))
            rawCol = rawCol.substr(1, rawCol.size() - 2);
          v.kind = "color", v.usual = std::strtod(rawCol.c_str(), nullptr);
        } else if (double numVal = 0; is_plain_number(v.expr, &numVal)) {
          v.kind = "track", v.usual = numVal;
          v.step = v.expr.find('.') != std::string::npos ? 0.01 : 1;
        } else {
          v.kind = "value";
        }
        vars.push_back(std::move(v));
      }
      continue;
    }
    std::string kind, varName, rest;
    bool named = false;
    if (!parse_aviutl_directive(line, kAllKinds, kind, varName, named, rest)) continue;
    const auto parts = split_csv(rest, true);
    if (parts.empty()) continue;
    AviutlVar v;
    v.kind = kind == "checksection" ? "check" : kind;
    v.var = varName;
    v.named = named;
    v.label = parts[0].substr(0, parts[0].find('='));
    const size_t c = rest.find(',');
    const std::string tail = c == std::string::npos ? "" : rest.substr(c + 1);
    if (v.kind == "track" && parts.size() >= 4) {
      v.usual = std::atof(parts[3].c_str());
      const double step = parts.size() >= 5 ? std::atof(parts[4].c_str()) : 0.0;
      v.step = step > 0 ? step : 1;
    } else if (v.kind == "check") {
      v.truth = parts.size() > 1 && (parts[1] == "true" || parts[1] == "false");
      v.usual = parts.size() > 1 && (parts[1] == "true" || std::atof(parts[1].c_str()) != 0);
    } else if (v.kind == "color") {
      v.unset = parts.size() < 2 || parts[1] == "nil";
      v.usual = v.unset ? 0xffffff : std::strtod(parts[1].c_str(), nullptr);
    } else if (v.kind == "select") {
      const size_t eq = parts[0].find('=');
      const double usual = eq == std::string::npos ? 0 : std::atof(parts[0].c_str() + eq + 1);
      for (size_t i = 1; i < parts.size(); ++i) {
        const size_t e = parts[i].find('=');
        v.values.push_back(e == std::string::npos ? (double)(i - 1)
                                                  : std::atof(parts[i].c_str() + e + 1));
        v.choices.push_back(parts[i].substr(0, e));
        if (v.values.back() == usual) v.usual = (double)(i - 1);
      }
    } else if (v.kind == "value") {
      v.expr = c == std::string::npos ? "nil" : tail;
    } else if (v.kind == "text" || v.kind == "string" || v.kind == "font") {
      v.kind = "text", v.expr = tail;
      if (!v.expr.empty() && v.expr.back() == '\r') v.expr.pop_back();
    } else {
      v.kind = "value", v.expr = "[==[" + tail + "]==]";
    }
    vars.push_back(std::move(v));
  }
  return vars;
}

std::vector<ScriptParameter> aviutl_parameters(const std::string& file) {
  std::string own, all, why;
  std::vector<ScriptParameter> parameters;
  if (!aviutl_text(file, own, all, why)) return parameters;
  std::string curGroup;
  bool seenGroup = false;
  auto pushColor = [&](const AviutlVar& v, const std::string& lbl) {
    if (v.unset)
      parameters.push_back(make_param(v.var + "_on", lbl, "check", 0, 1, 0, 1, curGroup));
    // Emit _x/_y/_z in 0..1 with " R"/" G"/" B" so the Inspector merges them into one color picker.
    for (int c = 0; c < 3; ++c) {
      const double ch = (double)(((int)v.usual >> (16 - 8 * c)) & 255) / 255.0;
      parameters.push_back(make_param(v.var + "_" + "xyz"[c],
                                      lbl + " " + std::string(1, "RGB"[c]),
                                      "track", 0, 1, ch, 1.0 / 255.0, curGroup));
    }
  };
  std::istringstream lines(own);
  for (std::string line; std::getline(lines, line);) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line == "--group" || line.rfind("--group:", 0) == 0) {
      const std::string rest =
          line.size() > 8 ? trim_ascii(std::string_view(line).substr(8)) : std::string();
      if (rest.empty()) {
        curGroup.clear();
      } else {
        const size_t comma = rest.find(',');
        const std::string gname = trim_ascii(
            comma == std::string::npos ? std::string_view(rest)
                                       : std::string_view(rest).substr(0, comma));
        const std::string flag =
            comma == std::string::npos ? "" : trim_ascii(std::string_view(rest).substr(comma + 1));
        curGroup = (flag != "false" && flag != "0" && !seenGroup && parameters.empty())
                       ? std::string()
                       : gname;
        seenGroup = true;
      }
      continue;
    }
    if (line.rfind("--", 0) != 0) continue;
    const bool isDialog = line.rfind("--dialog:", 0) == 0;
    for (const AviutlVar& v : aviutl_vars(line)) {
      if (v.kind == "value") continue;
      const std::string label = trim_ascii(v.label);
      if (v.kind == "check") {
        parameters.push_back(make_param(v.var, label, "check", 0, 1, v.usual, 1, curGroup));
      } else if (v.kind == "color") {
        pushColor(v, label);
      } else if (v.kind == "track" && isDialog) {
        const double span = std::max(1000.0, std::abs(v.usual) * 10.0);
        parameters.push_back(
            make_param(v.var, label, "track", -span, span, v.usual, v.step, curGroup));
      } else if (v.kind == "track") {
        const size_t comma = line.find(',');
        const auto raw = comma == std::string::npos ? std::vector<std::string>{}
                                                    : split_csv(line.substr(comma + 1), false);
        if (raw.size() < 3) continue;
        parameters.push_back(make_param(v.var, label, "track", std::atof(raw[0].c_str()),
                                        std::atof(raw[1].c_str()), std::atof(raw[2].c_str()),
                                        raw.size() > 3 ? std::atof(raw[3].c_str()) : 1, curGroup));
      } else if (v.kind == "select") {
        // Encode choice spaces as U+00A0 so space-delimited DocValue::words stays intact.
        std::string words;
        for (size_t i = 0; i < v.choices.size(); ++i) {
          const std::string tok = v.choices[i].empty() ? std::to_string(i) : v.choices[i];
          if (i) words += ' ';
          for (char c : tok) words += (c == ' ' || c == '\t') ? "\xC2\xA0" : std::string(1, c);
        }
        if (words.empty()) {
          parameters.push_back(make_param(v.var, label, "track", 0,
                                          std::max<double>(0, (double)v.values.size() - 1),
                                          v.usual, 1, curGroup));
        } else {
          parameters.push_back(
              make_param(v.var, label, "select", 0, 1, v.usual, 0, curGroup, std::move(words)));
        }
      } else if (v.kind == "text") {
        parameters.push_back(make_param(v.var, label, "text", 0, 1, 0, 0, curGroup, v.expr));
      }
    }
  }
  return parameters;
}

const AviutlShader& aviutl_shader(const std::string& hlsl, const std::string& entry,
                                  bool clip) {
  static std::mutex lock;
  static std::map<std::string, AviutlShader> built;
  std::lock_guard<std::mutex> hold(lock);
  const std::string key = entry + (clip ? "|clip|" : "||") + hlsl;
  if (auto m = built.find(key); m != built.end()) return m->second;
  return built[key] = aviutl_make(hlsl, entry, clip);
}

const AviutlGlslShader& aviutl_glsl_shader(const std::string& path, bool forceReload) {
  static std::mutex lock;
  static std::map<std::string, AviutlGlslShader> built;
  std::lock_guard<std::mutex> hold(lock);
  if (!forceReload) {
    if (auto it = built.find(path); it != built.end()) return it->second;
  }
  const std::string raw = aviutl_read_file(path);
  if (raw.empty()) {
    AviutlGlslShader err;
    err.why = "cannot read shader file: " + path;
    return built[path] = std::move(err);
  }
  return built[path] = aviutl_glsl_make(raw);
}

}  // namespace motolii
