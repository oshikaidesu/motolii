#ifndef MOTOLII_DOCUMENT_SCRIPTS_SCRIPT_READS_H_
#define MOTOLII_DOCUMENT_SCRIPTS_SCRIPT_READS_H_

// What the JavaScript on a layer may read of the rest of the project.
// Expressions normally use the concise JS host API (host_prelude.js: `stage`,
// `layer()`, `audio`, `midi`) or After Effects syntax (`thisComp`, `thisLayer`,
// `effect`, `sourceRectAtTime`, `loopOut`); both delegate to these native
// callbacks registered on `Script` (community/script_runner/script_runner.h):
//   - layerValue(id, name, t, otherwise, copy): any numeric property of any
//     layer (or stage `0`), with relation & copy-center support for the 8
//     relation properties and cycle guard (depth < 4).
//   - layerKeys(id, name), layerNamed(name), layerWord(id, name).
//   - layerBounds(id, t), toWorld(id, point, t), fromWorld(id, point, t),
//     toScreen(point, t), sampleImage(id, point, radius, postEffect, t).
//   - layers(), layerChildren(id), cameraInfo(t), layerEffect(id, fx, param,
//   t).
//   - getByteFrequencyData / getFloatFrequencyData / getFloatTimeDomainData /
//     audioBands(id, t): single layer (`id > 0`) or mixed stage audio (`id <=
//     0`).
//   - midiInfo(layerId, source, channel, t): velocity, pitch, gate, bpm.

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>

#include <cstddef>
#include <string>
#include <vector>

#include "stage/canvas/path_operations.h"

namespace motolii {

struct Doc;
class Script;

// Post-physics rigid-body telemetry snapshot (mirrors bodies.h).
struct DocEvalBodyTelemetry {
  bool valid = false;
  double x = 0, y = 0, z = 0;
  double rotate = 0, rotate_x = 0, rotate_y = 0;
  double vx = 0, vy = 0, vz = 0;
  double omega = 0;
  double impact = 0;
  double contact_x = 0, contact_y = 0;
};

// Camera viewpoint snapshot (mirrors camera.h).
struct DocEvalViewCamera {
  filament::math::double3 look{0.0}, eye{0.0}, up{0.0};
  double far = 1.0, fov = 0.0;
};

// One-way callback table breaking the circular dependency between
// `document/scripts/*` and higher-level `document/evaluate/*` modules.
// Registered once by `document/evaluate/evaluate.cpp`.
struct DocEvalHost {
  // place.h
  filament::math::mat4 (*place)(Doc& d, int layer, double now, int deeper,
                                int copy, bool member) = nullptr;
  double (*stage_pixel)(Doc& d, int layer, double at) = nullptr;

  // relations.h
  double (*literal)(Doc& d, int layer, const char* literal, double at,
                    double otherwise) = nullptr;
  const std::string& (*literal_word)(Doc& d, int layer,
                                     const char* literal) = nullptr;
  double (*letter_middle)(Doc& d, int layer, int copy) = nullptr;
  double (*line_middle)(Doc& d, int layer, int copy) = nullptr;
  const char* const* relate_names = nullptr;
  size_t relate_name_count = 0;

  // shown.h
  bool (*half)(Doc& d, int layer, filament::math::float2* half,
               float* deep) = nullptr;
  std::vector<int> (*layers)(Doc& d) = nullptr;
  bool (*frame)(Doc& d, int layer, double now, double* frame) = nullptr;
  filament::math::double2 (*seen)(Doc& d, filament::math::double3 p) = nullptr;
  bool (*visible)(Doc& d, int layer, double at) = nullptr;

  // bodies.h
  DocEvalBodyTelemetry (*body_telemetry)(Doc& d, int layer, int copy,
                                         double said) = nullptr;

  // camera.h
  DocEvalViewCamera (*view_camera)(Doc& d, int camera, double now) = nullptr;

  // evaluate_shape.h
  PathDeform (*path_deform)(Doc& d, int layer, double at,
                            filament::math::float3* trimOut) = nullptr;

  // fx_list.h
  std::vector<std::string> (*fx_list)(Doc& d, int layer, bool off) = nullptr;
  std::vector<std::string> (*fx_entries)(Doc& d, int layer, bool off) = nullptr;
  std::vector<std::string> (*fx_expand)(
      const std::vector<std::string>& list) = nullptr;
  std::string (*fx_values_id)(Doc& d, const std::string& entry) = nullptr;
  bool (*vism_pack_is)(const std::string& file) = nullptr;
  bool (*vism_pack_info)(const std::string& file, std::string* name,
                         std::string* about) = nullptr;
};

void doc_set_eval_host(const DocEvalHost& host);
const DocEvalHost& doc_eval_host();

// Shared DocEvalHost convenience lookups used across scripts & expressions.
bool doc_eval_half(Doc& d, int layer, filament::math::float2* half);
double doc_eval_stage_pixel(Doc& d, int layer, double at);

// Makes `run` ask the project `d` for layerValue, sampleImage, fromWorld and
// the three that read sound.
// `d` must outlive the calls of `run`, which are made on the thread that holds
// it.
void doc_script_reads(Doc& d, Script& run);

// Evaluates a cached on-device Vision or planar tracking metric for `signals`:
// `face_x`, `face_y`, `face_w`, `hand_x`, `hand_y`, `saliency_x`, `saliency_y`,
// `track_dx`, `track_dy`, `track_scale`, `track_rot`.
double doc_vision_metric(Doc& d, int target, const std::string& metric,
                         double at);

// Samples `source_layer` across [from_sec, to_sec] (or the layer's span when
// to_sec <= from_sec) using `mode` ("planar", "face", "hand", "saliency") and
// bakes keyframes onto a new Null layer in a single undo step.
int doc_track_bake(Doc& d, int source_layer, const std::string& mode,
                   double from_sec = 0.0, double to_sec = 0.0);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SCRIPTS_SCRIPT_READS_H_
