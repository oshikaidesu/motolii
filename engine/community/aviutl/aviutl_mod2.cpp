#include "community/aviutl/aviutl_mod2.h"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "base/text_util.h"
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
#else
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <pwd.h>
#endif
#endif

namespace motolii {

namespace {

// Finds <name>.mod2 beside the script, in subdirectories (depth <= 2), or in
// aviutl_shared(script_dir), with case-insensitive fallback on macOS/Linux.
std::string find_mod2_file(const std::string& script_file,
                           const std::string& raw_name) {
  std::string stem = raw_name;
  if (ascii_lower(stem).ends_with(".mod2")) stem.resize(stem.size() - 5);
  const std::string exact = stem + ".mod2";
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

  auto try_dir = [&](const std::filesystem::path& dir) -> std::string {
    const auto direct = dir / exact;
    if (std::filesystem::is_regular_file(direct, ec))
      return std::filesystem::weakly_canonical(direct, ec).generic_string();
    for (const auto& ent : std::filesystem::directory_iterator(dir, ec)) {
      if (ent.is_regular_file(ec) &&
          ascii_lower(ent.path().filename().generic_string()) == want_lc)
        return std::filesystem::weakly_canonical(ent.path(), ec)
            .generic_string();
    }
    return {};
  };

  for (const auto& root : roots) {
    if (!std::filesystem::is_directory(root, ec)) continue;
    if (auto p = try_dir(root); !p.empty()) return p;
    for (const auto& sub1 : std::filesystem::directory_iterator(root, ec)) {
      if (!sub1.is_directory(ec)) continue;
      if (auto p = try_dir(sub1.path()); !p.empty()) return p;
      for (const auto& sub2 :
           std::filesystem::directory_iterator(sub1.path(), ec)) {
        if (!sub2.is_directory(ec)) continue;
        if (auto p = try_dir(sub2.path()); !p.empty()) return p;
      }
    }
  }
  return {};
}

#ifndef _WIN32

constexpr uint32_t kMaxMod2ReplyBytes = 256u * 1024u * 1024u;

std::vector<std::string> build_clean_mod2_env() {
  std::string tmpdir = "/tmp";
  if (const char* env_tmp = std::getenv("TMPDIR"); env_tmp && env_tmp[0] == '/')
    tmpdir = env_tmp;
  return {
      "PATH=/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin",
      "LANG=C.UTF-8",
      "LC_ALL=C.UTF-8",
      "TMPDIR=" + tmpdir,
      "HOME=/nonexistent",
  };
}

#ifdef __APPLE__
bool sbpl_escape(const std::string& raw, std::string& out) {
  out.clear();
  out.reserve(raw.size() + 8);
  for (unsigned char c : raw) {
    if (c < 0x20 || c == 0x7f) return false;
    if (c == '\\' || c == '"') out.push_back('\\');
    out.push_back(static_cast<char>(c));
  }
  return !out.empty();
}

void collect_path_variants(const std::string& raw,
                           std::set<std::string>& out) {
  if (raw.empty()) return;
  out.insert(raw);
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(raw, ec);
  if (!ec && !canon.empty()) out.insert(canon.generic_string());
}

void emit_path_rules(std::ostringstream& sb, const char* op,
                     const std::set<std::string>& paths, bool is_literal) {
  if (paths.empty()) return;
  sb << "(" << op;
  const char* pred = is_literal ? "literal" : "subpath";
  std::string esc;
  for (const auto& p : paths) {
    if (sbpl_escape(p, esc)) sb << " (" << pred << " \"" << esc << "\")";
  }
  sb << ")\n";
}

std::string resolve_user_home() {
  if (const char* h = std::getenv("HOME"); h && h[0] == '/') return h;
  if (struct passwd* pw = getpwuid(getuid()); pw && pw->pw_dir && pw->pw_dir[0])
    return pw->pw_dir;
  return {};
}

// Denies network, fork, file writes (except /dev/null), and sensitive home
// credential stores while allowing read of arbitrary user/test .mod2 paths.
std::string build_mod2_seatbelt_profile(const std::string& worker_exe) {
  std::ostringstream sb;
  sb << "(version 1)\n"
     << "(deny default)\n"
     << "(import \"system.sb\")\n"
     << "(deny network*)\n"
     << "(deny process-fork)\n";

  std::set<std::string> exec_literals;
  collect_path_variants(worker_exe, exec_literals);
  emit_path_rules(sb, "allow process-exec", exec_literals, true);

  sb << "(allow mach-lookup)\n"
     << "(allow sysctl-read)\n"
     << "(allow file-read-metadata)\n";

  std::set<std::string> dylib_dirs = {"/System", "/usr", "/Library"};
  {
    std::error_code ec;
    const auto exe_real = std::filesystem::weakly_canonical(worker_exe, ec);
    const auto parent =
        (!ec && !exe_real.empty())
            ? exe_real.parent_path()
            : std::filesystem::path(worker_exe).parent_path();
    if (!parent.empty())
      collect_path_variants(parent.generic_string(), dylib_dirs);
  }
  emit_path_rules(sb, "allow file-map-executable", dylib_dirs, false);

  sb << "(allow file-read* (subpath \"/\"))\n";
  if (const std::string home = resolve_user_home(); !home.empty()) {
    static constexpr const char* kSensitiveRel[] = {
        ".ssh",
        ".aws",
        ".gnupg",
        ".kube",
        ".netrc",
        ".config",
        ".docker",
        ".npmrc",
        ".pypirc",
        ".git-credentials",
        "Library/Keychains",
        "Library/Cookies",
    };
    std::set<std::string> denied_reads;
    for (const char* rel : kSensitiveRel)
      collect_path_variants(
          (std::filesystem::path(home) / rel).generic_string(), denied_reads);
    emit_path_rules(sb, "deny file-read*", denied_reads, false);
  }

  sb << "(deny file-write*)\n"
     << "(allow file-write* (literal \"/dev/null\") "
        "(literal \"/dev/dtracehelper\"))\n";
  return sb.str();
}
#endif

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
        it != cache_.end() && pid_ > 0 && it->second.gen == gen_) {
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
    if (pid_ <= 0 || gen != gen_) {
      err = ".mod2 worker restarted; reload required";
      return false;
    }
    return rpc_locked(req, reply, 15000, err);
  }

 private:
  bool ensure_started_locked(std::string& err) {
    if (pid_ > 0) return true;
    const std::filesystem::path exe = doc_engine("out/motolii_mod2_worker");
    std::error_code ec;
    if (!std::filesystem::is_regular_file(exe, ec)) {
      err = "motolii_mod2_worker not found at " + exe.generic_string();
      return false;
    }
    int p2c[2] = {-1, -1}, c2p[2] = {-1, -1};
    if (pipe(p2c) != 0 || pipe(c2p) != 0) {
      if (p2c[0] >= 0) close(p2c[0]), close(p2c[1]);
      err = "pipe() failed";
      return false;
    }
    fcntl(p2c[1], F_SETFD, FD_CLOEXEC);
    fcntl(c2p[0], F_SETFD, FD_CLOEXEC);
#ifdef F_SETNOSIGPIPE
    fcntl(p2c[1], F_SETNOSIGPIPE, 1);
#endif
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, p2c[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&fa, c2p[1], STDOUT_FILENO);
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    posix_spawn_file_actions_addinherit_np(&fa, STDERR_FILENO);
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
#endif
    const std::string worker_path = exe.generic_string();
    std::vector<std::string> arg_storage;
#ifdef __APPLE__
    const char* unsandboxed = std::getenv("MOTOLII_UNSANDBOXED_MOD2");
    const bool use_sandbox =
        !(unsandboxed && std::strcmp(unsandboxed, "1") == 0);
    if (use_sandbox) {
      arg_storage = {
          "/usr/bin/sandbox-exec",
          "-p",
          build_mod2_seatbelt_profile(worker_path),
          "--",
          worker_path,
      };
    } else {
      arg_storage = {worker_path};
    }
#else
    arg_storage = {worker_path};
#endif
    std::vector<char*> argv;
    argv.reserve(arg_storage.size() + 1);
    for (auto& a : arg_storage) argv.push_back(a.data());
    argv.push_back(nullptr);

    std::vector<std::string> env_storage = build_clean_mod2_env();
    std::vector<char*> envp;
    envp.reserve(env_storage.size() + 1);
    for (auto& e : env_storage) envp.push_back(e.data());
    envp.push_back(nullptr);

    pid_t pid = -1;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    const int sp = posix_spawn(&pid, argv[0], &fa, &attr, argv.data(),
                               envp.data());
    posix_spawnattr_destroy(&attr);
#else
    posix_spawn_file_actions_addclose(&fa, p2c[0]);
    posix_spawn_file_actions_addclose(&fa, p2c[1]);
    posix_spawn_file_actions_addclose(&fa, c2p[0]);
    posix_spawn_file_actions_addclose(&fa, c2p[1]);
    const int sp = posix_spawn(&pid, argv[0], &fa, nullptr, argv.data(),
                               envp.data());
#endif
    posix_spawn_file_actions_destroy(&fa);
    close(p2c[0]);
    close(c2p[1]);
    if (sp != 0 || pid <= 0) {
      close(p2c[1]);
      close(c2p[0]);
      err = "posix_spawn() failed";
      return false;
    }
    pid_ = pid;
    to_child_ = p2c[1];
    from_child_ = c2p[0];
    ++gen_;
    cache_.clear();
    return true;
  }

  void stop_locked() {
    if (to_child_ >= 0) close(to_child_), to_child_ = -1;
    if (from_child_ >= 0) close(from_child_), from_child_ = -1;
    if (pid_ > 0) {
      kill(pid_, SIGKILL);
      waitpid(pid_, nullptr, 0);
      pid_ = -1;
    }
    cache_.clear();
  }

  bool write_timed(const uint8_t* p, size_t n, int timeout_ms,
                   std::string& err) {
    const auto deadline =
        std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    while (n > 0) {
      const int rem = (int)std::chrono::duration_cast<std::chrono::milliseconds>(
                          deadline - std::chrono::steady_clock::now())
                          .count();
      if (rem <= 0) return err = ".mod2 worker write timeout", false;
      struct pollfd pfd{to_child_, POLLOUT, 0};
      const int pr = poll(&pfd, 1, rem);
      if (pr < 0 && errno == EINTR) continue;
      if (pr <= 0) return err = ".mod2 worker write failed", false;
      const ssize_t w = write(to_child_, p, n);
      if (w < 0 && errno == EINTR) continue;
      if (w <= 0) return err = ".mod2 worker closed pipe", false;
      p += w;
      n -= (size_t)w;
    }
    return true;
  }

  bool read_timed(uint8_t* p, size_t n, int timeout_ms, std::string& err) {
    const auto deadline =
        std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    while (n > 0) {
      const int rem = (int)std::chrono::duration_cast<std::chrono::milliseconds>(
                          deadline - std::chrono::steady_clock::now())
                          .count();
      if (rem <= 0) return err = ".mod2 worker read timeout", false;
      struct pollfd pfd{from_child_, POLLIN, 0};
      const int pr = poll(&pfd, 1, rem);
      if (pr < 0 && errno == EINTR) continue;
      if (pr <= 0) return err = ".mod2 worker read failed", false;
      const ssize_t r = read(from_child_, p, n);
      if (r < 0 && errno == EINTR) continue;
      if (r <= 0) return err = ".mod2 worker exited unexpectedly", false;
      p += r;
      n -= (size_t)r;
    }
    return true;
  }

  bool rpc_locked(const std::vector<uint8_t>& req, std::vector<uint8_t>& reply,
                  int timeout_ms, std::string& err) {
    const uint32_t req_len = (uint32_t)req.size();
    if (!write_timed((const uint8_t*)&req_len, 4, timeout_ms, err) ||
        (req_len && !write_timed(req.data(), req_len, timeout_ms, err))) {
      stop_locked();
      return false;
    }
    uint32_t rep_len = 0;
    if (!read_timed((uint8_t*)&rep_len, 4, timeout_ms, err)) {
      stop_locked();
      return false;
    }
    if (rep_len > kMaxMod2ReplyBytes) {
      err = ".mod2 worker reply exceeds size limit";
      stop_locked();
      return false;
    }
    reply.resize(rep_len);
    if (rep_len && !read_timed(reply.data(), rep_len, timeout_ms, err)) {
      stop_locked();
      return false;
    }
    return true;
  }

  std::mutex mtx_;
  pid_t pid_ = -1;
  int to_child_ = -1;
  int from_child_ = -1;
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
    const int lua_i = (int)arg_idx + 1;
    if (lua_i >= 1 && lua_i <= argc && lua_type(L, lua_i) == LUA_TUSERDATA) {
      uint8_t* dst = (uint8_t*)lua_touserdata(L, lua_i);
      const size_t raw = lua_objlen(L, lua_i);
      const size_t cap = raw > 0 ? raw - 1 : 0;
      if (dst && len <= cap && len > 0)
        std::memcpy(dst, r.p + r.pos, len);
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
