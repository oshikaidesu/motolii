#ifndef MOTOLII_STAGE_EFFECTS_ANGLE_PLUGIN_H_
#define MOTOLII_STAGE_EFFECTS_ANGLE_PLUGIN_H_
// Thin FxPlugin executing standard ISF 2.0 (.fs/.vs), Shadertoy, and raw GLSL
// directly on Google ANGLE over SharedImage (zero-copy + MTLSharedEvent sync).

#include <filesystem>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "community/quickjs/script.h"
#include "gpu/angle_host.h"
#include "gpu/angle_prelude.h"
#include "stage/effects/fx_plugin.h"

namespace motolii {

struct AnglePassSlot {
  std::string target;
  std::string width_expr;
  std::string height_expr;
  bool persistent = false;
  bool float_target = false;
  std::unique_ptr<AngleRenderTarget> buf[2];
  int read_idx = 0;
};

struct AnglePluginRun {
  std::string entry, id, file, disk_path, vs_path;
  std::filesystem::file_time_type fs_stamp{};
  std::filesystem::file_time_type vs_stamp{};
  bool loaded = false;

  AnglePreparedGlsl prep;
  std::unique_ptr<AngleProgram> program;
  std::string last_error;

  bool has_image_inputs = false;
  bool reads_behind = false;
  bool reads_backdrop = false;
  bool has_end_image = false;
  bool has_persistent = false;
  bool has_audio = false;

  std::vector<AnglePassSlot> pass_slots;
  std::map<std::string, std::unique_ptr<AngleTexture>> audio_textures;
  double last_time = -1.0;

  std::string numbers_key() const {
    return id.empty() ? file : (id + ":" + file);
  }
};

std::shared_ptr<AnglePluginRun> angle_plugin_open(Stage& s,
                                                  const std::string& entry);
void angle_plugin_refresh(Stage& s, AnglePluginRun& run);
void angle_plugin_draw(const FxProcessContext& ctx, AnglePluginRun& run);

std::vector<ScriptParameter> angle_plugin_parameters(const std::string& path);
std::string angle_plugin_trouble(const std::string& path);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_ANGLE_PLUGIN_H_
