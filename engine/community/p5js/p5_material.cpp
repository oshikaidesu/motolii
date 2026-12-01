// Compiles p5.js WEBGL GLSL shaders into a Filament material source using
// glslang preprocessing and AST reflection (zero regex).
#include "community/p5js/p5_material.h"

#include <cctype>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "community/glsl/glsl_frontend.h"

namespace motolii {
namespace {

struct MatTypeSpec {
  const char* matType;
  int size;
};

const MatTypeSpec* lookup_mat_type(const std::string& glslType) {
  static const std::map<std::string, MatTypeSpec> kTypes = {
      {"float", {"float", 1}},         {"int", {"int", 1}},
      {"bool", {"bool", 1}},           {"vec2", {"float2", 2}},
      {"vec3", {"float3", 3}},         {"vec4", {"float4", 4}},
      {"mat3", {"mat3", 9}},           {"mat4", {"mat4", 16}},
      {"sampler2D", {"sampler2d", 1}},
  };
  const auto it = kTypes.find(glslType);
  return it == kTypes.end() ? nullptr : &it->second;
}

const std::vector<std::pair<std::string, std::string>>& p5_given_matrices() {
  static const std::vector<std::pair<std::string, std::string>> kGiven = {
      {"uModelViewMatrix", "mat4(1.0)"},
      {"uProjectionMatrix", "mat4(1.0)"},
      {"uModelViewProjectionMatrix", "mat4(1.0)"},
      {"uViewMatrix", "mat4(1.0)"},
      {"uModelMatrix", "mat4(1.0)"},
      {"uCameraMatrix", "mat4(1.0)"},
      {"uNormalMatrix", "mat3(1.0)"},
  };
  return kGiven;
}

bool is_given_matrix(const std::string& name) {
  for (const auto& [k, _] : p5_given_matrices())
    if (k == name) return true;
  return false;
}

bool is_ident_char(char c) {
  return std::isalnum((unsigned char)c) || c == '_';
}

// Replaces `gl_FragData[0]` with `s_out` using a deterministic token scan.
std::string rewrite_frag_data_0(const std::string& src) {
  std::string out;
  out.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    if (src.compare(i, 11, "gl_FragData") == 0 &&
        (i == 0 || !is_ident_char(src[i - 1])) &&
        (i + 11 == src.size() || !is_ident_char(src[i + 11]))) {
      size_t p = i + 11;
      while (p < src.size() && std::isspace((unsigned char)src[p])) ++p;
      if (p < src.size() && src[p] == '[') {
        ++p;
        while (p < src.size() && std::isspace((unsigned char)src[p])) ++p;
        if (p < src.size() && src[p] == '0') {
          ++p;
          while (p < src.size() && std::isspace((unsigned char)src[p])) ++p;
          if (p < src.size() && src[p] == ']') {
            out.append("s_out");
            i = p + 1;
            continue;
          }
        }
      }
    }
    out.push_back(src[i++]);
  }
  return out;
}

std::string pad_to_vec4(const std::string& name, const std::string& type) {
  if (type == "float") return "vec4(" + name + ", 0.0, 0.0, 0.0)";
  if (type == "vec2") return "vec4(" + name + ", 0.0, 0.0)";
  if (type == "vec3") return "vec4(" + name + ", 0.0)";
  return name;
}

const char* swizzle_for_type(const std::string& type) {
  if (type == "float") return "x";
  if (type == "vec2") return "xy";
  if (type == "vec3") return "xyz";
  return "xyzw";
}

}  // namespace

bool p5_build_filament_material(const std::string& vertSrc,
                                const std::string& fragSrc,
                                const std::string& toneKeepGlsl,
                                P5MaterialBuild& out, std::string& why) {
  out = P5MaterialBuild{};
  GlslReflection vertRefl, fragRefl;
  if (!glsl_reflect(vertSrc, true, "", "", nullptr, vertRefl, why)) {
    why = "p5 vertex shader: " + why;
    return false;
  }
  if (!glsl_reflect(fragSrc, false, "", "", nullptr, fragRefl, why)) {
    why = "p5 fragment shader: " + why;
    return false;
  }

  std::set<std::string> seenUniform;
  auto collectUniforms = [&](const std::vector<GlslVar>& vars) {
    for (const auto& u : vars) {
      if (is_given_matrix(u.name)) continue;
      const MatTypeSpec* spec = lookup_mat_type(u.type);
      if (!spec || !seenUniform.insert(u.name).second) continue;
      out.uniforms.push_back(
          P5MaterialUniform{u.name, u.type, u.arraySize, spec->size});
    }
  };
  collectUniforms(vertRefl.uniforms);
  collectUniforms(fragRefl.uniforms);

  // Varyings passed between vertex and fragment via Filament `variables`.
  std::vector<GlslVar> vary = fragRefl.inputs;
  std::set<std::string> varyNames;
  for (const auto& v : vary) varyNames.insert(v.name);

  // Strip top-level storage declarations and rename user symbols to `s_*` so
  // they cannot collide with Filament's own material helpers.
  std::string vertBody =
      glsl_strip_decls(vertRefl.preprocessed, true, true, true);
  std::map<std::string, std::string> vertRenames = {
      {"gl_Position", "s_position"},
      {"gl_PointSize", "s_size"},
      {"texture2D", "texture"},
      {"textureCube", "texture"},
      {"main", "s_stage"},
  };
  for (const auto& d : vertRefl.userDecls) vertRenames[d] = "s_" + d;
  vertBody = glsl_rename_idents(vertBody, vertRenames);

  std::string fragBody =
      glsl_strip_decls(fragRefl.preprocessed, true, true, true);
  fragBody = rewrite_frag_data_0(fragBody);
  std::map<std::string, std::string> fragRenames = {
      {"gl_FragColor", "s_out"},
      {"texture2D", "texture"},
      {"textureCube", "texture"},
      {"main", "s_stage"},
  };
  if (!fragRefl.outputs.empty()) fragRenames[fragRefl.outputs[0].name] = "s_out";
  for (const auto& d : fragRefl.userDecls) fragRenames[d] = "s_" + d;
  fragBody = glsl_rename_idents(fragBody, fragRenames);

  // Vertex globals for varyings and any non-builtin attributes.
  static const std::set<std::string> kBuiltinAttrs = {
      "aPosition", "aNormal", "aTexCoord", "aVertexColor"};
  std::set<std::string> declaredVertGlobals = kBuiltinAttrs;
  std::string vertGlobals;
  auto emitVertGlobal = [&](const GlslVar& v) {
    if (!declaredVertGlobals.insert(v.name).second) return;
    vertGlobals += v.type + " " + v.name + ";\n";
  };
  for (const auto& v : vary) emitVertGlobal(v);
  for (const auto& v : vertRefl.outputs) emitVertGlobal(v);
  for (const auto& v : vertRefl.inputs) emitVertGlobal(v);

  // Filament parameters list.
  std::string params = "        { type : float4, name : s_scale }";
  for (const auto& u : out.uniforms) {
    const MatTypeSpec* spec = lookup_mat_type(u.type);
    params += ",\n        { type : " + std::string(spec->matType);
    if (u.count > 1) params += "[" + std::to_string(u.count) + "]";
    params += ", name : " + u.name + " }";
  }
  params += ",\n        { type : float, name : toneKeep }";
  params += ",\n        { type : float, name : encoded }";

  std::string varsList;
  for (size_t i = 0; i < vary.size(); ++i) {
    if (i > 0) varsList += ", ";
    varsList += vary[i].name;
  }

  std::string says, done;
  for (const auto& u : out.uniforms) {
    const std::string target = u.type == "sampler2D"
                                   ? "materialParams_" + u.name
                                   : "materialParams." + u.name;
    says += "#define " + u.name + " " + target + "\n";
    done += "#undef " + u.name + "\n";
  }
  for (const auto& [k, v] : p5_given_matrices()) {
    says += "#define " + k + " " + v + "\n";
    done += "#undef " + k + "\n";
  }
  for (const auto& v : vary) done += "#undef " + v.name + "\n";

  const std::string undo = "#undef PI\n#undef HALF_PI\n#undef saturate\n";

  std::string vertOutAssign;
  for (const auto& v : vary)
    vertOutAssign += "        material." + v.name + " = " +
                     pad_to_vec4(v.name, v.type) + ";\n";

  std::string fragVaryDefs;
  for (const auto& v : vary)
    fragVaryDefs += "#define " + v.name + " variable_" + v.name + "." +
                    swizzle_for_type(v.type) + "\n";

  out.materialText =
      "material {\n"
      "    name : Painted,\n"
      "    shadingModel : unlit,\n"
      "    requires : [uv0, uv1, color, tangents],\n"
      "    blending : transparent,\n"
      "    culling : none,\n"
      "    flipUV : false,\n"
      "    depthWrite : true,\n"
      "    parameters : [\n" +
      params +
      "\n    ],\n"
      "    variables : [ " +
      varsList +
      " ]\n"
      "}\n\n"
      "vertex {\n" +
      undo + says + vertGlobals +
      "vec4 s_position = vec4(0.0); float s_size; vec3 aPosition; vec3 aNormal; vec2 aTexCoord; vec4 aVertexColor;\n" +
      vertBody +
      "\n    void materialVertex(inout MaterialVertexInputs material) {\n"
      "        vec3 turned;\n"
      "        toTangentFrame(mesh_tangents, turned);\n"
      "        vec4 k = materialParams.s_scale;\n"
      "        aPosition = getPosition().xyz / k.xyz - vec3(0.0, 0.0, k.w), "
      "aNormal = turned * vec3(1.0, -1.0, 1.0), aTexCoord = mesh_uv1, "
      "aVertexColor = mesh_color;\n"
      "        s_stage();\n"
      "        material.worldPosition = mulMat4x4Float3(getWorldFromModelMatrix(), "
      "(s_position.xyz / s_position.w + vec3(0.0, 0.0, k.w)) * k.xyz);\n" +
      vertOutAssign + "    }\n" + done +
      "}\n\n"
      "fragment {\n" +
      toneKeepGlsl + "\n" + undo + says + fragVaryDefs +
      "vec4 s_out = vec4(1.0);\n" + fragBody +
      "\n    void material(inout MaterialInputs material) {\n"
      "        prepareMaterial(material);\n"
      "        s_stage();\n"
      "        vec3 c = clamp(s_out.rgb, 0.0, 1.0);\n"
      "        vec3 linearRgb = materialParams.encoded > 0.5 ? c : mix(c / 12.92, "
      "pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));\n"
      "        material.baseColor = toneKeepPremul(vec4(linearRgb * s_out.a, "
      "s_out.a), materialParams.toneKeep);\n"
      "    }\n" +
      done + "}\n";
  return true;
}

}  // namespace motolii
