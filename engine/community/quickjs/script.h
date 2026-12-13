#ifndef MOTOLII_COMMUNITY_QUICKJS_SCRIPT_H_
#define MOTOLII_COMMUNITY_QUICKJS_SCRIPT_H_

// Shared script parameter/copy types, header parser, shelf resolver, and anime.js easing.

#include <iosfwd>
#include <limits>
#include <string>
#include <vector>

namespace motolii {

struct ScriptParameter {
  // kind: track, check, select, sound, or picture.
  std::string name, label, kind;
  double low = 0, high = 1, usual = 0, step = 0;
  // Space-separated select options, or "fft|wave <count>" for sound.
  std::string words;
  std::string group;
  struct Turned {
    std::string name;
    double low, high;
  };
  std::vector<Turned> turns;
  std::string by;
  // Original CSS unit for writing slider changes back to CSS pens.
  std::string unit;
};

// colour < 0 keeps solid color; matrix is column-major about copy center.
struct ScriptCopy {
  double x = 0, y = 0, z = 0, size = 1, rotate = 0, rotate_x = 0, rotate_y = 0,
         opacity = 1, scale_x = 1, scale_y = 1, scale_z = 1, colour = -1;
  double matrix[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
  // Jolt rigid-body props (mass < 0: not a body).
  double mass = -1, gravity_factor = kNotSaid, restitution = kNotSaid,
         friction = kNotSaid, force_x = 0, force_y = 0, force_z = 0;
  double impulse_x = 0, impulse_y = 0, impulse_z = 0;
  double torque_x = 0, torque_y = 0, torque_z = 0;
  double vel_x = kNotSaid, vel_y = kNotSaid, vel_z = kNotSaid;
  double inherit_vel = kNotSaid;
  double linear_damping = kNotSaid, angular_damping = kNotSaid;
  int physics_shape = 0;  // 0=box, 1=sphere, 2=capsule
  bool physics_3d = false;
  static constexpr double kNotSaid = std::numeric_limits<double>::quiet_NaN();
};

// Optional 6-hex-digit prefix ("a1b2c3:file") separates duplicate effect instances.
std::string fx_entry_id(const std::string& entry);
std::string fx_entry_path(const std::string& entry);

// Resolves moved shelf paths (engine/effects/ -> shelves/effects/) by filename.
std::string script_shelf_file(const std::string& file);
// Splits space-separated paths while preserving spaces inside known-extension paths.
std::vector<std::string> script_files(const std::string& word);

inline bool script_is_sketch(const std::string& src) {
  return src.find("function each") == std::string::npos &&
         (src.find("function draw") != std::string::npos ||
          src.find("function relate") != std::string::npos ||
          src.find("function setup") != std::string::npos ||
          src.find("createCanvas") != std::string::npos);
}
// Wraps sketch draw calls in __at(line, name) so each drawing line becomes one parameter.
struct SketchLine {
  int line;
  std::string what;
};
std::string sketch_marked(const std::string& src,
                          std::vector<SketchLine>* lines);
std::vector<ScriptParameter> script_header_parameters(std::istream& from);
// Applies first.tsv default overrides beside file without modifying the source file.
void script_first(const std::string& file,
                  std::vector<ScriptParameter>& parameters);

// Evaluates an anime.js easing expression at u in [0, 1]; returns u on error.
double anime_ease(const std::string& bundle, const std::string& said, double u,
                  std::string* trouble);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_QUICKJS_SCRIPT_H_
