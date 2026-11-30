// Converts a three.js screen effect into ISF effect text, so isf.cpp can load
// it.
//
// A three.js effect is a module under examples/jsm/shaders/*.js. Its export
// holds a uniforms table and a GLSL fragmentShader that reads the input image
// tDiffuse at the coordinate vUv.
//
// The module is run unmodified in QuickJS, the same way splatfx.cpp runs a
// PlayCanvas effect. The module 'three' is replaced by a small module of
// stand-in classes for the types that uniform values are made of.
//
// The shader is adapted to ISF as described in the ISF primer
// (docs.isf.video, chapter 9). Uniforms become INPUTS and their declarations
// are removed. texture2D is left as it is. tDiffuse becomes ISF's inputImage,
// vUv becomes isf_FragNormCoord, and time becomes TIME.
//
// A parameter's range follows from_three.py. It runs from 0 (or from four times
// the default, if that is negative) up to four times the absolute default, and
// the maximum is at least 1.
//
// three.js's own #include chunks expand from the r186 data beside the bundled
// three.js in third_party/js/three.
#include "community/three/three_isf.h"

#include <quickjs.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <regex>
#include <set>
#include <vector>

#include <sstream>
#include <string>

#include "base/file_read.h"
#include "base/json.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// Stand-in for the 'three' module (Vector/Color/Matrix) a shader module
// imports, in three_stand_ins.js beside this file. Read once.
const std::string& three_stand_ins() {
  static const std::string text =
      read_text(doc_engine("community/three/three_stand_ins.js"));
  return text;
}

// The GLSL pieces three.js concatenates for #include <name>, copied unmodified
// from the MIT-licensed r186 sources into third_party/js/three.
const std::map<std::string, std::string>& three_chunks() {
  static const std::map<std::string, std::string> chunks = [] {
    std::map<std::string, std::string> out;
    rapidjson::Document d;
    const std::string text =
        read_text(doc_engine("third_party/js/three/shader_chunks.json"));
    if (text.empty() || d.Parse(text.c_str()).HasParseError() ||
        !d.HasMember("chunks") || !d["chunks"].IsObject())
      return out;
    for (const auto& one : d["chunks"].GetObject())
      if (one.value.IsString())
        out[one.name.GetString()] = one.value.GetString();
    return out;
  }();
  return chunks;
}

// Returns a line without its end, for matching one line at a time. MSVC's
// std::regex has no multiline flag, so ^ and $ cannot do this on Windows.
std::string line_key(const std::string& line) {
  std::string one = line;
  if (!one.empty() && one.back() == '\n') one.pop_back();
  if (!one.empty() && one.back() == '\r') one.pop_back();
  return one;
}

// Preprocessor comparisons are integer expressions, so a whole number is
// written without the trailing zeroes of std::to_string(double).
std::string define_number(double v) {
  if (v == std::floor(v) && std::fabs(v) < 9007199254740992.0)
    return std::to_string((long long)v);
  char out[64];
  std::snprintf(out, sizeof out, "%.15g", v);
  return out;
}

// Expands line-leading three.js includes. The includes are textual and are
// resolved before the GLSL preprocessor, whether or not they sit in an #ifdef.
std::string expand_three_includes(const std::string& in, std::string& why,
                                  int depth = 0) {
  static const std::regex include_line(
      R"([ \t]*#include[ \t]*<(\w+)>[ \t]*(?://[^\r\n]*)?)");
  if (in.find("#include") == std::string::npos) return in;
  if (depth >= 16) return why = "three.js #include nesting is deeper than 16", "";
  std::string out;
  for (size_t at = 0; at < in.size();) {
    size_t end = in.find('\n', at);
    end = end == std::string::npos ? in.size() : end + 1;
    const std::string line = in.substr(at, end - at);
    at = end;
    const std::string key = line_key(line);
    std::smatch m;
    if (!std::regex_match(key, m, include_line)) {
      out += line;
      continue;
    }
    const std::string name = m[1];
    const auto chunk = three_chunks().find(name);
    if (chunk == three_chunks().end())
      return why = "unknown three.js #include <" + name + ">", "";
    const std::string expanded =
        expand_three_includes(chunk->second, why, depth + 1);
    if (!why.empty()) return "";
    out += expanded;
    if (!expanded.empty() && expanded.back() != '\n') out += '\n';
  }
  return out;
}

// Replaces defined(NAME) in a preprocessor expression by 1 or 0.
std::string pre_defined(const std::string& expr,
                        const std::set<std::string>& defined) {
  static const std::regex said(
      R"(\bdefined\s*(?:\(\s*([A-Za-z_]\w*)\s*\)|([A-Za-z_]\w*)))");
  std::string out;
  size_t at = 0;
  for (std::sregex_iterator m(expr.begin(), expr.end(), said), end; m != end;
       ++m) {
    out.append(expr, at, (size_t)m->position() - at);
    const std::string name = (*m)[1].matched ? (*m)[1].str() : (*m)[2].str();
    out += defined.count(name) ? "1" : "0";
    at = (size_t)m->position() + (size_t)m->length();
  }
  out.append(expr, at, std::string::npos);
  return out;
}

// Evaluates the integer part of GLSL preprocessor expressions. Undefined
// identifiers are zero, as they are to the preprocessor.
int pre_evaluate(const std::string& expression,
                 const std::set<std::string>& defined,
                 const std::map<std::string, int>& values) {
  const std::string s = pre_defined(expression, defined);
  struct Parser {
    const std::string& s;
    const std::map<std::string, int>& values;
    size_t p = 0;
    void space() {
      while (p < s.size() && std::isspace((unsigned char)s[p])) ++p;
    }
    bool eat(const char* op) {
      space();
      const size_t n = std::strlen(op);
      if (s.compare(p, n, op) != 0) return false;
      p += n;
      return true;
    }
    std::pair<std::string, int> binary() {
      space();
      static const std::pair<const char*, int> ops[] = {
          {"||", 1}, {"&&", 2}, {"==", 6}, {"!=", 6}, {"<=", 7},
          {">=", 7}, {"<<", 8}, {">>", 8}, {"|", 3},   {"^", 4},
          {"&", 5},  {"<", 7},  {">", 7},  {"+", 9},   {"-", 9},
          {"*", 10}, {"/", 10}, {"%", 10},
      };
      for (const auto& [op, precedence] : ops)
        if (s.compare(p, std::strlen(op), op) == 0)
          return {op, precedence};
      return {"", -1};
    }
    int apply(const std::string& op, int a, int b) {
      if (op == "||") return a || b;
      if (op == "&&") return a && b;
      if (op == "|") return a | b;
      if (op == "^") return a ^ b;
      if (op == "&") return a & b;
      if (op == "==") return a == b;
      if (op == "!=") return a != b;
      if (op == "<=") return a <= b;
      if (op == ">=") return a >= b;
      if (op == "<") return a < b;
      if (op == ">") return a > b;
      if (op == "<<") return a << b;
      if (op == ">>") return a >> b;
      if (op == "+") return a + b;
      if (op == "-") return a - b;
      if (op == "*") return a * b;
      if (op == "/") return b ? a / b : 0;
      if (op == "%") return b ? a % b : 0;
      return 0;
    }
    int parse(int minimum = 0) {
      int left = unary();
      for (;;) {
        const auto [op, precedence] = binary();
        if (precedence < minimum) break;
        p += op.size();
        left = apply(op, left, parse(precedence + 1));
      }
      return left;
    }
    int unary() {
      space();
      if (eat("!")) return !unary();
      if (eat("+")) return unary();
      if (eat("-")) return -unary();
      if (eat("~")) return ~unary();
      if (eat("(")) {
        const int inside = parse();
        eat(")");
        return inside;
      }
      space();
      if (p < s.size() && std::isdigit((unsigned char)s[p])) {
        const char* first = s.c_str() + p;
        char* after = nullptr;
        const long v = std::strtol(first, &after, 0);
        p += after - first;
        while (p < s.size() &&
               (s[p] == 'u' || s[p] == 'U' || s[p] == 'l' || s[p] == 'L'))
          ++p;
        return (int)v;
      }
      if (p < s.size() &&
          (std::isalpha((unsigned char)s[p]) || s[p] == '_')) {
        const size_t first = p;
        while (p < s.size() &&
               (std::isalnum((unsigned char)s[p]) || s[p] == '_'))
          ++p;
        const auto v = values.find(s.substr(first, p - first));
        return v == values.end() ? 0 : v->second;
      }
      return 0;
    }
  };
  Parser parse{s, values};
  return parse.parse();
}

// Returns only the lines active under the shader's simple preprocessor
// conditionals, so inactive chunk uniforms do not become ISF inputs.
std::string pre_active_lines(
    const std::string& text, const std::set<std::string>& first_defined,
    const std::map<std::string, int>& first_values) {
  std::set<std::string> defined = first_defined;
  std::map<std::string, int> values = first_values;
  struct Branch {
    bool parent;
    bool active;
    bool taken;
  };
  std::vector<Branch> branches;
  const auto active = [&] {
    return branches.empty() ||
           (branches.back().parent && branches.back().active);
  };
  std::string out;
  for (size_t at = 0; at < text.size();) {
    size_t end = text.find('\n', at);
    end = end == std::string::npos ? text.size() : end + 1;
    const std::string line = text.substr(at, end - at);
    at = end;
    const size_t first = line.find_first_not_of(" \t");
    if (first == std::string::npos || line[first] != '#') {
      if (active()) out += line;
      continue;
    }
    std::istringstream directive(line.substr(first + 1));
    std::string word;
    directive >> word;
    std::string rest;
    std::getline(directive, rest);
    if (const size_t cut = rest.find("//"); cut != std::string::npos)
      rest.resize(cut);
    const auto one = [&] {
      std::istringstream read(rest);
      std::string name;
      read >> name;
      return name.substr(0, name.find('('));
    };
    if (word == "ifdef" || word == "ifndef" || word == "if") {
      const bool parent = active();
      const bool yes =
          word == "if" ? pre_evaluate(rest, defined, values) != 0
          : word == "ifdef"
              ? defined.count(one()) != 0
              : defined.count(one()) == 0;
      branches.push_back({parent, yes, yes});
    } else if (word == "elif" && !branches.empty()) {
      Branch& b = branches.back();
      const bool yes = !b.taken && pre_evaluate(rest, defined, values) != 0;
      b.active = yes, b.taken = b.taken || yes;
    } else if (word == "else" && !branches.empty()) {
      Branch& b = branches.back();
      b.active = !b.taken, b.taken = true;
    } else if (word == "endif" && !branches.empty()) {
      branches.pop_back();
    } else if (active() && word == "define") {
      const std::string name = one();
      if (!name.empty()) {
        defined.insert(name);
        std::istringstream read(rest);
        std::string item, value;
        read >> item >> value;
        char* after = nullptr;
        const long number = std::strtol(value.c_str(), &after, 0);
        if (after != value.c_str()) values[name] = (int)number;
      }
    } else if (active() && word == "undef") {
      const std::string name = one();
      defined.erase(name), values.erase(name);
    }
  }
  return out;
}

// QuickJS module loader. Compiles the stand-in source for the name "three" and
// the file at `name` for any other module, without running it. Returns null if
// the module does not compile.
JSModuleDef* three_load(JSContext* cx, const char* name, void*) {
  const std::string src =
      std::string(name) == "three" ? three_stand_ins() : read_text(name);
  JSValue built = JS_Eval(cx, src.c_str(), src.size(), name,
                          JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(built)) return nullptr;
  auto* m = (JSModuleDef*)JS_VALUE_GET_PTR(built);
  JS_FreeValue(cx, built);
  return m;
}

}  // namespace

// See three_isf.h. A three.js scene that includes a ShaderMaterial also writes
// "fragmentShader", so require a module export and exclude WebGLRenderer scenes.
bool three_is(const std::string& file) {
  if (std::filesystem::path(file).extension() != ".js") return false;
  const std::string text = read_text(file);
  return text.find("fragmentShader") != std::string::npos &&
         text.find("export") != std::string::npos &&
         text.find("WebGLRenderer") == std::string::npos;
}

namespace {

// Runs the module `file` and returns the export that has a fragmentShader as
// JSON:
// {"frag": shader, "d": {defines}, "u": {uniform name: value}}. A Vector2 value
// is serialized as {x, y} and a Color as {r, g, b}. On failure returns an empty
// string and sets `why`.
std::string three_said(const std::string& file, std::string& why) {
  JSRuntime* rt = JS_NewRuntime();
  JSContext* cx = JS_NewContext(rt);
  JS_SetModuleLoaderFunc(rt, nullptr, three_load, nullptr);
  const std::string wrap =
      "import * as m from '" +
      std::filesystem::absolute(file).generic_string() +
      "';\n"
      "const S = Object.values(m).find(v => v && typeof v === 'object' && "
      "typeof v.fragmentShader === 'string');\n"
      "globalThis.__said = S ? JSON.stringify({ frag: S.fragmentShader, d: "
      "S.defines || {}, u: Object.fromEntries(Object.entries(S.uniforms || "
      "{}).map(([k, v]) => [k, v ? v.value : null])) }) : '';\n";
  std::string out;
  JSValue ran = JS_Eval(cx, wrap.c_str(), wrap.size(), "<three effect>",
                        JS_EVAL_TYPE_MODULE);
  if (JS_IsException(ran)) {
    JSValue e = JS_GetException(cx);
    const char* s = JS_ToCString(cx, e);
    why = std::string("the three.js module: ") + (s ? s : "?");
    JS_FreeCString(cx, s), JS_FreeValue(cx, e);
  } else {
    for (JSContext* job; JS_ExecutePendingJob(rt, &job) > 0;) {
    }
    JSValue g = JS_GetGlobalObject(cx), s = JS_GetPropertyStr(cx, g, "__said");
    if (const char* c = JS_ToCString(cx, s)) out = c, JS_FreeCString(cx, c);
    JS_FreeValue(cx, s), JS_FreeValue(cx, g);
    if (out.empty()) why = "no export says a fragmentShader";
  }
  JS_FreeValue(cx, ran);
  JS_FreeContext(cx), JS_FreeRuntime(rt);
  return out;
}

}  // namespace

// See three_isf.h. The result is a JSON header comment (CREDIT, ISFVSN,
// INPUTS), followed by #define lines and the adapted shader body.
std::string three_isf(const std::string& file, std::string& why) {
  const std::string said = three_said(file, why);
  rapidjson::Document d;
  if (said.empty() || d.Parse(said.c_str()).HasParseError() ||
      !d.HasMember("frag") || !d["frag"].IsString())
    return why.empty() ? why = "its export does not read" : why, "";
  std::string frag = expand_three_includes(d["frag"].GetString(), why);
  if (!why.empty()) return "";
  const rapidjson::Value none(rapidjson::kObjectType);
  const rapidjson::Value& u =
      d.HasMember("u") && d["u"].IsObject() ? d["u"] : none;
  // Returns the default for uniform `n` from the module's uniform values.
  // `field` selects a component of an object value, and `i` is that component's
  // index. A plain number counts only for component 0. Returns `otherwise` if
  // the value is missing or unusable. A "_three" suffix, added below when a
  // name would clash with an ISF built-in, is ignored.
  const auto value = [&](const std::string& n, const char* field, int i,
                         double otherwise) {
    const std::string k =
        n.size() > 6 && n.compare(n.size() - 6, 6, "_three") == 0
            ? n.substr(0, n.size() - 6)
            : n;
    if (!u.HasMember(k.c_str())) return otherwise;
    const rapidjson::Value& v = u[k.c_str()];
    if (v.IsNumber()) return i == 0 ? v.GetDouble() : otherwise;
    if (v.IsBool()) return (double)v.GetBool();
    if (v.IsObject() && v.HasMember(field) && v[field].IsNumber())
      return v[field].GetDouble();
    return otherwise;
  };
  rapidjson::StringBuffer head;
  rapidjson::Writer<rapidjson::StringBuffer> w(head);
  w.StartObject();
  w.Key("CREDIT"),
      w.String(("three.js (MIT, github.com/mrdoob/three.js): " +
                std::filesystem::path(file).filename().generic_string())
                   .c_str());
  w.Key("ISFVSN"), w.String("2");
  w.Key("INPUTS"), w.StartArray();
  std::string defines;
  bool first = true;
  std::set<std::string> define_names;
  std::map<std::string, int> define_values;
  // The module's defines are emitted before the shader, as three.js's
  // ShaderMaterial does.
  if (d.HasMember("d") && d["d"].IsObject())
    for (auto& one : d["d"].GetObject()) {
      const std::string name = one.name.GetString();
      const std::string text =
          one.value.IsString()   ? std::string(one.value.GetString())
          : one.value.IsNumber() ? define_number(one.value.GetDouble())
          : one.value.IsBool()   ? std::string(one.value.GetBool() ? "1" : "0")
                                 : std::string();
      defines += "#define " + name + " " + text + "\n";
      define_names.insert(name);
      char* after = nullptr;
      const long number = std::strtol(text.c_str(), &after, 0);
      if (after != text.c_str()) define_values[name] = (int)number;
    }
  const std::regex uniform(
      R"([ \t]*uniform[ \t]+(\w+)[ \t]+(\w+)[ \t]*;[ \t]*(//.*)?)");
  const std::string active =
      pre_active_lines(frag, define_names, define_values);
  std::vector<std::pair<std::string, std::string>> uniforms;
  std::set<std::string> seen_uniforms;
  for (size_t at = 0; at < active.size();) {
    size_t end = active.find('\n', at);
    end = end == std::string::npos ? active.size() : end + 1;
    const std::string key = line_key(active.substr(at, end - at));
    at = end;
    std::smatch m;
    if (std::regex_match(key, m, uniform) && seen_uniforms.insert(m[2]).second)
      uniforms.push_back({m[1], m[2]});
  }
  for (const auto& [type, own] : uniforms) {
    // These names are already used by built-in ISF parameters in isf.cpp, so
    // the shader's own uniform is renamed with a "_three" suffix.
    const bool taken =
        own == "resolution" || own == "frame" || own == "passindex";
    const std::string n = taken ? own + "_three" : own;
    if (taken) defines += "#define " + own + " " + n + "\n";
    const auto range = [&](double v) {
      w.Key("MIN"), w.Double(v < 0 ? 4 * v : 0), w.Key("MAX"),
          w.Double(std::max(1.0, 4 * std::fabs(v)));
    };
    if (n == "time" && type == "float") {
      defines += "#define time TIME\n";
      continue;
    }
    // width and height are the image size, which three.js passes set themselves
    // (see HalftonePass.setSize), so they map to RENDERSIZE.
    if ((n == "width" || n == "height") && type == "float") {
      defines +=
          "#define " + n + " RENDERSIZE." + (n == "width" ? "x" : "y") + "\n";
      continue;
    }
    if (type != "vec3") w.StartObject();
    // The first sampler is the input image. Any other sampler is an image
    // input from another layer.
    if (type == "sampler2D") {
      const std::string as = first ? "inputImage" : n;
      if (as != n) defines += "#define " + n + " " + as + "\n";
      w.Key("NAME"), w.String(as.c_str()), w.Key("TYPE"), w.String("image");
      first = false;
    } else if (type == "float" || type == "int") {
      const double v = value(n, "", 0, 0);
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"),
          w.String(type == "int" ? "long" : "float"), w.Key("DEFAULT"),
          w.Double(v), range(v);
    } else if (type == "bool") {
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"), w.String("bool"),
          w.Key("DEFAULT"), w.Bool(value(n, "", 0, 0) != 0);
    } else if (type == "vec2") {
      const double x = value(n, "x", 0, 0), y = value(n, "y", 1, 0);
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"), w.String("point2D"),
          w.Key("DEFAULT"), w.StartArray(), w.Double(x), w.Double(y),
          w.EndArray();
      w.Key("MIN"), w.StartArray(), w.Double(std::min(0.0, 4 * x)),
          w.Double(std::min(0.0, 4 * y)), w.EndArray();
      w.Key("MAX"), w.StartArray(), w.Double(std::max(1.0, 4 * std::fabs(x))),
          w.Double(std::max(1.0, 4 * std::fabs(y))), w.EndArray();
    } else if (type == "vec4") {
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"), w.String("color"),
          w.Key("DEFAULT"), w.StartArray();
      for (const char* f : {"x", "y", "z", "w"}) w.Double(value(n, f, 1, 0));
      w.EndArray();
    } else if (type == "vec3") {
      // ISF has no three-component type, so a vec3 becomes three float inputs.
      // A #define rebuilds the shader's own name from them.
      const bool colour = u.HasMember(n.c_str()) && u[n.c_str()].IsObject() &&
                          u[n.c_str()].HasMember("r");
      const char* const fields[] = {colour ? "r" : "x", colour ? "g" : "y",
                                    colour ? "b" : "z"};
      for (int i = 0; i < 3; ++i) {
        const double v = value(n, fields[i], i, 0);
        w.StartObject(), w.Key("NAME"), w.String((n + "_" + fields[i]).c_str()),
            w.Key("TYPE"), w.String("float"), w.Key("DEFAULT"), w.Double(v);
        if (colour)
          w.Key("MIN"), w.Double(0), w.Key("MAX"), w.Double(1);
        else
          range(v);
        if (i < 2) w.EndObject();
      }
      // The last object is closed by the w.EndObject() after this chain, as for
      // every other type.
      defines += "#define " + n + " vec3(" + n + "_" + fields[0] + ", " + n +
                 "_" + fields[1] + ", " + n + "_" + fields[2] + ")\n";
    } else {
      w.EndObject(), w.EndArray(), w.EndObject();
      return why = "a uniform of a kind ISF has no parameter for: " + type +
                   " " + n,
             "";
    }
    w.EndObject();
  }
  if (first) return why = "it reads no image: not an effect", "";
  w.EndArray(), w.EndObject();
  const std::regex varying_vec2(
      R"([ \t]*varying[ \t]+vec2[ \t]+(\w+)[ \t]*;[ \t]*)");
  const std::regex varying_any(
      R"([ \t]*varying[ \t]+\w+[ \t]+\w+[ \t]*;[ \t]*)");
  std::string body, uv;
  for (size_t at = 0; at < frag.size();) {
    size_t end = frag.find('\n', at);
    end = end == std::string::npos ? frag.size() : end + 1;
    const std::string line = frag.substr(at, end - at);
    at = end;
    const std::string key = line_key(line);
    std::smatch m;
    if (std::regex_match(key, m, uniform)) continue;
    if (uv.empty() && std::regex_match(key, m, varying_vec2)) uv = m[1];
    if (std::regex_match(key, m, varying_any)) continue;
    body += line;
  }
  // The varying vec2 is the position in the image, three.js's vUv under
  // whatever name the shader uses. It maps to isf_FragNormCoord.
  if (!uv.empty()) defines += "#define " + uv + " isf_FragNormCoord\n";
  frag = body;
  // three.js prepends color-space output and luminance() functions to every
  // shader (see WebGLProgram.js), so add them if the shader uses them without
  // defining them. Its default output color space is sRGB; from three.js's
  // linear-srgb working space the matrix part is identity.
  if (frag.find("linearToOutputTexel(") != std::string::npos &&
      frag.find("vec4 linearToOutputTexel") == std::string::npos)
    defines +=
        "vec4 linearToOutputTexel(vec4 value) { return vec4(mix(pow("
        "value.rgb, vec3(0.41666)) * 1.055 - vec3(0.055), value.rgb * 12.92, "
        "vec3(lessThanEqual(value.rgb, vec3(0.0031308)))), value.a); }\n";
  if (frag.find("luminance(") != std::string::npos &&
      frag.find("float luminance") == std::string::npos)
    defines +=
        "float luminance(vec3 rgb) { return dot(vec3(0.2126, 0.7152, 0.0722), "
        "rgb); }\n";
  return "/*" + std::string(head.GetString()) + "*/\n" + defines + frag;
}

}  // namespace motolii
