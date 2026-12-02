// Verifies regex-free AviUtl2 directive parsing and HLSL -> Tint WGSL AST
// compilation (both normal and clip-sampled variants).
#include "community/aviutl/aviutl.h"

#include <gtest/gtest.h>
#include <lua.hpp>

#include <string>

#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

TEST(Aviutl, ParsesTrackCheckSelectAndDialogDirectivesWithoutRegex) {
  const std::string src =
      "--track@gain:Gain,0,10,2.5,0.1\n"
      "--check@invert:Invert,1\n"
      "--select@mode:Mode=2,Off=0,Soft=1,Hard=2\n"
      "--dialog:Enable/chk,local on=1;Power,pow=3.0;\n";
  const auto vars = aviutl_vars(src);
  ASSERT_EQ(vars.size(), 5u);
  EXPECT_EQ(vars[0].var, "gain");
  EXPECT_DOUBLE_EQ(vars[0].usual, 2.5);
  EXPECT_DOUBLE_EQ(vars[0].step, 0.1);
  EXPECT_EQ(vars[1].var, "invert");
  EXPECT_EQ(vars[1].kind, "check");
  EXPECT_DOUBLE_EQ(vars[1].usual, 1.0);
  EXPECT_EQ(vars[2].var, "mode");
  EXPECT_EQ(vars[2].choices.size(), 3u);
  EXPECT_DOUBLE_EQ(vars[2].usual, 2.0);
  EXPECT_EQ(vars[3].var, "on");
  EXPECT_EQ(vars[3].kind, "check");
  EXPECT_EQ(vars[4].var, "pow");
  EXPECT_EQ(vars[4].expr, "3.0");
}

TEST(Aviutl, CompilesHlslPixelShaderToWgslViaGlslangAndTintAst) {
  const std::string hlsl = R"(
    Texture2D tex : register(t0);
    SamplerState smp : register(s0);
    cbuffer constant0 : register(b0) {
      float gain;
      float bias;
    };
    struct PS_IN {
      float4 pos : SV_Position;
      float2 uv : TEXCOORD0;
    };
    float4 tint_fx(PS_IN input) : SV_Target {
      float4 c = tex.Sample(smp, input.uv);
      return float4(c.rgb * gain + bias, c.a);
    }
  )";
  const AviutlShader& plain = aviutl_shader(hlsl, "tint_fx", false);
  ASSERT_TRUE(plain.why.empty()) << plain.why;
  EXPECT_FALSE(plain.wgsl.empty());
  EXPECT_EQ(plain.textureCount, 1);
  EXPECT_GT(plain.bytes, 0u);
  EXPECT_NE(plain.wgsl.find("fn main("), std::string::npos);
  EXPECT_NE(plain.wgsl.find("@binding(0)"), std::string::npos);
  EXPECT_NE(plain.wgsl.find("@binding(1)"), std::string::npos);
  EXPECT_NE(plain.wgsl.find("@binding(2)"), std::string::npos);

  const AviutlShader& clipped = aviutl_shader(hlsl, "tint_fx", true);
  ASSERT_TRUE(clipped.why.empty()) << clipped.why;
  EXPECT_NE(clipped.wgsl.find("aviutl_clip("), std::string::npos);
  EXPECT_NE(clipped.wgsl.find("fn aviutl_clip("), std::string::npos);
}

TEST(Aviutl, GlobalsLuaLoadsCleanlyInsideSandboxedLuaState) {
  lua_State* L = luaL_newstate();
  ASSERT_NE(L, nullptr);
  luaL_openlibs(L);
  // Mirror aviutl_run.cpp sandbox where ffi is local and ffi.C is stripped.
  const char* sandbox =
      "os, io, debug, dofile, loadfile = nil, nil, nil, nil, nil\n"
      "local ffi = require('ffi'); ffi.C = nil\n"
      "package.loadlib, package.cpath = nil, ''\n";
  ASSERT_EQ(luaL_dostring(L, sandbox), 0) << lua_tostring(L, -1);
  const auto globals = doc_engine("community/aviutl/aviutl_globals.lua");
  ASSERT_EQ(luaL_dofile(L, globals.generic_string().c_str()), 0)
      << lua_tostring(L, -1);
  ASSERT_EQ(
      luaL_dostring(L,
                    "assert(RGB(255, 0, 128) == 0xff0080)\n"
                    "local v = rand(1, 100, 42, 7)\n"
                    "assert(v >= 1 and v <= 100)\n"),
      0)
      << lua_tostring(L, -1);
  lua_close(L);
}

}  // namespace
}  // namespace motolii
