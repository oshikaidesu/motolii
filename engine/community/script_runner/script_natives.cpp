// What the JavaScript of a script is given besides its own file: the names a
// Cavalry file expects, the easings, and the native functions that read a film,
// run waiting jobs, read a picture and read another layer's value.
#include "community/script_runner/script_natives.h"

#include <thorvg.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <sstream>
#include <string>

#include "base/file_read.h"
#include "community/css/type_fallback.h"
#include "community/p5js/web_audio_stand.h"
#include "community/script_runner/script_runner.h"
#include "community/sites/site_adapter.h"
#include "community/subtitles/subtitles.h"
#include "media/sound_level.h"
#include "media/video_frames_for_scripts.h"
#include "motion/easing_curves.h"
#include "motion/easing_names.h"
#include "shelf/shelf_folders.h"

namespace motolii {

// cavalry_prelude.js and rows_prelude.js sit beside this file and are read by
// script_runner.cpp when a QuickJS context is opened. The engine ships no
// Cavalry- or row-related JavaScript as C++ string literals: the source is
// those .js files. See the comments inside each for what they stand in for.

// ease(name, u): a way by its name (easing_names.h), the same expression as a
// key's stretch; not one of them: as it is.

std::string sketch_font_file() {
  return (doc_engine("third_party/filament_src/assets/fonts") /
          "Roboto-Medium.ttf")
      .generic_string();
}

namespace {
struct MeasuredText {
  double width = 0, ascent = 0, descent = 0, fontAscent = 0, fontDescent = 0;
};

// ThorVG font loading and glyph lookup are process-global, so measuring is
// serialized; the map keeps repeated per-frame strings out of that work.
MeasuredText measure_text_native(const std::string& words,
                                 const std::string& cssFont, double size) {
  static std::mutex lock;
  static std::map<std::string, MeasuredText> cache;
  static std::map<std::string, std::string> loaded;
  const std::string key = cssFont + "\x1f" + std::to_string(size) + "\x1f" + words;
  std::lock_guard<std::mutex> hold(lock);
  if (const auto found = cache.find(key); found != cache.end()) return found->second;

  std::string file = sketch_font_file();
  bool nonAscii = false;
  for (unsigned char ch : words)
    if (ch >= 0x80) {
      nonAscii = true;
      break;
    }
  if (nonAscii)
    if (const std::string fallback = type_fallback(file, words, false);
        !fallback.empty())
      file = fallback;
  std::string name = loaded[file];
  if (name.empty()) {
    if (tvg::Text::load(file.c_str()) != tvg::Result::Success) return {};
    name = std::filesystem::path(file).stem().generic_string();
    loaded[file] = name;
  }

  tvg::Text* text = tvg::Text::gen();
  text->font(name.c_str());
  text->size((float)size);
  text->text(words.c_str());
  MeasuredText out;
  const char* at = words.c_str();
  const char* const end = at + words.size();
  while (at < end && *at) {
    tvg::GlyphMetrics glyph{};
    const char* next = nullptr;
    if (text->metrics(at, glyph, &next) != tvg::Result::Success || !next || next <= at)
      break;
    out.width += glyph.advance;
    at = next;
  }
  tvg::TextMetrics font{};
  text->metrics(font);
  float x = 0.f, y = 0.f, w = 0.f, h = 0.f;
  text->bounds(&x, &y, &w, &h);
  // ThorVG's local baseline is font.ascent below the text object's top.
  out.ascent = std::max(0.0, (double)font.ascent - y);
  out.descent = std::max(0.0, (double)y + h - font.ascent);
  out.fontAscent = font.ascent;
  out.fontDescent = std::max(0.0, -(double)font.descent);
  if (out.width <= 0.0) out.width = w;
  tvg::Paint::rel(text);
  if (cache.size() >= 1024) cache.clear();
  cache[key] = out;
  return out;
}

JSValue text_measure(JSContext* cx, JSValueConst, int argc, JSValueConst* a) {
  if (argc < 3) return JS_NULL;
  const char* words = JS_ToCString(cx, a[0]);
  const char* font = JS_ToCString(cx, a[1]);
  double size = 0;
  JS_ToFloat64(cx, &size, a[2]);
  if (!words || size <= 0) {
    if (words) JS_FreeCString(cx, words);
    if (font) JS_FreeCString(cx, font);
    return JS_NULL;
  }
  const MeasuredText got =
      measure_text_native(words, font ? font : "", size);
  JS_FreeCString(cx, words);
  if (font) JS_FreeCString(cx, font);
  if (got.width <= 0 && got.fontAscent <= 0) return JS_NULL;
  JSValue o = JS_NewObject(cx);
  JS_SetPropertyStr(cx, o, "width", JS_NewFloat64(cx, got.width));
  JS_SetPropertyStr(cx, o, "actualBoundingBoxAscent", JS_NewFloat64(cx, got.ascent));
  JS_SetPropertyStr(cx, o, "actualBoundingBoxDescent", JS_NewFloat64(cx, got.descent));
  JS_SetPropertyStr(cx, o, "fontBoundingBoxAscent", JS_NewFloat64(cx, got.fontAscent));
  JS_SetPropertyStr(cx, o, "fontBoundingBoxDescent", JS_NewFloat64(cx, got.fontDescent));
  return o;
}
}  // namespace

void sketch_text_measure_give(JSContext* cx) {
  JSValue g = JS_GetGlobalObject(cx);
  JS_SetPropertyStr(cx, g, "__measure_text",
                    JS_NewCFunction(cx, text_measure, "__measure_text", 3));
  JS_FreeValue(cx, g);
}

std::string ways_prelude() {
  std::string js =
      "var ease = (function () { var pow = Math.pow, exp = Math.exp, cos = "
      "Math.cos, abs = Math.abs, pi = function () { return Math.PI; }; var w = "
      "{";
  for (const auto& one : named_ways)
    js +=
        std::string(one.name) + ": function (u) { return " + one.goes + "; }, ";
  return js +
         "}; return function (name, u) { u = Math.min(1, Math.max(0, u)); "
         "return w[name] ? w[name](u) : u; }; })();\n";
}

JSValue film_next(JSContext* cx, JSValueConst, int,
                  JSValueConst*) {  // (the film's next picture, 1/60 s
                                    // on: its size and its bytes)
  FilmRead* f = (FilmRead*)JS_GetContextOpaque(cx);
  if (!f || !f->reader || !f->next()) return JS_NULL;
  JSValue o = JS_NewObject(cx);
  JS_SetPropertyStr(cx, o, "w", JS_NewInt32(cx, f->w)),
      JS_SetPropertyStr(cx, o, "h", JS_NewInt32(cx, f->h));
  JS_SetPropertyStr(cx, o, "data",
                    JS_NewArrayBufferCopy(cx, f->last.data(), f->last.size()));
  return o;
}
JSValue film_at(JSContext* cx, JSValueConst, int argc, JSValueConst* argv) {
  FilmRead* f = (FilmRead*)JS_GetContextOpaque(cx);
  double sec = 0.0;
  if (argc >= 1) JS_ToFloat64(cx, &sec, argv[0]);
  if (!std::isfinite(sec)) sec = 0.0;
  if (!f || !f->reader || !f->at(sec)) return JS_NULL;
  JSValue o = JS_NewObject(cx);
  JS_SetPropertyStr(cx, o, "w", JS_NewInt32(cx, f->w)),
      JS_SetPropertyStr(cx, o, "h", JS_NewInt32(cx, f->h));
  JS_SetPropertyStr(cx, o, "data",
                    JS_NewArrayBufferCopy(cx, f->last.data(), f->last.size()));
  return o;
}
namespace {
// Resolves a relative asset path inside `root` (supports subdirs, blocks `..` escape).
std::filesystem::path resolve_beside(const std::string& root,
                                     const char* name) {
  if (!name || !*name) return {};
  const std::filesystem::path base =
      std::filesystem::path(root).lexically_normal();
  const std::filesystem::path rel =
      std::filesystem::path(name).relative_path().lexically_normal();
  for (const auto& part : rel)
    if (part == "..") return {};
  const std::filesystem::path candidate = (base / rel).lexically_normal();
  std::error_code ec;
  if (std::filesystem::is_regular_file(candidate, ec)) return candidate;
  // Fallback to flat basename for existing sketches that pass absolute/URL paths.
  return base / std::filesystem::path(name).filename();
}
}  // namespace
JSValue jobs_run(
    JSContext* cx, JSValueConst, int,
    JSValueConst*) {  // (what a promise was waiting on came: it goes on)
  JSContext* job = nullptr;
  for (int step = 0;
       step < 10000 && JS_ExecutePendingJob(JS_GetRuntime(cx), &job) > 0;
       ++step) {
  }
  return JS_UNDEFINED;
}
JSValue image_read(JSContext* cx, JSValueConst, int argc, JSValueConst* a) {
  auto* fr = (FilmRead*)JS_GetContextOpaque(cx);
  if (!fr || argc < 1) return JS_NULL;
  const char* name = JS_ToCString(cx, a[0]);
  if (!name) return JS_EXCEPTION;
  const std::filesystem::path file = resolve_beside(fr->beside, name);
  JS_FreeCString(cx, name);
  std::error_code wrong;
  FilmRead f;
  if (file.empty() || !std::filesystem::is_regular_file(file, wrong) ||
      !f.open(file.generic_string(), 0))
    return JS_NULL;
  JSValue o = JS_NewObject(cx);
  JS_SetPropertyStr(cx, o, "w", JS_NewInt32(cx, f.w)),
      JS_SetPropertyStr(cx, o, "h", JS_NewInt32(cx, f.h));
  JS_SetPropertyStr(cx, o, "data",
                    JS_NewArrayBufferCopy(cx, f.last.data(), f.last.size()));
  return o;
}
JSValue text_read(JSContext* cx, JSValueConst, int argc, JSValueConst* a) {
  auto* fr = (FilmRead*)JS_GetContextOpaque(cx);
  if (!fr || argc < 1) return JS_NULL;
  const char* name = JS_ToCString(cx, a[0]);
  if (!name) return JS_EXCEPTION;
  const std::filesystem::path file = resolve_beside(fr->beside, name);
  JS_FreeCString(cx, name);
  std::error_code wrong;
  if (file.empty() || !std::filesystem::is_regular_file(file, wrong))
    return JS_NULL;
  const std::string text = read_text(file);
  return JS_NewStringLen(cx, text.data(), text.size());
}
JSValue byte_read(JSContext* cx, JSValueConst, int argc, JSValueConst* a) {
  auto* fr = (FilmRead*)JS_GetContextOpaque(cx);
  if (!fr || argc < 1) return JS_NULL;
  const char* name = JS_ToCString(cx, a[0]);
  if (!name) return JS_EXCEPTION;
  const std::filesystem::path file = resolve_beside(fr->beside, name);
  JS_FreeCString(cx, name);
  std::error_code wrong;
  if (file.empty() || !std::filesystem::is_regular_file(file, wrong))
    return JS_NULL;
  const std::vector<uint8_t> bytes = read_bytes(file);
  const uint8_t empty = 0;
  return JS_NewArrayBufferCopy(cx, bytes.empty() ? &empty : bytes.data(),
                               bytes.size());
}
JSValue subtitles_frame(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                        int, JSValueConst* data) {
  int64_t at = 0;
  double ms = 0, scale = 1;
  if (argc < 1) return JS_NULL;
  JS_ToInt64(cx, &at, data[0]);
  if (!at) return JS_NULL;
  JS_ToFloat64(cx, &ms, a[0]);
  if (argc >= 2) JS_ToFloat64(cx, &scale, a[1]);
  if (!std::isfinite(ms) || ms < -1e15 || ms > 1e15) return JS_NULL;
  if (!std::isfinite(scale) || scale <= 0.0) scale = 1.0;
  const Subtitles::Frame f = ((const Subtitles*)at)->at((long long)ms, scale);
  if (f.rgba.empty()) return JS_NULL;
  JSValue o = JS_NewObject(cx);
  JS_SetPropertyStr(cx, o, "x", JS_NewInt32(cx, f.x)),
      JS_SetPropertyStr(cx, o, "y", JS_NewInt32(cx, f.y)),
      JS_SetPropertyStr(cx, o, "w", JS_NewInt32(cx, f.w)),
      JS_SetPropertyStr(cx, o, "h", JS_NewInt32(cx, f.h));
  JS_SetPropertyStr(cx, o, "data",
                    JS_NewArrayBufferCopy(cx, f.rgba.data(), f.rgba.size()));
  return o;
}

namespace {
// The numbers of typed array `v` when it is of `kind` (quickjs.h's
// JSTypedArrayEnum), and how many; null otherwise.
void* numbers_in(JSContext* cx, JSValueConst v, int kind, size_t* count) {
  if (JS_GetTypedArrayType(v) != kind) return nullptr;
  size_t from = 0, bytes = 0, each = 0, all = 0;
  JSValue held = JS_GetTypedArrayBuffer(cx, v, &from, &bytes, &each);
  if (JS_IsException(held))
    return JS_FreeValue(cx, JS_GetException(cx)), nullptr;
  uint8_t* at = JS_GetArrayBuffer(cx, &all, held);
  JS_FreeValue(cx, held);
  if (!at || from > all || bytes > all - from) {
    *count = 0;
    return nullptr;
  }
  *count = each ? bytes / each : 0;
  return at + from;
}
const SoundRead* film_sound(JSContext* cx, JSValueConst* data) {
  const char* s = JS_ToCString(cx, data[0]);
  if (!s) return nullptr;
  const std::string file(s);
  JS_FreeCString(cx, s);
  return file.empty() ? nullptr : sound_of(file, true);
}

// What web_audio_stand.h asks for of the sound a sketch is given (the address
// of its file's path in `data`): __sound_wave(array, seconds) fills a
// Float32Array with the samples up to that second, the oldest first, and
// __sound_seconds() gives how long the sound is.
JSValue film_sound_wave(JSContext* cx, JSValueConst, int argc, JSValueConst* a,
                        int, JSValueConst* data) {
  size_t n = 0;
  double seconds = 0;
  float* to = argc >= 1
                  ? (float*)numbers_in(cx, a[0], JS_TYPED_ARRAY_FLOAT32, &n)
                  : nullptr;
  if (argc >= 2) JS_ToFloat64(cx, &seconds, a[1]);
  if (to) sound_wave(film_sound(cx, data), seconds, to, (int)n);
  return JS_UNDEFINED;
}
JSValue film_sound_seconds(JSContext* cx, JSValueConst, int, JSValueConst*, int,
                           JSValueConst* data) {
  const SoundRead* r = film_sound(cx, data);
  return JS_NewFloat64(cx, r ? (double)r->wave.size() / sound_rate : 0.0);
}
// __analyser(wave, smooth, tau): one asking of an AnalyserNode
// (media/sound_level.h's analyser_asked): `wave` a Float32Array of fftSize
// samples, `smooth` a Float64Array of half as many.
JSValue analyser_ask(JSContext* cx, JSValueConst, int argc, JSValueConst* a) {
  size_t n = 0, half = 0;
  double tau = 0.8;
  const float* wave =
      argc >= 2 ? (const float*)numbers_in(cx, a[0], JS_TYPED_ARRAY_FLOAT32, &n)
                : nullptr;
  double* smooth =
      wave ? (double*)numbers_in(cx, a[1], JS_TYPED_ARRAY_FLOAT64, &half)
           : nullptr;
  if (argc >= 3) JS_ToFloat64(cx, &tau, a[2]);
  if (smooth && n >= 32 && n <= 32768 && !(n & (n - 1)) && half == n / 2)
    analyser_asked(wave, (int)n, tau, smooth);
  return JS_UNDEFINED;
}

}  // namespace

std::string sketch_hears(JSContext* cx, const std::string& src,
                         const std::string& p5, const std::string* film) {
  bool names = false;
  for (const char* heard : {"loadSound", "p5.SoundFile", "p5.FFT",
                            "p5.Amplitude", "p5.PeakDetect", "AudioContext"})
    names = names || src.find(heard) != std::string::npos;
  const std::filesystem::path p5Dir = std::filesystem::path(p5).parent_path();
  const std::string sound = read_text(p5Dir / "addons" / "p5.sound.min.js");
  const std::string webAudio =
      read_text(p5Dir / "stand" / "web_audio_stand.js");
  if (!names || sound.empty() || webAudio.empty()) return "";
  JSValue g = JS_GetGlobalObject(cx),
          of = JS_NewString(cx, film ? film->c_str() : "");
  JS_SetPropertyStr(cx, g, "__sound_wave",
                    JS_NewCFunctionData(cx, film_sound_wave, 2, 0, 1, &of));
  JS_SetPropertyStr(cx, g, "__sound_seconds",
                    JS_NewCFunctionData(cx, film_sound_seconds, 0, 0, 1, &of));
  JS_SetPropertyStr(cx, g, "__analyser",
                    JS_NewCFunction(cx, analyser_ask, "__analyser", 3));
  JS_FreeValue(cx, of), JS_FreeValue(cx, g);
  std::string wrong;
  const auto run = [&](const char* text, size_t size, const char* name) {
    JSValue ran = JS_Eval(cx, text, size, name, JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(ran)) {
      JSValue e = JS_GetException(cx);
      if (wrong.empty()) {
        const char* said = JS_ToCString(cx, e);
        wrong = std::string(name) + " did not start: " + (said ? said : "?");
        if (said) JS_FreeCString(cx, said);
      }
      JS_FreeValue(cx, e);
    }
    JS_FreeValue(cx, ran);
  };
  run(webAudio.c_str(), webAudio.size(), "web_audio_stand");
  run(sound.c_str(), sound.size(), "p5.sound.min.js");
  return wrong;
}

}  // namespace motolii
