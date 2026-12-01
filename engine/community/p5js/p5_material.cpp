// Compiles p5.js WEBGL GLSL shaders into a Filament material source through
// ANGLE's own preprocessor, normalization, name mangling and reflection.
#include "community/p5js/p5_material.h"

#include <map>
#include <set>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "community/glsl/angle_translate.h"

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

const char* given_matrix_value(const std::string& name) {
  for (const auto& [k, v] : p5_given_matrices())
    if (k == name) return v.c_str();
  return nullptr;
}

AngleSpec spec_of(const std::string& source) {
  std::istringstream lines(source);
  for (std::string line; std::getline(lines, line);) {
    const size_t at = line.find_first_not_of(" \t\r");
    if (at == std::string::npos || line.compare(at, 8, "#version") != 0)
      continue;
    return line.find("300", at + 8) != std::string::npos ? AngleSpec::WebGL2
                                                         : AngleSpec::WebGL1;
  }
  return AngleSpec::WebGL1;
}

bool interface_word(const std::string& word) {
  return word == "uniform" || word == "in" || word == "out" ||
         word == "attribute" || word == "varying";
}

bool storage_declaration_line(const std::string& line) {
  const size_t at = line.find_first_not_of(" \t\r");
  if (at == std::string::npos) return false;
  const std::string trimmed = line.substr(at);
  if (trimmed.rfind("#version", 0) == 0 || trimmed.rfind("#extension", 0) == 0 ||
      trimmed.rfind("precision", 0) == 0)
    return true;
  if (trimmed.back() != ';') return false;
  std::istringstream words(trimmed);
  std::string first;
  words >> first;
  if (interface_word(first)) return true;
  if (first == "flat" || first == "smooth" || first == "centroid" ||
      first == "invariant") {
    words >> first;
    return first == "in" || first == "out";
  }
  if (first.rfind("layout(", 0) == 0) {
    const size_t close = trimmed.find(')');
    if (close != std::string::npos) {
      std::istringstream rest(trimmed.substr(close + 1));
      rest >> first;
      return first == "in" || first == "out";
    }
  }
  return false;
}

// ANGLE emits every interface declaration as one top-level line. Removing those
// lines leaves user structs, globals and functions untouched.
std::string angle_body(const std::string& glsl) {
  std::istringstream lines(glsl);
  std::string out;
  for (std::string line; std::getline(lines, line);) {
    if (!storage_declaration_line(line)) out += line + "\n";
  }
  return out;
}

int array_count(const AngleVariable& var) {
  int count = 1;
  for (const uint32_t n : var.arraySizes) count *= (int)n;
  return count;
}

void define(const std::string& name, const std::string& value,
            std::string& says, std::string& done) {
  says += "#define " + name + " " + value + "\n";
  done += "#undef " + name + "\n";
}

void define_uniforms(const AngleReflection& reflection, std::string& says,
                     std::string& done) {
  for (const AngleVariable& u : reflection.uniforms) {
    if (u.builtIn || u.mappedName.empty()) continue;
    if (const char* given = given_matrix_value(u.name)) {
      define(u.mappedName, given, says, done);
      continue;
    }
    const char* type = angle_glsl_type_name(u.type);
    const MatTypeSpec* spec = type ? lookup_mat_type(type) : nullptr;
    if (!spec) continue;
    define(u.mappedName,
           u.type == 0x8B5E  // GL_SAMPLER_2D; the only sampler p5 meshes bind.
               ? "materialParams_" + u.name
               : "materialParams." + u.name,
           says, done);
  }
}

bool collect_uniforms(const AngleReflection& reflection, P5MaterialBuild& out,
                      std::set<std::string>& seen, std::string& why) {
  for (const AngleVariable& u : reflection.uniforms) {
    if (u.builtIn || given_matrix_value(u.name)) continue;
    const char* type = angle_glsl_type_name(u.type);
    const MatTypeSpec* spec = type ? lookup_mat_type(type) : nullptr;
    if (!spec) {
      if (u.active) {
        why = "unsupported uniform type in " + u.name;
        return false;
      }
      continue;
    }
    if (seen.insert(u.name).second)
      out.uniforms.push_back(
          P5MaterialUniform{u.name, type, array_count(u), spec->size});
  }
  return true;
}

struct Varying {
  std::string name;
  std::string type;
  std::string vertexMapped;
  std::string fragmentMapped;
};

const char* swizzle_for_type(const std::string& type) {
  if (type == "float") return "x";
  if (type == "vec2") return "xy";
  if (type == "vec3") return "xyz";
  return "xyzw";
}

std::string pad_to_vec4(const std::string& name, const std::string& type) {
  if (type == "float") return "vec4(" + name + ", 0.0, 0.0, 0.0)";
  if (type == "vec2") return "vec4(" + name + ", 0.0, 0.0)";
  if (type == "vec3") return "vec4(" + name + ", 0.0)";
  return name;
}

bool varying_type_ok(const std::string& type) {
  return type == "float" || type == "vec2" || type == "vec3" || type == "vec4";
}

bool add_varying(const AngleVariable& var, bool vertex,
                 std::vector<Varying>& varyings,
                 std::map<std::string, size_t>& indices, std::string& why) {
  if (var.builtIn || var.name.rfind("gl_", 0) == 0) return true;
  const char* type = angle_glsl_type_name(var.type);
  if (!type || !varying_type_ok(type) || !var.arraySizes.empty()) {
    why = "unsupported varying " + var.name;
    return false;
  }
  auto [it, inserted] = indices.try_emplace(var.name, varyings.size());
  if (inserted) varyings.push_back(Varying{var.name, type, "", ""});
  Varying& varying = varyings[it->second];
  if (varying.type != type) {
    why = "varying type mismatch: " + var.name;
    return false;
  }
  (vertex ? varying.vertexMapped : varying.fragmentMapped) = var.mappedName;
  return true;
}

bool collect_varyings(const AngleGlslTranslation& vert,
                      const AngleGlslTranslation& frag,
                      std::vector<Varying>& varyings, std::string& why) {
  std::map<std::string, size_t> indices;
  for (const AngleVariable& var : frag.reflection.inputVaryings)
    if (!add_varying(var, false, varyings, indices, why)) return false;
  for (const AngleVariable& var : vert.reflection.outputVaryings)
    if (!add_varying(var, true, varyings, indices, why)) return false;
  return true;
}

bool fragment_output(const AngleGlslTranslation& frag, AngleVariable& output) {
  bool found = false;
  for (const AngleVariable& var : frag.reflection.outputVariables) {
    if (var.builtIn && var.name != "gl_FragColor" && var.name != "gl_FragData")
      continue;
    if (found) return false;
    output = var;
    found = true;
  }
  return true;
}

}  // namespace

bool p5_build_filament_material(const std::string& vertSrc,
                                const std::string& fragSrc,
                                const std::string& toneKeepGlsl,
                                P5MaterialBuild& out, std::string& why) {
  out = P5MaterialBuild{};
  AngleGlslTranslation vert, frag;
  if (!angle_translate_glsl(vertSrc, AngleStage::Vertex, spec_of(vertSrc), vert,
                            why)) {
    why = "p5 vertex shader: " + why;
    return false;
  }
  if (!angle_translate_glsl(fragSrc, AngleStage::Fragment, spec_of(fragSrc),
                            frag, why)) {
    why = "p5 fragment shader: " + why;
    return false;
  }

  std::set<std::string> seenUniform;
  if (!collect_uniforms(vert.reflection, out, seenUniform, why) ||
      !collect_uniforms(frag.reflection, out, seenUniform, why))
    return false;

  std::vector<Varying> varyings;
  if (!collect_varyings(vert, frag, varyings, why)) return false;

  AngleVariable output;
  if (!fragment_output(frag, output)) {
    why = "p5 fragment shader: multiple fragment outputs are not supported";
    return false;
  }
  if (!output.name.empty() && output.type != 0x8B52) {  // GL_FLOAT_VEC4
    why = "p5 fragment shader: fragment output is not vec4";
    return false;
  }
  const bool usesFragData = output.name == "gl_FragData";

  std::string vertSays, vertDone, fragSays, fragDone;
  define_uniforms(vert.reflection, vertSays, vertDone);
  define_uniforms(frag.reflection, fragSays, fragDone);
  define("gl_Position", "p5_position", vertSays, vertDone);
  define("gl_PointSize", "p5_size", vertSays, vertDone);
  define("main", "p5_user_main", vertSays, vertDone);
  define("main", "p5_user_main", fragSays, fragDone);
  if (output.name == "gl_FragColor")
    define("webgl_FragColor", "p5_out", fragSays, fragDone);
  else if (usesFragData)
    define("webgl_FragData", "p5_fragData", fragSays, fragDone);
  else if (!output.mappedName.empty())
    define(output.mappedName, "p5_out", fragSays, fragDone);

  static const std::map<std::string, std::string> kBuiltinAttrs = {
      {"aPosition", "aPosition"},
      {"aNormal", "aNormal"},
      {"aTexCoord", "aTexCoord"},
      {"aVertexColor", "aVertexColor"},
  };
  std::string vertGlobals =
      "vec4 p5_position = vec4(0.0); float p5_size;\n"
      "vec3 aPosition; vec3 aNormal; vec2 aTexCoord; vec4 aVertexColor;\n";
  for (const AngleVariable& attr : vert.reflection.attributes) {
    if (attr.builtIn) continue;
    const auto builtin = kBuiltinAttrs.find(attr.name);
    const std::string temp = builtin != kBuiltinAttrs.end()
                                 ? builtin->second
                                 : "p5_attr_" + attr.name;
    if (builtin == kBuiltinAttrs.end()) {
      const char* type = angle_glsl_type_name(attr.type);
      if (!type) {
        why = "unsupported attribute type in " + attr.name;
        return false;
      }
      vertGlobals += std::string(type) + " " + temp + ";\n";
    }
    define(attr.mappedName, temp, vertSays, vertDone);
  }
  // ANGLE's mangled names are defined to Filament-owned values only around the
  // normalized body. User functions and structs keep ANGLE's safe `_u` names.
  for (const Varying& varying : varyings) {
    vertGlobals += varying.type + " p5_var_" + varying.name + ";\n";
    if (!varying.vertexMapped.empty())
      define(varying.vertexMapped, "p5_var_" + varying.name, vertSays,
             vertDone);
    if (!varying.fragmentMapped.empty())
      define(varying.fragmentMapped,
             "variable_" + varying.name + "." + swizzle_for_type(varying.type),
             fragSays, fragDone);
  }
  vertSays += vertGlobals;

  std::string params = "        { type : float4, name : s_scale }";
  for (const auto& u : out.uniforms) {
    const MatTypeSpec* spec = lookup_mat_type(u.type);
    params += ",\n        { type : " + std::string(spec->matType);
    if (u.count > 1) params += "[" + std::to_string(u.count) + "]";
    params += ", name : " + u.name + " }";
  }
  params += ",\n        { type : float, name : toneKeep }";

  std::string varsList;
  for (size_t i = 0; i < varyings.size(); ++i) {
    if (i > 0) varsList += ", ";
    varsList += varyings[i].name;
  }

  std::string vertOutAssign;
  for (const Varying& varying : varyings)
    vertOutAssign += "        material." + varying.name + " = " +
                     pad_to_vec4("p5_var_" + varying.name, varying.type) +
                     ";\n";

  const std::string fragOut = usesFragData ? "p5_fragData[0]" : "p5_out";
  const std::string fragGlobals =
      "vec4 p5_out = vec4(1.0);\n" +
      std::string(usesFragData ? "vec4 p5_fragData[" +
                                      std::to_string(array_count(output)) +
                                      "];\n"
                                : "");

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
      vertSays + angle_body(vert.glsl) + vertDone +
      "\n    void materialVertex(inout MaterialVertexInputs material) {\n"
      "        vec3 turned;\n"
      "        toTangentFrame(mesh_tangents, turned);\n"
      "        vec4 k = materialParams.s_scale;\n"
      "        aPosition = getPosition().xyz / k.xyz - vec3(0.0, 0.0, k.w), "
      "aNormal = turned * vec3(1.0, -1.0, 1.0), aTexCoord = mesh_uv1, "
      "aVertexColor = mesh_color;\n"
      "        p5_user_main();\n"
      "        material.worldPosition = mulMat4x4Float3(getWorldFromModelMatrix(), "
      "(p5_position.xyz / p5_position.w + vec3(0.0, 0.0, k.w)) * k.xyz);\n" +
      vertOutAssign + "    }\n" +
      "}\n\n"
      "fragment {\n" +
      toneKeepGlsl + "\n" + fragSays + fragGlobals + angle_body(frag.glsl) +
      fragDone +
      "\n    void material(inout MaterialInputs material) {\n"
      "        prepareMaterial(material);\n"
      "        p5_user_main();\n"
      "        vec3 c = clamp(" + fragOut + ".rgb, 0.0, 1.0);\n"
      "        vec3 linearRgb = mix(c / 12.92, pow((c + 0.055) / 1.055, "
      "vec3(2.4)), step(0.04045, c));\n"
      "        material.baseColor = toneKeepPremul(vec4(linearRgb * " + fragOut +
      ".a, " + fragOut + ".a), materialParams.toneKeep);\n"
      "    }\n"
      "}\n";
  return true;
}

}  // namespace motolii
