// Adapts a p5.js WEBGL shader pair into ISF vertex/fragment shaders using
// glslang's real preprocessor and AST reflection (zero regex).
#include "community/p5js/adapter_p5_shader.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "base/json.h"
#include "community/glsl/glsl_frontend.h"
#include "community/hydra/hydra_isf.h"
#include "community/sites/site_adapter.h"

namespace motolii {

bool adapter_line(const std::vector<double>& keys) {
  if (keys.size() < 3) return false;
  const double by = (keys.back() - keys[0]) / (double)(keys.size() - 1);
  for (size_t i = 0; i < keys.size(); ++i)
    if (std::abs(keys[i] - keys[0] - by * (double)i) >
        1e-6 * (1.0 + std::abs(keys.back())))
      return false;
  return true;
}

bool adapter_p5_shader(const std::string& json, std::string& fs,
                       std::string& vs, std::vector<HydraParameter>& moving,
                       std::string& why) {
  rapidjson::Document all;
  if (all.Parse(json.c_str()).HasParseError() || !all.IsObject())
    return why = "this sketch's shader did not come out whole", false;
  if (!all.HasMember("vert") || !all.HasMember("frag") ||
      !all["vert"].IsString() || !all["frag"].IsString())
    return why =
               "this sketch's shaders are in files beside it: bring the .js "
               "with them",
           false;

  if (!all.HasMember("told") || !all["told"].IsObject() ||
      !all.HasMember("width") || !all["width"].IsNumber() ||
      !all.HasMember("height") || !all["height"].IsNumber() ||
      !all.HasMember("density") || !all["density"].IsNumber() ||
      !all.HasMember("kind") || !all["kind"].IsString())
    return why = "p5 shader probe JSON is incomplete", false;
  const std::string rawVert = all["vert"].GetString();
  const std::string rawFrag = all["frag"].GetString();
  const rapidjson::Value& told = all["told"];
  const double width = all["width"].GetDouble(),
               height = all["height"].GetDouble(),
               density = all["density"].GetDouble();
  if (!(width > 0.0) || !(height > 0.0) || !(density > 0.0))
    return why = "p5 shader probe has non-positive dimensions", false;
  const std::string kind = all["kind"].GetString();

  // Reflect both stages with real glslang (handles GLSL ES 100 & 300,
  // #ifdef branches, multi-variable declarations, comments, and layouts).
  GlslReflection vertRefl, fragRefl;
  if (!glsl_reflect(rawVert, /*isVertex=*/true, "", "", nullptr, vertRefl,
                    why))
    return false;
  if (!glsl_reflect(rawFrag, /*isVertex=*/false, "", "", nullptr, fragRefl,
                    why))
    return false;

  // p5's own matrices flip y, so a sketch that uses them counts corner
  // coordinates from the top. Without them, coordinates count from the bottom.
  const bool down = adapter_has(vertRefl.preprocessed, "uProjectionMatrix");

  std::string head, set, inputs;
  if (!fragRefl.outputs.empty()) {
    head += "#define " + fragRefl.outputs[0].name + " gl_FragColor\n";
  }

  // Strip storage declarations and re-emit AST-reflected stage I/O as clean
  // `varying` lines so isf.cpp merges vertex and fragment stages reliably.
  auto emit_varyings = [](const std::vector<GlslVar>& vars) {
    std::string out;
    for (const GlslVar& v : vars) {
      out += "varying " + v.type + " " + v.name +
             (v.arraySize > 1 ? "[" + std::to_string(v.arraySize) + "]" : "") +
             ";\n";
    }
    return out;
  };
  std::string vert = emit_varyings(vertRefl.inputs) +
                     emit_varyings(vertRefl.outputs) +
                     glsl_strip_decls(vertRefl.preprocessed,
                                      /*stripUniforms=*/true,
                                      /*stripVaryings=*/true,
                                      /*stripOutputs=*/true);
  std::string frag = emit_varyings(fragRefl.inputs) +
                     glsl_strip_decls(fragRefl.preprocessed,
                                      /*stripUniforms=*/true,
                                      /*stripVaryings=*/true,
                                      /*stripOutputs=*/true);

  // Collect all uniforms across vertex & fragment stages from real AST.
  std::map<std::string, std::pair<std::string, int>> names;
  for (const GlslReflection* r : {&vertRefl, &fragRefl})
    for (const GlslVar& u : r->uniforms)
      names[u.name] = {u.type, u.arraySize > 1 ? u.arraySize : 0};

  const auto number = [](double v) {
    char o[32];
    std::snprintf(o, sizeof o, "%.9g", v);
    return std::string(o);
  };
  const auto built = [&](const std::string& type, const std::vector<double>& v,
                         size_t from, size_t n) {
    std::string o = type + "(";
    for (size_t i = 0; i < n; ++i)
      o += (i ? "," : "") + number(from + i < v.size() ? v[from + i] : 0.0);
    return o + ")";
  };
  const auto parameter = [&](const std::string& name, const std::string& label,
                             const std::vector<double>& keys) {
    double low = keys[0], high = keys[0];
    for (const double k : keys)
      low = std::min(low, k), high = std::max(high, k);
    if (adapter_line(keys))
      low = std::min(low, adapter_line_end(keys)),
      high = std::max(high, adapter_line_end(keys));
    inputs += ",{\"NAME\":\"" + name + "\",\"LABEL\":\"" + label +
              "\",\"TYPE\":\"float\",\"DEFAULT\":" + number(keys[0]) +
              ",\"MIN\":" + number(std::min(0.0, low * 2)) +
              ",\"MAX\":" + number(std::max(1.0, high * 2)) + "}";
    if (low != high) moving.push_back({name, keys});
  };

  bool reads = false;
  static const std::set<std::string> taken = {
      "time",      "resolution",  "frame",     "passindex",
      "clip_time", "clip_length", "frameRect", "passRect"};
  for (const auto& [name, info] : names) {
    const auto& [type, row] = info;
    if (type.rfind("sampler", 0) == 0) {
      const std::string fn = reads ? "adapter_none" : "adapter_read";
      vert = glsl_rewrite_sampler_calls(vert, name, fn);
      frag = glsl_rewrite_sampler_calls(frag, name, fn);
      reads = true;
      continue;
    }
    if (taken.count(name))
      head += "#define " + name + " adapter_own_" + name + "\n";
    head += type + " " + name + (row ? "[" + std::to_string(row) + "]" : "") +
            ";\n";
    const bool whole = type == "float" || type == "int" || type == "bool";
    const int wide = whole ? 1
                     : std::isdigit((unsigned char)type.back())
                         ? type.back() - '0'
                         : 1,
              size = type.rfind("mat", 0) == 0 ? wide * wide : wide;
    std::vector<std::vector<double>> samples;
    if (told.HasMember(name.c_str()) && told[name.c_str()].IsArray())
      for (const auto& s : told[name.c_str()].GetArray()) {
        std::vector<double> v;
        if (s.IsNumber())
          v.push_back(s.GetDouble());
        else if (s.IsArray())
          for (const auto& n : s.GetArray())
            v.push_back(n.IsNumber() ? n.GetDouble() : 0.0);
        if (!v.empty()) samples.push_back(v);
      }
    if (samples.empty()) {
      if (type.rfind("mat", 0) == 0 && !row) set += name + "=" + type + "(1.);";
      continue;
    }
    const std::vector<double>& first = samples[0];
    if (row) {
      set += name + "=" + type + "[" + std::to_string(row) + "](";
      for (int i = 0; i < row; ++i)
        set += (i ? "," : "") +
               built(type, first, (size_t)(i * size), (size_t)size);
      set += ");";
      continue;
    }
    if (type.rfind("mat", 0) == 0) {
      set += name + "=" + built(type, first, 0, (size_t)size) + ";";
      continue;
    }
    bool still = true,
         stage = (type == "vec2" || type == "vec3" || type == "ivec2") &&
                 first.size() >= 2 && first[0] > 0;
    const double times = stage ? first[0] / width : 1.0;
    for (const auto& s : samples) {
      still = still && s == first;
      stage = stage && s.size() >= 2 && std::abs(s[0] / width - times) < 1e-6 &&
              std::abs(s[1] / height - times) < 1e-6;
    }
    if (stage) {
      const std::string size2 = "adapter_size()*" + number(times / density);
      set +=
          name + "=" +
          (type == "vec3" ? "vec3(" + size2 + "," +
                                number(first.size() > 2 ? first[2] : 1.0) + ")"
                          : type + "(" + size2 + ")") +
          ";";
      continue;
    }
    if ((type == "vec3" || type == "vec4") && still && first.size() >= 3 &&
        std::all_of(first.begin(), first.end(),
                    [](double v) { return v >= 0.0 && v <= 1.0; })) {
      inputs += ",{\"NAME\":\"door_" + name + "\",\"LABEL\":\"" + name +
                "\",\"TYPE\":\"color\",\"DEFAULT\":[" + number(first[0]) + "," +
                number(first[1]) + "," + number(first[2]) + "," +
                number(first.size() > 3 ? first[3] : 1.0) + "]}";
      set += name + "=door_" + name + (type == "vec3" ? ".rgb;" : ";");
      continue;
    }
    std::string parts;
    for (int i = 0; i < size; ++i) {
      const std::string one =
          "door_" + name + (size > 1 ? "_" + std::to_string(i) : "");
      std::vector<double> keys;
      for (const auto& s : samples)
        keys.push_back(i < (int)s.size() ? s[(size_t)i] : 0.0);
      parameter(one, name + (size > 1 ? " " + std::to_string(i + 1) : ""),
                keys);
      parts += (i ? "," : "") + one;
    }
    set += name + "=" + type +
           (type == "bool" ? "(" + parts + ">.5);" : "(" + parts + ");");
  }

  const double lo = kind == "rect"    ? 0.0
                    : kind == "plane" ? -0.5
                                      : -1.0,
               hi = kind == "rect"    ? 1.0
                    : kind == "plane" ? 0.5
                                      : 1.0;
  std::string start =
      "adapter_told();vec2 adapter_uv=vec2(isf_FragNormCoord.x," +
      std::string(down ? "1.-isf_FragNormCoord.y" : "isf_FragNormCoord.y") +
      ");";
  if (adapter_has(vert, "aTexCoord")) start += "aTexCoord=adapter_uv;";
  if (adapter_has(vert, "aPosition"))
    start += "aPosition=vec3(" + number(lo) + "+adapter_uv*" + number(hi - lo) +
             ",0.);";
  if (adapter_has(vert, "aNormal")) start += "aNormal=vec3(0.,0.,1.);";
  vert = glsl_inject_main_prologue(vert, start);

  vs = "vec2 adapter_size(){return RENDERSIZE;}\n" + head +
       "vec4 adapter_none(vec2 a){return vec4(0.);}\nvec4 adapter_none(vec2 "
       "a,float b){return vec4(0.);}\n#define adapter_read(c) "
       "texture(inputImage,vec2((c).x,1.-(c).y))\nvoid adapter_told(){" +
       set + "}\n" + vert;
  fs = "/*{\"ISFVSN\":\"2\",\"DESCRIPTION\":\"p5.js\",\"CATEGORIES\":[\"p5."
       "js\"],\"INPUTS\":[" +
       (reads ? std::string("{\"NAME\":\"inputImage\",\"TYPE\":\"image\"}") +
                    inputs
        : inputs.empty() ? ""
                         : inputs.substr(1)) +
       "]}*/\n" + frag;
  return true;
}

}  // namespace motolii
