#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_OBJ_DRAW_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_OBJ_DRAW_H_
// AviUtl Lua `obj.draw` and `obj.drawpoly` mesh placement.
#include <lua.hpp>

#include "community/aviutl/aviutl_fx.h"

namespace motolii {

// Places an image in 3D depth with XYZ rotation around (cx, cy).
void aviutl_placed(AviutlRun& r, const AviutlBuf& from, const AviutlBuf& to,
                   double x, double y, double z, double sx, double sy,
                   double rx, double ry, double rz, double cx, double cy,
                   double fade, int way, int sampler);
int aviutl_draw(lua_State* L);
int aviutl_drawpoly(lua_State* L);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_OBJ_DRAW_H_
