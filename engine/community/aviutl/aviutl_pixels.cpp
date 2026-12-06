#include "community/aviutl/aviutl_pixels.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <lua.hpp>
#include <string>
#include <utility>
#include <vector>

#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;
namespace backend = filament::backend;

namespace {

AviutlBuf aviutl_bytes(AviutlRun& r, uint32_t w, uint32_t h) {
  AviutlBuf b;
  b.w = w, b.h = h;
  b.t = r.s->dawn->create_texture(
      w, h, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
          WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst,
      "aviutl_bytes");
  return b;
}
void aviutl_let_go(AviutlRun& r, const AviutlBuf& b) {
  OwnedTexture drop(r.s ? r.s->dawn.get() : nullptr, b.t);
}
void aviutl_swap(std::vector<uint8_t>& p) {
  for (size_t i = 0; i + 3 < p.size(); i += 4) std::swap(p[i], p[i + 2]);
}
bool aviutl_read(AviutlRun& r, const std::string& target,
                 std::vector<uint8_t>& p, uint32_t& w, uint32_t& h) {
  if (!r.s || !r.s->dawn || !r.bufs.count(target) || !r.bufs[target].t)
    return false;
  const AviutlBuf& from = r.bufs[target];
  const AviutlBuf b = aviutl_bytes(r, from.w, from.h);
  aviutl_lay(r, from, b.t, b.w, b.h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1, 0, 2);
  p.assign((size_t)b.w * b.h * 4, 0);
  r.s->dawn->readback_rgba8(b.t, b.w, b.h, p.data());
  aviutl_let_go(r, b);
  return w = b.w, h = b.h, true;
}

}  // namespace

int aviutl_getpixeldata(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  aviutl_pixel_flush(r);
  const int argc = lua_gettop(L);
  std::string rawTarget = lua_isstring(L, 1) ? lua_tostring(L, 1) : "";
  std::string order;
  // AviUtl1 calling forms:
  //   obj.getpixeldata()          -> ("object", "bgra")
  //   obj.getpixeldata("alloc")   -> fresh BGRA copy of current object
  //   obj.getpixeldata("work")    -> ("tempbuffer", "bgra")
  //   obj.getpixeldata("rgba"|"bgra") -> ("object", order)
  if (argc == 0 || rawTarget.empty()) {
    rawTarget = "object";
    order = "bgra";
  } else if (rawTarget == "alloc") {
    rawTarget = "object";
    order = lua_isstring(L, 2) ? lua_tostring(L, 2) : "bgra";
  } else if (rawTarget == "rgba" || rawTarget == "bgra") {
    order = rawTarget;
    rawTarget = "object";
  } else {
    if (rawTarget == "work") {
      rawTarget = "tempbuffer";
      if (!r.bufs.count("tempbuffer") && r.bufs.count("object")) {
        aviutl_clear(
            r, aviutl_buf(r, "tempbuffer", r.bufs["object"].w, r.bufs["object"].h),
            0, false);
      }
      order = lua_isstring(L, 2) ? lua_tostring(L, 2) : "bgra";
    } else {
      order = lua_isstring(L, 2) ? lua_tostring(L, 2) : "rgba";
    }
  }
  const std::string target = aviutl_name(rawTarget);
  if (order != "rgba" && order != "bgra")
    return aviutl_no(L, "obj.getpixeldata as " + order);
  if (target != "object" && target != "tempbuffer" &&
      target.rfind("cache:", 0) != 0)
    return aviutl_no(L, "obj.getpixeldata of " + target);
  std::vector<uint8_t> p;
  uint32_t w = 0, h = 0;
  if (!aviutl_read(r, target, p, w, h))
    return lua_pushnil(L), lua_pushinteger(L, 0), lua_pushinteger(L, 0), 3;
  if (order == "bgra") aviutl_swap(p);
  uint8_t* copy = (uint8_t*)lua_newuserdata(L, p.size() + 1);
  std::copy(p.begin(), p.end(), copy), copy[p.size()] = order == "bgra";
  return lua_pushinteger(L, w), lua_pushinteger(L, h), 3;
}

void aviutl_pixel_flush(AviutlRun& r) {
  if (!r.pixelDirty || r.pixelW == 0 || r.pixelH == 0 || !r.s || !r.s->dawn ||
      r.pixelSeen.size() < (size_t)r.pixelW * r.pixelH * 4) {
    r.pixelDirty = false;
    return;
  }
  const AviutlBuf img = aviutl_bytes(r, r.pixelW, r.pixelH);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = img.t;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = r.pixelW * 4u;
  layout.rowsPerImage = r.pixelH;
  const WGPUExtent3D ext{r.pixelW, r.pixelH, 1};
  wgpuQueueWriteTexture(r.s->dawn_queue(), &dst, r.pixelSeen.data(),
                        (size_t)r.pixelW * r.pixelH * 4, &layout, &ext);
  const AviutlBuf& to = aviutl_buf(r, r.pixelTo, r.pixelW, r.pixelH);
  aviutl_lay(r, img, to.t, to.w, to.h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1, 0, 1);
  aviutl_let_go(r, img);
  r.pixelDirty = false;
}

void aviutl_invert_pixels(AviutlRun& r, bool invertAlpha, bool invertRgb) {
  aviutl_pixel_flush(r);
  std::vector<uint8_t> p;
  uint32_t w = 0, h = 0;
  if (!aviutl_read(r, "object", p, w, h) || w == 0 || h == 0) return;
  for (size_t i = 0; i + 3 < p.size(); i += 4) {
    if (invertAlpha) {
      const uint8_t prevA = p[i + 3];
      p[i + 3] = (uint8_t)(255 - prevA);
      // Pixels that were fully transparent have zeroed RGB; fill white so
      // inverted alpha masks (e.g. sigma_objanm_core invert_opacity) are valid.
      if (prevA == 0 && p[i + 3] > 0) p[i] = p[i + 1] = p[i + 2] = 255;
    }
    if (invertRgb) {
      p[i] = (uint8_t)(255 - p[i]);
      p[i + 1] = (uint8_t)(255 - p[i + 1]);
      p[i + 2] = (uint8_t)(255 - p[i + 2]);
    }
  }
  const AviutlBuf img = aviutl_bytes(r, w, h);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = img.t;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = w * 4u;
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(r.s->dawn_queue(), &dst, p.data(), p.size(), &layout,
                        &ext);
  const AviutlBuf& to = aviutl_buf(r, "object", w, h);
  aviutl_lay(r, img, to.t, to.w, to.h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1, 0, 1);
  aviutl_let_go(r, img);
  r.pixelRead = false;
}

int aviutl_pixeloption(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  const std::string n = aviutl_str(L, 1);
  if (n == "get") {
    aviutl_pixel_flush(r);
    r.pixelFrom = aviutl_name(aviutl_str(L, 2)), r.pixelRead = false;
  } else if (n == "put") {
    aviutl_pixel_flush(r);
    r.pixelTo = aviutl_name(aviutl_str(L, 2));
    if (r.pixelTo != r.pixelFrom) r.pixelRead = false;
  } else if (n == "type")
    r.pixelType = aviutl_str(L, 2);
  else if (n != "blend")
    return aviutl_no(L, "obj.pixeloption " + n);
  return 0;
}
int aviutl_getpixel(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  if (!lua_gettop(L))
    return lua_pushinteger(L, r.bufs[r.pixelFrom].w),
           lua_pushinteger(L, r.bufs[r.pixelFrom].h), 2;
  if (!r.pixelRead)
    r.pixelRead = true, r.pixelW = r.pixelH = 0,
    aviutl_read(r, r.pixelFrom, r.pixelSeen, r.pixelW, r.pixelH);
  const long x = (long)std::floor(aviutl_num(L, 1)),
             y = (long)std::floor(aviutl_num(L, 2));
  const std::string kind =
      lua_isstring(L, 3) ? lua_tostring(L, 3) : r.pixelType;
  if (x < 0 || y < 0 || x >= (long)r.pixelW || y >= (long)r.pixelH) {
    if (kind == "rgb")
      return lua_pushinteger(L, 0), lua_pushinteger(L, 0),
             lua_pushinteger(L, 0), lua_pushnumber(L, 0), 4;
    return lua_pushinteger(L, 0), lua_pushnumber(L, 0), 2;
  }
  const uint8_t* p =
      r.pixelSeen.data() + ((size_t)y * r.pixelW + (size_t)x) * 4;
  if (kind == "rgb")
    return lua_pushinteger(L, p[0]), lua_pushinteger(L, p[1]),
           lua_pushinteger(L, p[2]), lua_pushnumber(L, p[3] / 255.0), 4;
  return lua_pushinteger(L, (p[0] << 16) | (p[1] << 8) | p[2]),
         lua_pushnumber(L, p[3] / 255.0), 2;
}

int aviutl_putpixel(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  if (!r.pixelRead) {
    r.pixelRead = true, r.pixelW = r.pixelH = 0;
    aviutl_read(r, r.pixelTo, r.pixelSeen, r.pixelW, r.pixelH);
  }
  const long x = (long)std::floor(aviutl_num(L, 1)),
             y = (long)std::floor(aviutl_num(L, 2));
  if (x < 0 || y < 0 || x >= (long)r.pixelW || y >= (long)r.pixelH) return 0;
  uint8_t* p = r.pixelSeen.data() + ((size_t)y * r.pixelW + (size_t)x) * 4;
  const auto clampByte = [](double v) {
    return (uint8_t)std::clamp<int>((int)std::lround(v), 0, 255);
  };
  if (lua_gettop(L) >= 5 || r.pixelType == "rgb") {
    p[0] = clampByte(aviutl_num(L, 3, 0));
    p[1] = clampByte(aviutl_num(L, 4, 0));
    p[2] = clampByte(aviutl_num(L, 5, 0));
    const double a = aviutl_num(L, 6, 255);
    p[3] = a <= 1.0 ? clampByte(a * 255.0) : clampByte(a);
  } else {
    const int col = (int)aviutl_num(L, 3, 0);
    p[0] = (uint8_t)((col >> 16) & 255);
    p[1] = (uint8_t)((col >> 8) & 255);
    p[2] = (uint8_t)(col & 255);
    p[3] = clampByte(aviutl_num(L, 4, 1.0) * 255.0);
  }
  r.pixelDirty = true;
  return 0;
}

int aviutl_putpixeldata(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  aviutl_pixel_flush(r);
  r.pixelRead = false;
  // AviUtl1 calling form: obj.putpixeldata(userdata[, w, h[, order]])
  const bool omitTarget = lua_type(L, 1) == LUA_TUSERDATA;
  std::string rawTarget = omitTarget ? "object" : aviutl_str(L, 1);
  if (rawTarget == "work") rawTarget = "tempbuffer";
  const std::string target = aviutl_name(rawTarget);
  if (target != "object" && target != "tempbuffer" &&
      target.rfind("cache:", 0) != 0)
    return aviutl_no(L, "obj.putpixeldata into " + target);
  const int dataIdx = omitTarget ? 1 : 2;
  if (lua_type(L, dataIdx) != LUA_TUSERDATA)
    return aviutl_no(
        L, "obj.putpixeldata of a " + std::string(luaL_typename(L, dataIdx)));
  const uint8_t* data = (const uint8_t*)lua_touserdata(L, dataIdx);
  const size_t rawLen = lua_objlen(L, dataIdx);
  if (!data || rawLen <= 1) return 0;
  const size_t held = rawLen - 1;
  uint32_t w = (uint32_t)aviutl_num(L, dataIdx + 1, 0),
           h = (uint32_t)aviutl_num(L, dataIdx + 2, 0);
  if ((!w || !h) && r.bufs.count(target)) {
    w = r.bufs[target].w;
    h = r.bufs[target].h;
  }
  if ((!w || !h) && r.bufs.count("object")) {
    w = r.bufs["object"].w;
    h = r.bufs["object"].h;
  }
  // Never read more than the userdata holds.
  if (!data || !w || !h || w > 8192 || h > 8192 || (size_t)w * h * 4 > held)
    return 0;
  const int orderIdx = omitTarget ? (lua_isstring(L, 2) ? 2 : 4) : 5;
  const std::string order = lua_isstring(L, orderIdx) ? lua_tostring(L, orderIdx)
                            : data[held]              ? "bgra"
                                                      : "rgba";
  std::vector<uint8_t> p(data, data + (size_t)w * h * 4);
  if (order == "bgra") aviutl_swap(p);
  const AviutlBuf img = aviutl_bytes(r, w, h);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = img.t;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = w * 4u;
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(r.s->dawn_queue(), &dst, p.data(), p.size(), &layout,
                        &ext);
  const AviutlBuf& to = aviutl_buf(r, target, w, h);
  aviutl_lay(r, img, to.t, to.w, to.h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1, 0, 1);
  aviutl_let_go(r, img);
  return 0;
}

int aviutl_glshaderkit_draw(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  if (!r.s || !r.s->dawn) return 0;
  const std::string path = luaL_checkstring(L, 1);
  const bool forceReload = lua_toboolean(L, 2) != 0;
  const uint32_t w =
      (uint32_t)std::clamp<double>(aviutl_num(L, 3, 1), 1.0, 8192.0);
  const uint32_t h =
      (uint32_t)std::clamp<double>(aviutl_num(L, 4, 1), 1.0, 8192.0);
  const AviutlGlslShader& sh = aviutl_glsl_shader(path, forceReload);
  if (sh.wgsl.empty())
    return aviutl_no(L, "GLShaderKit " + path + ": " + sh.why.substr(0, 240));
  const std::string passKey = "glsk:" + path;
  if (forceReload) r.interops.erase(passKey);
  std::unique_ptr<DawnPass>& pass = r.interops[passKey];
  if (!pass) {
    std::string why;
    pass = DawnPass::create(*r.s->dawn, path.c_str(), sh.wgsl.c_str(),
                            sh.textureCount, sh.uboBytes, {}, &why);
    if (!pass)
      return aviutl_no(L, "GLShaderKit DawnPass: " + why.substr(0, 240));
  }
  // Upload input textures bound via GLShaderKit.setTexture2D(unit, data, tw, th).
  std::vector<WGPUTexture> texs((size_t)std::max(0, sh.textureCount), r.none);
  std::vector<AviutlBuf> ownedTex;
  if (lua_istable(L, 5)) {
    for (int unit = 0; unit < sh.textureCount; ++unit) {
      lua_rawgeti(L, 5, unit);
      if (lua_istable(L, -1)) {
        lua_getfield(L, -1, "data");
        lua_getfield(L, -2, "w");
        lua_getfield(L, -3, "h");
        const uint32_t tw = (uint32_t)aviutl_num(L, -2, 0);
        const uint32_t th = (uint32_t)aviutl_num(L, -1, 0);
        if (lua_type(L, -3) == LUA_TUSERDATA && tw > 0 && th > 0 &&
            tw <= 8192 && th <= 8192) {
          const uint8_t* src = (const uint8_t*)lua_touserdata(L, -3);
          const size_t rawLen = lua_objlen(L, -3);
          const size_t held = rawLen > 1 ? rawLen - 1 : 0;
          if (src && rawLen > 1 && (size_t)tw * th * 4 <= held) {
            std::vector<uint8_t> rgba(src, src + (size_t)tw * th * 4);
            if (src[held]) aviutl_swap(rgba);
            AviutlBuf tb = aviutl_bytes(r, tw, th);
            WGPUTexelCopyTextureInfo dst{};
            dst.texture = tb.t;
            WGPUTexelCopyBufferLayout lay{};
            lay.bytesPerRow = tw * 4u;
            lay.rowsPerImage = th;
            const WGPUExtent3D ext{tw, th, 1};
            wgpuQueueWriteTexture(r.s->dawn_queue(), &dst, rgba.data(),
                                  rgba.size(), &lay, &ext);
            texs[(size_t)unit] = tb.t;
            ownedTex.push_back(tb);
          }
        }
        lua_pop(L, 3);
      }
      lua_pop(L, 1);
    }
  }
  // Pack uniform buffer from Lua uniforms table using reflected Tint offsets.
  std::vector<uint8_t> ubo(sh.uboBytes, 0);
  if (sh.uboBytes > 0 && lua_istable(L, 6)) {
    for (const AviutlGlslUniform& u : sh.uniforms) {
      lua_getfield(L, 6, u.name.c_str());
      if (lua_istable(L, -1)) {
        lua_getfield(L, -1, "vals");
        lua_getfield(L, -2, "transpose");
        const bool transpose = lua_toboolean(L, -1) != 0;
        if (lua_istable(L, -2)) {
          const int n = (int)lua_objlen(L, -2);
          auto writeScalar = [&](uint32_t off, double val) {
            if (off + 4 > ubo.size()) return;
            if (u.kind == 1) {
              const int32_t iv = (int32_t)std::llround(val);
              std::memcpy(ubo.data() + off, &iv, 4);
            } else if (u.kind == 2) {
              const uint32_t uv = (uint32_t)std::max(0.0, std::floor(val));
              std::memcpy(ubo.data() + off, &uv, 4);
            } else {
              const float fv = (float)val;
              std::memcpy(ubo.data() + off, &fv, 4);
            }
          };
          if (u.cols > 1 && u.rows > 1) {
            for (int c = 0; c < u.cols; ++c) {
              for (int row = 0; row < u.rows; ++row) {
                const int idx1 =
                    (transpose ? (row * u.cols + c) : (c * u.rows + row)) + 1;
                if (idx1 <= n) {
                  lua_rawgeti(L, -2, idx1);
                  writeScalar(u.offset + (uint32_t)c * u.colStride +
                                  (uint32_t)row * 4u,
                              aviutl_num(L, -1, 0));
                  lua_pop(L, 1);
                }
              }
            }
          } else if (u.cols > 1 && u.rows == 1) {
            for (int c = 0; c < u.cols && c + 1 <= n; ++c) {
              lua_rawgeti(L, -2, c + 1);
              writeScalar(u.offset + (uint32_t)c * u.colStride,
                          aviutl_num(L, -1, 0));
              lua_pop(L, 1);
            }
          } else {
            for (int row = 0; row < u.rows && row + 1 <= n; ++row) {
              lua_rawgeti(L, -2, row + 1);
              writeScalar(u.offset + (uint32_t)row * 4u, aviutl_num(L, -1, 0));
              lua_pop(L, 1);
            }
          }
        }
        lua_pop(L, 2);
      }
      lua_pop(L, 1);
    }
  }
  const AviutlBuf outTex = aviutl_bytes(r, w, h);
  DawnDrawOptions opts{};
  opts.uniform_data = ubo.empty() ? nullptr : ubo.data();
  opts.uniform_bytes = sh.uboBytes;
  opts.clear_target = true;
  opts.blend_override = -1;
  pass->draw_ex(*r.s->dawn, texs.empty() ? nullptr : texs.data(),
                (int)texs.size(), outTex.t, opts);
  if (lua_type(L, 7) == LUA_TUSERDATA) {
    uint8_t* dst = (uint8_t*)lua_touserdata(L, 7);
    const size_t rawLen = lua_objlen(L, 7);
    const size_t held = rawLen > 1 ? rawLen - 1 : 0;
    if (dst && rawLen > 1 && (size_t)w * h * 4 <= held) {
      std::vector<uint8_t> read((size_t)w * h * 4, 0);
      r.s->dawn->readback_rgba8(outTex.t, w, h, read.data());
      if (dst[held]) aviutl_swap(read);
      std::memcpy(dst, read.data(), read.size());
    }
  } else {
    const AviutlBuf& to = aviutl_buf(r, "object", w, h);
    aviutl_lay(r, outTex, to.t, to.w, to.h, 0, 0, 1, 1, 0, 1, 0, 0, -1, 1, 0, 1);
  }
  aviutl_let_go(r, outTex);
  for (const AviutlBuf& tb : ownedTex) aviutl_let_go(r, tb);
  return 0;
}

}  // namespace motolii
