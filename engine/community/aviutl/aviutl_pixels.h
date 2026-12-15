#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_PIXELS_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_PIXELS_H_
// AviUtl Lua pixel readback/upload bridge (straight RGBA/BGRA userdata + GLShaderKit).
#include <lua.hpp>

namespace motolii {

struct AviutlRun;

// Rejects raw ffi.new pointers; userdata stores pixel order in trailing byte.
int aviutl_getpixeldata(lua_State* L);
int aviutl_pixeloption(lua_State* L);
int aviutl_getpixel(lua_State* L);
int aviutl_putpixel(lua_State* L);
void aviutl_pixel_flush(AviutlRun& r);
void aviutl_invert_pixels(AviutlRun& r, bool invertAlpha, bool invertRgb);
int aviutl_putpixeldata(lua_State* L);
int aviutl_glshaderkit_draw(lua_State* L);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_PIXELS_H_
