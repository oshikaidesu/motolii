// script_runner.h's Script: QuickJS-ng behind each(), with what each dialect
// needs evaluated before the file (Cavalry's names, the easings, leva's
// folder(), After Effects expressions, p5.js and the libraries a sketch names).
// Dialect-specific setup lives in run_ae.cpp, run_p5.cpp and run_cavalry.cpp;
// sketch query methods live in run_p5.cpp.
#include "community/script_runner/script_runner.h"

#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <condition_variable>
#include <cstring>
#include <fstream>
#include <functional>
#include <limits>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>

#include "base/file_read.h"
#include "community/quickjs/script_leva.h"
#include "community/script_runner/project_reads.h"
#include "community/script_runner/run_ae.h"
#include "community/script_runner/run_cavalry.h"
#include "community/script_runner/run_p5.h"
#include "community/script_runner/script_natives.h"
#include "community/script_runner/script_runner_own.h"
#include "community/sites/site_adapter.h"
#include "community/subtitles/subtitles.h"
#include "shelf/shelf_folders.h"

namespace motolii {

// Physics/transform property names returned by each().
const char* const script_copy_names[28] = {
    "x",             "y",              "z",             "size",
    "rotate",        "rotate_x",       "rotate_y",      "colour",
    "opacity",       "scale_x",        "scale_y",       "scale_z",
    "mass",          "gravityFactor",  "restitution",   "friction",
    "force",         "matrix",         "skew_x",        "skew_y",
    "impulse",       "torque",         "velocity",      "linearDamping",
    "angularDamping", "shape",         "physics3d",     "inheritVelocity"};

namespace {

constexpr long long kDefaultScriptMemMb = 2048;
constexpr int kDefaultScriptTimeoutMs = 2000;

long long max_script_mem_mb() {
  return static_cast<long long>(
      std::min<uint64_t>(1ull << 40, std::numeric_limits<size_t>::max() >> 20));
}

// Reads an optional host/user-configured ceiling (0 = unlimited, >0 = cap).
long long read_env_limit(const char* name, long long fallback,
                         long long max_val) {
  const char* raw = std::getenv(name);
  if (!raw || !*raw) return fallback;
  char* end = nullptr;
  const long long v = std::strtoll(raw, &end, 10);
  if (end == raw || v < 0) return fallback;
  return v == 0 ? 0 : std::min(v, max_val);
}

// Parses a positive `--key:N` comment directive; returns 0 if absent or non-positive.
long long parse_script_directive(const std::string& code, const char* key,
                                 long long max_val) {
  const size_t pos = code.find(key);
  if (pos == std::string::npos) return 0;
  const char* start = code.c_str() + pos + std::strlen(key);
  char* end = nullptr;
  const long long v = std::strtoll(start, &end, 10);
  if (end == start || v <= 0) return 0;
  return std::min(v, max_val);
}

// Script comments may only tighten limits within the host/user ceiling;
// they can never disable (`0`) or raise a positive ceiling.
long long clamp_script_limit(long long host_ceiling, long long script_request) {
  if (script_request <= 0) return host_ceiling;
  return host_ceiling == 0 ? script_request
                           : std::min(host_ceiling, script_request);
}

}  // namespace

Script::Script(const std::string& file, const std::string& p5,
               const std::string& film)
    : own(new Own) {
  const std::string code = read_text(file);
  const std::string
      form = adapter_form(code),
      src = adapter_js(
          code,
          form);  // (a form from the net told as a sketch: adapter.h)
  own->rt = JS_NewRuntime();
  const long long maxMemMb = max_script_mem_mb();
  const long long hostMemMb =
      read_env_limit("MOTOLII_SCRIPT_MEMORY_LIMIT_MB", kDefaultScriptMemMb,
                     maxMemMb);
  const long long memMb = clamp_script_limit(
      hostMemMb, parse_script_directive(code, "--memory_limit_mb:", maxMemMb));
  if (memMb > 0) JS_SetMemoryLimit(own->rt, static_cast<size_t>(memMb) << 20);

  const long long maxTimeout = std::numeric_limits<int>::max();
  const long long hostTimeoutMs =
      read_env_limit("MOTOLII_SCRIPT_TIMEOUT_MS", kDefaultScriptTimeoutMs,
                     maxTimeout);
  own->timeoutMs = static_cast<int>(clamp_script_limit(
      hostTimeoutMs,
      parse_script_directive(code, "--timeout_ms:", maxTimeout)));
  own->cx = JS_NewContext(own->rt);
  // What JavaScript itself has is noted before anything of ours is added, so
  // that a script can be asked what its runtime adds (Script::answers).
  {
    const char plain[] =
        "globalThis.__plain = Object.getOwnPropertyNames(globalThis)";
    JS_FreeValue(own->cx, JS_Eval(own->cx, plain, strlen(plain), "plain",
                                  JS_EVAL_TYPE_GLOBAL));
  }
  own->file = file, own->src = src, own->made_p5 = p5, own->made_film = film;
  const std::string ways = ways_prelude();
  JS_FreeValue(own->cx, JS_Eval(own->cx, ways.c_str(), ways.size(), "ways",
                                JS_EVAL_TYPE_GLOBAL));
  // Motolii's own stand-ins for Cavalry and for a script written as a row of
  // numbers, loaded from the .js beside their call sites so engine does not
  // ship JavaScript as C++ string literals.
  for (const char* prelude :
       {"cavalry_prelude", "rows_prelude", "host_prelude"}) {
    const std::string js = read_text(doc_engine(
        ("community/script_runner/" + std::string(prelude) + ".js").c_str()));
    JS_FreeValue(own->cx, JS_Eval(own->cx, js.c_str(), js.size(), prelude,
                                  JS_EVAL_TYPE_GLOBAL));
  }
  JS_FreeValue(
      own->cx,
      JS_Eval(own->cx, leva_prelude, strlen(leva_prelude), "leva",
              JS_EVAL_TYPE_GLOBAL));  // (folder(), as its parameters object
                                      // says its folds: script_leva.h)
  {  // The files a script came with: those of the folder named like it,
     // beside it (Fire/ for Fire.js). __text_read(name) gives one as text.
    JS_SetContextOpaque(own->cx, &own->film);
    own->film.beside = (std::filesystem::path(file).parent_path() /
                        std::filesystem::path(file).stem())
                           .generic_string();
    JSValue g = JS_GetGlobalObject(own->cx);
    JS_SetPropertyStr(own->cx, g, "__text_read",
                      JS_NewCFunction(own->cx, text_read, "__text_read", 1));
    JS_FreeValue(own->cx, g);
  }
  // AE expressions (run_ae.cpp).
  setup_ae_expressions(own->rt, own->cx, own->trouble);
  const bool sketch = own->sketch = !p5.empty() && script_is_sketch(src);
  // p5.js sketch (run_p5.cpp).
  if (sketch)
    setup_p5_sketch(own->cx, src, code, form, file, p5, own->made_film,
                    own->film, own->subtitles, own->trouble);
  // What any script may read of the project (project_reads.h).
  own->asks = project_reads_give(own->cx, src, &own->project);
  // Seed default values of --track@ / --check@ / --select@ headers for p5.js
  // sketches before setup()/first draw() runs so bare parameter names never
  // throw ReferenceError on construction.
  if (sketch) {
    std::istringstream head_in(code);
    const auto header_params = script_header_parameters(head_in);
    if (!header_params.empty()) {
      std::map<std::string, double> defs_num;
      std::map<std::string, std::string> defs_str;
      for (const ScriptParameter& k : header_params) {
        if (k.kind == "select") {
          const size_t sp = k.words.find(' ');
          defs_str[k.name] =
              sp == std::string::npos ? k.words : k.words.substr(0, sp);
        } else {
          defs_num[k.name] = k.usual;
        }
      }
      set_host_params(defs_num, defs_str);
    }
  }
  std::string body = src;
  if (sketch) {
    std::string marked = sketch_marked(src, &own->lines);
    JSValue told = JS_Eval(own->cx, marked.c_str(), marked.size(), file.c_str(),
                           JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(told))
      JS_FreeValue(own->cx, JS_GetException(own->cx)),
          own->lines.clear();  // (a file this reader misread runs as it is, its
                               // lines not told)
    else
      body = std::move(marked);
    JS_FreeValue(own->cx, told);
  } else if (!src.empty()) {
    // Cavalry object-literal wrapping (run_cavalry.cpp).
    body = wrap_cavalry_expression(own->cx, src, file);
  }
  // Detect ES modules via QuickJS's built-in detector instead of scanning lines.
  const bool isModule = !sketch && JS_DetectModule(body.c_str(), body.size());
  const std::string run =
      sketch ? body + "\n;\n" +
                   read_text(std::filesystem::path(p5).parent_path() / "stand" /
                             "p5_start.js")
      : isModule
          ? body +
                "\nif (typeof each !== 'undefined') globalThis.each = each;\n"
                "if (typeof sourceText !== 'undefined') globalThis.sourceText = sourceText;\n"
                "if (typeof textStyles !== 'undefined') globalThis.textStyles = textStyles;\n"
                "if (typeof relate !== 'undefined') globalThis.relate = relate;\n"
          : body;
  JSValue ran = JS_Eval(own->cx, run.c_str(), run.size(), file.c_str(),
                        isModule ? JS_EVAL_TYPE_MODULE : JS_EVAL_TYPE_GLOBAL);
  auto record_exception = [&](JSContext* ecx) {
    JSValue e = JS_GetException(ecx);
    JSValue stack = JS_GetPropertyStr(ecx, e, "stack");
    const char* s = JS_ToCString(ecx, e);
    const char* where =
        JS_IsString(stack) ? JS_ToCString(ecx, stack) : nullptr;
    own->trouble = std::string("the script ") + file + ": " + (s ? s : "?") +
                   (where ? std::string(" ") + where : "");
    JS_FreeCString(ecx, s), JS_FreeValue(ecx, e);
    if (where) JS_FreeCString(ecx, where);
    JS_FreeValue(ecx, stack);
  };
  if (JS_IsException(ran)) {
    record_exception(own->cx);
  } else if (sketch || isModule) {
    // Finish pending async setup() / ES module jobs and capture any rejected job exception.
    JSContext* job = nullptr;
    int jr = 0;
    for (int step = 0; step < 10000 && (jr = JS_ExecutePendingJob(own->rt, &job)) > 0;
         ++step) {
    }
    if (jr < 0 && job) record_exception(job);
  }
  JS_FreeValue(own->cx, ran);
  // Tweet-sized p5 sketches (#つぶやきProcessing) omit setup() and call
  // createCanvas() in the first draw(); step frame 0 under SketchTimeout so
  // width()/height() are final before sketch_canvas allocates.
  if (sketch && ok())
    said(
        "if (typeof globalThis.setup !== 'function' && "
        "typeof globalThis.draw === 'function') __to(0);");
  JSValue g = JS_GetGlobalObject(own->cx);
  own->each = JS_GetPropertyStr(own->cx, g, "each");
  own->text = JS_GetPropertyStr(own->cx, g, "sourceText");
  own->styles = JS_GetPropertyStr(own->cx, g, "textStyles");
  JSValue relFn = JS_GetPropertyStr(own->cx, g, "relate");
  JSValue drawFn = JS_GetPropertyStr(own->cx, g, "draw");
  own->relates = JS_IsFunction(own->cx, relFn) && !JS_IsFunction(own->cx, drawFn);
  JS_FreeValue(own->cx, relFn), JS_FreeValue(own->cx, drawFn);
  JS_FreeValue(own->cx, g);
  // TSL WGSL compilation is deferred to Script::wgsl() on demand so Script
  // construction and parallel copy helpers pay zero unused compiler cost.
  // A file that only says a layer's text or text styles places no copy.
  own->whole =
      !JS_IsFunction(own->cx, own->each) && !says_text() && !says_styles();
  own->parameters = JS_NewObject(own->cx), own->at = JS_NewObject(own->cx);
}
Script::~Script() {
  if (!own->cx) return;
  JS_FreeValue(own->cx, own->text);
  JS_FreeValue(own->cx, own->styles);
  JS_FreeValue(own->cx, own->each), JS_FreeValue(own->cx, own->parameters),
      JS_FreeValue(own->cx, own->at);
  for (JSAtom a : own->said)
    if (a != JS_ATOM_NULL) JS_FreeAtom(own->cx, a);
  JS_FreeContext(own->cx), JS_FreeRuntime(own->rt);
}
bool Script::ok() const { return own->trouble.empty(); }
void Script::reads(LayerReader read) { own->project.value = std::move(read); }
void Script::reads_pictures(ImageSampler sample, PointMapper point) {
  own->project.sample = std::move(sample),
  own->project.point = std::move(point);
}
void Script::reads_keys(KeyReader keys, LayerFinder named) {
  own->project.keys = std::move(keys), own->project.named = std::move(named);
}
void Script::reads_sound(SoundReader sound) {
  own->project.sound = std::move(sound);
}
void Script::reads_host(HostReads host) { own->project.host = std::move(host); }
bool Script::sketch() const { return own->sketch; }
bool Script::asks() const { return own->asks; }
bool Script::has_each() const {
  return own->cx && (JS_IsFunction(own->cx, own->each) || own->relates);
}
bool Script::says_text() const {
  return own->cx && JS_IsFunction(own->cx, own->text);
}
bool Script::says_styles() const {
  return own->cx && JS_IsFunction(own->cx, own->styles);
}
// Script::text() and Script::text_styles() are defined in run_ae.cpp.
bool Script::lays() const {
  return own->cx && (own->relates || (!own->whole && !own->sketch));
}
const std::string& Script::trouble() const { return own->trouble; }

std::vector<ScriptCopy> Script::copies(
    int n, double t, const std::map<std::string, double>& numbers,
    const std::map<std::string, std::string>& words, double unit,
    const std::vector<ScriptCopy>& before) {
  std::vector<ScriptCopy> all((size_t)std::max(n, 0));
  if (!ok() || n <= 0) return all;
  if (own->relates) {  // (a relation's relate(): the copies laid so far are
                       // its things, told at once; what it says of each goes
                       // on top of that copy, as each() does)
    parameters(numbers, words);
    JSContext* cx = own->cx;
    JS_UpdateStackTop(own->rt);
    JSValue g = JS_GetGlobalObject(cx);
    JSValue fn = JS_GetPropertyStr(cx, g, "__copies_by_relate");
    JSValue laid = JS_NewArray(cx);
    for (int i = 0; i < n; ++i) {
      const ScriptCopy c =
          (size_t)i < before.size() ? before[(size_t)i] : ScriptCopy{};
      const double vals[8] = {c.x,      c.y,        c.z,        c.size,
                              c.rotate, c.rotate_x, c.rotate_y, c.opacity};
      for (int j = 0; j < 8; ++j)
        JS_SetPropertyUint32(cx, laid, (uint32_t)(i * 8 + j),
                             JS_NewFloat64(cx, vals[j]));
    }
    JSValue argv[4] = {JS_NewInt32(cx, n), JS_NewFloat64(cx, t),
                       JS_DupValue(cx, own->parameters), laid};
    JSValue out = JS_IsFunction(cx, fn) ? JS_Call(cx, fn, g, 4, argv)
                                        : JS_UNDEFINED;
    for (JSValue& a : argv) JS_FreeValue(cx, a);
    JS_FreeValue(cx, fn), JS_FreeValue(cx, g);
    std::vector<double> said;
    if (!JS_IsException(out)) {
      size_t at = 0, bytes = 0, unit = 0, size = 0;
      JSValue buffer = JS_GetTypedArrayBuffer(cx, out, &at, &bytes, &unit);
      if (JS_IsException(buffer)) {
        JS_FreeValue(cx, JS_GetException(cx));
      } else {
        if (const uint8_t* data = JS_GetArrayBuffer(cx, &size, buffer);
            data && unit == sizeof(double) && at <= size && bytes <= size - at) {
          said.resize(bytes / sizeof(double));
          if (!said.empty())
            std::memcpy(said.data(), data + at, said.size() * sizeof(double));
        }
        JS_FreeValue(cx, buffer);
      }
    } else {
      JSValue e = JS_GetException(cx);
      if (own->trouble.empty()) {
        const char* s = JS_ToCString(cx, e);
        own->trouble =
            std::string("the sketch ") + own->file + ": " + (s ? s : "?");
        JS_FreeCString(cx, s);
      }
      JS_FreeValue(cx, e);
    }
    JS_FreeValue(cx, out);
    if (said.size() != (size_t)n * 8) return all;
    for (size_t i = 0; i < (size_t)n; ++i) {
      ScriptCopy& c = all[i];
      const double* v = &said[i * 8];
      c.x = v[0], c.y = v[1], c.z = v[2], c.size = v[3], c.rotate = v[4],
      c.rotate_x = v[5], c.rotate_y = v[6], c.opacity = v[7];
    }
    return all;
  }
  if (!own->whole) {  // (the parameters told once, then each copy asked)
    const auto tell = [&](Script& s) {
      s.parameters(numbers, words);
      JS_SetPropertyStr(
          s.own->cx, s.own->parameters, "px",
          JS_NewFloat64(s.own->cx,
                        unit));  // (k.px: a pixel of the document in the
                                 // stage's units, so an expression written in
                                 // After Effects' pixels says where)
      JSValue g = JS_GetGlobalObject(s.own->cx);
      JS_SetPropertyStr(s.own->cx, g, "__hostK",
                        JS_DupValue(s.own->cx, s.own->parameters));
      const auto it = numbers.find("time");
      JS_SetPropertyStr(
          s.own->cx, g, "__hostT",
          JS_NewFloat64(s.own->cx, it != numbers.end() ? it->second : t));
      JS_FreeValue(s.own->cx, g);
    };
    const auto lay = [&](Script& s, int from, int to) {
      for (int i = from; i < to; ++i)
        all[(size_t)i] =
            s.ask(i, n, t,
                  (size_t)i < before.size() ? before[(size_t)i] : ScriptCopy{});
    };
    tell(*this);
    // Many copies are shared among threads, each asking a Script of its own:
    // one QuickJS runtime runs on one thread at a time. 1,000 copies take
    // 0.6 ms on one thread (Apple M4, docs/design/next_expressions.md), so a
    // thread gets at least that many. A sketch's each() reads the frames its
    // draw() made in order, and a script that reads other layers asks the
    // document, held by this thread: both stay on this thread.
    constexpr int kCopiesAThread = 1000;
    int parts =
        own->sketch || own->asks
            ? 1
            : std::min<int>(
                  (int)std::max(1u, std::thread::hardware_concurrency()),
                  n / kCopiesAThread);
    while (parts > 1 && (int)own->helpers.size() < parts - 1)
      own->helpers.push_back(
          std::make_unique<Script>(own->file, own->made_p5, own->made_film));
    for (int p = 1; p < parts; ++p)
      if (!own->helpers[(size_t)p - 1]->ok()) parts = 1;
    if (parts > 1) {
      // Reuse a persistent worker pool across frames instead of spawning and
      // joining OS threads on every frame.
      struct CopyPool {
        std::mutex mu;
        std::condition_variable cv, done_cv;
        std::vector<std::thread> workers;
        std::vector<std::function<void()>> jobs;
        size_t next = 0, pending = 0;
        bool stop = false;
        CopyPool() {
          const unsigned hw = std::max(1u, std::thread::hardware_concurrency());
          const unsigned n = hw > 1 ? hw - 1 : 1;
          workers.reserve(n);
          for (unsigned i = 0; i < n; ++i)
            workers.emplace_back([this] {
              for (;;) {
                std::function<void()> fn;
                {
                  std::unique_lock<std::mutex> lk(mu);
                  cv.wait(lk, [this] { return stop || next < jobs.size(); });
                  if (stop && next >= jobs.size()) return;
                  fn = std::move(jobs[next++]);
                }
                fn();
                {
                  std::lock_guard<std::mutex> lk(mu);
                  if (--pending == 0) done_cv.notify_one();
                }
              }
            });
        }
        ~CopyPool() {
          {
            std::lock_guard<std::mutex> lk(mu);
            stop = true;
          }
          cv.notify_all();
          for (std::thread& w : workers) w.join();
        }
        void run(std::vector<std::function<void()>>&& batch,
                 const std::function<void()>& mainJob) {
          static std::mutex call_mu;
          std::lock_guard<std::mutex> serial(call_mu);
          {
            std::lock_guard<std::mutex> lk(mu);
            jobs = std::move(batch);
            next = 0;
            pending = jobs.size();
          }
          cv.notify_all();
          mainJob();
          std::unique_lock<std::mutex> lk(mu);
          done_cv.wait(lk, [this] { return pending == 0; });
          jobs.clear();
        }
      };
      static CopyPool pool;
      std::vector<std::function<void()>> batch;
      batch.reserve((size_t)(parts - 1));
      for (int p = 1; p < parts; ++p)
        batch.emplace_back([&, p] {
          Script& h = *own->helpers[(size_t)p - 1];
          tell(h);
          lay(h, n * p / parts, n * (p + 1) / parts);
        });
      pool.run(std::move(batch), [&] { lay(*this, 0, n / parts); });
    } else {
      lay(*this, 0, n);
    }
    for (int p = 1; p < parts; ++p)
      if (const std::string& why = own->helpers[(size_t)p - 1]->trouble();
          !why.empty())
        own->trouble = why;
    return all;
  }
  // Cavalry PointCloud: the whole file says every copy at once
  // (run_cavalry.cpp).
  run_cavalry_whole(own->cx, own->rt, own->src, own->file, numbers, words, n, t,
                    unit, all, own->trouble);
  return all;
}

void Script::parameters(const std::map<std::string, double>& numbers,
                        const std::map<std::string, std::string>& words) {
  if (!own->cx) return;
  JSContext* cx = own->cx;
  for (const auto& [name, v] : numbers)
    JS_SetPropertyStr(cx, own->parameters, name.c_str(), JS_NewFloat64(cx, v));
  for (const auto& [name, w] : words)
    JS_SetPropertyStr(cx, own->parameters, name.c_str(),
                      JS_NewString(cx, w.c_str()));
  leva_colours(
      cx, own->parameters, numbers,
      words);  // (k.tint "#rrggbb", as leva returns a colour: script_leva.h)
}
// Script::ask() is defined in run_p5.cpp (the per-copy each() evaluation,
// alongside the other Script methods that call into the QuickJS runtime).

}  // namespace motolii
