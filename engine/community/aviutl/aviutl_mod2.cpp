#include "community/aviutl/aviutl_mod2.h"

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "base/search_path.h"
#include "base/text_util.h"
#include "base/worker_proc.h"
#include "community/aviutl/aviutl.h"
#include "community/aviutl/aviutl_fx.h"
#include "community/aviutl/aviutl_mod2_proto.h"
#include "shelf/shelf_folders.h"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace motolii {

namespace {

// Finds <name>.mod2 beside the script, in subdirectories (depth <= 2), or in
// aviutl_shared(script_dir), with case-insensitive fallback on macOS/Linux.
std::string find_mod2_file(const std::string& script_file,
                           const std::string& raw_name) {
  if (raw_name.empty() ||
      raw_name.find_first_of("/\\:") != std::string::npos ||
      raw_name.find("..") != std::string::npos) {
    return {};
  }
  std::string stem = raw_name;
  if (ascii_lower(stem).ends_with(".mod2")) stem.resize(stem.size() - 5);
  if (stem.empty()) return {};
  const std::string exact = stem + ".mod2";
  if (std::filesystem::path(exact).filename().generic_string() != exact)
    return {};
  const std::string want_lc = ascii_lower(exact);

  std::error_code ec;
  const std::filesystem::path script_dir =
      std::filesystem::path(aviutl_path(script_file)).parent_path();
  std::vector<std::filesystem::path> roots;
  if (!script_dir.empty()) roots.push_back(script_dir);
  for (const auto& d : aviutl_shared(script_dir)) {
    if (std::find(roots.begin(), roots.end(), d) == roots.end())
      roots.push_back(d);
  }

  auto try_dir = [&](const std::filesystem::path& root,
                     const std::filesystem::path& dir) -> std::string {
    auto accept = [&](const std::filesystem::path& p) -> std::string {
      const auto canon = std::filesystem::weakly_canonical(p, ec);
      if (ec || canon.empty() || !path_within_root(canon, root)) return {};
      return canon.generic_string();
    };
    const auto direct = dir / exact;
    if (std::filesystem::is_regular_file(direct, ec)) {
      if (auto ok = accept(direct); !ok.empty()) return ok;
    }
    for (const auto& ent : std::filesystem::directory_iterator(dir, ec)) {
      if (ent.is_regular_file(ec) &&
          ascii_lower(ent.path().filename().generic_string()) == want_lc) {
        if (auto ok = accept(ent.path()); !ok.empty()) return ok;
      }
    }
    return {};
  };

  for (const auto& root : roots) {
    if (!std::filesystem::is_directory(root, ec)) continue;
    if (auto p = try_dir(root, root); !p.empty()) return p;
    for (const auto& sub1 : std::filesystem::directory_iterator(root, ec)) {
      if (!sub1.is_directory(ec)) continue;
      if (auto p = try_dir(root, sub1.path()); !p.empty()) return p;
      for (const auto& sub2 :
           std::filesystem::directory_iterator(sub1.path(), ec)) {
        if (!sub2.is_directory(ec)) continue;
        if (auto p = try_dir(root, sub2.path()); !p.empty()) return p;
      }
    }
  }
  return {};
}

#ifndef _WIN32

constexpr uint32_t kMaxMod2ReplyBytes = 256u * 1024u * 1024u;

struct ByteWriter {
  std::vector<uint8_t> buf;
  void bytes(const void* p, size_t n) {
    const auto* b = (const uint8_t*)p;
    buf.insert(buf.end(), b, b + n);
  }
  void u8(uint8_t v) { buf.push_back(v); }
  void u32(uint32_t v) { bytes(&v, 4); }
  void i32(int32_t v) { bytes(&v, 4); }
  void u64(uint64_t v) { bytes(&v, 8); }
  void f64(double v) { bytes(&v, 8); }
  void str(const char* s, size_t n) {
    u32((uint32_t)n);
    if (n) bytes(s, n);
  }
  void str(const std::string& s) { str(s.data(), s.size()); }
};

struct ByteReader {
  const uint8_t* p = nullptr;
  size_t pos = 0, len = 0;
  bool bytes(void* dst, size_t n) {
    if (pos + n > len) return false;
    if (n) std::memcpy(dst, p + pos, n);
    pos += n;
    return true;
  }
  bool u8(uint8_t& v) { return bytes(&v, 1); }
  bool u32(uint32_t& v) { return bytes(&v, 4); }
  bool i32(int32_t& v) { return bytes(&v, 4); }
  bool u64(uint64_t& v) { return bytes(&v, 8); }
  bool f64(double& v) { return bytes(&v, 8); }
  bool str(std::string& out) {
    uint32_t n = 0;
    if (!u32(n) || pos + n > len) return false;
    out.assign((const char*)(p + pos), n);
    pos += n;
    return true;
  }
};

void serialize_lua_val(lua_State* L, int idx, ByteWriter& w, int depth = 0) {
  if (idx < 0) idx = lua_gettop(L) + idx + 1;
  switch (lua_type(L, idx)) {
    case LUA_TNIL:
    case LUA_TNONE:
      w.u8(MOD2_VAL_NIL);
      return;
    case LUA_TBOOLEAN:
      w.u8(MOD2_VAL_BOOL);
      w.u8(lua_toboolean(L, idx) ? 1 : 0);
      return;
    case LUA_TNUMBER:
      w.u8(MOD2_VAL_NUMBER);
      w.f64(lua_tonumber(L, idx));
      return;
    case LUA_TSTRING: {
      size_t n = 0;
      const char* s = lua_tolstring(L, idx, &n);
      w.u8(MOD2_VAL_STRING);
      w.str(s ? s : "", n);
      return;
    }
    case LUA_TUSERDATA: {
      // obj.getpixeldata allocates (w*h*4 + 1) bytes with trailing is_bgra flag.
      const uint8_t* p = (const uint8_t*)lua_touserdata(L, idx);
      const size_t raw = lua_objlen(L, idx);
      const size_t n = raw > 0 ? raw - 1 : 0;
      w.u8(MOD2_VAL_DATA);
      w.u32((uint32_t)n);
      if (p && n) w.bytes(p, n);
      return;
    }
    case LUA_TLIGHTUSERDATA:
      w.u8(MOD2_VAL_LIGHTDATA);
      w.u64((uint64_t)(uintptr_t)lua_touserdata(L, idx));
      return;
    case LUA_TTABLE: {
      if (depth >= 4) {
        w.u8(MOD2_VAL_NIL);
        return;
      }
      w.u8(MOD2_VAL_TABLE);
      const size_t count_pos = w.buf.size();
      w.u32(0);
      uint32_t count = 0;
      lua_pushnil(L);
      while (lua_next(L, idx) != 0) {
        const int kt = lua_type(L, -2);
        if (kt == LUA_TNUMBER) {
          w.u8(1);
          w.i32((int32_t)lua_tointeger(L, -2));
          serialize_lua_val(L, -1, w, depth + 1);
          ++count;
        } else if (kt == LUA_TSTRING) {
          size_t kn = 0;
          const char* ks = lua_tolstring(L, -2, &kn);
          w.u8(0);
          w.str(ks ? ks : "", kn);
          serialize_lua_val(L, -1, w, depth + 1);
          ++count;
        }
        lua_pop(L, 1);
      }
      std::memcpy(w.buf.data() + count_pos, &count, 4);
      return;
    }
    default:
      w.u8(MOD2_VAL_NIL);
      return;
  }
}

struct Mod2Loaded {
  uint32_t id = 0;
  uint64_t gen = 0;
  std::string info;
  std::vector<std::string> fn_names;
};

class Mod2Host {
 public:
  static Mod2Host& instance() {
    static Mod2Host host;
    return host;
  }

  ~Mod2Host() { stop_locked(); }

  bool load(const std::string& path, Mod2Loaded& out, std::string& err) {
    std::lock_guard<std::mutex> lock(mtx_);
    if (auto it = cache_.find(path);
        it != cache_.end() && proc_.alive() && it->second.gen == gen_) {
      out = it->second;
      return true;
    }
    if (!ensure_started_locked(err)) return false;
    ByteWriter w;
    w.u8(MOD2_CMD_LOAD);
    w.str(path);
    std::vector<uint8_t> reply;
    if (!rpc_locked(w.buf, reply, 15000, err)) return false;
    ByteReader r{reply.data(), 0, reply.size()};
    uint8_t ok = 0;
    if (!r.u8(ok)) return err = "truncated load reply", false;
    if (!ok) {
      r.str(err);
      if (err.empty()) err = "failed to load .mod2";
      return false;
    }
    Mod2Loaded m;
    m.gen = gen_;
    uint32_t fn_count = 0;
    if (!r.u32(m.id) || !r.str(m.info) || !r.u32(fn_count))
      return err = "malformed load reply", false;
    // Each serialized function name consumes at least a 4-byte length prefix.
    if (fn_count > 4096u || fn_count > (r.len - r.pos) / 4u)
      return err = "malformed function count", false;
    m.fn_names.resize(fn_count);
    for (uint32_t i = 0; i < fn_count; ++i)
      if (!r.str(m.fn_names[i])) return err = "malformed function list", false;
    cache_[path] = m;
    out = std::move(m);
    return true;
  }

  bool call(uint64_t gen, uint32_t mod_id, uint32_t fn_idx,
            const std::vector<uint8_t>& req, std::vector<uint8_t>& reply,
            std::string& err) {
    (void)mod_id;
    (void)fn_idx;
    std::lock_guard<std::mutex> lock(mtx_);
    if (!proc_.alive() || gen != gen_) {
      err = ".mod2 worker restarted; reload required";
      return false;
    }
    return rpc_locked(req, reply, 15000, err);
  }

 private:
  bool ensure_started_locked(std::string& err) {
    if (proc_.alive()) return true;
    const std::filesystem::path exe = doc_engine("out/motolii_mod2_worker");
    std::error_code ec;
    if (!std::filesystem::is_regular_file(exe, ec)) {
      err = "motolii_mod2_worker not found at " + exe.generic_string();
      return false;
    }
    const std::string worker_path = exe.generic_string();
    WorkerLaunchPolicy pol;
    const char* unsandboxed = std::getenv("MOTOLII_UNSANDBOXED_MOD2");
    pol.sandbox = !(unsandboxed && std::strcmp(unsandboxed, "1") == 0);
    pol.allow_gpu = false;
    pol.allow_read_all_except_secrets = true;
    std::string tmpdir = "/tmp";
    if (const char* env_tmp = std::getenv("TMPDIR");
        env_tmp && env_tmp[0] == '/')
      tmpdir = env_tmp;
    pol.env["TMPDIR"] = tmpdir;
    const auto exe_real = std::filesystem::weakly_canonical(exe, ec);
    const auto parent =
        (!ec && !exe_real.empty()) ? exe_real.parent_path() : exe.parent_path();
    if (!parent.empty()) pol.allow_dylib.push_back(parent.generic_string());
    if (!proc_.start({worker_path}, &pol)) {
      err = "motolii_mod2_worker failed to start";
      return false;
    }
    ++gen_;
    cache_.clear();
    return true;
  }

  void stop_locked() {
    proc_.stop(0);
    cache_.clear();
  }

  bool rpc_locked(const std::vector<uint8_t>& req, std::vector<uint8_t>& reply,
                  int timeout_ms, std::string& err) {
    const uint32_t req_len = (uint32_t)req.size();
    if (!proc_.write_all((const uint8_t*)&req_len, 4, timeout_ms) ||
        (req_len && !proc_.write_all(req.data(), req_len, timeout_ms))) {
      err = ".mod2 worker write failed";
      stop_locked();
      return false;
    }
    uint32_t rep_len = 0;
    if (!proc_.read_all((uint8_t*)&rep_len, 4, timeout_ms)) {
      err = ".mod2 worker read failed";
      stop_locked();
      return false;
    }
    if (rep_len > kMaxMod2ReplyBytes) {
      err = ".mod2 worker reply exceeds size limit";
      stop_locked();
      return false;
    }
    reply.resize(rep_len);
    if (rep_len && !proc_.read_all(reply.data(), rep_len, timeout_ms)) {
      err = ".mod2 worker read failed";
      stop_locked();
      return false;
    }
    return true;
  }

  std::mutex mtx_;
  WorkerProc proc_;
  uint64_t gen_ = 0;
  std::map<std::string, Mod2Loaded> cache_;
};

int mod2_call_closure(lua_State* L) {
  const uint64_t gen = (uint64_t)lua_tonumber(L, lua_upvalueindex(1));
  const uint32_t mod_id = (uint32_t)lua_tointeger(L, lua_upvalueindex(2));
  const uint32_t fn_idx = (uint32_t)lua_tointeger(L, lua_upvalueindex(3));
  const int argc = lua_gettop(L);

  ByteWriter w;
  w.u8(MOD2_CMD_CALL);
  w.u32(mod_id);
  w.u32(fn_idx);
  w.u32((uint32_t)argc);
  for (int i = 1; i <= argc; ++i) serialize_lua_val(L, i, w);

  std::vector<uint8_t> reply;
  std::string err;
  if (!Mod2Host::instance().call(gen, mod_id, fn_idx, w.buf, reply, err))
    return luaL_error(L, "mod2 call failed: %s", err.c_str());

  ByteReader r{reply.data(), 0, reply.size()};
  uint8_t ok = 0;
  std::string mod_err;
  if (!r.u8(ok) || !r.str(mod_err))
    return luaL_error(L, "mod2 call: malformed reply");
  if (!ok) return luaL_error(L, "%s", mod_err.c_str());

  uint32_t mut_count = 0;
  if (!r.u32(mut_count)) return luaL_error(L, "mod2 call: malformed buffers");
  for (uint32_t i = 0; i < mut_count; ++i) {
    uint32_t arg_idx = 0, len = 0;
    if (!r.u32(arg_idx) || !r.u32(len) || r.pos + len > r.len)
      return luaL_error(L, "mod2 call: truncated buffer");
    if (arg_idx < (uint32_t)argc) {
      const int lua_i = (int)arg_idx + 1;
      if (lua_type(L, lua_i) == LUA_TUSERDATA) {
        uint8_t* dst = (uint8_t*)lua_touserdata(L, lua_i);
        const size_t raw = lua_objlen(L, lua_i);
        const size_t cap = raw > 0 ? raw - 1 : 0;
        if (dst && len <= cap && len > 0)
          std::memcpy(dst, r.p + r.pos, len);
      }
    }
    r.pos += len;
  }

  uint32_t res_count = 0;
  if (!r.u32(res_count)) return luaL_error(L, "mod2 call: malformed results");
  constexpr uint32_t kMaxMod2Results = 256u;
  constexpr uint32_t kMaxMod2TableEntries = 1048576u;
  if (res_count > kMaxMod2Results || res_count > (r.len - r.pos))
    return luaL_error(L, "mod2 call: excessive result count");
  if (!lua_checkstack(L, (int)res_count + 8))
    return luaL_error(L, "mod2 call: Lua stack overflow");
  const auto valid_count = [&](uint32_t n, size_t min_elem_bytes) {
    return n <= kMaxMod2TableEntries &&
           n <= (r.len - r.pos) / min_elem_bytes;
  };
  for (uint32_t i = 0; i < res_count; ++i) {
    uint8_t kind = 0;
    if (!r.u8(kind)) return luaL_error(L, "mod2 call: truncated result");
    switch (kind) {
      case MOD2_RES_INT: {
        int32_t v = 0;
        if (!r.i32(v)) return luaL_error(L, "mod2: bad int");
        lua_pushinteger(L, v);
        break;
      }
      case MOD2_RES_DOUBLE: {
        double v = 0;
        if (!r.f64(v)) return luaL_error(L, "mod2: bad double");
        lua_pushnumber(L, v);
        break;
      }
      case MOD2_RES_BOOL: {
        uint8_t v = 0;
        if (!r.u8(v)) return luaL_error(L, "mod2: bad bool");
        lua_pushboolean(L, v != 0);
        break;
      }
      case MOD2_RES_STRING: {
        std::string v;
        if (!r.str(v)) return luaL_error(L, "mod2: bad string");
        lua_pushlstring(L, v.data(), v.size());
        break;
      }
      case MOD2_RES_DATA: {
        uint64_t ptr = 0;
        if (!r.u64(ptr)) return luaL_error(L, "mod2: bad data");
        lua_pushlightuserdata(L, (void*)(uintptr_t)ptr);
        break;
      }
      case MOD2_RES_ARRAY_INT: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 4))
          return luaL_error(L, "mod2: bad array");
        lua_createtable(L, (int)n, 0);
        for (uint32_t k = 0; k < n; ++k) {
          int32_t v = 0;
          if (!r.i32(v)) return luaL_error(L, "mod2: bad array elem");
          lua_pushinteger(L, v);
          lua_rawseti(L, -2, (int)k + 1);
        }
        break;
      }
      case MOD2_RES_ARRAY_DOUBLE: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 8))
          return luaL_error(L, "mod2: bad array");
        lua_createtable(L, (int)n, 0);
        for (uint32_t k = 0; k < n; ++k) {
          double v = 0;
          if (!r.f64(v)) return luaL_error(L, "mod2: bad array elem");
          lua_pushnumber(L, v);
          lua_rawseti(L, -2, (int)k + 1);
        }
        break;
      }
      case MOD2_RES_ARRAY_STRING: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 4))
          return luaL_error(L, "mod2: bad array");
        lua_createtable(L, (int)n, 0);
        for (uint32_t k = 0; k < n; ++k) {
          std::string v;
          if (!r.str(v)) return luaL_error(L, "mod2: bad array elem");
          lua_pushlstring(L, v.data(), v.size());
          lua_rawseti(L, -2, (int)k + 1);
        }
        break;
      }
      case MOD2_RES_ARRAY_BOOL: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 1))
          return luaL_error(L, "mod2: bad array");
        lua_createtable(L, (int)n, 0);
        for (uint32_t k = 0; k < n; ++k) {
          uint8_t v = 0;
          if (!r.u8(v)) return luaL_error(L, "mod2: bad array elem");
          lua_pushboolean(L, v != 0);
          lua_rawseti(L, -2, (int)k + 1);
        }
        break;
      }
      case MOD2_RES_TABLE_INT: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 8))
          return luaL_error(L, "mod2: bad table");
        lua_createtable(L, 0, (int)n);
        for (uint32_t k = 0; k < n; ++k) {
          std::string key;
          int32_t v = 0;
          if (!r.str(key) || !r.i32(v)) return luaL_error(L, "mod2: bad kv");
          lua_pushinteger(L, v);
          lua_setfield(L, -2, key.c_str());
        }
        break;
      }
      case MOD2_RES_TABLE_DOUBLE: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 12))
          return luaL_error(L, "mod2: bad table");
        lua_createtable(L, 0, (int)n);
        for (uint32_t k = 0; k < n; ++k) {
          std::string key;
          double v = 0;
          if (!r.str(key) || !r.f64(v)) return luaL_error(L, "mod2: bad kv");
          lua_pushnumber(L, v);
          lua_setfield(L, -2, key.c_str());
        }
        break;
      }
      case MOD2_RES_TABLE_STRING: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 8))
          return luaL_error(L, "mod2: bad table");
        lua_createtable(L, 0, (int)n);
        for (uint32_t k = 0; k < n; ++k) {
          std::string key, v;
          if (!r.str(key) || !r.str(v)) return luaL_error(L, "mod2: bad kv");
          lua_pushlstring(L, v.data(), v.size());
          lua_setfield(L, -2, key.c_str());
        }
        break;
      }
      case MOD2_RES_TABLE_BOOL: {
        uint32_t n = 0;
        if (!r.u32(n) || !valid_count(n, 5))
          return luaL_error(L, "mod2: bad table");
        lua_createtable(L, 0, (int)n);
        for (uint32_t k = 0; k < n; ++k) {
          std::string key;
          uint8_t v = 0;
          if (!r.str(key) || !r.u8(v)) return luaL_error(L, "mod2: bad kv");
          lua_pushboolean(L, v != 0);
          lua_setfield(L, -2, key.c_str());
        }
        break;
      }
      default:
        lua_pushnil(L);
        break;
    }
  }
  return (int)res_count;
}

#endif  // !_WIN32

}  // namespace

int aviutl_module(lua_State* L) {
  AviutlRun& r = aviutl_of(L);
  const std::string name = luaL_checkstring(L, 1);
  const std::string path = find_mod2_file(r.file, name);
  if (path.empty())
    return luaL_error(L, "cannot find %s.mod2 near %s", name.c_str(),
                      r.file.c_str());

#ifdef _WIN32
  return luaL_error(L, "native Windows .mod2 loading not yet wired for %s",
                    path.c_str());
#else
  Mod2Loaded mod;
  std::string err;
  if (!Mod2Host::instance().load(path, mod, err))
    return luaL_error(L, "failed to load %s.mod2: %s", name.c_str(),
                      err.c_str());
  lua_createtable(L, 0, (int)mod.fn_names.size());
  for (uint32_t i = 0; i < mod.fn_names.size(); ++i) {
    lua_pushnumber(L, (double)mod.gen);
    lua_pushinteger(L, (lua_Integer)mod.id);
    lua_pushinteger(L, (lua_Integer)i);
    lua_pushcclosure(L, mod2_call_closure, 3);
    lua_setfield(L, -2, mod.fn_names[i].c_str());
  }
  return 1;
#endif
}

}  // namespace motolii
