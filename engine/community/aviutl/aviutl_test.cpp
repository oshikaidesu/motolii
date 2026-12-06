// Verifies regex-free AviUtl2 directive parsing and HLSL -> Tint WGSL AST
// compilation (both normal and clip-sampled variants).
#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_fx.h"
#include "community/aviutl/aviutl_obj.h"
#include "community/aviutl/aviutl_obj_effect.h"

#include <gtest/gtest.h>
#include <lua.hpp>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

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
  EXPECT_EQ(vars[4].kind, "track");
  EXPECT_DOUBLE_EQ(vars[4].usual, 3.0);
  EXPECT_DOUBLE_EQ(vars[4].step, 0.01);
}

TEST(Aviutl, ExposesSelectTextColorAndGroupDirectivesForInspector) {
  const std::string src =
      "--group:基本設定,true\n"
      "--text@msg:文章,こんにちは\n"
      "--select@mode:モード=1,Off=0,Soft Glow=1,Hard=2\n"
      "--color@tint:色,0xff8000\n"
      "--group:詳細設定,false\n"
      "--string@tag:タグ,abc\n"
      "--track@gain:強さ,0,100,50,1\n"
      "--group\n"
      "--check@dbg:デバッグ,0\n";
  const auto tmp =
      std::filesystem::temp_directory_path() / "motolii_ui_directives_test.anm2";
  {
    std::ofstream out(tmp, std::ios::binary);
    out.write(src.data(), (std::streamsize)src.size());
  }
  const auto params = aviutl_parameters(tmp.generic_string());
  std::error_code ec;
  std::filesystem::remove(tmp, ec);

  // msg, mode, tint_x/y/z, tag, gain, dbg = 8 parameters
  ASSERT_EQ(params.size(), 8u);
  // First open group stays expanded at card top (empty group).
  EXPECT_EQ(params[0].name, "msg");
  EXPECT_EQ(params[0].kind, "text");
  EXPECT_EQ(params[0].words, "こんにちは");
  EXPECT_EQ(params[0].group, "");

  EXPECT_EQ(params[1].name, "mode");
  EXPECT_EQ(params[1].kind, "select");
  EXPECT_DOUBLE_EQ(params[1].usual, 1.0);
  EXPECT_EQ(params[1].words, "Off Soft\xC2\xA0Glow Hard");
  EXPECT_EQ(params[1].group, "");

  // Color emits _x/_y/_z in 0..1 with " R/G/B" suffix for Flutter color picker.
  EXPECT_EQ(params[2].name, "tint_x");
  EXPECT_EQ(params[2].label, "色 R");
  EXPECT_DOUBLE_EQ(params[2].low, 0.0);
  EXPECT_DOUBLE_EQ(params[2].high, 1.0);
  EXPECT_NEAR(params[2].usual, 1.0, 1e-3);
  EXPECT_EQ(params[3].name, "tint_y");
  EXPECT_EQ(params[3].label, "色 G");
  EXPECT_NEAR(params[3].usual, 128.0 / 255.0, 1e-3);
  EXPECT_EQ(params[4].name, "tint_z");
  EXPECT_EQ(params[4].label, "色 B");
  EXPECT_NEAR(params[4].usual, 0.0, 1e-3);

  // Explicit closed group folds its parameters under the group name.
  EXPECT_EQ(params[5].name, "tag");
  EXPECT_EQ(params[5].kind, "text");
  EXPECT_EQ(params[5].words, "abc");
  EXPECT_EQ(params[5].group, "詳細設定");
  EXPECT_EQ(params[6].name, "gain");
  EXPECT_EQ(params[6].group, "詳細設定");

  // Bare --group: closes the group.
  EXPECT_EQ(params[7].name, "dbg");
  EXPECT_EQ(params[7].group, "");

  // Also verify aviutl_set injects overridden text and scales color_x/y/z back to 0xRRGGBB.
  const auto vars = aviutl_vars(src);
  lua_State* L = luaL_newstate();
  ASSERT_NE(L, nullptr);
  luaL_openlibs(L);
  for (const AviutlVar& v : vars) {
    aviutl_set(
        L, v,
        [&](const std::string& k) {
          if (k == "tint_x") return 0.0;
          if (k == "tint_y") return 1.0;
          if (k == "tint_z") return 0.5;
          return v.usual;
        },
        0,
        [&](const std::string& k, const std::string& def) {
          return k == "msg" ? std::string("カスタム文字列") : def;
        });
  }
  ASSERT_EQ(luaL_dostring(L,
                          "assert(msg == 'カスタム文字列', tostring(msg))\n"
                          "assert(tag == 'abc', tostring(tag))\n"
                          "assert(tint == 0x00ff80, string.format('0x%06x', tint))\n"),
            0)
      << lua_tostring(L, -1);
  lua_close(L);
}

TEST(Aviutl, RecognizesAviutl1ExtensionsAndDecodesShiftJisScripts) {
  EXPECT_TRUE(aviutl_is("/tmp/ta_scatter.anm"));
  EXPECT_TRUE(aviutl_is("/tmp/@TA.anm#TA_Pop"));
  EXPECT_TRUE(aviutl_is("/tmp/custom.obj"));
  EXPECT_FALSE(aviutl_is("/tmp/script.lua"));

  // Shift-JIS (CP932) encoded AviUtl1 @-script:
  //   @文字テスト
  //   --track0:間隔,0,500,50,1
  //   --dialog:距離,dist=120;フェード/chk,fade=1;色/col,col=0xff8800;
  //   obj.ox = obj.ox * (1 + obj.track0 / 100)
  const std::string sjis =
      "@\x95\xb6\x8e\x9a\x83\x65\x83\x58\x83\x67\r\n"
      "--track0:\x8a\xd4\x8a\x75,0,500,50,1\r\n"
      "--dialog:\x8b\x97\x97\xa3,dist=120;\x83\x74\x83\x46\x81\x5b\x83\x68/chk,fade=1;"
      "\x90\x46/col,col=0xff8800;\r\n"
      "obj.ox = obj.ox * (1 + obj.track0 / 100)\r\n";
  const auto tmp =
      std::filesystem::temp_directory_path() / "@motolii_sjis_test.anm";
  {
    std::ofstream out(tmp, std::ios::binary);
    out.write(sjis.data(), (std::streamsize)sjis.size());
  }
  std::string own, all, why;
  const std::string target = tmp.generic_string() + "#文字テスト";
  ASSERT_TRUE(aviutl_text(target, own, all, why)) << why;
  EXPECT_NE(own.find("間隔"), std::string::npos);
  const auto vars = aviutl_vars(own);
  ASSERT_EQ(vars.size(), 4u);
  EXPECT_EQ(vars[0].var, "track0");
  EXPECT_EQ(vars[1].var, "dist");
  EXPECT_EQ(vars[1].kind, "track");
  EXPECT_DOUBLE_EQ(vars[1].usual, 120.0);
  EXPECT_EQ(vars[2].var, "fade");
  EXPECT_EQ(vars[2].kind, "check");
  EXPECT_EQ(vars[3].var, "col");
  EXPECT_EQ(vars[3].kind, "color");
  const auto params = aviutl_parameters(target);
  // track0 + dist + fade + col_r/g/b = 6 parameters exposed to the Inspector.
  EXPECT_EQ(params.size(), 6u);
  std::error_code ec;
  std::filesystem::remove(tmp, ec);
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

TEST(Aviutl, MultiObjectAndTimeSampledTrackRunLyricMotionPerCharacter) {
  const auto scriptPath =
      doc_engine("../shelves/aviutl_scripts/NeAc__LyricMotioN/LyricMotioN.anm2");
  ASSERT_TRUE(std::filesystem::exists(scriptPath)) << scriptPath;
  std::string own, all, why;
  ASSERT_TRUE(aviutl_text(scriptPath.generic_string(), own, all, why)) << why;

  AviutlRun r;
  r.file = scriptPath.generic_string();
  r.own = own;
  r.all = all;
  r.vars = aviutl_vars(own);
  r.clipTime = 1.5;
  r.clipLength = 4.0;
  r.pieces = {{0.f, 0.f, 0.25f, 1.f},
              {0.25f, 0.f, 0.5f, 1.f},
              {0.5f, 0.f, 0.75f, 1.f},
              {0.75f, 0.f, 1.f, 1.f}};
  // Linear 0 -> 1 motion curve across the 4-second clip.
  const ScreenNumbers numbers = [&](const std::string&, const std::string& name,
                                    double usual) {
    if (name.rfind("aviutl.track.motion@", 0) == 0) {
      const double sec = std::strtod(name.c_str() + 20, nullptr);
      return std::clamp(sec / r.clipLength, 0.0, 1.0);
    }
    return usual;
  };
  r.numbers = &numbers;

  lua_State* L = luaL_newstate();
  ASSERT_NE(L, nullptr);
  luaL_openlibs(L);
  lua_newtable(L);
  lua_pushlightuserdata(L, &r);
  lua_pushcclosure(L, aviutl_getoption, 1);
  lua_setfield(L, -2, "getoption");
  lua_pushlightuserdata(L, &r);
  lua_pushcclosure(L, aviutl_getvalue, 1);
  lua_setfield(L, -2, "getvalue");
  lua_setglobal(L, "obj");

  ASSERT_EQ(luaL_dostring(L,
                          "assert(obj.getoption('multi_object') == true)\n"
                          "assert(math.abs(obj.getvalue('time') - 1.5) < 1e-9)\n"
                          "assert(math.abs(obj.getvalue('track.motion', 0) - 0.0) < 1e-6)\n"
                          "assert(math.abs(obj.getvalue('track.motion', 0, -1) - 1.0) < 1e-6)\n"
                          "assert(math.abs(obj.getvalue('track.motion', 2.0) - 0.5) < 1e-6)\n"),
            0)
      << lua_tostring(L, -1);

  std::string text = own.rfind("\xEF\xBB\xBF", 0) == 0 ? own.substr(3) : own;
  ASSERT_EQ(luaL_loadbuffer(L, text.data(), text.size(), "@LyricMotioN.anm2"), 0)
      << lua_tostring(L, -1);
  const int chunk = luaL_ref(L, LUA_REGISTRYINDEX);

  std::vector<double> disp;
  for (size_t i = 0; i < r.pieces.size(); ++i) {
    for (const AviutlVar& v : r.vars)
      aviutl_set(L, v, [&](const std::string& k) {
        return numbers(r.file, k, v.usual);
      });
    lua_getglobal(L, "obj");
    const std::pair<const char*, double> fields[] = {
        {"ox", 0},         {"oy", 0},       {"oz", 0},        {"zoom", 1},
        {"alpha", 1},      {"frame", 90},   {"totalframe", 241},
        {"time", 1.5},     {"totaltime", 4.0},
        {"index", (double)i}, {"num", (double)r.pieces.size()},
        {"effect_id", 1}};
    for (const auto& [k, val] : fields)
      lua_pushnumber(L, val), lua_setfield(L, -2, k);
    lua_pop(L, 1);

    lua_rawgeti(L, LUA_REGISTRYINDEX, chunk);
    ASSERT_EQ(lua_pcall(L, 0, 0, 0), 0) << lua_tostring(L, -1);

    lua_getglobal(L, "obj");
    lua_getfield(L, -1, "ox");
    const double ox = lua_tonumber(L, -1);
    lua_pop(L, 1);
    lua_getfield(L, -1, "oy");
    const double oy = lua_tonumber(L, -1);
    lua_pop(L, 1);
    lua_pop(L, 1);
    disp.push_back(std::hypot(ox, oy));
  }
  // Characters stagger by index, so earlier characters settle ahead of later ones.
  EXPECT_LT(disp[0], disp[3]);
  EXPECT_GT(disp[3], 1.0);

  luaL_unref(L, LUA_REGISTRYINDEX, chunk);
  lua_close(L);
}

#ifndef _WIN32
TEST(Aviutl, LoadsAndInvokesWindowsMod2ModulesViaWorker) {
  const auto jpegScript =
      doc_engine("../shelves/aviutl_scripts/しけもち__JPEGCrush/JPEGCrush.anm2");
  ASSERT_TRUE(std::filesystem::exists(jpegScript)) << jpegScript;

  AviutlRun r;
  r.file = jpegScript.generic_string();

  lua_State* L = luaL_newstate();
  ASSERT_NE(L, nullptr);
  luaL_openlibs(L);
  lua_newtable(L);
  lua_pushlightuserdata(L, &r);
  lua_pushcclosure(L, aviutl_module, 1);
  lua_setfield(L, -2, "module");
  lua_setglobal(L, "obj");

  constexpr int kW = 64, kH = 64;
  constexpr size_t kBytes = (size_t)kW * kH * 4;
  uint8_t* ud = (uint8_t*)lua_newuserdata(L, kBytes + 1);
  for (int y = 0; y < kH; ++y) {
    for (int x = 0; x < kW; ++x) {
      const size_t o = ((size_t)y * kW + (size_t)x) * 4;
      ud[o + 0] = (uint8_t)(x * 4);
      ud[o + 1] = (uint8_t)(y * 4);
      ud[o + 2] = (uint8_t)((x + y) * 2);
      ud[o + 3] = 255;
    }
  }
  ud[kBytes] = 1;  // is_bgra sentinel must survive in-place mutation
  std::vector<uint8_t> before(ud, ud + kBytes);
  lua_setglobal(L, "pix");

  ASSERT_EQ(luaL_dostring(L,
                          "local mod = obj.module('JPEGCrush')\n"
                          "assert(type(mod.jpeg_glitch) == 'function')\n"
                          "local err = mod.jpeg_glitch(pix, 64, 64, {\n"
                          "  jpeg_quality = 10,\n"
                          "  binary_glitch_enable = true,\n"
                          "  binary_glitch_count = 8,\n"
                          "  binary_range_start = 10,\n"
                          "  binary_range_end = 90,\n"
                          "  binary_seed = 42,\n"
                          "  binary_replace_max = 255,\n"
                          "  alpha_preserve_enable = true,\n"
                          "})\n"
                          "assert(err == nil or err == '')\n"),
            0)
      << lua_tostring(L, -1);

  int changed = 0;
  for (size_t i = 0; i < kBytes; ++i)
    if (ud[i] != before[i]) ++changed;
  EXPECT_GT(changed, 1000);
  EXPECT_EQ(ud[kBytes], 1);

  // Also verify Rust .mod2 (ntsc-rs) loads and returns its version string.
  const auto ntscScript = doc_engine(
      "../shelves/aviutl_scripts/sevenc-nanashi__ntsc-rs.anm2/Script/ntsc-rs.anm2.anm2");
  if (std::filesystem::exists(ntscScript)) {
    r.file = ntscScript.generic_string();
    ASSERT_EQ(luaL_dostring(L,
                            "local ntsc = obj.module('ntsc-rs')\n"
                            "assert(type(ntsc.version) == 'function')\n"
                            "local v = ntsc.version()\n"
                            "assert(type(v) == 'string' and #v > 0, tostring(v))\n"),
              0)
        << lua_tostring(L, -1);
  }
  lua_close(L);
}

TEST(Aviutl, RejectsMalformedMod2ImagesWithoutCrashingWorker) {
  const auto tmpDir =
      std::filesystem::temp_directory_path() / "motolii_mod2_malformed_test";
  std::error_code ec;
  std::filesystem::remove_all(tmpDir, ec);
  ASSERT_TRUE(std::filesystem::create_directories(tmpDir, ec)) << ec.message();
  struct DirCleanup {
    std::filesystem::path dir;
    ~DirCleanup() {
      std::error_code e;
      std::filesystem::remove_all(dir, e);
    }
  } cleanup{tmpDir};

  auto wr16 = [](std::vector<uint8_t>& b, size_t off, uint16_t v) {
    std::memcpy(b.data() + off, &v, 2);
  };
  auto wr32 = [](std::vector<uint8_t>& b, size_t off, uint32_t v) {
    std::memcpy(b.data() + off, &v, 4);
  };
  auto wr64 = [](std::vector<uint8_t>& b, size_t off, uint64_t v) {
    std::memcpy(b.data() + off, &v, 8);
  };

  // Minimal structurally valid PE32+ layout with one .text section (no exports).
  auto make_pe = [&]() {
    std::vector<uint8_t> b(0x800, 0);
    constexpr uint32_t kPe = 0x80;
    constexpr uint16_t kOptSz = 240;
    constexpr uint32_t kOpt = kPe + 24;
    constexpr uint32_t kSec = kOpt + kOptSz;
    wr16(b, 0, 0x5A4Du);
    wr32(b, 0x3C, kPe);
    std::memcpy(b.data() + kPe, "PE\0\0", 4);
    wr16(b, kPe + 4, 0x8664u);  // AMD64
    wr16(b, kPe + 6, 1u);       // NumberOfSections
    wr16(b, kPe + 20, kOptSz);
    wr16(b, kOpt + 0, 0x20Bu);  // PE32+
    wr32(b, kOpt + 16, 0x1000u);
    wr64(b, kOpt + 24, 0x180000000ULL);
    wr32(b, kOpt + 56, 0x2000u);  // SizeOfImage
    wr32(b, kOpt + 60, 0x400u);   // SizeOfHeaders
    wr32(b, kOpt + 108, 16u);     // NumberOfRvaAndSizes
    std::memcpy(b.data() + kSec, ".text", 5);
    wr32(b, kSec + 8, 0x200u);        // VirtualSize
    wr32(b, kSec + 12, 0x1000u);      // VirtualAddress
    wr32(b, kSec + 16, 0x200u);       // SizeOfRawData
    wr32(b, kSec + 20, 0x400u);       // PointerToRawData
    wr32(b, kSec + 36, 0x60000020u);  // R-X
    return b;
  };

  auto write_case = [&](const char* name, const std::vector<uint8_t>& bytes) {
    std::ofstream out(tmpDir / (std::string(name) + ".mod2"), std::ios::binary);
    out.write(reinterpret_cast<const char*>(bytes.data()),
              static_cast<std::streamsize>(bytes.size()));
  };

  write_case("truncated", {'M', 'Z', 0, 0, 0, 0, 0, 0});

  {
    auto b = make_pe();
    wr16(b, 0, 0xDEADu);
    write_case("bad_dos_magic", b);
  }
  {
    auto b = make_pe();
    wr32(b, 0x3C, 0xFFFFFFF0u);
    write_case("oob_lfanew", b);
  }
  {
    auto b = make_pe();
    wr16(b, 0x80 + 24, 0x10Bu);  // PE32 instead of PE32+
    write_case("not_pe32plus", b);
  }
  {
    auto b = make_pe();
    wr32(b, 0x80 + 24 + 240 + 16, 0x10000u);  // SizeOfRawData > file_size
    write_case("oob_section_raw", b);
  }
  {
    auto b = make_pe();
    wr32(b, 0x80 + 24 + 240 + 8, 0x4000u);  // VirtualAddress + VirtualSize > SizeOfImage
    write_case("oob_section_va", b);
  }
  {
    auto b = make_pe();
    wr32(b, 0x80 + 24 + 112, 0x90000u);  // Export RVA > SizeOfImage
    wr32(b, 0x80 + 24 + 116, 0x40u);
    write_case("oob_export_dir", b);
  }
  {
    auto b = make_pe();
    wr32(b, 0x80 + 24 + 152, 0x1000u);  // BaseReloc inside .text
    wr32(b, 0x80 + 24 + 156, 12u);
    wr32(b, 0x400 + 0, 0x50000u);  // target page_rva > SizeOfImage
    wr32(b, 0x400 + 4, 12u);       // block size
    wr16(b, 0x400 + 8, (10u << 12) | 0u);  // DIR64 at offset 0
    write_case("oob_reloc_target", b);
  }

  AviutlRun r;
  r.file = (tmpDir / "probe.anm2").generic_string();
  lua_State* L = luaL_newstate();
  ASSERT_NE(L, nullptr);
  luaL_openlibs(L);
  lua_newtable(L);
  lua_pushlightuserdata(L, &r);
  lua_pushcclosure(L, aviutl_module, 1);
  lua_setfield(L, -2, "module");
  lua_setglobal(L, "obj");

  const char* cases[] = {
      "truncated",       "bad_dos_magic",  "oob_lfanew",     "not_pe32plus",
      "oob_section_raw", "oob_section_va", "oob_export_dir", "oob_reloc_target",
  };
  for (const char* name : cases) {
    const std::string code =
        std::string("return obj.module('") + name + "')";
    EXPECT_NE(luaL_dostring(L, code.c_str()), 0) << "case should fail: " << name;
    const char* err = lua_tostring(L, -1);
    ASSERT_NE(err, nullptr) << name;
    const std::string msg(err);
    EXPECT_EQ(msg.find("exited unexpectedly"), std::string::npos)
        << name << ": " << msg;
    EXPECT_EQ(msg.find("closed pipe"), std::string::npos)
        << name << ": " << msg;
    lua_pop(L, 1);
  }

  // Worker must still be healthy after rejecting all malformed PE inputs.
  const auto jpegScript =
      doc_engine("../shelves/aviutl_scripts/しけもち__JPEGCrush/JPEGCrush.anm2");
  if (std::filesystem::exists(jpegScript)) {
    r.file = jpegScript.generic_string();
    ASSERT_EQ(luaL_dostring(L, "assert(type(obj.module('JPEGCrush').jpeg_glitch) == 'function')"),
              0)
        << lua_tostring(L, -1);
  }
  lua_close(L);
}
#endif

TEST(Aviutl, GlslShaderKitCompilesMat2AndUniforms) {
  const std::string frag = R"(#version 460 core
in vec2 TexCoord;
layout(location = 0) out vec4 FragColor;
uniform sampler2D texture0;
uniform vec2 resolution;
uniform mat2 rot1;
uniform mat2 rot_mat_45;
uniform float tan_22_5;
void main() {
  vec2 p = (TexCoord * resolution) * rot1 * rot_mat_45;
  FragColor = texture(texture0, p / max(resolution, vec2(1.0))) * tan_22_5;
}
)";
  const auto tmp =
      std::filesystem::temp_directory_path() / "motolii_test_glsk.frag";
  {
    std::ofstream out(tmp);
    out << frag;
  }
  const AviutlGlslShader& sh = aviutl_glsl_shader(tmp.generic_string(), true);
  std::filesystem::remove(tmp);
  ASSERT_TRUE(sh.why.empty()) << sh.why;
  EXPECT_EQ(sh.textureCount, 1);
  EXPECT_GT(sh.uboBytes, 0u);
  EXPECT_NE(sh.wgsl.find("@binding(0)"), std::string::npos);
  EXPECT_NE(sh.wgsl.find("@binding(1)"), std::string::npos);
  EXPECT_NE(sh.wgsl.find("@binding(2)"), std::string::npos);

  const auto findUniform = [&](const std::string& name)
      -> const AviutlGlslUniform* {
    for (const auto& u : sh.uniforms)
      if (u.name == name) return &u;
    return nullptr;
  };
  const auto* res = findUniform("resolution");
  ASSERT_NE(res, nullptr);
  EXPECT_EQ(res->cols, 1);
  EXPECT_EQ(res->rows, 2);

  const auto* rot1 = findUniform("rot1");
  ASSERT_NE(rot1, nullptr);
  EXPECT_EQ(rot1->cols, 2);
  EXPECT_EQ(rot1->rows, 2);
  EXPECT_EQ(rot1->colStride, 16u);

  const auto* rot45 = findUniform("rot_mat_45");
  ASSERT_NE(rot45, nullptr);
  EXPECT_EQ(rot45->cols, 2);
  EXPECT_EQ(rot45->rows, 2);

  const auto* tan22 = findUniform("tan_22_5");
  ASSERT_NE(tan22, nullptr);
  EXPECT_EQ(tan22->cols, 1);
  EXPECT_EQ(tan22->rows, 1);
}

TEST(Aviutl, Aviutl1CompatShimsAndGlobalsWork) {
  lua_State* L = luaL_newstate();
  ASSERT_NE(L, nullptr);
  luaL_openlibs(L);
  const auto globals = doc_engine("community/aviutl/aviutl_globals.lua");
  ASSERT_EQ(luaL_dofile(L, globals.generic_string().c_str()), 0)
      << lua_tostring(L, -1);

  const std::string compatDir =
      doc_engine("community/aviutl/compat").generic_string();
  const std::string testScript =
      "package.path = '" + compatDir + "/?.lua;' .. package.path\n"
      "obj = { w = 100, h = 80, frame = 10, totalframe = 60, totaltime = 1,\n"
      "        framerate = 60, ox = 0, oy = 0, oz = 0, rx = 0, ry = 0, rz = 0,\n"
      "        cx = 0, cy = 0, cz = 0, zoom = 1, alpha = 1, aspect = 0,\n"
      "        track0 = 42, copybuffer = function() return true end,\n"
      "        getinfo = function() return '' end,\n"
      "        getoption = function() return 'object' end }\n"
      "local r0, g0, b0 = RGB(nil)\n"
      "assert(r0 == 0 and g0 == 0 and b0 == 0)\n"
      "assert(aviutl_getpoint(0) == 42)\n"
      "local rng = aviutl_randex(7, 3)\n"
      "local a, b = rng(1, 100), rng(1, 100)\n"
      "assert(a >= 1 and a <= 100 and b >= 1 and b <= 100)\n"
      "local rm = require('rikky_module')\n"
      "assert(_G.rikky_module == rm)\n"
      "assert(rm.image('w', 'slot1') == true)\n"
      "local ok, iw, ih = rm.image('i', 'slot1')\n"
      "assert(ok and iw == 100 and ih == 80)\n"
      "assert(#rm.image('g+') == 1)\n"
      "assert(rm.image('c+') == true and #rm.image('g+') == 0)\n"
      "local E = require('easing_aviutl')\n"
      "assert(E.is_easing_type(1) and not E.is_easing_type(999))\n"
      "assert(math.abs(E.easing(1, 0.5, 10, 20, 1) - 15) < 1e-6)\n"
      "local glsk = require('GLShaderKit')\n"
      "assert(glsk.isInitialized() == true)\n";
  ASSERT_EQ(luaL_dostring(L, testScript.c_str()), 0) << lua_tostring(L, -1);
  lua_close(L);
}

}  // namespace
}  // namespace motolii
