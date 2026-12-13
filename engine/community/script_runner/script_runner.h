#ifndef MOTOLII_COMMUNITY_SCRIPT_RUNNER_SCRIPT_RUNNER_H_
#define MOTOLII_COMMUNITY_SCRIPT_RUNNER_SCRIPT_RUNNER_H_

// Runs a layer JavaScript file (each(), Cavalry, p5.js, or AE expression) via QuickJS-ng.

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "community/quickjs/script.h"

namespace motolii {

class Script {
 public:
  // p5: p5.js path for sketches; film: video for createCapture/createVideo.
  explicit Script(const std::string& file, const std::string& p5 = "",
                  const std::string& film = "");
  ~Script();
  bool ok() const;
  const std::string& trouble() const;
  bool sketch() const;
  // True if the script defines per-copy each(); false for sketches and Cavalry.
  bool lays() const;
  int most();
  std::string shape();
  bool flat();
  int width();
  float density();
  int height();
  std::string said(const std::string& js);
  // Evaluates js in the script's scope even after a load error; "" on throw.
  std::string answers(const std::string& js);
  std::vector<uint8_t> bytes(const std::string& js);
  std::vector<double> numbers(const std::string& js);
  std::vector<double> paints(int frame, int had, int pic = -1);
  bool asks() const;
  void set_host_context(int layerId, double timeSec, double startSec,
                        double fps, double wide, double high, double duration,
                        double px);
  void set_host_params(const std::map<std::string, double>& numbers,
                       const std::map<std::string, std::string>& words);
  // Evaluates without __frames memoization so live scene edits appear at once.
  std::vector<double> paints_live(int frame, double timeSec);
  // Binds layerValue(id, name, t, otherwise, copy); copy = -1 for layer itself.
  using LayerReader =
      std::function<double(int layer, const std::string& name, double t,
                           double otherwise, int copy)>;
  void reads(LayerReader read);
  // Binds sampleImage() and fromWorld() for cross-layer pixel queries.
  using ImageSampler = std::function<std::array<double, 4>(
      int layer, double x, double y, double rx, double ry, bool post_effect,
      double t)>;
  using PointMapper = std::function<std::array<double, 2>(
      int layer, double x, double y, double z, double t)>;
  void reads_pictures(ImageSampler sample, PointMapper point);
  // Binds layerKeys() and layerNamed().
  using KeyReader =
      std::function<std::vector<double>(int layer, const std::string& name)>;
  using LayerFinder = std::function<int(const std::string& name)>;
  void reads_keys(KeyReader keys, LayerFinder named);
  // Binds Web Audio AnalyserNode-compatible spectrum and waveform queries.
  using SoundReader =
      std::function<std::vector<float>(int layer, bool spectrum, double t)>;
  void reads_sound(SoundReader sound);
  struct HostReads {
    std::function<std::string(int layer, const std::string& name)> word;
    // [x, y, width, height, rotate, halfX, halfY, px] (NaN when invalid).
    std::function<std::array<double, 8>(int layer, double t)> bounds;
    std::function<std::array<double, 3>(int layer, double x, double y, double z,
                                        double t)>
        to_world;
    std::function<std::array<double, 2>(double x, double y, double z, double t)>
        to_screen;
    std::function<std::vector<int>()> layers;
    std::function<std::vector<int>(int parent)> children;
    // [eye(3), look(3), up(3), fovDeg, distance, cameraId].
    std::function<std::array<double, 12>(double t)> camera;
    // [bass, lowMid, highMid, treble, rms] in 0..1; layer <= 0 mixes all.
    std::function<std::array<double, 5>(int layer, double t)> audio_bands;
    // channel: 0=mix, 1=left, 2=right.
    std::function<std::vector<float>(int layer, int channel, double t)>
        audio_channel;
    // [velocity(0..1), pitch(0..127), gate(0|1), bpm].
    std::function<std::array<double, 4>(
        int current_layer, const std::string& source, int channel, double t)>
        midi;
    struct MidiState {
      std::vector<std::pair<int, double>> notes;
      std::map<int, double> cc;
      double bend = 0.0;
    };
    std::function<MidiState(int current_layer, const std::string& source,
                            int channel, double t)>
        midi_state;
    std::function<double(int layer, const std::string& effect,
                         const std::string& param, double t)>
        effect_param;
    struct DetectPoint {
      double x = 0, y = 0, confidence = 0;
      std::string name;
    };
    struct DetectBox {
      double x = 0, y = 0, w = 0, h = 0, confidence = 0;
      std::string text;
    };
    struct DetectResult {
      std::vector<DetectPoint> points;
      std::vector<DetectBox> boxes;
      int width = 0, height = 0;
    };
    std::function<DetectResult(int layer, const std::string& task, double t)>
        vision_detect;
    // World-space [x, y, z, angleRad]; copy >= 0 targets split-text glyph.
    std::function<std::vector<std::array<double, 4>>(int layer, int count,
                                                     double offset, double t,
                                                     int copy)>
        path_sample;
    // [signedDist, inside(0|1)] (negative inside; NaN if no path).
    std::function<std::array<double, 2>(int layer, double x, double y,
                                        double t, int copy)>
        path_distance;
    std::function<std::vector<std::string>(int layer)> gltf_nodes;
    // [dx, dy, scale, rotationDeg, confidence, matches].
    std::function<std::array<double, 6>(int layer, double t, double refTime)>
        cv_track;
    struct TraceResult {
      std::vector<std::vector<std::pair<double, double>>> contours;
      std::string svgPath;
    };
    std::function<TraceResult(int layer, double threshold, double epsilon,
                              double t)>
        cv_trace;
    std::function<std::vector<std::pair<double, double>>(int layer, int cols,
                                                         int rows, double t)>
        cv_flow;
    struct SpeechWord {
      std::string text;
      double start = 0.0, end = 0.0, confidence = 0.0;
    };
    std::function<std::vector<SpeechWord>(int layer, const std::string& locale)>
        speech_transcribe;
    // [open, a, i, u, e, o, energy] in 0..1; layer <= 0 mixes all.
    std::function<std::array<double, 7>(int layer, double t)> lip_sync;
    // rowOverride >= 0 overrides the layer's data_row property.
    std::function<std::string(int layer, const std::string& file,
                              int rowOverride, double t)>
        data_json;
  };
  void reads_host(HostReads host);
  bool has_each() const;
  // True if the script defines sourceText(t, k, value).
  bool says_text() const;
  std::string text(double t, const std::map<std::string, double>& numbers,
                   const std::map<std::string, std::string>& words,
                   const std::string& typed);
  // True if the script defines textStyles(t, k, value).
  bool says_styles() const;
  std::string text_styles(double t, const std::map<std::string, double>& numbers,
                          const std::map<std::string, std::string>& words,
                          const std::string& typed);
  std::vector<int> lines() const;
  // unit: stage units per pixel; before: prior poses passed as each()'s 5th arg.
  std::vector<ScriptCopy> copies(
      int n, double t, const std::map<std::string, double>& numbers,
      const std::map<std::string, std::string>& words, double unit,
      const std::vector<ScriptCopy>& before = {});

 private:
  void parameters(const std::map<std::string, double>& numbers,
                  const std::map<std::string, std::string>& words);
  ScriptCopy ask(int i, int n, double t, const ScriptCopy& at);

  struct Own;
  std::unique_ptr<Own> own;
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_SCRIPT_RUNNER_SCRIPT_RUNNER_H_
