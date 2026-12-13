#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_OBJ_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_OBJ_H_
// Lua obj.* runtime functions for the AviUtl script adapter.
#include <lua.hpp>

namespace motolii {

int aviutl_module(lua_State* L);
// Monotonic 100 ns tick clock standing in for kernel32 QueryPerformanceCounter.
int aviutl_ticks(lua_State* L);
int aviutl_pixelshader(lua_State* L);
int aviutl_clearbuffer(lua_State* L);
int aviutl_copybuffer(lua_State* L);
int aviutl_setoption(lua_State* L);
int aviutl_getoption(lua_State* L);
int aviutl_getinfo(lua_State* L);
int aviutl_getvalue(lua_State* L);
int aviutl_getaudio(lua_State* L);
// Always returns nil; scripts fall back to parameter-driven drawing.
int aviutl_data(lua_State* L);
// Generates default anchor points since interactive canvas anchor handles are not wired yet.
int aviutl_setanchor(lua_State* L);
int aviutl_setfont(lua_State* L);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_OBJ_H_
