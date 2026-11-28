#ifndef MOTOLII_BASE_MATH_EXPR_H_
#define MOTOLII_BASE_MATH_EXPR_H_

// Minimal recursive-descent arithmetic evaluator (`+ - * / ()`, scientific
// notation, and optional `$VAR` bindings) so callers do not spin up SQLite to
// evaluate simple expressions.

#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <string>

namespace motolii {

namespace detail {

class MathExprParser {
 public:
  MathExprParser(const char* s,
                 const std::function<bool(const std::string&, double&)>& var)
      : p_(s), var_(var) {}

  bool eval(double& out) {
    out = parse_add();
    skip_ws();
    return ok_ && *p_ == '\0' && std::isfinite(out);
  }

  bool used_var() const { return used_var_; }

 private:
  void skip_ws() {
    while (*p_ && std::isspace((unsigned char)*p_)) ++p_;
  }

  double parse_add() {
    double v = parse_mul();
    while (ok_) {
      skip_ws();
      if (*p_ == '+')
        ++p_, v += parse_mul();
      else if (*p_ == '-')
        ++p_, v -= parse_mul();
      else
        break;
    }
    return v;
  }

  double parse_mul() {
    double v = parse_unary();
    while (ok_) {
      skip_ws();
      if (*p_ == '*')
        ++p_, v *= parse_unary();
      else if (*p_ == '/') {
        ++p_;
        const double rhs = parse_unary();
        if (rhs == 0.0) {
          ok_ = false;
          return 0.0;
        }
        v /= rhs;
      } else {
        break;
      }
    }
    return v;
  }

  double parse_unary() {
    skip_ws();
    if (*p_ == '+') return ++p_, parse_unary();
    if (*p_ == '-') return ++p_, -parse_unary();
    return parse_primary();
  }

  double parse_primary() {
    skip_ws();
    if (*p_ == '(') {
      ++p_;
      const double v = parse_add();
      skip_ws();
      if (*p_ != ')') {
        ok_ = false;
        return 0.0;
      }
      ++p_;
      return v;
    }
    if (*p_ == '$' && var_) {
      const char* start = p_++;
      while (*p_ && (std::isalnum((unsigned char)*p_) || *p_ == '_')) ++p_;
      double v = 0.0;
      if (!var_(std::string(start, p_), v)) {
        ok_ = false;
        return 0.0;
      }
      used_var_ = true;
      return v;
    }
    char* end = nullptr;
    const double v = std::strtod(p_, &end);
    if (end == p_) {
      ok_ = false;
      return 0.0;
    }
    p_ = end;
    return v;
  }

  const char* p_;
  const std::function<bool(const std::string&, double&)>& var_;
  bool ok_ = true;
  bool used_var_ = false;
};

}  // namespace detail

// Evaluates a pure arithmetic expression (`+ - * / ()`, numbers, and optional
// `$NAME` variables resolved by `var`). Returns false on syntax error,
// division by zero, unknown variable, or non-finite result.
inline bool eval_math_expr(
    const char* expr, double& out,
    const std::function<bool(const std::string&, double&)>& var = nullptr,
    bool* used_var = nullptr) {
  if (!expr) return false;
  detail::MathExprParser parser(expr, var);
  const bool ok = parser.eval(out);
  if (used_var) *used_var = parser.used_var();
  return ok;
}

}  // namespace motolii

#endif  // MOTOLII_BASE_MATH_EXPR_H_
