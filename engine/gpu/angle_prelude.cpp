// Implements angle_prepare_glsl: parses ISF JSON metadata and prepends thin
// spec-compliant GLSL preludes for Google ANGLE without rewriting shader code.
#include "gpu/angle_prelude.h"

#include <rapidjson/document.h>

#include <cctype>
#include <set>
#include <sstream>
#include <string>
#include <string_view>

namespace motolii {
namespace {

bool extract_isf_json(const std::string& raw, std::string& json_out,
                      std::string& body_out) {
  size_t i = 0;
  // Skip UTF-8 BOM and leading whitespace.
  if (raw.size() >= 3 && (unsigned char)raw[0] == 0xEF &&
      (unsigned char)raw[1] == 0xBB && (unsigned char)raw[2] == 0xBF)
    i = 3;
  while (i < raw.size() && std::isspace((unsigned char)raw[i])) ++i;
  if (i + 2 >= raw.size() || raw[i] != '/' || raw[i + 1] != '*') return false;
  size_t j = i + 2;
  while (j < raw.size() && std::isspace((unsigned char)raw[j])) ++j;
  if (j >= raw.size() || raw[j] != '{') return false;
  const size_t end = raw.find("*/", j);
  if (end == std::string::npos) return false;
  json_out = raw.substr(j, end - j);
  body_out = raw.substr(end + 2);
  return true;
}

bool body_starts_with_version(const std::string& body, size_t* after_line,
                              bool* is_es300) {
  size_t i = 0;
  while (i < body.size() && std::isspace((unsigned char)body[i])) ++i;
  if (body.compare(i, 8, "#version") != 0) return false;
  size_t nl = body.find('\n', i);
  const std::string_view line(body.data() + i,
                              (nl == std::string::npos ? body.size() : nl) - i);
  if (is_es300) *is_es300 = (line.find("300") != std::string_view::npos);
  if (after_line) *after_line = (nl == std::string::npos ? body.size() : nl + 1);
  return true;
}

bool has_token(std::string_view s, std::string_view tok) {
  size_t pos = 0;
  while ((pos = s.find(tok, pos)) != std::string_view::npos) {
    const bool left_ok =
        pos == 0 || !(std::isalnum((unsigned char)s[pos - 1]) || s[pos - 1] == '_');
    const size_t end = pos + tok.size();
    const bool right_ok =
        end >= s.size() || !(std::isalnum((unsigned char)s[end]) || s[end] == '_');
    if (left_ok && right_ok) return true;
    pos = end;
  }
  return false;
}

}  // namespace

bool angle_prepare_glsl(const std::string& raw_source, AnglePreparedGlsl& out,
                        std::string* error, bool prefer_es300,
                        const std::string& raw_vertex_source) {
  out = AnglePreparedGlsl{};
  std::string json_str, body;
  if (extract_isf_json(raw_source, json_str, body)) {
    rapidjson::Document doc;
    if (doc.Parse(json_str.c_str()).HasParseError() || !doc.IsObject()) {
      if (error) *error = "invalid ISF JSON header";
      return false;
    }
    out.is_isf = true;
    if (doc.HasMember("DESCRIPTION") && doc["DESCRIPTION"].IsString())
      out.description = doc["DESCRIPTION"].GetString();
    if (doc.HasMember("CREDIT") && doc["CREDIT"].IsString())
      out.credit = doc["CREDIT"].GetString();

    std::set<std::string> declared_samplers;
    std::set<std::string> declared_uniforms;

    auto read_num = [](const rapidjson::Value& v, double fb) -> double {
      if (v.IsNumber()) return v.GetDouble();
      if (v.IsBool()) return v.GetBool() ? 1.0 : 0.0;
      return fb;
    };

    if (doc.HasMember("INPUTS") && doc["INPUTS"].IsArray()) {
      for (const auto& item : doc["INPUTS"].GetArray()) {
        if (!item.IsObject() || !item.HasMember("NAME") ||
            !item["NAME"].IsString())
          continue;
        AngleIsfInput inp;
        inp.name = item["NAME"].GetString();
        inp.type = (item.HasMember("TYPE") && item["TYPE"].IsString())
                       ? item["TYPE"].GetString()
                       : "float";
        inp.label = (item.HasMember("LABEL") && item["LABEL"].IsString())
                        ? item["LABEL"].GetString()
                        : inp.name;
        if (item.HasMember("MIN")) inp.min_val = read_num(item["MIN"], 0.0);
        if (item.HasMember("MAX")) inp.max_val = read_num(item["MAX"], 1.0);
        if (item.HasMember("DEFAULT")) {
          const auto& def = item["DEFAULT"];
          if (def.IsArray()) {
            for (rapidjson::SizeType k = 0; k < def.Size() && k < 4; ++k)
              inp.def_val[k] = read_num(def[k], 0.0);
          } else {
            inp.def_val[0] = read_num(def, 0.0);
          }
        }
        out.inputs.push_back(std::move(inp));
      }
    }

    if (doc.HasMember("PASSES") && doc["PASSES"].IsArray()) {
      for (const auto& p : doc["PASSES"].GetArray()) {
        if (!p.IsObject()) continue;
        AngleIsfPass pass;
        if (p.HasMember("TARGET") && p["TARGET"].IsString())
          pass.target = p["TARGET"].GetString();
        if (p.HasMember("PERSISTENT") && p["PERSISTENT"].IsBool())
          pass.persistent = p["PERSISTENT"].GetBool();
        if (p.HasMember("FLOAT") && p["FLOAT"].IsBool())
          pass.float_target = p["FLOAT"].GetBool();
        out.passes.push_back(std::move(pass));
      }
    }

    size_t body_offset = 0;
    bool es300 = prefer_es300;
    if (body_starts_with_version(body, &body_offset, &es300)) {
      out.is_es300 = es300;
    } else {
      // Shaders using `#if __VERSION__ <= 120` already handle ES 3.00 natively.
      const bool has_ver_guard = has_token(body, "__VERSION__") ||
                                 has_token(raw_vertex_source, "__VERSION__");
      const bool uses_es1_syntax =
          !has_ver_guard &&
          (has_token(body, "varying") || has_token(body, "attribute") ||
           has_token(raw_vertex_source, "varying") ||
           has_token(raw_vertex_source, "attribute"));
      out.is_es300 = prefer_es300 && !uses_es1_syntax;
    }

    std::ostringstream shared_uniforms;
    shared_uniforms << "uniform int PASSINDEX;\n"
                    << "uniform vec2 RENDERSIZE;\n"
                    << "uniform float TIME;\n"
                    << "uniform float TIMEDELTA;\n"
                    << "uniform int FRAMEINDEX;\n"
                    << "uniform vec4 DATE;\n"
                    << "uniform float DURATION;\n"
                    << "uniform float clip_time;\n"
                    << "uniform float clip_length;\n"
                    << "uniform vec4 frameRect;\n"
                    << "uniform vec4 passRect;\n";

    for (const auto& inp : out.inputs) {
      if (inp.name.empty() || !declared_uniforms.insert(inp.name).second)
        continue;
      if (inp.type == "image" || inp.type == "audio" ||
          inp.type == "audioFFT" || inp.type == "audioLink") {
        shared_uniforms << "uniform sampler2D " << inp.name << ";\n";
        shared_uniforms << "uniform vec2 _" << inp.name << "_imgSize;\n";
        shared_uniforms << "uniform vec4 _" << inp.name << "_imgRect;\n";
        shared_uniforms << "uniform bool _" << inp.name << "_flip;\n";
        shared_uniforms << "#define isf_img_" << inp.name << " " << inp.name
                        << "\n";
        declared_samplers.insert(inp.name);
      } else if (inp.type == "bool" || inp.type == "event") {
        shared_uniforms << "uniform bool " << inp.name << ";\n";
      } else if (inp.type == "long" || inp.type == "int") {
        shared_uniforms << "uniform int " << inp.name << ";\n";
      } else if (inp.type == "color") {
        shared_uniforms << "uniform vec4 " << inp.name << ";\n";
      } else if (inp.type == "point2D") {
        shared_uniforms << "uniform vec2 " << inp.name << ";\n";
      } else {
        shared_uniforms << "uniform float " << inp.name << ";\n";
      }
    }
    for (const auto& pass : out.passes) {
      if (!pass.target.empty() &&
          declared_samplers.insert(pass.target).second &&
          declared_uniforms.insert(pass.target).second) {
        shared_uniforms << "uniform sampler2D " << pass.target << ";\n";
        shared_uniforms << "uniform vec2 _" << pass.target << "_imgSize;\n";
        shared_uniforms << "uniform vec4 _" << pass.target << "_imgRect;\n";
        shared_uniforms << "uniform bool _" << pass.target << "_flip;\n";
        shared_uniforms << "#define isf_img_" << pass.target << " "
                        << pass.target << "\n";
      }
    }
    if (declared_samplers.find("inputImage") == declared_samplers.end() &&
        has_token(body, "inputImage")) {
      shared_uniforms << "uniform sampler2D inputImage;\n";
      shared_uniforms << "uniform vec2 _inputImage_imgSize;\n";
      shared_uniforms << "uniform vec4 _inputImage_imgRect;\n";
      shared_uniforms << "uniform bool _inputImage_flip;\n";
      shared_uniforms << "#define isf_img_inputImage inputImage\n";
    }
    const std::string uniforms_str = shared_uniforms.str();

    std::ostringstream pre;
    if (out.is_es300) {
      pre << "#version 300 es\n"
          << "precision highp float;\n"
          << "precision highp int;\n"
          << "in vec2 v_uv;\n"
          << "in vec2 isf_FragNormCoord;\n"
          << "in vec2 vv_FragNormCoord;\n"
          << "out vec4 _motolii_fragColor;\n"
          << "#define gl_FragColor _motolii_fragColor\n"
          << "#define texture2D texture\n"
          << "#define texture2DLod textureLod\n"
          << "#define texture2DProj textureProj\n"
          << uniforms_str
          << "vec2 IMG_SIZE(sampler2D img) { return vec2(textureSize(img, 0)); }\n"
          << "vec4 IMG_RECT(sampler2D img) { return vec4(0.0, 0.0, vec2(textureSize(img, 0))); }\n";
    } else {
      pre << "#extension GL_OES_standard_derivatives : enable\n"
          << "precision highp float;\n"
          << "precision highp int;\n"
          << "varying vec2 v_uv;\n"
          << "varying vec2 isf_FragNormCoord;\n"
          << "varying vec2 vv_FragNormCoord;\n"
          << uniforms_str
          << "#define IMG_SIZE(img) (RENDERSIZE)\n"
          << "#define IMG_RECT(img) vec4(0.0, 0.0, RENDERSIZE)\n";
    }
    pre << "#define IMG_NORM_PIXEL(img, pt) texture2D(img, pt)\n"
        << "#define IMG_PIXEL(img, pt) texture2D(img, (pt) / RENDERSIZE)\n"
        << "#define IMG_THIS_PIXEL(img) texture2D(img, isf_FragNormCoord)\n"
        << "#define IMG_THIS_NORM_PIXEL(img) texture2D(img, isf_FragNormCoord)\n"
        << "\n"
        << body.substr(body_offset);
    out.source = pre.str();

    if (!raw_vertex_source.empty()) {
      size_t vs_offset = 0;
      body_starts_with_version(raw_vertex_source, &vs_offset, nullptr);
      std::ostringstream vpre;
      if (out.is_es300) {
        vpre << "#version 300 es\n"
             << "precision highp float;\n"
             << "precision highp int;\n"
             << "in vec2 a_pos;\n"
             << "out vec2 v_uv;\n"
             << "out vec2 isf_FragNormCoord;\n"
             << "out vec2 vv_FragNormCoord;\n";
      } else {
        vpre << "precision highp float;\n"
             << "precision highp int;\n"
             << "attribute vec2 a_pos;\n"
             << "varying vec2 v_uv;\n"
             << "varying vec2 isf_FragNormCoord;\n"
             << "varying vec2 vv_FragNormCoord;\n";
      }
      vpre << uniforms_str
           << "void isf_vertShaderInit() {\n"
           << "  vec2 uv = a_pos * 0.5 + 0.5;\n"
           << "  v_uv = uv;\n"
           << "  isf_FragNormCoord = uv;\n"
           << "  vv_FragNormCoord = uv;\n"
           << "  gl_Position = vec4(a_pos, 0.0, 1.0);\n"
           << "}\n"
           << "#define vv_vertShaderInit isf_vertShaderInit\n\n"
           << raw_vertex_source.substr(vs_offset);
      out.vertex_source = vpre.str();
    }
    return true;
  }

  // Shadertoy format (`void mainImage(...)`).
  if (has_token(raw_source, "mainImage")) {
    out.is_shadertoy = true;
    std::ostringstream pre;
    pre << "#extension GL_OES_standard_derivatives : enable\n"
        << "precision highp float;\n"
        << "precision highp int;\n"
        << "uniform vec3 iResolution;\n"
        << "uniform float iTime;\n"
        << "uniform float iTimeDelta;\n"
        << "uniform float iFrameRate;\n"
        << "uniform int iFrame;\n"
        << "uniform vec4 iMouse;\n"
        << "uniform vec4 iDate;\n"
        << "uniform float iSampleRate;\n"
        << "uniform vec3 iChannelResolution[4];\n"
        << "uniform float iChannelTime[4];\n"
        << "uniform sampler2D iChannel0;\n"
        << "uniform sampler2D iChannel1;\n"
        << "uniform sampler2D iChannel2;\n"
        << "uniform sampler2D iChannel3;\n\n"
        << raw_source
        << "\nvoid main() {\n"
        << "  mainImage(gl_FragColor, gl_FragCoord.xy);\n"
        << "}\n";
    out.source = pre.str();
    return true;
  }

  // Raw GLSL ES 1.00 / 3.00: pass completely unmodified.
  size_t after_ver = 0;
  body_starts_with_version(raw_source, &after_ver, &out.is_es300);
  out.source = raw_source;
  return true;
}

}  // namespace motolii
