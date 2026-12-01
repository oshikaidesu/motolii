// ANGLE's Vulkan SPIR-V is post-processed here, as libANGLE would do at link
// time, because Motolii consumes the shader without libANGLE.
#include "community/glsl/angle_translate.h"

#include <cstring>
#include <mutex>
#include <unordered_map>

#include "GLSLANG/ShaderLang.h"
#include "angle_gl.h"
#include "common/utilities.h"
#include "spirv-tools/optimizer.hpp"
#include "src/tint/lang/core/ir/module.h"
#include "src/tint/lang/spirv/reader/reader.h"
#include "src/tint/lang/wgsl/program/program.h"
#include "src/tint/lang/wgsl/writer/writer.h"

namespace motolii {
namespace {

constexpr uint32_t kOpTypePointer = 32;
constexpr uint32_t kOpVariable = 59;
constexpr uint32_t kOpDecorate = 71;
constexpr uint32_t kDecorationBinding = 33;
constexpr uint32_t kDecorationDescriptorSet = 34;
constexpr uint32_t kStorageClassUniform = 2;
constexpr uint32_t kStorageClassPushConstant = 9;

struct OpaqueResource {
  uint32_t id = 0;
  bool sampler = false;
};

void angle_init() {
  static std::once_flag once;
  std::call_once(once, [] { sh::Initialize(); });
}

AngleVariable convert_variable(const sh::ShaderVariable& var, bool opaque) {
  AngleVariable out;
  out.name = var.name;
  out.mappedName = var.mappedName;
  out.type = var.type;
  out.arraySizes = var.arraySizes;
  out.active = var.active;
  out.builtIn = var.isBuiltIn();
  out.opaque = opaque;
  for (const sh::ShaderVariable& field : var.fields) {
    out.fields.push_back(convert_variable(field, gl::IsOpaqueType(field.type)));
  }
  return out;
}

std::vector<AngleVariable> convert_variables(
    const std::vector<sh::ShaderVariable>* vars) {
  std::vector<AngleVariable> out;
  if (!vars) return out;
  for (const sh::ShaderVariable& var : *vars) {
    out.push_back(convert_variable(var, gl::IsOpaqueType(var.type)));
  }
  return out;
}

// Mirrors TranslatorSPIRV's IsOnlyOpaqueType: ANGLE places opaque struct fields last.
bool is_only_opaque_type(const sh::ShaderVariable& var) {
  if (var.fields.empty()) return gl::IsOpaqueType(var.type);
  return is_only_opaque_type(var.fields[0]);
}

void assign_reflection_bindings(AngleVariable& var, int defaultBinding,
                                int& nextOpaque) {
  if (!var.active) return;
  if (var.opaque) {
    var.descriptorSet = 0;
    var.textureBinding = 2 * nextOpaque++;
    var.binding = var.textureBinding;
    if (gl::IsSamplerType(var.type)) var.samplerBinding = var.textureBinding + 1;
  } else {
    var.descriptorSet = 0;
    var.binding = defaultBinding;
  }
  for (AngleVariable& field : var.fields) {
    assign_reflection_bindings(field, defaultBinding, nextOpaque);
  }
}

void collect_opaque_resources(const sh::ShaderVariable& var,
                              std::vector<OpaqueResource>& resources) {
  if (var.active && gl::IsOpaqueType(var.type) && var.id != 0) {
    resources.push_back({var.id, gl::IsSamplerType(var.type)});
  }
  for (const sh::ShaderVariable& field : var.fields) {
    collect_opaque_resources(field, resources);
  }
}

// ANGLE assigns the reserved ids (sh::vk::spirv::kIdDriverUniformsBlock and
// kIdDefaultUniformsBlock) to the uniform blocks' struct types, not to the
// variables. The variable is the OpVariable whose pointer type points at that
// struct type.
bool find_block_variable(const std::vector<uint32_t>& spirv, uint32_t blockTypeId,
                         uint32_t& variableId, uint32_t& storageClass) {
  if (spirv.size() < 5 || spirv[0] != 0x07230203) return false;
  std::vector<uint32_t> pointerTypes;
  size_t at = 5;
  while (at < spirv.size()) {
    const uint32_t first = spirv[at];
    const uint32_t count = first >> 16;
    const uint32_t op = first & 0xffff;
    if (count == 0 || at + count > spirv.size()) return false;
    if (op == kOpTypePointer && count >= 4 && spirv[at + 3] == blockTypeId) {
      pointerTypes.push_back(spirv[at + 1]);
    }
    at += count;
  }
  if (pointerTypes.empty()) return false;
  at = 5;
  while (at < spirv.size()) {
    const uint32_t first = spirv[at];
    const uint32_t count = first >> 16;
    const uint32_t op = first & 0xffff;
    if (count == 0 || at + count > spirv.size()) return false;
    if (op == kOpVariable && count >= 4) {
      for (const uint32_t pointerType : pointerTypes) {
        if (spirv[at + 1] == pointerType) {
          variableId = spirv[at + 2];
          storageClass = spirv[at + 3];
          return true;
        }
      }
    }
    at += count;
  }
  return false;
}

// Rewrites only the literal operands of existing DescriptorSet and Binding
// decorations. The decorations are ANGLE's link-time placeholders; the variable
// ids come from ANGLE's own reflection, not from text or names.
bool rewrite_bindings(std::vector<uint32_t>& spirv,
                      const std::unordered_map<uint32_t, int>& bindings,
                      std::string& why) {
  if (spirv.size() < 5 || spirv[0] != 0x07230203) {
    why = "SPIR-V: bad header";
    return false;
  }
  size_t at = 5;
  while (at < spirv.size()) {
    const uint32_t first = spirv[at];
    const uint32_t count = first >> 16;
    const uint32_t op = first & 0xffff;
    if (count == 0 || at + count > spirv.size()) {
      why = "SPIR-V: truncated instruction";
      return false;
    }
    if (op == kOpDecorate && count >= 4) {
      const uint32_t target = spirv[at + 1];
      const uint32_t decoration = spirv[at + 2];
      const auto found = bindings.find(target);
      if (found != bindings.end()) {
        if (decoration == kDecorationDescriptorSet) spirv[at + 3] = 0;
        if (decoration == kDecorationBinding) spirv[at + 3] = (uint32_t)found->second;
      }
    }
    at += count;
  }
  return true;
}

// Removes interface variables ANGLE declares but the shader never reads. In
// particular ANGLEUniforms is declared for every shader, while only shaders
// using gl_FragCoord, derivatives or instanced drawing read it.
bool eliminate_dead_variables(std::vector<uint32_t>& spirv, std::string& why) {
  spvtools::Optimizer optimizer(SPV_ENV_VULKAN_1_1);
  optimizer.RegisterPass(spvtools::CreateDeadVariableEliminationPass());
  std::vector<uint32_t> out;
  if (!optimizer.Run(spirv.data(), spirv.size(), &out)) {
    why = "SPIR-V: dead interface elimination failed";
    return false;
  }
  spirv = std::move(out);
  return true;
}

std::string spirv_to_wgsl(
    const std::vector<uint32_t>& spirv,
    const std::unordered_map<tint::BindingPoint, tint::BindingPoint>& samplerMappings,
    std::string& why) {
  tint::spirv::reader::Options readOptions;
  readOptions.sampler_mappings = samplerMappings;
  auto ir = tint::spirv::reader::ReadIR(spirv, readOptions);
  if (ir != tint::Success) {
    why = "SPIR-V: " + ir.Failure().reason;
    return "";
  }
  tint::wgsl::writer::Options options;
  options.allow_non_uniform_derivatives = true;
  auto built = tint::wgsl::writer::ProgramFromIR(ir.Get(), options);
  if (built != tint::Success) {
    why = "WGSL: " + built.Failure().reason;
    return "";
  }
  auto wgsl = tint::wgsl::writer::Generate(built.Get(), options);
  if (wgsl != tint::Success) {
    why = "WGSL: " + wgsl.Failure().reason;
    return "";
  }
  return wgsl->wgsl;
}

}  // namespace

bool angle_translate(const std::string& source, AngleStage stage, AngleSpec spec,
                     AngleTranslation& out, std::string& why) {
  angle_init();
  out = AngleTranslation{};

  ShBuiltInResources resources;
  sh::InitBuiltInResources(&resources);
  resources.OES_standard_derivatives = 1;
  if (spec == AngleSpec::WebGL1) {
    resources.EXT_shader_texture_lod = 1;
    resources.EXT_frag_depth = 1;
  }

  const sh::GLenum shaderType =
      stage == AngleStage::Vertex ? GL_VERTEX_SHADER : GL_FRAGMENT_SHADER;
  const ShShaderSpec shaderSpec = spec == AngleSpec::WebGL1 ? SH_WEBGL_SPEC : SH_WEBGL2_SPEC;
  ShHandle compiler = sh::ConstructCompiler(shaderType, shaderSpec, SH_SPIRV_VULKAN_OUTPUT, &resources);
  if (!compiler) {
    why = "ANGLE: ConstructCompiler failed";
    return false;
  }

  std::string input;
  if (spec == AngleSpec::WebGL1) {
    input += "#extension GL_OES_standard_derivatives : enable\n";
    input += "#extension GL_EXT_shader_texture_lod : enable\n";
    input += "#extension GL_EXT_frag_depth : enable\n";
  }
  input += source;
  const char* text = input.c_str();

  ShCompileOptions options;
  options.objectCode = true;
  options.outputDebugInfo = true;
  options.explicitFragmentLocations = true;
  options.preferPrecomputedVertexTransform = true;
  options.addVulkanDepthCorrection = true;
  const bool compiled = sh::Compile(compiler, &text, 1, options);
  if (!compiled) {
    why = "ANGLE: " + sh::GetInfoLog(compiler);
    sh::Destruct(compiler);
    return false;
  }

  out.spirv = sh::GetObjectBinaryBlob(compiler);
  if (out.spirv.empty()) {
    why = "ANGLE: no SPIR-V object code";
    sh::Destruct(compiler);
    return false;
  }
  out.reflection.uniforms = convert_variables(sh::GetUniforms(compiler));
  out.reflection.attributes = convert_variables(sh::GetAttributes(compiler));
  out.reflection.inputVaryings = convert_variables(sh::GetInputVaryings(compiler));
  out.reflection.outputVaryings = convert_variables(sh::GetOutputVaryings(compiler));
  out.reflection.outputVariables = convert_variables(sh::GetOutputVariables(compiler));

  bool hasDefaultUniforms = false;
  std::vector<OpaqueResource> opaqueResources;
  if (const std::vector<sh::ShaderVariable>* uniforms = sh::GetUniforms(compiler)) {
    for (const sh::ShaderVariable& var : *uniforms) {
      if (!var.isBuiltIn() && var.active && !is_only_opaque_type(var)) {
        hasDefaultUniforms = true;
      }
      collect_opaque_resources(var, opaqueResources);
    }
  }

  const int opaqueCount = (int)opaqueResources.size();
  const int defaultBinding = 2 * opaqueCount;
  const int driverBinding = defaultBinding + 2;

  std::unordered_map<uint32_t, int> bindings;
  uint32_t driverVariable = 0;
  uint32_t driverStorage = 0;
  if (find_block_variable(out.spirv, (uint32_t)sh::vk::spirv::kIdDriverUniformsBlock,
                          driverVariable, driverStorage)) {
    if (driverStorage == kStorageClassPushConstant) {
      out.reflection.driverUniformsImmediate = true;
    } else if (driverStorage == kStorageClassUniform) {
      bindings[driverVariable] = driverBinding;
    } else {
      why = "ANGLE: driver uniforms have unexpected storage";
      sh::Destruct(compiler);
      return false;
    }
  }

  if (hasDefaultUniforms) {
    uint32_t defaultVariable = 0;
    uint32_t defaultStorage = 0;
    if (find_block_variable(out.spirv, (uint32_t)sh::vk::spirv::kIdDefaultUniformsBlock,
                            defaultVariable, defaultStorage)) {
      bindings[defaultVariable] = defaultBinding;
      out.reflection.defaultUniformsBinding = defaultBinding;
    }
  }

  std::unordered_map<tint::BindingPoint, tint::BindingPoint> samplerMappings;
  for (int i = 0; i < opaqueCount; ++i) {
    const OpaqueResource& resource = opaqueResources[(size_t)i];
    const int textureBinding = 2 * i;
    bindings[resource.id] = textureBinding;
    if (resource.sampler) {
      samplerMappings[{0, (uint32_t)textureBinding}] = {0, (uint32_t)textureBinding + 1};
    }
  }
  int nextOpaque = 0;
  for (AngleVariable& var : out.reflection.uniforms) {
    assign_reflection_bindings(var, out.reflection.defaultUniformsBinding, nextOpaque);
  }

  const bool rewritten = rewrite_bindings(out.spirv, bindings, why);
  sh::Destruct(compiler);
  if (!rewritten) return false;
  if (!eliminate_dead_variables(out.spirv, why)) return false;

  uint32_t remainingDriver = 0;
  uint32_t remainingDriverStorage = 0;
  if (find_block_variable(out.spirv, (uint32_t)sh::vk::spirv::kIdDriverUniformsBlock,
                          remainingDriver, remainingDriverStorage)) {
    out.reflection.driverUniformsBinding = driverBinding;
    out.reflection.driverUniformsActive = true;
  }

  out.wgsl = spirv_to_wgsl(out.spirv, samplerMappings, why);
  return !out.wgsl.empty();
}

const char* angle_glsl_type_name(uint32_t type) {
  switch (type) {
    case GL_FLOAT: return "float";
    case GL_FLOAT_VEC2: return "vec2";
    case GL_FLOAT_VEC3: return "vec3";
    case GL_FLOAT_VEC4: return "vec4";
    case GL_INT: return "int";
    case GL_INT_VEC2: return "ivec2";
    case GL_INT_VEC3: return "ivec3";
    case GL_INT_VEC4: return "ivec4";
    case GL_UNSIGNED_INT: return "uint";
    case GL_UNSIGNED_INT_VEC2: return "uvec2";
    case GL_UNSIGNED_INT_VEC3: return "uvec3";
    case GL_UNSIGNED_INT_VEC4: return "uvec4";
    case GL_BOOL: return "bool";
    case GL_BOOL_VEC2: return "bvec2";
    case GL_BOOL_VEC3: return "bvec3";
    case GL_BOOL_VEC4: return "bvec4";
    case GL_FLOAT_MAT2: return "mat2";
    case GL_FLOAT_MAT3: return "mat3";
    case GL_FLOAT_MAT4: return "mat4";
    case GL_SAMPLER_2D: return "sampler2D";
    case GL_SAMPLER_CUBE: return "samplerCube";
    case GL_SAMPLER_3D: return "sampler3D";
    case GL_SAMPLER_2D_ARRAY: return "sampler2DArray";
    case GL_SAMPLER_2D_SHADOW: return "sampler2DShadow";
    case GL_SAMPLER_CUBE_SHADOW: return "samplerCubeShadow";
    case GL_INT_SAMPLER_2D: return "isampler2D";
    case GL_INT_SAMPLER_3D: return "isampler3D";
    case GL_INT_SAMPLER_CUBE: return "isamplerCube";
    case GL_UNSIGNED_INT_SAMPLER_2D: return "usampler2D";
    case GL_UNSIGNED_INT_SAMPLER_3D: return "usampler3D";
    case GL_UNSIGNED_INT_SAMPLER_CUBE: return "usamplerCube";
    default: return nullptr;
  }
}

bool angle_translate_glsl(const std::string& source, AngleStage stage, AngleSpec spec,
                          AngleGlslTranslation& out, std::string& why) {
  angle_init();
  out = AngleGlslTranslation{};

  ShBuiltInResources resources;
  sh::InitBuiltInResources(&resources);
  resources.OES_standard_derivatives = 1;
  if (spec == AngleSpec::WebGL1) {
    resources.EXT_shader_texture_lod = 1;
    resources.EXT_frag_depth = 1;
    resources.EXT_draw_buffers = 1;
    resources.MaxDrawBuffers = 4;
  }

  const sh::GLenum shaderType =
      stage == AngleStage::Vertex ? GL_VERTEX_SHADER : GL_FRAGMENT_SHADER;
  const ShShaderSpec shaderSpec = spec == AngleSpec::WebGL1 ? SH_WEBGL_SPEC : SH_WEBGL2_SPEC;
  ShHandle compiler = sh::ConstructCompiler(shaderType, shaderSpec,
                                            SH_GLSL_330_CORE_OUTPUT, &resources);
  if (!compiler) {
    why = "ANGLE: ConstructCompiler failed";
    return false;
  }

  std::string input;
  // A shader with an explicit #version must keep it on the first line.
  if (spec == AngleSpec::WebGL1 && source.rfind("#version", 0) != 0) {
    input += "#extension GL_OES_standard_derivatives : enable\n";
    input += "#extension GL_EXT_shader_texture_lod : enable\n";
    input += "#extension GL_EXT_frag_depth : enable\n";
  }
  input += source;
  const char* text = input.c_str();

  ShCompileOptions options;
  options.objectCode = true;
  options.outputDebugInfo = true;
  options.explicitFragmentLocations = true;
  const bool compiled = sh::Compile(compiler, &text, 1, options);
  if (!compiled) {
    why = "ANGLE: " + sh::GetInfoLog(compiler);
    sh::Destruct(compiler);
    return false;
  }

  out.glsl = sh::GetObjectCode(compiler);
  out.reflection.uniforms = convert_variables(sh::GetUniforms(compiler));
  out.reflection.attributes = convert_variables(sh::GetAttributes(compiler));
  out.reflection.inputVaryings = convert_variables(sh::GetInputVaryings(compiler));
  out.reflection.outputVaryings = convert_variables(sh::GetOutputVaryings(compiler));
  out.reflection.outputVariables = convert_variables(sh::GetOutputVariables(compiler));
  sh::Destruct(compiler);
  if (out.glsl.empty()) why = "ANGLE: no GLSL object code";
  return !out.glsl.empty();
}

}  // namespace motolii
