// Compiling the GLSL of an ISF file to WGSL: glslang makes SPIR-V of it and
// Tint converts that to WGSL. Both are already part of the Filament build.

#include "SPIRV/GlslangToSpv.h"
#include <algorithm>
#include "community/isf/isf.h"
#include "community/isf/isf_translate.h"
#include "sca/builtinResource.h"
#include "src/tint/lang/core/ir/module.h"
#include "src/tint/lang/core/type/array.h"
#include "src/tint/lang/core/type/f32.h"
#include "src/tint/lang/core/type/i32.h"
#include "src/tint/lang/core/type/sampled_texture.h"
#include "src/tint/lang/core/type/sampler.h"
#include "src/tint/lang/core/type/storage_texture.h"
#include "src/tint/lang/core/type/struct.h"
#include "src/tint/lang/core/type/u32.h"
#include "src/tint/lang/core/type/vector.h"
#include "src/tint/lang/spirv/reader/reader.h"
#include "src/tint/lang/wgsl/ast/identifier.h"
#include "src/tint/lang/wgsl/ast/module.h"
#include "src/tint/lang/wgsl/inspector/inspector.h"
#include "src/tint/lang/wgsl/program/program.h"
#include "src/tint/lang/wgsl/reader/reader.h"
#include "src/tint/lang/wgsl/sem/variable.h"
#include "src/tint/lang/wgsl/writer/writer.h"

namespace motolii {

namespace {

// Walk TypeInfo pointers directly: Tint's bloom-filtered RTTI hashes
// compiler-specific type names, and Windows compiles Tint and the engine differently.
template <typename T>
const T* type_as(const tint::core::type::Type* ty) {
  const tint::TypeInfo* want = &tint::TypeInfo::Of<T>();
  for (const tint::TypeInfo* at = &ty->TypeInfo(); at; at = at->base)
    if (at == want) return static_cast<const T*>(ty);
  return nullptr;
}

}  // namespace

std::string isf_compile(const std::string& glsl, std::string& why) {
  static std::once_flag once;
  std::call_once(once, [] { glslang::InitializeProcess(); });
  glslang::TShader sh(EShLangFragment);
  const char* src = glsl.c_str();
  sh.setStrings(&src, 1);
  // WebGPU is treated like GLSL ES, as WebGL is, where the compiler defines
  // GL_ES itself. This leaves out the #ifndef GL_ES parts of an ISF file, as
  // Vidvox's ISF-JS-Renderer does.
  sh.setPreamble("#define GL_ES 1\n");
  sh.setEnvInput(glslang::EShSourceGlsl, EShLangFragment,
                 glslang::EShClientVulkan, 100);
  sh.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_1);
  sh.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_3);
  const EShMessages msg = EShMessages(EShMsgSpvRules | EShMsgVulkanRules);
  if (!sh.parse(&DefaultTBuiltInResource, 450, false, msg))
    return why = std::string("GLSL: ") + sh.getInfoLog(), "";
  glslang::TProgram program;
  program.addShader(&sh);
  if (!program.link(msg))
    return why = std::string("GLSL: ") + program.getInfoLog(), "";
  std::vector<uint32_t> spv;
  glslang::GlslangToSpv(*program.getIntermediate(EShLangFragment), spv);
  auto ir = tint::spirv::reader::ReadIR(spv);
  if (ir != tint::Success) return why = "SPIR-V: " + ir.Failure().reason, "";
  tint::wgsl::writer::Options o;
  o.allow_non_uniform_derivatives = true;
  auto built = tint::wgsl::writer::ProgramFromIR(ir.Get(), o);
  if (built != tint::Success)
    return why = "WGSL: " + built.Failure().reason, "";
  auto wgsl = tint::wgsl::writer::Generate(built.Get(), o);
  if (wgsl != tint::Success) return why = "WGSL: " + wgsl.Failure().reason, "";
  return wgsl->wgsl;
}

bool wgsl_reflect(const std::string& wgsl, WgslReflection& out,
                  std::string& why) {
  out = WgslReflection{};
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program program = tint::wgsl::reader::Parse(&file);
  if (!program.IsValid()) {
    why = program.Diagnostics().Str();
    return false;
  }
  tint::inspector::Inspector inspector(program);
  bool foundMainEntry = false;
  for (const auto& ep : inspector.GetEntryPoints()) {
    if (ep.stage != tint::inspector::PipelineStage::kCompute) continue;
    out.isCompute = true;
    if (ep.name == "step") {
      out.hasStepEntry = true;
      if (ep.workgroup_size.has_value())
        out.stepWgX = std::max(1u, ep.workgroup_size->x);
    } else if (!foundMainEntry || ep.name == "main") {
      foundMainEntry = true;
      out.computeMainEntry = ep.name;
      if (ep.workgroup_size.has_value()) {
        out.wgX = std::max(1u, ep.workgroup_size->x);
        out.wgY = std::max(1u, ep.workgroup_size->y);
      }
    }
  }
  for (const auto* var : program.AST().GlobalVariables()) {
    const auto* gv = program.Sem().Get<tint::sem::GlobalVariable>(var);
    if (!gv) continue;
    const auto bp = gv->Attributes().binding_point;
    const int binding = bp.has_value() ? (int)bp->binding : -1;
    const auto* unwrapped = gv->Type()->UnwrapRef();
    if (const auto* stex = unwrapped->As<tint::core::type::StorageTexture>()) {
      if (out.computeOutBinding < 0) {
        out.computeOutBinding = binding;
        out.computeOutAccess =
            stex->Access() == tint::core::Access::kReadWrite ? 1 : 0;
        switch (stex->TexelFormat()) {
          case tint::core::TexelFormat::kRgba16Float:
            out.computeOutFormat = 1;
            break;
          case tint::core::TexelFormat::kRgba32Float:
            out.computeOutFormat = 2;
            break;
          case tint::core::TexelFormat::kBgra8Unorm:
            out.computeOutFormat = 3;
            break;
          default:
            out.computeOutFormat = 0;
            break;
        }
      }
    } else if (unwrapped->Is<tint::core::type::SampledTexture>()) {
      if (out.computeInTexBinding < 0) out.computeInTexBinding = binding;
    } else if (unwrapped->Is<tint::core::type::Sampler>()) {
      if (out.computeInSamplerBinding < 0)
        out.computeInSamplerBinding = binding;
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kStorage) {
      out.hasStorage = true;
      if (out.computeStateBinding < 0) {
        out.computeStateBinding = binding;
        out.computeStateReadOnly = gv->Access() == tint::core::Access::kRead;
        if (const auto* arr = unwrapped->As<tint::core::type::Array>()) {
          if (arr->ImplicitStride() > 0)
            out.computeStateStride = arr->ImplicitStride();
        } else if (const auto* st = unwrapped->As<tint::core::type::Struct>()) {
          if (st->Size() > 0) out.computeStateStride = st->Size();
        }
      }
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform &&
               out.uniformStruct.empty()) {
      const auto* st = type_as<tint::core::type::Struct>(unwrapped);
      if (!st) continue;
      out.computeUniformBinding = binding;
      out.uniformVar = var->name->symbol.Name();
      out.uniformStruct = st->Name().Name();
      out.uniformBytes = st->Size();
      for (const auto* m : st->Members()) {
        const auto* ty = m->Type();
        uint32_t count = 0;
        bool isInt = false;
        if (ty->Is<tint::core::type::F32>()) {
          count = 1;
        } else if (ty->Is<tint::core::type::I32>() ||
                   ty->Is<tint::core::type::U32>()) {
          count = 1;
          isInt = true;
        } else if (const auto* vec = type_as<tint::core::type::Vector>(ty)) {
          if (vec->Type()->Is<tint::core::type::F32>()) {
            count = vec->Width();
          } else if (vec->Type()->Is<tint::core::type::I32>() ||
                     vec->Type()->Is<tint::core::type::U32>()) {
            count = vec->Width();
            isInt = true;
          }
        }
        if (count == 0) {
          // Non-scalar/vector fields (mat4x4, array, nested struct) are valid
          // in Dawn/WGSL; skip UI slider inference while keeping uniformBytes.
          continue;
        }
        out.fields.push_back({m->Name().Name(), m->Offset(), count, isInt});
      }
    }
  }
  return true;
}

}  // namespace motolii
