// WorkerLaunchPolicy translation (macOS Seatbelt + sanitized env) over Subprocess.
#include "community/worker/worker_proc.h"

#include <filesystem>
#include <set>
#include <sstream>
#include <system_error>

namespace motolii {

namespace {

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

// Builds a strict macOS Seatbelt profile: deny-default, no network, no fork,
// read only system/runtime/Motolii/target-script paths, write only to explicit
// non-executable SHM directories.
std::string build_seatbelt_profile(const std::string& exe,
                                   const WorkerLaunchPolicy& policy) {
  std::ostringstream sb;
  sb << "(version 1)\n"
     << "(deny default)\n"
     << "(import \"system.sb\")\n";
  if (!policy.allow_network) sb << "(deny network*)\n";
  sb << "(deny process-fork)\n";

  std::set<std::string> exec_literals;
  std::set<std::string> exec_subpaths;
  collect_path_variants(exe, exec_literals);
  for (const auto& p : policy.allow_exec) {
    std::error_code ec;
    if (std::filesystem::is_directory(p, ec))
      collect_path_variants(p, exec_subpaths);
    else
      collect_path_variants(p, exec_literals);
  }
  emit_path_rules(sb, "allow process-exec", exec_literals, true);
  emit_path_rules(sb, "allow process-exec", exec_subpaths, false);

  // Metal / Dawn / IOSurface GPU access requires IOKit + Mach compiler lookup.
  sb << "(allow iokit-open)\n"
     << "(allow mach-lookup)\n"
     << "(allow ipc-posix-shm*)\n"
     << "(allow file-read-metadata)\n";
  if (!policy.allow_issue_ext.empty()) {
    std::set<std::string> ext_paths;
    for (const auto& p : policy.allow_issue_ext)
      collect_path_variants(p, ext_paths);
    emit_path_rules(sb, "allow file-issue-extension", ext_paths, false);
  }

  std::set<std::string> dylib_dirs = {
      "/System",
      "/usr",
      "/Library",
      "/Applications/Xcode.app",
      "/opt/homebrew",
      "/usr/local",
  };
  {
    std::error_code ec;
    const auto exe_real = std::filesystem::weakly_canonical(exe, ec);
    const auto parent =
        (!ec && !exe_real.empty()) ? exe_real.parent_path()
                                   : std::filesystem::path(exe).parent_path();
    if (!parent.empty())
      collect_path_variants(parent.generic_string(), dylib_dirs);
  }
  for (const auto& p : policy.allow_dylib) collect_path_variants(p, dylib_dirs);
  emit_path_rules(sb, "allow file-map-executable", dylib_dirs, false);

  std::set<std::string> read_paths = {
      "/System",
      "/usr",
      "/Library",
      "/Applications/Xcode.app",
      "/opt/homebrew",
      "/usr/local",
      "/private/etc",
      "/private/var/db",
      "/dev",
  };
  for (const auto& p : policy.allow_read) collect_path_variants(p, read_paths);
  for (const auto& p : policy.allow_write) collect_path_variants(p, read_paths);
  emit_path_rules(sb, "allow file-read*", read_paths, false);

  std::set<std::string> write_paths;
  for (const auto& p : policy.allow_write)
    collect_path_variants(p, write_paths);
  // Never allow dlopen/mmap-exec from any writable path (blocks drop-and-load).
  emit_path_rules(sb, "deny file-map-executable", write_paths, false);

  sb << "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n";
  emit_path_rules(sb, "allow file-write*", write_paths, false);
  return sb.str();
}
#endif

}  // namespace

WorkerProc::~WorkerProc() { stop(); }

bool WorkerProc::start(const std::vector<std::string>& argv,
                       const WorkerLaunchPolicy* policy) {
  stop();
  if (argv.empty() || argv[0].empty()) return false;

  std::vector<std::string> exec_args;
#ifdef __APPLE__
  if (policy && policy->sandbox) {
    exec_args.reserve(argv.size() + 4);
    exec_args.push_back("/usr/bin/sandbox-exec");
    exec_args.push_back("-p");
    exec_args.push_back(build_seatbelt_profile(argv[0], *policy));
    exec_args.push_back("--");
    for (const auto& a : argv) exec_args.push_back(a);
  } else {
    exec_args = argv;
  }
#else
  exec_args = argv;
#endif

  SubprocessOptions opts;
  if (policy) {
    opts.cwd = policy->cwd;
    opts.clean_env = true;
#ifndef _WIN32
    opts.env = {
        {"PATH", "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"},
        {"LANG", "C.UTF-8"},
        {"LC_ALL", "C.UTF-8"},
        {"HOME", "/nonexistent"},
    };
#endif
    for (const auto& [k, v] : policy->env) opts.env[k] = v;
  } else {
    opts.search_path = true;
  }
  return proc_.start(exec_args, opts);
}

}  // namespace motolii
