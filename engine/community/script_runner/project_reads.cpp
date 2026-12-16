// project_reads.h: the native functions a script reads the project with.
#include "community/script_runner/project_reads.h"
#include "media/midi/live_input.h"

#include <algorithm>
#include <array>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace motolii {

namespace {

int safe_int(double v, int fallback = 0) {
  return std::isfinite(v) && v >= (double)INT_MIN && v <= (double)INT_MAX
             ? (int)v
             : fallback;
}

// Each native is handed, in `data`, the address of what answers it.
JSValue layer_value(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                    JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* reads = (const Script::LayerReader*)at;
  double layer = 0, t = 0, otherwise = 0, copy = -1;
  const char* name = argc >= 3 ? JS_ToCString(cx, a[1]) : nullptr;
  if (argc >= 3) JS_ToFloat64(cx, &layer, a[0]), JS_ToFloat64(cx, &t, a[2]);
  if (argc >= 4) JS_ToFloat64(cx, &otherwise, a[3]);
  if (argc >= 5) JS_ToFloat64(cx, &copy, a[4]);
  const double v = reads && name && *reads
                       ? (*reads)(safe_int(layer), name, t, otherwise,
                                  safe_int(copy, -1))
                       : std::nan("");
  if (name) JS_FreeCString(cx, name);
  return JS_NewFloat64(cx, v);
}

JSValue layer_keys(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                   JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* reads = (const Script::KeyReader*)at;
  double layer = 0;
  const char* name = argc >= 2 ? JS_ToCString(cx, a[1]) : nullptr;
  if (argc >= 2) JS_ToFloat64(cx, &layer, a[0]);
  const std::vector<double> keys =
      reads && name && *reads ? (*reads)(safe_int(layer), name)
                              : std::vector<double>{};
  if (name) JS_FreeCString(cx, name);
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < keys.size(); ++i)
    JS_SetPropertyUint32(cx, out, (uint32_t)i, JS_NewFloat64(cx, keys[i]));
  return out;
}

JSValue layer_named(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                    JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* finds = (const Script::LayerFinder*)at;
  const char* name = argc >= 1 ? JS_ToCString(cx, a[0]) : nullptr;
  const int layer = finds && name && *finds ? (*finds)(name) : 0;
  if (name) JS_FreeCString(cx, name);
  return JS_NewInt32(cx, layer);
}

// Reads up to `n` numbers of a JavaScript array into `to`; a single number is
// taken for each of them. What is not a number leaves `to` as it came.
void numbers_of(JSContext* cx, JSValueConst from, double* to, int n) {
  if (JS_IsNumber(from)) {
    double all = 0;
    JS_ToFloat64(cx, &all, from);
    std::fill(to, to + n, all);
  }
  if (!JS_IsObject(from)) return;
  for (int i = 0; i < n; ++i) {
    JSValue v = JS_GetPropertyUint32(cx, from, (uint32_t)i);
    if (JS_IsNumber(v)) JS_ToFloat64(cx, &to[i], v);
    JS_FreeValue(cx, v);
  }
}
template <size_t N>
JSValue array_of(JSContext* cx, const std::array<double, N>& all) {
  JSValue out = JS_NewArray(cx);
  for (uint32_t i = 0; i < N; ++i)
    JS_SetPropertyUint32(cx, out, i, JS_NewFloat64(cx, all[i]));
  return out;
}
JSValue sample_image(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                     int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* sample = (const Script::ImageSampler*)at;
  // The defaults are After Effects': a radius of half a pixel, after effects.
  double layer = 0, point[2] = {0, 0}, radius[2] = {0.5, 0.5}, t = 0;
  bool post_effect = true;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) numbers_of(cx, a[1], point, 2);
  if (argc >= 3) numbers_of(cx, a[2], radius, 2);
  if (argc >= 4 && !JS_IsUndefined(a[3])) post_effect = JS_ToBool(cx, a[3]) > 0;
  if (argc >= 5) JS_ToFloat64(cx, &t, a[4]);
  return array_of(cx, sample && *sample
                          ? (*sample)(safe_int(layer), point[0], point[1],
                                      radius[0], radius[1], post_effect, t)
                          : std::array<double, 4>{0, 0, 0, 0});
}
JSValue from_world(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                   JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* point = (const Script::PointMapper*)at;
  double layer = 0, p[3] = {0, 0, 0}, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) numbers_of(cx, a[1], p, 3);
  if (argc >= 3) JS_ToFloat64(cx, &t, a[2]);
  return array_of(cx, point && *point
                          ? (*point)(safe_int(layer), p[0], p[1], p[2], t)
                          : std::array<double, 2>{std::nan(""), std::nan("")});
}

// getByteFrequencyData (`what` 0), getFloatTimeDomainData (1) and
// getFloatFrequencyData (2): fills the typed array a[1] as the Web's
// AnalyserNode does. An array shorter than what there is takes its first part;
// a longer one keeps the rest of what it held (W3C Web Audio API,
// section 1.8.4). What is not the kind of array the method takes is a
// TypeError, as on the Web.
JSValue sound_data(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                   int what, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* sound = (const Script::SoundReader*)at;
  double layer = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 3) JS_ToFloat64(cx, &t, a[2]);
  size_t from = 0, bytes = 0, each = 0, all = 0;
  JSValue held = argc >= 2
                     ? JS_GetTypedArrayBuffer(cx, a[1], &from, &bytes, &each)
                     : JS_ThrowTypeError(cx, "an array is needed");
  if (JS_IsException(held)) return held;
  uint8_t* to = JS_GetArrayBuffer(cx, &all, held);
  const int kind = JS_GetTypedArrayType(a[1]);
  if (!to || each == 0 || from > all || bytes > all - from ||
      kind != (what ? JS_TYPED_ARRAY_FLOAT32 : JS_TYPED_ARRAY_UINT8)) {
    JS_FreeValue(cx, held);
    return JS_ThrowTypeError(
        cx, what ? "a Float32Array is needed" : "a Uint8Array is needed");
  }
  const std::vector<float> v = sound && *sound
                                   ? (*sound)(safe_int(layer), what != 1, t)
                                   : std::vector<float>();
  const size_t n = std::min(bytes / each, v.size());
  if (what) {
    if (n > 0) std::memcpy(to + from, v.data(), n * sizeof(float));
  } else {
    // 1.8.6: the byte is 255 / (maxDecibels - minDecibels) x (dB - minDecibels)
    // cut to 0..255, with the -100 and -30 an AnalyserNode starts with.
    for (size_t i = 0; i < n; ++i) {
      const double byte = std::floor(255.0 / 70.0 * ((double)v[i] + 100.0));
      to[from + i] = (uint8_t)(byte > 0.0 ? std::min(byte, 255.0) : 0.0);
    }
  }
  // No sound: silence, as an AnalyserNode nothing is connected to gives it:
  // no samples, bytes of 0, and minus infinity decibels.
  if (v.empty()) {
    std::memset(to + from, 0, bytes);
    if (what == 2)
      for (size_t i = 0; i < bytes / each; ++i) {
        const float none = -INFINITY;
        std::memcpy(to + from + i * sizeof(float), &none, sizeof(float));
      }
  }
  JS_FreeValue(cx, held);
  return JS_UNDEFINED;
}

JSValue layer_word(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                   JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0;
  const char* name = argc >= 2 ? JS_ToCString(cx, a[1]) : nullptr;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  const std::string s =
      host && name && host->word ? host->word(safe_int(layer), name)
                                 : std::string{};
  if (name) JS_FreeCString(cx, name);
  return JS_NewStringLen(cx, s.data(), s.size());
}

JSValue layer_bounds(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                     int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &t, a[1]);
  if (!host || !host->bounds) return JS_NULL;
  const std::array<double, 8> b = host->bounds(safe_int(layer), t);
  if (std::isnan(b[2]) || std::isnan(b[3])) return JS_NULL;
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "x", JS_NewFloat64(cx, b[0]));
  JS_SetPropertyStr(cx, out, "y", JS_NewFloat64(cx, b[1]));
  JS_SetPropertyStr(cx, out, "width", JS_NewFloat64(cx, b[2]));
  JS_SetPropertyStr(cx, out, "height", JS_NewFloat64(cx, b[3]));
  JS_SetPropertyStr(cx, out, "left", JS_NewFloat64(cx, b[0] - b[2] * 0.5));
  JS_SetPropertyStr(cx, out, "top", JS_NewFloat64(cx, b[1] - b[3] * 0.5));
  JS_SetPropertyStr(cx, out, "rotate", JS_NewFloat64(cx, b[4]));
  JS_SetPropertyStr(cx, out, "halfX", JS_NewFloat64(cx, b[5]));
  JS_SetPropertyStr(cx, out, "halfY", JS_NewFloat64(cx, b[6]));
  JS_SetPropertyStr(cx, out, "px", JS_NewFloat64(cx, b[7]));
  return out;
}

JSValue to_world(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                 JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, p[3] = {0, 0, 0}, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) numbers_of(cx, a[1], p, 3);
  if (argc >= 3) JS_ToFloat64(cx, &t, a[2]);
  return array_of(cx, host && host->to_world
                          ? host->to_world(safe_int(layer), p[0], p[1], p[2], t)
                          : std::array<double, 3>{std::nan(""), std::nan(""),
                                                  std::nan("")});
}

JSValue to_screen(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                  JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double p[3] = {0, 0, 0}, t = 0;
  if (argc >= 1) numbers_of(cx, a[0], p, 3);
  if (argc >= 2) JS_ToFloat64(cx, &t, a[1]);
  return array_of(cx, host && host->to_screen
                          ? host->to_screen(p[0], p[1], p[2], t)
                          : std::array<double, 2>{std::nan(""), std::nan("")});
}

JSValue int_array(JSContext* cx, const std::vector<int>& items) {
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < items.size(); ++i)
    JS_SetPropertyUint32(cx, out, (uint32_t)i, JS_NewInt32(cx, items[i]));
  return out;
}

JSValue all_layers(JSContext* cx, JSValueConst, int, JSValueConst*, int,
                   JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  return int_array(cx,
                   host && host->layers ? host->layers() : std::vector<int>{});
}

JSValue layer_children(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                       int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double parent = 0;
  if (argc >= 1) JS_ToFloat64(cx, &parent, a[0]);
  return int_array(cx, host && host->children
                           ? host->children(safe_int(parent))
                           : std::vector<int>{});
}

JSValue camera_info(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                    JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &t, a[0]);
  const std::array<double, 12> c =
      host && host->camera
          ? host->camera(t)
          : std::array<double, 12>{0, 0, 6, 0, 0, 0, 0, 1, 0, 30, 1, 0};
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "eye", array_of<3>(cx, {c[0], c[1], c[2]}));
  JS_SetPropertyStr(cx, out, "look", array_of<3>(cx, {c[3], c[4], c[5]}));
  JS_SetPropertyStr(cx, out, "up", array_of<3>(cx, {c[6], c[7], c[8]}));
  JS_SetPropertyStr(cx, out, "fov", JS_NewFloat64(cx, c[9]));
  JS_SetPropertyStr(cx, out, "distance", JS_NewFloat64(cx, c[10]));
  JS_SetPropertyStr(cx, out, "id", JS_NewInt32(cx, safe_int(c[11])));
  return out;
}

JSValue audio_bands(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                    JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &t, a[1]);
  return array_of<5>(cx, host && host->audio_bands
                             ? host->audio_bands(safe_int(layer), t)
                             : std::array<double, 5>{0, 0, 0, 0, 0});
}

JSValue audio_channel(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                      int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, ch = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &ch, a[1]);
  if (argc >= 4) JS_ToFloat64(cx, &t, a[3]);
  if (argc < 3) return JS_UNDEFINED;
  size_t from = 0, bytes = 0, each = 0, size = 0;
  JSValue buf = JS_GetTypedArrayBuffer(cx, a[2], &from, &bytes, &each);
  if (JS_IsException(buf)) {
    JS_FreeValue(cx, JS_GetException(cx));
    return JS_UNDEFINED;
  }
  uint8_t* to = JS_GetArrayBuffer(cx, &size, buf);
  if (!to || each != sizeof(float) || from > size || bytes > size - from) {
    JS_FreeValue(cx, buf);
    return JS_UNDEFINED;
  }
  const std::vector<float> v =
      host && host->audio_channel
          ? host->audio_channel(safe_int(layer), safe_int(ch), t)
          : std::vector<float>{};
  const size_t n = std::min(bytes / sizeof(float), v.size());
  if (n > 0) std::memcpy(to + from, v.data(), n * sizeof(float));
  if (n * sizeof(float) < bytes)
    std::memset(to + from + n * sizeof(float), 0, bytes - n * sizeof(float));
  JS_FreeValue(cx, buf);
  return JS_UNDEFINED;
}

JSValue midi_info(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                  JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double current_layer = 0, channel = -1, t = 0;
  const char* src = nullptr;
  if (argc >= 1) JS_ToFloat64(cx, &current_layer, a[0]);
  if (argc >= 2 && !JS_IsUndefined(a[1]) && !JS_IsNull(a[1]))
    src = JS_ToCString(cx, a[1]);
  if (argc >= 3 && !JS_IsUndefined(a[2])) JS_ToFloat64(cx, &channel, a[2]);
  if (argc >= 4) JS_ToFloat64(cx, &t, a[3]);
  const std::string srcStr = src ? src : "";
  if (src) JS_FreeCString(cx, src);
  const std::array<double, 4> m =
      host && host->midi
          ? host->midi(safe_int(current_layer), srcStr, safe_int(channel, -1), t)
          : std::array<double, 4>{0, 0, 0, 120};
  const Script::HostReads::MidiState st =
      host && host->midi_state
          ? host->midi_state(safe_int(current_layer), srcStr,
                             safe_int(channel, -1), t)
          : Script::HostReads::MidiState{};
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "vel", JS_NewFloat64(cx, m[0]));
  JS_SetPropertyStr(cx, out, "pitch", JS_NewFloat64(cx, m[1]));
  JS_SetPropertyStr(cx, out, "gate", JS_NewFloat64(cx, m[2]));
  JS_SetPropertyStr(cx, out, "bpm", JS_NewFloat64(cx, m[3]));
  JS_SetPropertyStr(cx, out, "bend", JS_NewFloat64(cx, st.bend));
  JSValue notes = JS_NewArray(cx);
  for (size_t i = 0; i < st.notes.size(); ++i) {
    JSValue one = JS_NewObject(cx);
    JS_SetPropertyStr(cx, one, "pitch", JS_NewInt32(cx, st.notes[i].first));
    JS_SetPropertyStr(cx, one, "vel", JS_NewFloat64(cx, st.notes[i].second));
    JS_SetPropertyUint32(cx, notes, (uint32_t)i, one);
  }
  JS_SetPropertyStr(cx, out, "notes", notes);
  JSValue ccObj = JS_NewObject(cx);
  for (const auto& [num, val] : st.cc)
    JS_SetPropertyUint32(cx, ccObj, (uint32_t)num, JS_NewFloat64(cx, val));
  JS_SetPropertyStr(cx, out, "ccMap", ccObj);
  return out;
}

JSValue layer_effect(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                     int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  const char* effect = argc >= 2 ? JS_ToCString(cx, a[1]) : nullptr;
  const char* param = argc >= 3 ? JS_ToCString(cx, a[2]) : nullptr;
  if (argc >= 4) JS_ToFloat64(cx, &t, a[3]);
  const double v = host && effect && param && host->effect_param
                       ? host->effect_param(safe_int(layer), effect, param, t)
                       : std::nan("");
  if (effect) JS_FreeCString(cx, effect);
  if (param) JS_FreeCString(cx, param);
  return JS_NewFloat64(cx, v);
}

JSValue layer_detect(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                     int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  const char* task = argc >= 2 ? JS_ToCString(cx, a[1]) : nullptr;
  if (argc >= 3) JS_ToFloat64(cx, &t, a[2]);
  const Script::HostReads::DetectResult res =
      host && host->vision_detect
          ? host->vision_detect(safe_int(layer), task ? task : "face", t)
          : Script::HostReads::DetectResult{};
  if (task) JS_FreeCString(cx, task);
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "width", JS_NewInt32(cx, res.width));
  JS_SetPropertyStr(cx, out, "height", JS_NewInt32(cx, res.height));
  JSValue pts = JS_NewArray(cx);
  for (size_t i = 0; i < res.points.size(); ++i) {
    const auto& p = res.points[i];
    JSValue one = JS_NewObject(cx);
    JS_SetPropertyStr(cx, one, "x", JS_NewFloat64(cx, p.x));
    JS_SetPropertyStr(cx, one, "y", JS_NewFloat64(cx, p.y));
    JS_SetPropertyStr(cx, one, "px", JS_NewFloat64(cx, p.x * res.width));
    JS_SetPropertyStr(cx, one, "py", JS_NewFloat64(cx, p.y * res.height));
    JS_SetPropertyStr(cx, one, "confidence", JS_NewFloat64(cx, p.confidence));
    JS_SetPropertyStr(cx, one, "name",
                      JS_NewStringLen(cx, p.name.data(), p.name.size()));
    JS_SetPropertyUint32(cx, pts, (uint32_t)i, one);
  }
  JS_SetPropertyStr(cx, out, "points", pts);
  JSValue boxes = JS_NewArray(cx);
  for (size_t i = 0; i < res.boxes.size(); ++i) {
    const auto& b = res.boxes[i];
    JSValue one = JS_NewObject(cx);
    JS_SetPropertyStr(cx, one, "x", JS_NewFloat64(cx, b.x));
    JS_SetPropertyStr(cx, one, "y", JS_NewFloat64(cx, b.y));
    JS_SetPropertyStr(cx, one, "w", JS_NewFloat64(cx, b.w));
    JS_SetPropertyStr(cx, one, "h", JS_NewFloat64(cx, b.h));
    JS_SetPropertyStr(cx, one, "cx", JS_NewFloat64(cx, b.x + 0.5 * b.w));
    JS_SetPropertyStr(cx, one, "cy", JS_NewFloat64(cx, b.y + 0.5 * b.h));
    JS_SetPropertyStr(cx, one, "confidence", JS_NewFloat64(cx, b.confidence));
    JS_SetPropertyStr(cx, one, "text",
                      JS_NewStringLen(cx, b.text.data(), b.text.size()));
    JS_SetPropertyUint32(cx, boxes, (uint32_t)i, one);
  }
  JS_SetPropertyStr(cx, out, "boxes", boxes);
  return out;
}

JSValue layer_path_sample(JSContext* cx, JSValueConst, int argc,
                          JSValueConst* a, int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, count = 32, offset = 0, t = 0, copy = -1;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &count, a[1]);
  if (argc >= 3) JS_ToFloat64(cx, &offset, a[2]);
  if (argc >= 4) JS_ToFloat64(cx, &t, a[3]);
  if (argc >= 5 && !JS_IsUndefined(a[4]) && !JS_IsNull(a[4]))
    JS_ToFloat64(cx, &copy, a[4]);
  const auto pts =
      host && host->path_sample
          ? host->path_sample(safe_int(layer), safe_int(count, 32), offset, t,
                              safe_int(copy, -1))
          : std::vector<std::array<double, 4>>{};
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < pts.size(); ++i) {
    JSValue o = JS_NewObject(cx);
    JS_SetPropertyStr(cx, o, "x", JS_NewFloat64(cx, pts[i][0]));
    JS_SetPropertyStr(cx, o, "y", JS_NewFloat64(cx, pts[i][1]));
    JS_SetPropertyStr(cx, o, "z", JS_NewFloat64(cx, pts[i][2]));
    JS_SetPropertyStr(cx, o, "angle", JS_NewFloat64(cx, pts[i][3]));
    JS_SetPropertyUint32(cx, out, (uint32_t)i, o);
  }
  return out;
}

JSValue layer_path_distance(JSContext* cx, JSValueConst, int argc,
                            JSValueConst* a, int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, pt[2] = {0, 0}, t = 0, copy = -1;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) numbers_of(cx, a[1], pt, 2);
  if (argc >= 3) JS_ToFloat64(cx, &t, a[2]);
  if (argc >= 4 && !JS_IsUndefined(a[3]) && !JS_IsNull(a[3]))
    JS_ToFloat64(cx, &copy, a[3]);
  const auto res = host && host->path_distance
                       ? host->path_distance(safe_int(layer), pt[0], pt[1], t,
                                             safe_int(copy, -1))
                       : std::array<double, 2>{std::nan(""), 0.0};
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "distance", JS_NewFloat64(cx, res[0]));
  JS_SetPropertyStr(cx, out, "inside", JS_NewBool(cx, res[1] > 0.5));
  return out;
}

JSValue layer_gltf_nodes(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                         int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  const auto names = host && host->gltf_nodes ? host->gltf_nodes(safe_int(layer))
                                              : std::vector<std::string>{};
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < names.size(); ++i)
    JS_SetPropertyUint32(cx, out, (uint32_t)i,
                         JS_NewStringLen(cx, names[i].data(), names[i].size()));
  return out;
}

JSValue layer_cv_track(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                       int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, t = 0, refT = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &t, a[1]);
  if (argc >= 3) JS_ToFloat64(cx, &refT, a[2]);
  const auto r = host && host->cv_track
                     ? host->cv_track(safe_int(layer), t, refT)
                     : std::array<double, 6>{0, 0, 1, 0, 0, 0};
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "dx", JS_NewFloat64(cx, r[0]));
  JS_SetPropertyStr(cx, out, "dy", JS_NewFloat64(cx, r[1]));
  JS_SetPropertyStr(cx, out, "scale", JS_NewFloat64(cx, r[2]));
  JS_SetPropertyStr(cx, out, "rotation", JS_NewFloat64(cx, r[3]));
  JS_SetPropertyStr(cx, out, "confidence", JS_NewFloat64(cx, r[4]));
  JS_SetPropertyStr(cx, out, "matches", JS_NewInt32(cx, safe_int(r[5])));
  return out;
}

JSValue layer_cv_trace(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                       int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, thresh = 0.5, eps = 0.005, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &thresh, a[1]);
  if (argc >= 3) JS_ToFloat64(cx, &eps, a[2]);
  if (argc >= 4) JS_ToFloat64(cx, &t, a[3]);
  const auto res = host && host->cv_trace
                       ? host->cv_trace(safe_int(layer), thresh, eps, t)
                       : Script::HostReads::TraceResult{};
  JSValue out = JS_NewObject(cx);
  JSValue contours = JS_NewArray(cx);
  for (size_t i = 0; i < res.contours.size(); ++i) {
    JSValue poly = JS_NewArray(cx);
    for (size_t j = 0; j < res.contours[i].size(); ++j) {
      JSValue pt = JS_NewArray(cx);
      JS_SetPropertyUint32(cx, pt, 0, JS_NewFloat64(cx, res.contours[i][j].first));
      JS_SetPropertyUint32(cx, pt, 1, JS_NewFloat64(cx, res.contours[i][j].second));
      JS_SetPropertyUint32(cx, poly, (uint32_t)j, pt);
    }
    JS_SetPropertyUint32(cx, contours, (uint32_t)i, poly);
  }
  JS_SetPropertyStr(cx, out, "contours", contours);
  JS_SetPropertyStr(
      cx, out, "svgPath",
      JS_NewStringLen(cx, res.svgPath.data(), res.svgPath.size()));
  return out;
}

JSValue layer_cv_flow(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                      int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, cols = 8, rows = 6, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &cols, a[1]);
  if (argc >= 3) JS_ToFloat64(cx, &rows, a[2]);
  if (argc >= 4) JS_ToFloat64(cx, &t, a[3]);
  const auto vecs =
      host && host->cv_flow
          ? host->cv_flow(safe_int(layer), safe_int(cols, 8), safe_int(rows, 6),
                          t)
          : std::vector<std::pair<double, double>>{};
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < vecs.size(); ++i) {
    JSValue v = JS_NewArray(cx);
    JS_SetPropertyUint32(cx, v, 0, JS_NewFloat64(cx, vecs[i].first));
    JS_SetPropertyUint32(cx, v, 1, JS_NewFloat64(cx, vecs[i].second));
    JS_SetPropertyUint32(cx, out, (uint32_t)i, v);
  }
  return out;
}

JSValue layer_transcribe(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                         int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  const char* loc = (argc >= 2 && !JS_IsUndefined(a[1]) && !JS_IsNull(a[1]))
                        ? JS_ToCString(cx, a[1])
                        : nullptr;
  const std::string locale = loc ? loc : "";
  if (loc) JS_FreeCString(cx, loc);
  const auto words =
      host && host->speech_transcribe
          ? host->speech_transcribe(safe_int(layer), locale)
          : std::vector<Script::HostReads::SpeechWord>{};
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < words.size(); ++i) {
    JSValue o = JS_NewObject(cx);
    JS_SetPropertyStr(
        cx, o, "text",
        JS_NewStringLen(cx, words[i].text.data(), words[i].text.size()));
    JS_SetPropertyStr(cx, o, "start", JS_NewFloat64(cx, words[i].start));
    JS_SetPropertyStr(cx, o, "end", JS_NewFloat64(cx, words[i].end));
    JS_SetPropertyStr(cx, o, "confidence",
                      JS_NewFloat64(cx, words[i].confidence));
    JS_SetPropertyUint32(cx, out, (uint32_t)i, o);
  }
  return out;
}

JSValue layer_lipsync(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                      int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &t, a[1]);
  const auto v = host && host->lip_sync
                     ? host->lip_sync(safe_int(layer), t)
                     : std::array<double, 7>{0, 0, 0, 0, 0, 0, 0};
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "open", JS_NewFloat64(cx, v[0]));
  JS_SetPropertyStr(cx, out, "a", JS_NewFloat64(cx, v[1]));
  JS_SetPropertyStr(cx, out, "i", JS_NewFloat64(cx, v[2]));
  JS_SetPropertyStr(cx, out, "u", JS_NewFloat64(cx, v[3]));
  JS_SetPropertyStr(cx, out, "e", JS_NewFloat64(cx, v[4]));
  JS_SetPropertyStr(cx, out, "o", JS_NewFloat64(cx, v[5]));
  JS_SetPropertyStr(cx, out, "energy", JS_NewFloat64(cx, v[6]));
  return out;
}

JSValue osc_get_js(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                   JSValueConst*) {
  osc_ensure_started();
  const char* addr = argc >= 1 ? JS_ToCString(cx, a[0]) : nullptr;
  double def = 0.0;
  if (argc >= 2 && !JS_IsUndefined(a[1])) JS_ToFloat64(cx, &def, a[1]);
  const double v = addr ? osc_get(addr, def) : def;
  if (addr) JS_FreeCString(cx, addr);
  return JS_NewFloat64(cx, v);
}

JSValue osc_vec_js(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                   JSValueConst*) {
  osc_ensure_started();
  const char* addr = argc >= 1 ? JS_ToCString(cx, a[0]) : nullptr;
  const std::vector<double> vals = addr ? osc_vec(addr) : std::vector<double>{};
  if (addr) JS_FreeCString(cx, addr);
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < vals.size(); ++i)
    JS_SetPropertyUint32(cx, out, (uint32_t)i, JS_NewFloat64(cx, vals[i]));
  return out;
}

JSValue osc_text_js(JSContext* cx, JSValueConst, int argc, JSValueConst* a, int,
                    JSValueConst*) {
  osc_ensure_started();
  const char* addr = argc >= 1 ? JS_ToCString(cx, a[0]) : nullptr;
  const std::string s = addr ? osc_text(addr) : std::string{};
  if (addr) JS_FreeCString(cx, addr);
  return JS_NewStringLen(cx, s.data(), s.size());
}

JSValue osc_keys_js(JSContext* cx, JSValueConst, int, JSValueConst*, int,
                    JSValueConst*) {
  osc_ensure_started();
  const auto keys = osc_keys();
  JSValue out = JS_NewArray(cx);
  for (size_t i = 0; i < keys.size(); ++i)
    JS_SetPropertyUint32(
        cx, out, (uint32_t)i,
        JS_NewStringLen(cx, keys[i].data(), keys[i].size()));
  return out;
}

JSValue osc_port_js(JSContext* cx, JSValueConst, int, JSValueConst*, int,
                    JSValueConst*) {
  osc_ensure_started();
  return JS_NewInt32(cx, osc_port());
}

JSValue midi_live_js(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                     int, JSValueConst*) {
  live_midi_ensure_started();
  double ch = -1;
  if (argc >= 1 && !JS_IsUndefined(a[0]) && !JS_IsNull(a[0]))
    JS_ToFloat64(cx, &ch, a[0]);
  const LiveMidiSnapshot st = live_midi_read(safe_int(ch, -1));
  JSValue out = JS_NewObject(cx);
  JS_SetPropertyStr(cx, out, "vel", JS_NewFloat64(cx, st.velocity));
  JS_SetPropertyStr(cx, out, "velocity", JS_NewFloat64(cx, st.velocity));
  JS_SetPropertyStr(cx, out, "pitch", JS_NewInt32(cx, st.pitch));
  JS_SetPropertyStr(cx, out, "gate", JS_NewFloat64(cx, st.gate));
  JS_SetPropertyStr(cx, out, "bend", JS_NewFloat64(cx, st.bend));
  JSValue notes = JS_NewArray(cx);
  for (size_t i = 0; i < st.notes.size(); ++i) {
    JSValue one = JS_NewObject(cx);
    JS_SetPropertyStr(cx, one, "pitch", JS_NewInt32(cx, st.notes[i].first));
    JS_SetPropertyStr(cx, one, "vel", JS_NewFloat64(cx, st.notes[i].second));
    JS_SetPropertyUint32(cx, notes, (uint32_t)i, one);
  }
  JS_SetPropertyStr(cx, out, "notes", notes);
  JSValue ccObj = JS_NewObject(cx);
  for (const auto& [num, val] : st.cc)
    JS_SetPropertyUint32(cx, ccObj, (uint32_t)num, JS_NewFloat64(cx, val));
  JS_SetPropertyStr(cx, out, "ccMap", ccObj);
  return out;
}

JSValue layer_data_js(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                      int, JSValueConst* data) {
  int64_t at = 0;
  JS_ToInt64(cx, &at, data[0]);
  const auto* host = (const Script::HostReads*)at;
  double layer = 0, rowOverride = -1, t = 0;
  if (argc >= 1) JS_ToFloat64(cx, &layer, a[0]);
  const char* file = (argc >= 2 && !JS_IsUndefined(a[1]) && !JS_IsNull(a[1]))
                         ? JS_ToCString(cx, a[1])
                         : nullptr;
  const std::string fileStr = file ? file : "";
  if (file) JS_FreeCString(cx, file);
  if (argc >= 3 && !JS_IsUndefined(a[2]) && !JS_IsNull(a[2]))
    JS_ToFloat64(cx, &rowOverride, a[2]);
  if (argc >= 4 && !JS_IsUndefined(a[3])) JS_ToFloat64(cx, &t, a[3]);
  const std::string json =
      host && host->data_json
          ? host->data_json(safe_int(layer), fileStr, safe_int(rowOverride, -1),
                            t)
          : std::string("{\"rows\":[],\"headers\":[],\"row\":null,"
                        "\"index\":0,\"count\":0,\"file\":\"\"}");
  JSValue parsed = JS_ParseJSON(cx, json.c_str(), json.size(), "data_bind");
  if (JS_IsException(parsed)) {
    JS_FreeValue(cx, JS_GetException(cx));
    return JS_NULL;
  }
  return parsed;
}

}  // namespace

bool project_reads_give(JSContext* cx, const std::string& src,
                        ProjectReads* answers) {
  JSValue g = JS_GetGlobalObject(cx);
  bool named = false;
  const auto give = [&](const char* name, JSCFunctionData* asks, int takes,
                        void* answer, int magic = 0) {
    JSValue to = JS_NewInt64(cx, (int64_t)(intptr_t)answer);
    JS_SetPropertyStr(cx, g, name,
                      JS_NewCFunctionData(cx, asks, takes, magic, 1, &to));
    JS_FreeValue(cx, to);
    named = named || src.find(name) != std::string::npos;
  };
  give("layerValue", layer_value, 3, &answers->value);
  give("layerKeys", layer_keys, 2, &answers->keys);
  give("layerNamed", layer_named, 1, &answers->named);
  give("sampleImage", sample_image, 5, &answers->sample);
  give("fromWorld", from_world, 3, &answers->point);
  give("getByteFrequencyData", sound_data, 3, &answers->sound, 0);
  give("getFloatTimeDomainData", sound_data, 3, &answers->sound, 1);
  give("getFloatFrequencyData", sound_data, 3, &answers->sound, 2);
  give("layerWord", layer_word, 2, &answers->host);
  give("layerBounds", layer_bounds, 2, &answers->host);
  give("toWorld", to_world, 3, &answers->host);
  give("toScreen", to_screen, 2, &answers->host);
  give("layers", all_layers, 0, &answers->host);
  give("layerChildren", layer_children, 1, &answers->host);
  give("cameraInfo", camera_info, 1, &answers->host);
  give("audioBands", audio_bands, 2, &answers->host);
  give("audioChannel", audio_channel, 4, &answers->host);
  give("midiInfo", midi_info, 4, &answers->host);
  give("layerEffect", layer_effect, 4, &answers->host);
  give("layerDetect", layer_detect, 3, &answers->host);
  give("layerPathSample", layer_path_sample, 5, &answers->host);
  give("layerPathDistance", layer_path_distance, 4, &answers->host);
  give("layerGltfNodes", layer_gltf_nodes, 1, &answers->host);
  give("layerTrack", layer_cv_track, 3, &answers->host);
  give("layerTraceContours", layer_cv_trace, 4, &answers->host);
  give("layerMotionFlow", layer_cv_flow, 4, &answers->host);
  give("layerTranscribe", layer_transcribe, 2, &answers->host);
  give("layerLipSync", layer_lipsync, 2, &answers->host);
  give("oscGet", osc_get_js, 2, &answers->host);
  give("oscVec", osc_vec_js, 1, &answers->host);
  give("oscText", osc_text_js, 1, &answers->host);
  give("oscKeys", osc_keys_js, 0, &answers->host);
  give("oscPort", osc_port_js, 0, &answers->host);
  give("midiLive", midi_live_js, 1, &answers->host);
  give("layerData", layer_data_js, 4, &answers->host);
  // High-level JS host helpers and AE expressions also call the project reads
  // above indirectly; keep them on the document-owning thread.
  for (const char* wrapper :
       {"layer(", "stage.", "audio", "midi", "osc.", "lipSync", "transcribe",
        ".data(", "AE.", "thisComp", "thisLayer", "sourceRectAtTime"})
    named = named || src.find(wrapper) != std::string::npos;
  JS_FreeValue(cx, g);
  return named;
}

}  // namespace motolii
