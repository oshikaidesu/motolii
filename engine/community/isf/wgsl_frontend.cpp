// Dawn Tint AST/Sem WGSL transformations and static analysis (zero regex).
#include "community/isf/wgsl_frontend.h"
#include "community/isf/isf.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <vector>

#include "src/tint/lang/core/type/array.h"
#include "src/tint/lang/core/type/depth_texture.h"
#include "src/tint/lang/core/type/f32.h"
#include "src/tint/lang/core/type/i32.h"
#include "src/tint/lang/core/type/sampled_texture.h"
#include "src/tint/lang/core/type/sampler.h"
#include "src/tint/lang/core/type/storage_texture.h"
#include "src/tint/lang/core/type/struct.h"
#include "src/tint/lang/core/type/texture_dimension.h"
#include "src/tint/lang/core/type/u32.h"
#include "src/tint/lang/core/type/vector.h"
#include "src/tint/lang/wgsl/inspector/inspector.h"
#include "src/tint/lang/wgsl/ast/assignment_statement.h"
#include "src/tint/lang/wgsl/ast/binary_expression.h"
#include "src/tint/lang/wgsl/ast/binding_attribute.h"
#include "src/tint/lang/wgsl/ast/block_statement.h"
#include "src/tint/lang/wgsl/ast/builtin_attribute.h"
#include "src/tint/lang/wgsl/ast/call_expression.h"
#include "src/tint/lang/wgsl/ast/compound_assignment_statement.h"
#include "src/tint/lang/wgsl/ast/diagnostic_directive.h"
#include "src/tint/lang/wgsl/ast/float_literal_expression.h"
#include "src/tint/lang/wgsl/ast/for_loop_statement.h"
#include "src/tint/lang/wgsl/ast/function.h"
#include "src/tint/lang/wgsl/ast/group_attribute.h"
#include "src/tint/lang/wgsl/ast/identifier.h"
#include "src/tint/lang/wgsl/ast/identifier_expression.h"
#include "src/tint/lang/wgsl/ast/if_statement.h"
#include "src/tint/lang/wgsl/ast/int_literal_expression.h"
#include "src/tint/lang/wgsl/ast/location_attribute.h"
#include "src/tint/lang/wgsl/ast/loop_statement.h"
#include "src/tint/lang/wgsl/ast/member_accessor_expression.h"
#include "src/tint/lang/wgsl/ast/module.h"
#include "src/tint/lang/wgsl/ast/parameter.h"
#include "src/tint/lang/wgsl/ast/return_statement.h"
#include "src/tint/lang/wgsl/ast/struct.h"
#include "src/tint/lang/wgsl/ast/struct_member.h"
#include "src/tint/lang/wgsl/ast/var.h"
#include "src/tint/lang/wgsl/ast/variable_decl_statement.h"
#include "src/tint/lang/wgsl/ast/while_statement.h"
#include "src/tint/lang/wgsl/program/program.h"
#include "src/tint/lang/wgsl/reader/reader.h"
#include "src/tint/lang/wgsl/sem/builtin_fn.h"
#include "src/tint/lang/wgsl/sem/call.h"
#include "src/tint/lang/wgsl/sem/for_loop_statement.h"
#include "src/tint/lang/wgsl/sem/function.h"
#include "src/tint/lang/wgsl/sem/if_statement.h"
#include "src/tint/lang/wgsl/sem/load.h"
#include "src/tint/lang/wgsl/sem/loop_statement.h"
#include "src/tint/lang/wgsl/sem/member_accessor_expression.h"
#include "src/tint/lang/wgsl/sem/statement.h"
#include "src/tint/lang/wgsl/sem/type_expression.h"
#include "src/tint/lang/wgsl/sem/value_constructor.h"
#include "src/tint/lang/wgsl/sem/variable.h"
#include "src/tint/lang/wgsl/sem/while_statement.h"

namespace motolii {
namespace {

struct LineIndex {
  std::vector<size_t> starts;
  size_t len = 0;

  explicit LineIndex(const std::string& s) : len(s.size()) {
    starts.push_back(0);
    for (size_t i = 0; i < s.size(); ++i)
      if (s[i] == '\n') starts.push_back(i + 1);
  }

  size_t offset(const tint::Source::Location& loc) const {
    if (loc.line == 0 || loc.line > starts.size()) return len;
    const size_t base = starts[loc.line - 1];
    const size_t col = loc.column > 0 ? loc.column - 1 : 0;
    return std::min(len, base + col);
  }

  std::pair<size_t, size_t> span(const tint::Source::Range& r) const {
    return {offset(r.begin), offset(r.end)};
  }
};

struct Edit {
  size_t begin = 0;
  size_t end = 0;
  std::string text;
};

std::string apply_edits(const std::string& src, std::vector<Edit> edits) {
  std::sort(edits.begin(), edits.end(), [](const Edit& a, const Edit& b) {
    if (a.begin != b.begin) return a.begin > b.begin;
    return a.end > b.end;
  });
  std::string out = src;
  size_t lastBegin = std::string::npos;
  for (const Edit& e : edits) {
    if (e.begin > out.size() || e.end > out.size() || e.begin > e.end) continue;
    if (lastBegin != std::string::npos && e.end > lastBegin) continue;
    out.replace(e.begin, e.end - e.begin, e.text);
    lastBegin = e.begin;
  }
  return out;
}

// Expands an attribute span backwards to include its leading `@` and forwards
// past its closing `)` plus trailing horizontal whitespace.
std::pair<size_t, size_t> attr_span(const std::string& src,
                                    const LineIndex& idx,
                                    const tint::ast::Attribute* attr) {
  auto [b, e] = idx.span(attr->source.range);
  while (b > 0 && src[b] != '@') --b;
  if (e < src.size() && src[e] != ')') {
    const size_t paren = src.find('(', b);
    if (paren != std::string::npos && paren <= e + 2) {
      int d = 0;
      for (size_t i = paren; i < src.size(); ++i) {
        if (src[i] == '(') ++d;
        else if (src[i] == ')' && --d == 0) {
          e = i + 1;
          break;
        }
      }
    }
  }
  while (e < src.size() && (src[e] == ' ' || src[e] == '\t')) ++e;
  return {b, e};
}

// Computes the full source span of a top-level `var` (including leading
// `@group/@binding` attributes and trailing `;`).
std::pair<size_t, size_t> global_var_span(const std::string& src,
                                          const LineIndex& idx,
                                          const tint::ast::Variable* var) {
  auto [b, e] = idx.span(var->source.range);
  for (const auto* attr : var->attributes) {
    auto [ab, ae] = attr_span(src, idx, attr);
    b = std::min(b, ab);
    e = std::max(e, ae);
  }
  while (b > 0 && (src[b - 1] == ' ' || src[b - 1] == '\t')) --b;
  const size_t semi = src.find(';', e);
  if (semi != std::string::npos) e = semi + 1;
  return {b, e};
}

// Computes the full source span of a function declaration (including `@fragment`
// attributes through the closing `}` of its body).
std::pair<size_t, size_t> func_span(const std::string& src,
                                    const LineIndex& idx,
                                    const tint::ast::Function* fn) {
  auto [b, e] = idx.span(fn->source.range);
  for (const auto* attr : fn->attributes) {
    auto [ab, ae] = attr_span(src, idx, attr);
    b = std::min(b, ab);
    e = std::max(e, ae);
  }
  if (fn->body) {
    auto [bb, be] = idx.span(fn->body->source.range);
    e = std::max(e, be);
    if (e < src.size() && src[e - 1] != '}') {
      const size_t close = src.find('}', e > 0 ? e - 1 : 0);
      if (close != std::string::npos) e = close + 1;
    }
  }
  return {b, e};
}

bool is_location_zero(const tint::ast::Attribute* attr) {
  const auto* loc = attr->As<tint::ast::LocationAttribute>();
  if (!loc || !loc->expr) return false;
  if (const auto* il = loc->expr->As<tint::ast::IntLiteralExpression>())
    return il->value == 0;
  return false;
}

bool is_builtin_position(const tint::ast::Attribute* attr) {
  const auto* b = attr->As<tint::ast::BuiltinAttribute>();
  return b && b->builtin == tint::core::BuiltinValue::kPosition;
}

bool is_const_literal_value(const tint::ast::Expression* expr, double& out) {
  if (!expr) return false;
  if (const auto* fl = expr->As<tint::ast::FloatLiteralExpression>()) {
    out = fl->value;
    return true;
  }
  if (const auto* il = expr->As<tint::ast::IntLiteralExpression>()) {
    out = (double)il->value;
    return true;
  }
  return false;
}

bool is_vec4_ctor(const tint::Program& prog, const tint::ast::CallExpression* c) {
  const auto* semCall = prog.Sem().Get<tint::sem::Call>(c);
  if (!semCall) return false;
  const auto* ctor = semCall->Target()->As<tint::sem::ValueConstructor>();
  if (!ctor) return false;
  const auto* vec = ctor->ReturnType()->As<tint::core::type::Vector>();
  return vec && vec->Width() == 4;
}

bool is_vec4_zero_ctor(const tint::Program& prog,
                       const tint::ast::Expression* expr) {
  const auto* c = expr ? expr->As<tint::ast::CallExpression>() : nullptr;
  if (!c || !is_vec4_ctor(prog, c)) return false;
  if (c->args.IsEmpty()) return true;
  for (const auto* arg : c->args) {
    double v = 1.0;
    if (!is_const_literal_value(arg, v) || v != 0.0) return false;
  }
  return true;
}

// Checks whether `expr` is `vec4(..., 1.0)` (4th component is literal 1.0).
bool is_vec4_alpha_one(const tint::Program& prog,
                       const tint::ast::Expression* expr) {
  const auto* c = expr ? expr->As<tint::ast::CallExpression>() : nullptr;
  if (!c || !is_vec4_ctor(prog, c) || c->args.Length() < 2) return false;
  double v = 0.0;
  return is_const_literal_value(c->args.Back(), v) && std::abs(v - 1.0) < 1e-6;
}

// Checks whether `expr` is `<ident>.w` or `<ident>.a` and returns `<ident>`.
bool match_alpha_member(const tint::ast::Expression* expr,
                        std::string& objName) {
  const auto* ma =
      expr ? expr->As<tint::ast::MemberAccessorExpression>() : nullptr;
  if (!ma) return false;
  const std::string mem = ma->member->symbol.Name();
  if (mem != "w" && mem != "a") return false;
  if (const auto* id = ma->object->As<tint::ast::IdentifierExpression>()) {
    objName = id->identifier->symbol.Name();
    return true;
  }
  return false;
}

// Checks whether an expression subtree multiplies by `<objName>.w` or `.a`.
bool expr_multiplies_by_alpha(const tint::ast::Expression* expr,
                              const std::string& objName) {
  if (!expr) return false;
  if (const auto* bin = expr->As<tint::ast::BinaryExpression>()) {
    if (bin->IsMultiply()) {
      std::string o;
      if ((match_alpha_member(bin->lhs, o) && o == objName) ||
          (match_alpha_member(bin->rhs, o) && o == objName))
        return true;
    }
    return expr_multiplies_by_alpha(bin->lhs, objName) ||
           expr_multiplies_by_alpha(bin->rhs, objName);
  }
  if (const auto* call = expr->As<tint::ast::CallExpression>()) {
    for (const auto* a : call->args)
      if (expr_multiplies_by_alpha(a, objName)) return true;
  }
  return false;
}

// Checks whether `expr` is `vec4(<... * x.a>, x.a)` (premultiplied return).
bool is_premul_vec4_expr(const tint::Program& prog,
                         const tint::ast::Expression* expr) {
  const auto* c = expr ? expr->As<tint::ast::CallExpression>() : nullptr;
  if (!c || !is_vec4_ctor(prog, c) || c->args.Length() < 2) return false;
  std::string objName;
  if (!match_alpha_member(c->args.Back(), objName)) return false;
  for (size_t i = 0; i + 1 < c->args.Length(); ++i)
    if (expr_multiplies_by_alpha(c->args[i], objName)) return true;
  return false;
}

// Checks whether `expr` reads an alpha channel (`.a`/`.w`) or an alpha-named variable.
bool is_alpha_expr(const tint::ast::Expression* expr) {
  if (!expr) return false;
  std::string obj;
  if (match_alpha_member(expr, obj)) return true;
  if (const auto* id = expr->As<tint::ast::IdentifierExpression>()) {
    const std::string n = id->identifier->symbol.Name();
    return n == "a" || n == "alpha" || n == "srcAlpha" || n == "inAlpha" ||
           n.ends_with("_a") || n.ends_with("_alpha") || n.ends_with("Alpha");
  }
  return false;
}

// Checks whether `cond` compares an alpha expression `<=` or `<` a small zero
// threshold (e.g. `c.a <= 0.0`, `a <= 0.001`), allowing `||` clauses.
bool is_zero_threshold_cond(const tint::ast::Expression* cond) {
  if (!cond) return false;
  const auto* bin = cond->As<tint::ast::BinaryExpression>();
  if (!bin) return false;
  if (bin->IsLogicalOr())
    return is_zero_threshold_cond(bin->lhs) || is_zero_threshold_cond(bin->rhs);
  if (bin->IsLessThanEqual() || bin->IsLessThan()) {
    double v = 1.0;
    if (is_alpha_expr(bin->lhs) && is_const_literal_value(bin->rhs, v) &&
        v >= 0.0 && v <= 0.0011)
      return true;
  }
  return false;
}

// Unwraps single-statement nested block `{ { stmt } }` to inspect first stmt.
const tint::ast::Statement* first_inner_stmt(const tint::ast::BlockStatement* b) {
  while (b && !b->statements.IsEmpty()) {
    const auto* s = b->statements[0];
    if (const auto* inner = s->As<tint::ast::BlockStatement>()) {
      b = inner;
      continue;
    }
    return s;
  }
  return nullptr;
}

// Checks whether `stmt` is inside any loop in Tint's semantic tree.
bool stmt_in_loop(const tint::sem::Statement* semStmt) {
  if (!semStmt) return false;
  return semStmt->FindFirstParent<tint::sem::ForLoopStatement,
                                  tint::sem::WhileStatement,
                                  tint::sem::LoopStatement>() != nullptr;
}

// Checks whether an expression refers to `<ident>` (or `<ident>.rgb`/`.xyz`).
bool expr_uses_ident(const tint::ast::Expression* expr,
                     const std::set<std::string>& names) {
  if (!expr) return false;
  if (const auto* id = expr->As<tint::ast::IdentifierExpression>())
    return names.count(id->identifier->symbol.Name()) > 0;
  if (const auto* ma = expr->As<tint::ast::MemberAccessorExpression>()) {
    const std::string m = ma->member->symbol.Name();
    if (m == "rgb" || m == "xyz")
      if (const auto* id = ma->object->As<tint::ast::IdentifierExpression>())
        return names.count(id->identifier->symbol.Name()) > 0;
  }
  return false;
}

}  // namespace

void wgsl_frame_wrap(std::string& code) {
  if (code.find("texture_2d_array") != std::string::npos) return;
  tint::Source::File file("shader.wgsl", code);
  tint::Program prog = tint::wgsl::reader::Parse(&file);
  if (!prog.IsValid()) return;

  const LineIndex idx(code);
  const tint::ast::Variable* uniformVarNode = nullptr;
  std::string uniformVarName, uniformStructName, primaryTexName;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (!gv) continue;
    const auto* ty = gv->Type()->UnwrapRef();
    if (const auto* st = ty->As<tint::core::type::SampledTexture>()) {
      if (st->Dim() == tint::core::type::TextureDimension::k2dArray) return;
      const auto bp = gv->Attributes().binding_point;
      if (bp.has_value() && bp->binding == 0 && primaryTexName.empty())
        primaryTexName = var->name->symbol.Name();
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform &&
               !uniformVarNode) {
      if (const auto* s = ty->As<tint::core::type::Struct>()) {
        uniformVarNode = var;
        uniformVarName = var->name->symbol.Name();
        uniformStructName = s->Name().Name();
      }
    }
  }
  if (!uniformVarNode || uniformStructName.empty()) return;

  // Locate `@fragment` entry point with `@location(0) <uv>: vec2<f32>`.
  const tint::ast::Function* fragFn = nullptr;
  const tint::ast::Parameter* uvParam = nullptr;
  const tint::ast::Parameter* posParam = nullptr;
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() != tint::ast::PipelineStage::kFragment) continue;
    for (const auto* p : fn->params) {
      for (const auto* a : p->attributes) {
        if (is_location_zero(a)) {
          if (const auto* sv = prog.Sem().Get(p)) {
            if (const auto* vec = sv->Type()->As<tint::core::type::Vector>())
              if (vec->Width() == 2) uvParam = p;
          }
        } else if (is_builtin_position(a) &&
                   p->name->symbol.Name() == "frag") {
          posParam = p;
        }
      }
    }
    if (uvParam) {
      fragFn = fn;
      break;
    }
  }
  if (!fragFn || !uvParam || !fragFn->body) return;

  // Locate `struct <uniformStructName> {` and check whether it declares `resolution`.
  const tint::ast::Struct* uniformStructDecl = nullptr;
  bool hasResolutionField = false;
  for (const auto* td : prog.AST().TypeDecls()) {
    if (const auto* st = td->As<tint::ast::Struct>()) {
      if (st->name->symbol.Name() == uniformStructName) {
        uniformStructDecl = st;
        for (const auto* m : st->members)
          if (m->name->symbol.Name() == "resolution") hasResolutionField = true;
        break;
      }
    }
  }
  if (!uniformStructDecl) return;
  if (!hasResolutionField) posParam = nullptr;

  std::vector<Edit> edits;
  const std::string uvName = uvParam->name->symbol.Name();
  {
    auto [b, e] = idx.span(uvParam->name->source.range);
    edits.push_back({b, e, uvName + "_on"});
  }
  if (posParam) {
    auto [b, e] = idx.span(posParam->name->source.range);
    edits.push_back({b, e, "frag_on"});
  }
  // Insert UV and optional `frag` reconstruction immediately after `{` of entry.
  {
    auto [bb, _] = idx.span(fragFn->body->source.range);
    const size_t open = code.find('{', bb);
    if (open != std::string::npos) {
      std::string inject = "\n    let " + uvName + " = (" + uvName + "_on - " +
                           uniformVarName + ".frameRect.xy) / " +
                           uniformVarName + ".frameRect.zw;\n";
      if (posParam) {
        inject += "    let frag = vec4f(" + uvName + " * " + uniformVarName +
                  ".resolution, frag_on.zw);\n";
      }
      edits.push_back({open + 1, open + 1, inject});
    }
  }
  // Inject `frameRect: vec4f,` at start of uniform struct.
  {
    auto [sb, _] = idx.span(uniformStructDecl->source.range);
    const size_t open = code.find('{', sb);
    if (open != std::string::npos)
      edits.push_back({open + 1, open + 1, "\n    frameRect: vec4f,"});
  }
  // Append `frame_level` and `frame_sample` helpers after `var<uniform> ...;`.
  {
    auto [_, ve] = global_var_span(code, idx, uniformVarNode);
    const std::string reads =
        "\nfn frame_level(t: texture_2d<f32>, s: sampler, c: vec2f, l: f32) -> "
        "vec4f { return textureSampleLevel(t, s, c * " +
        uniformVarName + ".frameRect.zw + " + uniformVarName +
        ".frameRect.xy, l); }\nfn frame_sample(t: texture_2d<f32>, s: sampler, "
        "c: vec2f) -> vec4f { return textureSample(t, s, c * " +
        uniformVarName + ".frameRect.zw + " + uniformVarName +
        ".frameRect.xy); }\n";
    edits.push_back({ve, ve, reads});
  }
  // Rewrite `textureSample` / `textureSampleLevel` calls on primary texture.
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* call = node->As<tint::ast::CallExpression>();
    if (!call || !call->target) continue;
    const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
    if (!semCall) continue;
    const auto* bi = semCall->Target()->As<tint::sem::BuiltinFn>();
    if (!bi) continue;
    const bool isSample = bi->Fn() == tint::wgsl::BuiltinFn::kTextureSample;
    const bool isLevel = bi->Fn() == tint::wgsl::BuiltinFn::kTextureSampleLevel;
    if (!isSample && !isLevel) continue;
    // Skip calls with optional `offset` argument (`frame_sample`/`frame_level` take 3/4 args).
    if (isSample && call->args.Length() != 3) continue;
    if (isLevel && call->args.Length() != 4) continue;
    if (!primaryTexName.empty()) {
      if (call->args.IsEmpty()) continue;
      const auto* id = call->args[0]->As<tint::ast::IdentifierExpression>();
      if (!id || id->identifier->symbol.Name() != primaryTexName) continue;
    }
    auto [tb, te] = idx.span(call->target->source.range);
    edits.push_back({tb, te, isLevel ? "frame_level" : "frame_sample"});
  }
  code = apply_edits(code, std::move(edits));
}

bool wgsl_rebind_and_normalize(const std::string& code, WgslBindingLayout& out,
                               std::string& outCode, std::string& why) {
  out = WgslBindingLayout{};
  tint::Source::File file("shader.wgsl", code);
  tint::Program prog = tint::wgsl::reader::Parse(&file);
  if (!prog.IsValid()) {
    why = prog.Diagnostics().Str();
    return false;
  }
  const LineIndex idx(code);

  struct BoundVar {
    const tint::ast::Variable* var = nullptr;
    const tint::sem::GlobalVariable* gv = nullptr;
    int origBinding = 0;
    size_t srcIndex = 0;
    bool isTexArray = false;
    bool isDepth = false;
    bool isTex2d = false;
    bool isSampler = false;
    bool isUniform = false;
    std::string typeName;
  };
  std::vector<BoundVar> vars;
  int reads = 0;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (!gv) continue;
    const auto bp = gv->Attributes().binding_point;
    if (!bp.has_value()) continue;
    BoundVar bv;
    bv.var = var;
    bv.gv = gv;
    bv.origBinding = (int)bp->binding;
    bv.srcIndex = vars.size();
    const auto* ty = gv->Type()->UnwrapRef();
    if (const auto* st = ty->As<tint::core::type::SampledTexture>()) {
      if (st->Dim() == tint::core::type::TextureDimension::k2dArray)
        bv.isTexArray = true;
      else if (st->Dim() == tint::core::type::TextureDimension::k2d)
        bv.isTex2d = true;
    } else if (const auto* dt = ty->As<tint::core::type::DepthTexture>()) {
      if (dt->Dim() == tint::core::type::TextureDimension::k2d)
        bv.isDepth = true;
    } else if (ty->Is<tint::core::type::Sampler>()) {
      bv.isSampler = true;
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform) {
      bv.isUniform = true;
      if (const auto* s = ty->As<tint::core::type::Struct>())
        bv.typeName = s->Name().Name();
      else
        bv.typeName = ty->FriendlyName();
    } else {
      bv.typeName = ty->FriendlyName();
    }
    if (bv.isTexArray || bv.isDepth || bv.isTex2d) ++reads;
    vars.push_back(bv);
  }

  std::vector<size_t> order(vars.size());
  for (size_t i = 0; i < order.size(); ++i) order[i] = i;
  std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
    return vars[a].origBinding < vars[b].origBinding;
  });

  std::vector<int> given(vars.size(), -1);
  for (size_t i : order) {
    const BoundVar& bv = vars[i];
    int& binding = given[i];
    if (bv.isTexArray) {
      out.layeredMask |= 1u << out.textureCount;
      binding = 2 * out.textureCount++;
    } else if (bv.isDepth) {
      out.depthMask |= 1u << out.textureCount;
      binding = 2 * out.textureCount++;
    } else if (bv.isTex2d) {
      binding = 2 * out.textureCount++;
    } else if (bv.isSampler) {
      binding = 2 * out.samplerCount++ + 1;
    } else if (bv.isUniform) {
      binding = 2 * reads;
      ++out.uniformCount;
      out.parametersType = bv.typeName;
    }
    if (binding < 0) {
      why = "the effect has a binding of a kind it cannot be given: " +
            bv.typeName;
      return false;
    }
  }

  std::vector<Edit> edits;
  for (size_t i = 0; i < vars.size(); ++i) {
    const auto* var = vars[i].var;
    for (const auto* attr : var->attributes) {
      if (attr->Is<tint::ast::GroupAttribute>()) {
        auto [b, e] = attr_span(code, idx, attr);
        edits.push_back({b, e, "@group(0) "});
      } else if (attr->Is<tint::ast::BindingAttribute>()) {
        auto [b, e] = attr_span(code, idx, attr);
        edits.push_back(
            {b, e, "@binding(" + std::to_string(given[i]) + ") "});
      }
    }
  }
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->name->symbol.Name() == "fs_main") {
      auto [b, e] = idx.span(fn->name->source.range);
      edits.push_back({b, e, "main"});
    }
  }
  outCode = apply_edits(code, std::move(edits));
  return true;
}

bool wgsl_emit_fused_node(const std::string& wgsl, size_t k, bool pointwiseSksl,
                          const std::string& sampleExpr,
                          const std::string& uniformVar,
                          const std::string& uniformStruct,
                          uint32_t uniformBytes, std::string& outBody,
                          std::string& outStructType) {
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program prog = tint::wgsl::reader::Parse(&file);
  if (!prog.IsValid()) return false;
  const LineIndex idx(wgsl);

  const tint::ast::Function* mainFn = nullptr;
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() == tint::ast::PipelineStage::kFragment &&
        fn->name->symbol.Name() == "main") {
      mainFn = fn;
      break;
    }
  }
  if (!mainFn || !mainFn->body) return false;

  std::vector<Edit> edits;
  std::vector<std::pair<size_t, size_t>> erasedSpans;
  auto addErase = [&](size_t b, size_t e) {
    edits.push_back({b, e, ""});
    erasedSpans.push_back({b, e});
  };
  auto isErased = [&](size_t b, size_t e) {
    for (const auto& [eb, ee] : erasedSpans)
      if (b >= eb && e <= ee) return true;
    return false;
  };

  for (const auto* d : prog.AST().DiagnosticDirectives()) {
    auto [b, e] = idx.span(d->source.range);
    const size_t semi = wgsl.find(';', e);
    if (semi != std::string::npos) e = semi + 1;
    addErase(b, e);
  }
  const tint::sem::GlobalVariable* uniformGlobal = nullptr;
  std::set<const tint::sem::GlobalVariable*> renameGlobals;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (gv && gv->Attributes().binding_point.has_value()) {
      if (!uniformVar.empty() && uniformBytes > 0 &&
          var->name->symbol.Name() == uniformVar) {
        uniformGlobal = gv;
      }
      auto [b, e] = global_var_span(wgsl, idx, var);
      addErase(b, e);
    } else if (gv) {
      renameGlobals.insert(gv);
    }
  }
  std::set<const tint::sem::Function*> renameFuncs;
  for (const auto* fn : prog.AST().Functions()) {
    const std::string name = fn->name->symbol.Name();
    if (name == "frame_level" || name == "frame_sample" ||
        (pointwiseSksl && fn == mainFn)) {
      auto [b, e] = func_span(wgsl, idx, fn);
      addErase(b, e);
    } else if (fn != mainFn) {
      if (const auto* sf = prog.Sem().Get(fn)) renameFuncs.insert(sf);
    }
  }
  std::set<std::string> renameTypes;
  for (const auto* td : prog.AST().TypeDecls()) {
    const std::string name = td->name->symbol.Name();
    if (!name.empty()) renameTypes.insert(name);
  }
  if (pointwiseSksl) {
    for (const auto* td : prog.AST().TypeDecls()) {
      const auto* st = td->As<tint::ast::Struct>();
      if (!st) continue;
      for (const auto* m : st->members) {
        for (const auto* a : m->attributes) {
          if (a->Is<tint::ast::BuiltinAttribute>() ||
              a->Is<tint::ast::LocationAttribute>()) {
            auto [b, e] = attr_span(wgsl, idx, a);
            addErase(b, e);
          }
        }
      }
    }
  }

  const std::string pfx = "_n" + std::to_string(k) + "_";
  std::string mainWrapper;
  if (pointwiseSksl) {
    mainWrapper = "fn " + pfx +
                  "run(_frag: vec4<f32>, _uv: vec2<f32>) -> vec4<f32> {\n"
                  "  var _in: " +
                  pfx +
                  "FSIn;\n  _in.sk_FragCoord = _frag;\n  var _out: " + pfx +
                  "FSOut;\n  " + pfx +
                  "_skslMain(_in, &_out);\n  return _out.sk_FragColor;\n}\n";
  } else {
    // Rewrite only `mainFn`'s header into `fn _n{k}_run(...) -> vec4<f32> ` so
    // the function body stays in original source coordinates for Tint Sem edits.
    std::string fragName = "_unused_frag", uvName = "_unused_uv";
    for (const auto* p : mainFn->params) {
      for (const auto* a : p->attributes) {
        if (is_builtin_position(a)) fragName = p->name->symbol.Name();
        if (is_location_zero(a)) uvName = p->name->symbol.Name();
      }
    }
    auto [fb, _] = func_span(wgsl, idx, mainFn);
    auto [bb, __] = idx.span(mainFn->body->source.range);
    const size_t open = wgsl.find('{', bb);
    if (open == std::string::npos || open <= fb) return false;
    edits.push_back({fb, open,
                     "fn " + pfx + "run(" + fragName + ": vec4<f32>, " +
                         uvName + ": vec2<f32>) -> vec4<f32> "});
    erasedSpans.push_back({fb, open});
  }

  // Locate the single pointwise sample call directly via Tint AST/Sem.
  bool replacedSample = false;
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* call = node->As<tint::ast::CallExpression>();
    if (!call) continue;
    const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
    if (!semCall) continue;
    bool isSampleCall = false;
    if (const auto* bi = semCall->Target()->As<tint::sem::BuiltinFn>()) {
      if (bi->Fn() == tint::wgsl::BuiltinFn::kTextureSample ||
          bi->Fn() == tint::wgsl::BuiltinFn::kTextureSampleLevel)
        isSampleCall = true;
    } else if (const auto* uf = semCall->Target()->As<tint::sem::Function>()) {
      const std::string uname = uf->Declaration()->name->symbol.Name();
      if (uname == "frame_sample" || uname == "frame_level")
        isSampleCall = true;
    }
    if (!isSampleCall) continue;
    auto [cb, ce] = idx.span(call->source.range);
    if (ce < wgsl.size() && wgsl[ce - 1] != ')') {
      int d = 0;
      for (size_t i = cb; i < wgsl.size(); ++i) {
        if (wgsl[i] == '(') ++d;
        else if (wgsl[i] == ')' && --d == 0) {
          ce = i + 1;
          break;
        }
      }
    }
    if (isErased(cb, ce)) continue;
    if (!sampleExpr.empty() && wgsl.substr(cb, ce - cb) != sampleExpr) continue;
    edits.push_back({cb, ce, "_m_in"});
    erasedSpans.push_back({cb, ce});
    replacedSample = true;
    break;
  }
  if (!replacedSample) return false;

  // Scope-aware Tint Sem renaming: only declaration identifiers and semantically
  // bound references are renamed, never struct fields, shadowed locals, or comments.
  const std::string fieldRef = "_m_u._n" + std::to_string(k);
  for (const auto* td : prog.AST().TypeDecls()) {
    auto [b, e] = idx.span(td->name->source.range);
    if (!isErased(b, e)) edits.push_back({b, e, pfx + td->name->symbol.Name()});
  }
  for (const auto* fn : prog.AST().Functions()) {
    const auto* sf = prog.Sem().Get(fn);
    if (!sf || renameFuncs.count(sf) == 0) continue;
    auto [b, e] = idx.span(fn->name->source.range);
    if (!isErased(b, e)) edits.push_back({b, e, pfx + fn->name->symbol.Name()});
  }
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (!gv || renameGlobals.count(gv) == 0) continue;
    auto [b, e] = idx.span(var->name->source.range);
    if (!isErased(b, e)) edits.push_back({b, e, pfx + var->name->symbol.Name()});
  }
  for (const auto* node : prog.ASTNodes().Objects()) {
    if (const auto* id = node->As<tint::ast::IdentifierExpression>()) {
      auto [b, e] = idx.span(id->identifier->source.range);
      if (isErased(b, e)) continue;
      if (const auto* val = prog.Sem().GetVal(id)) {
        if (const auto* vu = val->UnwrapLoad()->As<tint::sem::VariableUser>()) {
          const auto* gv = vu->Variable()->As<tint::sem::GlobalVariable>();
          if (gv && gv == uniformGlobal) {
            edits.push_back({b, e, fieldRef});
          } else if (gv && renameGlobals.count(gv) > 0) {
            edits.push_back({b, e, pfx + id->identifier->symbol.Name()});
          }
        }
      } else if (prog.Sem().Get<tint::sem::TypeExpression>(id)) {
        const std::string n = id->identifier->symbol.Name();
        if (renameTypes.count(n) > 0) edits.push_back({b, e, pfx + n});
      }
    } else if (const auto* call = node->As<tint::ast::CallExpression>()) {
      if (!call->target) continue;
      auto [b, e] = idx.span(call->target->identifier->source.range);
      if (isErased(b, e)) continue;
      const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
      if (!semCall) continue;
      if (const auto* uf = semCall->Target()->As<tint::sem::Function>()) {
        if (renameFuncs.count(uf) > 0)
          edits.push_back({b, e, pfx + call->target->identifier->symbol.Name()});
      } else if (semCall->Target()->Is<tint::sem::ValueConstructor>()) {
        const std::string n = call->target->identifier->symbol.Name();
        if (renameTypes.count(n) > 0) edits.push_back({b, e, pfx + n});
      }
    }
  }

  if (!uniformVar.empty() && uniformBytes > 0) {
    outStructType = pfx + uniformStruct;
  } else {
    outStructType.clear();
  }
  outBody = apply_edits(wgsl, std::move(edits));
  if (!mainWrapper.empty()) outBody += "\n" + mainWrapper;
  return true;
}

namespace {

void analyze_program(const tint::Program& prog, const std::string& wgsl,
                     bool isSource, bool hasSpill, bool hasAlpha,
                     int passesCount, const std::vector<std::string>& others,
                     WgslAnalysis& out) {
  out = WgslAnalysis{};
  const LineIndex idx(wgsl);

  // Locate fragment entry point and its `@location(0)` UV semantic variable(s).
  const tint::ast::Function* fragFn = nullptr;
  std::string uvName = "uv";
  std::set<const tint::sem::Variable*> uvVars;
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() != tint::ast::PipelineStage::kFragment) continue;
    fragFn = fn;
    for (const auto* p : fn->params) {
      for (const auto* a : p->attributes) {
        if (is_location_zero(a)) {
          const std::string rawUv = p->name->symbol.Name();
          uvName = rawUv;
          if (const auto* sv = prog.Sem().Get(p)) uvVars.insert(sv);
          if (uvName.size() > 3 && uvName.ends_with("_on")) {
            uvName.resize(uvName.size() - 3);
            // Allow the synthetic `let <uvName> = (<uvName>_on - frameRect.xy) / frameRect.zw`
            // emitted at the top of `fragFn` by wgsl_frame_wrap().
            if (fn->body && !fn->body->statements.IsEmpty()) {
              if (const auto* vd = fn->body->statements[0]
                                       ->As<tint::ast::VariableDeclStatement>()) {
                if (vd->variable->name->symbol.Name() == uvName) {
                  if (const auto* sv = prog.Sem().Get(vd->variable))
                    uvVars.insert(sv);
                }
              }
            }
          }
        }
      }
    }
    break;
  }

  // Helper functions `frame_level` / `frame_sample` generated by wgsl_frame_wrap
  // are skipped when counting user sample calls.
  std::set<const tint::ast::Function*> syntheticHelpers;
  for (const auto* fn : prog.AST().Functions()) {
    const std::string n = fn->name->symbol.Name();
    if (n == "frame_level" || n == "frame_sample") syntheticHelpers.insert(fn);
  }

  auto enclosing_fn = [&](const tint::sem::Statement* st)
      -> const tint::ast::Function* {
    if (!st || !st->Function()) return nullptr;
    return st->Function()->Declaration();
  };

  // Track functions invoked directly (non-loop, single call site) from `fragFn`
  // with `fragFn`'s `@location(0)` UV passed verbatim (e.g. Tint's `main_inner`).
  std::set<const tint::ast::Function*> directEntryHelpers;
  if (fragFn) {
    std::map<const tint::ast::Function*, int> callCounts;
    for (const auto* node : prog.ASTNodes().Objects()) {
      const auto* call = node->As<tint::ast::CallExpression>();
      if (!call) continue;
      const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
      if (!semCall) continue;
      if (const auto* uf = semCall->Target()->As<tint::sem::Function>())
        ++callCounts[uf->Declaration()];
    }
    for (const auto* node : prog.ASTNodes().Objects()) {
      const auto* call = node->As<tint::ast::CallExpression>();
      if (!call) continue;
      const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
      if (!semCall || !semCall->Stmt()) continue;
      const auto* uf = semCall->Target()->As<tint::sem::Function>();
      if (!uf) continue;
      const auto* callee = uf->Declaration();
      if (callee == fragFn || callCounts[callee] != 1) continue;
      if (enclosing_fn(semCall->Stmt()) != fragFn ||
          stmt_in_loop(semCall->Stmt()))
        continue;
      // Record any parameter of `callee` that receives an unmodified `uvVars` argument.
      for (size_t ai = 0;
           ai < call->args.Length() && ai < callee->params.Length(); ++ai) {
        const auto* argId =
            call->args[ai]->As<tint::ast::IdentifierExpression>();
        if (!argId) continue;
        const auto* val = prog.Sem().GetVal(argId);
        const auto* vu =
            val ? val->UnwrapLoad()->As<tint::sem::VariableUser>() : nullptr;
        if (vu && uvVars.count(vu->Variable()) > 0) {
          directEntryHelpers.insert(callee);
          if (const auto* psv = prog.Sem().Get(callee->params[ai]))
            uvVars.insert(psv);
        }
      }
    }
  }
  auto is_entry_scope = [&](const tint::ast::Function* f) {
    return f == fragFn || directEntryHelpers.count(f) > 0;
  };

  // Single pass over Tint's semantic AST for member reads, texture calls, and
  // alpha/return patterns.
  const tint::ast::CallExpression* singleSampleCall = nullptr;
  const tint::sem::Statement* singleSampleStmt = nullptr;
  bool isfAlphaOne = false;
  bool isfVecOne = false;
  bool isfAlphaWrite = false;
  bool fragMainRetOne = false;
  bool hasMixCall = false;
  bool hasAnyVecOne = false;
  bool hasIsfFragColor = false;
  bool earlyZeroGeneral = false;
  bool earlyZeroFilter = false;
  bool premulReturn = false;
  bool premulOut = false;

  for (const auto* node : prog.ASTNodes().Objects()) {
    // 1. Struct member reads (`time`, `clip_time`, `frame`, `frameRect`, `passRect`).
    if (const auto* ma = node->As<tint::ast::MemberAccessorExpression>()) {
      if (const auto* val = prog.Sem().Get(ma)) {
        if (const auto* sma =
                val->UnwrapLoad()->As<tint::sem::StructMemberAccess>()) {
          const std::string m = sma->Member()->Name().Name();
          if (m == "time" || m == "clip_time" || m == "frame")
            out.usesTime = true;
          if (m == "frameRect" || m == "passRect") out.usesFrameRect = true;
        }
      }
    }

    // 2. Identifiers (`isf_FragColor` presence).
    if (const auto* id = node->As<tint::ast::IdentifierExpression>()) {
      if (id->identifier->symbol.Name() == "isf_FragColor")
        hasIsfFragColor = true;
    }

    // 3. Call expressions (texture ops, `mix`, `vec4(..., 1.0)`).
    if (const auto* call = node->As<tint::ast::CallExpression>()) {
      const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
      if (semCall) {
        const auto* st = semCall->Stmt();
        const auto* fn = enclosing_fn(st);
        const bool inHelper = fn && syntheticHelpers.count(fn) > 0;
        if (const auto* bi = semCall->Target()->As<tint::sem::BuiltinFn>()) {
          const auto bfn = bi->Fn();
          if (bfn == tint::wgsl::BuiltinFn::kTextureLoad ||
              bfn == tint::wgsl::BuiltinFn::kTextureGather ||
              bfn == tint::wgsl::BuiltinFn::kTextureDimensions) {
            out.hasForbiddenTextureOp = true;
          } else if (!inHelper &&
                     (bfn == tint::wgsl::BuiltinFn::kTextureSample ||
                      bfn == tint::wgsl::BuiltinFn::kTextureSampleLevel)) {
            ++out.sampleCalls;
            singleSampleCall = call;
            singleSampleStmt = st;
          } else if (bfn == tint::wgsl::BuiltinFn::kMix) {
            hasMixCall = true;
          }
        } else if (!inHelper) {
          if (const auto* uf = semCall->Target()->As<tint::sem::Function>()) {
            const std::string uname = uf->Declaration()->name->symbol.Name();
            if (uname == "frame_sample" || uname == "frame_level") {
              ++out.sampleCalls;
              singleSampleCall = call;
              singleSampleStmt = st;
            }
          }
        }
        if (is_vec4_alpha_one(prog, call)) hasAnyVecOne = true;
      }
    }

    // 4. Assignments (`isf_FragColor = ...`, `isf_FragColor.w = ...`,
    //    `sk_FragColor = ...`).
    if (const auto* asgn = node->As<tint::ast::AssignmentStatement>()) {
      if (const auto* lhsId =
              asgn->lhs->As<tint::ast::IdentifierExpression>()) {
        const std::string name = lhsId->identifier->symbol.Name();
        if (name == "isf_FragColor") {
          hasIsfFragColor = true;
          if (is_vec4_alpha_one(prog, asgn->rhs)) isfVecOne = true;
          if (is_premul_vec4_expr(prog, asgn->rhs)) premulOut = true;
        }
      } else if (const auto* lhsMa =
                     asgn->lhs->As<tint::ast::MemberAccessorExpression>()) {
        const std::string mem = lhsMa->member->symbol.Name();
        if (const auto* objId =
                lhsMa->object->As<tint::ast::IdentifierExpression>()) {
          if (objId->identifier->symbol.Name() == "isf_FragColor" &&
              (mem == "w" || mem == "a")) {
            isfAlphaWrite = true;
            double v = 0.0;
            if (is_const_literal_value(asgn->rhs, v) &&
                std::abs(v - 1.0) < 1e-6)
              isfAlphaOne = true;
          }
        }
        if (mem == "sk_FragColor" && is_premul_vec4_expr(prog, asgn->rhs))
          premulOut = true;
      }
    }

    // 5. Return statements (opaque return, premul return).
    if (const auto* ret = node->As<tint::ast::ReturnStatement>()) {
      if (ret->value) {
        const auto* semRet = prog.Sem().Get(ret);
        if (enclosing_fn(semRet) == fragFn && is_vec4_alpha_one(prog, ret->value))
          fragMainRetOne = true;
        if (is_premul_vec4_expr(prog, ret->value)) {
          premulReturn = true;
          premulOut = true;
        }
      }
    }

    // 6. Early zero-alpha guard (`if (c.a <= 0.0) { return vec4(0.0); }` etc.).
    if (const auto* ifs = node->As<tint::ast::IfStatement>()) {
      const auto* enc = enclosing_fn(prog.Sem().Get(ifs));
      const bool inSkslEffect =
          enc && (enc->name->symbol.Name() == "_skslMain" ||
                  enc->name->symbol.Name().rfind("effect_", 0) == 0);
      if ((is_entry_scope(enc) || inSkslEffect) &&
          is_zero_threshold_cond(ifs->condition)) {
        const auto* s0 = first_inner_stmt(ifs->body);
        if (const auto* r = s0 ? s0->As<tint::ast::ReturnStatement>() : nullptr) {
          if (is_vec4_zero_ctor(prog, r->value)) {
            earlyZeroFilter = true;
            earlyZeroGeneral = true;
          } else if (r->value &&
                     r->value->Is<tint::ast::IdentifierExpression>()) {
            earlyZeroGeneral = true;
          }
        } else if (const auto* a =
                       s0 ? s0->As<tint::ast::AssignmentStatement>() : nullptr) {
          if (is_vec4_zero_ctor(prog, a->rhs)) earlyZeroGeneral = true;
        }
      }
    }
  }

  out.earlyZeroFilter = earlyZeroFilter;
  out.premulReturn = premulReturn;

  // Pointwise classification when there is exactly one non-loop sample call.
  static const char* const kSksl1 =
      "textureSample(image_Texture, image_Sampler, (coord + "
      "(select(vec2<f32>(0.0), _uniform0.layerRect.xy, "
      "vec2<bool>(_uniform0.layerRect.z > 0.0)))) / _uniform0.resolution)";
  static const char* const kSksl2 =
      "textureSample(image_Texture, image_Sampler, ((_stageIn.sk_FragCoord.xy "
      "- (select(vec2<f32>(0.0), _uniform0.layerRect.xy, "
      "vec2<bool>(_uniform0.layerRect.z > 0.0)))) + (select(vec2<f32>(0.0), "
      "_uniform0.layerRect.xy, vec2<bool>(_uniform0.layerRect.z > 0.0)))) / "
      "_uniform0.resolution)";

  if (!out.hasForbiddenTextureOp && out.sampleCalls == 1 && singleSampleCall &&
      !stmt_in_loop(singleSampleStmt)) {
    auto [cb, ce] = idx.span(singleSampleCall->source.range);
    // Tint's CallExpression range ends at `)` inclusive or exclusive depending
    // on token; ensure the closing `)` is included.
    if (ce < wgsl.size() && wgsl[ce - 1] != ')') {
      int d = 0;
      for (size_t i = cb; i < wgsl.size(); ++i) {
        if (wgsl[i] == '(') ++d;
        else if (wgsl[i] == ')' && --d == 0) {
          ce = i + 1;
          break;
        }
      }
    }
    const std::string expr = wgsl.substr(cb, ce - cb);
    if (expr == kSksl1 || expr == kSksl2) {
      out.pointwise = true;
      out.pointwiseSksl = true;
      out.sampleExpr = expr;
    } else if (is_entry_scope(enclosing_fn(singleSampleStmt)) &&
               singleSampleCall->args.Length() >= 3) {
      // Direct UV sample inside `fragFn` or a single-call direct helper (e.g.
      // Tint's `main_inner`): `uv` must resolve semantically to `@location(0)`.
      const bool texIsIdent =
          singleSampleCall->args[0]->Is<tint::ast::IdentifierExpression>();
      const bool sampIsIdent =
          singleSampleCall->args[1]->Is<tint::ast::IdentifierExpression>();
      const auto* uvArg =
          singleSampleCall->args[2]->As<tint::ast::IdentifierExpression>();
      const auto* uvVal = uvArg ? prog.Sem().GetVal(uvArg) : nullptr;
      const auto* uvUser =
          uvVal ? uvVal->UnwrapLoad()->As<tint::sem::VariableUser>() : nullptr;
      const bool uvBoundToEntry =
          uvUser && uvVars.count(uvUser->Variable()) > 0;
      bool lodOk = true;
      if (singleSampleCall->args.Length() == 4) {
        double lod = 1.0;
        lodOk = is_const_literal_value(singleSampleCall->args[3], lod) &&
                lod == 0.0;
      } else if (singleSampleCall->args.Length() > 4) {
        lodOk = false;
      }
      if (texIsIdent && sampIsIdent && uvBoundToEntry && lodOk) {
        out.pointwise = true;
        out.pointwiseSksl = false;
        out.sampleExpr = expr;
      }
    }
  }

  // Zero-alpha & alpha preservation for pointwise filters.
  if (out.pointwise && !hasSpill && !hasAlpha && !isSource) {
    if (earlyZeroGeneral || premulOut) {
      out.preservesZeroAlpha = true;
      out.preservesAlpha = true;
    } else if (singleSampleStmt) {
      // Find the local variable initialized directly from the single sample call.
      std::string inVar;
      if (const auto* vd =
              singleSampleStmt->Declaration()
                  ->As<tint::ast::VariableDeclStatement>()) {
        if (vd->variable->initializer == singleSampleCall)
          inVar = vd->variable->name->symbol.Name();
      } else if (const auto* asgn =
                     singleSampleStmt->Declaration()
                         ->As<tint::ast::AssignmentStatement>()) {
        if (asgn->rhs == singleSampleCall)
          if (const auto* id =
                  asgn->lhs->As<tint::ast::IdentifierExpression>())
            inVar = id->identifier->symbol.Name();
      }
      if (!inVar.empty()) {
        bool writesAlpha = false;
        bool directOut = false;
        bool vecOut = false;
        std::set<std::string> copiedAlphaVars;
        std::set<std::string> rgbAliases = {inVar};
        bool pureMulOrPow = false;
        bool hasAddOrMix = false;

        for (const auto* node : prog.ASTNodes().Objects()) {
          if (const auto* vd = node->As<tint::ast::VariableDeclStatement>()) {
            if (const auto* ma =
                    vd->variable->initializer
                        ? vd->variable->initializer
                              ->As<tint::ast::MemberAccessorExpression>()
                        : nullptr) {
              const std::string m = ma->member->symbol.Name();
              if ((m == "xyz" || m == "rgb") &&
                  ma->object->Is<tint::ast::IdentifierExpression>() &&
                  ma->object->As<tint::ast::IdentifierExpression>()
                          ->identifier->symbol.Name() == inVar) {
                rgbAliases.insert(vd->variable->name->symbol.Name());
              }
            }
          }
          if (const auto* asgn = node->As<tint::ast::AssignmentStatement>()) {
            std::string lhsObj, rhsObj;
            if (match_alpha_member(asgn->lhs, lhsObj)) {
              if (lhsObj == inVar) writesAlpha = true;
              if (match_alpha_member(asgn->rhs, rhsObj) && rhsObj == inVar)
                copiedAlphaVars.insert(lhsObj);
            }
          }
          if (const auto* casgn =
                  node->As<tint::ast::CompoundAssignmentStatement>()) {
            std::string lhsObj;
            if (match_alpha_member(casgn->lhs, lhsObj) && lhsObj == inVar)
              writesAlpha = true;
          }
        }
        if (!writesAlpha) {
          for (const auto* node : prog.ASTNodes().Objects()) {
            const tint::ast::Expression* outExpr = nullptr;
            if (const auto* ret = node->As<tint::ast::ReturnStatement>()) {
              if (is_entry_scope(enclosing_fn(prog.Sem().Get(ret))))
                outExpr = ret->value;
            } else if (const auto* asgn =
                           node->As<tint::ast::AssignmentStatement>()) {
              if (const auto* id =
                      asgn->lhs->As<tint::ast::IdentifierExpression>()) {
                if (id->identifier->symbol.Name() == "isf_FragColor")
                  outExpr = asgn->rhs;
              }
            }
            if (outExpr) {
              if (const auto* id =
                      outExpr->As<tint::ast::IdentifierExpression>()) {
                const std::string n = id->identifier->symbol.Name();
                if (n == inVar || copiedAlphaVars.count(n) > 0) directOut = true;
              } else if (const auto* c =
                             outExpr->As<tint::ast::CallExpression>()) {
                if (is_vec4_ctor(prog, c) && c->args.Length() >= 2) {
                  std::string ao;
                  if (match_alpha_member(c->args.Back(), ao) && ao == inVar)
                    vecOut = true;
                }
              }
            }
            // Check pure mul/pow vs add/sub/mix/curve on `rgbAliases` (both sides, e.g. `1.0 - c.rgb`).
            if (const auto* bin = node->As<tint::ast::BinaryExpression>()) {
              if (bin->IsMultiply() &&
                  (expr_uses_ident(bin->lhs, rgbAliases) ||
                   expr_uses_ident(bin->rhs, rgbAliases)))
                pureMulOrPow = true;
              if ((bin->IsAdd() || bin->IsSubtract()) &&
                  (expr_uses_ident(bin->lhs, rgbAliases) ||
                   expr_uses_ident(bin->rhs, rgbAliases)))
                hasAddOrMix = true;
            }
            if (const auto* call = node->As<tint::ast::CallExpression>()) {
              const auto* semCall = prog.Sem().Get<tint::sem::Call>(call);
              if (semCall) {
                if (const auto* bi =
                        semCall->Target()->As<tint::sem::BuiltinFn>()) {
                  if (bi->Fn() == tint::wgsl::BuiltinFn::kPow &&
                      !call->args.IsEmpty() &&
                      expr_uses_ident(call->args[0], rgbAliases))
                    pureMulOrPow = true;
                  if (bi->Fn() == tint::wgsl::BuiltinFn::kMix)
                    hasAddOrMix = true;
                } else if (const auto* uf =
                               semCall->Target()->As<tint::sem::Function>()) {
                  const std::string fn =
                      uf->Declaration()->name->symbol.Name();
                  if (fn == "encode_srgb" || fn == "decode_srgb" ||
                      fn == "to_linear" || fn == "apply_curve")
                    hasAddOrMix = true;
                }
              }
            }
          }
          if (directOut || vecOut) {
            out.preservesAlpha = true;
            if (pureMulOrPow && !hasAddOrMix) out.preservesZeroAlpha = true;
          }
        }
      }
    }
  }

  // Opaque-alpha fill detection (`fillsAlpha`).
  bool skipFills = hasSpill || hasAlpha || out.preservesZeroAlpha ||
                   out.preservesAlpha;
  for (const std::string& o : others)
    if (o == "endImage" || o == "backdrop") skipFills = true;
  if (isSource) {
    out.fillsAlpha = true;
  } else if (!skipFills) {
    if (isfAlphaOne || (isfVecOne && !isfAlphaWrite) || fragMainRetOne)
      out.fillsAlpha = true;
    else if (passesCount <= 1 && hasMixCall && hasAnyVecOne && hasIsfFragColor)
      out.fillsAlpha = true;
  }
}

void reflect_program(const tint::Program& program, WgslReflection& out) {
  out = WgslReflection{};
  tint::inspector::Inspector inspector(program);
  bool foundMainEntry = false;
  for (const auto& ep : inspector.GetEntryPoints()) {
    if (ep.stage != tint::inspector::PipelineStage::kCompute) continue;
    out.isCompute = true;
    if (ep.name == "step") {
      out.hasStepEntry = true;
      if (ep.workgroup_size.has_value())
        out.stepWgX = std::max(1u, ep.workgroup_size->x);
    } else if (!foundMainEntry || ep.name == "main") {
      foundMainEntry = true;
      out.computeMainEntry = ep.name;
      if (ep.workgroup_size.has_value()) {
        out.wgX = std::max(1u, ep.workgroup_size->x);
        out.wgY = std::max(1u, ep.workgroup_size->y);
      }
    }
  }
  for (const auto* var : program.AST().GlobalVariables()) {
    const auto* gv = program.Sem().Get<tint::sem::GlobalVariable>(var);
    if (!gv) continue;
    const auto bp = gv->Attributes().binding_point;
    const int binding = bp.has_value() ? (int)bp->binding : -1;
    const auto* unwrapped = gv->Type()->UnwrapRef();
    if (const auto* stex = unwrapped->As<tint::core::type::StorageTexture>()) {
      if (out.computeOutBinding < 0) {
        out.computeOutBinding = binding;
        out.computeOutAccess =
            stex->Access() == tint::core::Access::kReadWrite ? 1 : 0;
        switch (stex->TexelFormat()) {
          case tint::core::TexelFormat::kRgba16Float:
            out.computeOutFormat = 1;
            break;
          case tint::core::TexelFormat::kRgba32Float:
            out.computeOutFormat = 2;
            break;
          case tint::core::TexelFormat::kBgra8Unorm:
            out.computeOutFormat = 3;
            break;
          default:
            out.computeOutFormat = 0;
            break;
        }
      }
    } else if (unwrapped->Is<tint::core::type::SampledTexture>()) {
      if (out.computeInTexBinding < 0) out.computeInTexBinding = binding;
    } else if (unwrapped->Is<tint::core::type::Sampler>()) {
      if (out.computeInSamplerBinding < 0)
        out.computeInSamplerBinding = binding;
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kStorage) {
      out.hasStorage = true;
      if (out.computeStateBinding < 0) {
        out.computeStateBinding = binding;
        out.computeStateReadOnly = gv->Access() == tint::core::Access::kRead;
        if (const auto* arr = unwrapped->As<tint::core::type::Array>()) {
          if (arr->ImplicitStride() > 0)
            out.computeStateStride = arr->ImplicitStride();
        } else if (const auto* st = unwrapped->As<tint::core::type::Struct>()) {
          if (st->Size() > 0) out.computeStateStride = st->Size();
        }
      }
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform &&
               out.uniformStruct.empty()) {
      const auto* st = unwrapped->As<tint::core::type::Struct>();
      if (!st) continue;
      out.computeUniformBinding = binding;
      out.uniformVar = var->name->symbol.Name();
      out.uniformStruct = st->Name().Name();
      out.uniformBytes = st->Size();
      for (const auto* m : st->Members()) {
        const auto* ty = m->Type();
        uint32_t count = 0;
        bool isInt = false;
        if (ty->Is<tint::core::type::F32>()) {
          count = 1;
        } else if (ty->IsAnyOf<tint::core::type::I32, tint::core::type::U32>()) {
          count = 1;
          isInt = true;
        } else if (const auto* vec = ty->As<tint::core::type::Vector>()) {
          if (vec->Type()->Is<tint::core::type::F32>()) {
            count = vec->Width();
          } else if (vec->Type()
                         ->IsAnyOf<tint::core::type::I32,
                                   tint::core::type::U32>()) {
            count = vec->Width();
            isInt = true;
          }
        }
        if (count == 0) continue;
        out.fields.push_back({m->Name().Name(), m->Offset(), count, isInt});
      }
    }
  }
}

}  // namespace

bool wgsl_analyze_shader(const std::string& wgsl, bool isSource, bool hasSpill,
                         bool hasAlpha, int passesCount,
                         const std::vector<std::string>& others,
                         WgslAnalysis& out) {
  out = WgslAnalysis{};
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program prog = tint::wgsl::reader::Parse(&file);
  if (!prog.IsValid()) return false;
  analyze_program(prog, wgsl, isSource, hasSpill, hasAlpha, passesCount, others,
                  out);
  return true;
}

bool wgsl_reflect(const std::string& wgsl, WgslReflection& out,
                  std::string& why) {
  out = WgslReflection{};
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program program = tint::wgsl::reader::Parse(&file);
  if (!program.IsValid()) {
    why = program.Diagnostics().Str();
    return false;
  }
  reflect_program(program, out);
  return true;
}

bool wgsl_emit_lifted_shader(const std::string& wgsl, int origTexCount,
                             const std::string& fieldName, std::string& outWgsl,
                             uint32_t& outLiftOffset, uint32_t& outTotalBytes) {
  outWgsl.clear();
  outLiftOffset = 0;
  outTotalBytes = 0;
  if (origTexCount < 1 || fieldName.empty()) return false;
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program prog = tint::wgsl::reader::Parse(&file);
  if (!prog.IsValid()) return false;
  const LineIndex idx(wgsl);

  // Locate the single uniform struct global variable and its AST struct.
  const tint::ast::Variable* uniformAst = nullptr;
  const tint::sem::GlobalVariable* uniformGv = nullptr;
  const tint::core::type::Struct* uniformSemSt = nullptr;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (!gv || gv->AddressSpace() != tint::core::AddressSpace::kUniform)
      continue;
    const auto* st = gv->Type()->UnwrapRef()->As<tint::core::type::Struct>();
    if (!st) continue;
    uniformAst = var;
    uniformGv = gv;
    uniformSemSt = st;
    break;
  }
  if (!uniformAst || !uniformGv || !uniformSemSt) return false;
  const std::string uniformVarName = uniformAst->name->symbol.Name();

  const tint::ast::Struct* uniformAstSt = nullptr;
  for (const auto* td : prog.AST().TypeDecls()) {
    if (const auto* s = td->As<tint::ast::Struct>()) {
      if (s->name->symbol == uniformSemSt->Name()) {
        uniformAstSt = s;
        break;
      }
    }
  }
  if (!uniformAstSt) return false;

  // Find the fragment entry point and build the per-fragment UV initializer.
  const tint::ast::Function* fragFn = nullptr;
  std::string uvInit;
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() != tint::ast::PipelineStage::kFragment) continue;
    fragFn = fn;
    for (const auto* p : fn->params) {
      const std::string pname = p->name->symbol.Name();
      for (const auto* a : p->attributes) {
        if (is_location_zero(a)) {
          uvInit = "_m_lift_uv = " + pname + ";";
          break;
        }
        if (is_builtin_position(a) && uvInit.empty()) {
          uvInit =
              "_m_lift_uv = " + pname +
              ".xy / max(vec2<f32>(textureDimensions(_m_lift_tex, 0)), "
              "vec2<f32>(1.0));";
        }
      }
      if (!uvInit.empty() && uvInit.find("textureDimensions") == std::string::npos)
        break;
      if (const auto* sp = prog.Sem().Get(p)) {
        if (const auto* pst = sp->Type()->As<tint::core::type::Struct>()) {
          for (const auto* td : prog.AST().TypeDecls()) {
            const auto* astPst = td->As<tint::ast::Struct>();
            if (!astPst || astPst->name->symbol != pst->Name()) continue;
            for (const auto* m : astPst->members) {
              const std::string mname = m->name->symbol.Name();
              for (const auto* ma : m->attributes) {
                if (is_location_zero(ma)) {
                  uvInit = "_m_lift_uv = " + pname + "." + mname + ";";
                  break;
                }
                if (is_builtin_position(ma) && uvInit.empty()) {
                  uvInit =
                      "_m_lift_uv = " + pname + "." + mname +
                      ".xy / max(vec2<f32>(textureDimensions(_m_lift_tex, 0)), "
                      "vec2<f32>(1.0));";
                }
              }
            }
            break;
          }
        }
      }
    }
    break;
  }
  if (!fragFn || !fragFn->body || uvInit.empty()) return false;

  std::vector<Edit> edits;

  // 1. Shift uniform @binding from 2*origTexCount to 2*(origTexCount + 1).
  bool shiftedBinding = false;
  for (const auto* attr : uniformAst->attributes) {
    if (attr->Is<tint::ast::BindingAttribute>()) {
      auto [ab, ae] = attr_span(wgsl, idx, attr);
      edits.push_back(
          {ab, ae, "@binding(" + std::to_string((origTexCount + 1) * 2) + ") "});
      shiftedBinding = true;
      break;
    }
  }
  if (!shiftedBinding) return false;

  // 2. Append `@align(16) _m_lift: vec4<f32>` to the uniform struct.
  auto [sb, se] = idx.span(uniformAstSt->source.range);
  size_t closeBrace = wgsl.rfind('}', se < wgsl.size() ? se : wgsl.size() - 1);
  if (closeBrace == std::string::npos || closeBrace < sb) return false;
  size_t prevNonWs = closeBrace;
  while (prevNonWs > sb &&
         std::isspace((unsigned char)wgsl[prevNonWs - 1]))
    --prevNonWs;
  const bool needComma = prevNonWs > sb && wgsl[prevNonWs - 1] != ',' &&
                         wgsl[prevNonWs - 1] != '{';
  edits.push_back({closeBrace, closeBrace,
                   std::string(needComma ? "," : "") +
                       "\n  @align(16) _m_lift: vec4<f32>,\n"});

  // 3. Record raw fragment UV right at the top of the fragment entry body.
  const size_t bodyStart = idx.offset(fragFn->body->source.range.begin);
  const size_t openBrace = wgsl.find('{', bodyStart);
  if (openBrace == std::string::npos) return false;
  edits.push_back({openBrace + 1, openBrace + 1, "\n  " + uvInit + "\n"});

  // 4. Lift every semantic read of `uniformVar.<fieldName>` into `_m_lift_f32`.
  int replaced = 0;
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* ma = node->As<tint::ast::MemberAccessorExpression>();
    if (!ma || !ma->member || ma->member->symbol.Name() != fieldName) continue;
    const auto* objVal = prog.Sem().GetVal(ma->object);
    const auto* vu =
        objVal ? objVal->UnwrapLoad()->As<tint::sem::VariableUser>() : nullptr;
    if (!vu || vu->Variable() != uniformGv) continue;
    const auto* maVal = prog.Sem().Get(ma);
    if (!maVal) continue;
    const auto* ty = maVal->Type()->UnwrapRef();
    auto [mb, me] = idx.span(ma->source.range);
    if (mb >= me || me > wgsl.size()) continue;
    const std::string expr = wgsl.substr(mb, me - mb);
    if (ty->Is<tint::core::type::F32>()) {
      edits.push_back({mb, me, "_m_lift_f32(" + expr + ")"});
      ++replaced;
    } else if (ty->Is<tint::core::type::I32>()) {
      edits.push_back({mb, me, "i32(round(_m_lift_f32(f32(" + expr + "))))"});
      ++replaced;
    } else if (ty->Is<tint::core::type::U32>()) {
      edits.push_back(
          {mb, me, "u32(max(0.0, round(_m_lift_f32(f32(" + expr + ")))))"});
      ++replaced;
    }
  }
  if (replaced == 0) return false;

  outLiftOffset = (uint32_t)((uniformSemSt->Size() + 15u) & ~15u);
  outTotalBytes = outLiftOffset + 16u;
  outWgsl = apply_edits(wgsl, std::move(edits));
  const int liftTexBind = origTexCount * 2;
  outWgsl +=
      "\n@group(0) @binding(" + std::to_string(liftTexBind) +
      ") var _m_lift_tex: texture_2d<f32>;\n"
      "@group(0) @binding(" +
      std::to_string(liftTexBind + 1) +
      ") var _m_lift_samp: sampler;\n"
      "var<private> _m_lift_uv: vec2<f32>;\n"
      "fn _m_lift_f32(val: f32) -> f32 {\n"
      "  let dims = vec2<f32>(textureDimensions(_m_lift_tex, 0));\n"
      "  let stp = vec2<f32>(2.0) / max(dims, vec2<f32>(1.0));\n"
      "  let c = textureSampleLevel(_m_lift_tex, _m_lift_samp, _m_lift_uv, 0.0);\n"
      "  let cx = textureSampleLevel(_m_lift_tex, _m_lift_samp, _m_lift_uv + vec2<f32>(stp.x, 0.0), 0.0);\n"
      "  let cy = textureSampleLevel(_m_lift_tex, _m_lift_samp, _m_lift_uv + vec2<f32>(0.0, stp.y), 0.0);\n"
      "  let alpha = clamp(c.a, 0.0, 1.0);\n"
      "  let rgb = select(vec3<f32>(0.0), clamp(c.rgb / max(alpha, 1e-4), vec3<f32>(0.0), vec3<f32>(1.0)), alpha > 1e-3);\n"
      "  let luma = sqrt(max(dot(rgb, vec3<f32>(0.299, 0.587, 0.114)), 0.0));\n"
      "  let sat = max(rgb.r, max(rgb.g, rgb.b)) - min(rgb.r, min(rgb.g, rgb.b));\n"
      "  let edge = clamp(sqrt(max(length(cx.rgb - c.rgb) + length(cy.rgb - c.rgb) + abs(cx.a - c.a) + abs(cy.a - c.a), 0.0)) * 1.6, 0.0, 1.0);\n"
      "  let p = _m_lift_uv * vec2<f32>(5.0, 3.2);\n"
      "  let wave = 0.5 + 0.35 * sin(p.x + 1.4 * sin(p.y + luma * 3.14159)) * cos(p.y * 1.1 - sat * 2.5);\n"
      "  let f = clamp(mix(wave, clamp(luma * 0.45 + sat * 0.35 + edge * 0.70, 0.0, 1.0), 0.35 + 0.65 * alpha), 0.0, 1.0);\n"
      "  let u = " +
      uniformVarName +
      "._m_lift.x;\n"
      "  let neutral = " +
      uniformVarName +
      "._m_lift.y;\n"
      "  let dir = " +
      uniformVarName +
      "._m_lift.z;\n"
      "  if (abs(dir) >= 1.5) {\n"
      "    let rawLum = dot(max(c.rgb, vec3<f32>(0.0)), vec3<f32>(0.2126, 0.7152, 0.0722));\n"
      "    let rawM = clamp(select(max(rawLum, alpha), rawLum, rawLum > 1e-4), 0.0, 1.0);\n"
      "    let wm = select(1.0 - rawM, rawM, dir > 0.0) * clamp(u, 0.0, 1.0);\n"
      "    return mix(neutral, val, wm);\n"
      "  }\n"
      "  let s = max(0.02, " +
      uniformVarName +
      "._m_lift.w);\n"
      "  let thresh = mix(-s, 1.0 + s, u);\n"
      "  let g = smoothstep(1.0 - f - s, 1.0 - f + s, thresh);\n"
      "  let w = select(1.0 - g, g, dir >= 0.0);\n"
      "  return mix(neutral, val, w);\n"
      "}\n";
  return true;
}

bool wgsl_reflect_and_analyze(const std::string& wgsl, WgslReflection& reflOut,
                              std::string& why, bool isSource, bool hasSpill,
                              bool hasAlpha, int passesCount,
                              const std::vector<std::string>& others,
                              WgslAnalysis* analysisOut) {
  reflOut = WgslReflection{};
  if (analysisOut) *analysisOut = WgslAnalysis{};
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program program = tint::wgsl::reader::Parse(&file);
  if (!program.IsValid()) {
    why = program.Diagnostics().Str();
    return false;
  }
  reflect_program(program, reflOut);
  if (analysisOut) {
    analyze_program(program, wgsl, isSource, hasSpill, hasAlpha, passesCount,
                    others, *analysisOut);
  }
  return true;
}

}  // namespace motolii
