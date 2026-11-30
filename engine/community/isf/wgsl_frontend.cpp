// Dawn Tint AST/Sem WGSL transformations and static analysis (zero regex).
#include "community/isf/wgsl_frontend.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <set>
#include <string>
#include <string_view>
#include <vector>

#include "src/tint/lang/core/type/depth_texture.h"
#include "src/tint/lang/core/type/sampled_texture.h"
#include "src/tint/lang/core/type/sampler.h"
#include "src/tint/lang/core/type/struct.h"
#include "src/tint/lang/core/type/texture_dimension.h"
#include "src/tint/lang/core/type/vector.h"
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
#include "src/tint/lang/wgsl/sem/load.h"
#include "src/tint/lang/wgsl/sem/loop_statement.h"
#include "src/tint/lang/wgsl/sem/member_accessor_expression.h"
#include "src/tint/lang/wgsl/sem/statement.h"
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

bool is_ident(char c) { return std::isalnum((unsigned char)c) || c == '_'; }

// Replaces whole-word occurrences of `from` with `to`, skipping `.member` names.
std::string replace_ident(const std::string& src, const std::string& from,
                          const std::string& to) {
  if (from.empty() || from == to) return src;
  std::string out;
  out.reserve(src.size() + 64);
  size_t pos = 0;
  while (true) {
    const size_t hit = src.find(from, pos);
    if (hit == std::string::npos) {
      out.append(src, pos, std::string::npos);
      break;
    }
    const bool leftOk =
        hit == 0 || (!is_ident(src[hit - 1]) && src[hit - 1] != '.');
    const size_t after = hit + from.size();
    const bool rightOk = after >= src.size() || !is_ident(src[after]);
    if (leftOk && rightOk) {
      out.append(src, pos, hit - pos);
      out.append(to);
    } else {
      out.append(src, pos, after - pos);
    }
    pos = after;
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

// Checks whether `cond` compares something `<=` or `<` a small zero threshold
// (e.g. `c.a <= 0.0`, `a <= 0.001`, `a < 1e-4`), allowing `||` clauses.
bool is_zero_threshold_cond(const tint::ast::Expression* cond) {
  if (!cond) return false;
  const auto* bin = cond->As<tint::ast::BinaryExpression>();
  if (!bin) return false;
  if (bin->IsLogicalOr())
    return is_zero_threshold_cond(bin->lhs) || is_zero_threshold_cond(bin->rhs);
  if (bin->IsLessThanEqual() || bin->IsLessThan()) {
    double v = 1.0;
    if (is_const_literal_value(bin->rhs, v) && v >= 0.0 && v <= 0.0011)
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

  // Locate `struct <uniformStructName> {`.
  const tint::ast::Struct* uniformStructDecl = nullptr;
  for (const auto* td : prog.AST().TypeDecls()) {
    if (const auto* st = td->As<tint::ast::Struct>()) {
      if (st->name->symbol.Name() == uniformStructName) {
        uniformStructDecl = st;
        break;
      }
    }
  }
  if (!uniformStructDecl) return;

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

  std::vector<Edit> stripEdits;
  for (const auto* d : prog.AST().DiagnosticDirectives()) {
    auto [b, e] = idx.span(d->source.range);
    const size_t semi = wgsl.find(';', e);
    if (semi != std::string::npos) e = semi + 1;
    stripEdits.push_back({b, e, ""});
  }
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (gv && gv->Attributes().binding_point.has_value()) {
      auto [b, e] = global_var_span(wgsl, idx, var);
      stripEdits.push_back({b, e, ""});
    }
  }
  for (const auto* fn : prog.AST().Functions()) {
    const std::string name = fn->name->symbol.Name();
    if (name == "frame_level" || name == "frame_sample" || fn == mainFn) {
      auto [b, e] = func_span(wgsl, idx, fn);
      stripEdits.push_back({b, e, ""});
    }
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
            stripEdits.push_back({b, e, ""});
          }
        }
      }
    }
  }

  // Build wrapper for `mainFn` before stripping it from `body`.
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
    std::string fragName = "_unused_frag", uvName = "_unused_uv";
    for (const auto* p : mainFn->params) {
      for (const auto* a : p->attributes) {
        if (is_builtin_position(a)) fragName = p->name->symbol.Name();
        if (is_location_zero(a)) uvName = p->name->symbol.Name();
      }
    }
    auto [bb, be] = idx.span(mainFn->body->source.range);
    const size_t open = wgsl.find('{', bb);
    if (open == std::string::npos || be <= open) return false;
    std::string fnBody = wgsl.substr(open, be - open);
    if (fnBody.back() != '}') {
      const size_t close = wgsl.find('}', be > 0 ? be - 1 : 0);
      if (close != std::string::npos)
        fnBody = wgsl.substr(open, close - open + 1);
    }
    mainWrapper = "fn " + pfx + "run(" + fragName + ": vec4<f32>, " + uvName +
                  ": vec2<f32>) -> vec4<f32> " + fnBody + "\n";
  }

  std::string body = apply_edits(wgsl, std::move(stripEdits));

  // Replace the single pointwise sample expression with `_m_in`.
  if (const size_t p = body.find(sampleExpr); p != std::string::npos) {
    body.replace(p, sampleExpr.size(), "_m_in");
  } else if (const size_t p2 = mainWrapper.find(sampleExpr);
             p2 != std::string::npos) {
    mainWrapper.replace(p2, sampleExpr.size(), "_m_in");
  } else {
    return false;
  }

  // Collect all top-level user declaration names from Tint AST (excluding
  // `main`, `frame_level`, `frame_sample`, and binding variables).
  std::vector<std::string> decls;
  std::set<std::string> seen;
  auto pushDecl = [&](const std::string& n) {
    if (!n.empty() && n != "main" && n != "frame_level" &&
        n != "frame_sample" && seen.insert(n).second)
      decls.push_back(n);
  };
  for (const auto* td : prog.AST().TypeDecls())
    pushDecl(td->name->symbol.Name());
  for (const auto* fn : prog.AST().Functions())
    pushDecl(fn->name->symbol.Name());
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<tint::sem::GlobalVariable>(var);
    if (gv && gv->Attributes().binding_point.has_value()) continue;
    pushDecl(var->name->symbol.Name());
  }

  for (const std::string& d : decls) {
    body = replace_ident(body, d, pfx + d);
    if (!pointwiseSksl) mainWrapper = replace_ident(mainWrapper, d, pfx + d);
  }
  if (!uniformVar.empty() && uniformBytes > 0) {
    const std::string fieldRef = "_m_u._n" + std::to_string(k);
    body = replace_ident(body, uniformVar, fieldRef);
    mainWrapper = replace_ident(mainWrapper, uniformVar, fieldRef);
    outStructType = pfx + uniformStruct;
  } else {
    outStructType.clear();
  }
  outBody = body + "\n" + mainWrapper;
  return true;
}

bool wgsl_analyze_shader(const std::string& wgsl, bool isSource, bool hasSpill,
                         bool hasAlpha, int passesCount,
                         const std::vector<std::string>& others,
                         WgslAnalysis& out) {
  out = WgslAnalysis{};
  tint::Source::File file("shader.wgsl", wgsl);
  tint::Program prog = tint::wgsl::reader::Parse(&file);
  if (!prog.IsValid()) return false;
  const LineIndex idx(wgsl);

  // Locate fragment entry point and its UV parameter name.
  const tint::ast::Function* fragFn = nullptr;
  std::string uvName = "uv";
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() != tint::ast::PipelineStage::kFragment) continue;
    fragFn = fn;
    for (const auto* p : fn->params) {
      for (const auto* a : p->attributes) {
        if (is_location_zero(a)) {
          uvName = p->name->symbol.Name();
          if (uvName.size() > 3 && uvName.ends_with("_on"))
            uvName.resize(uvName.size() - 3);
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

    // 6. Early zero-alpha guard (`if (x <= 0.0) { return vec4(0.0); }` etc.).
    if (const auto* ifs = node->As<tint::ast::IfStatement>()) {
      if (is_zero_threshold_cond(ifs->condition)) {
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
    } else if (singleSampleCall->args.Length() >= 3) {
      // Direct UV sample: `sample(tex, samp, uv[, 0.0])`.
      const bool texIsIdent =
          singleSampleCall->args[0]->Is<tint::ast::IdentifierExpression>();
      const bool sampIsIdent =
          singleSampleCall->args[1]->Is<tint::ast::IdentifierExpression>();
      const auto* uvArg =
          singleSampleCall->args[2]->As<tint::ast::IdentifierExpression>();
      bool lodOk = true;
      if (singleSampleCall->args.Length() == 4) {
        double lod = 1.0;
        lodOk = is_const_literal_value(singleSampleCall->args[3], lod) &&
                lod == 0.0;
      } else if (singleSampleCall->args.Length() > 4) {
        lodOk = false;
      }
      if (texIsIdent && sampIsIdent && uvArg &&
          uvArg->identifier->symbol.Name() == uvName && lodOk) {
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
            // Check pure mul/pow vs add/sub/mix/curve on `rgbAliases`.
            if (const auto* bin = node->As<tint::ast::BinaryExpression>()) {
              if (bin->IsMultiply() && expr_uses_ident(bin->lhs, rgbAliases))
                pureMulOrPow = true;
              if ((bin->IsAdd() || bin->IsSubtract()) &&
                  expr_uses_ident(bin->lhs, rgbAliases))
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
  return true;
}

}  // namespace motolii
