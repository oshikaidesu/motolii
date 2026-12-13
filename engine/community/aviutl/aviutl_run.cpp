#include "community/aviutl/aviutl_run.h"

#include <cstring>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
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
#include "base/runtime_errors.h"
#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_fx.h"
#include "community/aviutl/aviutl_load.h"
#include "community/aviutl/aviutl_obj.h"
#include "community/aviutl/aviutl_obj_draw.h"
#include "community/aviutl/aviutl_obj_effect.h"
#include "community/aviutl/aviutl_pixels.h"
#include "community/quickjs/script.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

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

// Custom package.loaders[2] that resolves modules strictly within its immutable
// C++ upvalue search directories (ignoring Lua-mutable package.path) and
// decodes CP932 .lua files to UTF-8 via aviutl_read_file.
int aviutl_lua_loader(lua_State* L) {
  size_t rawLen = 0;
  const char* rawName = luaL_checklstring(L, 1, &rawLen);
  const std::string_view raw(rawName, rawLen);
  if (raw.empty() || raw.find('\0') != std::string_view::npos ||
      raw.find("..") != std::string_view::npos ||
      raw.find('/') != std::string_view::npos ||
      raw.find('\\') != std::string_view::npos ||
      raw.find(':') != std::string_view::npos || raw.front() == '.' ||
      raw.back() == '.') {
    const std::string msg =
        "\n\tinvalid module name '" + std::string(rawName) + "'";
    lua_pushlstring(L, msg.data(), msg.size());
    return 1;
  }
  std::string rel(raw);
  for (char& c : rel)
    if (c == '.') c = '/';
  const int dirsIdx = lua_upvalueindex(1);
  if (!lua_istable(L, dirsIdx)) {
    lua_pushliteral(L, "\n\tno search directories configured");
    return 1;
  }
  std::string tried;
  const size_t nDirs = lua_objlen(L, dirsIdx);
  for (size_t i = 1; i <= nDirs; ++i) {
    lua_rawgeti(L, dirsIdx, static_cast<int>(i));
    const char* dirStr = lua_isstring(L, -1) ? lua_tostring(L, -1) : nullptr;
    std::filesystem::path dirPath =
        dirStr ? std::filesystem::path(dirStr) : std::filesystem::path();
    lua_pop(L, 1);
    if (dirPath.empty()) continue;
    std::error_code bec;
    const auto baseCanon = std::filesystem::weakly_canonical(dirPath, bec);
    if (bec || baseCanon.empty()) continue;
    std::string basePrefix = baseCanon.generic_string();
    while (basePrefix.size() > 1 && basePrefix.back() == '/')
      basePrefix.pop_back();
    if (basePrefix != "/") basePrefix.push_back('/');
    const std::array<std::filesystem::path, 2> candidates = {
        dirPath / (rel + ".lua"),
        dirPath / rel / "init.lua",
    };
    for (const auto& cand : candidates) {
      std::error_code ec;
      const auto candCanon = std::filesystem::weakly_canonical(cand, ec);
      if (!ec && !candCanon.empty()) {
        const std::string candStr = candCanon.generic_string();
        const bool inside =
            candStr.size() > basePrefix.size() &&
            candStr.compare(0, basePrefix.size(), basePrefix) == 0;
        const bool isLua =
            candStr.size() >= 4 &&
            candStr.compare(candStr.size() - 4, 4, ".lua") == 0;
        if (inside && isLua && std::filesystem::is_regular_file(candCanon, ec) &&
            !ec) {
          std::string src = aviutl_read_file(candStr);
          if (src.rfind("\xEF\xBB\xBF", 0) == 0) src.erase(0, 3);
          const std::string chunkName = "@" + candStr;
          if (luaL_loadbuffer(L, src.data(), src.size(), chunkName.c_str()) != 0)
            return lua_error(L);
          return 1;
        }
      }
      tried += "\n\tno file '" + cand.generic_string() + "'";
    }
  }
  lua_pushlstring(L, tried.data(), tried.size());
  return 1;
}

}  // namespace

AviutlRun::~AviutlRun() {
  if (s && s->engine) {
    angleIsf.clear();
    screen_stack_off(*s, isfStack);
  }
  const DawnHost* dawn = (s && s->dawn) ? s->dawn.get() : nullptr;
  auto dropBuf = [&](AviutlBuf& b) { release_wgpu_texture(dawn, b.t); };
  for (auto& [k, b] : bufs) dropBuf(b);
  for (auto& [k, b] : loaded) dropBuf(b);
  for (auto& [k, b] : spare) dropBuf(b);
  bufs.clear();
  loaded.clear();
  spare.clear();
  interops.clear();
  place.reset();
  poly.reset();
  blur.reset();
  release_wgpu_texture(dawn, none);
  release_wgpu_texture(dawn, random);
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
    return report_runtime_error("luajit",
                                "AviUtl2 script " + file + ": " + r->trouble),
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
  // Search path for require: the script's own folder first, then shared shelf
  // folders, then Motolii's built-in AviUtl1 compatibility shims (last so any
  // script-local or user-provided library always wins).
  std::string& path = r->path;
  std::vector<std::filesystem::path> searchDirs;
  auto addSearchDir = [&](const std::filesystem::path& dir) {
    if (dir.empty()) return;
    if (std::find(searchDirs.begin(), searchDirs.end(), dir) ==
        searchDirs.end())
      searchDirs.push_back(dir);
    path += (path.empty() ? "" : ";") + dir.generic_string() + "/?.lua;" +
            dir.generic_string() + "/?/init.lua";
  };
  for (const std::filesystem::path& dir :
       aviutl_shared(std::filesystem::path(file).parent_path()))
    addSearchDir(dir);
  // Also search the script's parent directory (e.g. repo root / sibling folder)
  // and built-in AviUtl1 compat shims (rikky_module, GLShaderKit, easing_aviutl).
  const auto scriptDir = std::filesystem::path(file).parent_path();
  if (scriptDir.has_parent_path()) addSearchDir(scriptDir.parent_path());
  addSearchDir(doc_engine("community/aviutl/compat"));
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
        "local _os, _dbg = os, debug\n"
        "os = { clock = _os.clock, time = _os.time, date = _os.date, difftime = "
        "_os.difftime }\n"
        "debug = { getinfo = _dbg.getinfo }\n"
        "io, dofile, loadfile, newproxy = nil, nil, nil, nil\n"
        "package.loaded.os, package.loaded.io, package.loaded.debug = "
        "os, nil, debug\n"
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
        "package.loadlib, package.cpath, package.searchpath = nil, '', nil\n"
        "if package.loaders then package.loaders[3], package.loaders[4] = nil, nil end\n";
    // Opt-in zero-FFI mode for untrusted scripts (applied after aviutl_globals.lua
    // binds its internal rand bit-cast helper).
    const char* strictEnv = std::getenv("MOTOLII_AVIUTL_STRICT_SANDBOX");
    const bool strictSandbox = strictEnv && std::strcmp(strictEnv, "1") == 0;
    if (luaL_dostring(L, sandbox.c_str()) ||
        luaL_dofile(L, aviutl_globals_path().generic_string().c_str()) ||
        (strictSandbox &&
         luaL_dostring(L,
                       "ffi = nil; package.loaded.ffi = nil; "
                       "package.preload.ffi = nil\n"))) {
      r->trouble = lua_tostring(L, -1);
      lua_pop(L, 1);
    }
    lua_getglobal(L, "package");
    if (lua_istable(L, -1)) {
      lua_pushlstring(L, path.data(), path.size());
      lua_setfield(L, -2, "path");
      lua_getfield(L, -1, "loaders");
      if (lua_istable(L, -1)) {
        lua_newtable(L);
        int idx = 1;
        for (const auto& dir : searchDirs) {
          const std::string ds = dir.generic_string();
          lua_pushlstring(L, ds.data(), ds.size());
          lua_rawseti(L, -2, idx++);
        }
        lua_pushvalue(L, -1);
        lua_setfield(L, LUA_REGISTRYINDEX, "motolii.lua_dirs");
        lua_pushcclosure(L, aviutl_lua_loader, 1);
        lua_rawseti(L, -2, 2);
        // Strip LuaJIT's built-in C/dlopen loaders so scripts cannot load
        // arbitrary native shared libraries via package.cpath.
        lua_pushnil(L), lua_rawseti(L, -2, 3);
        lua_pushnil(L), lua_rawseti(L, -2, 4);
      }
      lua_pop(L, 1);
    }
    lua_pop(L, 1);
  } else if (L) {
    lua_getfield(L, LUA_REGISTRYINDEX, "motolii.lua_dirs");
    if (lua_istable(L, -1)) {
      int n = static_cast<int>(lua_objlen(L, -1));
      for (const auto& dir : searchDirs) {
        const std::string ds = dir.generic_string();
        bool exists = false;
        for (int i = 1; i <= n; ++i) {
          lua_rawgeti(L, -1, i);
          if (lua_isstring(L, -1) && ds == lua_tostring(L, -1)) exists = true;
          lua_pop(L, 1);
          if (exists) break;
        }
        if (!exists) {
          lua_pushlstring(L, ds.data(), ds.size());
          lua_rawseti(L, -2, ++n);
        }
      }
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
      {"putpixel", aviutl_putpixel},
      {"setfont", aviutl_setfont},
      {"draw", aviutl_draw},
      {"drawpoly", aviutl_drawpoly},
      {"effect", aviutl_effect},
      {"getpixeldata", aviutl_getpixeldata},
      {"putpixeldata", aviutl_putpixeldata},
      {"pixeloption", aviutl_pixeloption},
      {"getaudio", aviutl_getaudio},
      {"data", aviutl_data},
      {"module", aviutl_module},
      {"__glshaderkit_draw", aviutl_glshaderkit_draw}};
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
                "putpixeldata rand rand1 randex rx ry rz scene_id screen_h "
                "screen_w "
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
                "obj.rand, obj.rand1, obj.randex, obj.interpolation, "
                "obj.multiobject, obj.getpoint = "
                "rand, rand1, aviutl_randex, aviutl_interpolation, "
                "aviutl_multiobject, aviutl_getpoint");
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
  if (s.dawn) {
    if (!(r->place = DawnPass::create(*s.dawn, "aviutl place",
                                      aviutl_wgsl("aviutl_placing.wgsl").c_str(),
                                      1, 64, {}, &why)))
      r->trouble = "its placing shader: " + why;
    DawnPassOptions polyOpts{};
    polyOpts.mesh = true;
    if (!(r->poly = DawnPass::create(*s.dawn, "aviutl drawpoly",
                                     aviutl_wgsl("aviutl_poly.wgsl").c_str(), 1,
                                     16, polyOpts, &why)))
      r->trouble = "its drawpoly shader: " + why;
    if (!(r->blur = DawnPass::create(*s.dawn, "aviutl blur",
                                     aviutl_wgsl("aviutl_blur.wgsl").c_str(), 1,
                                     16, {}, &why)))
      r->trouble = "its blur shader: " + why;
    r->none = s.dawn->create_texture(
        1, 1, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "aviutl_none");
    const uint32_t zero = 0;
    WGPUTexelCopyTextureInfo dst0{};
    dst0.texture = r->none;
    WGPUTexelCopyBufferLayout lay0{};
    lay0.bytesPerRow = 4;
    lay0.rowsPerImage = 1;
    const WGPUExtent3D ext0{1, 1, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst0, &zero, 4, &lay0, &ext0);

    std::vector<uint16_t> noise(256 * 256);
    std::mt19937 rng(1);
    std::uniform_real_distribution<float> dist(0.f, 1.f);
    for (uint16_t& h : noise) {
      const float v = dist(rng);
      uint32_t bits = 0;
      std::memcpy(&bits, &v, sizeof bits);
      const int exp = (int)((bits >> 23) & 0xFFu) - 127 + 15;
      const uint32_t mant = (bits >> 13) & 0x3FFu;
      h = exp > 0     ? (uint16_t)(((uint32_t)exp << 10) | mant)
          : exp > -10 ? (uint16_t)((0x400u | mant) >> (1 - exp))
                      : 0u;
    }
    r->random = s.dawn->create_texture(
        256, 256, WGPUTextureFormat_R16Float,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "aviutl_random");
    WGPUTexelCopyTextureInfo dst1{};
    dst1.texture = r->random;
    WGPUTexelCopyBufferLayout lay1{};
    lay1.bytesPerRow = 256u * 2u;
    lay1.rowsPerImage = 256;
    const WGPUExtent3D ext1{256, 256, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst1, noise.data(), noise.size() * 2,
                          &lay1, &ext1);
  }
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

void aviutl_draw_step(Stage& s, AviutlRun& r, filament::Texture* from,
                      filament::RenderTarget* to, const ScreenNumbers& numbers,
                      uint32_t w, uint32_t h) {
  r.s = &s, r.target = "framebuffer", r.blend = "none", r.sampler.clear(),
  r.drew = false, r.font = {}, r.numbers = &numbers,
  r.pixelFrom = "object", r.pixelType = "col", r.pixelRead = false;
  for (auto at = r.loaded.begin(); at != r.loaded.end();)
    if (at->first.rfind("text|", 0) == 0 && !r.worded.count(at->first)) {
      release_wgpu_texture(s.dawn.get(), at->second.t);
      at = r.loaded.erase(at);
    } else
      ++at;
  r.worded.clear();
  WGPUTexture fromW = stage_wgpu_of(s, from);
  WGPUTexture toW = stage_wgpu_of(s, to);
  if (!r.place || !fromW || !toW) return screen_place(s, from, to, w, h, nullptr);
  AviutlBuf in{fromW, w, h};
  // A script that draws itself gets the layer's image as its object, at the
  // size it is seen. The object sits at obj.x, obj.y measured from the middle
  // of the frame, and the frame is the stage. This matches AviUtl2, where
  // coordinates start at the middle of the screen (lua.txt, obj.x).
  const bool tight = r.wide && r.seen[2] > r.seen[0] && r.seen[3] > r.seen[1] &&
                     r.box[2] > r.box[0] && r.box[3] > r.box[1];
  const bool multi = r.pieces.size() > 1;
  // Base pixel rectangle of the layer inside (w, h) for tight slicing and
  // individual-object (multi_object) splits.
  double baseL = 0, baseT = 0, baseR = (double)w, baseB = (double)h;
  if (multi && r.hasLayerRect && r.layerRect[2] > 0 && r.layerRect[3] > 0) {
    baseL = std::clamp(r.layerRect[0], 0.0, (double)w);
    baseT = std::clamp(r.layerRect[1], 0.0, (double)h);
    baseR = std::clamp(r.layerRect[0] + r.layerRect[2], baseL + 1.0, (double)w);
    baseB = std::clamp(r.layerRect[1] + r.layerRect[3], baseT + 1.0, (double)h);
  } else if (tight) {
    const double kx = w / (r.box[2] - r.box[0]), ky = h / (r.box[3] - r.box[1]);
    baseL = (r.seen[0] - r.box[0]) * kx;
    baseT = (r.seen[1] - r.box[1]) * ky;
    baseR = (r.seen[2] - r.box[0]) * kx;
    baseB = (r.seen[3] - r.box[1]) * ky;
  }
  const AviutlBuf& frame = aviutl_buf(r, "framebuffer", w, h);
  const bool behind =
      r.behind && s.behindWgpu && r.box[2] > r.box[0] && r.box[3] > r.box[1];
  aviutl_clear(r, frame, behind ? std::max(r.ground, 0) : 0,
               behind && r.ground >= 0);
  if (behind) {
    const double bw = wgpuTextureGetWidth(s.behindWgpu),
                 bh = wgpuTextureGetHeight(s.behindWgpu),
                 kx = bw / std::max(1, s.w), ky = bh / std::max(1, s.h);
    const AviutlBuf all{s.behindWgpu, (uint32_t)bw, (uint32_t)bh};
    const AviutlBuf& there = aviutl_buf(r, "~behind", w, h);
    aviutl_lay(r, all, there.t, w, h, 0, 0, w / ((r.box[2] - r.box[0]) * kx),
               h / ((r.box[3] - r.box[1]) * ky), 0, 1,
               (r.box[0] + r.box[2]) / 2 * kx - bw / 2,
               (r.box[1] + r.box[3]) / 2 * ky - bh / 2, -1, 1);
    const AviutlBuf& toned = aviutl_buf(r, "~behind_srgb", w, h);
    screen_tone_wgpu(s, there.t, toned.t, true);
    aviutl_lay(r, toned, frame.t, w, h, 0, 0, 1, 1, 0, 1, 0, 0, 0, 1);
  }
  const double fps = screen_rate(s);
  const double clipTime = std::max(0.0, numbers(r.file, "clip_time", s.now));
  const double clipLen = std::max(
      1.0 / std::max(fps, 1.0),
      numbers(r.file, "clip_length", std::max(s.now, 1.0)));
  r.clipTime = clipTime;
  r.clipLength = clipLen;
  const double curFrame = std::round(clipTime * fps);
  // Keep totalframe >= 2 so `obj.frame / (obj.totalframe - 1)` never divides by 0.
  const double totalFrames = std::max(2.0, std::round(clipLen * fps) + 1.0);
  const double layerNum = numbers(r.file, "aviutl.layer", 1);
  const size_t pieceCount = multi ? r.pieces.size() : 1;
  std::string trouble = r.trouble;
  lua_State* L = r.L;
  if (trouble.empty()) {
    // Install this script's own obj, its time limit clock (used by aviutl_late)
    // and its require path into the Lua state, which other scripts on the layer
    // share.
    lua_rawgeti(L, LUA_REGISTRYINDEX, r.obj), lua_setglobal(L, "obj");
    lua_pushlightuserdata(L, &r),
        lua_setfield(L, LUA_REGISTRYINDEX, "motolii.run");
    lua_getglobal(L, "package");
    if (lua_istable(L, -1)) {
      lua_pushliteral(L, "path");
      lua_pushstring(L, r.path.c_str());
      lua_rawset(L, -3);
    }
    lua_pop(L, 1);
    // The current parameter values, as text. If they equal the values of a run
    // that was stopped for taking too long, the script is not run again.
    std::string with;
    for (const AviutlVar& v : r.vars) {
      if (v.kind == "text")
        with += (r.words && *r.words ? (*r.words)(r.file, v.var, v.expr) : v.expr) + ",";
      else
        with += std::to_string(numbers(r.file, v.var, NAN)) + ",";
    }
    if (with == r.late) {
      trouble = aviutl_too_long;
    } else {
      r.until =
          std::chrono::steady_clock::now() + std::chrono::milliseconds(5000);
      for (size_t pieceIdx = 0; pieceIdx < pieceCount && trouble.empty();
           ++pieceIdx) {
        r.target = "framebuffer", r.blend = "none", r.sampler.clear(),
        r.drew = false, r.pixelFrom = "object", r.pixelTo = "object",
        r.pixelType = "col", r.pixelRead = false, r.pixelDirty = false;
        const std::array<float, 4> uv =
            multi ? r.pieces[pieceIdx] : std::array<float, 4>{0.f, 0.f, 1.f, 1.f};
        const long left =
            (multi || tight) ? std::lround(baseL + uv[0] * (baseR - baseL)) : 0;
        const long top =
            (multi || tight) ? std::lround(baseT + uv[1] * (baseB - baseT)) : 0;
        const uint32_t ow =
            (multi || tight)
                ? (uint32_t)std::max(
                      1L, std::lround(baseL + uv[2] * (baseR - baseL)) - left)
                : w;
        const uint32_t oh =
            (multi || tight)
                ? (uint32_t)std::max(
                      1L, std::lround(baseT + uv[3] * (baseB - baseT)) - top)
                : h;
        const double atX = left + ow / 2.0 - w / 2.0,
                     atY = top + oh / 2.0 - h / 2.0;
        const double layerCX =
            multi ? (baseL + baseR) / 2.0 - w / 2.0 : atX;
        const double layerCY =
            multi ? (baseT + baseB) / 2.0 - h / 2.0 : atY;
        // Individual objects carry each piece's offset from the layer center in
        // obj.ox/oy (matching AviUtl1/2 lua.txt so spacing and circular layout
        // scripts read the piece's natural position from obj.ox/oy).
        const double relX = atX - layerCX, relY = atY - layerCY;
        const AviutlBuf& object = aviutl_buf(r, "object", ow, oh);
        aviutl_lay(r, in, object.t, ow, oh, -atX, -atY, 1, 1, 0, 1, 0, 0, -1, 1,
                   0, 0);
        // Default AviUtl1 track0..3 and check0 before aviutl_set overwrites
        // declared directives so shared helper libraries can probe them safely.
        lua_rawgeti(L, LUA_REGISTRYINDEX, r.obj);
        lua_pushnumber(L, 0), lua_setfield(L, -2, "track0");
        lua_pushnumber(L, 0), lua_setfield(L, -2, "track1");
        lua_pushnumber(L, 0), lua_setfield(L, -2, "track2");
        lua_pushnumber(L, 0), lua_setfield(L, -2, "track3");
        lua_pushboolean(L, 0), lua_setfield(L, -2, "check0");
        lua_pop(L, 1);
        // Scripts mutate parameter globals (e.g. `delay = delay * 0.01`), so
        // re-seed parameter globals before every piece.
        for (const AviutlVar& v : r.vars)
          aviutl_set(
              L, v,
              [&](const std::string& k) {
                return numbers(r.file, k,
                               r.usual.count(k) ? r.usual[k] : v.usual);
              },
              0,
              [&](const std::string& k, const std::string& def) {
                return r.words && *r.words ? (*r.words)(r.file, k, def) : def;
              });
        lua_rawgeti(L, LUA_REGISTRYINDEX, r.obj);
        lua_setglobal(L, "obj");
        lua_getglobal(L, "obj");
        const std::pair<const char*, double> values[] = {
            {"ox", relX},
            {"oy", relY},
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
            {"x", layerCX},
            {"y", layerCY},
            {"z", 0},
            {"w", (double)ow},
            {"h", (double)oh},
            {"screen_w", (double)s.w},
            {"screen_h", (double)s.h},
            {"framerate", fps},
            {"frame", curFrame},
            {"time", clipTime},
            {"totalframe", totalFrames},
            {"totaltime", clipLen},
            {"layer", layerNum},
            {"index", (double)pieceIdx},
            {"num", (double)pieceCount},
            {"id", 1},
            {"effect_id", 1},
            {"frame_s", 0},
            {"frame_e", totalFrames - 1},
            {"effect_layer", 1},
            {"originframe", 0},
            {"scene_id", 0}};
        for (const auto& [n, v] : values)
          lua_pushnumber(L, v), lua_setfield(L, -2, n);
        lua_pop(L, 1);
        lua_sethook(L, aviutl_late, LUA_MASKCOUNT, 100000);
        lua_rawgeti(L, LUA_REGISTRYINDEX, r.chunk);
        if (lua_pcall(L, 0, 0, 0))
          trouble = lua_tostring(L, -1) ? lua_tostring(L, -1) : "?",
          lua_pop(L, 1);
        lua_sethook(L, nullptr, 0, 0);
        if (!trouble.empty()) break;
        aviutl_pixel_flush(r);
        // Read from the registry-pinned obj table via rawget so user scripts
        // setting `obj = nil` or `obj.alpha = nil` never invoke __index outside
        // lua_pcall.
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
        const AviutlBuf& fb = r.bufs["framebuffer"];
        if (!r.drew && r.poly &&
            (f("rx", 0) != 0 || f("ry", 0) != 0 || f("oz", 0) != 0))
          aviutl_placed(r, r.bufs["object"], fb, f("x", 0) + f("ox", 0),
                        f("y", 0) + f("oy", 0), f("oz", 0),
                        zoom * f("sx", 1) * (aspect > 0 ? 1 - aspect : 1),
                        zoom * f("sy", 1) * (aspect < 0 ? 1 + aspect : 1),
                        f("rx", 0), f("ry", 0), f("rz", 0), f("cx", 0),
                        f("cy", 0), f("alpha", 1), 0, 0);
        else if (!r.drew)
          aviutl_lay(r, r.bufs["object"], fb.t, w, h, f("x", 0) + f("ox", 0),
                     f("y", 0) + f("oy", 0),
                     zoom * f("sx", 1) * (aspect > 0 ? 1 - aspect : 1),
                     zoom * f("sy", 1) * (aspect < 0 ? 1 + aspect : 1),
                     f("rz", 0), f("alpha", 1), f("cx", 0), f("cy", 0), 0, 0);
        lua_pop(L, 1);
      }
      r.until = std::chrono::steady_clock::time_point::max();
      if (trouble.find(aviutl_too_long) != std::string::npos) r.late = with;
    }
  }
  // On failure the layer's image is passed through unchanged and the reason is
  // printed once.
  if (!trouble.empty()) {
    if (r.said.insert(trouble).second)
      report_runtime_error("luajit", "AviUtl2 script " + r.file +
                                         " stopped: " + trouble.substr(0, 400));
    return aviutl_lay(r, in, toW, w, h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1);
  }
  // Output stays premultiplied sRGB so downstream ToLinear does not unpremultiply twice.
  aviutl_lay(r, r.bufs["framebuffer"], toW, w, h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1,
             0, 0);
}

}  // namespace motolii
