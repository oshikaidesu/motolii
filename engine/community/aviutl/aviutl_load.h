#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_LOAD_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_LOAD_H_
// AviUtl2 `obj.load` implementation (figures, images, tempbuffer, framebuffer, text).
#include <lua.hpp>
#include <string>

#include "community/aviutl/aviutl_fx.h"

namespace motolii {

// Loads and mtime-caches an image beside the script via ThorVG.
const AviutlBuf* aviutl_image(AviutlRun& r, std::string file);
int aviutl_load(lua_State* L);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_LOAD_H_
