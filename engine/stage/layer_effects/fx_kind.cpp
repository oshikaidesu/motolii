// Single source of truth for classifying effect and script entries.
#include "stage/layer_effects/fx_kind.h"

#include <filesystem>
#include <limits>
#include <system_error>

#include "base/text_util.h"
#include "community/isf/isf.h"
#include "community/quickjs/tgpu_compile.h"
#include "stage/effects/angle_plugin.h"
#include "stage/effects/fx_runtime.h"
#include "stage/layer_effects/layer_fx.h"

namespace motolii {

FxKind fx_kind(const std::string& entry) {
  if (entry.empty() || entry == "none") return FxKind::None;
  const std::string path = fx_entry_path(entry);
  if (path.empty() || path == "none") return FxKind::None;
  if (const FxRuntimeProvider* rt = find_fx_runtime(
          path, kFxRuntimePreShaderPriority, std::numeric_limits<int>::max())) {
    return rt->kind();
  }
  if (tgpu_is(path)) return FxKind::TypeGpu;
  if (isf_is(path)) return FxKind::Isf;
  if (const FxRuntimeProvider* rt = find_fx_runtime(
          path, std::numeric_limits<int>::min(),
          kFxRuntimePreShaderPriority - 1)) {
    return rt->kind();
  }
  if (points_is(path)) return FxKind::Points;
  const std::string ext = lower_ext(path);
  if (ext == ".wgsl") return FxKind::Wgsl;
  if (ext == ".mjs") return FxKind::Splat;
  if (ext == ".am") return FxKind::AbsentMotion;
  if (ext == ".json" || ext == ".lot") return FxKind::Json;
  if (ext == ".mat") return FxKind::Material;
  return FxKind::Script;
}

std::string fx_disk_path(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  if (const FxRuntimeProvider* rt = find_fx_runtime(fx_kind(path)))
    return rt->diskPath(path);
  return fx_source(path);
}

bool fx_exists(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  if (const FxRuntimeProvider* rt = find_fx_runtime(fx_kind(path)))
    return rt->exists(path);
  std::error_code ec;
  const std::string p = fx_disk_path(entry);
  if (p.empty()) return false;
  return std::filesystem::is_regular_file(p, ec);
}

std::string fx_runtime_title(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  if (const FxRuntimeProvider* rt = find_fx_runtime(fx_kind(path)))
    return rt->title(path);
  return "";
}

bool fx_runtime_parameters(const std::string& entry,
                           std::vector<ScriptParameter>& out) {
  const std::string path = fx_entry_path(entry);
  const FxKind kind = fx_kind(path);
  if (kind == FxKind::Isf) {
    out = angle_plugin_parameters(path);
    return true;
  }
  if (const FxRuntimeProvider* rt = find_fx_runtime(kind))
    return rt->parameters(path, out);
  return false;
}

std::string fx_trouble_message(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  if (const FxRuntimeProvider* rt = find_fx_runtime(fx_kind(path))) {
    const std::string rwhy = rt->troubleMessage(path);
    if (!rwhy.empty()) return rwhy;
  }
  const std::string awhy = angle_plugin_trouble(path);
  if (!awhy.empty()) return awhy;
  const std::string why = isf_trouble(path);
  if (!why.empty()) return why;
  return "";
}

}  // namespace motolii
