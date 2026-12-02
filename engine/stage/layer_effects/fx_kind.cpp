// Single source of truth for classifying effect and script entries.
#include "stage/layer_effects/fx_kind.h"

#include <cctype>
#include <filesystem>
#include <system_error>

#include "community/after_effects_plugin/ae_plugin.h"
#include "community/aviutl/aviutl.h"
#include "community/isf/isf.h"
#include "community/quickjs/tgpu_compile.h"
#include "community/three/solid_three.h"
#include "community/vision/vision_fx.h"
#include "community/worker/worker_fx.h"
#include "stage/effects/angle_plugin.h"
#include "stage/layer_effects/layer_fx.h"

namespace motolii {

namespace {
std::string lower_ext(const std::string& path) {
  std::string ext = std::filesystem::path(path).extension().generic_string();
  for (char& c : ext) c = (char)std::tolower((unsigned char)c);
  return ext;
}
}  // namespace

FxKind fx_kind(const std::string& entry) {
  if (entry.empty() || entry == "none") return FxKind::None;
  const std::string path = fx_entry_path(entry);
  if (path.empty() || path == "none") return FxKind::None;
  if (worker_fx_is(path)) return FxKind::Worker;
  if (vision_fx_is(path)) return FxKind::Vision;
  if (ae_plugin_is(path)) return FxKind::AePlugin;
  if (aviutl_is(path)) return FxKind::AviUtl;
  if (tgpu_is(path)) return FxKind::TypeGpu;
  if (isf_is(path)) return FxKind::Isf;
  if (solid_is(path)) return FxKind::Solid;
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
  switch (fx_kind(path)) {
    case FxKind::AviUtl:
      return aviutl_path(path);
    case FxKind::AePlugin:
      return path;
    default:
      return fx_source(path);
  }
}

bool fx_exists(const std::string& entry) {
  std::error_code ec;
  const std::string p = fx_disk_path(entry);
  if (p.empty()) return false;
  if (fx_kind(entry) == FxKind::AePlugin) return std::filesystem::exists(p, ec);
  return std::filesystem::is_regular_file(p, ec);
}

std::string fx_runtime_title(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  switch (fx_kind(path)) {
    case FxKind::AePlugin:
      return ae_plugin_title(path);
    case FxKind::Vision:
      return vision_fx_title(path);
    case FxKind::Worker:
      return worker_fx_title(path);
    default:
      return "";
  }
}

bool fx_runtime_parameters(const std::string& entry,
                           std::vector<ScriptParameter>& out) {
  const std::string path = fx_entry_path(entry);
  switch (fx_kind(path)) {
    case FxKind::AePlugin:
      out = ae_plugin_parameters(path);
      return true;
    case FxKind::Vision:
      out = vision_fx_parameters(path);
      return true;
    case FxKind::Worker:
      out = worker_fx_parameters(path);
      return true;
    case FxKind::Isf: {
      auto p = angle_plugin_parameters(path);
      if (!p.empty()) {
        out = std::move(p);
        return true;
      }
      return false;
    }
    default:
      return false;
  }
}

std::string fx_trouble_message(const std::string& entry) {
  const std::string path = fx_entry_path(entry);
  const std::string awhy = angle_plugin_trouble(path);
  if (!awhy.empty()) return awhy;
  const std::string why = isf_trouble(path);
  if (!why.empty()) return why;
  return "";
}

}  // namespace motolii
