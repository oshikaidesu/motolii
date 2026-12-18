// Dawn Tint AST/Sem WGSL transformations and static analysis (zero regex).
#include "community/isf/wgsl_frontend.h"
#include "community/isf/isf.h"
#include "community/isf/tint_edit.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <map>
#include <memory>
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
#include "src/tint/lang/wgsl/inspector/inspector.h"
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

namespace ast = tint::ast;
namespace sem = tint::sem;
namespace ty = tint::core::type;
using BuiltinFn = tint::wgsl::BuiltinFn;
using tint_edit::apply_edits;
using tint_edit::attr_span;
using tint_edit::Edit;
using tint_edit::LineIndex;

struct ParsedWgsl {
  std::unique_ptr<tint::Source::File> file;
  tint::Program prog;
};

bool parse_wgsl(const std::string& code, ParsedWgsl& out, std::string* why = nullptr) {
  out.file = std::make_unique<tint::Source::File>("shader.wgsl", code);
  out.prog = tint::wgsl::reader::Parse(out.file.get());
  if (!out.prog.IsValid()) {
    if (why) *why = out.prog.Diagnostics().Str();
    return false;
  }
  return true;
}

std::string ident_name(const ast::Expression* expr) {
  const auto* id = expr ? expr->As<ast::IdentifierExpression>() : nullptr;
  return id ? id->identifier->symbol.Name() : std::string();
}

const sem::VariableUser* sem_var_user(const tint::Program& prog, const ast::Expression* expr) {
  const auto* val = expr ? prog.Sem().GetVal(expr) : nullptr;
  return val ? val->UnwrapLoad()->As<sem::VariableUser>() : nullptr;
}

const ast::Function* enclosing_fn(const sem::Statement* st) {
  return (st && st->Function()) ? st->Function()->Declaration() : nullptr;
}

std::pair<size_t, size_t> global_var_span(const std::string& src, const LineIndex& idx,
                                          const ast::Variable* var) {
  auto [b, e] = idx.span(var->source.range);
  for (const auto* attr : var->attributes) {
    auto [ab, ae] = attr_span(src, idx, attr);
    b = std::min(b, ab);
    e = std::max(e, ae);
  }
  while (b > 0 && (src[b - 1] == ' ' || src[b - 1] == '\t')) --b;
  if (const size_t semi = src.find(';', e); semi != std::string::npos) e = semi + 1;
  return {b, e};
}

std::pair<size_t, size_t> func_span(const std::string& src, const LineIndex& idx,
                                    const ast::Function* fn) {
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
      if (const size_t close = src.find('}', e > 0 ? e - 1 : 0); close != std::string::npos)
        e = close + 1;
    }
  }
  return {b, e};
}

// Tint's CallExpression range can stop before the closing `)`; extend to matching `)`.
std::pair<size_t, size_t> call_span(const std::string& src, const LineIndex& idx,
                                    const ast::CallExpression* call) {
  auto [cb, ce] = idx.span(call->source.range);
  if (ce < src.size() && src[ce - 1] != ')') {
    for (size_t i = cb, d = 0; i < src.size(); ++i) {
      if (src[i] == '(') ++d;
      else if (src[i] == ')' && --d == 0) {
        ce = i + 1;
        break;
      }
    }
  }
  return {cb, ce};
}

bool is_location_zero(const ast::Attribute* attr) {
  const auto* loc = attr->As<ast::LocationAttribute>();
  const auto* il = (loc && loc->expr) ? loc->expr->As<ast::IntLiteralExpression>() : nullptr;
  return il && il->value == 0;
}

bool is_builtin_position(const ast::Attribute* attr) {
  const auto* b = attr->As<ast::BuiltinAttribute>();
  return b && b->builtin == tint::core::BuiltinValue::kPosition;
}

bool is_const_literal_value(const ast::Expression* expr, double& out) {
  if (!expr) return false;
  if (const auto* fl = expr->As<ast::FloatLiteralExpression>()) return out = fl->value, true;
  if (const auto* il = expr->As<ast::IntLiteralExpression>()) return out = (double)il->value, true;
  return false;
}

bool is_literal_one(const ast::Expression* expr) {
  double v = 0.0;
  return is_const_literal_value(expr, v) && std::abs(v - 1.0) < 1e-6;
}

bool is_vec4_ctor(const tint::Program& prog, const ast::CallExpression* c) {
  const auto* semCall = prog.Sem().Get<sem::Call>(c);
  const auto* ctor = semCall ? semCall->Target()->As<sem::ValueConstructor>() : nullptr;
  const auto* vec = ctor ? ctor->ReturnType()->As<ty::Vector>() : nullptr;
  return vec && vec->Width() == 4;
}

bool is_vec4_zero_ctor(const tint::Program& prog, const ast::Expression* expr) {
  const auto* c = expr ? expr->As<ast::CallExpression>() : nullptr;
  if (!c || !is_vec4_ctor(prog, c)) return false;
  for (const auto* arg : c->args) {
    double v = 1.0;
    if (!is_const_literal_value(arg, v) || v != 0.0) return false;
  }
  return true;
}

bool is_vec4_alpha_one(const tint::Program& prog, const ast::Expression* expr) {
  const auto* c = expr ? expr->As<ast::CallExpression>() : nullptr;
  return c && is_vec4_ctor(prog, c) && c->args.Length() >= 2 && is_literal_one(c->args.Back());
}

bool match_alpha_member(const ast::Expression* expr, std::string& objName) {
  const auto* ma = expr ? expr->As<ast::MemberAccessorExpression>() : nullptr;
  if (!ma) return false;
  const std::string mem = ma->member->symbol.Name();
  if (mem != "w" && mem != "a") return false;
  objName = ident_name(ma->object);
  return !objName.empty();
}

bool expr_multiplies_by_alpha(const ast::Expression* expr, const std::string& objName) {
  if (!expr) return false;
  if (const auto* bin = expr->As<ast::BinaryExpression>()) {
    if (bin->IsMultiply()) {
      std::string o;
      if ((match_alpha_member(bin->lhs, o) && o == objName) ||
          (match_alpha_member(bin->rhs, o) && o == objName))
        return true;
    }
    return expr_multiplies_by_alpha(bin->lhs, objName) ||
           expr_multiplies_by_alpha(bin->rhs, objName);
  }
  if (const auto* call = expr->As<ast::CallExpression>()) {
    for (const auto* a : call->args)
      if (expr_multiplies_by_alpha(a, objName)) return true;
  }
  return false;
}

bool is_premul_vec4_expr(const tint::Program& prog, const ast::Expression* expr) {
  const auto* c = expr ? expr->As<ast::CallExpression>() : nullptr;
  if (!c || !is_vec4_ctor(prog, c) || c->args.Length() < 2) return false;
  std::string objName;
  if (!match_alpha_member(c->args.Back(), objName)) return false;
  for (size_t i = 0; i + 1 < c->args.Length(); ++i)
    if (expr_multiplies_by_alpha(c->args[i], objName)) return true;
  return false;
}

bool is_alpha_expr(const ast::Expression* expr) {
  if (!expr) return false;
  std::string obj;
  if (match_alpha_member(expr, obj)) return true;
  if (const std::string n = ident_name(expr); !n.empty()) {
    return n == "a" || n == "alpha" || n == "srcAlpha" || n == "inAlpha" ||
           n.ends_with("_a") || n.ends_with("_alpha") || n.ends_with("Alpha");
  }
  return false;
}

bool is_zero_threshold_cond(const ast::Expression* cond) {
  const auto* bin = cond ? cond->As<ast::BinaryExpression>() : nullptr;
  if (!bin) return false;
  if (bin->IsLogicalOr())
    return is_zero_threshold_cond(bin->lhs) || is_zero_threshold_cond(bin->rhs);
  double v = 1.0;
  return (bin->IsLessThanEqual() || bin->IsLessThan()) && is_alpha_expr(bin->lhs) &&
         is_const_literal_value(bin->rhs, v) && v >= 0.0 && v <= 0.0011;
}

const ast::Statement* first_inner_stmt(const ast::BlockStatement* b) {
  while (b && !b->statements.IsEmpty()) {
    const auto* s = b->statements[0];
    if (const auto* inner = s->As<ast::BlockStatement>()) b = inner;
    else return s;
  }
  return nullptr;
}

bool stmt_in_loop(const sem::Statement* semStmt) {
  return semStmt &&
         semStmt->FindFirstParent<sem::ForLoopStatement, sem::WhileStatement,
                                  sem::LoopStatement>() != nullptr;
}

bool expr_uses_ident(const ast::Expression* expr, const std::set<std::string>& names) {
  if (!expr) return false;
  if (const std::string n = ident_name(expr); !n.empty()) return names.count(n) > 0;
  if (const auto* ma = expr->As<ast::MemberAccessorExpression>()) {
    const std::string m = ma->member->symbol.Name();
    if (m == "rgb" || m == "xyz") return names.count(ident_name(ma->object)) > 0;
  }
  return false;
}

enum class SampleCall { None, TextureSample, TextureSampleLevel, FrameHelper };

SampleCall classify_sample_call(const sem::Call* semCall) {
  if (!semCall) return SampleCall::None;
  if (const auto* bi = semCall->Target()->As<sem::BuiltinFn>()) {
    if (bi->Fn() == BuiltinFn::kTextureSample) return SampleCall::TextureSample;
    if (bi->Fn() == BuiltinFn::kTextureSampleLevel) return SampleCall::TextureSampleLevel;
  } else if (const auto* uf = semCall->Target()->As<sem::Function>()) {
    const std::string n = uf->Declaration()->name->symbol.Name();
    if (n == "frame_sample" || n == "frame_level") return SampleCall::FrameHelper;
  }
  return SampleCall::None;
}

struct EntryUvScope {
  const ast::Function* fragFn = nullptr;
  std::set<const sem::Variable*> uvVars;
  std::set<const ast::Function*> syntheticHelpers;
  std::set<const ast::Function*> directEntryHelpers;

  bool is_entry_scope(const ast::Function* f) const {
    return f == fragFn || directEntryHelpers.count(f) > 0;
  }
};

EntryUvScope collect_entry_uv_scope(const tint::Program& prog) {
  EntryUvScope s;
  for (const auto* fn : prog.AST().Functions()) {
    const std::string n = fn->name->symbol.Name();
    if (n == "frame_level" || n == "frame_sample") s.syntheticHelpers.insert(fn);
    if (s.fragFn || fn->PipelineStage() != ast::PipelineStage::kFragment) continue;
    s.fragFn = fn;
    for (const auto* p : fn->params) {
      for (const auto* a : p->attributes) {
        if (!is_location_zero(a)) continue;
        std::string uvName = p->name->symbol.Name();
        if (const auto* sv = prog.Sem().Get(p)) s.uvVars.insert(sv);
        if (uvName.size() > 3 && uvName.ends_with("_on")) {
          uvName.resize(uvName.size() - 3);
          // Recognize synthetic `let <uv> = (<uv>_on - frameRect.xy) / frameRect.zw`.
          if (fn->body && !fn->body->statements.IsEmpty()) {
            if (const auto* vd =
                    fn->body->statements[0]->As<ast::VariableDeclStatement>();
                vd && vd->variable->name->symbol.Name() == uvName) {
              if (const auto* sv = prog.Sem().Get(vd->variable))
                s.uvVars.insert(sv);
            }
          }
        }
      }
    }
  }
  if (!s.fragFn) return s;
  std::map<const ast::Function*, int> callCounts;
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* call = node->As<ast::CallExpression>();
    const auto* sc = call ? prog.Sem().Get<sem::Call>(call) : nullptr;
    if (const auto* uf = sc ? sc->Target()->As<sem::Function>() : nullptr)
      ++callCounts[uf->Declaration()];
  }
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* call = node->As<ast::CallExpression>();
    const auto* sc = call ? prog.Sem().Get<sem::Call>(call) : nullptr;
    const auto* uf =
        (sc && sc->Stmt()) ? sc->Target()->As<sem::Function>() : nullptr;
    if (!uf) continue;
    const auto* callee = uf->Declaration();
    if (callee == s.fragFn || callCounts[callee] != 1 ||
        enclosing_fn(sc->Stmt()) != s.fragFn || stmt_in_loop(sc->Stmt()))
      continue;
    for (size_t ai = 0;
         ai < call->args.Length() && ai < callee->params.Length(); ++ai) {
      const auto* vu = sem_var_user(prog, call->args[ai]);
      if (vu && s.uvVars.count(vu->Variable()) > 0) {
        s.directEntryHelpers.insert(callee);
        if (const auto* psv = prog.Sem().Get(callee->params[ai]))
          s.uvVars.insert(psv);
      }
    }
  }
  return s;
}

struct AstScanResult {
  const ast::CallExpression* singleSampleCall = nullptr;
  const sem::Statement* singleSampleStmt = nullptr;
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
};

void scan_call_node(const tint::Program& prog, const EntryUvScope& scope,
                    const ast::CallExpression* call, WgslAnalysis& out,
                    AstScanResult& r) {
  const auto* semCall = prog.Sem().Get<sem::Call>(call);
  if (!semCall) return;
  const auto* st = semCall->Stmt();
  const auto* fn = enclosing_fn(st);
  const bool inHelper = fn && scope.syntheticHelpers.count(fn) > 0;
  if (const auto* bi = semCall->Target()->As<sem::BuiltinFn>()) {
    const auto bfn = bi->Fn();
    if (bfn == BuiltinFn::kTextureLoad || bfn == BuiltinFn::kTextureGather ||
        bfn == BuiltinFn::kTextureDimensions)
      out.hasForbiddenTextureOp = true;
    else if (bfn == BuiltinFn::kMix)
      r.hasMixCall = true;
  }
  if (!inHelper && classify_sample_call(semCall) != SampleCall::None) {
    ++out.sampleCalls;
    r.singleSampleCall = call;
    r.singleSampleStmt = st;
  }
  if (is_vec4_alpha_one(prog, call)) r.hasAnyVecOne = true;
}

void scan_early_zero_if(const tint::Program& prog, const EntryUvScope& scope,
                        const ast::IfStatement* ifs, AstScanResult& r) {
  const auto* enc = enclosing_fn(prog.Sem().Get(ifs));
  const bool inSkslEffect =
      enc && (enc->name->symbol.Name() == "_skslMain" ||
              enc->name->symbol.Name().rfind("effect_", 0) == 0);
  if (!(scope.is_entry_scope(enc) || inSkslEffect) ||
      !is_zero_threshold_cond(ifs->condition))
    return;
  const auto* s0 = first_inner_stmt(ifs->body);
  if (const auto* ret = s0 ? s0->As<ast::ReturnStatement>() : nullptr) {
    if (is_vec4_zero_ctor(prog, ret->value))
      r.earlyZeroFilter = r.earlyZeroGeneral = true;
    else if (ret->value && ret->value->Is<ast::IdentifierExpression>())
      r.earlyZeroGeneral = true;
  } else if (const auto* asgn =
                 s0 ? s0->As<ast::AssignmentStatement>() : nullptr;
             asgn && is_vec4_zero_ctor(prog, asgn->rhs)) {
    r.earlyZeroGeneral = true;
  }
}

AstScanResult scan_program_nodes(const tint::Program& prog,
                                 const EntryUvScope& scope, WgslAnalysis& out) {
  AstScanResult r;
  for (const auto* node : prog.ASTNodes().Objects()) {
    if (const auto* ma = node->As<ast::MemberAccessorExpression>()) {
      const auto* val = prog.Sem().Get(ma);
      if (const auto* sma =
              val ? val->UnwrapLoad()->As<sem::StructMemberAccess>()
                  : nullptr) {
        const std::string m = sma->Member()->Name().Name();
        if (m == "time" || m == "clip_time" || m == "frame")
          out.usesTime = true;
        if (m == "frameRect" || m == "passRect") out.usesFrameRect = true;
      }
    }
    if (const auto* id = node->As<ast::IdentifierExpression>();
        id && id->identifier->symbol.Name() == "isf_FragColor")
      r.hasIsfFragColor = true;
    if (const auto* call = node->As<ast::CallExpression>())
      scan_call_node(prog, scope, call, out, r);
    if (const auto* asgn = node->As<ast::AssignmentStatement>()) {
      if (ident_name(asgn->lhs) == "isf_FragColor") {
        r.hasIsfFragColor = true;
        if (is_vec4_alpha_one(prog, asgn->rhs)) r.isfVecOne = true;
        if (is_premul_vec4_expr(prog, asgn->rhs)) r.premulOut = true;
      } else if (const auto* lhsMa =
                     asgn->lhs->As<ast::MemberAccessorExpression>()) {
        const std::string mem = lhsMa->member->symbol.Name();
        if (ident_name(lhsMa->object) == "isf_FragColor" &&
            (mem == "w" || mem == "a")) {
          r.isfAlphaWrite = true;
          if (is_literal_one(asgn->rhs)) r.isfAlphaOne = true;
        }
        if (mem == "sk_FragColor" && is_premul_vec4_expr(prog, asgn->rhs))
          r.premulOut = true;
      }
    }
    if (const auto* ret = node->As<ast::ReturnStatement>(); ret && ret->value) {
      if (enclosing_fn(prog.Sem().Get(ret)) == scope.fragFn &&
          is_vec4_alpha_one(prog, ret->value))
        r.fragMainRetOne = true;
      if (is_premul_vec4_expr(prog, ret->value))
        r.premulReturn = r.premulOut = true;
    }
    if (const auto* ifs = node->As<ast::IfStatement>())
      scan_early_zero_if(prog, scope, ifs, r);
  }
  return r;
}

void classify_pointwise_sample(const tint::Program& prog,
                               const std::string& wgsl, const LineIndex& idx,
                               const EntryUvScope& scope,
                               const AstScanResult& scan, WgslAnalysis& out) {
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

  if (out.hasForbiddenTextureOp || out.sampleCalls != 1 ||
      !scan.singleSampleCall || stmt_in_loop(scan.singleSampleStmt))
    return;
  auto [cb, ce] = call_span(wgsl, idx, scan.singleSampleCall);
  const std::string expr = wgsl.substr(cb, ce - cb);
  if (expr == kSksl1 || expr == kSksl2) {
    out.pointwise = out.pointwiseSksl = true;
    out.sampleExpr = expr;
    return;
  }
  if (!scope.is_entry_scope(enclosing_fn(scan.singleSampleStmt)) ||
      scan.singleSampleCall->args.Length() < 3)
    return;
  const bool texIsIdent =
      scan.singleSampleCall->args[0]->Is<ast::IdentifierExpression>();
  const bool sampIsIdent =
      scan.singleSampleCall->args[1]->Is<ast::IdentifierExpression>();
  const auto* uvUser = sem_var_user(prog, scan.singleSampleCall->args[2]);
  const bool uvBound = uvUser && scope.uvVars.count(uvUser->Variable()) > 0;
  double lod = 1.0;
  const bool lodOk =
      scan.singleSampleCall->args.Length() == 3 ||
      (scan.singleSampleCall->args.Length() == 4 &&
       is_const_literal_value(scan.singleSampleCall->args[3], lod) &&
       lod == 0.0);
  if (texIsIdent && sampIsIdent && uvBound && lodOk) {
    out.pointwise = true;
    out.pointwiseSksl = false;
    out.sampleExpr = expr;
  }
}

bool collect_alpha_var_usage(const tint::Program& prog,
                             const std::string& inVar,
                             std::set<std::string>& copiedAlphaVars,
                             std::set<std::string>& rgbAliases) {
  bool writesAlpha = false;
  for (const auto* node : prog.ASTNodes().Objects()) {
    if (const auto* vd = node->As<ast::VariableDeclStatement>()) {
      const auto* init = vd->variable->initializer;
      if (const auto* ma =
              init ? init->As<ast::MemberAccessorExpression>() : nullptr) {
        const std::string m = ma->member->symbol.Name();
        if ((m == "xyz" || m == "rgb") && ident_name(ma->object) == inVar)
          rgbAliases.insert(vd->variable->name->symbol.Name());
      }
    }
    if (const auto* asgn = node->As<ast::AssignmentStatement>()) {
      std::string lhsObj, rhsObj;
      if (match_alpha_member(asgn->lhs, lhsObj)) {
        if (lhsObj == inVar) writesAlpha = true;
        if (match_alpha_member(asgn->rhs, rhsObj) && rhsObj == inVar)
          copiedAlphaVars.insert(lhsObj);
      }
    }
    if (const auto* casgn = node->As<ast::CompoundAssignmentStatement>()) {
      std::string lhsObj;
      if (match_alpha_member(casgn->lhs, lhsObj) && lhsObj == inVar)
        writesAlpha = true;
    }
  }
  return writesAlpha;
}

void scan_alpha_output_node(const tint::Program& prog,
                            const EntryUvScope& scope,
                            const std::string& inVar,
                            const std::set<std::string>& copiedAlphaVars,
                            const std::set<std::string>& rgbAliases,
                            const ast::Node* node, bool& directOut,
                            bool& vecOut, bool& pureMulOrPow,
                            bool& hasAddOrMix) {
  const ast::Expression* outExpr = nullptr;
  if (const auto* ret = node->As<ast::ReturnStatement>()) {
    if (scope.is_entry_scope(enclosing_fn(prog.Sem().Get(ret))))
      outExpr = ret->value;
  } else if (const auto* asgn = node->As<ast::AssignmentStatement>();
             asgn && ident_name(asgn->lhs) == "isf_FragColor") {
    outExpr = asgn->rhs;
  }
  if (outExpr) {
    if (const std::string n = ident_name(outExpr);
        !n.empty() && (n == inVar || copiedAlphaVars.count(n) > 0)) {
      directOut = true;
    } else if (const auto* c = outExpr->As<ast::CallExpression>();
               c && is_vec4_ctor(prog, c) && c->args.Length() >= 2) {
      std::string ao;
      if (match_alpha_member(c->args.Back(), ao) && ao == inVar) vecOut = true;
    }
  }
  if (const auto* bin = node->As<ast::BinaryExpression>()) {
    const bool usesRgb = expr_uses_ident(bin->lhs, rgbAliases) ||
                         expr_uses_ident(bin->rhs, rgbAliases);
    if (usesRgb && bin->IsMultiply()) pureMulOrPow = true;
    if (usesRgb && (bin->IsAdd() || bin->IsSubtract())) hasAddOrMix = true;
  }
  if (const auto* call = node->As<ast::CallExpression>()) {
    const auto* sc = prog.Sem().Get<sem::Call>(call);
    if (!sc) return;
    if (const auto* bi = sc->Target()->As<sem::BuiltinFn>()) {
      if (bi->Fn() == BuiltinFn::kPow && !call->args.IsEmpty() &&
          expr_uses_ident(call->args[0], rgbAliases))
        pureMulOrPow = true;
      if (bi->Fn() == BuiltinFn::kMix) hasAddOrMix = true;
    } else if (const auto* uf = sc->Target()->As<sem::Function>()) {
      const std::string fn = uf->Declaration()->name->symbol.Name();
      if (fn == "encode_srgb" || fn == "decode_srgb" || fn == "to_linear" ||
          fn == "apply_curve")
        hasAddOrMix = true;
    }
  }
}

void analyze_alpha_preservation(const tint::Program& prog,
                                const EntryUvScope& scope,
                                const AstScanResult& scan, WgslAnalysis& out) {
  if (scan.earlyZeroGeneral || scan.premulOut) {
    out.preservesZeroAlpha = out.preservesAlpha = true;
    return;
  }
  if (!scan.singleSampleStmt) return;
  std::string inVar;
  if (const auto* vd =
          scan.singleSampleStmt->Declaration()->As<ast::VariableDeclStatement>();
      vd && vd->variable->initializer == scan.singleSampleCall)
    inVar = vd->variable->name->symbol.Name();
  else if (const auto* asgn =
               scan.singleSampleStmt->Declaration()
                   ->As<ast::AssignmentStatement>();
           asgn && asgn->rhs == scan.singleSampleCall)
    inVar = ident_name(asgn->lhs);
  if (inVar.empty()) return;

  std::set<std::string> copiedAlphaVars, rgbAliases = {inVar};
  if (collect_alpha_var_usage(prog, inVar, copiedAlphaVars, rgbAliases)) return;

  bool directOut = false, vecOut = false;
  bool pureMulOrPow = false, hasAddOrMix = false;
  for (const auto* node : prog.ASTNodes().Objects())
    scan_alpha_output_node(prog, scope, inVar, copiedAlphaVars, rgbAliases,
                           node, directOut, vecOut, pureMulOrPow, hasAddOrMix);
  if (directOut || vecOut) {
    out.preservesAlpha = true;
    if (pureMulOrPow && !hasAddOrMix) out.preservesZeroAlpha = true;
  }
}

void analyze_program(const tint::Program& prog, const std::string& wgsl,
                     bool isSource, bool hasSpill, bool hasAlpha,
                     int passesCount, const std::vector<std::string>& others,
                     WgslAnalysis& out) {
  out = WgslAnalysis{};
  const LineIndex idx(wgsl);
  const EntryUvScope scope = collect_entry_uv_scope(prog);
  const AstScanResult scan = scan_program_nodes(prog, scope, out);
  out.earlyZeroFilter = scan.earlyZeroFilter;
  out.premulReturn = scan.premulReturn;

  classify_pointwise_sample(prog, wgsl, idx, scope, scan, out);
  if (out.pointwise && !hasSpill && !hasAlpha && !isSource)
    analyze_alpha_preservation(prog, scope, scan, out);

  // Opaque-alpha fill detection (`fillsAlpha`).
  bool skipFills =
      hasSpill || hasAlpha || out.preservesZeroAlpha || out.preservesAlpha;
  for (const std::string& o : others)
    if (o == "endImage" || o == "backdrop") skipFills = true;
  if (isSource) {
    out.fillsAlpha = true;
  } else if (!skipFills &&
             (scan.isfAlphaOne || (scan.isfVecOne && !scan.isfAlphaWrite) ||
              scan.fragMainRetOne ||
              (passesCount <= 1 && scan.hasMixCall && scan.hasAnyVecOne &&
               scan.hasIsfFragColor))) {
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
      if (ep.workgroup_size.has_value()) out.stepWgX = std::max(1u, ep.workgroup_size->x);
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
    const auto* gv = program.Sem().Get<sem::GlobalVariable>(var);
    if (!gv) continue;
    const auto bp = gv->Attributes().binding_point;
    const int binding = bp.has_value() ? (int)bp->binding : -1;
    const auto* unwrapped = gv->Type()->UnwrapRef();
    if (const auto* stex = unwrapped->As<ty::StorageTexture>()) {
      if (out.computeOutBinding < 0) {
        out.computeOutBinding = binding;
        out.computeOutAccess = stex->Access() == tint::core::Access::kReadWrite ? 1 : 0;
        const auto fmt = stex->TexelFormat();
        out.computeOutFormat = fmt == tint::core::TexelFormat::kRgba16Float ? 1
                             : fmt == tint::core::TexelFormat::kRgba32Float ? 2
                             : fmt == tint::core::TexelFormat::kBgra8Unorm  ? 3
                                                                            : 0;
      }
    } else if (unwrapped->Is<ty::SampledTexture>()) {
      if (out.computeInTexBinding < 0) out.computeInTexBinding = binding;
    } else if (unwrapped->Is<ty::Sampler>()) {
      if (out.computeInSamplerBinding < 0) out.computeInSamplerBinding = binding;
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kStorage) {
      out.hasStorage = true;
      if (out.computeStateBinding < 0) {
        out.computeStateBinding = binding;
        out.computeStateReadOnly = gv->Access() == tint::core::Access::kRead;
        if (const auto* arr = unwrapped->As<ty::Array>(); arr && arr->ImplicitStride() > 0)
          out.computeStateStride = arr->ImplicitStride();
        else if (const auto* st = unwrapped->As<ty::Struct>(); st && st->Size() > 0)
          out.computeStateStride = st->Size();
      }
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform &&
               out.uniformStruct.empty()) {
      const auto* st = unwrapped->As<ty::Struct>();
      if (!st) continue;
      out.computeUniformBinding = binding;
      out.uniformVar = var->name->symbol.Name();
      out.uniformStruct = st->Name().Name();
      out.uniformBytes = st->Size();
      for (const auto* m : st->Members()) {
        const auto* vec = m->Type()->As<ty::Vector>();
        const auto* scalar = vec ? vec->Type() : m->Type();
        const bool isF32 = scalar->Is<ty::F32>();
        const bool isInt = scalar->IsAnyOf<ty::I32, ty::U32>();
        if (!isF32 && !isInt) continue;
        out.fields.push_back({m->Name().Name(), m->Offset(), vec ? vec->Width() : 1u, isInt});
      }
    }
  }
}

std::set<std::string> collect_wrapped_textures(const tint::Program& prog,
                                               uint32_t wrapTexMask) {
  std::vector<std::pair<int, std::string>> sampledTex;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<sem::GlobalVariable>(var);
    if (!gv || !gv->Attributes().binding_point.has_value()) continue;
    const auto* st = gv->Type()->UnwrapRef()->As<ty::SampledTexture>();
    if (st && st->Dim() == ty::TextureDimension::k2d)
      sampledTex.emplace_back((int)gv->Attributes().binding_point->binding,
                              var->name->symbol.Name());
  }
  std::stable_sort(sampledTex.begin(), sampledTex.end(),
                   [](const auto& a, const auto& b) { return a.first < b.first; });
  std::set<std::string> names;
  for (size_t i = 0; i < sampledTex.size() && i < 32; ++i)
    if ((wrapTexMask >> i) & 1u) names.insert(sampledTex[i].second);
  return names;
}

}  // namespace

void wgsl_frame_wrap(std::string& code, uint32_t wrapTexMask) {
  if (code.find("texture_2d_array") != std::string::npos) return;
  ParsedWgsl parsed;
  if (!parse_wgsl(code, parsed)) return;
  const auto& prog = parsed.prog;
  const LineIndex idx(code);

  const ast::Variable* uniformVarNode = nullptr;
  std::string uniformVarName, uniformStructName;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<sem::GlobalVariable>(var);
    if (!gv) continue;
    const auto* t = gv->Type()->UnwrapRef();
    if (const auto* st = t->As<ty::SampledTexture>()) {
      if (st->Dim() == ty::TextureDimension::k2dArray) return;
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform && !uniformVarNode) {
      if (const auto* s = t->As<ty::Struct>()) {
        uniformVarNode = var;
        uniformVarName = var->name->symbol.Name();
        uniformStructName = s->Name().Name();
      }
    }
  }
  const std::set<std::string> wrappedTexNames =
      collect_wrapped_textures(prog, wrapTexMask);
  if (!uniformVarNode || uniformStructName.empty()) return;

  const ast::Function* fragFn = nullptr;
  const ast::Parameter *uvParam = nullptr, *posParam = nullptr;
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() != ast::PipelineStage::kFragment) continue;
    for (const auto* p : fn->params) {
      for (const auto* a : p->attributes) {
        if (is_location_zero(a)) {
          const auto* sv = prog.Sem().Get(p);
          if (const auto* vec = sv ? sv->Type()->As<ty::Vector>() : nullptr;
              vec && vec->Width() == 2)
            uvParam = p;
        } else if (is_builtin_position(a) && p->name->symbol.Name() == "frag") {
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

  const ast::Struct* uniformStructDecl = nullptr;
  bool hasResolutionField = false;
  for (const auto* td : prog.AST().TypeDecls()) {
    if (const auto* st = td->As<ast::Struct>();
        st && st->name->symbol.Name() == uniformStructName) {
      uniformStructDecl = st;
      for (const auto* m : st->members)
        if (m->name->symbol.Name() == "resolution") hasResolutionField = true;
      break;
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
  if (const size_t open = code.find('{', idx.span(fragFn->body->source.range).first);
      open != std::string::npos) {
    std::string inject = "\n    let " + uvName + " = (" + uvName + "_on - " + uniformVarName +
                         ".frameRect.xy) / " + uniformVarName + ".frameRect.zw;\n";
    if (posParam)
      inject += "    let frag = vec4f(" + uvName + " * " + uniformVarName +
                ".resolution, frag_on.zw);\n";
    edits.push_back({open + 1, open + 1, std::move(inject)});
  }
  if (const size_t open = code.find('{', idx.span(uniformStructDecl->source.range).first);
      open != std::string::npos)
    edits.push_back({open + 1, open + 1, "\n    frameRect: vec4f,"});
  {
    auto [_, ve] = global_var_span(code, idx, uniformVarNode);
    const std::string reads =
        "\nfn frame_level(t: texture_2d<f32>, s: sampler, c: vec2f, l: f32) -> "
        "vec4f { return textureSampleLevel(t, s, c * " +
        uniformVarName + ".frameRect.zw + " + uniformVarName +
        ".frameRect.xy, l); }\nfn frame_sample(t: texture_2d<f32>, s: sampler, "
        "c: vec2f) -> vec4f { return textureSample(t, s, c * " +
        uniformVarName + ".frameRect.zw + " + uniformVarName + ".frameRect.xy); }\n";
    edits.push_back({ve, ve, reads});
  }
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* call = node->As<ast::CallExpression>();
    if (!call || !call->target) continue;
    const SampleCall sc = classify_sample_call(prog.Sem().Get<sem::Call>(call));
    const bool isSample = sc == SampleCall::TextureSample;
    const bool isLevel = sc == SampleCall::TextureSampleLevel;
    if (!isSample && !isLevel) continue;
    // Skip calls with optional `offset` argument (`frame_sample`/`frame_level` take 3/4 args).
    if (call->args.Length() != (isLevel ? 4u : 3u)) continue;
    if (!wrappedTexNames.empty() &&
        wrappedTexNames.count(ident_name(call->args[0])) == 0)
      continue;
    auto [tb, te] = idx.span(call->target->source.range);
    edits.push_back({tb, te, isLevel ? "frame_level" : "frame_sample"});
  }
  code = apply_edits(code, std::move(edits));
}

bool wgsl_rebind_and_normalize(const std::string& code, WgslBindingLayout& out,
                               std::string& outCode, std::string& why) {
  out = WgslBindingLayout{};
  ParsedWgsl parsed;
  if (!parse_wgsl(code, parsed, &why)) return false;
  const auto& prog = parsed.prog;
  const LineIndex idx(code);

  enum class BindKind { Unknown, TexArray, Depth, Tex2d, Sampler, Uniform };
  struct BoundVar {
    const ast::Variable* var = nullptr;
    int origBinding = 0;
    BindKind kind = BindKind::Unknown;
    std::string typeName;
  };
  std::vector<BoundVar> vars;
  int reads = 0;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<sem::GlobalVariable>(var);
    if (!gv || !gv->Attributes().binding_point.has_value()) continue;
    BoundVar bv{var, (int)gv->Attributes().binding_point->binding, BindKind::Unknown, ""};
    const auto* t = gv->Type()->UnwrapRef();
    if (const auto* st = t->As<ty::SampledTexture>()) {
      if (st->Dim() == ty::TextureDimension::k2dArray) bv.kind = BindKind::TexArray;
      else if (st->Dim() == ty::TextureDimension::k2d) bv.kind = BindKind::Tex2d;
    } else if (const auto* dt = t->As<ty::DepthTexture>();
               dt && dt->Dim() == ty::TextureDimension::k2d) {
      bv.kind = BindKind::Depth;
    } else if (t->Is<ty::Sampler>()) {
      bv.kind = BindKind::Sampler;
    } else if (gv->AddressSpace() == tint::core::AddressSpace::kUniform) {
      bv.kind = BindKind::Uniform;
      const auto* s = t->As<ty::Struct>();
      bv.typeName = s ? s->Name().Name() : t->FriendlyName();
    } else {
      bv.typeName = t->FriendlyName();
    }
    if (bv.kind == BindKind::TexArray || bv.kind == BindKind::Depth || bv.kind == BindKind::Tex2d)
      ++reads;
    vars.push_back(std::move(bv));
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
    switch (bv.kind) {
      case BindKind::TexArray:
        out.layeredMask |= 1u << out.textureCount;
        binding = 2 * out.textureCount++;
        break;
      case BindKind::Depth:
        out.depthMask |= 1u << out.textureCount;
        binding = 2 * out.textureCount++;
        break;
      case BindKind::Tex2d:
        binding = 2 * out.textureCount++;
        break;
      case BindKind::Sampler:
        binding = 2 * out.samplerCount++ + 1;
        break;
      case BindKind::Uniform:
        binding = 2 * reads;
        ++out.uniformCount;
        out.parametersType = bv.typeName;
        break;
      case BindKind::Unknown:
        why = "the effect has a binding of a kind it cannot be given: " + bv.typeName;
        return false;
    }
  }

  std::vector<Edit> edits;
  for (size_t i = 0; i < vars.size(); ++i) {
    for (const auto* attr : vars[i].var->attributes) {
      if (attr->Is<ast::GroupAttribute>()) {
        auto [b, e] = attr_span(code, idx, attr);
        edits.push_back({b, e, "@group(0) "});
      } else if (attr->Is<ast::BindingAttribute>()) {
        auto [b, e] = attr_span(code, idx, attr);
        edits.push_back({b, e, "@binding(" + std::to_string(given[i]) + ") "});
      }
    }
  }
  bool hasAnyMain = false;
  const ast::Function* fsMainFrag = nullptr;
  const ast::Function* firstFrag = nullptr;
  for (const auto* fn : prog.AST().Functions()) {
    const std::string name = fn->name->symbol.Name();
    if (name == "main") hasAnyMain = true;
    if (fn->PipelineStage() == ast::PipelineStage::kFragment) {
      if (!firstFrag) firstFrag = fn;
      if (name == "fs_main") fsMainFrag = fn;
    }
  }
  if (!hasAnyMain) {
    const ast::Function* target = fsMainFrag ? fsMainFrag : firstFrag;
    if (target) {
      auto [b, e] = idx.span(target->name->source.range);
      edits.push_back({b, e, "main"});
    }
  }
  outCode = apply_edits(code, std::move(edits));
  return true;
}

bool wgsl_emit_fused_node(const std::string& wgsl, size_t k, bool pointwiseSksl,
                          const std::string& sampleExpr, const std::string& uniformVar,
                          const std::string& uniformStruct, uint32_t uniformBytes,
                          std::string& outBody, std::string& outStructType) {
  ParsedWgsl parsed;
  if (!parse_wgsl(wgsl, parsed)) return false;
  const auto& prog = parsed.prog;
  const LineIndex idx(wgsl);

  const ast::Function* mainFn = nullptr;
  for (const auto* fn : prog.AST().Functions()) {
    if (fn->PipelineStage() == ast::PipelineStage::kFragment &&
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
    if (const size_t semi = wgsl.find(';', e); semi != std::string::npos) e = semi + 1;
    addErase(b, e);
  }
  const sem::GlobalVariable* uniformGlobal = nullptr;
  std::set<const sem::GlobalVariable*> renameGlobals;
  for (const auto* var : prog.AST().GlobalVariables()) {
    const auto* gv = prog.Sem().Get<sem::GlobalVariable>(var);
    if (gv && gv->Attributes().binding_point.has_value()) {
      if (!uniformVar.empty() && uniformBytes > 0 && var->name->symbol.Name() == uniformVar)
        uniformGlobal = gv;
      auto [b, e] = global_var_span(wgsl, idx, var);
      addErase(b, e);
    } else if (gv) {
      renameGlobals.insert(gv);
    }
  }
  std::set<const sem::Function*> renameFuncs;
  for (const auto* fn : prog.AST().Functions()) {
    const std::string name = fn->name->symbol.Name();
    if (name == "frame_level" || name == "frame_sample" || (pointwiseSksl && fn == mainFn)) {
      auto [b, e] = func_span(wgsl, idx, fn);
      addErase(b, e);
    } else if (fn != mainFn) {
      if (const auto* sf = prog.Sem().Get(fn)) renameFuncs.insert(sf);
    }
  }
  std::set<std::string> renameTypes;
  for (const auto* td : prog.AST().TypeDecls()) {
    if (const std::string name = td->name->symbol.Name(); !name.empty()) renameTypes.insert(name);
    if (pointwiseSksl) {
      if (const auto* st = td->As<ast::Struct>()) {
        for (const auto* m : st->members) {
          for (const auto* a : m->attributes) {
            if (a->Is<ast::BuiltinAttribute>() || a->Is<ast::LocationAttribute>()) {
              auto [b, e] = attr_span(wgsl, idx, a);
              addErase(b, e);
            }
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
                  pfx + "FSIn;\n  _in.sk_FragCoord = _frag;\n  var _out: " + pfx +
                  "FSOut;\n  " + pfx + "_skslMain(_in, &_out);\n  return _out.sk_FragColor;\n}\n";
  } else {
    // Rewrite only `mainFn`'s header so the body stays in original coordinates for Tint Sem edits.
    std::string fragName = "_unused_frag", uvName = "_unused_uv";
    for (const auto* p : mainFn->params) {
      for (const auto* a : p->attributes) {
        if (is_builtin_position(a)) fragName = p->name->symbol.Name();
        if (is_location_zero(a)) uvName = p->name->symbol.Name();
      }
    }
    const size_t fb = func_span(wgsl, idx, mainFn).first;
    const size_t open = wgsl.find('{', idx.span(mainFn->body->source.range).first);
    if (open == std::string::npos || open <= fb) return false;
    edits.push_back({fb, open,
                     "fn " + pfx + "run(" + fragName + ": vec4<f32>, " + uvName +
                         ": vec2<f32>) -> vec4<f32> "});
    erasedSpans.push_back({fb, open});
  }

  bool replacedSample = false;
  for (const auto* node : prog.ASTNodes().Objects()) {
    const auto* call = node->As<ast::CallExpression>();
    if (!call || classify_sample_call(prog.Sem().Get<sem::Call>(call)) == SampleCall::None)
      continue;
    auto [cb, ce] = call_span(wgsl, idx, call);
    if (isErased(cb, ce)) continue;
    if (!sampleExpr.empty() && wgsl.substr(cb, ce - cb) != sampleExpr) continue;
    edits.push_back({cb, ce, "_m_in"});
    erasedSpans.push_back({cb, ce});
    replacedSample = true;
    break;
  }
  if (!replacedSample) return false;

  // Scope-aware Tint Sem renaming: only decls and semantically bound refs are renamed.
  const std::string fieldRef = "_m_u._n" + std::to_string(k);
  auto renameSpan = [&](const tint::Source::Range& r, std::string replacement) {
    auto [b, e] = idx.span(r);
    if (!isErased(b, e)) edits.push_back({b, e, std::move(replacement)});
  };
  for (const auto* td : prog.AST().TypeDecls())
    renameSpan(td->name->source.range, pfx + td->name->symbol.Name());
  for (const auto* fn : prog.AST().Functions()) {
    if (const auto* sf = prog.Sem().Get(fn); sf && renameFuncs.count(sf) > 0)
      renameSpan(fn->name->source.range, pfx + fn->name->symbol.Name());
  }
  for (const auto* var : prog.AST().GlobalVariables()) {
    if (const auto* gv = prog.Sem().Get<sem::GlobalVariable>(var);
        gv && renameGlobals.count(gv) > 0)
      renameSpan(var->name->source.range, pfx + var->name->symbol.Name());
  }
  for (const auto* node : prog.ASTNodes().Objects()) {
    if (const auto* id = node->As<ast::IdentifierExpression>()) {
      if (const auto* vu = sem_var_user(prog, id)) {
        const auto* gv = vu->Variable()->As<sem::GlobalVariable>();
        if (gv && gv == uniformGlobal)
          renameSpan(id->identifier->source.range, fieldRef);
        else if (gv && renameGlobals.count(gv) > 0)
          renameSpan(id->identifier->source.range, pfx + id->identifier->symbol.Name());
      } else if (prog.Sem().Get<sem::TypeExpression>(id)) {
        const std::string n = id->identifier->symbol.Name();
        if (renameTypes.count(n) > 0) renameSpan(id->identifier->source.range, pfx + n);
      }
    } else if (const auto* call = node->As<ast::CallExpression>(); call && call->target) {
      const auto* sc = prog.Sem().Get<sem::Call>(call);
      if (!sc) continue;
      if (const auto* uf = sc->Target()->As<sem::Function>();
          uf && renameFuncs.count(uf) > 0) {
        renameSpan(call->target->identifier->source.range,
                   pfx + call->target->identifier->symbol.Name());
      } else if (sc->Target()->Is<sem::ValueConstructor>()) {
        const std::string n = call->target->identifier->symbol.Name();
        if (renameTypes.count(n) > 0)
          renameSpan(call->target->identifier->source.range, pfx + n);
      }
    }
  }

  outStructType = (!uniformVar.empty() && uniformBytes > 0) ? (pfx + uniformStruct) : "";
  outBody = apply_edits(wgsl, std::move(edits));
  if (!mainWrapper.empty()) outBody += "\n" + mainWrapper;
  return true;
}

bool wgsl_analyze_shader(const std::string& wgsl, bool isSource, bool hasSpill,
                         bool hasAlpha, int passesCount,
                         const std::vector<std::string>& others, WgslAnalysis& out) {
  out = WgslAnalysis{};
  ParsedWgsl parsed;
  if (!parse_wgsl(wgsl, parsed)) return false;
  analyze_program(parsed.prog, wgsl, isSource, hasSpill, hasAlpha, passesCount, others, out);
  return true;
}

bool wgsl_reflect(const std::string& wgsl, WgslReflection& out, std::string& why) {
  return wgsl_reflect_and_analyze(wgsl, out, why, false, false, false, 0, {}, nullptr);
}

bool wgsl_reflect_and_analyze(const std::string& wgsl, WgslReflection& reflOut,
                              std::string& why, bool isSource, bool hasSpill,
                              bool hasAlpha, int passesCount,
                              const std::vector<std::string>& others,
                              WgslAnalysis* analysisOut) {
  reflOut = WgslReflection{};
  if (analysisOut) *analysisOut = WgslAnalysis{};
  ParsedWgsl parsed;
  if (!parse_wgsl(wgsl, parsed, &why)) return false;
  reflect_program(parsed.prog, reflOut);
  if (analysisOut)
    analyze_program(parsed.prog, wgsl, isSource, hasSpill, hasAlpha, passesCount, others,
                    *analysisOut);
  return true;
}

}  // namespace motolii
