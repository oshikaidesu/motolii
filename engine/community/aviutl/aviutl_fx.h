#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_FX_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_FX_H_
// Runs an AviUtl2 LuaJIT script as a per-layer effect over RGBA16F buffers.
#include <array>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <lua.hpp>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "community/aviutl/aviutl.h"
#include "gpu/dawn_pass.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct AviutlBuf {
  WGPUTexture t = nullptr;
  uint32_t w = 0, h = 0;
};

struct AviutlCalled {
  int chunk = LUA_NOREF;
  std::vector<AviutlVar> vars;
  std::map<std::string, double> usual;
};

struct AviutlRun {
  std::string file, own, all, trouble;
  std::vector<AviutlVar> vars;
  std::map<std::string, double> usual;
  // Jointly owned so removing the first script keeps L alive for sibling scripts.
  std::shared_ptr<lua_State> ownedLua;
  lua_State* L = nullptr;
  int chunk = LUA_NOREF, obj = LUA_NOREF;
  std::string path;
  std::map<std::string, AviutlBuf> bufs;
  std::map<std::string, AviutlBuf> loaded;
  // Released buffers pooled by (w, h) for frame-to-frame reuse.
  std::multimap<std::pair<uint32_t, uint32_t>, AviutlBuf> spare;
  std::map<std::string, std::unique_ptr<DawnPass>> interops;
  std::map<std::string, std::string> hlsls;
  std::unique_ptr<DawnPass> place, poly, blur;
  WGPUTexture none = nullptr, random = nullptr;
  // Deduplicates stderr errors.
  std::set<std::string> said;
  std::chrono::steady_clock::time_point until =
      std::chrono::steady_clock::time_point::max();
  // Param signature that timed out; optional distinguishes empty params from none.
  std::optional<std::string> late;
  Stage* s = nullptr;
  std::string target, blend, sampler;
  bool drew = false;
  // True if the script reads the stage framebuffer behind the layer.
  bool behind = false;
  // Effect image bounds {x0, y0, x1, y1} in stage points.
  double box[4] = {0, 0, 0, 0};
  // Stage background as 0xRRGGBB, or -1 if none.
  int ground = -1;
  // True if the script draws into stage coordinates (obj.draw / drawpoly).
  bool wide = false;
  const ScreenNumbers* numbers = nullptr;
  const std::function<std::vector<float>(const std::string&, const std::string&,
                                         bool, int)>* sounds = nullptr;
  const std::function<std::string(const std::string&, const std::string&,
                                  const std::string&)>* words = nullptr;
  std::vector<std::string> chain;
  std::string pixelFrom = "object", pixelTo = "object", pixelType = "col";
  std::vector<uint8_t> pixelSeen;
  uint32_t pixelW = 0, pixelH = 0;
  bool pixelRead = false;
  bool pixelDirty = false;
  int at = 0;
  double seen[4] = {0, 0, 0, 0};
  // Tight layer rect {x, y, w, h} and split sub-rects [u0, v0, u1, v1].
  double layerRect[4] = {0, 0, 0, 0};
  bool hasLayerRect = false;
  std::vector<std::array<float, 4>> pieces;
  std::string layerText;
  double clipTime = 0, clipLength = 1;
  std::map<std::string, std::shared_ptr<struct AnglePluginRun>> angleIsf;
  ScreenStack isfStack;
  struct {
    std::string name;
    double size = 48, deco = 0, colour = 0xffffff, edge = 0;
    bool bold = false, italic = false;
  } font;
  // Text image keys drawn this frame; stale keys release next frame.
  std::set<std::string> worded;
  std::map<std::string, AviutlCalled> called;
  ~AviutlRun();
};

// LuaJIT skips hooks inside compiled loops, so obj.* calls also check deadline.
extern const char* const aviutl_too_long;
// Switches to a line hook on timeout so pcall cannot swallow the error.
void aviutl_late(lua_State* L, lua_Debug*);
AviutlRun& aviutl_of(lua_State* L);
std::string aviutl_name(std::string n);
// 0 keeps current size; clamps to 1..8192 and recycles replaced buffers to r.spare.
AviutlBuf& aviutl_buf(AviutlRun& r, const std::string& name, uint32_t w = 0,
                      uint32_t h = 0);
void aviutl_lay(AviutlRun& r, const AviutlBuf& from, WGPUTexture to,
                uint32_t w, uint32_t h, double ox, double oy, double sx,
                double sy, double rz, double alpha, double cx, double cy,
                int blend, int sampler, float way = 0, float as = 0);
void aviutl_copy(AviutlRun& r, const std::string& to, const std::string& from);
void aviutl_clear(AviutlRun& r, const AviutlBuf& b, double colour, bool opaque);
bool aviutl_old(const AviutlVar& v);
int aviutl_no(lua_State* L, const std::string& what);
std::string aviutl_str(lua_State* L, int i);
double aviutl_num(lua_State* L, int i, double otherwise = 0);
// Returns all aviutl_scripts/<pkg>/Script search dirs (cached by dir mtime).
std::vector<std::filesystem::path> aviutl_shared(
    const std::filesystem::path& dir);
DawnPass* aviutl_interop(AviutlRun& r, const std::string& name, bool clip,
                         std::string& why,
                         const AviutlShader** built = nullptr);

inline DawnBlend aviutl_dawn_blend(int blend) {
  if (blend < 0) return DawnBlend::Replace;
  switch (blend) {
    case 1: return DawnBlend::Add;
    case 2: return DawnBlend::Mask;
    case 3: return DawnBlend::Erase;
    case 4: return DawnBlend::AlphaAdd;
    case 5: return DawnBlend::Screen;
    case 6: return DawnBlend::Multiply;
    default: return DawnBlend::AlphaOver;
  }
}

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_FX_H_
