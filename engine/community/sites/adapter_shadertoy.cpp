#include "community/sites/adapter_shadertoy.h"
#include "community/glsl/glsl_frontend.h"

#include <algorithm>
#include <cctype>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <vector>

namespace motolii {

namespace {

bool is_ident_start(char c) {
  return std::isalpha((unsigned char)c) || c == '_';
}
bool is_ident_char(char c) {
  return std::isalnum((unsigned char)c) || c == '_';
}

size_t skip_ws(std::string_view s, size_t i) {
  while (i < s.size() && std::isspace((unsigned char)s[i])) ++i;
  return i;
}

// Returns `t` with its // and /* */ comments removed. A block comment is
// replaced by one space.
std::string adapter_bare(const std::string& t) {
  std::string out;
  for (size_t i = 0; i < t.size(); ++i) {
    if (t.compare(i, 2, "//") == 0) {
      while (i + 1 < t.size() && t[i + 1] != '\n') ++i;
    } else if (t.compare(i, 2, "/*") == 0) {
      if ((i = t.find("*/", i)) == std::string::npos) break;
      ++i, out += ' ';
    } else
      out += t[i];
  }
  return out;
}

// Extracts the last identifier before optional `[...]` and trailing whitespace.
std::string last_decl_ident(std::string_view s) {
  size_t end = s.size();
  while (end > 0 && std::isspace((unsigned char)s[end - 1])) --end;
  if (end > 0 && s[end - 1] == ']') {
    const size_t lb = s.rfind('[', end - 1);
    if (lb != std::string_view::npos) {
      end = lb;
      while (end > 0 && std::isspace((unsigned char)s[end - 1])) --end;
    }
  }
  const size_t idEnd = end;
  while (end > 0 && is_ident_char(s[end - 1])) --end;
  return idEnd > end ? std::string(s.substr(end, idEnd - end)) : "";
}

// Collects top-level declared names (`names`) and `#define` macros (`macros`)
// via deterministic token scanning (zero regex).
void adapter_tab_names(const std::string& code, std::set<std::string>& names,
                       std::set<std::string>& macros) {
  const std::string t = adapter_bare(code);
  std::string head;
  int deep = 0;
  bool fresh = true;
  const auto said = [&](bool opens) {
    const size_t equals = head.find('='), paren = head.find('(');
    size_t p = skip_ws(head, 0);
    if (head.compare(p, 6, "struct") == 0 && p + 6 < head.size() &&
        std::isspace((unsigned char)head[p + 6])) {
      p = skip_ws(head, p + 6);
      const size_t nStart = p;
      while (p < head.size() && is_ident_char(head[p])) ++p;
      if (p > nStart) names.insert(head.substr(nStart, p - nStart));
    } else if (head.find("precision") != std::string::npos) {
    } else if (paren != std::string::npos && (opens || paren < equals)) {
      const std::string fn = last_decl_ident(std::string_view(head).substr(0, paren));
      if (!fn.empty()) names.insert(fn);
    } else if (!opens) {
      std::string part;
      int inner = 0;
      const auto take = [&] {
        const size_t eq = part.find('=');
        const std::string id = last_decl_ident(
            eq == std::string::npos ? std::string_view(part)
                                    : std::string_view(part).substr(0, eq));
        if (!id.empty()) names.insert(id);
        part.clear();
      };
      for (const char c : head) {
        inner += (c == '(') - (c == ')');
        if (c == ',' && !inner)
          take();
        else
          part += c;
      }
      take();
    }
    head.clear();
  };
  for (size_t i = 0; i < t.size(); ++i) {
    const char c = t[i];
    if (fresh && c == '#') {
      size_t end = i;
      while ((end = t.find('\n', end)) != std::string::npos &&
             t[end - 1] == '\\')
        ++end;
      const std::string_view line(
          t.data() + i, (end == std::string::npos ? t.size() : end) - i);
      size_t p = skip_ws(line, 1);
      if (line.substr(p, 6) == "define" && p + 6 < line.size() &&
          std::isspace((unsigned char)line[p + 6])) {
        p = skip_ws(line, p + 6);
        const size_t mStart = p;
        while (p < line.size() && is_ident_char(line[p])) ++p;
        if (p > mStart) macros.insert(std::string(line.substr(mStart, p - mStart)));
      }
      if (end == std::string::npos) break;
      i = end;
      continue;
    }
    fresh = c == '\n' || (fresh && (c == ' ' || c == '\t' || c == '\r'));
    if (c == '{' && !deep++)
      said(true);
    else if (c == '}')
      --deep;
    else if (!deep && c == ';')
      said(false);
    else if (!deep)
      head += c;
  }
}

bool is_shadertoy_builtin_uniform(std::string_view name) {
  static const std::set<std::string_view> kBuiltins = {
      "iTime",        "iGlobalTime",        "iResolution", "iMouse",
      "iFrame",       "iDate",              "iTimeDelta",  "iFrameRate",
      "iSampleRate",  "iChannelTime",       "iChannelResolution",
      "time",         "resolution",         "mouse"};
  if (kBuiltins.count(name)) return true;
  return name.size() == 9 && name.rfind("iChannel", 0) == 0 &&
         std::isdigit((unsigned char)name[8]);
}

}  // namespace

std::string adapter_toy_clean(const std::string& text) {
  // Strip `#iChannelN`, `#version`, `#define iTime|iResolution|iMouse` lines.
  std::string step1;
  step1.reserve(text.size());
  for (size_t i = 0; i < text.size();) {
    const size_t end = text.find('\n', i);
    const size_t next = end == std::string::npos ? text.size() : end + 1;
    const std::string_view line(text.data() + i, next - i);
    size_t p = skip_ws(line, 0);
    bool drop = false;
    if (p < line.size() && line[p] == '#') {
      const std::string_view rest = line.substr(p + 1);
      if (rest.rfind("version", 0) == 0 ||
          (rest.size() >= 9 && rest.rfind("iChannel", 0) == 0 &&
           std::isdigit((unsigned char)rest[8]))) {
        drop = true;
      } else {
        size_t d = skip_ws(rest, 0);
        if (rest.substr(d, 6) == "define" && d + 6 < rest.size() &&
            std::isspace((unsigned char)rest[d + 6])) {
          size_t n = skip_ws(rest, d + 6);
          size_t nEnd = n;
          while (nEnd < rest.size() && is_ident_char(rest[nEnd])) ++nEnd;
          const std::string_view mac = rest.substr(n, nEnd - n);
          if (mac == "iTime" || mac == "iResolution" || mac == "iMouse")
            drop = true;
        }
      }
    }
    if (!drop)
      step1.append(line.data(), line.size());
    else if (end != std::string::npos)
      step1.push_back('\n');
    i = next;
  }

  // Strip built-in `uniform <type> <builtin>[...];` declarations, and drop the
  // `uniform` qualifier on remaining non-sampler uniforms.
  std::string out;
  out.reserve(step1.size());
  for (size_t i = 0; i < step1.size();) {
    if (is_ident_start(step1[i])) {
      const size_t start = i;
      while (i < step1.size() && is_ident_char(step1[i])) ++i;
      const std::string_view tok(step1.data() + start, i - start);
      if (tok == "uniform") {
        size_t tStart = skip_ws(step1, i);
        if (tStart > i && tStart < step1.size() && is_ident_start(step1[tStart])) {
          size_t tEnd = tStart;
          while (tEnd < step1.size() && is_ident_char(step1[tEnd])) ++tEnd;
          const std::string_view ty(step1.data() + tStart, tEnd - tStart);
          size_t nStart = skip_ws(step1, tEnd);
          size_t nEnd = nStart;
          while (nEnd < step1.size() && is_ident_char(step1[nEnd])) ++nEnd;
          const std::string_view varName(step1.data() + nStart, nEnd - nStart);
          if (nStart > tEnd && is_shadertoy_builtin_uniform(varName)) {
            size_t q = skip_ws(step1, nEnd);
            if (q < step1.size() && step1[q] == '[') {
              q = skip_ws(step1, q + 1);
              while (q < step1.size() && std::isdigit((unsigned char)step1[q]))
                ++q;
              q = skip_ws(step1, q);
              if (q < step1.size() && step1[q] == ']') q = skip_ws(step1, q + 1);
            }
            if (q < step1.size() && step1[q] == ';') {
              i = q + 1;
              continue;
            }
          }
          if (ty.rfind("sampler", 0) != 0) {
            i = tStart;
            continue;
          }
        }
      }
      out.append(tok.data(), tok.size());
    } else {
      out.push_back(step1[i++]);
    }
  }
  return out;
}

std::string adapter_tabs_isf(std::string common, std::vector<AdapterTab> tabs,
                             bool film, const std::string& about,
                             const std::string& credit) {
  const bool mouse =
      common.find("iMouse") != std::string::npos ||
      std::any_of(tabs.begin(), tabs.end(), [](const AdapterTab& t) {
        return t.code.find("iMouse") != std::string::npos;
      });
  // Names that ISF reserves for its own parameters (see community/isf/isf.cpp).
  // A tab cannot declare them either.
  static const std::set<std::string> taken = {
      "time",      "resolution",  "frame",     "passindex",
      "clip_time", "clip_length", "frameRect", "passRect"};
  // If Common refers to iChannel, its meaning differs from tab to tab, so
  // Common's code is copied into every tab.
  const bool apart = common.find("iChannel") != std::string::npos;
  if (apart)
    for (AdapterTab& t : tabs) t.code = common + t.code;
  std::vector<std::set<std::string>> names(tabs.size()), macros(tabs.size());
  std::map<std::string, int> many;
  std::set<std::string> shared, own;
  adapter_tab_names(common, own, shared);
  for (size_t k = 0; k < tabs.size(); ++k) {
    // Count how many tabs declare each name. A reserved name counts double, so
    // it is always renamed.
    adapter_tab_names(tabs[k].code, names[k], macros[k]);
    names[k].erase("mainImage");
    for (const std::string& n : names[k]) many[n] += taken.count(n) ? 2 : 1;
  }
  // Rename ISF-reserved identifiers declared in Common and colliding per-tab
  // symbols at the token level (skipping `.member` swizzles/fields) instead of
  // `#define name name_k`, which corrupts `.r`/`.x` swizzles.
  std::map<std::string, std::string> commonRenames;
  for (const std::string& n : own)
    if (taken.count(n)) commonRenames[n] = n + "_common";
  if (!commonRenames.empty()) {
    common = glsl_rename_idents(common, commonRenames);
    for (AdapterTab& t : tabs)
      t.code = glsl_rename_idents(t.code, commonRenames);
  }
  std::string first;
  if (!shared.count("texelFetch")) first = "#define isf_fetch adapter_texelFetch\n";
  std::string body;
  for (size_t k = 0; k < tabs.size(); ++k) {
    std::map<std::string, std::string> tabRenames;
    tabRenames["mainImage"] = "adapter_tab_" + std::to_string(k);
    for (const std::string& n : names[k])
      if (many[n] > 1) tabRenames[n] = n + "_" + std::to_string(k);
    std::string before, after;
    for (int n = 0; n < 4; ++n)
      before += "#define iChannel" + std::to_string(n) + " " +
                std::to_string(tabs[k].channel[n]) + "\n",
          after += "#undef iChannel" + std::to_string(n) + "\n";
    for (const std::string& n : macros[k])
      if (!shared.count(n) && !many.count(n)) after += "#undef " + n + "\n";
    // A tab that defines its own texelFetch, as WebGL1 does, replaces ISF's
    // version, which isf.cpp declares under the name isf_fetch.
    if (macros[k].count("texelFetch") && !shared.count("texelFetch"))
      before += "#undef isf_fetch\n",
          after += "#undef isf_fetch\n#define isf_fetch adapter_texelFetch\n";
    body += "\n// ---- " + tabs[k].name + " ----\n" + before +
            glsl_rename_idents(tabs[k].code, tabRenames) + "\n" + after;
  }
  // For each buffer: a PASSES entry, and the cases of adapter_read and
  // adapter_pixel that read it.
  std::string passes, reads, pixels;
  for (size_t k = 0; k + 1 < tabs.size(); ++k) {
    passes += "{\"TARGET\":\"" + tabs[k].target +
              "\",\"PERSISTENT\":true,\"FLOAT\":true},";
    reads += "if(k==" + std::to_string(k + 1) + ")return texture(isf_img_" +
             tabs[k].target + ",p);";
    pixels += "if(k==" + std::to_string(k + 1) + ")return texelFetch(isf_img_" +
              tabs[k].target + ",p,0);";
  }
  if (film)
    reads += "if(k==0)return texture(isf_img_inputImage,p);",
        pixels += "if(k==0)return texelFetch(isf_img_inputImage,p,0);";
  // The generated main runs the tab that belongs to the current pass.
  std::string run;
  for (size_t k = 0; k < tabs.size(); ++k)
    run +=
        (k ? "else " : "") +
        std::string(tabs.size() > 1 ? "if(PASSINDEX==" + std::to_string(k) + ")"
                                    : "") +
        "adapter_tab_" + std::to_string(k) +
        "(adapter_out,floor(gl_FragCoord.xy)+.5);";
  // Comments on the generated text below.
  // adapter_given sets the Shadertoy uniforms. iMouse comes from a 2D point
  // input that the user can animate with keyframes. The mouse counts as pressed
  // whenever the point is not at (0, 0), and z and w follow Shadertoy's sign
  // convention for iMouse. adapter_smoothstep exists because Tint, the WebGPU
  // shader compiler, rejects smoothstep calls whose edges are known to be equal
  // at compile time, while a GPU draws them. After the tabs, texture is defined
  // the way isf.cpp defines it, so code that follows reads images as usual.
  return std::string("/*{\"ISFVSN\":\"2\",\"DESCRIPTION\":\"") + about + "\"," +
         (credit.empty() ? "" : "\"CREDIT\":\"" + credit + "\",") +
         "\"CATEGORIES\":[\"Shadertoy\"],\"INPUTS\":[" +
         (film ? "{\"NAME\":\"inputImage\",\"TYPE\":\"image\"}" : "") +
         (film && mouse ? "," : "") +
         (mouse ? "{\"NAME\":\"adapter_mouse\",\"LABEL\":\"Mouse\",\"TYPE\":"
                  "\"point2D\",\"DEFAULT\":[0,0]}"
                : "") +
         "]" + (tabs.size() > 1 ? ",\"PASSES\":[" + passes + "{}]" : "") +
         "}*/\n"
         "vec3 iResolution,iChannelResolution[4];float "
         "iTime,iGlobalTime,iTimeDelta,iFrameRate,iSampleRate,iChannelTime[4];"
         "int iFrame;vec4 iMouse,iDate;\n"
         "void "
         "adapter_given(){iResolution=vec3(RENDERSIZE,1.);iChannelResolution="
         "vec3[4](iResolution,iResolution,iResolution,iResolution);iTime="
         "iGlobalTime=TIME;iChannelTime=float[4](TIME,TIME,TIME,TIME);"
         "iTimeDelta=TIMEDELTA;iFrameRate=TIMEDELTA>0.?1./"
         "TIMEDELTA:60.;iSampleRate=44100.;iFrame=FRAMEINDEX;iDate=DATE;" +
         (mouse ? "vec2 "
                  "m=adapter_mouse*RENDERSIZE;iMouse=m==vec2(0.)?vec4(0.):vec4("
                  "m,m.x,-m.y);"
                : "iMouse=vec4(0.);") +
         "}\n"
         "float adapter_smoothstep(float a,float b,float x){return "
         "smoothstep(a,b,x);}\nvec2 adapter_smoothstep(float a,float b,vec2 "
         "x){return smoothstep(a,b,x);}\nvec3 adapter_smoothstep(float a,float "
         "b,vec3 x){return smoothstep(a,b,x);}\nvec4 adapter_smoothstep(float "
         "a,float b,vec4 x){return smoothstep(a,b,x);}\nvec2 "
         "adapter_smoothstep(vec2 a,vec2 b,vec2 x){return "
         "smoothstep(a,b,x);}\nvec3 adapter_smoothstep(vec3 a,vec3 b,vec3 "
         "x){return smoothstep(a,b,x);}\nvec4 adapter_smoothstep(vec4 a,vec4 "
         "b,vec4 x){return smoothstep(a,b,x);}\n"
         "vec4 adapter_read(int k,vec2 p){if(k>=16){k-=16;p=fract(p);}" +
         reads +
         "return vec4(0.);}\nvec4 adapter_pixel(int k,ivec2 "
         "p){k=k&15;p.y=int(RENDERSIZE.y)-1-p.y;" +
         pixels +
         "return vec4(0.);}\n"
         "vec4 adapter_texture(int k,vec2 p){return adapter_read(k,p);}\nvec4 "
         "adapter_texture(int k,vec2 p,float b){return "
         "adapter_read(k,p);}\nvec4 adapter_textureLod(int k,vec2 p,float "
         "l){return adapter_read(k,p);}\nvec4 adapter_textureGrad(int k,vec2 "
         "p,vec2 a,vec2 b){return adapter_read(k,p);}\n"
         "vec4 adapter_textureOffset(int k,vec2 p,ivec2 o){return "
         "adapter_read(k,p+vec2(o)/RENDERSIZE);}\nvec4 "
         "adapter_textureLodOffset(int k,vec2 p,float l,ivec2 o){return "
         "adapter_read(k,p+vec2(o)/RENDERSIZE);}\n"
         "vec4 adapter_texture(int k,vec3 p){return vec4(0.);}\nvec4 "
         "adapter_texture(int k,vec3 p,float b){return vec4(0.);}\nvec4 "
         "adapter_textureLod(int k,vec3 p,float l){return vec4(0.);}\n"
         "vec4 adapter_texelFetch(int k,ivec2 p,int l){return "
         "adapter_pixel(k,p);}\nvec4 adapter_texelFetchOffset(int k,ivec2 "
         "p,int l,ivec2 o){return adapter_pixel(k,p+o);}\nivec2 "
         "adapter_textureSize(int k,int l){return ivec2(RENDERSIZE);}\n"
         "#undef TIME\n#undef texture\n#undef textureLod\n#undef "
         "textureSize\n#undef isf_fetch\n#define texture "
         "adapter_texture\n#define textureLod adapter_textureLod\n#define "
         "textureGrad adapter_textureGrad\n#define textureOffset "
         "adapter_textureOffset\n#define textureLodOffset "
         "adapter_textureLodOffset\n#define texelFetchOffset "
         "adapter_texelFetchOffset\n#define textureSize "
         "adapter_textureSize\n#define sampler2D int\n#define sampler3D "
         "int\n#define samplerCube int\n#define sampler "
         "adapter_sampler\n#define smoothstep adapter_smoothstep\n" +
         first + (apart ? "" : "\n// ---- Common ----\n" + common) + body +
         "\n" +
         "#undef texture\n#undef textureLod\n#undef sampler2D\n#define "
         "texture(i, c) textureLod(i, isf_up(c) * frameRect.zw + frameRect.xy, "
         "0.0)\n"
         "void main(){adapter_given();vec4 adapter_out=vec4(0.,0.,0.,1.);" +
         run +
         (body.find("--alpha") != std::string::npos
              ? "gl_FragColor=adapter_out;}\n"
              : "gl_FragColor=PASSINDEX==" + std::to_string(tabs.size() - 1) +
                    "?vec4(adapter_out.rgb,1.):adapter_out;}\n");
}

}  // namespace motolii
