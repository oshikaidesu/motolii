#include "community/aviutl/aviutl_run.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <math/half.h>

#include <cstring>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <cctype>
#include <lua.hpp>
#include <memory>
#include <mutex>
#include <random>
#include <string>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_fx.h"
#include "community/aviutl/aviutl_load.h"
#include "community/aviutl/aviutl_obj.h"
#include "community/aviutl/aviutl_obj_draw.h"
#include "community/aviutl/aviutl_obj_effect.h"
#include "community/aviutl/aviutl_pixels.h"
#include "community/quickjs/script.h"
#include "gpu/screen_interop.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;
namespace backend = filament::backend;
namespace math = filament::math;

namespace {

// AviUtl2 globals (RGB, HSV, bit helpers, rand) and obj functions that need no
// engine access live in aviutl_globals.lua beside this file. Loaded into every
// script's Lua state after the sandbox.
std::filesystem::path aviutl_globals_path() {
  return doc_engine("community/aviutl/aviutl_globals.lua");
}

// Reads a WGSL shader next to this file, cached after the first read. The
// placing, drawpoly and blur shaders live as .wgsl files so they are easier to
// change, swap or step through than a C++ string literal.
const std::string& aviutl_wgsl(const char* name) {
  static std::mutex lock;
  static std::map<std::string, std::string> cache;
  std::lock_guard<std::mutex> hold(lock);
  if (auto it = cache.find(name); it != cache.end()) return it->second;
  return cache[name] = read_text(
             doc_engine((std::string("community/aviutl/") + name).c_str()));
}

}  // namespace

AviutlRun::~AviutlRun() {
  if (s && s->engine) {
    interop::invalidate_textures(s->engine);
    for (auto& [k, fx] : isf)
      if (fx) isfStack.built[k] = fx;
    isf.clear();
    screen_stack_off(*s, isfStack);
    auto dropBuf = [&](AviutlBuf& b) {
      if (b.rt) s->engine->destroy(b.rt), b.rt = nullptr;
      if (b.t) s->engine->destroy(b.t), b.t = nullptr;
    };
    for (auto& [k, b] : bufs) dropBuf(b);
    for (auto& [k, b] : loaded) dropBuf(b);
    for (auto& [k, b] : spare) dropBuf(b);
    bufs.clear();
    loaded.clear();
    spare.clear();
    for (auto& [k, sc] : interops)
      if (sc) interop::drop(s->engine, sc);
    interops.clear();
    if (place) interop::drop(s->engine, place), place = nullptr;
    if (poly) interop::drop(s->engine, poly), poly = nullptr;
    if (blur) interop::drop(s->engine, blur), blur = nullptr;
    if (none) s->engine->destroy(none), none = nullptr;
    if (random) s->engine->destroy(random), random = nullptr;
  }
  if (L) {
    if (chunk != LUA_NOREF) luaL_unref(L, LUA_REGISTRYINDEX, chunk);
    if (obj != LUA_NOREF) luaL_unref(L, LUA_REGISTRYINDEX, obj);
    for (auto& [k, c] : called)
      if (c.chunk != LUA_NOREF) luaL_unref(L, LUA_REGISTRYINDEX, c.chunk);
    chunk = obj = LUA_NOREF;
    L = nullptr;
  }
  ownedLua.reset();
}

std::shared_ptr<AviutlRun> aviutl_open(
    Stage& s, const std::string& file,
    const std::shared_ptr<lua_State>& with) {
  auto r = std::make_shared<AviutlRun>();
  r->file = file, r->s = &s;
  if (!aviutl_text(file, r->own, r->all, r->trouble))
    return std::fprintf(stderr, "the AviUtl2 script %s is not taken: %s\n",
                        file.c_str(), r->trouble.c_str()),
           r;
  r->vars = aviutl_vars(r->own);
  // Detect framebuffer reads and explicit draw calls without regex.
  auto hasCallWithArg = [&](const char* fn, const char* arg1,
                            const char* arg2) {
    auto matchQuoted = [](std::string_view inside, const char* word) {
      if (!word) return false;
      const std::string dq = std::string("\"") + word + "\"";
      const std::string sq = std::string("'") + word + "'";
      return inside.find(dq) != std::string_view::npos ||
             inside.find(sq) != std::string_view::npos;
    };
    for (size_t p = 0; (p = r->all.find(fn, p)) != std::string::npos;
         p += std::strlen(fn)) {
      size_t i = p + std::strlen(fn);
      while (i < r->all.size() && std::isspace((unsigned char)r->all[i])) ++i;
      if (i >= r->all.size() || r->all[i] != '(') continue;
      const size_t close = r->all.find(')', i + 1);
      if (close == std::string::npos) continue;
      const std::string_view inside(r->all.data() + i + 1, close - i - 1);
      if (matchQuoted(inside, arg1) || matchQuoted(inside, arg2)) return true;
    }
    return false;
  };
  auto hasCall = [&](const char* fn) {
    for (size_t p = 0; (p = r->all.find(fn, p)) != std::string::npos;
         p += std::strlen(fn)) {
      size_t i = p + std::strlen(fn);
      while (i < r->all.size() && std::isspace((unsigned char)r->all[i])) ++i;
      if (i < r->all.size() && r->all[i] == '(') return true;
    }
    return false;
  };
  r->behind = hasCallWithArg("copybuffer", "framebuffer", "frm") ||
              hasCallWithArg("getoption", "drawtarget", nullptr) ||
              hasCallWithArg("load", "framebuffer", nullptr) ||
              (hasCallWithArg("pixeloption", "get", nullptr) &&
               (hasCallWithArg("pixeloption", "framebuffer", "frm")));
  r->wide = hasCall("obj.draw") || hasCall("obj.drawpoly");
  for (const ScriptParameter& k : aviutl_parameters(file))
    r->usual[k.name] = k.usual;
  // Search path for require: the script's own folder first, then the other
  // folders returned by aviutl_shared.
  std::string& path = r->path;
  for (const std::filesystem::path& dir :
       aviutl_shared(std::filesystem::path(file).parent_path()))
    path += (path.empty() ? "" : ";") + dir.generic_string() + "/?.lua;" +
            dir.generic_string() + "/?/init.lua";
  r->ownedLua = with ? with
                     : std::shared_ptr<lua_State>(
                           luaL_newstate(),
                           [](lua_State* st) {
                             if (st) lua_close(st);
                           });
  lua_State* L = r->L = r->ownedLua.get();
  // The first script on a layer creates the Lua state with the libraries that
  // lua.txt allows. Scripts after it on the same layer run in that state.
  if (!with && L) {
    luaL_openlibs(L);
    lua_pushcfunction(L, aviutl_ticks), lua_setglobal(L, "__motolii_ticks");
    const std::string sandbox =
        "os, io, debug, dofile, loadfile = nil, nil, nil, nil, "
        "nil\npackage.loaded.os, package.loaded.io, package.loaded.debug = "
        "nil, nil, nil\n"
        "local ffi = require('ffi'); ffi.C = nil\nlocal ticks = "
        "__motolii_ticks; __motolii_ticks = nil\n"
        "local clock = setmetatable({QueryPerformanceFrequency = function(p) "
        "p[0] = 10000000 return 1 end, QueryPerformanceCounter = function(p) "
        "p[0] = ticks() return 1 end},\n"
        "  {__index = function(_, k) error('needs Windows: kernel32 ' .. "
        "tostring(k) .. ', a Windows call', 2) end})\n"
        "ffi.load = function(name) if (tostring(name):lower():gsub('%.dll$', "
        "'')) == 'kernel32' then return clock end error('needs Windows: ' .. "
        "tostring(name) .. '.dll, a Windows library', 2) end\n"
        "package.loadlib, package.cpath = nil, ''\n";
    if (luaL_dostring(L, sandbox.c_str()) ||
        luaL_dofile(L, aviutl_globals_path().generic_string().c_str())) {
      r->trouble = lua_tostring(L, -1);
      lua_pop(L, 1);
    }
    lua_getglobal(L, "package");
    if (lua_istable(L, -1)) {
      lua_pushlstring(L, path.data(), path.size());
      lua_setfield(L, -2, "path");
    }
    lua_pop(L, 1);
  }
  lua_newtable(L);
  const std::pair<const char*, lua_CFunction> calls[] = {
      {"pixelshader", aviutl_pixelshader},
      {"clearbuffer", aviutl_clearbuffer},
      {"copybuffer", aviutl_copybuffer},
      {"load", aviutl_load},
      {"setoption", aviutl_setoption},
      {"getoption", aviutl_getoption},
      {"getinfo", aviutl_getinfo},
      {"getvalue", aviutl_getvalue},
      {"setanchor", aviutl_setanchor},
      {"getpixel", aviutl_getpixel},
      {"setfont", aviutl_setfont},
      {"draw", aviutl_draw},
      {"drawpoly", aviutl_drawpoly},
      {"effect", aviutl_effect},
      {"getpixeldata", aviutl_getpixeldata},
      {"putpixeldata", aviutl_putpixeldata},
      {"pixeloption", aviutl_pixeloption},
      {"getaudio", aviutl_getaudio},
      {"data", aviutl_data},
      {"module", aviutl_module}};
  for (const auto& [n, f] : calls)
    lua_pushlightuserdata(L, r.get()), lua_pushcclosure(L, f, 1),
        lua_setfield(L, -2, n);
  // Any other name on obj raises an error. A name that AviUtl2's lua.txt
  // defines is reported as "not yet" because it is not implemented here. The
  // list covers every obj name in docs/lua/index.md of aviutl2_modern_docs
  // (MIT) and the old track0 to track3 and check0. A name outside that list is
  // a mistake in the script and also stops AviUtl2.
  luaL_dostring(L,
                "local named = {}\n"
                "for n in ('alpha aspect clearbuffer computeshader copybuffer "
                "copypixel cx cy cz data draw drawpoly effect effect_id "
                "effect_layer frame frame_e frame_s '\n"
                "  .. 'framerate getaudio getfont getinfo getoption getpixel "
                "getpixeldata getpoint getvalue h id index interpolation layer "
                "load mes module multiobject num '\n"
                "  .. 'originframe ox oy oz pixeloption pixelshader putpixel "
                "putpixeldata rand rand1 rx ry rz scene_id screen_h screen_w "
                "setanchor setfont setoption sx sy sz '\n"
                "  .. 'time totalframe totaltime track0 track1 track2 track3 "
                "check0 w x y z zoom'):gmatch('%S+') do named[n] = true end\n"
                "return { __index = function(_, k) if named[k] then error('not "
                "yet: obj.' .. tostring(k), 2) end\n"
                "  error('not in AviUtl2: obj.' .. tostring(k) .. ' (its "
                "lua.txt has no such name: it stops there too)', 2) end }");
  lua_setmetatable(L, -2);
  lua_setglobal(L, "obj");
  // lua.txt allows these functions both as globals and as members of obj.
  luaL_dostring(L,
                "obj.rand, obj.rand1, obj.interpolation = rand, rand1, "
                "aviutl_interpolation");
  lua_getglobal(L, "obj"), r->obj = luaL_ref(L, LUA_REGISTRYINDEX);
  std::string text =
      r->own.rfind("\xEF\xBB\xBF", 0) == 0 ? r->own.substr(3) : r->own;
  if (luaL_loadbuffer(
          L, text.data(), text.size(),
          ("@" + std::filesystem::path(file).filename().generic_string())
              .c_str())) {
    r->trouble = lua_tostring(L, -1);
    lua_pop(L, 1);
  } else {
    r->chunk = luaL_ref(L, LUA_REGISTRYINDEX);
  }
  std::string why;
  if (!(r->place = interop::screen(s.engine, "aviutl place",
                                   aviutl_wgsl("aviutl_placing.wgsl").c_str(),
                                   64, &why)))
    r->trouble = "its placing shader: " + why;
  if (!(r->poly = interop::screen(s.engine, "aviutl drawpoly",
                                  aviutl_wgsl("aviutl_poly.wgsl").c_str(), 16,
                                  &why, 1, 0, true)))
    r->trouble = "its drawpoly shader: " + why;
  if (!(r->blur =
            interop::screen(s.engine, "aviutl blur",
                            aviutl_wgsl("aviutl_blur.wgsl").c_str(), 16, &why)))
    r->trouble = "its blur shader: " + why;
  r->none = Texture::Builder()
                .width(1)
                .height(1)
                .levels(1)
                .format(Texture::InternalFormat::RGBA8)
                .build(*s.engine);
  r->none->setImage(*s.engine, 0,
                    backend::PixelBufferDescriptor(
                        new uint32_t(0), 4, backend::PixelDataFormat::RGBA,
                        backend::PixelDataType::UBYTE,
                        [](void* p, size_t, void*) { delete (uint32_t*)p; }));
  // The "random" texture: 256 x 256 values from 0 to 1. AviUtl2 stores it as
  // R32F. Here it is a half float because textures shared through interop are
  // filtered.
  auto* noise = new std::vector<math::half>(256 * 256);
  std::mt19937 rng(1);
  for (math::half& h : *noise)
    h = math::half(std::uniform_real_distribution<float>(0.f, 1.f)(rng));
  r->random = Texture::Builder()
                  .width(256)
                  .height(256)
                  .levels(1)
                  .format(Texture::InternalFormat::R16F)
                  .build(*s.engine);
  r->random->setImage(
      *s.engine, 0,
      backend::PixelBufferDescriptor(
          noise->data(), noise->size() * 2, backend::PixelDataFormat::R,
          backend::PixelDataType::HALF,
          [](void*, size_t, void* u) { delete (std::vector<math::half>*)u; },
          noise));
  int built = 0, all = 0;
  constexpr std::string_view kShaderPrefix = "--[[pixelshader@";
  for (size_t p = 0;
       (p = r->all.find(kShaderPrefix, p)) != std::string::npos;) {
    p += kShaderPrefix.size();
    const size_t nStart = p;
    while (p < r->all.size() &&
           (std::isalnum((unsigned char)r->all[p]) || r->all[p] == '_'))
      ++p;
    if (p == nStart || p >= r->all.size() || r->all[p] != ':') continue;
    const std::string shaderName = r->all.substr(nStart, p - nStart);
    ++all;
    std::string why;
    if (aviutl_interop(*r, shaderName, false, why) &&
        (aviutl_interop(*r, shaderName, true, why) || true))
      ++built;
    else
      std::fprintf(stderr, "the AviUtl2 shader %s of %s is not built: %s\n",
                   shaderName.c_str(), file.c_str(),
                   why.substr(0, 400).c_str());
  }
  std::fprintf(stderr, "AviUtl2 script %s: %d of %d shaders built%s%s\n",
               file.c_str(), built, all,
               r->trouble.empty() ? "" : ", not taken: ",
               r->trouble.substr(0, 300).c_str());
  return r;
}

void aviutl_draw_step(Stage& s, AviutlRun& r, Texture* from, RenderTarget* to,
                      const ScreenNumbers& numbers, uint32_t w, uint32_t h) {
  r.s = &s, r.target = "framebuffer", r.blend = "none", r.sampler.clear(),
  r.drew = false, r.draws.clear(), r.font = {}, r.numbers = &numbers,
  r.pixelFrom = "object", r.pixelType = "col", r.pixelRead = false;
  for (auto at = r.loaded.begin(); at != r.loaded.end();)
    if (at->first.rfind("text|", 0) == 0 && !r.worded.count(at->first))
      interop::invalidate_textures(s.engine), s.engine->destroy(at->second.t),
          at = r.loaded.erase(at);
    else
      ++at;
  r.worded.clear();
  // Without the placing shader the layer's image is passed through unchanged.
  if (!r.place) return screen_place(s, from, to, w, h, nullptr);
  AviutlBuf in{from, nullptr, w, h};
  // A script that draws itself gets the layer's image as its object, at the
  // size it is seen. The object sits at obj.x, obj.y measured from the middle
  // of the frame, and the frame is the stage. This matches AviUtl2, where
  // coordinates start at the middle of the screen (lua.txt, obj.x).
  const bool tight = r.wide && r.seen[2] > r.seen[0] && r.seen[3] > r.seen[1] &&
                     r.box[2] > r.box[0] && r.box[3] > r.box[1];
  // Scale and cut so that the object's edges fall on whole pixels of the frame.
  // It is cut out and placed back without blurring.
  const double kx = tight ? w / (r.box[2] - r.box[0]) : 1,
               ky = tight ? h / (r.box[3] - r.box[1]) : 1;
  const long left = tight ? std::lround((r.seen[0] - r.box[0]) * kx) : 0,
             top = tight ? std::lround((r.seen[1] - r.box[1]) * ky) : 0;
  const uint32_t ow = tight ? (uint32_t)std::max(
                                  1L, std::lround((r.seen[2] - r.box[0]) * kx) -
                                          left)
                            : w,
                 oh = tight ? (uint32_t)std::max(
                                  1L, std::lround((r.seen[3] - r.box[1]) * ky) -
                                          top)
                            : h;
  const double atX = left + ow / 2.0 - w / 2.0, atY = top + oh / 2.0 - h / 2.0;
  const AviutlBuf& object = aviutl_buf(r, "object", ow, oh);
  // Layer effect chain input is already premultiplied sRGB (screen_tone);
  // copy directly without double-premultiplying.
  aviutl_lay(r, in, object.rt, ow, oh, -atX, -atY, 1, 1, 0, 1, 0, 0, -1, 1, 0,
             0);
  const AviutlBuf& frame = aviutl_buf(r, "framebuffer", w, h);
  const bool behind =
      r.behind && s.behind && r.box[2] > r.box[0] && r.box[3] > r.box[1];
  aviutl_clear(r, frame, behind ? std::max(r.ground, 0) : 0,
               behind && r.ground >= 0);
  // Fill the frame buffer with what is drawn behind the layer: first the
  // stage's background color, then the stage's image without this layer (see
  // render_layers.h) over it. The stage image is converted to sRGB by
  // screen_tone, like the layer's own image.
  if (behind) {
    const double bw = s.behind->getWidth(), bh = s.behind->getHeight(),
                 kx = bw / std::max(1, s.w), ky = bh / std::max(1, s.h);
    const AviutlBuf all{s.behind, nullptr, (uint32_t)bw, (uint32_t)bh};
    const AviutlBuf& there = aviutl_buf(r, "~behind", w, h);
    aviutl_lay(r, all, there.rt, w, h, 0, 0, w / ((r.box[2] - r.box[0]) * kx),
               h / ((r.box[3] - r.box[1]) * ky), 0, 1,
               (r.box[0] + r.box[2]) / 2 * kx - bw / 2,
               (r.box[1] + r.box[3]) / 2 * ky - bh / 2, -1, 1);
    const AviutlBuf& toned = aviutl_buf(r, "~behind_srgb", w, h);
    screen_tone(s, there.t, toned.rt, w, h, true);
    aviutl_lay(r, toned, frame.rt, w, h, 0, 0, 1, 1, 0, 1, 0, 0, 0, 1);
  }
  std::string trouble = r.trouble;
  lua_State* L = r.L;
  if (trouble.empty()) {
    // Install this script's own obj, its time limit clock (used by aviutl_late)
    // and its require path into the Lua state, which other scripts on the layer
    // share.
    lua_rawgeti(L, LUA_REGISTRYINDEX, r.obj), lua_setglobal(L, "obj");
    lua_pushlightuserdata(L, &r),
        lua_setfield(L, LUA_REGISTRYINDEX, "motolii.run");
    lua_getglobal(L, "package"), lua_pushstring(L, r.path.c_str()),
        lua_setfield(L, -2, "path"), lua_pop(L, 1);
    for (const AviutlVar& v : r.vars)
      aviutl_set(L, v, [&](const std::string& k) {
        return numbers(r.file, k, r.usual.count(k) ? r.usual[k] : v.usual);
      });
    lua_getglobal(L, "obj");
    const double frame = std::round(s.now * screen_rate(s));
    const std::pair<const char*, double> values[] = {
        {"ox", 0},
        {"oy", 0},
        {"oz", 0},
        {"rx", 0},
        {"ry", 0},
        {"rz", 0},
        {"cx", 0},
        {"cy", 0},
        {"cz", 0},
        {"sx", 1},
        {"sy", 1},
        {"sz", 1},
        {"zoom", 1},
        {"aspect", 0},
        {"alpha", 1},
        {"x", atX},
        {"y", atY},
        {"z", 0},
        {"w", (double)ow},
        {"h", (double)oh},
        {"screen_w", (double)s.w},
        {"screen_h", (double)s.h},
        {"framerate", screen_rate(s)},
        {"frame", frame},
        {"time", s.now},
        {"totalframe", frame + 1},
        {"totaltime", s.now},
        {"layer", numbers(r.file, "aviutl.layer", 1)},
        {"index", 0},
        {"num", 1},
        {"id", 1},
        {"effect_id", 1},
        {"frame_s", 0},
        {"frame_e", frame},
        {"effect_layer", 1},
        {"originframe", 0},
        {"scene_id", 0}};
    for (const auto& [n, v] : values)
      lua_pushnumber(L, v), lua_setfield(L, -2, n);
    lua_pop(L, 1);
    // The current parameter values, as text. If they equal the values of a run
    // that was stopped for taking too long, the script is not run again.
    std::string with;
    for (const AviutlVar& v : r.vars)
      with += std::to_string(numbers(r.file, v.var, NAN)) + ",";
    if (with == r.late)
      trouble = aviutl_too_long;
    else {
      r.until =
          std::chrono::steady_clock::now() + std::chrono::milliseconds(5000);
      lua_sethook(L, aviutl_late, LUA_MASKCOUNT, 100000);
      lua_rawgeti(L, LUA_REGISTRYINDEX, r.chunk);
      if (lua_pcall(L, 0, 0, 0))
        trouble = lua_tostring(L, -1) ? lua_tostring(L, -1) : "?",
        lua_pop(L, 1);
      lua_sethook(L, nullptr, 0, 0);
      r.until = std::chrono::steady_clock::time_point::max();
      if (trouble.find(aviutl_too_long) != std::string::npos) r.late = with;
    }
  }
  // On failure the layer's image is passed through unchanged and the reason is
  // printed once.
  if (!trouble.empty()) {
    if (r.said.insert(trouble).second)
      std::fprintf(stderr, "the AviUtl2 script %s stops: %s\n", r.file.c_str(),
                   trouble.substr(0, 400).c_str());
    return aviutl_lay(r, in, to, w, h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1);
  }
  // "~out" holds what the script drew. The object is laid over it unless the
  // script drew the object itself. The result is converted back to straight
  // alpha when written to `to`.
  const AviutlBuf& out = aviutl_buf(r, "~out", w, h);
  aviutl_lay(r, r.bufs["framebuffer"], out.rt, w, h, 0, 0, 1, 1, 0, 1, 0, 0, -1,
             1);
  // Read from the registry-pinned obj table via rawget so user scripts setting
  // `obj = nil` or `obj.alpha = nil` never invoke __index outside lua_pcall.
  lua_rawgeti(L, LUA_REGISTRYINDEX, r.obj);
  const auto f = [&](const char* k, double otherwise) {
    if (!lua_istable(L, -1)) return otherwise;
    lua_pushstring(L, k);
    lua_rawget(L, -2);
    const double v = aviutl_num(L, -1, otherwise);
    lua_pop(L, 1);
    return v;
  };
  const double zoom = f("zoom", 1), aspect = f("aspect", 0);
  // If the object is rotated around x or y or moved in depth, aviutl_placed
  // draws it.
  if (!r.drew && r.poly &&
      (f("rx", 0) != 0 || f("ry", 0) != 0 || f("oz", 0) != 0))
    aviutl_placed(r, r.bufs["object"], out, f("x", 0) + f("ox", 0),
                  f("y", 0) + f("oy", 0), f("oz", 0),
                  zoom * f("sx", 1) * (aspect > 0 ? 1 - aspect : 1),
                  zoom * f("sy", 1) * (aspect < 0 ? 1 + aspect : 1), f("rx", 0),
                  f("ry", 0), f("rz", 0), f("cx", 0), f("cy", 0), f("alpha", 1),
                  0, 0);
  else if (!r.drew)
    aviutl_lay(r, r.bufs["object"], out.rt, w, h, f("x", 0) + f("ox", 0),
               f("y", 0) + f("oy", 0),
               zoom * f("sx", 1) * (aspect > 0 ? 1 - aspect : 1),
               zoom * f("sy", 1) * (aspect < 0 ? 1 + aspect : 1), f("rz", 0),
               f("alpha", 1), f("cx", 0), f("cy", 0), 0, 0);
  lua_pop(L, 1);
  // Output stays premultiplied sRGB so downstream ToLinear does not unpremultiply twice.
  aviutl_lay(r, out, to, w, h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1, 0, 0);
}

}  // namespace motolii
