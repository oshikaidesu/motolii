// Vertex GLSL preprocessor + uniform AST reflection via Filament's bundled glslang.
#include "community/glsl/glsl_frontend.h"

#include <cctype>
#include <mutex>
#include <set>
#include <string_view>

#include <glslang/Include/intermediate.h>
#include <glslang/MachineIndependent/localintermediate.h>
#include <glslang/Public/ShaderLang.h>
#include "sca/builtinResource.h"

namespace motolii {

namespace {

void glsl_init() {
  static std::once_flag once;
  std::call_once(once, [] { glslang::InitializeProcess(); });
}

bool is_ident_start(char c) {
  return std::isalpha((unsigned char)c) || c == '_';
}
bool is_ident_char(char c) {
  return std::isalnum((unsigned char)c) || c == '_';
}

// Strips #version, #extension, and #line directives from source text.
std::string strip_directives(const std::string& src) {
  std::string out;
  out.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    const size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    const std::string_view line(src.data() + i, next - i);
    size_t p = 0;
    while (p < line.size() && (line[p] == ' ' || line[p] == '\t')) ++p;
    bool drop = false;
    if (p < line.size() && line[p] == '#') {
      ++p;
      while (p < line.size() && (line[p] == ' ' || line[p] == '\t')) ++p;
      const std::string_view rest = line.substr(p);
      auto starts = [&](std::string_view kw) {
        return rest.size() >= kw.size() && rest.substr(0, kw.size()) == kw &&
               (rest.size() == kw.size() || !is_ident_char(rest[kw.size()]));
      };
      drop = starts("line") || starts("extension") || starts("version");
    }
    if (!drop) out.append(line.data(), line.size());
    i = next;
  }
  return out;
}

// Detects whether source declares GLSL ES 300+ (`#version 300`/`310`/`320`),
// skipping `/* ... */` block comments.
bool wants_es300(const std::string& src) {
  bool inBlock = false;
  for (size_t i = 0; i < src.size();) {
    const size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    const std::string_view line(src.data() + i, next - i);
    size_t p = 0;
    while (p < line.size()) {
      if (inBlock) {
        const size_t cl = line.find("*/", p);
        if (cl == std::string_view::npos) {
          p = line.size();
          break;
        }
        inBlock = false;
        p = cl + 2;
        continue;
      }
      if (line[p] == ' ' || line[p] == '\t') {
        ++p;
        continue;
      }
      if (p + 1 < line.size() && line[p] == '/' && line[p + 1] == '*') {
        inBlock = true;
        p += 2;
        continue;
      }
      break;
    }
    if (!inBlock && line.substr(p, 8) == "#version") {
      if (line.find("300", p) != std::string_view::npos ||
          line.find("310", p) != std::string_view::npos ||
          line.find("320", p) != std::string_view::npos)
        return true;
    }
    i = next;
  }
  return false;
}

std::string glsl_type_name(const glslang::TType& t) {
  if (t.getBasicType() == glslang::EbtSampler) {
    const auto& s = t.getSampler();
    const char* pfx = s.type == glslang::EbtInt    ? "i"
                      : s.type == glslang::EbtUint ? "u"
                                                   : "";
    if (s.dim == glslang::Esd2D && !s.isShadow() && !s.isArrayed())
      return std::string(pfx) + "sampler2D";
    if (s.dim == glslang::EsdCube && !s.isShadow() && !s.isArrayed())
      return std::string(pfx) + "samplerCube";
    if (s.dim == glslang::Esd3D) return std::string(pfx) + "sampler3D";
    return t.getCompleteString(true, false, false, false).c_str();
  }
  if (t.isMatrix()) {
    const int c = t.getMatrixCols(), r = t.getMatrixRows();
    const char* pfx = t.getBasicType() == glslang::EbtDouble ? "d" : "";
    if (c == r) return std::string(pfx) + "mat" + std::to_string(c);
    return std::string(pfx) + "mat" + std::to_string(c) + "x" +
           std::to_string(r);
  }
  if (t.isVector()) {
    const char* prefix = "";
    switch (t.getBasicType()) {
      case glslang::EbtInt: prefix = "i"; break;
      case glslang::EbtUint: prefix = "u"; break;
      case glslang::EbtBool: prefix = "b"; break;
      case glslang::EbtDouble: prefix = "d"; break;
      default: break;
    }
    return std::string(prefix) + "vec" + std::to_string(t.getVectorSize());
  }
  switch (t.getBasicType()) {
    case glslang::EbtFloat: return "float";
    case glslang::EbtDouble: return "double";
    case glslang::EbtInt: return "int";
    case glslang::EbtUint: return "uint";
    case glslang::EbtBool: return "bool";
    default: return t.getCompleteString(true, false, false, false).c_str();
  }
}

class UniformReflector : public glslang::TIntermTraverser {
 public:
  explicit UniformReflector(GlslReflection& out) : out_(out) {}

  bool visitAggregate(glslang::TVisit, glslang::TIntermAggregate* node) override {
    if (node->getOp() == glslang::EOpSequence) return true;
    if (node->getOp() != glslang::EOpLinkerObjects) return false;
    for (TIntermNode* item : node->getSequence()) {
      glslang::TIntermSymbol* sym = item->getAsSymbolNode();
      if (!sym || sym->getQualifier().storage != glslang::EvqUniform) continue;
      const std::string name = sym->getName().c_str();
      if (name.empty() || name.rfind("gl_", 0) == 0 ||
          name.rfind("anon@", 0) == 0)
        continue;
      if (!seen_.insert(name).second) continue;
      const auto& t = sym->getType();
      out_.uniforms.push_back(
          {name, glsl_type_name(t), t.isArray() ? t.getOuterArraySize() : 1});
    }
    return false;
  }

 private:
  GlslReflection& out_;
  std::set<std::string> seen_;
};

// Returns true if a top-level statement begins with a `precision` or `uniform`
// declaration (after optional `layout(...)` / precision qualifiers).
bool is_uniform_or_precision_stmt(std::string_view stmt) {
  size_t i = 0;
  const auto skip_ws = [&] {
    while (i < stmt.size() && std::isspace((unsigned char)stmt[i])) ++i;
  };
  while (i < stmt.size()) {
    skip_ws();
    if (i >= stmt.size() || !is_ident_start(stmt[i])) return false;
    const size_t start = i;
    while (i < stmt.size() && is_ident_char(stmt[i])) ++i;
    const std::string_view tok = stmt.substr(start, i - start);
    if (tok == "layout") {
      skip_ws();
      if (i < stmt.size() && stmt[i] == '(') {
        int depth = 0;
        while (i < stmt.size()) {
          if (stmt[i] == '(') ++depth;
          else if (stmt[i] == ')' && --depth == 0) {
            ++i;
            break;
          }
          ++i;
        }
      }
      continue;
    }
    if (tok == "highp" || tok == "mediump" || tok == "lowp" ||
        tok == "invariant")
      continue;
    return tok == "precision" || tok == "uniform";
  }
  return false;
}

}  // namespace

bool glsl_reflect(const std::string& source, const std::string& parsePreamble,
                  GlslReflection& out, std::string& why) {
  glsl_init();
  out = GlslReflection{};
  const int version = wants_es300(source) ? 300 : 100;
  const std::string prepInput =
      "#version " + std::to_string(version) + (version >= 300 ? " es\n" : "\n") +
      strip_directives(source);

  glslang::TShader pre(EShLangVertex);
  const char* preSrc = prepInput.c_str();
  pre.setStrings(&preSrc, 1);
  glslang::TShader::ForbidIncluder includer;
  std::string preprocessed;
  if (!pre.preprocess(&DefaultTBuiltInResource, version, EEsProfile, false,
                      false, EShMsgDefault, &preprocessed, includer)) {
    why = std::string("GLSL preprocess: ") + pre.getInfoLog();
    return false;
  }
  out.preprocessed = strip_directives(preprocessed);

  auto tryParse = [&](int ver, std::string& err) -> bool {
    const std::string full =
        "#version " + std::to_string(ver) + (ver >= 300 ? " es\n" : "\n") +
        "precision highp float;\n" + parsePreamble + out.preprocessed;
    glslang::TShader sh(EShLangVertex);
    const char* s = full.c_str();
    sh.setStrings(&s, 1);
    if (!sh.parse(&DefaultTBuiltInResource, ver, EEsProfile, false, false,
                  EShMsgDefault)) {
      err = sh.getInfoLog();
      return false;
    }
    if (const auto* inter = sh.getIntermediate(); inter && inter->getTreeRoot()) {
      UniformReflector reflector(out);
      inter->getTreeRoot()->traverse(&reflector);
    }
    return true;
  };

  std::string parseErr;
  if (!tryParse(version, parseErr)) {
    // Some shaders omit `#version 300 es` while using GLSL ES 300 syntax.
    if (version == 100) {
      out.uniforms.clear();
      std::string err300;
      if (tryParse(300, err300)) return true;
    }
    why = "GLSL parse: " + parseErr;
    return false;
  }
  return true;
}

std::string glsl_strip_uniform_decls(const std::string& preprocessed) {
  std::string out;
  out.reserve(preprocessed.size());
  int depth = 0;
  bool skippingBlock = false;
  size_t stmtStart = 0;
  for (size_t i = 0; i < preprocessed.size(); ++i) {
    const char c = preprocessed[i];
    if (c == '{') {
      if (depth == 0) {
        const std::string_view head(preprocessed.data() + stmtStart,
                                    i - stmtStart);
        if (is_uniform_or_precision_stmt(head)) {
          // Interface block (`uniform Block { ... } inst;`): skip until `;`.
          skippingBlock = true;
        } else {
          out.append(preprocessed, stmtStart, i - stmtStart + 1);
          stmtStart = i + 1;
        }
      }
      ++depth;
    } else if (c == '}') {
      if (depth > 0) --depth;
      if (depth == 0 && !skippingBlock) {
        out.append(preprocessed, stmtStart, i - stmtStart + 1);
        stmtStart = i + 1;
      }
    } else if (c == ';' && depth == 0) {
      if (skippingBlock) {
        skippingBlock = false;
      } else {
        const std::string_view stmt(preprocessed.data() + stmtStart,
                                    i - stmtStart + 1);
        if (!is_uniform_or_precision_stmt(stmt))
          out.append(stmt.data(), stmt.size());
      }
      stmtStart = i + 1;
    }
  }
  if (stmtStart < preprocessed.size())
    out.append(preprocessed, stmtStart, preprocessed.size() - stmtStart);
  return out;
}

std::string glsl_rename_idents(
    const std::string& preprocessed,
    const std::map<std::string, std::string>& renames) {
  if (renames.empty()) return preprocessed;
  std::string out;
  out.reserve(preprocessed.size() + 64);
  for (size_t i = 0; i < preprocessed.size();) {
    if (is_ident_start(preprocessed[i])) {
      const bool afterDot = i > 0 && preprocessed[i - 1] == '.';
      const size_t start = i;
      while (i < preprocessed.size() && is_ident_char(preprocessed[i])) ++i;
      const std::string tok(preprocessed.data() + start, i - start);
      if (!afterDot) {
        if (const auto it = renames.find(tok); it != renames.end()) {
          out.append(it->second);
          continue;
        }
      }
      out.append(tok);
    } else {
      out.push_back(preprocessed[i++]);
    }
  }
  return out;
}

}  // namespace motolii
