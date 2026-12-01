#include "document/evaluate/value_at.h"

#include <sqlite3.h>

#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <memory>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "community/quickjs/script.h"
#include "document/document.h"
#include "document/scripts/scripts.h"
#include "media/live_input.h"
#include "media/midi_notes.h"
#include "media/sound_level.h"
#include "media/sound_lipsync.h"
#include "motion/easing_curves.h"
#include "motion/easing_names.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"

namespace motolii {

bool doc_rows(Doc& d, char* ask,
              const std::function<void(sqlite3_stmt*)>& each) {
  sqlite3_stmt* rows = nullptr;
  bool ok = sqlite3_prepare_v2(d.file, ask, -1, &rows, nullptr) == SQLITE_OK;
  while (ok && sqlite3_step(rows) == SQLITE_ROW)
    if (each) each(rows);
  sqlite3_finalize(rows);
  sqlite3_free(ask);
  return ok;
}

void doc_clear_derived_caches(Doc& d) {
  d.place_cache.scripted.clear();
  d.place_cache.tracks.clear();
  d.value_cache.easing_ast.clear();
  d.value_cache.macro_maps.clear();
  d.value_cache.macro_sources.clear();
  d.relations.drivers.clear();
  d.relations.connects.clear();
  d.relations.relationsOf.clear();
  d.look.jsonHoldersValid = false;
}

void doc_forget(Doc& d) {
  doc_core_invalidate_store(d);
  doc_clear_derived_caches(d);
  d.place_cache.halves.clear();
  d.place_cache.talls.clear();
  d.place_cache.placing.clear();
}

void doc_forget_keys(Doc& d, int layer) {
  doc_core_reload_layer(d, layer);
  d.value_cache.macro_maps.erase(layer);
  d.value_cache.macro_sources.erase(layer);
  // Invalidate scripted caches only for `layer`, its ancestor chain (so parent
  // CSS/flex layouts reflow live), and layers whose scripts read other layers.
  if (!d.place_cache.scripted.empty()) {
    std::set<int> drop{layer};
    int up = (int)doc_number(d, layer, "parent", 0, 0);
    for (int hop = 0; up > 0 && hop < 64 && drop.insert(up).second; ++hop)
      up = (int)doc_number(d, up, "parent", 0, 0);
    for (auto it = d.place_cache.scripted.begin();
         it != d.place_cache.scripted.end();) {
      const bool cross = [&] {
        if (drop.count(it->first)) return true;
        for (const std::string& f : script_files(it->second.from))
          if (DocScript* sc = doc_script_of(d, f); sc && sc->run && sc->run->asks())
            return true;
        return false;
      }();
      it = cross ? d.place_cache.scripted.erase(it) : std::next(it);
    }
  }
  if (!d.place_cache.tracks.empty()) {
    std::erase_if(d.place_cache.tracks, [layer](const auto& kv) {
      return std::get<0>(kv.first) == layer;
    });
  }
}

const std::vector<int>& doc_laid(Doc& d) {
  doc_core_refresh_store(d);
  return d.dag_state.store.laid;
}

struct EasingExpr {
  enum class Kind : uint8_t {
    Number,
    String,
    Var,
    Unary,
    Binary,
    Call,
    Ternary,
    Case,
  };
  Kind kind = Kind::Number;
  double num = 0.0;
  std::string text;
  std::vector<EasingExpr> kids;
};

namespace {

constexpr double kPi = 3.14159265358979323846;

// Native evaluation of built-in Cavalry Magic Easing names (easing_names.h).
bool eval_builtin_named_way(const std::string& name, double u, double& out) {
  if (name == "SlowIn") return out = std::pow(u, 3.0), true;
  if (name == "SlowOut") return out = 1.0 - std::pow(1.0 - u, 3.0), true;
  if (name == "SlowInSlowOut")
    return out = u * u * u * (u * (6.0 * u - 15.0) + 10.0), true;
  if (name == "VerySlowIn") return out = std::pow(u, 5.0), true;
  if (name == "VerySlowOut") return out = 1.0 - std::pow(1.0 - u, 5.0), true;
  if (name == "SpringOut")
    return out = 1.0 - std::exp(-5.0 * u) * std::cos(3.0 * kPi * u) * (1.0 - u),
           true;
  if (name == "SmallSpringOut")
    return out = 1.0 - std::exp(-7.0 * u) * std::cos(2.0 * kPi * u) * (1.0 - u),
           true;
  if (name == "BounceOut")
    return out = 1.0 - std::fabs(std::cos(3.5 * kPi * u)) *
                           std::pow(1.0 - u, 2.0),
           true;
  if (name == "Overshoot")
    return out = 1.0 + 2.70158 * std::pow(u - 1.0, 3.0) +
                 1.70158 * std::pow(u - 1.0, 2.0),
           true;
  return false;
}

std::string lower_ascii(std::string_view s) {
  std::string out(s);
  for (char& c : out) c = (char)std::tolower((unsigned char)c);
  return out;
}

struct EasingParser {
  const std::string& src;
  size_t pos = 0;
  int depth = 0;
  static constexpr int kMaxDepth = 64;
  std::string error;

  struct DepthGuard {
    int& d;
    explicit DepthGuard(int& depth) : d(depth) { ++d; }
    ~DepthGuard() { --d; }
  };

  void skip_ws() {
    while (pos < src.size() && std::isspace((unsigned char)src[pos])) ++pos;
  }

  bool match_kw(const char* kw) {
    skip_ws();
    const size_t n = std::strlen(kw);
    if (pos + n > src.size()) return false;
    for (size_t i = 0; i < n; ++i) {
      if (std::tolower((unsigned char)src[pos + i]) !=
          std::tolower((unsigned char)kw[i]))
        return false;
    }
    if (pos + n < src.size() &&
        (std::isalnum((unsigned char)src[pos + n]) || src[pos + n] == '_'))
      return false;
    pos += n;
    return true;
  }

  bool match_op(const char* op) {
    skip_ws();
    const size_t n = std::strlen(op);
    if (pos + n > src.size() || src.compare(pos, n, op) != 0) return false;
    pos += n;
    return true;
  }

  bool fail(const std::string& msg) {
    if (error.empty()) error = msg;
    return false;
  }

  bool parse_expr(EasingExpr& out) {
    if (depth >= kMaxDepth) return fail("easing expression nesting too deep");
    DepthGuard guard(depth);
    return parse_ternary(out);
  }

  bool parse_ternary(EasingExpr& out) {
    if (!parse_or(out)) return false;
    if (match_op("?")) {
      EasingExpr t, f;
      if (!parse_expr(t)) return false;
      if (!match_op(":")) return fail("expected ':' in ternary expression");
      if (!parse_ternary(f)) return false;
      EasingExpr node;
      node.kind = EasingExpr::Kind::Ternary;
      node.kids = {std::move(out), std::move(t), std::move(f)};
      out = std::move(node);
    }
    return true;
  }

  bool parse_or(EasingExpr& out) {
    if (!parse_and(out)) return false;
    while (match_op("||") || match_kw("or")) {
      EasingExpr rhs;
      if (!parse_and(rhs)) return false;
      EasingExpr node;
      node.kind = EasingExpr::Kind::Binary;
      node.text = "or";
      node.kids = {std::move(out), std::move(rhs)};
      out = std::move(node);
    }
    return true;
  }

  bool parse_and(EasingExpr& out) {
    if (!parse_cmp(out)) return false;
    while (match_op("&&") || match_kw("and")) {
      EasingExpr rhs;
      if (!parse_cmp(rhs)) return false;
      EasingExpr node;
      node.kind = EasingExpr::Kind::Binary;
      node.text = "and";
      node.kids = {std::move(out), std::move(rhs)};
      out = std::move(node);
    }
    return true;
  }

  bool parse_cmp(EasingExpr& out) {
    if (!parse_add(out)) return false;
    for (;;) {
      std::string op;
      if (match_op("<=")) op = "<=";
      else if (match_op(">=")) op = ">=";
      else if (match_op("<>") || match_op("!=")) op = "!=";
      else if (match_op("==") || match_op("=")) op = "=";
      else if (match_op("<")) op = "<";
      else if (match_op(">")) op = ">";
      else break;
      EasingExpr rhs;
      if (!parse_add(rhs)) return false;
      EasingExpr node;
      node.kind = EasingExpr::Kind::Binary;
      node.text = std::move(op);
      node.kids = {std::move(out), std::move(rhs)};
      out = std::move(node);
    }
    return true;
  }

  bool parse_add(EasingExpr& out) {
    if (!parse_mul(out)) return false;
    for (;;) {
      std::string op;
      if (match_op("+")) op = "+";
      else if (match_op("-")) op = "-";
      else break;
      EasingExpr rhs;
      if (!parse_mul(rhs)) return false;
      EasingExpr node;
      node.kind = EasingExpr::Kind::Binary;
      node.text = std::move(op);
      node.kids = {std::move(out), std::move(rhs)};
      out = std::move(node);
    }
    return true;
  }

  bool parse_mul(EasingExpr& out) {
    if (!parse_unary(out)) return false;
    for (;;) {
      std::string op;
      if (match_op("*")) op = "*";
      else if (match_op("/")) op = "/";
      else if (match_op("%")) op = "%";
      else break;
      EasingExpr rhs;
      if (!parse_unary(rhs)) return false;
      EasingExpr node;
      node.kind = EasingExpr::Kind::Binary;
      node.text = std::move(op);
      node.kids = {std::move(out), std::move(rhs)};
      out = std::move(node);
    }
    return true;
  }

  bool parse_unary(EasingExpr& out) {
    if (depth >= kMaxDepth) return fail("easing expression nesting too deep");
    DepthGuard guard(depth);
    if (match_op("+")) return parse_unary(out);
    if (match_op("-")) {
      EasingExpr sub;
      if (!parse_unary(sub)) return false;
      out.kind = EasingExpr::Kind::Unary;
      out.text = "-";
      out.kids = {std::move(sub)};
      return true;
    }
    if (match_op("!") || match_kw("not")) {
      EasingExpr sub;
      if (!parse_unary(sub)) return false;
      out.kind = EasingExpr::Kind::Unary;
      out.text = "not";
      out.kids = {std::move(sub)};
      return true;
    }
    return parse_primary(out);
  }

  bool parse_primary(EasingExpr& out) {
    skip_ws();
    if (pos >= src.size()) return fail("unexpected end of easing expression");

    if (match_kw("case")) {
      out.kind = EasingExpr::Kind::Case;
      out.kids.clear();
      const size_t save = pos;
      const bool hasBase = !match_kw("when");
      pos = save;
      out.num = hasBase ? 1.0 : 0.0;
      if (hasBase) {
        EasingExpr base;
        if (!parse_expr(base)) return false;
        out.kids.push_back(std::move(base));
      }
      int branches = 0;
      while (match_kw("when")) {
        EasingExpr cond, val;
        if (!parse_expr(cond)) return false;
        if (!match_kw("then")) return fail("expected THEN in CASE expression");
        if (!parse_expr(val)) return false;
        out.kids.push_back(std::move(cond));
        out.kids.push_back(std::move(val));
        ++branches;
      }
      if (branches == 0) return fail("expected WHEN in CASE expression");
      if (match_kw("else")) {
        EasingExpr el;
        if (!parse_expr(el)) return false;
        out.kids.push_back(std::move(el));
      } else {
        EasingExpr zero;
        zero.kind = EasingExpr::Kind::Number;
        zero.num = 0.0;
        out.kids.push_back(std::move(zero));
      }
      if (!match_kw("end")) return fail("expected END in CASE expression");
      return true;
    }

    if (src[pos] == '(') {
      ++pos;
      if (!parse_expr(out)) return false;
      if (!match_op(")")) return fail("missing ')' in easing expression");
      return true;
    }

    if (src[pos] == '\'' || src[pos] == '"') {
      const char quote = src[pos++];
      std::string s;
      bool closed = false;
      while (pos < src.size()) {
        if (src[pos] == quote) {
          if (pos + 1 < src.size() && src[pos + 1] == quote) {
            s.push_back(quote);
            pos += 2;
            continue;
          }
          ++pos;
          closed = true;
          break;
        }
        s.push_back(src[pos++]);
      }
      if (!closed) return fail("unterminated string in easing expression");
      out.kind = EasingExpr::Kind::String;
      out.text = std::move(s);
      return true;
    }

    if (std::isdigit((unsigned char)src[pos]) ||
        (src[pos] == '.' && pos + 1 < src.size() &&
         std::isdigit((unsigned char)src[pos + 1]))) {
      const char* start = src.c_str() + pos;
      char* end = nullptr;
      const double v = std::strtod(start, &end);
      if (!end || end == start) return fail("invalid number in easing expression");
      pos = (size_t)(end - src.c_str());
      out.kind = EasingExpr::Kind::Number;
      out.num = v;
      return true;
    }

    if (std::isalpha((unsigned char)src[pos]) || src[pos] == '_') {
      const size_t start = pos;
      while (pos < src.size() &&
             (std::isalnum((unsigned char)src[pos]) || src[pos] == '_'))
        ++pos;
      const std::string ident =
          lower_ascii(std::string_view(src).substr(start, pos - start));
      if (match_op("(")) {
        out.kind = EasingExpr::Kind::Call;
        out.text = ident;
        out.kids.clear();
        if (!match_op(")")) {
          for (;;) {
            EasingExpr arg;
            if (!parse_expr(arg)) return false;
            out.kids.push_back(std::move(arg));
            if (match_op(")")) break;
            if (!match_op(","))
              return fail("expected ',' or ')' in function call " + ident);
          }
        }
        return true;
      }
      if (ident == "u" || ident == "t" || ident == "d" || ident == "a" ||
          ident == "b" || ident == "p1" || ident == "p2" || ident == "p3" ||
          ident == "p4" || ident == "pi") {
        out.kind = EasingExpr::Kind::Var;
        out.text = ident;
        return true;
      }
      return fail("unknown identifier in easing expression: " + ident);
    }

    return fail(std::string("unexpected character in easing expression: ") +
                src[pos]);
  }
};

struct EasingEvalCtx {
  Doc& d;
  double u, t, length, a, b;
  const double* p;
  int depth = 0;
  std::string* error = nullptr;

  bool fail(const std::string& msg) {
    if (error && error->empty()) *error = msg;
    return false;
  }

  bool eval(const EasingExpr& e, double& out) {
    switch (e.kind) {
      case EasingExpr::Kind::Number:
        out = e.num;
        return true;
      case EasingExpr::Kind::String:
        out = std::strtod(e.text.c_str(), nullptr);
        return true;
      case EasingExpr::Kind::Var:
        if (e.text == "u") out = u;
        else if (e.text == "t") out = t;
        else if (e.text == "d") out = length;
        else if (e.text == "a") out = a;
        else if (e.text == "b") out = b;
        else if (e.text == "p1") out = p[0];
        else if (e.text == "p2") out = p[1];
        else if (e.text == "p3") out = p[2];
        else if (e.text == "p4") out = p[3];
        else if (e.text == "pi") out = kPi;
        else return fail("unknown variable: " + e.text);
        return true;
      case EasingExpr::Kind::Unary: {
        double v = 0.0;
        if (!eval(e.kids[0], v)) return false;
        out = (e.text == "-") ? -v : (v == 0.0 ? 1.0 : 0.0);
        return true;
      }
      case EasingExpr::Kind::Binary: {
        double l = 0.0;
        if (!eval(e.kids[0], l)) return false;
        if (e.text == "and") {
          if (l == 0.0) return out = 0.0, true;
          double r = 0.0;
          if (!eval(e.kids[1], r)) return false;
          return out = (r != 0.0 ? 1.0 : 0.0), true;
        }
        if (e.text == "or") {
          if (l != 0.0) return out = 1.0, true;
          double r = 0.0;
          if (!eval(e.kids[1], r)) return false;
          return out = (r != 0.0 ? 1.0 : 0.0), true;
        }
        double r = 0.0;
        if (!eval(e.kids[1], r)) return false;
        if (e.text == "+") out = l + r;
        else if (e.text == "-") out = l - r;
        else if (e.text == "*") out = l * r;
        else if (e.text == "/") out = (r == 0.0 ? 0.0 : l / r);
        else if (e.text == "%") out = (r == 0.0 ? 0.0 : std::fmod(l, r));
        else if (e.text == "<") out = l < r ? 1.0 : 0.0;
        else if (e.text == "<=") out = l <= r ? 1.0 : 0.0;
        else if (e.text == ">") out = l > r ? 1.0 : 0.0;
        else if (e.text == ">=") out = l >= r ? 1.0 : 0.0;
        else if (e.text == "=") out = l == r ? 1.0 : 0.0;
        else if (e.text == "!=") out = l != r ? 1.0 : 0.0;
        else return fail("unknown operator: " + e.text);
        return true;
      }
      case EasingExpr::Kind::Ternary: {
        double c = 0.0;
        if (!eval(e.kids[0], c)) return false;
        return eval(c != 0.0 ? e.kids[1] : e.kids[2], out);
      }
      case EasingExpr::Kind::Case: {
        const bool hasBase = e.num != 0.0;
        double base = 0.0;
        size_t i = 0;
        if (hasBase) {
          if (!eval(e.kids[0], base)) return false;
          i = 1;
        }
        const size_t endPairs = e.kids.size() - 1;
        for (; i + 1 < endPairs; i += 2) {
          double cond = 0.0;
          if (!eval(e.kids[i], cond)) return false;
          if (hasBase ? (cond == base) : (cond != 0.0))
            return eval(e.kids[i + 1], out);
        }
        return eval(e.kids.back(), out);
      }
      case EasingExpr::Kind::Call: {
        const std::string& fn = e.text;
        if (fn == "pi") {
          if (!e.kids.empty()) return fail("pi() takes no arguments");
          return out = kPi, true;
        }
        if (fn == "way" || fn == "easing") {
          if (e.kids.size() != 2 || e.kids[0].kind != EasingExpr::Kind::String)
            return fail(fn + "() expects (name, u)");
          if (depth >= 16) return out = u, true;
          double uu = 0.0;
          if (!eval(e.kids[1], uu)) return false;
          if (uu <= 0.0 || uu >= 1.0) return out = uu, true;
          Interp kind;
          if (interp_said(e.kids[0].text, &kind) == 0)
            return out = interp_ease(kind, uu), true;
          out = doc_went_by(d, e.kids[0].text, uu, uu, 1.0, 0.0, 1.0);
          return true;
        }
        if (fn == "anime") {
          if (e.kids.size() != 2 || e.kids[0].kind != EasingExpr::Kind::String)
            return fail("anime() expects (spec, u)");
          double uu = 0.0;
          if (!eval(e.kids[1], uu)) return false;
          static const std::string bundle =
              (doc_engine("third_party/anime") / "anime.umd.min.js")
                  .generic_string();
          std::string err;
          const double went =
              anime_ease(bundle, e.kids[0].text.c_str(), uu, &err);
          if (!err.empty()) return fail(err);
          return out = went, true;
        }
        std::vector<double> args;
        args.reserve(e.kids.size());
        for (const EasingExpr& k : e.kids) {
          double v = 0.0;
          if (!eval(k, v)) return false;
          args.push_back(v);
        }
        if (fn == "bezier") {
          if (args.size() != 5) return fail("bezier() expects 5 arguments");
          out = interp_bezier(interp_clamp(args[1], 0.0, 1.0), args[2],
                              interp_clamp(args[3], 0.0, 1.0), args[4],
                              args[0]);
          return true;
        }
        auto finite_out = [&](double v) {
          out = std::isfinite(v) ? v : 0.0;
          return true;
        };
        if (args.size() == 1) {
          const double x = args[0];
          if (fn == "sin") return finite_out(std::sin(x));
          if (fn == "cos") return finite_out(std::cos(x));
          if (fn == "tan") return finite_out(std::tan(x));
          if (fn == "asin") return finite_out(std::asin(std::clamp(x, -1.0, 1.0)));
          if (fn == "acos") return finite_out(std::acos(std::clamp(x, -1.0, 1.0)));
          if (fn == "atan") return finite_out(std::atan(x));
          if (fn == "sinh") return finite_out(std::sinh(x));
          if (fn == "cosh") return finite_out(std::cosh(x));
          if (fn == "tanh") return finite_out(std::tanh(x));
          if (fn == "exp") return finite_out(std::exp(x));
          if (fn == "log" || fn == "ln") return finite_out(x > 0.0 ? std::log(x) : 0.0);
          if (fn == "log10") return finite_out(x > 0.0 ? std::log10(x) : 0.0);
          if (fn == "log2") return finite_out(x > 0.0 ? std::log2(x) : 0.0);
          if (fn == "sqrt") return finite_out(x >= 0.0 ? std::sqrt(x) : 0.0);
          if (fn == "abs") return finite_out(std::fabs(x));
          if (fn == "floor") return finite_out(std::floor(x));
          if (fn == "ceil" || fn == "ceiling") return finite_out(std::ceil(x));
          if (fn == "round") return finite_out(std::round(x));
        } else if (args.size() == 2) {
          if (fn == "pow" || fn == "power")
            return finite_out(std::pow(args[0], args[1]));
          if (fn == "atan2") return finite_out(std::atan2(args[0], args[1]));
          if (fn == "mod")
            return finite_out(args[1] == 0.0 ? 0.0 : std::fmod(args[0], args[1]));
          if (fn == "round") {
            const double scale = std::pow(10.0, args[1]);
            return finite_out(
                scale > 0.0 && std::isfinite(scale)
                    ? std::round(args[0] * scale) / scale
                    : args[0]);
          }
        }
        if (fn == "min" && !args.empty()) {
          out = *std::min_element(args.begin(), args.end());
          return true;
        }
        if (fn == "max" && !args.empty()) {
          out = *std::max_element(args.begin(), args.end());
          return true;
        }
        if (fn == "clamp" && args.size() == 3) {
          const double lo = std::min(args[1], args[2]);
          const double hi = std::max(args[1], args[2]);
          out = std::isfinite(args[0]) ? std::clamp(args[0], lo, hi) : lo;
          return true;
        }
        return fail("unknown easing function: " + fn);
      }
    }
    return false;
  }
};

std::shared_ptr<EasingExpr> compile_easing_expr(Doc& d,
                                                const std::string& expression,
                                                std::string* error) {
  auto it = d.value_cache.easing_ast.find(expression);
  if (it != d.value_cache.easing_ast.end()) return it->second;
  EasingParser parser{expression};
  auto ast = std::make_shared<EasingExpr>();
  if (!parser.parse_expr(*ast)) {
    const std::string msg =
        parser.error.empty() ? "invalid easing expression" : parser.error;
    if (error) *error = msg;
    d.error = msg;
    return nullptr;
  }
  parser.skip_ws();
  if (parser.pos != expression.size()) {
    const std::string msg = "unexpected trailing text in easing expression: " +
                            expression.substr(parser.pos);
    if (error) *error = msg;
    d.error = msg;
    return nullptr;
  }
  d.value_cache.easing_ast[expression] = ast;
  return ast;
}

}  // namespace

bool doc_easing_has_named(Doc& d, const std::string& name) {
  doc_core_refresh_store(d);
  if (d.dag_state.store.easings.count(name)) return true;
  for (const auto& one : named_ways)
    if (name == one.name) return true;
  return false;
}

bool doc_easing_eval(Doc& d, const std::string& expression, double u, double t,
                     double length, double a, double b, const double* p,
                     double& out, std::string* error) {
  std::shared_ptr<EasingExpr> ast = compile_easing_expr(d, expression, error);
  if (!ast) return false;
  static thread_local int depth = 0;
  struct Guard {
    int& d;
    Guard(int& d) : d(d) { ++d; }
    ~Guard() { --d; }
  } guard{depth};
  if (depth > 16) return out = a, true;
  std::string localErr;
  EasingEvalCtx ctx{d, u, t, length, a, b, p, depth, &localErr};
  if (!ctx.eval(*ast, out)) {
    if (error) *error = localErr;
    d.error = localErr;
    return false;
  }
  return true;
}

double doc_went_by(Doc& d, const std::string& own, double u, double t,
                   double length, double a, double b) {
  std::istringstream said(own);
  std::string easing;
  double p[4] = {0, 0, 0, 0};
  said >> easing;
  for (double& one : p) said >> one;
  doc_core_refresh_store(d);
  if (const auto it = d.dag_state.store.easings.find(easing);
      it != d.dag_state.store.easings.end()) {
    double out = a;
    return doc_easing_eval(d, it->second, u, t, length, a, b, p, out) ? out : a;
  }
  double f = 0.0;
  if (eval_builtin_named_way(easing, u, f)) return a + (b - a) * f;
  for (const auto& one : named_ways) {
    if (easing == one.name) {
      double out = a;
      return doc_easing_eval(d, std::string("a + (b - a) * (") + one.goes + ")",
                             u, t, length, a, b, p, out)
                 ? out
                 : a;
    }
  }
  return a;
}

namespace {
// Returns the nearest ancestor of `layer` that is a nested element (see
// doc_element_add), or 0 if there is none.
int doc_element_above(Doc& d, int layer) {
  for (int p = layer, n = 0; p && n < 64; ++n) {
    const DocKeys& up = doc_keys_of(d, p, "parent");
    p = up.value.empty() ? 0 : (int)up.value.front();
    if (const DocKeys& was = doc_keys_of(d, p, "element_length");
        p && !was.value.empty() && was.value.front() > 0.0)
      return p;
  }
  return 0;
}
// Maps stage time `at` to the time inside nested element `el`, which may be
// shorter or longer than the element's original length. The intro and outro
// keep their original timing. The middle is held, stretched, looped, or looped
// and stretched, according to the `retime` property. After the end the clock is
// blank. Follows Alight Motion's Re-timing and the at() function of NestedClock
// in AbsentMotion's NestedScenes.kt (Apache-2.0, Copyright 2026 The
// AbsentMotion authors). Times are in seconds and are not rounded to frame
// centers. Freeze holds the center of the last frame
// middle() does, rather than the time just after the scene end. Returns -1e9
// when the element is not visible at `at` (the Blank method).
double doc_element_clock(Doc& d, int el, double at) {
  const double origin = doc_number(d, el, "start", 0, 0),
               scene_end =
                   doc_keys_at(d, doc_keys_of(d, el, "element_length"), 0, 0);
  const double lasts = doc_keys_at(d, doc_keys_of(d, el, "duration"), 0, -1),
               layer_end = lasts >= 0.0 ? lasts : scene_end;
  const std::string method = doc_word(d, el, "retime");
  const double local = at - origin;
  if (method == "blank") return local < scene_end ? at : -1e9;
  const double intro = std::clamp(
                   doc_keys_at(d, doc_keys_of(d, el, "retime_in"), 0, 0), 0.0,
                   scene_end),
               out = doc_keys_at(d, doc_keys_of(d, el, "retime_out"), 0, 0);
  const double outro =
                   out > 0.0 ? std::clamp(out, intro, scene_end) : scene_end,
               outro_start = layer_end - (scene_end - outro),
               room = outro_start - intro, span = outro - intro;
  double mapped = local;
  if (local >= outro_start)
    mapped = outro + local - outro_start;
  else if (local >= intro) {
    const double into = local - intro;
    if (method == "stretch" && room > 0.0)
      mapped = intro + into * span / room;
    else if (method == "loop")
      mapped = intro + (span > 0.0 ? std::fmod(into, span) : 0.0);
    else if (method == "loop_stretch" && span > 0.0 && room > 0.0) {
      const double each = room / std::max(1.0, std::round(room / span));
      mapped = intro + std::fmod(into, each) * span / each;
    } else {
      // Freeze, the default method for a new element.
      const double fps = d.stage ? screen_rate(*d.stage) : 60.0,
                   held = (std::ceil(outro * fps - 1e-9) - 0.5) / fps;
      mapped = into < span ? intro + into : std::max(intro, held);
    }
  }
  return origin + mapped;
}
}  // namespace

double doc_element_now(Doc& d, int layer, double at) {
  const int el = layer ? doc_element_above(d, layer) : 0;
  return el ? doc_element_clock(d, el, at) : at;
}

double doc_stepped(Doc& d, int layer, const DocKeys& k, double at) {
  if (k.at.size() < 2 || !layer) return at;
  at = doc_element_now(d, layer, at);
  const DocKeys& rate = doc_keys_of(d, layer, "frame_rate");
  if (rate.value.empty() || !(rate.value.front() > 0.0)) return at;
  const DocKeys& from = doc_keys_of(d, layer, "start");
  const double start = from.value.empty() ? 0.0 : from.value.front(),
               r = rate.value.front();
  return at <= start ? at : start + std::floor((at - start) * r + 1e-9) / r;
}

namespace {
// Returns the macro target driving `name` on `layer` from its `macro_map` word
// ("<slot> <prop> <lo> <hi>" per line), or nullptr when unmapped.
const DocValueCache::MacroTarget* doc_macro_target(Doc& d, int layer,
                                                   const char* name) {
  if (layer <= 0 || !name || std::strncmp(name, "macro_", 6) == 0)
    return nullptr;
  auto it = d.value_cache.macro_maps.find(layer);
  if (it == d.value_cache.macro_maps.end()) {
    std::unordered_map<std::string, DocValueCache::MacroTarget,
                       DocValueCache::NameHash, std::equal_to<>>
        parsed;
    const std::string raw = doc_word(d, layer, "macro_map");
    if (!raw.empty()) {
      std::istringstream lines(raw);
      for (std::string line; std::getline(lines, line);) {
        std::istringstream in(line);
        int slot = 0;
        std::string prop;
        double lo = 0.0, hi = 1.0;
        if ((in >> slot >> prop >> lo >> hi) && slot >= 1 && slot <= 8 &&
            !prop.empty() && prop.rfind("macro_", 0) != 0) {
          parsed[std::move(prop)] = {slot, lo, hi};
        }
      }
    }
    it = d.value_cache.macro_maps.emplace(layer, std::move(parsed)).first;
  }
  const auto found = it->second.find(std::string_view(name));
  return found == it->second.end() ? nullptr : &found->second;
}

// Parses `macro_sources` word property once per layer into 8 slot descriptors.
const DocValueCache::MacroSource& doc_macro_source(Doc& d, int layer,
                                                   int slot) {
  static const DocValueCache::MacroSource kDefault{};
  if (layer <= 0 || slot < 1 || slot > 8) return kDefault;
  auto it = d.value_cache.macro_sources.find(layer);
  if (it == d.value_cache.macro_sources.end()) {
    std::array<DocValueCache::MacroSource, 8> parsed{};
    const std::string raw = doc_word(d, layer, "macro_sources");
    if (!raw.empty()) {
      std::istringstream lines(raw);
      for (std::string line; std::getline(lines, line);) {
        std::istringstream in(line);
        int s = 0;
        std::string kind;
        if (!(in >> s >> kind) || s < 1 || s > 8) continue;
        DocValueCache::MacroSource src;
        if (kind == "wave") {
          src.kind = DocValueCache::MacroSource::kWave;
          src.sub = "sine";
          src.a = 1.0;
          src.b = 0.0;
          in >> src.sub >> src.a >> src.b;
        } else if (kind == "audio") {
          src.kind = DocValueCache::MacroSource::kAudio;
          src.ref = 0;
          src.a = 1.5;
          src.b = 0.05;
          in >> src.ref >> src.a >> src.b;
        } else if (kind == "midi") {
          src.kind = DocValueCache::MacroSource::kMidi;
          src.sub = "vel";
          src.ref = -1;
          in >> src.sub >> src.ref;
          std::string rest;
          std::getline(in, rest);
          const size_t first = rest.find_first_not_of(" \t\r");
          if (first != std::string::npos) src.path = rest.substr(first);
        } else if (kind == "layer") {
          src.kind = DocValueCache::MacroSource::kLayer;
          src.ref = 0;
          src.sub = "rotate";
          src.a = 0.0;
          src.b = 1.0;
          in >> src.ref >> src.sub >> src.a >> src.b;
        } else if (kind == "osc") {
          src.kind = DocValueCache::MacroSource::kOsc;
          src.path = "/slider/1";
          src.a = 0.0;
          src.b = 1.0;
          in >> src.path >> src.a >> src.b;
        } else if (kind == "lipsync") {
          src.kind = DocValueCache::MacroSource::kLipsync;
          src.ref = 0;
          src.sub = "open";
          src.a = 1.5;
          in >> src.ref >> src.sub >> src.a;
        } else {
          src.kind = DocValueCache::MacroSource::kKnob;
        }
        parsed[(size_t)(s - 1)] = std::move(src);
      }
    }
    it = d.value_cache.macro_sources.emplace(layer, std::move(parsed)).first;
  }
  return it->second[(size_t)(slot - 1)];
}

double macro_hash01(int64_t n) {
  uint64_t x = (uint64_t)n * 0x9e3779b97f4a7c15ULL;
  x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
  x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
  x = x ^ (x >> 31);
  return (double)(x >> 11) * (1.0 / (double)(1ULL << 53));
}

double eval_wave_signal(const std::string& shape, double hz, double phase,
                        double at) {
  const double t = at * hz + phase;
  const double f = t - std::floor(t);
  if (shape == "tri") return 1.0 - std::fabs(2.0 * f - 1.0);
  if (shape == "saw") return f;
  if (shape == "square") return f < 0.5 ? 1.0 : 0.0;
  if (shape == "noise") {
    const int64_t i = (int64_t)std::floor(t);
    const double u = f * f * (3.0 - 2.0 * f);
    return macro_hash01(i) * (1.0 - u) + macro_hash01(i + 1) * u;
  }
  constexpr double kTwoPi = 6.28318530717958647692;
  return 0.5 + 0.5 * std::sin(kTwoPi * t);
}

double eval_audio_layer_rms(Doc& d, int src_layer, double at, double smooth) {
  const std::string file = doc_word(d, src_layer, "file");
  if (file.empty()) return 0.0;
  const SoundRead* read = sound_of(file);
  if (!read) return 0.0;
  const double start = doc_number(d, src_layer, "start", 0, 0),
               lasts = doc_number(d, src_layer, "duration", 0, -1);
  if (at < start || (lasts >= 0 && at >= start + lasts)) return 0.0;
  const double begin = doc_number(d, src_layer, "begin", 0, 0),
               speed = doc_number(d, src_layer, "speed", 0, 1),
               vol = std::max(0.0, doc_number(d, src_layer, "volume", at, 1));
  if (vol <= 0.0) return 0.0;
  const int n =
      std::clamp((int)std::lround(std::max(0.02, smooth) * sound_rate), 512,
                 16384);
  std::vector<float> wave((size_t)n, 0.f);
  sound_wave(read, begin + (at - start) * speed, wave.data(), n);
  double sq = 0.0;
  for (float s : wave) sq += (double)s * (double)s;
  return std::sqrt(sq / (double)n) * 2.5 * vol;
}

double eval_audio_signal(Doc& d, int ref_layer, double gain, double smooth,
                         double at) {
  double level = 0.0;
  if (ref_layer > 0) {
    level = eval_audio_layer_rms(d, ref_layer, at, smooth);
  } else {
    for (const int t : doc_laid(d)) {
      const std::string k = doc_word(d, t, "kind");
      if (k != "video" && k != "sound") continue;
      level = std::max(level, eval_audio_layer_rms(d, t, at, smooth));
    }
  }
  return std::clamp(level * std::max(0.0, gain), 0.0, 1.0);
}

double eval_lipsync_layer(Doc& d, int src_layer, const std::string& vowel,
                          double at) {
  const std::string file = doc_word(d, src_layer, "file");
  if (file.empty()) return 0.0;
  const SoundRead* read = sound_of(file);
  if (!read) return 0.0;
  const double start = doc_number(d, src_layer, "start", 0, 0),
               lasts = doc_number(d, src_layer, "duration", 0, -1);
  if (at < start || (lasts >= 0 && at >= start + lasts)) return 0.0;
  const double begin = doc_number(d, src_layer, "begin", 0, 0),
               speed = doc_number(d, src_layer, "speed", 0, 1),
               vol = std::max(0.0, doc_number(d, src_layer, "volume", at, 1));
  if (vol <= 0.0) return 0.0;
  const LipSyncState st = sound_lipsync(read, begin + (at - start) * speed);
  double v = st.open;
  if (vowel == "a") v = st.a;
  else if (vowel == "i") v = st.i;
  else if (vowel == "u") v = st.u;
  else if (vowel == "e") v = st.e;
  else if (vowel == "o") v = st.o;
  else if (vowel == "energy") v = st.energy;
  return v * vol;
}

double eval_lipsync_signal(Doc& d, int ref_layer, const std::string& vowel,
                           double gain, double at) {
  double val = 0.0;
  if (ref_layer > 0) {
    val = eval_lipsync_layer(d, ref_layer, vowel, at);
  } else {
    for (const int t : doc_laid(d)) {
      const std::string k = doc_word(d, t, "kind");
      if (k != "video" && k != "sound") continue;
      val = std::max(val, eval_lipsync_layer(d, t, vowel, at));
    }
  }
  return std::clamp(val * std::max(0.0, gain), 0.0, 1.0);
}

double eval_midi_signal(Doc& d, int layer, const std::string& mode, int channel,
                        const std::string& path, double at) {
  if (path == "live") {
    live_midi_ensure_started();
    const LiveMidiSnapshot st = live_midi_read(channel);
    if (mode == "gate") return st.gate;
    if (mode == "pitch")
      return st.gate > 0.0 ? std::clamp(((double)st.pitch - 24.0) / 84.0, 0.0, 1.0)
                           : 0.0;
    return std::clamp(st.velocity, 0.0, 1.0);
  }
  std::string file = path;
  if (file.empty()) {
    file = doc_word(d, layer, "script");
  } else if (file.rfind("layer:", 0) == 0) {
    const int src = std::atoi(file.c_str() + 6);
    file = src > 0 ? doc_word(d, src, "script") : "";
  }
  if (file.empty()) return 0.0;
  const auto& notes = midi_of(file);
  const MidiNote* active = nullptr;
  for (const auto& note : notes) {
    if (note.on > at) break;
    if (at < note.off) active = &note;
  }
  if (!active) return 0.0;
  if (mode == "gate") return 1.0;
  if (mode == "pitch")
    return std::clamp(((double)active->pitch - 24.0) / 84.0, 0.0, 1.0);
  return std::clamp((double)active->velocity / 127.0, 0.0, 1.0);
}

int macro_slot_of(const char* name) {
  if (!name || std::strncmp(name, "macro_", 6) != 0) return 0;
  if (name[6] >= '1' && name[6] <= '8' && name[7] == '\0')
    return name[6] - '0';
  return 0;
}

// Evaluates a macro slot's normalized 0..1 signal at time `at`.
// Cycle-guarded so cross-layer bindings cannot recurse infinitely.
// 詳細: docs/design/macros.md
double doc_macro_signal(Doc& d, int layer, int slot, double at) {
  thread_local int macro_depth = 0;
  if (macro_depth >= 8 || slot < 1 || slot > 8) return 0.0;
  struct Guard {
    int& depth;
    Guard(int& v) : depth(v) { ++depth; }
    ~Guard() { --depth; }
  } guard(macro_depth);

  const auto& src = doc_macro_source(d, layer, slot);
  switch (src.kind) {
    case DocValueCache::MacroSource::kWave:
      return std::clamp(eval_wave_signal(src.sub, src.a, src.b, at), 0.0, 1.0);
    case DocValueCache::MacroSource::kAudio:
      return eval_audio_signal(d, src.ref, src.a, src.b, at);
    case DocValueCache::MacroSource::kMidi:
      return eval_midi_signal(d, layer, src.sub, src.ref, src.path, at);
    case DocValueCache::MacroSource::kOsc: {
      osc_ensure_started();
      const double span = src.b - src.a;
      if (std::fabs(span) < 1e-12) return 0.0;
      const double v = osc_get(src.path, src.a);
      return std::clamp((v - src.a) / span, 0.0, 1.0);
    }
    case DocValueCache::MacroSource::kLipsync:
      return eval_lipsync_signal(d, src.ref, src.sub, src.a, at);
    case DocValueCache::MacroSource::kLayer: {
      if (src.ref <= 0 || src.sub.empty()) return 0.0;
      const double span = src.b - src.a;
      if (std::fabs(span) < 1e-12) return 0.0;
      const double v = doc_number(d, src.ref, src.sub.c_str(), at, src.a);
      return std::clamp((v - src.a) / span, 0.0, 1.0);
    }
    case DocValueCache::MacroSource::kKnob:
    default: {
      static constexpr const char* kMacros[8] = {"macro_1", "macro_2",
                                                 "macro_3", "macro_4",
                                                 "macro_5", "macro_6",
                                                 "macro_7", "macro_8"};
      const char* name = kMacros[slot - 1];
      if (const auto* tr = d.held.tried_for(layer))
        if (const auto tried = tr->find(name); tried != tr->end())
          return std::clamp(tried->second, 0.0, 1.0);
      const DocKeys& k = doc_keys_of(d, layer, name);
      return std::clamp(doc_keys_at(d, k, doc_stepped(d, layer, k, at), 0.0),
                        0.0, 1.0);
    }
  }
}
// Evaluates a cached DocKeys curve with any active in-memory DocHeld time
// overlay (bar shift or live keyframe slide/stretch). Zero-overhead fast path
// when no time overlay is active.
double doc_eval_held_keys(Doc& d, int layer, const char* name, const DocKeys& k,
                          double at, double otherwise) {
  if (d.held.bar_from_start.empty() && d.held.key_moves.empty())
    return doc_keys_at(d, k, doc_stepped(d, layer, k, at), otherwise);
  // Bar time-shift: shift evaluation time for animated properties in O(1).
  if (d.held.bar_shift != 0.0 && d.held.bar_from_start.count(layer) != 0 &&
      strcmp(name, "start") && strcmp(name, "duration") &&
      strcmp(name, "order") && strcmp(name, "parent")) {
    const bool animated =
        k.at.size() > 1 || (k.at.size() == 1 && k.at[0] != 0.0);
    if (animated)
      return doc_keys_at(d, k, doc_stepped(d, layer, k, at) - d.held.bar_shift,
                         otherwise);
  }
  // Keyframe slide/stretch: remap matched keyframe times on a tiny local copy.
  if (!d.held.key_moves.empty() && !k.at.empty()) {
    if (const auto it = d.held.key_moves.find(layer);
        it != d.held.key_moves.end()) {
      const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
      const double tol = 0.49 / fps;
      bool any = false;
      for (const auto& mv : it->second) {
        if (!mv.property.empty() && mv.property != name) continue;
        for (const double t : k.at) {
          if (std::fabs(t - mv.from) <= tol) {
            any = true;
            break;
          }
        }
        if (any) break;
      }
      if (any) {
        const size_t n = k.at.size();
        std::vector<double> next_at = k.at;
        for (size_t i = 0; i < n; ++i) {
          double best_d = tol;
          const DocHeld::KeyMove* best = nullptr;
          for (const auto& mv : it->second) {
            if (!mv.property.empty() && mv.property != name) continue;
            const double dist = std::fabs(k.at[i] - mv.from);
            if (dist <= best_d) {
              best_d = dist;
              best = &mv;
            }
          }
          if (best) next_at[i] = best->to;
        }
        std::vector<size_t> idx(n);
        for (size_t i = 0; i < n; ++i) idx[i] = i;
        std::stable_sort(idx.begin(), idx.end(),
                         [&](size_t a, size_t b) { return next_at[a] < next_at[b]; });
        DocKeys shifted;
        shifted.at.reserve(n);
        shifted.value.reserve(n);
        shifted.interp.reserve(n);
        shifted.own.reserve(n);
        shifted.loop = k.loop;
        for (const size_t j : idx) {
          shifted.at.push_back(next_at[j]);
          shifted.value.push_back(k.value[j]);
          shifted.interp.push_back(k.interp[j]);
          shifted.own.push_back(k.own[j]);
        }
        return doc_keys_at(d, shifted, doc_stepped(d, layer, shifted, at),
                           otherwise);
      }
    }
  }
  return doc_keys_at(d, k, doc_stepped(d, layer, k, at), otherwise);
}

}  // namespace

double doc_number(Doc& d, int layer, const char* name, double at,
                  double otherwise) {
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](double v) {
    if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
      if (layer == d.build_track.layer)
        d.build_track.deps->nums.try_emplace(name, v);
      else
        d.build_track.deps->cross[layer].insert(name);
    }
    return v;
  };
  if (!d.held.bar_from_start.empty() && !strcmp(name, "start")) {
    if (const auto it = d.held.bar_from_start.find(layer);
        it != d.held.bar_from_start.end())
      return record(std::max(0.0, it->second + d.held.bar_shift));
  }
  if (const auto* tr = d.held.tried_for(layer))
    if (const auto tried = tr->find(name); tried != tr->end())
      return record(tried->second);
  if (const int slot = macro_slot_of(name); slot > 0) {
    if (doc_macro_source(d, layer, slot).kind !=
        DocValueCache::MacroSource::kKnob)
      return record(doc_macro_signal(d, layer, slot, at));
  }
  if (const auto* target = doc_macro_target(d, layer, name)) {
    const double m = doc_macro_signal(d, layer, target->slot, at);
    return record(target->lo + (target->hi - target->lo) * m);
  }
  const DocKeys& k = doc_keys_of(d, layer, name);
  if (!strcmp(name, "target")) {
    const double stepped = doc_stepped(d, layer, k, at);
    if (k.at.empty()) return record(otherwise);
    double held = k.value.front();
    for (size_t i = 0; i < k.at.size() && k.at[i] <= stepped + 1e-9; ++i)
      held = k.value[i];
    return record((double)std::llround(held));
  }
  return record(doc_eval_held_keys(d, layer, name, k, at, otherwise));
}

double doc_cel(Doc& d, int layer, double at) {
  const DocKeys& k = doc_keys_of(d, layer, "cel");
  double held = k.value.empty() ? 1.0 : k.value.front();
  for (size_t i = 0; i < k.at.size() && k.at[i] <= at + 1e-9; ++i)
    held = k.value[i];
  return (double)std::llround(held);
}

const DocKeys& doc_keys_of(Doc& d, int layer, const char* name) {
  static const DocKeys kEmpty{};
  doc_note_used(d.build_track, layer, name);
  if (d.solver.reading) d.solver.reading->insert(layer);
  if (!name || !*name) return kEmpty;
  doc_core_refresh_store(d);
  const auto lit = d.dag_state.store.keys.find(layer);
  if (lit == d.dag_state.store.keys.end()) return kEmpty;
  const auto kit = lit->second.find(std::string_view(name));
  return kit == lit->second.end() ? kEmpty : kit->second;
}

double doc_keys_at(Doc& d, const DocKeys& k, double at, double otherwise) {
  if (k.at.empty()) return otherwise;
  if (!std::isfinite(at) || k.at.size() == 1 || at <= k.at.front())
    return k.value.front();
  // Past the last keyframe the keys can repeat
  // "cycle", "pingpong" or "offset", applied to all keys. With "offset" each
  // repeat starts where the previous one ended.
  double on = 0.0;
  if (at > k.at.back() &&
      (k.loop == "cycle" || k.loop == "pingpong" || k.loop == "offset")) {
    const double span = k.at.back() - k.at.front();
    if (span > 1e-9) {
      const double rounds = std::floor((at - k.at.front()) / span),
                   left = at - k.at.front() - rounds * span;
      at = k.loop == "pingpong" && std::fmod(rounds, 2.0) != 0.0
               ? k.at.back() - left
               : k.at.front() + left;
      if (k.loop == "offset") on = rounds * (k.value.back() - k.value.front());
    }
  }
  if (!std::isfinite(at) || at <= k.at.front()) return k.value.front() + on;
  if (at >= k.at.back()) return k.value.back() + on;
  // The segment containing `at` begins at keyframe i.
  const auto upper = std::upper_bound(k.at.begin(), k.at.end(), at);
  if (upper == k.at.begin()) return k.value.front() + on;
  if (upper == k.at.end()) return k.value.back() + on;
  const size_t i = (size_t)(upper - k.at.begin()) - 1;
  const double span = k.at[i + 1] - k.at[i];
  const double u = span > 0.0 ? (at - k.at[i]) / span : 0.0;
  if (k.own[i].empty())
    return k.value[i] +
           (k.value[i + 1] - k.value[i]) * interp_ease(k.interp[i], u) + on;
  return doc_went_by(d, k.own[i], u, at - k.at[i], k.at[i + 1] - k.at[i],
                     k.value[i], k.value[i + 1]) +
         on;
}

const std::string& doc_word_ref(Doc& d, int layer, const char* name) {
  static const std::string kEmpty;
  static const std::string kStage = "stage";
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](const std::string& w) -> const std::string& {
    if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
      if (layer == d.build_track.layer)
        d.build_track.deps->words.try_emplace(name, w);
      else
        d.build_track.deps->cross[layer].insert(name);
    }
    return w;
  };
  if (!name || !*name) return kEmpty;
  // Layer 0 is the stage; its properties apply to the whole image.
  if (layer == 0 && !strcmp(name, "kind")) return kStage;
  if (const auto* sd = d.held.said_for(layer))
    if (const auto said = sd->find(name); said != sd->end())
      return record(said->second);
  doc_core_refresh_store(d);
  if (const auto lit = d.dag_state.store.words.find(layer);
      lit != d.dag_state.store.words.end()) {
    if (const auto wit = lit->second.find(std::string_view(name));
        wit != lit->second.end())
      return record(wit->second);
  }
  // Matches SQLite's sqlite3_column_text() fallback when a numeric keyframe
  // row is queried via doc_word (e.g. cards.cpp checking whether a property is set).
  if (const auto kit = d.dag_state.store.keys.find(layer);
      kit != d.dag_state.store.keys.end()) {
    if (const auto pit = kit->second.find(std::string_view(name));
        pit != kit->second.end() && !pit->second.value.empty()) {
      static thread_local std::string numText;
      char buf[64];
      std::snprintf(buf, sizeof(buf), "%.17g", pit->second.value.back());
      numText = buf;
      return record(numText);
    }
  }
  return record(kEmpty);
}

std::string doc_word(Doc& d, int layer, const char* name) {
  return doc_word_ref(d, layer, name);
}

bool doc_needs_match_for(Doc& d, int layer, const std::string& name) {
  if (layer <= 0) return true;
  if (d.on_stage.shown.find(layer) == d.on_stage.shown.end()) return true;
  for (const auto& [id, shown] : d.on_stage.shown) {
    if (shown.deps.touches(id, layer, name)) return true;
  }
  return false;
}

}  // namespace motolii
