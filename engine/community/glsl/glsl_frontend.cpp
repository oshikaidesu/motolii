// Real GLSL preprocessor + AST reflection via Filament's bundled glslang.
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

void glsl_init() {
  static std::once_flag once;
  std::call_once(once, [] { glslang::InitializeProcess(); });
}

namespace {

bool is_ident_start(char c) {
  return std::isalpha((unsigned char)c) || c == '_';
}
bool is_ident_char(char c) {
  return std::isalnum((unsigned char)c) || c == '_';
}

// Resolves #include <name> and #include "name" from an in-memory chunk map.
class MapIncluder : public glslang::TShader::Includer {
 public:
  explicit MapIncluder(const std::map<std::string, std::string>* chunks)
      : chunks_(chunks) {}

  IncludeResult* includeSystem(const char* headerName, const char*,
                               size_t depth) override {
    return lookup(headerName, depth);
  }
  IncludeResult* includeLocal(const char* headerName, const char*,
                              size_t depth) override {
    return lookup(headerName, depth);
  }
  void releaseInclude(IncludeResult* result) override { delete result; }

  const std::string& missing() const { return missing_; }

 private:
  IncludeResult* lookup(const char* name, size_t depth) {
    if (!chunks_ || !name) return nullptr;
    if (depth > 16) {
      missing_ = "include nesting deeper than 16: " + std::string(name);
      return nullptr;
    }
    const auto it = chunks_->find(name);
    if (it == chunks_->end()) {
      if (missing_.empty()) missing_ = name;
      return nullptr;
    }
    return new IncludeResult(it->first, it->second.data(), it->second.size(),
                             nullptr);
  }

  const std::map<std::string, std::string>* chunks_;
  std::string missing_;
};

// Strips #version, #extension, #line, and #pragma lines from source text.
std::string strip_directives(const std::string& src, bool stripLineOnly) {
  std::string out;
  out.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    std::string_view line(src.data() + i, next - i);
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
      if (starts("line") || starts("extension"))
        drop = true;
      else if (!stripLineOnly && starts("version"))
        drop = true;
    }
    if (!drop) out.append(line.data(), line.size());
    i = next;
  }
  return out;
}

// Detects whether source uses GLSL ES 300+ syntax (`#version 300`/`310`/`320`),
// skipping `/* ... */` block comments.
bool wants_es300(const std::string& src) {
  bool inBlock = false;
  for (size_t i = 0; i < src.size();) {
    size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    std::string_view line(src.data() + i, next - i);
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

// Formats a glslang TType into its standard GLSL type name.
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
      case glslang::EbtInt:
        prefix = "i";
        break;
      case glslang::EbtUint:
        prefix = "u";
        break;
      case glslang::EbtBool:
        prefix = "b";
        break;
      case glslang::EbtDouble:
        prefix = "d";
        break;
      default:
        break;
    }
    return std::string(prefix) + "vec" + std::to_string(t.getVectorSize());
  }
  switch (t.getBasicType()) {
    case glslang::EbtFloat:
      return "float";
    case glslang::EbtDouble:
      return "double";
    case glslang::EbtInt:
      return "int";
    case glslang::EbtUint:
      return "uint";
    case glslang::EbtBool:
      return "bool";
    default:
      return t.getCompleteString(true, false, false, false).c_str();
  }
}

class AstReflector : public glslang::TIntermTraverser {
 public:
  explicit AstReflector(GlslReflection& out, const std::set<std::string>& skip)
      : out_(out), skip_(skip) {}

  bool visitAggregate(glslang::TVisit, glslang::TIntermAggregate* node) override {
    if (node->getOp() == glslang::EOpSequence) return true;
    if (node->getOp() == glslang::EOpFunction) {
      std::string fn = node->getName().c_str();
      const size_t paren = fn.find('(');
      if (paren != std::string::npos) fn.resize(paren);
      if (!fn.empty() && fn != "main" && !skip_.count(fn) &&
          seenDecls_.insert(fn).second)
        out_.userDecls.push_back(fn);
      return false;
    }
    if (node->getOp() == glslang::EOpLinkerObjects) {
      for (TIntermNode* item : node->getSequence()) {
        glslang::TIntermSymbol* sym = item->getAsSymbolNode();
        if (!sym) continue;
        const std::string name = sym->getName().c_str();
        if (name.empty() || name.rfind("gl_", 0) == 0 ||
            name.rfind("anon@", 0) == 0)
          continue;
        const auto& t = sym->getType();
        const int arr = t.isArray() ? t.getOuterArraySize() : 1;
        const GlslVar var{name, glsl_type_name(t), arr};
        switch (sym->getQualifier().storage) {
          case glslang::EvqUniform:
            if (seenUniform_.insert(name).second) out_.uniforms.push_back(var);
            break;
          case glslang::EvqVaryingIn:
            if (seenIn_.insert(name).second) out_.inputs.push_back(var);
            break;
          case glslang::EvqVaryingOut:
            if (seenOut_.insert(name).second) out_.outputs.push_back(var);
            break;
          case glslang::EvqGlobal:
          case glslang::EvqConst:
            if (!skip_.count(name) && seenDecls_.insert(name).second)
              out_.userDecls.push_back(name);
            break;
          default:
            break;
        }
      }
      return false;
    }
    return false;
  }

 private:
  GlslReflection& out_;
  const std::set<std::string>& skip_;
  std::set<std::string> seenUniform_, seenIn_, seenOut_, seenDecls_;
};

// Reads the first identifier tokens of a top-level statement (skipping any
// leading `layout(...)` qualifiers) to identify its storage class keyword.
bool statement_matches_strip(std::string_view stmt, bool stripUniforms,
                             bool stripVaryings, bool stripOutputs) {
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
    if (tok == "flat" || tok == "smooth" || tok == "centroid" ||
        tok == "noperspective" || tok == "highp" || tok == "mediump" ||
        tok == "lowp" || tok == "invariant")
      continue;
    if (tok == "precision") return true;
    if (tok == "uniform") return stripUniforms;
    if (tok == "varying" || tok == "in" || tok == "attribute")
      return stripVaryings;
    if (tok == "out") return stripOutputs;
    return false;
  }
  return false;
}

}  // namespace

bool glsl_reflect(const std::string& source, bool isVertex,
                  const std::string& definesPreamble,
                  const std::string& parsePreamble,
                  const std::map<std::string, std::string>* includes,
                  GlslReflection& out, std::string& why) {
  glsl_init();
  out = GlslReflection{};
  const EShLanguage stage = isVertex ? EShLangVertex : EShLangFragment;
  const bool es300 = wants_es300(source);
  const int version = es300 ? 300 : 100;
  const std::string cleanSrc = strip_directives(source, false);

  // Step 1: Real glslang preprocessor (resolves #include, #if/#ifdef/#elif,
  // #define/#undef, and strips all comments).
  std::string prepInput =
      "#version " + std::to_string(version) + (version >= 300 ? " es\n" : "\n");
  if (includes) prepInput += "#extension GL_GOOGLE_include_directive : enable\n";
  prepInput += definesPreamble;
  prepInput += cleanSrc;

  glslang::TShader pre(stage);
  const char* preSrc = prepInput.c_str();
  pre.setStrings(&preSrc, 1);
  MapIncluder includer(includes);
  std::string preprocessed;
  if (!pre.preprocess(&DefaultTBuiltInResource, version, EEsProfile, false,
                      false, EShMsgDefault, &preprocessed, includer)) {
    if (!includer.missing().empty())
      why = "unknown GLSL #include <" + includer.missing() + ">";
    else
      why = std::string("GLSL preprocess: ") + pre.getInfoLog();
    return false;
  }
  out.preprocessed = strip_directives(preprocessed, false);

  // Step 2: Real glslang parser + AST walk (extracts uniforms, varyings,
  // outputs, and user declarations in exact declaration order).
  auto tryParse = [&](int ver, std::string& err) -> bool {
    std::string full =
        "#version " + std::to_string(ver) + (ver >= 300 ? " es\n" : "\n");
    full += "precision highp float;\n";
    full += parsePreamble;
    full += out.preprocessed;
    glslang::TShader sh(stage);
    const char* s = full.c_str();
    sh.setStrings(&s, 1);
    if (!sh.parse(&DefaultTBuiltInResource, ver, EEsProfile, false, false,
                  EShMsgDefault)) {
      err = sh.getInfoLog();
      return false;
    }
    const auto* inter = sh.getIntermediate();
    if (!inter || !inter->getTreeRoot()) return true;
    const std::set<std::string> skip = {
        "linearToOutputTexel", "luminance", "toneMapping"};
    AstReflector reflector(out, skip);
    inter->getTreeRoot()->traverse(&reflector);
    // Also record top-level `struct Name` declarations (glslang folds struct
    // types into symbol types rather than emitting a standalone AST node).
    std::set<std::string> seen(out.userDecls.begin(), out.userDecls.end());
    int braceDepth = 0;
    for (size_t i = 0; i < out.preprocessed.size();) {
      const char c = out.preprocessed[i];
      if (c == '{') {
        ++braceDepth;
        ++i;
      } else if (c == '}') {
        if (braceDepth > 0) --braceDepth;
        ++i;
      } else if (braceDepth == 0 && is_ident_start(c)) {
        const size_t start = i;
        while (i < out.preprocessed.size() && is_ident_char(out.preprocessed[i]))
          ++i;
        if (std::string_view(out.preprocessed.data() + start, i - start) ==
            "struct") {
          while (i < out.preprocessed.size() &&
                 std::isspace((unsigned char)out.preprocessed[i]))
            ++i;
          if (i < out.preprocessed.size() && is_ident_start(out.preprocessed[i])) {
            const size_t nStart = i;
            while (i < out.preprocessed.size() &&
                   is_ident_char(out.preprocessed[i]))
              ++i;
            const std::string name(out.preprocessed.data() + nStart, i - nStart);
            if (!skip.count(name) && seen.insert(name).second)
              out.userDecls.push_back(name);
          }
        }
      } else {
        ++i;
      }
    }
    return true;
  };

  std::string parseErr;
  if (!tryParse(version, parseErr)) {
    // Some shaders omit `#version 300 es` while using GLSL ES 300 syntax.
    if (version == 100) {
      out.uniforms.clear(), out.inputs.clear(), out.outputs.clear(),
          out.userDecls.clear();
      std::string err300;
      if (tryParse(300, err300)) return true;
    }
    why = "GLSL parse: " + parseErr;
    return false;
  }
  return true;
}

std::string glsl_strip_decls(const std::string& preprocessed,
                             bool stripUniforms, bool stripVaryings,
                             bool stripOutputs) {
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
        if (statement_matches_strip(head, stripUniforms, stripVaryings,
                                    stripOutputs)) {
          // Interface block (e.g. `uniform Block { ... } inst;`): skip until trailing `;`.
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
        if (!statement_matches_strip(stmt, stripUniforms, stripVaryings,
                                     stripOutputs))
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

std::string glsl_rewrite_sampler_calls(const std::string& preprocessed,
                                       const std::string& samplerName,
                                       const std::string& replacement) {
  std::string out;
  out.reserve(preprocessed.size());
  for (size_t i = 0; i < preprocessed.size();) {
    if (is_ident_start(preprocessed[i])) {
      const size_t start = i;
      while (i < preprocessed.size() && is_ident_char(preprocessed[i])) ++i;
      const std::string_view fn(preprocessed.data() + start, i - start);
      if (fn == "texture" || fn == "texture2D") {
        size_t p = i;
        while (p < preprocessed.size() &&
               std::isspace((unsigned char)preprocessed[p]))
          ++p;
        if (p < preprocessed.size() && preprocessed[p] == '(') {
          size_t a = p + 1;
          while (a < preprocessed.size() &&
                 std::isspace((unsigned char)preprocessed[a]))
            ++a;
          size_t aEnd = a;
          while (aEnd < preprocessed.size() && is_ident_char(preprocessed[aEnd]))
            ++aEnd;
          if (std::string_view(preprocessed.data() + a, aEnd - a) ==
              samplerName) {
            size_t comma = aEnd;
            while (comma < preprocessed.size() &&
                   std::isspace((unsigned char)preprocessed[comma]))
              ++comma;
            if (comma < preprocessed.size() && preprocessed[comma] == ',') {
              out.append(replacement);
              out.push_back('(');
              i = comma + 1;
              continue;
            }
          }
        }
      }
      out.append(fn.data(), fn.size());
    } else {
      out.push_back(preprocessed[i++]);
    }
  }
  return out;
}

std::string glsl_inject_main_prologue(const std::string& preprocessed,
                                      const std::string& prologue) {
  auto skip_ws = [&](size_t p) {
    while (p < preprocessed.size() &&
           std::isspace((unsigned char)preprocessed[p]))
      ++p;
    return p;
  };
  for (size_t i = 0; i < preprocessed.size();) {
    if (!is_ident_start(preprocessed[i])) {
      ++i;
      continue;
    }
    const size_t start = i;
    while (i < preprocessed.size() && is_ident_char(preprocessed[i])) ++i;
    if (std::string_view(preprocessed.data() + start, i - start) != "void")
      continue;
    size_t p = skip_ws(i);
    const size_t nameStart = p;
    while (p < preprocessed.size() && is_ident_char(preprocessed[p])) ++p;
    if (std::string_view(preprocessed.data() + nameStart, p - nameStart) !=
        "main")
      continue;
    p = skip_ws(p);
    if (p >= preprocessed.size() || preprocessed[p] != '(') continue;
    p = skip_ws(p + 1);
    if (p + 4 <= preprocessed.size() &&
        std::string_view(preprocessed.data() + p, 4) == "void" &&
        (p + 4 == preprocessed.size() || !is_ident_char(preprocessed[p + 4])))
      p = skip_ws(p + 4);
    if (p >= preprocessed.size() || preprocessed[p] != ')') continue;
    p = skip_ws(p + 1);
    if (p >= preprocessed.size() || preprocessed[p] != '{') continue;
    return preprocessed.substr(0, p + 1) + prologue +
           preprocessed.substr(p + 1);
  }
  return preprocessed;
}

}  // namespace motolii
