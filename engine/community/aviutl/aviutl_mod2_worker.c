// Isolated x86_64 Windows PE32+ (.mod2) worker for macOS (Rosetta 2) and Linux.
// Runs unmodified AviUtl2 script modules without Wine via ms_abi Win32/CRT stubs.
#define _DARWIN_C_SOURCE 1
#define _GNU_SOURCE 1

#include "community/aviutl/aviutl_mod2_proto.h"

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#include <sys/ucontext.h>
#endif

#if !defined(__x86_64__)
#error "aviutl_mod2_worker.c must be compiled as x86_64 (runs via Rosetta 2 on Apple Silicon)"
#endif

#define MSABI __attribute__((ms_abi))

// ---- AviUtl2 module2.h ABI ----
typedef struct SCRIPT_MODULE_PARAM SCRIPT_MODULE_PARAM;
typedef void (MSABI *ScriptModFn)(SCRIPT_MODULE_PARAM*);

typedef struct {
  const uint16_t* name;
  ScriptModFn func;
} SCRIPT_MODULE_FUNCTION;

typedef struct {
  const uint16_t* information;
  const SCRIPT_MODULE_FUNCTION* functions;
} SCRIPT_MODULE_TABLE;

struct SCRIPT_MODULE_PARAM {
  int (MSABI *get_param_num)(void);
  int (MSABI *get_param_int)(int index);
  double (MSABI *get_param_double)(int index);
  const char* (MSABI *get_param_string)(int index);
  void* (MSABI *get_param_data)(int index);
  int (MSABI *get_param_table_int)(int index, const char* key);
  double (MSABI *get_param_table_double)(int index, const char* key);
  const char* (MSABI *get_param_table_string)(int index, const char* key);
  int (MSABI *get_param_array_num)(int index);
  int (MSABI *get_param_array_int)(int index, int key);
  double (MSABI *get_param_array_double)(int index, int key);
  const char* (MSABI *get_param_array_string)(int index, int key);
  void (MSABI *push_result_int)(int value);
  void (MSABI *push_result_double)(double value);
  void (MSABI *push_result_string)(const char* value);
  void (MSABI *push_result_data)(const void* value);
  void (MSABI *push_result_table_int)(const char** key, const int* value, int num);
  void (MSABI *push_result_table_double)(const char** key, const double* value, int num);
  void (MSABI *push_result_table_string)(const char** key, const char** value, int num);
  void (MSABI *push_result_array_int)(const int* value, int num);
  void (MSABI *push_result_array_double)(const double* value, int num);
  void (MSABI *push_result_array_string)(const char** value, int num);
  void (MSABI *set_error)(const char* message);
  bool (MSABI *get_param_boolean)(int index);
  void (MSABI *push_result_boolean)(bool value);
  bool (MSABI *get_param_table_boolean)(int index, const char* key);
  void (MSABI *push_result_array_boolean)(const bool* value, int num);
  void (MSABI *push_result_table_boolean)(const char** key, const bool* value, int num);
  void* edit;
  void (MSABI *push_result_function)(ScriptModFn func, void* userdata);
  void* deprecated_push_result_meta_table;
  void* userdata;
  void* push_result_meta_table;
  void* get_param_meta_table;
  int (MSABI *get_param_type)(int index);
};

// ---- Crash diagnostics ----
static uint8_t* g_last_pe_base = NULL;
static void segv_handler(int sig, siginfo_t* si, void* uctx) {
#ifdef __APPLE__
  ucontext_t* uc = (ucontext_t*)uctx;
  uint64_t rip = uc->uc_mcontext->__ss.__rip;
  fprintf(stderr, "[motolii_mod2_worker] sig=%d fault=%p rip=0x%llx (rva=0x%llx)\n",
          sig, si->si_addr, (unsigned long long)rip,
          (unsigned long long)(rip - (uint64_t)(uintptr_t)g_last_pe_base));
#else
  (void)uctx;
  fprintf(stderr, "[motolii_mod2_worker] sig=%d fault=%p\n", sig, si->si_addr);
#endif
  fflush(stderr);
  _exit(128 + sig);
}

// ---- Windows TEB / TLS emulation without touching macOS GS ----
typedef struct {
  uint64_t teb_self;   // GS:[0x30]
  uint64_t tls_array;  // GS:[0x58]
  uint64_t peb_ptr;    // GS:[0x60]
  uint64_t stack_base; // GS:[0x08]
  uint64_t stack_lim;  // GS:[0x10]
  uint8_t  teb[0x100];
  uint8_t  peb[0x100];
  uint64_t tls_ptrs[16];
  uint8_t  tls_data[65536];
} FakeWinTeb;

// ---- Per-thread Windows static .tls via macOS GS pthread slot ----
#define MAX_MODS 64
typedef struct {
  uint64_t ptrs[MAX_MODS];
} ThreadTls;

static pthread_key_t g_win_tls_key;
static uint32_t g_gs_tls_off = 0;
static ThreadTls* g_main_tls = NULL;
static pthread_mutex_t g_mod_tls_mtx = PTHREAD_MUTEX_INITIALIZER;
static uint8_t* g_mod_tls_tpl[MAX_MODS];
static size_t g_mod_tls_init_sz[MAX_MODS];
static size_t g_mod_tls_total_sz[MAX_MODS];

static void free_thread_tls(void* p) {
  ThreadTls* tt = (ThreadTls*)p;
  if (!tt) return;
  for (int i = 0; i < MAX_MODS; ++i) free((void*)(uintptr_t)tt->ptrs[i]);
  free(tt);
}

static ThreadTls* alloc_thread_tls(void) {
  ThreadTls* tt = (ThreadTls*)calloc(1, sizeof(ThreadTls));
  pthread_mutex_lock(&g_mod_tls_mtx);
  for (int i = 0; i < MAX_MODS; ++i) {
    if (g_mod_tls_total_sz[i] > 0) {
      uint8_t* blk = (uint8_t*)calloc(1, g_mod_tls_total_sz[i]);
      if (g_mod_tls_tpl[i] && g_mod_tls_init_sz[i])
        memcpy(blk, g_mod_tls_tpl[i], g_mod_tls_init_sz[i]);
      tt->ptrs[i] = (uint64_t)(uintptr_t)blk;
    }
  }
  pthread_mutex_unlock(&g_mod_tls_mtx);
  return tt;
}

static void init_per_thread_tls(void) {
  pthread_key_create(&g_win_tls_key, free_thread_tls);
  const uint64_t magic = 0x57494E544C533538ULL;
  pthread_setspecific(g_win_tls_key, (void*)(uintptr_t)magic);
  for (uint32_t off = 0; off < 0x2000; off += 8) {
    uint64_t val = 0;
    __asm__ volatile("movq %%gs:(%1), %0" : "=r"(val) : "r"((uintptr_t)off));
    if (val == magic) {
      g_gs_tls_off = off;
      break;
    }
  }
  g_main_tls = (ThreadTls*)calloc(1, sizeof(ThreadTls));
  pthread_setspecific(g_win_tls_key, g_main_tls);
}

// Rewrites 9-byte `mov reg64, gs:[off]` inside executable PE sections only.
// Retargets GS:[0x58] to macOS's per-thread pthread slot and other TEB/PEB
// fields to RIP-relative loads from FakeWinTeb placed after the PE image.
static int patch_gs_teb_loads(uint8_t* code, size_t code_size, FakeWinTeb* slots) {
  int patched = 0;
  for (size_t i = 0; i + 9 <= code_size; ++i) {
    if (code[i] == 0x65 && (code[i + 1] == 0x48 || code[i + 1] == 0x4C) &&
        code[i + 2] == 0x8B && (code[i + 3] & 0xC7) == 0x04 && code[i + 4] == 0x25) {
      uint32_t gs_off = 0;
      memcpy(&gs_off, code + i + 5, 4);
      if (gs_off == 0x58 && g_gs_tls_off != 0) {
        memcpy(code + i + 5, &g_gs_tls_off, 4);
        ++patched;
        i += 8;
        continue;
      }
      uint64_t* target_slot = NULL;
      if (gs_off == 0x30) target_slot = &slots->teb_self;
      else if (gs_off == 0x58) target_slot = &slots->tls_array;
      else if (gs_off == 0x60) target_slot = &slots->peb_ptr;
      else if (gs_off == 0x08) target_slot = &slots->stack_base;
      else if (gs_off == 0x10) target_slot = &slots->stack_lim;
      if (target_slot) {
        int64_t disp = (int64_t)(uintptr_t)target_slot - (int64_t)(uintptr_t)(code + i + 7);
        if (disp < INT32_MIN || disp > INT32_MAX) continue;
        uint8_t rex = code[i + 1];
        uint8_t reg_bits = code[i + 3] & 0x38;
        int32_t disp32 = (int32_t)disp;
        code[i + 0] = rex;
        code[i + 1] = 0x8B;
        code[i + 2] = reg_bits | 0x05;
        memcpy(code + i + 3, &disp32, 4);
        code[i + 7] = 0x90;
        code[i + 8] = 0x90;
        ++patched;
        i += 8;
      }
    }
  }
  return patched;
}

// ---- UTF-16 helpers ----
static char* utf16_to_utf8_dup(const uint16_t* s) {
  if (!s) return strdup("");
  size_t cap = 64, len = 0;
  char* out = (char*)malloc(cap);
  for (; *s; ++s) {
    if (len + 6 >= cap) { cap *= 2; out = (char*)realloc(out, cap); }
    uint32_t c = *s;
    if (c >= 0xD800 && c <= 0xDBFF && s[1] >= 0xDC00 && s[1] <= 0xDFFF) {
      c = 0x10000 + (((c - 0xD800) << 10) | (s[1] - 0xDC00));
      ++s;
    }
    if (c < 0x80) {
      out[len++] = (char)c;
    } else if (c < 0x800) {
      out[len++] = (char)(0xC0 | (c >> 6));
      out[len++] = (char)(0x80 | (c & 0x3F));
    } else if (c < 0x10000) {
      out[len++] = (char)(0xE0 | (c >> 12));
      out[len++] = (char)(0x80 | ((c >> 6) & 0x3F));
      out[len++] = (char)(0x80 | (c & 0x3F));
    } else {
      out[len++] = (char)(0xF0 | (c >> 18));
      out[len++] = (char)(0x80 | ((c >> 12) & 0x3F));
      out[len++] = (char)(0x80 | ((c >> 6) & 0x3F));
      out[len++] = (char)(0x80 | (c & 0x3F));
    }
  }
  out[len] = '\0';
  return out;
}

static bool ascii_contains_ci(const char* hay, const char* needle) {
  if (!hay || !needle) return false;
  size_t nlen = strlen(needle);
  for (const char* p = hay; *p; ++p)
    if (strncasecmp(p, needle, nlen) == 0) return true;
  return false;
}

static void abs_timeout(struct timespec* ts, uint32_t ms) {
  struct timeval tv;
  gettimeofday(&tv, NULL);
  uint64_t ns = (uint64_t)tv.tv_usec * 1000ULL + (uint64_t)ms * 1000000ULL;
  ts->tv_sec = tv.tv_sec + (time_t)(ns / 1000000000ULL);
  ts->tv_nsec = (long)(ns % 1000000000ULL);
}

// ---- Win32 synchronization, threading & CRT stubs ----
static __thread uint32_t g_last_error = 0;

// Hashed wait buckets for SRWLOCK, CONDITION_VARIABLE, WaitOnAddress, InitOnce.
#define WAIT_BUCKETS 64
typedef struct {
  pthread_mutex_t mtx;
  pthread_cond_t cv;
} WaitBucket;
static WaitBucket g_wait[WAIT_BUCKETS];
static void init_wait_buckets(void) {
  for (int i = 0; i < WAIT_BUCKETS; ++i) {
    pthread_mutex_init(&g_wait[i].mtx, NULL);
    pthread_cond_init(&g_wait[i].cv, NULL);
  }
}
static WaitBucket* bucket_for(const volatile void* addr) {
  uintptr_t h = (uintptr_t)addr;
  h ^= h >> 16;
  h *= 0x45d9f3bU;
  return &g_wait[(h >> 3) & (WAIT_BUCKETS - 1)];
}

// Kernel handle table for Event / Semaphore / Mutex / Thread.
enum {
  KH_NONE = 0,
  KH_EVENT = 1,
  KH_SEM = 2,
  KH_MUTEX = 3,
  KH_THREAD = 4,
};
typedef struct {
  int kind;
  pthread_mutex_t mtx;
  pthread_cond_t cv;
  bool manual_reset;
  bool signaled;
  int32_t count;
  int32_t max_count;
  pthread_t thread;
  uint32_t exit_code;
  bool done;
  int refcount;
} KernelObj;

#define HANDLE_MAGIC 0x40000ULL
#define MAX_HANDLES 1024
static pthread_mutex_t g_handle_mtx = PTHREAD_MUTEX_INITIALIZER;
static KernelObj* g_handles[MAX_HANDLES];

static void* alloc_handle(int kind, KernelObj** out_obj) {
  KernelObj* o = (KernelObj*)calloc(1, sizeof(KernelObj));
  o->kind = kind;
  o->refcount = 1;
  pthread_mutex_init(&o->mtx, NULL);
  pthread_cond_init(&o->cv, NULL);
  pthread_mutex_lock(&g_handle_mtx);
  for (int i = 1; i < MAX_HANDLES; ++i) {
    if (!g_handles[i]) {
      g_handles[i] = o;
      pthread_mutex_unlock(&g_handle_mtx);
      if (out_obj) *out_obj = o;
      return (void*)(HANDLE_MAGIC + (uintptr_t)i);
    }
  }
  pthread_mutex_unlock(&g_handle_mtx);
  pthread_cond_destroy(&o->cv);
  pthread_mutex_destroy(&o->mtx);
  free(o);
  return NULL;
}

static KernelObj* get_handle_obj(void* h) {
  uintptr_t v = (uintptr_t)h;
  if (v <= HANDLE_MAGIC || v >= HANDLE_MAGIC + MAX_HANDLES) return NULL;
  pthread_mutex_lock(&g_handle_mtx);
  KernelObj* o = g_handles[v - HANDLE_MAGIC];
  if (o) o->refcount++;
  pthread_mutex_unlock(&g_handle_mtx);
  return o;
}

static void release_handle_obj(KernelObj* o) {
  if (!o) return;
  pthread_mutex_lock(&g_handle_mtx);
  int rc = --o->refcount;
  pthread_mutex_unlock(&g_handle_mtx);
  if (rc <= 0) {
    pthread_cond_destroy(&o->cv);
    pthread_mutex_destroy(&o->mtx);
    free(o);
  }
}

typedef struct {
  uint32_t (MSABI *start)(void*);
  void* param;
  KernelObj* obj;
} ThreadLaunch;

static void* thread_trampoline(void* raw) {
  ThreadLaunch* tl = (ThreadLaunch*)raw;
  uint32_t (MSABI *fn)(void*) = tl->start;
  void* param = tl->param;
  KernelObj* obj = tl->obj;
  free(tl);
  if (g_gs_tls_off != 0) pthread_setspecific(g_win_tls_key, alloc_thread_tls());
  uint32_t rc = fn ? fn(param) : 0;
  pthread_mutex_lock(&obj->mtx);
  obj->exit_code = rc;
  obj->done = true;
  obj->signaled = true;
  pthread_cond_broadcast(&obj->cv);
  pthread_mutex_unlock(&obj->mtx);
  release_handle_obj(obj);
  return NULL;
}

static void* MSABI w_CreateThread(void* sec, size_t stack, void* start,
                                  void* param, uint32_t flags, uint32_t* tid_out) {
  (void)sec; (void)flags;
  KernelObj* obj = NULL;
  void* h = alloc_handle(KH_THREAD, &obj);
  if (!h) return NULL;
  pthread_mutex_lock(&g_handle_mtx);
  obj->refcount++;
  pthread_mutex_unlock(&g_handle_mtx);
  ThreadLaunch* tl = (ThreadLaunch*)malloc(sizeof(ThreadLaunch));
  tl->start = (uint32_t (MSABI *)(void*))start;
  tl->param = param;
  tl->obj = obj;
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  if (stack >= 65536) pthread_attr_setstacksize(&attr, stack);
  else pthread_attr_setstacksize(&attr, 4 * 1024 * 1024);
  pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
  int err = pthread_create(&obj->thread, &attr, thread_trampoline, tl);
  pthread_attr_destroy(&attr);
  if (err != 0) {
    free(tl);
    release_handle_obj(obj);
    return NULL;
  }
  if (tid_out) *tid_out = (uint32_t)(uintptr_t)obj->thread;
  return h;
}
static int MSABI w_GetExitCodeThread(void* h, uint32_t* code) {
  KernelObj* o = get_handle_obj(h);
  if (!o || o->kind != KH_THREAD) { release_handle_obj(o); return 0; }
  pthread_mutex_lock(&o->mtx);
  if (code) *code = o->done ? o->exit_code : 259U; /* STILL_ACTIVE */
  pthread_mutex_unlock(&o->mtx);
  release_handle_obj(o);
  return 1;
}
static int MSABI w_SetThreadPriority(void* h, int p) { (void)h; (void)p; return 1; }
static int MSABI w_SetThreadDescription(void* h, const uint16_t* d) { (void)h; (void)d; return 0; }
static int MSABI w_SetThreadStackGuarantee(uint32_t* sz) {
  if (sz && *sz == 0) *sz = 65536;
  return 1;
}
static uint32_t MSABI w_ResumeThread(void* h) { (void)h; return 0; }
static int MSABI w_SwitchToThread(void) { sched_yield(); return 1; }

// Windows Threadpool Work (used by MSVC std::execution::par / PPL).
typedef struct {
  void (MSABI *cb)(void* inst, void* ctx, void* work);
  void* ctx;
} WinTpWork;
static void* MSABI w_CreateThreadpoolWork(void* cb, void* ctx, void* env) {
  (void)env;
  WinTpWork* w = (WinTpWork*)malloc(sizeof(WinTpWork));
  w->cb = (void (MSABI *)(void*, void*, void*))cb;
  w->ctx = ctx;
  return w;
}
static void MSABI w_SubmitThreadpoolWork(void* work) {
  WinTpWork* w = (WinTpWork*)work;
  if (w && w->cb) w->cb(NULL, w->ctx, work);
}
static void MSABI w_WaitForThreadpoolWorkCallbacks(void* work, int cancel) {
  (void)work; (void)cancel;
}
static void MSABI w_CloseThreadpoolWork(void* work) { free(work); }
static int MSABI w_TrySubmitThreadpoolCallback(void* cb, void* ctx, void* env) {
  (void)env;
  typedef void (MSABI *CbFn)(void*, void*);
  if (cb) ((CbFn)cb)(NULL, ctx);
  return 1;
}

static void* MSABI w_CreateEventW(void* sec, int manual, int init, const uint16_t* name) {
  (void)sec; (void)name;
  KernelObj* o = NULL;
  void* h = alloc_handle(KH_EVENT, &o);
  if (o) { o->manual_reset = manual != 0; o->signaled = init != 0; }
  return h;
}
static void* MSABI w_CreateEventA(void* sec, int manual, int init, const char* name) {
  (void)name; return w_CreateEventW(sec, manual, init, NULL);
}
static void* MSABI w_CreateEventExW(void* sec, const uint16_t* name, uint32_t flags, uint32_t acc) {
  (void)acc; return w_CreateEventW(sec, (flags & 1) != 0, (flags & 2) != 0, name);
}
static int MSABI w_SetEvent(void* h) {
  KernelObj* o = get_handle_obj(h);
  if (!o || o->kind != KH_EVENT) { release_handle_obj(o); return 0; }
  pthread_mutex_lock(&o->mtx);
  o->signaled = true;
  if (o->manual_reset) pthread_cond_broadcast(&o->cv);
  else pthread_cond_signal(&o->cv);
  pthread_mutex_unlock(&o->mtx);
  release_handle_obj(o);
  return 1;
}
static int MSABI w_ResetEvent(void* h) {
  KernelObj* o = get_handle_obj(h);
  if (!o || o->kind != KH_EVENT) { release_handle_obj(o); return 0; }
  pthread_mutex_lock(&o->mtx);
  o->signaled = false;
  pthread_mutex_unlock(&o->mtx);
  release_handle_obj(o);
  return 1;
}
static void* MSABI w_CreateSemaphoreW(void* sec, int32_t init, int32_t maxc, const uint16_t* name) {
  (void)sec; (void)name;
  KernelObj* o = NULL;
  void* h = alloc_handle(KH_SEM, &o);
  if (o) { o->count = init; o->max_count = maxc; }
  return h;
}
static void* MSABI w_CreateSemaphoreExW(void* sec, int32_t init, int32_t maxc,
                                        const uint16_t* name, uint32_t flags, uint32_t acc) {
  (void)flags; (void)acc; return w_CreateSemaphoreW(sec, init, maxc, name);
}
static int MSABI w_ReleaseSemaphore(void* h, int32_t rel, int32_t* prev) {
  KernelObj* o = get_handle_obj(h);
  if (!o || o->kind != KH_SEM) { release_handle_obj(o); return 0; }
  pthread_mutex_lock(&o->mtx);
  if (prev) *prev = o->count;
  o->count += rel;
  if (o->count > o->max_count && o->max_count > 0) o->count = o->max_count;
  pthread_cond_broadcast(&o->cv);
  pthread_mutex_unlock(&o->mtx);
  release_handle_obj(o);
  return 1;
}
static void* MSABI w_CreateMutexW(void* sec, int owner, const uint16_t* name) {
  (void)sec; (void)name;
  KernelObj* o = NULL;
  void* h = alloc_handle(KH_MUTEX, &o);
  if (o) o->signaled = !owner;
  return h;
}
static void* MSABI w_CreateMutexExW(void* sec, const uint16_t* name, uint32_t flags, uint32_t acc) {
  (void)acc; return w_CreateMutexW(sec, (flags & 1) != 0, name);
}
static int MSABI w_ReleaseMutex(void* h) {
  KernelObj* o = get_handle_obj(h);
  if (!o || o->kind != KH_MUTEX) { release_handle_obj(o); return 0; }
  pthread_mutex_lock(&o->mtx);
  o->signaled = true;
  pthread_cond_signal(&o->cv);
  pthread_mutex_unlock(&o->mtx);
  release_handle_obj(o);
  return 1;
}

static uint32_t MSABI w_WaitForSingleObjectEx(void* h, uint32_t ms, int alertable) {
  (void)alertable;
  KernelObj* o = get_handle_obj(h);
  if (!o) return 0; /* WAIT_OBJECT_0 */
  struct timespec ts;
  if (ms != 0xFFFFFFFFU) abs_timeout(&ts, ms);
  uint32_t ret = 0;
  pthread_mutex_lock(&o->mtx);
  for (;;) {
    bool ready = false;
    if (o->kind == KH_EVENT) {
      if (o->signaled) { ready = true; if (!o->manual_reset) o->signaled = false; }
    } else if (o->kind == KH_SEM) {
      if (o->count > 0) { ready = true; o->count--; }
    } else if (o->kind == KH_MUTEX) {
      if (o->signaled) { ready = true; o->signaled = false; }
    } else if (o->kind == KH_THREAD) {
      if (o->done) ready = true;
    }
    if (ready) { ret = 0; break; }
    if (ms == 0) { ret = 258U; break; } /* WAIT_TIMEOUT */
    int rc = (ms == 0xFFFFFFFFU)
                 ? pthread_cond_wait(&o->cv, &o->mtx)
                 : pthread_cond_timedwait(&o->cv, &o->mtx, &ts);
    if (rc == ETIMEDOUT) { ret = 258U; break; }
  }
  pthread_mutex_unlock(&o->mtx);
  release_handle_obj(o);
  return ret;
}
static uint32_t MSABI w_WaitForSingleObject(void* h, uint32_t ms) {
  return w_WaitForSingleObjectEx(h, ms, 0);
}
static uint32_t MSABI w_WaitForMultipleObjectsEx(uint32_t count, void* const* hs,
                                                 int wait_all, uint32_t ms, int alertable) {
  (void)alertable;
  if (!hs || count == 0) return 0xFFFFFFFFU;
  if (wait_all) {
    for (uint32_t i = 0; i < count; ++i) {
      uint32_t r = w_WaitForSingleObjectEx(hs[i], ms, 0);
      if (r != 0) return r;
    }
    return 0;
  }
  struct timeval start, now;
  gettimeofday(&start, NULL);
  for (;;) {
    for (uint32_t i = 0; i < count; ++i)
      if (w_WaitForSingleObjectEx(hs[i], 0, 0) == 0) return i;
    if (ms == 0) return 258U;
    if (ms != 0xFFFFFFFFU) {
      gettimeofday(&now, NULL);
      uint64_t el = (uint64_t)(now.tv_sec - start.tv_sec) * 1000ULL +
                    (uint64_t)(now.tv_usec - start.tv_usec) / 1000ULL;
      if (el >= ms) return 258U;
    }
    usleep(500);
  }
}
static uint32_t MSABI w_WaitForMultipleObjects(uint32_t count, void* const* hs,
                                               int wait_all, uint32_t ms) {
  return w_WaitForMultipleObjectsEx(count, hs, wait_all, ms, 0);
}

static int MSABI w_CloseHandle(void* h) {
  uintptr_t v = (uintptr_t)h;
  if (v > HANDLE_MAGIC && v < HANDLE_MAGIC + MAX_HANDLES) {
    pthread_mutex_lock(&g_handle_mtx);
    KernelObj* o = g_handles[v - HANDLE_MAGIC];
    g_handles[v - HANDLE_MAGIC] = NULL;
    pthread_mutex_unlock(&g_handle_mtx);
    release_handle_obj(o);
  }
  return 1;
}

// Heap allocations track requested size in a 16-byte header so HeapSize works.
typedef struct { size_t size; size_t magic; } HeapHdr;
static void* MSABI w_GetProcessHeap(void) { return (void*)0x10001; }
static void* MSABI w_HeapCreate(uint32_t o, size_t i, size_t m) {
  (void)o; (void)i; (void)m; return (void*)0x10001;
}
static int MSABI w_HeapDestroy(void* h) { (void)h; return 1; }
static void* MSABI w_HeapAlloc(void* heap, uint32_t flags, size_t bytes) {
  (void)heap;
  size_t total = bytes + sizeof(HeapHdr);
  HeapHdr* h = (HeapHdr*)((flags & 8) ? calloc(1, total) : malloc(total));
  if (!h) return NULL;
  h->size = bytes;
  h->magic = 0x4845415053495A45ULL;
  return (void*)(h + 1);
}
static void* MSABI w_HeapReAlloc(void* heap, uint32_t flags, void* mem, size_t bytes) {
  (void)heap;
  if (!mem) return w_HeapAlloc(heap, flags, bytes);
  HeapHdr* old = ((HeapHdr*)mem) - 1;
  size_t old_sz = old->size;
  HeapHdr* h = (HeapHdr*)realloc(old, bytes + sizeof(HeapHdr));
  if (!h) return NULL;
  if ((flags & 8) && bytes > old_sz)
    memset((char*)(h + 1) + old_sz, 0, bytes - old_sz);
  h->size = bytes;
  return (void*)(h + 1);
}
static int MSABI w_HeapFree(void* heap, uint32_t flags, void* mem) {
  (void)heap; (void)flags;
  if (mem) free(((HeapHdr*)mem) - 1);
  return 1;
}
static size_t MSABI w_HeapSize(void* heap, uint32_t flags, const void* mem) {
  (void)heap; (void)flags;
  if (!mem) return (size_t)-1;
  return (((const HeapHdr*)mem) - 1)->size;
}
static int MSABI w_HeapQueryInformation(void* a, int b, void* c, size_t d, size_t* e) {
  (void)a; (void)b; (void)c; (void)d; if (e) *e = 0; return 0;
}

// Critical sections (Windows CRITICAL_SECTION is 40 bytes on x64).
typedef struct { pthread_mutex_t* mtx; uint8_t pad[32]; } WinCS;
static void MSABI w_InitializeCriticalSection(WinCS* cs) {
  pthread_mutexattr_t attr;
  pthread_mutexattr_init(&attr);
  pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
  cs->mtx = (pthread_mutex_t*)malloc(sizeof(pthread_mutex_t));
  pthread_mutex_init(cs->mtx, &attr);
  pthread_mutexattr_destroy(&attr);
}
static int MSABI w_InitializeCriticalSectionAndSpinCount(WinCS* cs, uint32_t spin) {
  (void)spin; w_InitializeCriticalSection(cs); return 1;
}
static int MSABI w_InitializeCriticalSectionEx(WinCS* cs, uint32_t spin, uint32_t flags) {
  (void)spin; (void)flags; w_InitializeCriticalSection(cs); return 1;
}
static void MSABI w_DeleteCriticalSection(WinCS* cs) {
  if (cs && cs->mtx) { pthread_mutex_destroy(cs->mtx); free(cs->mtx); cs->mtx = NULL; }
}
static void MSABI w_EnterCriticalSection(WinCS* cs) {
  if (cs && cs->mtx) pthread_mutex_lock(cs->mtx);
}
static int MSABI w_TryEnterCriticalSection(WinCS* cs) {
  if (!cs || !cs->mtx) return 0;
  return pthread_mutex_trylock(cs->mtx) == 0 ? 1 : 0;
}
static void MSABI w_LeaveCriticalSection(WinCS* cs) {
  if (cs && cs->mtx) pthread_mutex_unlock(cs->mtx);
}
static void MSABI w_InitializeSListHead(void* head) { if (head) memset(head, 0, 16); }
static void* MSABI w_InterlockedFlushSList(void* head) { (void)head; return NULL; }

// SRWLOCK & CONDITION_VARIABLE & WaitOnAddress (real sleeping via wait buckets).
static void MSABI w_InitializeSRWLock(void** lock) { if (lock) *lock = NULL; }
static void MSABI w_AcquireSRWLockExclusive(void** lock) {
  WaitBucket* b = bucket_for(lock);
  pthread_mutex_lock(&b->mtx);
  while (__atomic_load_n((int*)lock, __ATOMIC_ACQUIRE) != 0)
    pthread_cond_wait(&b->cv, &b->mtx);
  __atomic_store_n((int*)lock, 1, __ATOMIC_RELEASE);
  pthread_mutex_unlock(&b->mtx);
}
static int MSABI w_TryAcquireSRWLockExclusive(void** lock) {
  WaitBucket* b = bucket_for(lock);
  pthread_mutex_lock(&b->mtx);
  int ok = 0;
  if (__atomic_load_n((int*)lock, __ATOMIC_ACQUIRE) == 0) {
    __atomic_store_n((int*)lock, 1, __ATOMIC_RELEASE);
    ok = 1;
  }
  pthread_mutex_unlock(&b->mtx);
  return ok;
}
static void MSABI w_ReleaseSRWLockExclusive(void** lock) {
  WaitBucket* b = bucket_for(lock);
  pthread_mutex_lock(&b->mtx);
  __atomic_store_n((int*)lock, 0, __ATOMIC_RELEASE);
  pthread_cond_broadcast(&b->cv);
  pthread_mutex_unlock(&b->mtx);
}
static void MSABI w_AcquireSRWLockShared(void** lock) { w_AcquireSRWLockExclusive(lock); }
static int MSABI w_TryAcquireSRWLockShared(void** lock) { return w_TryAcquireSRWLockExclusive(lock); }
static void MSABI w_ReleaseSRWLockShared(void** lock) { w_ReleaseSRWLockExclusive(lock); }

static void MSABI w_InitializeConditionVariable(void** cv) { if (cv) *cv = NULL; }
static void MSABI w_WakeConditionVariable(void** cv) {
  WaitBucket* b = bucket_for(cv);
  pthread_mutex_lock(&b->mtx);
  pthread_cond_signal(&b->cv);
  pthread_mutex_unlock(&b->mtx);
}
static void MSABI w_WakeAllConditionVariable(void** cv) {
  WaitBucket* b = bucket_for(cv);
  pthread_mutex_lock(&b->mtx);
  pthread_cond_broadcast(&b->cv);
  pthread_mutex_unlock(&b->mtx);
}
static int MSABI w_SleepConditionVariableSRW(void** cv, void** lock, uint32_t ms, uint32_t flags) {
  (void)flags;
  WaitBucket* b = bucket_for(cv);
  pthread_mutex_lock(&b->mtx);
  // Release SRWLock (might be different bucket; unlock order safe since we never nest buckets).
  if (bucket_for(lock) == b) {
    __atomic_store_n((int*)lock, 0, __ATOMIC_RELEASE);
    pthread_cond_broadcast(&b->cv);
  } else {
    w_ReleaseSRWLockExclusive(lock);
  }
  int rc = 0;
  if (ms == 0xFFFFFFFFU) {
    rc = pthread_cond_wait(&b->cv, &b->mtx);
  } else {
    struct timespec ts;
    abs_timeout(&ts, ms);
    rc = pthread_cond_timedwait(&b->cv, &b->mtx, &ts);
  }
  pthread_mutex_unlock(&b->mtx);
  w_AcquireSRWLockExclusive(lock);
  if (rc == ETIMEDOUT) { g_last_error = 1460; return 0; }
  return 1;
}
static int MSABI w_SleepConditionVariableCS(void** cv, WinCS* cs, uint32_t ms) {
  WaitBucket* b = bucket_for(cv);
  pthread_mutex_lock(&b->mtx);
  w_LeaveCriticalSection(cs);
  int rc = 0;
  if (ms == 0xFFFFFFFFU) {
    rc = pthread_cond_wait(&b->cv, &b->mtx);
  } else {
    struct timespec ts;
    abs_timeout(&ts, ms);
    rc = pthread_cond_timedwait(&b->cv, &b->mtx, &ts);
  }
  pthread_mutex_unlock(&b->mtx);
  w_EnterCriticalSection(cs);
  if (rc == ETIMEDOUT) { g_last_error = 1460; return 0; }
  return 1;
}

static bool mem_eq_atomic(const volatile void* addr, const void* cmp, size_t sz) {
  if (sz == 1) return __atomic_load_n((const volatile uint8_t*)addr, __ATOMIC_SEQ_CST) == *(const uint8_t*)cmp;
  if (sz == 2) return __atomic_load_n((const volatile uint16_t*)addr, __ATOMIC_SEQ_CST) == *(const uint16_t*)cmp;
  if (sz == 4) return __atomic_load_n((const volatile uint32_t*)addr, __ATOMIC_SEQ_CST) == *(const uint32_t*)cmp;
  if (sz == 8) return __atomic_load_n((const volatile uint64_t*)addr, __ATOMIC_SEQ_CST) == *(const uint64_t*)cmp;
  return false;
}
static int MSABI w_WaitOnAddress(volatile void* addr, void* cmp, size_t sz, uint32_t ms) {
  WaitBucket* b = bucket_for(addr);
  struct timespec ts;
  if (ms != 0xFFFFFFFFU) abs_timeout(&ts, ms);
  pthread_mutex_lock(&b->mtx);
  int ok = 1;
  while (mem_eq_atomic(addr, cmp, sz)) {
    if (ms == 0) { g_last_error = 1460; ok = 0; break; }
    int rc = (ms == 0xFFFFFFFFU)
                 ? pthread_cond_wait(&b->cv, &b->mtx)
                 : pthread_cond_timedwait(&b->cv, &b->mtx, &ts);
    if (rc == ETIMEDOUT) { g_last_error = 1460; ok = 0; break; }
  }
  pthread_mutex_unlock(&b->mtx);
  return ok;
}
static void MSABI w_WakeByAddressSingle(void* addr) {
  WaitBucket* b = bucket_for(addr);
  pthread_mutex_lock(&b->mtx);
  pthread_cond_signal(&b->cv);
  pthread_mutex_unlock(&b->mtx);
}
static void MSABI w_WakeByAddressAll(void* addr) {
  WaitBucket* b = bucket_for(addr);
  pthread_mutex_lock(&b->mtx);
  pthread_cond_broadcast(&b->cv);
  pthread_mutex_unlock(&b->mtx);
}

// InitOnce (0=uninit, 1=in-progress, 2=done)
static int MSABI w_InitOnceBeginInitialize(uintptr_t* once, uint32_t flags, int* pending, void** ctx) {
  WaitBucket* b = bucket_for(once);
  pthread_mutex_lock(&b->mtx);
  while (*once == 1) pthread_cond_wait(&b->cv, &b->mtx);
  if (*once == 2) {
    if (pending) *pending = 0;
    if (ctx) *ctx = NULL;
    pthread_mutex_unlock(&b->mtx);
    return 1;
  }
  if (flags & 1) { /* INIT_ONCE_CHECK_ONLY */
    pthread_mutex_unlock(&b->mtx);
    return 0;
  }
  *once = 1;
  if (pending) *pending = 1;
  pthread_mutex_unlock(&b->mtx);
  return 1;
}
static int MSABI w_InitOnceComplete(uintptr_t* once, uint32_t flags, void* ctx) {
  (void)ctx;
  WaitBucket* b = bucket_for(once);
  pthread_mutex_lock(&b->mtx);
  *once = (flags & 4) ? 0 : 2; /* INIT_ONCE_INIT_FAILED = 4 */
  pthread_cond_broadcast(&b->cv);
  pthread_mutex_unlock(&b->mtx);
  return 1;
}
static int MSABI w_InitOnceExecuteOnce(uintptr_t* once,
                                       int (MSABI *fn)(uintptr_t*, void*, void**),
                                       void* param, void** ctx) {
  int pending = 0;
  if (!w_InitOnceBeginInitialize(once, 0, &pending, ctx)) return 0;
  if (!pending) return 1;
  int ok = fn ? fn(once, param, ctx) : 1;
  w_InitOnceComplete(once, ok ? 0 : 4, ctx ? *ctx : NULL);
  return ok;
}

// TLS / FLS via pthread_key_t slots (thread-safe across CreateThread).
#define MAX_TLS_SLOTS 512
static pthread_mutex_t g_tls_mtx = PTHREAD_MUTEX_INITIALIZER;
static pthread_key_t g_tls_keys[MAX_TLS_SLOTS];
static bool g_tls_used[MAX_TLS_SLOTS];
static uint32_t MSABI w_TlsAlloc(void) {
  pthread_mutex_lock(&g_tls_mtx);
  for (uint32_t i = 0; i < MAX_TLS_SLOTS; ++i) {
    if (!g_tls_used[i]) {
      g_tls_used[i] = true;
      pthread_key_create(&g_tls_keys[i], NULL);
      pthread_mutex_unlock(&g_tls_mtx);
      return i;
    }
  }
  pthread_mutex_unlock(&g_tls_mtx);
  return 0xFFFFFFFFU;
}
static int MSABI w_TlsFree(uint32_t idx) {
  pthread_mutex_lock(&g_tls_mtx);
  int ok = 0;
  if (idx < MAX_TLS_SLOTS && g_tls_used[idx]) {
    pthread_key_delete(g_tls_keys[idx]);
    g_tls_used[idx] = false;
    ok = 1;
  }
  pthread_mutex_unlock(&g_tls_mtx);
  return ok;
}
static void* MSABI w_TlsGetValue(uint32_t idx) {
  g_last_error = 0;
  return (idx < MAX_TLS_SLOTS && g_tls_used[idx]) ? pthread_getspecific(g_tls_keys[idx]) : NULL;
}
static int MSABI w_TlsSetValue(uint32_t idx, void* val) {
  if (idx < MAX_TLS_SLOTS && g_tls_used[idx]) {
    pthread_setspecific(g_tls_keys[idx], val);
    return 1;
  }
  return 0;
}
static uint32_t MSABI w_FlsAlloc(void* cb) { (void)cb; return w_TlsAlloc(); }
static int MSABI w_FlsFree(uint32_t idx) { return w_TlsFree(idx); }
static void* MSABI w_FlsGetValue(uint32_t idx) { return w_TlsGetValue(idx); }
static int MSABI w_FlsSetValue(uint32_t idx, void* val) { return w_TlsSetValue(idx, val); }

// Process, thread, time, error, memory, system info.
static uint32_t MSABI w_GetLastError(void) { return g_last_error; }
static void MSABI w_SetLastError(uint32_t e) { g_last_error = e; }
static void* MSABI w_GetCurrentProcess(void) { return (void*)(intptr_t)-1; }
static uint32_t MSABI w_GetCurrentProcessId(void) { return (uint32_t)getpid(); }
static void* MSABI w_GetCurrentThread(void) { return (void*)(intptr_t)-2; }
static uint32_t MSABI w_GetCurrentThreadId(void) {
#ifdef __APPLE__
  uint64_t tid = 0;
  pthread_threadid_np(NULL, &tid);
  return (uint32_t)tid;
#else
  return (uint32_t)(uintptr_t)pthread_self();
#endif
}
static void MSABI w_GetSystemTimeAsFileTime(uint64_t* ft) {
  struct timeval tv;
  gettimeofday(&tv, NULL);
  if (ft) *ft = ((uint64_t)tv.tv_sec + 11644473600ULL) * 10000000ULL + (uint64_t)tv.tv_usec * 10ULL;
}
static int MSABI w_QueryPerformanceCounter(int64_t* out) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  if (out) *out = (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
  return 1;
}
static int MSABI w_QueryPerformanceFrequency(int64_t* out) {
  if (out) *out = 1000000000LL;
  return 1;
}
static uint64_t MSABI w_GetTickCount64(void) {
  int64_t ns = 0;
  w_QueryPerformanceCounter(&ns);
  return (uint64_t)(ns / 1000000LL);
}
static uint32_t MSABI w_GetTickCount(void) { return (uint32_t)w_GetTickCount64(); }
static void MSABI w_Sleep(uint32_t ms) { usleep((useconds_t)ms * 1000U); }
static uint32_t MSABI w_SleepEx(uint32_t ms, int a) { (void)a; w_Sleep(ms); return 0; }
static int MSABI w_IsDebuggerPresent(void) { return 0; }
static int MSABI w_IsProcessorFeaturePresent(uint32_t f) {
  return (f == 6 || f == 10 || f == 12 || f == 13 || f == 23 || f == 36 || f == 37 || f == 38) ? 1 : 0;
}
static void* MSABI w_EncodePointer(void* p) { return (void*)((uintptr_t)p ^ 0x5A5A5A5A5A5A5A5AULL); }
static void* MSABI w_DecodePointer(void* p) { return (void*)((uintptr_t)p ^ 0x5A5A5A5A5A5A5A5AULL); }
static void* MSABI w_VirtualAlloc(void* addr, size_t sz, uint32_t type, uint32_t prot) {
  (void)addr; (void)type; (void)prot;
  size_t ps = (size_t)getpagesize();
  size_t aligned = (sz + ps - 1) & ~(ps - 1);
  if (aligned == 0) aligned = ps;
  void* p = mmap(NULL, aligned, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  return (p == MAP_FAILED) ? NULL : p;
}
static int MSABI w_VirtualFree(void* addr, size_t sz, uint32_t type) {
  (void)addr; (void)sz; (void)type; return 1;
}
static int MSABI w_VirtualProtect(void* addr, size_t sz, uint32_t newp, uint32_t* oldp) {
  (void)addr; (void)sz; (void)newp; if (oldp) *oldp = 0x04; return 1;
}
static size_t MSABI w_VirtualQuery(const void* addr, void* buf, size_t len) {
  if (!buf || len < 48) return 0;
  memset(buf, 0, len);
  uintptr_t page = (uintptr_t)addr & ~(uintptr_t)4095;
  ((uint64_t*)buf)[0] = (uint64_t)page;
  ((uint64_t*)buf)[1] = (uint64_t)page;
  ((uint32_t*)buf)[4] = 0x04;    /* AllocationProtect = PAGE_READWRITE */
  ((uint64_t*)buf)[3] = 0x10000; /* RegionSize */
  ((uint32_t*)buf)[8] = 0x1000;  /* State = MEM_COMMIT */
  ((uint32_t*)buf)[9] = 0x04;    /* Protect = PAGE_READWRITE */
  ((uint32_t*)buf)[10] = 0x20000;/* Type = MEM_PRIVATE */
  return 48;
}
static void MSABI w_GetSystemInfo(void* info) {
  if (!info) return;
  memset(info, 0, 48);
  uint32_t* u32 = (uint32_t*)info;
  u32[0] = 9;    /* PROCESSOR_ARCHITECTURE_AMD64 */
  u32[1] = 4096; /* dwPageSize */
  u32[8] = 4;    /* dwNumberOfProcessors */
}
static int MSABI w_GetLogicalProcessorInformation(void* buf, uint32_t* ret_len) {
  const uint32_t cores = 4;
  const uint32_t need = cores * 32; /* sizeof(SYSTEM_LOGICAL_PROCESSOR_INFORMATION) on x64 */
  if (!ret_len) return 0;
  if (!buf || *ret_len < need) {
    *ret_len = need;
    g_last_error = 122; /* ERROR_INSUFFICIENT_BUFFER */
    return 0;
  }
  memset(buf, 0, need);
  uint8_t* p = (uint8_t*)buf;
  for (uint32_t i = 0; i < cores; ++i) {
    uint64_t mask = 1ULL << i;
    memcpy(p + i * 32 + 0, &mask, 8);
    /* Relationship = 0 (RelationProcessorCore) */
  }
  *ret_len = need;
  return 1;
}
static int MSABI w_GetLogicalProcessorInformationEx(int rel, void* buf, uint32_t* ret_len) {
  (void)rel; (void)buf; (void)ret_len;
  g_last_error = 120; /* ERROR_CALL_NOT_IMPLEMENTED */
  return 0;
}
static int MSABI w_GetProcessAffinityMask(void* proc, uintptr_t* pm, uintptr_t* sm) {
  (void)proc;
  if (pm) *pm = 0xF;
  if (sm) *sm = 0xF;
  return 1;
}
static uintptr_t MSABI w_SetThreadAffinityMask(void* th, uintptr_t m) { (void)th; return m; }
static int MSABI w_DuplicateHandle(void* sp, void* sh, void* tp, void** th, uint32_t acc, int inh, uint32_t opt) {
  (void)sp; (void)tp; (void)acc; (void)inh; (void)opt;
  if (th) *th = sh;
  return 1;
}

// Console, handles, modules, environment, strings, exceptions.
// All WriteFile / WriteConsole output is sent to stderr so it never corrupts binary IPC.
static void* MSABI w_GetStdHandle(uint32_t n) {
  if (n == (uint32_t)-11) return (void*)1;
  if (n == (uint32_t)-12) return (void*)2;
  return (void*)0;
}
static int MSABI w_SetStdHandle(uint32_t n, void* h) { (void)n; (void)h; return 1; }
static uint32_t MSABI w_GetFileType(void* h) { (void)h; return 2; }
static int MSABI w_GetConsoleMode(void* h, uint32_t* m) { (void)h; if (m) *m = 0; return 0; }
static uint32_t MSABI w_GetConsoleOutputCP(void) { return 65001; }
static uint32_t MSABI w_GetACP(void) { return 65001; }
static uint32_t MSABI w_GetOEMCP(void) { return 65001; }
static int MSABI w_IsValidCodePage(uint32_t cp) { (void)cp; return 1; }
static int MSABI w_GetCPInfo(uint32_t cp, void* out) {
  (void)cp;
  if (out) { memset(out, 0, 20); *(uint32_t*)out = 1; }
  return 1;
}
static int MSABI w_FlushFileBuffers(void* h) { (void)h; fflush(stderr); return 1; }
static int MSABI w_WriteFile(void* h, const void* buf, uint32_t n, uint32_t* written, void* ov) {
  (void)h; (void)ov;
  size_t w = fwrite(buf, 1, n, stderr);
  if (written) *written = (uint32_t)w;
  return 1;
}
static uint32_t MSABI w_NtWriteFile(void* file, void* ev, void* apc, void* apc_ctx,
                                    uint64_t* iosb, const void* buf, uint32_t len,
                                    int64_t* off, uint32_t* key) {
  (void)file; (void)ev; (void)apc; (void)apc_ctx; (void)off; (void)key;
  size_t w = buf && len ? fwrite(buf, 1, len, stderr) : 0;
  fflush(stderr);
  if (iosb) { iosb[0] = 0; iosb[1] = (uint64_t)w; }
  return 0; /* STATUS_SUCCESS */
}
static int MSABI w_WriteConsoleW(void* h, const uint16_t* buf, uint32_t n, uint32_t* written, void* res) {
  (void)h; (void)buf; (void)res;
  if (written) *written = n;
  return 1;
}
static void MSABI w_OutputDebugStringA(const char* s) { if (s) fprintf(stderr, "%s", s); }
static void MSABI w_OutputDebugStringW(const uint16_t* s) {
  if (!s) return;
  char* u = utf16_to_utf8_dup(s);
  fprintf(stderr, "%s", u);
  free(u);
}
static void MSABI w_GetStartupInfoW(void* si) { if (si) memset(si, 0, 104); }
static const char* MSABI w_GetCommandLineA(void) { return "motolii_mod2_worker"; }
static const uint16_t* MSABI w_GetCommandLineW(void) {
  static const uint16_t cmd[] = {'m','o','d','2',0};
  return cmd;
}
static uint16_t* MSABI w_GetEnvironmentStringsW(void) { return (uint16_t*)calloc(4, sizeof(uint16_t)); }
static int MSABI w_FreeEnvironmentStringsW(uint16_t* e) { free(e); return 1; }
static int MSABI w_SetEnvironmentVariableW(const uint16_t* k, const uint16_t* v) { (void)k; (void)v; return 1; }
static uint32_t MSABI w_GetEnvironmentVariableW(const uint16_t* k, uint16_t* buf, uint32_t n) {
  (void)k; (void)buf; (void)n; g_last_error = 203; return 0;
}
static uint32_t MSABI w_GetEnvironmentVariableA(const char* k, char* buf, uint32_t n) {
  (void)k; (void)buf; (void)n; g_last_error = 203; return 0;
}
static bool is_known_sys_dll(const char* name) {
  return ascii_contains_ci(name, "kernel32") ||
         ascii_contains_ci(name, "kernelbase") ||
         ascii_contains_ci(name, "ntdll") ||
         ascii_contains_ci(name, "bcryptprimitives") ||
         ascii_contains_ci(name, "bcrypt") ||
         ascii_contains_ci(name, "advapi32") ||
         ascii_contains_ci(name, "synchronization") ||
         ascii_contains_ci(name, "api-ms-win-core") ||
         ascii_contains_ci(name, "ucrtbase") ||
         ascii_contains_ci(name, "vcruntime");
}
static void* MSABI w_GetModuleHandleA(const char* name) {
  if (!name) return (void*)0x20001;
  return is_known_sys_dll(name) ? (void*)0x20001 : NULL;
}
static void* MSABI w_GetModuleHandleW(const uint16_t* name) {
  if (!name) return (void*)0x20001;
  char* u = utf16_to_utf8_dup(name);
  bool known = is_known_sys_dll(u);
  free(u);
  return known ? (void*)0x20001 : NULL;
}
static int MSABI w_GetModuleHandleExW(uint32_t flags, const uint16_t* name, void** out) {
  if (flags & 4) { /* GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS */
    if (out) *out = (void*)0x20001;
    return 1;
  }
  void* h = w_GetModuleHandleW(name);
  if (out) *out = h;
  return h != NULL ? 1 : 0;
}
static uint32_t MSABI w_GetModuleFileNameW(void* mod, uint16_t* buf, uint32_t n) {
  (void)mod; if (buf && n > 0) buf[0] = 0; return 0;
}
static void* MSABI w_LoadLibraryExW(const uint16_t* name, void* f, uint32_t flags) {
  (void)f; (void)flags; return w_GetModuleHandleW(name);
}
static void* MSABI w_LoadLibraryW(const uint16_t* name) { return w_GetModuleHandleW(name); }
static void* MSABI w_LoadLibraryA(const char* name) { return w_GetModuleHandleA(name); }
static int MSABI w_FreeLibrary(void* mod) { (void)mod; return 1; }
static int MSABI w_DisableThreadLibraryCalls(void* mod) { (void)mod; return 1; }
static void* MSABI w_AddVectoredExceptionHandler(uint32_t f, void* h) { (void)f; (void)h; return (void*)1; }
static uint32_t MSABI w_RemoveVectoredExceptionHandler(void* h) { (void)h; return 1; }
static void* lookup_stub(const char* dll, const char* fn);
static void* MSABI w_GetProcAddress(void* mod, const char* name) {
  (void)mod;
  if (!name || ((uintptr_t)name < 0x10000)) return NULL;
  return lookup_stub("kernel32.dll", name);
}
static void* MSABI w_SetUnhandledExceptionFilter(void* f) { (void)f; return NULL; }
static int MSABI w_UnhandledExceptionFilter(void* e) { (void)e; return 0; }
static void MSABI w_ExitProcess(uint32_t c) { _exit((int)c); }
static int MSABI w_TerminateProcess(void* p, uint32_t c) { (void)p; _exit((int)c); return 1; }
static void MSABI w_RtlCaptureContext(void* c) { if (c) memset(c, 0, 1232); }
static void* MSABI w_RtlLookupFunctionEntry(uint64_t pc, uint64_t* base, void* hist) {
  (void)pc; (void)base; (void)hist; return NULL;
}
static void* MSABI w_RtlVirtualUnwind(uint32_t t, uint64_t b, uint64_t pc, void* fe,
                                      void* ctx, void** hd, uint64_t* est, void* p) {
  (void)t;(void)b;(void)pc;(void)fe;(void)ctx;(void)hd;(void)est;(void)p; return NULL;
}
static void* MSABI w_RtlPcToFileHeader(void* pc, void** base) { (void)pc; if (base) *base = NULL; return NULL; }
static void MSABI w_RtlUnwind(void* a, void* b, void* c, void* d) { (void)a;(void)b;(void)c;(void)d; }
static void MSABI w_RtlUnwindEx(void* a, void* b, void* c, void* d, void* e, void* f) {
  (void)a;(void)b;(void)c;(void)d;(void)e;(void)f;
}
static void MSABI w_RaiseException(uint32_t code, uint32_t flags, uint32_t n, const uintptr_t* args) {
  (void)flags; (void)n; (void)args;
  fprintf(stderr, "[motolii_mod2_worker] Win32 RaiseException(0x%08x)\n", code);
  fflush(stderr);
  _exit(43);
}
static uint32_t MSABI w_RtlNtStatusToDosError(uint32_t st) { return st; }
static int MSABI w_ProcessPrng(void* buf, size_t len) { arc4random_buf(buf, len); return 1; }
static int MSABI w_BCryptGenRandom(void* alg, void* buf, uint32_t len, uint32_t flags) {
  (void)alg; (void)flags; arc4random_buf(buf, len); return 0;
}
static uint8_t MSABI w_SystemFunction036(void* buf, uint32_t len) { arc4random_buf(buf, len); return 1; }
static uint32_t MSABI w_FormatMessageW(uint32_t f, const void* s, uint32_t id, uint32_t lang,
                                       uint16_t* buf, uint32_t sz, void* va) {
  (void)f;(void)s;(void)id;(void)lang;(void)buf;(void)sz;(void)va; return 0;
}
static void* MSABI w_LocalFree(void* p) { (void)p; return NULL; }

// UTF-8 <-> UTF-16LE conversion.
static int MSABI w_MultiByteToWideChar(uint32_t cp, uint32_t flags, const char* src,
                                       int slen, uint16_t* dst, int dlen) {
  (void)cp; (void)flags;
  if (!src) return 0;
  int n = slen < 0 ? (int)strlen(src) + 1 : slen;
  int out = 0;
  for (int i = 0; i < n;) {
    unsigned char c = (unsigned char)src[i];
    uint32_t u = c;
    if (c < 0x80) { i += 1; }
    else if ((c & 0xE0) == 0xC0 && i + 1 < n) { u = ((c & 0x1F) << 6) | (src[i + 1] & 0x3F); i += 2; }
    else if ((c & 0xF0) == 0xE0 && i + 2 < n) {
      u = ((c & 0x0F) << 12) | ((src[i + 1] & 0x3F) << 6) | (src[i + 2] & 0x3F); i += 3;
    } else if ((c & 0xF8) == 0xF0 && i + 3 < n) {
      u = ((c & 0x07) << 18) | ((src[i + 1] & 0x3F) << 12) | ((src[i + 2] & 0x3F) << 6) | (src[i + 3] & 0x3F);
      i += 4;
      if (u >= 0x10000) {
        u -= 0x10000;
        if (dst && dlen > 0) {
          if (out + 2 > dlen) return 0;
          dst[out] = (uint16_t)(0xD800 + (u >> 10));
          dst[out + 1] = (uint16_t)(0xDC00 + (u & 0x3FF));
        }
        out += 2;
        continue;
      }
    } else { i += 1; u = '?'; }
    if (dst && dlen > 0) {
      if (out >= dlen) return 0;
      dst[out] = (uint16_t)u;
    }
    ++out;
  }
  return out;
}
static int MSABI w_WideCharToMultiByte(uint32_t cp, uint32_t flags, const uint16_t* src,
                                       int slen, char* dst, int dlen, const char* def, int* used) {
  (void)cp; (void)flags; (void)def; if (used) *used = 0;
  if (!src) return 0;
  int n = slen;
  if (n < 0) { n = 0; while (src[n]) ++n; ++n; }
  int out = 0;
  for (int i = 0; i < n; ++i) {
    uint32_t c = src[i];
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF) {
      c = 0x10000 + (((c - 0xD800) << 10) | (src[i + 1] - 0xDC00));
      ++i;
    }
    if (c < 0x80) {
      if (dst && dlen > 0) { if (out >= dlen) return 0; dst[out] = (char)c; }
      ++out;
    } else if (c < 0x800) {
      if (dst && dlen > 0) { if (out + 2 > dlen) return 0; dst[out] = (char)(0xC0 | (c >> 6)); dst[out + 1] = (char)(0x80 | (c & 0x3F)); }
      out += 2;
    } else if (c < 0x10000) {
      if (dst && dlen > 0) { if (out + 3 > dlen) return 0; dst[out] = (char)(0xE0 | (c >> 12)); dst[out + 1] = (char)(0x80 | ((c >> 6) & 0x3F)); dst[out + 2] = (char)(0x80 | (c & 0x3F)); }
      out += 3;
    } else {
      if (dst && dlen > 0) { if (out + 4 > dlen) return 0; dst[out] = (char)(0xF0 | (c >> 18)); dst[out + 1] = (char)(0x80 | ((c >> 12) & 0x3F)); dst[out + 2] = (char)(0x80 | ((c >> 6) & 0x3F)); dst[out + 3] = (char)(0x80 | (c & 0x3F)); }
      out += 4;
    }
  }
  return out;
}

// CRT / UCRT / VCRUNTIME140 ms_abi wrappers.
static void* MSABI w_memcpy(void* d, const void* s, size_t n) { return memcpy(d, s, n); }
static void* MSABI w_memmove(void* d, const void* s, size_t n) { return memmove(d, s, n); }
static void* MSABI w_memset(void* d, int c, size_t n) { return memset(d, c, n); }
static int MSABI w_memcmp(const void* a, const void* b, size_t n) { return memcmp(a, b, n); }
static const void* MSABI w_memchr(const void* s, int c, size_t n) { return memchr(s, c, n); }
static size_t MSABI w_strlen(const char* s) { return strlen(s); }
static int MSABI w_strcmp(const char* a, const char* b) { return strcmp(a, b); }
static int MSABI w_strncmp(const char* a, const char* b, size_t n) { return strncmp(a, b, n); }
static const char* MSABI w_strchr(const char* s, int c) { return strchr(s, c); }
static const char* MSABI w_strstr(const char* a, const char* b) { return strstr(a, b); }
static void* MSABI w_malloc(size_t n) { return malloc(n); }
static void* MSABI w_calloc(size_t a, size_t b) { return calloc(a, b); }
static void* MSABI w_realloc(void* p, size_t n) { return realloc(p, n); }
static void MSABI w_free(void* p) { free(p); }
static void* MSABI w__aligned_malloc(size_t sz, size_t align) {
  void* p = NULL;
  if (align < sizeof(void*)) align = sizeof(void*);
  return posix_memalign(&p, align, sz) == 0 ? p : NULL;
}
static void MSABI w__aligned_free(void* p) { free(p); }
static int* MSABI w__errno(void) { return &errno; }
static void MSABI w_abort(void) { _exit(134); }
static void MSABI w_exit(int c) { _exit(c); }
static void MSABI w__initterm(void (**start)(void), void (**end)(void)) {
  typedef void (MSABI *InitFn)(void);
  for (; start < end; ++start) if (*start) ((InitFn)(*start))();
}
static int MSABI w__initterm_e(void (**start)(void), void (**end)(void)) {
  typedef int (MSABI *InitFnE)(void);
  for (; start < end; ++start) if (*start) { int r = ((InitFnE)(*start))(); if (r) return r; }
  return 0;
}
static int MSABI w__initialize_onexit_table(void* t) { if (t) memset(t, 0, 24); return 0; }
static int MSABI w__register_onexit_function(void* t, void* fn) { (void)t; (void)fn; return 0; }
static int MSABI w__execute_onexit_table(void* t) { (void)t; return 0; }
static int MSABI w__crt_atexit(void* fn) { (void)fn; return 0; }
static int MSABI w__configure_narrow_argv(int m) { (void)m; return 0; }
static int MSABI w__initialize_narrow_environment(void) { return 0; }
static void MSABI w__cexit(void) {}
static int MSABI w__seh_filter_dll(uint32_t e, void* p) { (void)e; (void)p; return 0; }
static int MSABI w___std_type_info_compare(const void* a, const void* b) { (void)a; (void)b; return 0; }
static void MSABI w___std_type_info_destroy_list(void* a) { (void)a; }
static void* MSABI w___current_exception(void) { static __thread void* x = NULL; return &x; }
static void* MSABI w___current_exception_context(void) { static __thread void* x = NULL; return &x; }
static int MSABI w___C_specific_handler(void* a, void* b, void* c, void* d) { (void)a;(void)b;(void)c;(void)d; return 1; }
static int MSABI w___CxxFrameHandler4(void* a, void* b, void* c, void* d) { (void)a;(void)b;(void)c;(void)d; return 1; }
static int MSABI w___CxxFrameHandler3(void* a, void* b, void* c, void* d) { (void)a;(void)b;(void)c;(void)d; return 1; }
static double MSABI w_sin(double x) { return sin(x); }
static double MSABI w_cos(double x) { return cos(x); }
static double MSABI w_tan(double x) { return tan(x); }
static double MSABI w_asin(double x) { return asin(x); }
static double MSABI w_acos(double x) { return acos(x); }
static double MSABI w_atan(double x) { return atan(x); }
static double MSABI w_sqrt(double x) { return sqrt(x); }
static double MSABI w_pow(double x, double y) { return pow(x, y); }
static double MSABI w_exp(double x) { return exp(x); }
static double MSABI w_exp2(double x) { return exp2(x); }
static double MSABI w_expm1(double x) { return expm1(x); }
static double MSABI w_log(double x) { return log(x); }
static double MSABI w_log1p(double x) { return log1p(x); }
static double MSABI w_log2(double x) { return log2(x); }
static double MSABI w_log10(double x) { return log10(x); }
static double MSABI w_cbrt(double x) { return cbrt(x); }
static double MSABI w_sinh(double x) { return sinh(x); }
static double MSABI w_cosh(double x) { return cosh(x); }
static double MSABI w_tanh(double x) { return tanh(x); }
static double MSABI w_copysign(double x, double y) { return copysign(x, y); }
static double MSABI w_remainder(double x, double y) { return remainder(x, y); }
static double MSABI w_scalbn(double x, int n) { return scalbn(x, n); }
static double MSABI w_fmin(double x, double y) { return fmin(x, y); }
static double MSABI w_fmax(double x, double y) { return fmax(x, y); }
static double MSABI w_floor(double x) { return floor(x); }
static double MSABI w_ceil(double x) { return ceil(x); }
static double MSABI w_fmod(double x, double y) { return fmod(x, y); }
static double MSABI w_atan2(double y, double x) { return atan2(y, x); }
static double MSABI w_round(double x) { return round(x); }
static double MSABI w_trunc(double x) { return trunc(x); }
static double MSABI w_fabs(double x) { return fabs(x); }
static double MSABI w_ldexp(double x, int e) { return ldexp(x, e); }
static double MSABI w_hypot(double x, double y) { return hypot(x, y); }
static double MSABI w_fma(double a, double b, double c) { return fma(a, b, c); }
static float MSABI w_sinf(float x) { return sinf(x); }
static float MSABI w_cosf(float x) { return cosf(x); }
static float MSABI w_tanf(float x) { return tanf(x); }
static float MSABI w_asinf(float x) { return asinf(x); }
static float MSABI w_acosf(float x) { return acosf(x); }
static float MSABI w_atanf(float x) { return atanf(x); }
static float MSABI w_sqrtf(float x) { return sqrtf(x); }
static float MSABI w_powf(float x, float y) { return powf(x, y); }
static float MSABI w_expf(float x) { return expf(x); }
static float MSABI w_exp2f(float x) { return exp2f(x); }
static float MSABI w_expm1f(float x) { return expm1f(x); }
static float MSABI w_logf(float x) { return logf(x); }
static float MSABI w_log1pf(float x) { return log1pf(x); }
static float MSABI w_log2f(float x) { return log2f(x); }
static float MSABI w_log10f(float x) { return log10f(x); }
static float MSABI w_cbrtf(float x) { return cbrtf(x); }
static float MSABI w_sinhf(float x) { return sinhf(x); }
static float MSABI w_coshf(float x) { return coshf(x); }
static float MSABI w_tanhf(float x) { return tanhf(x); }
static float MSABI w_copysignf(float x, float y) { return copysignf(x, y); }
static float MSABI w_remainderf(float x, float y) { return remainderf(x, y); }
static float MSABI w_scalbnf(float x, int n) { return scalbnf(x, n); }
static float MSABI w_fminf(float x, float y) { return fminf(x, y); }
static float MSABI w_fmaxf(float x, float y) { return fmaxf(x, y); }
static float MSABI w_fmodf(float x, float y) { return fmodf(x, y); }
static float MSABI w_atan2f(float y, float x) { return atan2f(y, x); }
static float MSABI w_floorf(float x) { return floorf(x); }
static float MSABI w_ceilf(float x) { return ceilf(x); }
static float MSABI w_roundf(float x) { return roundf(x); }
static float MSABI w_truncf(float x) { return truncf(x); }
static float MSABI w_fabsf(float x) { return fabsf(x); }
static float MSABI w_fmaf(float a, float b, float c) { return fmaf(a, b, c); }
static int MSABI w_CoInitializeEx(void* a, uint32_t b) { (void)a; (void)b; return 0; }
static void MSABI w_CoUninitialize(void) {}
static int MSABI w_GetStringTypeW(uint32_t a, const uint16_t* b, int c, uint16_t* d) {
  (void)a; (void)b; if (d && c > 0) memset(d, 0, (size_t)c * 2); return 1;
}
static int MSABI w_LCMapStringW(uint32_t a, uint32_t b, const uint16_t* c, int d, uint16_t* e, int f) {
  (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; return 0;
}
static int MSABI w_CompareStringW(uint32_t a, uint32_t b, const uint16_t* c, int d, const uint16_t* e, int f) {
  (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; return 2;
}
static void* MSABI w_CreateFileW(const uint16_t* a, uint32_t b, uint32_t c, void* d,
                                 uint32_t e, uint32_t f, void* g) {
  (void)a;(void)b;(void)c;(void)d;(void)e;(void)f;(void)g; g_last_error = 2; return (void*)(intptr_t)-1;
}
static void* MSABI w_FindFirstFileExW(const uint16_t* a, int b, void* c, int d, void* e, uint32_t f) {
  (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; g_last_error = 2; return (void*)(intptr_t)-1;
}
static int MSABI w_FindNextFileW(void* a, void* b) { (void)a; (void)b; return 0; }
static int MSABI w_FindClose(void* a) { (void)a; return 1; }
static int MSABI w_GetFileSizeEx(void* a, int64_t* b) { (void)a; if (b) *b = 0; return 0; }
static int MSABI w_SetFilePointerEx(void* a, int64_t b, int64_t* c, uint32_t d) {
  (void)a;(void)b;(void)c;(void)d; return 0;
}

typedef struct { const char* name; void* fn; } StubEntry;
static const StubEntry kStubs[] = {
  {"CreateThread", (void*)w_CreateThread},
  {"GetExitCodeThread", (void*)w_GetExitCodeThread},
  {"SetThreadPriority", (void*)w_SetThreadPriority},
  {"SetThreadDescription", (void*)w_SetThreadDescription},
  {"SetThreadStackGuarantee", (void*)w_SetThreadStackGuarantee},
  {"ResumeThread", (void*)w_ResumeThread},
  {"SwitchToThread", (void*)w_SwitchToThread},
  {"CreateThreadpoolWork", (void*)w_CreateThreadpoolWork},
  {"SubmitThreadpoolWork", (void*)w_SubmitThreadpoolWork},
  {"WaitForThreadpoolWorkCallbacks", (void*)w_WaitForThreadpoolWorkCallbacks},
  {"CloseThreadpoolWork", (void*)w_CloseThreadpoolWork},
  {"TrySubmitThreadpoolCallback", (void*)w_TrySubmitThreadpoolCallback},
  {"CreateEventW", (void*)w_CreateEventW},
  {"CreateEventA", (void*)w_CreateEventA},
  {"CreateEventExW", (void*)w_CreateEventExW},
  {"SetEvent", (void*)w_SetEvent},
  {"ResetEvent", (void*)w_ResetEvent},
  {"CreateSemaphoreW", (void*)w_CreateSemaphoreW},
  {"CreateSemaphoreExW", (void*)w_CreateSemaphoreExW},
  {"ReleaseSemaphore", (void*)w_ReleaseSemaphore},
  {"CreateMutexW", (void*)w_CreateMutexW},
  {"CreateMutexExW", (void*)w_CreateMutexExW},
  {"ReleaseMutex", (void*)w_ReleaseMutex},
  {"WaitForSingleObject", (void*)w_WaitForSingleObject},
  {"WaitForSingleObjectEx", (void*)w_WaitForSingleObjectEx},
  {"WaitForMultipleObjects", (void*)w_WaitForMultipleObjects},
  {"WaitForMultipleObjectsEx", (void*)w_WaitForMultipleObjectsEx},
  {"CloseHandle", (void*)w_CloseHandle},
  {"GetProcessHeap", (void*)w_GetProcessHeap},
  {"HeapCreate", (void*)w_HeapCreate},
  {"HeapDestroy", (void*)w_HeapDestroy},
  {"HeapAlloc", (void*)w_HeapAlloc},
  {"HeapReAlloc", (void*)w_HeapReAlloc},
  {"HeapFree", (void*)w_HeapFree},
  {"HeapSize", (void*)w_HeapSize},
  {"HeapQueryInformation", (void*)w_HeapQueryInformation},
  {"InitializeCriticalSection", (void*)w_InitializeCriticalSection},
  {"InitializeCriticalSectionAndSpinCount", (void*)w_InitializeCriticalSectionAndSpinCount},
  {"InitializeCriticalSectionEx", (void*)w_InitializeCriticalSectionEx},
  {"DeleteCriticalSection", (void*)w_DeleteCriticalSection},
  {"EnterCriticalSection", (void*)w_EnterCriticalSection},
  {"TryEnterCriticalSection", (void*)w_TryEnterCriticalSection},
  {"LeaveCriticalSection", (void*)w_LeaveCriticalSection},
  {"InitializeSListHead", (void*)w_InitializeSListHead},
  {"InterlockedFlushSList", (void*)w_InterlockedFlushSList},
  {"InitializeSRWLock", (void*)w_InitializeSRWLock},
  {"AcquireSRWLockExclusive", (void*)w_AcquireSRWLockExclusive},
  {"TryAcquireSRWLockExclusive", (void*)w_TryAcquireSRWLockExclusive},
  {"ReleaseSRWLockExclusive", (void*)w_ReleaseSRWLockExclusive},
  {"AcquireSRWLockShared", (void*)w_AcquireSRWLockShared},
  {"TryAcquireSRWLockShared", (void*)w_TryAcquireSRWLockShared},
  {"ReleaseSRWLockShared", (void*)w_ReleaseSRWLockShared},
  {"InitializeConditionVariable", (void*)w_InitializeConditionVariable},
  {"WakeConditionVariable", (void*)w_WakeConditionVariable},
  {"WakeAllConditionVariable", (void*)w_WakeAllConditionVariable},
  {"SleepConditionVariableSRW", (void*)w_SleepConditionVariableSRW},
  {"SleepConditionVariableCS", (void*)w_SleepConditionVariableCS},
  {"WaitOnAddress", (void*)w_WaitOnAddress},
  {"WakeByAddressSingle", (void*)w_WakeByAddressSingle},
  {"WakeByAddressAll", (void*)w_WakeByAddressAll},
  {"InitOnceBeginInitialize", (void*)w_InitOnceBeginInitialize},
  {"InitOnceComplete", (void*)w_InitOnceComplete},
  {"InitOnceExecuteOnce", (void*)w_InitOnceExecuteOnce},
  {"TlsAlloc", (void*)w_TlsAlloc},
  {"TlsFree", (void*)w_TlsFree},
  {"TlsGetValue", (void*)w_TlsGetValue},
  {"TlsSetValue", (void*)w_TlsSetValue},
  {"FlsAlloc", (void*)w_FlsAlloc},
  {"FlsFree", (void*)w_FlsFree},
  {"FlsGetValue", (void*)w_FlsGetValue},
  {"FlsSetValue", (void*)w_FlsSetValue},
  {"GetLastError", (void*)w_GetLastError},
  {"SetLastError", (void*)w_SetLastError},
  {"GetCurrentProcess", (void*)w_GetCurrentProcess},
  {"GetCurrentProcessId", (void*)w_GetCurrentProcessId},
  {"GetCurrentThread", (void*)w_GetCurrentThread},
  {"GetCurrentThreadId", (void*)w_GetCurrentThreadId},
  {"GetSystemTimeAsFileTime", (void*)w_GetSystemTimeAsFileTime},
  {"GetSystemTimePreciseAsFileTime", (void*)w_GetSystemTimeAsFileTime},
  {"QueryPerformanceCounter", (void*)w_QueryPerformanceCounter},
  {"QueryPerformanceFrequency", (void*)w_QueryPerformanceFrequency},
  {"GetTickCount64", (void*)w_GetTickCount64},
  {"GetTickCount", (void*)w_GetTickCount},
  {"Sleep", (void*)w_Sleep},
  {"SleepEx", (void*)w_SleepEx},
  {"IsDebuggerPresent", (void*)w_IsDebuggerPresent},
  {"IsProcessorFeaturePresent", (void*)w_IsProcessorFeaturePresent},
  {"EncodePointer", (void*)w_EncodePointer},
  {"DecodePointer", (void*)w_DecodePointer},
  {"VirtualAlloc", (void*)w_VirtualAlloc},
  {"VirtualFree", (void*)w_VirtualFree},
  {"VirtualProtect", (void*)w_VirtualProtect},
  {"VirtualQuery", (void*)w_VirtualQuery},
  {"GetSystemInfo", (void*)w_GetSystemInfo},
  {"GetNativeSystemInfo", (void*)w_GetSystemInfo},
  {"GetLogicalProcessorInformation", (void*)w_GetLogicalProcessorInformation},
  {"GetLogicalProcessorInformationEx", (void*)w_GetLogicalProcessorInformationEx},
  {"GetProcessAffinityMask", (void*)w_GetProcessAffinityMask},
  {"SetThreadAffinityMask", (void*)w_SetThreadAffinityMask},
  {"DuplicateHandle", (void*)w_DuplicateHandle},
  {"GetStdHandle", (void*)w_GetStdHandle},
  {"SetStdHandle", (void*)w_SetStdHandle},
  {"GetFileType", (void*)w_GetFileType},
  {"GetConsoleMode", (void*)w_GetConsoleMode},
  {"GetConsoleOutputCP", (void*)w_GetConsoleOutputCP},
  {"GetACP", (void*)w_GetACP},
  {"GetOEMCP", (void*)w_GetOEMCP},
  {"IsValidCodePage", (void*)w_IsValidCodePage},
  {"GetCPInfo", (void*)w_GetCPInfo},
  {"FlushFileBuffers", (void*)w_FlushFileBuffers},
  {"WriteFile", (void*)w_WriteFile},
  {"NtWriteFile", (void*)w_NtWriteFile},
  {"WriteConsoleW", (void*)w_WriteConsoleW},
  {"OutputDebugStringA", (void*)w_OutputDebugStringA},
  {"OutputDebugStringW", (void*)w_OutputDebugStringW},
  {"GetStartupInfoW", (void*)w_GetStartupInfoW},
  {"GetCommandLineA", (void*)w_GetCommandLineA},
  {"GetCommandLineW", (void*)w_GetCommandLineW},
  {"GetEnvironmentStringsW", (void*)w_GetEnvironmentStringsW},
  {"FreeEnvironmentStringsW", (void*)w_FreeEnvironmentStringsW},
  {"SetEnvironmentVariableW", (void*)w_SetEnvironmentVariableW},
  {"GetEnvironmentVariableW", (void*)w_GetEnvironmentVariableW},
  {"GetEnvironmentVariableA", (void*)w_GetEnvironmentVariableA},
  {"GetModuleHandleA", (void*)w_GetModuleHandleA},
  {"GetModuleHandleW", (void*)w_GetModuleHandleW},
  {"GetModuleHandleExW", (void*)w_GetModuleHandleExW},
  {"GetModuleFileNameW", (void*)w_GetModuleFileNameW},
  {"LoadLibraryExW", (void*)w_LoadLibraryExW},
  {"LoadLibraryW", (void*)w_LoadLibraryW},
  {"LoadLibraryA", (void*)w_LoadLibraryA},
  {"FreeLibrary", (void*)w_FreeLibrary},
  {"DisableThreadLibraryCalls", (void*)w_DisableThreadLibraryCalls},
  {"AddVectoredExceptionHandler", (void*)w_AddVectoredExceptionHandler},
  {"RemoveVectoredExceptionHandler", (void*)w_RemoveVectoredExceptionHandler},
  {"GetProcAddress", (void*)w_GetProcAddress},
  {"SetUnhandledExceptionFilter", (void*)w_SetUnhandledExceptionFilter},
  {"UnhandledExceptionFilter", (void*)w_UnhandledExceptionFilter},
  {"ExitProcess", (void*)w_ExitProcess},
  {"TerminateProcess", (void*)w_TerminateProcess},
  {"RtlCaptureContext", (void*)w_RtlCaptureContext},
  {"RtlLookupFunctionEntry", (void*)w_RtlLookupFunctionEntry},
  {"RtlVirtualUnwind", (void*)w_RtlVirtualUnwind},
  {"RtlPcToFileHeader", (void*)w_RtlPcToFileHeader},
  {"RtlUnwind", (void*)w_RtlUnwind},
  {"RtlUnwindEx", (void*)w_RtlUnwindEx},
  {"RaiseException", (void*)w_RaiseException},
  {"RtlNtStatusToDosError", (void*)w_RtlNtStatusToDosError},
  {"ProcessPrng", (void*)w_ProcessPrng},
  {"BCryptGenRandom", (void*)w_BCryptGenRandom},
  {"SystemFunction036", (void*)w_SystemFunction036},
  {"FormatMessageW", (void*)w_FormatMessageW},
  {"LocalFree", (void*)w_LocalFree},
  {"MultiByteToWideChar", (void*)w_MultiByteToWideChar},
  {"WideCharToMultiByte", (void*)w_WideCharToMultiByte},
  {"GetStringTypeW", (void*)w_GetStringTypeW},
  {"LCMapStringW", (void*)w_LCMapStringW},
  {"CompareStringW", (void*)w_CompareStringW},
  {"CreateFileW", (void*)w_CreateFileW},
  {"FindFirstFileExW", (void*)w_FindFirstFileExW},
  {"FindNextFileW", (void*)w_FindNextFileW},
  {"FindClose", (void*)w_FindClose},
  {"GetFileSizeEx", (void*)w_GetFileSizeEx},
  {"SetFilePointerEx", (void*)w_SetFilePointerEx},
  {"memcpy", (void*)w_memcpy},
  {"memmove", (void*)w_memmove},
  {"memset", (void*)w_memset},
  {"memcmp", (void*)w_memcmp},
  {"memchr", (void*)w_memchr},
  {"strlen", (void*)w_strlen},
  {"strcmp", (void*)w_strcmp},
  {"strncmp", (void*)w_strncmp},
  {"strchr", (void*)w_strchr},
  {"strstr", (void*)w_strstr},
  {"malloc", (void*)w_malloc},
  {"calloc", (void*)w_calloc},
  {"realloc", (void*)w_realloc},
  {"free", (void*)w_free},
  {"_aligned_malloc", (void*)w__aligned_malloc},
  {"_aligned_free", (void*)w__aligned_free},
  {"_errno", (void*)w__errno},
  {"abort", (void*)w_abort},
  {"exit", (void*)w_exit},
  {"_initterm", (void*)w__initterm},
  {"_initterm_e", (void*)w__initterm_e},
  {"_initialize_onexit_table", (void*)w__initialize_onexit_table},
  {"_register_onexit_function", (void*)w__register_onexit_function},
  {"_execute_onexit_table", (void*)w__execute_onexit_table},
  {"_crt_atexit", (void*)w__crt_atexit},
  {"_configure_narrow_argv", (void*)w__configure_narrow_argv},
  {"_initialize_narrow_environment", (void*)w__initialize_narrow_environment},
  {"_cexit", (void*)w__cexit},
  {"_seh_filter_dll", (void*)w__seh_filter_dll},
  {"__std_type_info_compare", (void*)w___std_type_info_compare},
  {"__std_type_info_destroy_list", (void*)w___std_type_info_destroy_list},
  {"__current_exception", (void*)w___current_exception},
  {"__current_exception_context", (void*)w___current_exception_context},
  {"__C_specific_handler", (void*)w___C_specific_handler},
  {"__CxxFrameHandler4", (void*)w___CxxFrameHandler4},
  {"__CxxFrameHandler3", (void*)w___CxxFrameHandler3},
  {"sin", (void*)w_sin}, {"cos", (void*)w_cos}, {"tan", (void*)w_tan},
  {"asin", (void*)w_asin}, {"acos", (void*)w_acos}, {"atan", (void*)w_atan},
  {"sqrt", (void*)w_sqrt}, {"pow", (void*)w_pow}, {"exp", (void*)w_exp},
  {"exp2", (void*)w_exp2}, {"expm1", (void*)w_expm1}, {"cbrt", (void*)w_cbrt},
  {"log", (void*)w_log}, {"log1p", (void*)w_log1p}, {"log2", (void*)w_log2}, {"log10", (void*)w_log10},
  {"sinh", (void*)w_sinh}, {"cosh", (void*)w_cosh}, {"tanh", (void*)w_tanh},
  {"copysign", (void*)w_copysign}, {"remainder", (void*)w_remainder}, {"scalbn", (void*)w_scalbn},
  {"fmin", (void*)w_fmin}, {"fmax", (void*)w_fmax},
  {"floor", (void*)w_floor}, {"ceil", (void*)w_ceil}, {"fmod", (void*)w_fmod},
  {"atan2", (void*)w_atan2}, {"round", (void*)w_round}, {"trunc", (void*)w_trunc},
  {"fabs", (void*)w_fabs}, {"ldexp", (void*)w_ldexp}, {"hypot", (void*)w_hypot},
  {"fma", (void*)w_fma},
  {"sinf", (void*)w_sinf}, {"cosf", (void*)w_cosf}, {"tanf", (void*)w_tanf},
  {"asinf", (void*)w_asinf}, {"acosf", (void*)w_acosf}, {"atanf", (void*)w_atanf},
  {"sqrtf", (void*)w_sqrtf}, {"powf", (void*)w_powf}, {"expf", (void*)w_expf},
  {"exp2f", (void*)w_exp2f}, {"expm1f", (void*)w_expm1f}, {"cbrtf", (void*)w_cbrtf},
  {"logf", (void*)w_logf}, {"log1pf", (void*)w_log1pf}, {"log2f", (void*)w_log2f}, {"log10f", (void*)w_log10f},
  {"sinhf", (void*)w_sinhf}, {"coshf", (void*)w_coshf}, {"tanhf", (void*)w_tanhf},
  {"copysignf", (void*)w_copysignf}, {"remainderf", (void*)w_remainderf}, {"scalbnf", (void*)w_scalbnf},
  {"fminf", (void*)w_fminf}, {"fmaxf", (void*)w_fmaxf},
  {"fmodf", (void*)w_fmodf}, {"atan2f", (void*)w_atan2f}, {"floorf", (void*)w_floorf},
  {"ceilf", (void*)w_ceilf}, {"roundf", (void*)w_roundf}, {"truncf", (void*)w_truncf},
  {"fabsf", (void*)w_fabsf}, {"fmaf", (void*)w_fmaf},
  {"CoInitializeEx", (void*)w_CoInitializeEx},
  {"CoUninitialize", (void*)w_CoUninitialize},
  {NULL, NULL}
};

static void* lookup_stub(const char* dll, const char* fn) {
  (void)dll;
  for (int i = 0; kStubs[i].name; ++i)
    if (strcmp(kStubs[i].name, fn) == 0) return kStubs[i].fn;
  return NULL;
}

// W^X trampoline pool so unimplemented imports log their exact name and return 0.
#define MAX_TRAMPS 2048
static char g_tramp_names[MAX_TRAMPS][128];
static uint32_t g_tramp_hits[MAX_TRAMPS];
static uint8_t* g_tramp_page = NULL;
static int g_tramp_count = 0;

static uintptr_t MSABI missing_import_trap(int idx) {
  const char* name = (idx >= 0 && idx < MAX_TRAMPS) ? g_tramp_names[idx] : "unknown";
  uint32_t hits = (idx >= 0 && idx < MAX_TRAMPS)
                      ? __atomic_add_fetch(&g_tramp_hits[idx], 1u, __ATOMIC_RELAXED)
                      : 1u;
  if (hits <= 8u) {
    fprintf(stderr, "[motolii_mod2_worker] unimplemented Win32 API: %s%s\n",
            name, hits == 8u ? " (suppressing further logs)" : "");
    fflush(stderr);
  }
  g_last_error = 120; /* ERROR_CALL_NOT_IMPLEMENTED */
  return 0;
}

static uintptr_t MSABI missing_import_fallback(void) {
  return missing_import_trap(-1);
}

static void* make_missing_trampoline(const char* dll, const char* fn) {
  if (!g_tramp_page) {
    size_t ps = (size_t)sysconf(_SC_PAGESIZE);
    if (ps < 4096) ps = 4096;
    size_t sz = ((size_t)MAX_TRAMPS * 32u + ps - 1u) & ~(ps - 1u);
    uint8_t* page = (uint8_t*)mmap(NULL, sz, PROT_READ | PROT_WRITE,
                                   MAP_PRIVATE | MAP_ANON, -1, 0);
    if (page == MAP_FAILED) return (void*)&missing_import_fallback;
    uint64_t target = (uint64_t)(uintptr_t)&missing_import_trap;
    for (int i = 0; i < MAX_TRAMPS; ++i) {
      uint8_t* p = page + (size_t)i * 32u;
      p[0] = 0xB9; /* mov ecx, imm32 */
      memcpy(p + 1, &i, 4);
      p[5] = 0x48; p[6] = 0xB8; /* mov rax, imm64 */
      memcpy(p + 7, &target, 8);
      p[15] = 0xFF; p[16] = 0xE0; /* jmp rax */
    }
    if (mprotect(page, sz, PROT_READ | PROT_EXEC) != 0) {
      munmap(page, sz);
      return (void*)&missing_import_fallback;
    }
    g_tramp_page = page;
  }
  char label[128];
  snprintf(label, sizeof(label), "%s!%s", dll, fn);
  for (int i = 0; i < g_tramp_count; ++i) {
    if (strcmp(g_tramp_names[i], label) == 0)
      return (void*)(g_tramp_page + (size_t)i * 32u);
  }
  int idx = g_tramp_count < MAX_TRAMPS ? g_tramp_count++ : MAX_TRAMPS - 1;
  memcpy(g_tramp_names[idx], label, sizeof(g_tramp_names[idx]));
  return (void*)(g_tramp_page + (size_t)idx * 32u);
}

// ---- PE32+ Loader & Module Registry ----
#define PE_MAX_IMAGE_SIZE  (256u * 1024u * 1024u)
#define PE_MAX_SECTIONS    256u
#define PE_MAX_TLS_SIZE    (64u * 1024u * 1024u)
#define PE_SCN_MEM_EXECUTE 0x20000000u
#define PE_SCN_MEM_READ    0x40000000u
#define PE_SCN_MEM_WRITE   0x80000000u

typedef struct {
  uint32_t va;
  uint32_t vsz;
  uint32_t rsz;
  uint32_t rof;
  uint32_t chars;
} PeSection;

static uint16_t rd_le16(const uint8_t* p) { uint16_t v; memcpy(&v, p, 2); return v; }
static uint32_t rd_le32(const uint8_t* p) { uint32_t v; memcpy(&v, p, 4); return v; }
static uint64_t rd_le64(const uint8_t* p) { uint64_t v; memcpy(&v, p, 8); return v; }

static bool range_ok(size_t off, size_t len, size_t limit) {
  return off <= limit && len <= limit - off;
}

static bool cstr_in_range(const uint8_t* base, size_t rva, size_t limit,
                          size_t max_len) {
  if (rva >= limit) return false;
  size_t avail = limit - rva;
  if (avail > max_len) avail = max_len;
  return memchr(base + rva, '\0', avail) != NULL;
}

static bool rva_in_exec_section(uint32_t rva, const PeSection* secs, uint16_t nsec) {
  for (uint16_t i = 0; i < nsec; ++i) {
    if ((secs[i].chars & PE_SCN_MEM_EXECUTE) == 0) continue;
    uint32_t span = secs[i].vsz > secs[i].rsz ? secs[i].vsz : secs[i].rsz;
    if (rva >= secs[i].va && (size_t)(rva - secs[i].va) < (size_t)span)
      return true;
  }
  return false;
}

static bool validate_export_dir(const uint8_t* base, size_t img_size,
                                uint32_t exp_rva, uint32_t exp_sz) {
  if (!exp_rva) return true;
  if (!range_ok(exp_rva, 40, img_size)) return false;
  if (exp_sz && !range_ok(exp_rva, exp_sz, img_size)) return false;
  const uint8_t* exp = base + exp_rva;
  uint32_t n_funcs   = rd_le32(exp + 20);
  uint32_t n_names   = rd_le32(exp + 24);
  uint32_t funcs_rva = rd_le32(exp + 28);
  uint32_t names_rva = rd_le32(exp + 32);
  uint32_t ords_rva  = rd_le32(exp + 36);
  if (n_funcs > 65536u || n_names > 65536u) return false;
  if (!range_ok(funcs_rva, (size_t)n_funcs * 4u, img_size)) return false;
  if (!range_ok(names_rva, (size_t)n_names * 4u, img_size)) return false;
  if (!range_ok(ords_rva, (size_t)n_names * 2u, img_size)) return false;
  for (uint32_t i = 0; i < n_names; ++i) {
    uint32_t name_rva = rd_le32(base + names_rva + (size_t)i * 4u);
    if (!cstr_in_range(base, name_rva, img_size, 1024u)) return false;
    uint16_t ord = rd_le16(base + ords_rva + (size_t)i * 2u);
    if (ord >= n_funcs) return false;
    uint32_t fn_rva = rd_le32(base + funcs_rva + (size_t)ord * 4u);
    if (fn_rva >= img_size) return false;
  }
  return true;
}

static bool apply_wx_protections(uint8_t* base, size_t img_map_sz,
                                 uint32_t hdr_size, const PeSection* secs,
                                 uint16_t nsec, size_t ps) {
  size_t num_pages = img_map_sz / ps;
  if (num_pages == 0) return false;
  uint8_t* page_prot = (uint8_t*)calloc(num_pages, 1);
  if (!page_prot) return false;

  // Headers are read-only; each section contributes its required OS-page flags
  // so 4KB PE sections sharing a larger OS page (e.g. 16KB) stay consistent.
  size_t hdr_pages = ((size_t)hdr_size + ps - 1u) / ps;
  if (hdr_pages > num_pages) hdr_pages = num_pages;
  for (size_t pg = 0; pg < hdr_pages; ++pg) page_prot[pg] |= PROT_READ;

  for (uint16_t i = 0; i < nsec; ++i) {
    size_t span = secs[i].vsz > secs[i].rsz ? secs[i].vsz : secs[i].rsz;
    if (span == 0) continue;
    size_t p0 = (size_t)secs[i].va / ps;
    size_t p1 = ((size_t)secs[i].va + span + ps - 1u) / ps;
    if (p1 > num_pages) p1 = num_pages;
    uint8_t fl = PROT_READ;
    if (secs[i].chars & PE_SCN_MEM_EXECUTE) fl |= PROT_EXEC;
    if (secs[i].chars & PE_SCN_MEM_WRITE) fl |= PROT_WRITE;
    for (size_t pg = p0; pg < p1; ++pg) page_prot[pg] |= fl;
  }

  size_t pg = 0;
  while (pg < num_pages) {
    int p = page_prot[pg] ? (int)page_prot[pg] : PROT_READ;
    size_t end = pg + 1;
    while (end < num_pages && (page_prot[end] ? (int)page_prot[end] : PROT_READ) == p)
      ++end;
    if (mprotect(base + pg * ps, (end - pg) * ps, p) != 0) {
      free(page_prot);
      return false;
    }
    pg = end;
  }
  free(page_prot);
  return true;
}

typedef struct {
  char* path;
  uint8_t* base;
  size_t image_size;
  uint32_t exp_rva;
  char* info;
  uint32_t fn_count;
  char** fn_names;
  ScriptModFn* fn_ptrs;
} LoadedMod;

static LoadedMod g_mods[MAX_MODS];
static uint32_t g_mod_count = 0;

static bool pe_export_rva(const uint8_t* base, size_t img_size,
                          uint32_t exp_rva, uint32_t exp_sz,
                          const char* want, uint32_t* out_rva) {
  if (!exp_rva || !range_ok(exp_rva, 40, img_size)) return false;
  const uint8_t* exp = base + exp_rva;
  uint32_t n_funcs   = rd_le32(exp + 20);
  uint32_t n_names   = rd_le32(exp + 24);
  uint32_t funcs_rva = rd_le32(exp + 28);
  uint32_t names_rva = rd_le32(exp + 32);
  uint32_t ords_rva  = rd_le32(exp + 36);
  if (n_funcs > 65536u || n_names > 65536u) return false;
  if (!range_ok(funcs_rva, (size_t)n_funcs * 4u, img_size) ||
      !range_ok(names_rva, (size_t)n_names * 4u, img_size) ||
      !range_ok(ords_rva, (size_t)n_names * 2u, img_size))
    return false;
  for (uint32_t i = 0; i < n_names; ++i) {
    uint32_t name_rva = rd_le32(base + names_rva + (size_t)i * 4u);
    if (!cstr_in_range(base, name_rva, img_size, 1024u)) continue;
    if (strcmp((const char*)(base + name_rva), want) != 0) continue;
    uint16_t ord = rd_le16(base + ords_rva + (size_t)i * 2u);
    if (ord >= n_funcs) return false;
    uint32_t fn_rva = rd_le32(base + funcs_rva + (size_t)ord * 4u);
    if (fn_rva >= img_size) return false;
    // Skip forwarded export strings pointing inside the export directory.
    if (exp_sz && fn_rva >= exp_rva && fn_rva < exp_rva + exp_sz) return false;
    *out_rva = fn_rva;
    return true;
  }
  return false;
}

static bool load_mod2(const char* path, uint32_t* out_id, char* err, size_t err_cap) {
  for (uint32_t i = 0; i < g_mod_count; ++i) {
    if (strcmp(g_mods[i].path, path) == 0) {
      *out_id = i;
      return true;
    }
  }
  if (g_mod_count >= MAX_MODS) {
    snprintf(err, err_cap, "too many .mod2 modules loaded");
    return false;
  }
  FILE* f = fopen(path, "rb");
  if (!f) {
    snprintf(err, err_cap, "cannot open %s: %s", path, strerror(errno));
    return false;
  }
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    snprintf(err, err_cap, "failed to seek .mod2 file");
    return false;
  }
  long fsize_long = ftell(f);
  if (fsize_long < 0x100 || (unsigned long)fsize_long > PE_MAX_IMAGE_SIZE ||
      fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    snprintf(err, err_cap, "invalid .mod2 file size");
    return false;
  }
  size_t fsize = (size_t)fsize_long;
  uint8_t* raw = (uint8_t*)malloc(fsize);
  if (!raw || fread(raw, 1, fsize, f) != fsize) {
    fclose(f);
    free(raw);
    snprintf(err, err_cap, "failed to read .mod2 file");
    return false;
  }
  fclose(f);

  if (rd_le16(raw) != 0x5A4Du) {
    free(raw);
    snprintf(err, err_cap, "invalid DOS header magic");
    return false;
  }
  uint32_t pe = rd_le32(raw + 0x3C);
  if (pe < 0x40u || (pe & 3u) != 0 || !range_ok(pe, 24u, fsize) ||
      memcmp(raw + pe, "PE\0\0", 4) != 0) {
    free(raw);
    snprintf(err, err_cap, "not a PE image");
    return false;
  }
  uint16_t machine = rd_le16(raw + pe + 4);
  uint16_t nsec    = rd_le16(raw + pe + 6);
  uint16_t opt_sz  = rd_le16(raw + pe + 20);
  if (machine != 0x8664u) {
    free(raw);
    snprintf(err, err_cap, "not an x86_64 PE image");
    return false;
  }
  if (opt_sz < 112u || !range_ok((size_t)pe + 24u, opt_sz, fsize)) {
    free(raw);
    snprintf(err, err_cap, "invalid PE optional header size");
    return false;
  }
  if (nsec == 0 || nsec > PE_MAX_SECTIONS ||
      !range_ok((size_t)pe + 24u + (size_t)opt_sz, (size_t)nsec * 40u, fsize)) {
    free(raw);
    snprintf(err, err_cap, "invalid PE section table");
    return false;
  }
  const uint8_t* opt = raw + pe + 24;
  if (rd_le16(opt) != 0x20Bu) {
    free(raw);
    snprintf(err, err_cap, "not a 64-bit PE32+ image");
    return false;
  }
  uint32_t entry_rva = rd_le32(opt + 16);
  uint64_t pref_base = rd_le64(opt + 24);
  uint32_t img_size  = rd_le32(opt + 56);
  uint32_t hdr_size  = rd_le32(opt + 60);
  uint32_t num_dirs  = rd_le32(opt + 108);
  if (img_size == 0 || img_size > PE_MAX_IMAGE_SIZE ||
      hdr_size == 0 || hdr_size > img_size || hdr_size > fsize) {
    free(raw);
    snprintf(err, err_cap, "invalid PE image or header size");
    return false;
  }
  if (entry_rva >= img_size) {
    free(raw);
    snprintf(err, err_cap, "PE entry point out of bounds");
    return false;
  }

  size_t avail_dirs = ((size_t)opt_sz - 112u) / 8u;
  uint32_t dir_count = num_dirs < avail_dirs ? num_dirs : (uint32_t)avail_dirs;
  uint32_t exp_rva = 0, exp_sz = 0;
  uint32_t imp_rva = 0, imp_sz = 0;
  uint32_t exc_rva = 0, exc_sz = 0;
  uint32_t rel_rva = 0, rel_sz = 0;
  uint32_t tls_rva = 0, tls_sz = 0;
  if (dir_count > 0) { exp_rva = rd_le32(opt + 112); exp_sz = rd_le32(opt + 116); }
  if (dir_count > 1) { imp_rva = rd_le32(opt + 120); imp_sz = rd_le32(opt + 124); }
  if (dir_count > 3) { exc_rva = rd_le32(opt + 136); exc_sz = rd_le32(opt + 140); }
  if (dir_count > 5) { rel_rva = rd_le32(opt + 152); rel_sz = rd_le32(opt + 156); }
  if (dir_count > 9) { tls_rva = rd_le32(opt + 184); tls_sz = rd_le32(opt + 188); }

  if ((exp_rva && (!range_ok(exp_rva, 40u, img_size) ||
                   (exp_sz && !range_ok(exp_rva, exp_sz, img_size)))) ||
      (imp_rva && (!range_ok(imp_rva, 20u, img_size) ||
                   (imp_sz && !range_ok(imp_rva, imp_sz, img_size)))) ||
      (exc_rva && exc_sz && !range_ok(exc_rva, exc_sz, img_size)) ||
      (rel_rva && rel_sz && !range_ok(rel_rva, rel_sz, img_size)) ||
      (tls_rva && (!range_ok(tls_rva, 40u, img_size) ||
                   (tls_sz && !range_ok(tls_rva, tls_sz, img_size))))) {
    free(raw);
    snprintf(err, err_cap, "PE data directory out of bounds");
    return false;
  }

  PeSection secs[PE_MAX_SECTIONS];
  const uint8_t* sec_hdr = opt + opt_sz;
  for (uint16_t i = 0; i < nsec; ++i) {
    const uint8_t* sh = sec_hdr + (size_t)i * 40u;
    secs[i].vsz   = rd_le32(sh + 8);
    secs[i].va    = rd_le32(sh + 12);
    secs[i].rsz   = rd_le32(sh + 16);
    secs[i].rof   = rd_le32(sh + 20);
    secs[i].chars = rd_le32(sh + 36);
    size_t span = secs[i].vsz > secs[i].rsz ? secs[i].vsz : secs[i].rsz;
    if ((secs[i].rsz > 0 && !range_ok(secs[i].rof, secs[i].rsz, fsize)) ||
        !range_ok(secs[i].va, span, img_size)) {
      free(raw);
      snprintf(err, err_cap, "PE section %u out of bounds", (unsigned)i);
      return false;
    }
  }
  if (entry_rva && !rva_in_exec_section(entry_rva, secs, nsec)) {
    free(raw);
    snprintf(err, err_cap, "PE entry point outside executable section");
    return false;
  }

  size_t ps = (size_t)sysconf(_SC_PAGESIZE);
  if (ps < 4096) ps = 4096;
  size_t img_map_sz = ((size_t)img_size + ps - 1u) & ~(ps - 1u);
  size_t teb_off = img_map_sz;
  size_t teb_map_sz = (sizeof(FakeWinTeb) + ps - 1u) & ~(ps - 1u);
  size_t total_map = img_map_sz + teb_map_sz;
  // Allocate RW only; W^X mprotect runs after relocations, imports, and TEB patches.
  uint8_t* base = (uint8_t*)mmap(NULL, total_map, PROT_READ | PROT_WRITE,
                                 MAP_PRIVATE | MAP_ANON, -1, 0);
  if (base == MAP_FAILED) {
    free(raw);
    snprintf(err, err_cap, "mmap failed");
    return false;
  }
  memcpy(base, raw, hdr_size);
  for (uint16_t i = 0; i < nsec; ++i) {
    if (secs[i].rsz > 0) memcpy(base + secs[i].va, raw + secs[i].rof, secs[i].rsz);
  }
  free(raw);

  // Base relocations.
  int64_t delta = (int64_t)(uintptr_t)base - (int64_t)pref_base;
  if (rel_rva && rel_sz && delta != 0) {
    uint32_t off = 0;
    while (off < rel_sz) {
      if (rel_sz - off < 8u) {
        munmap(base, total_map);
        snprintf(err, err_cap, "truncated PE relocation block");
        return false;
      }
      uint32_t page_rva = rd_le32(base + rel_rva + off);
      uint32_t blk_sz   = rd_le32(base + rel_rva + off + 4);
      if (blk_sz == 0 && page_rva == 0) break;
      if (blk_sz < 8u || blk_sz > rel_sz - off || (blk_sz & 1u) != 0) {
        munmap(base, total_map);
        snprintf(err, err_cap, "malformed PE relocation block");
        return false;
      }
      uint32_t count = (blk_sz - 8u) / 2u;
      const uint8_t* entries = base + rel_rva + off + 8u;
      for (uint32_t k = 0; k < count; ++k) {
        uint16_t ent  = rd_le16(entries + (size_t)k * 2u);
        uint16_t type = ent >> 12;
        uint16_t pos  = ent & 0x0FFFu;
        size_t target_rva = (size_t)page_rva + (size_t)pos;
        if (type == 0) {
          continue;
        } else if (type == 10) {
          if (!range_ok(target_rva, 8u, img_size)) {
            munmap(base, total_map);
            snprintf(err, err_cap, "PE relocation target out of bounds");
            return false;
          }
          uint64_t val = rd_le64(base + target_rva);
          val = (uint64_t)((int64_t)val + delta);
          memcpy(base + target_rva, &val, 8);
        } else if (type == 3) {
          if (!range_ok(target_rva, 4u, img_size)) {
            munmap(base, total_map);
            snprintf(err, err_cap, "PE relocation target out of bounds");
            return false;
          }
          uint32_t val = rd_le32(base + target_rva);
          val = (uint32_t)((int64_t)val + delta);
          memcpy(base + target_rva, &val, 4);
        }
      }
      off += blk_sz;
    }
  }

  // Import address table.
  if (imp_rva) {
    size_t id_off = imp_rva;
    for (;;) {
      if (!range_ok(id_off, 20u, img_size)) {
        munmap(base, total_map);
        snprintf(err, err_cap, "PE import descriptor out of bounds");
        return false;
      }
      uint32_t orig_thunk  = rd_le32(base + id_off + 0);
      uint32_t name_rva    = rd_le32(base + id_off + 12);
      uint32_t first_thunk = rd_le32(base + id_off + 16);
      if (name_rva == 0 && orig_thunk == 0 && first_thunk == 0) break;
      if (name_rva == 0) break;
      if (!cstr_in_range(base, name_rva, img_size, 512u) || first_thunk == 0) {
        munmap(base, total_map);
        snprintf(err, err_cap, "PE import entry out of bounds");
        return false;
      }
      const char* dll = (const char*)(base + name_rva);
      size_t cur_ilt = orig_thunk ? (size_t)orig_thunk : (size_t)first_thunk;
      size_t cur_iat = (size_t)first_thunk;
      for (;;) {
        if (!range_ok(cur_ilt, 8u, img_size) || !range_ok(cur_iat, 8u, img_size)) {
          munmap(base, total_map);
          snprintf(err, err_cap, "PE import thunk out of bounds");
          return false;
        }
        uint64_t thunk = rd_le64(base + cur_ilt);
        if (thunk == 0) break;
        char ord_buf[32];
        const char* fn = NULL;
        if (thunk & (1ULL << 63)) {
          snprintf(ord_buf, sizeof(ord_buf), "#%llu", (unsigned long long)(thunk & 0xFFFFu));
          fn = ord_buf;
        } else {
          if (thunk > img_size || !range_ok((size_t)thunk, 3u, img_size) ||
              !cstr_in_range(base, (size_t)thunk + 2u, img_size, 1024u)) {
            munmap(base, total_map);
            snprintf(err, err_cap, "PE import name out of bounds");
            return false;
          }
          fn = (const char*)(base + (size_t)thunk + 2u);
        }
        void* stub = lookup_stub(dll, fn);
        uint64_t addr = (uint64_t)(uintptr_t)(stub ? stub : make_missing_trampoline(dll, fn));
        memcpy(base + cur_iat, &addr, 8);
        cur_ilt += 8u;
        cur_iat += 8u;
      }
      id_off += 20u;
    }
  }

  if (!validate_export_dir(base, img_size, exp_rva, exp_sz)) {
    munmap(base, total_map);
    snprintf(err, err_cap, "PE export directory out of bounds");
    return false;
  }
  uint32_t get_table_rva = 0;
  if (!pe_export_rva(base, img_size, exp_rva, exp_sz, "GetScriptModuleTable", &get_table_rva) ||
      !rva_in_exec_section(get_table_rva, secs, nsec)) {
    munmap(base, total_map);
    snprintf(err, err_cap, "missing valid GetScriptModuleTable export");
    return false;
  }
  uint32_t init_plugin_rva = 0;
  bool has_init_plugin = pe_export_rva(base, img_size, exp_rva, exp_sz,
                                       "InitializePlugin", &init_plugin_rva);
  if (has_init_plugin && !rva_in_exec_section(init_plugin_rva, secs, nsec)) {
    munmap(base, total_map);
    snprintf(err, err_cap, "InitializePlugin outside executable section");
    return false;
  }

  // Validate TLS directory before mutating image or global TLS slots.
  uint64_t tls_start = 0, tls_end = 0, tls_idx_p = 0;
  size_t tls_init_sz = 0, tls_total_sz = 0;
  if (tls_rva) {
    tls_start = rd_le64(base + tls_rva + 0);
    tls_end   = rd_le64(base + tls_rva + 8);
    tls_idx_p = rd_le64(base + tls_rva + 16);
    uint32_t zero_fill = rd_le32(base + tls_rva + 32);
    uintptr_t base_va = (uintptr_t)base;
    uintptr_t end_va  = base_va + img_size;
    if (tls_start != 0 || tls_end != 0) {
      if (tls_start < base_va || tls_end < tls_start || tls_end > end_va) {
        munmap(base, total_map);
        snprintf(err, err_cap, "PE TLS range out of bounds");
        return false;
      }
      tls_init_sz = (size_t)(tls_end - tls_start);
    }
    if (tls_idx_p != 0 && (tls_idx_p < base_va || tls_idx_p + 4u > end_va)) {
      munmap(base, total_map);
      snprintf(err, err_cap, "PE TLS index pointer out of bounds");
      return false;
    }
    if (zero_fill > PE_MAX_TLS_SIZE || tls_init_sz > PE_MAX_TLS_SIZE - zero_fill) {
      munmap(base, total_map);
      snprintf(err, err_cap, "PE TLS size exceeds limit");
      return false;
    }
    tls_total_sz = tls_init_sz + zero_fill;
    if (tls_total_sz < 65536u) tls_total_sz = 65536u;
  }

  // Setup fake Windows TEB and rewrite GS:[TEB/TLS] instructions in code sections only.
  FakeWinTeb* teb = (FakeWinTeb*)(base + teb_off);
  memset(teb, 0, sizeof(*teb));
  uint64_t stack_var = 0;
  teb->stack_base = ((uint64_t)(uintptr_t)&stack_var + 0x100000ULL) & ~0xFFFULL;
  teb->stack_lim  = ((uint64_t)(uintptr_t)&stack_var - 0x400000ULL) & ~0xFFFULL;
  *(uint64_t*)(teb->teb + 0x08) = teb->stack_base;
  *(uint64_t*)(teb->teb + 0x10) = teb->stack_lim;
  *(uint64_t*)(teb->teb + 0x30) = (uint64_t)(uintptr_t)teb->teb;
  *(uint64_t*)(teb->teb + 0x58) = (uint64_t)(uintptr_t)teb->tls_ptrs;
  *(uint64_t*)(teb->teb + 0x60) = (uint64_t)(uintptr_t)teb->peb;
  teb->teb_self  = (uint64_t)(uintptr_t)teb->teb;
  teb->tls_array = (uint64_t)(uintptr_t)teb->tls_ptrs;
  teb->peb_ptr   = (uint64_t)(uintptr_t)teb->peb;
  teb->tls_ptrs[0] = (uint64_t)(uintptr_t)teb->tls_data;

  if (tls_rva && tls_idx_p) {
    uint32_t slot = (g_gs_tls_off != 0 && g_main_tls != NULL) ? g_mod_count : 0u;
    memcpy((void*)(uintptr_t)tls_idx_p, &slot, 4);
  }
  for (uint16_t i = 0; i < nsec; ++i) {
    if ((secs[i].chars & PE_SCN_MEM_EXECUTE) != 0 && secs[i].rsz > 0)
      patch_gs_teb_loads(base + secs[i].va, secs[i].rsz, teb);
  }

  if (!apply_wx_protections(base, img_map_sz, hdr_size, secs, nsec, ps)) {
    munmap(base, total_map);
    snprintf(err, err_cap, "mprotect failed");
    return false;
  }

  if (tls_rva) {
    if (g_gs_tls_off != 0 && g_main_tls != NULL) {
      uint32_t slot = g_mod_count;
      pthread_mutex_lock(&g_mod_tls_mtx);
      g_mod_tls_init_sz[slot] = tls_init_sz;
      g_mod_tls_total_sz[slot] = tls_total_sz;
      if (tls_init_sz > 0) {
        g_mod_tls_tpl[slot] = (uint8_t*)malloc(tls_init_sz);
        if (g_mod_tls_tpl[slot])
          memcpy(g_mod_tls_tpl[slot], (const void*)(uintptr_t)tls_start, tls_init_sz);
      }
      pthread_mutex_unlock(&g_mod_tls_mtx);
      uint8_t* main_blk = (uint8_t*)calloc(1, tls_total_sz);
      if (main_blk && tls_init_sz > 0)
        memcpy(main_blk, (const void*)(uintptr_t)tls_start, tls_init_sz);
      g_main_tls->ptrs[slot] = (uint64_t)(uintptr_t)main_blk;
    } else if (tls_init_sz > 0 && tls_init_sz <= sizeof(teb->tls_data)) {
      memcpy(teb->tls_data, (const void*)(uintptr_t)tls_start, tls_init_sz);
    }
  }
  g_last_pe_base = base;

  if (entry_rva) {
    typedef int (MSABI *DllMainFn)(void*, uint32_t, void*);
    if (!((DllMainFn)(base + entry_rva))(base, 1, NULL)) {
      snprintf(err, err_cap, "DllMain(DLL_PROCESS_ATTACH) returned false");
      return false;
    }
  }
  if (has_init_plugin) {
    typedef bool (MSABI *InitPluginFn)(uint32_t);
    InitPluginFn initFn = (InitPluginFn)(base + init_plugin_rva);
    if (!initFn(2011500)) {
      snprintf(err, err_cap, "InitializePlugin failed");
      return false;
    }
  }
  typedef SCRIPT_MODULE_TABLE* (MSABI *GetTableFn)(void);
  GetTableFn getTable = (GetTableFn)(base + get_table_rva);
  SCRIPT_MODULE_TABLE* tbl = getTable();
  if (!tbl || !tbl->functions) {
    snprintf(err, err_cap, "GetScriptModuleTable returned null");
    return false;
  }

  LoadedMod* m = &g_mods[g_mod_count];
  memset(m, 0, sizeof(*m));
  m->path = strdup(path);
  m->base = base;
  m->image_size = img_size;
  m->exp_rva = exp_rva;
  m->info = utf16_to_utf8_dup(tbl->information);
  uint32_t n = 0;
  while (tbl->functions[n].name != NULL) ++n;
  m->fn_count = n;
  m->fn_names = (char**)calloc(n ? n : 1, sizeof(char*));
  m->fn_ptrs = (ScriptModFn*)calloc(n ? n : 1, sizeof(ScriptModFn));
  for (uint32_t i = 0; i < n; ++i) {
    m->fn_names[i] = utf16_to_utf8_dup(tbl->functions[i].name);
    m->fn_ptrs[i] = tbl->functions[i].func;
  }
  *out_id = g_mod_count++;
  return true;
}

// ---- Call Context & SCRIPT_MODULE_PARAM Adapter ----
typedef struct ModVal ModVal;
typedef struct {
  bool key_is_int;
  int32_t ikey;
  char* skey;
  ModVal* val;
} ModTableEntry;

struct ModVal {
  uint8_t kind;
  bool b;
  double d;
  char* s;
  uint8_t* data;
  uint32_t data_len;
  uint64_t ptr;
  uint32_t tbl_count;
  ModTableEntry* tbl;
};

typedef struct {
  uint8_t kind;
  int32_t i;
  double d;
  bool b;
  char* s;
  uint64_t ptr;
  uint32_t count;
  char** keys;
  int32_t* ints;
  double* doubles;
  char** strs;
  uint8_t* bools;
} ModRes;

typedef struct {
  uint32_t argc;
  ModVal* args;
  char* err;
  uint32_t res_count;
  uint32_t res_cap;
  ModRes* res;
} CallCtx;

static CallCtx g_call;

static void free_val(ModVal* v) {
  if (!v) return;
  free(v->s);
  free(v->data);
  if (v->tbl) {
    for (uint32_t i = 0; i < v->tbl_count; ++i) {
      free(v->tbl[i].skey);
      free_val(v->tbl[i].val);
      free(v->tbl[i].val);
    }
    free(v->tbl);
  }
}

static void free_call(CallCtx* c) {
  for (uint32_t i = 0; i < c->argc; ++i) free_val(&c->args[i]);
  free(c->args);
  free(c->err);
  for (uint32_t i = 0; i < c->res_count; ++i) {
    ModRes* r = &c->res[i];
    free(r->s);
    if (r->keys) { for (uint32_t k = 0; k < r->count; ++k) free(r->keys[k]); free(r->keys); }
    if (r->strs) { for (uint32_t k = 0; k < r->count; ++k) free(r->strs[k]); free(r->strs); }
    free(r->ints);
    free(r->doubles);
    free(r->bools);
  }
  free(c->res);
  memset(c, 0, sizeof(*c));
}

static ModRes* add_res(uint8_t kind) {
  if (g_call.res_count >= g_call.res_cap) {
    g_call.res_cap = g_call.res_cap ? g_call.res_cap * 2 : 8;
    g_call.res = (ModRes*)realloc(g_call.res, g_call.res_cap * sizeof(ModRes));
  }
  ModRes* r = &g_call.res[g_call.res_count++];
  memset(r, 0, sizeof(*r));
  r->kind = kind;
  return r;
}

static const ModVal* get_arg(int idx) {
  if (idx < 0 || (uint32_t)idx >= g_call.argc) return NULL;
  return &g_call.args[idx];
}

static const ModVal* table_lookup_str(int idx, const char* key) {
  const ModVal* t = get_arg(idx);
  if (!t || t->kind != MOD2_VAL_TABLE || !key) return NULL;
  for (uint32_t i = 0; i < t->tbl_count; ++i)
    if (!t->tbl[i].key_is_int && t->tbl[i].skey && strcmp(t->tbl[i].skey, key) == 0)
      return t->tbl[i].val;
  return NULL;
}

static const ModVal* table_lookup_arr(int idx, int key) {
  const ModVal* t = get_arg(idx);
  if (!t || t->kind != MOD2_VAL_TABLE) return NULL;
  int32_t want = key + 1; /* Lua arrays are 1-based; module2.h is 0-based */
  for (uint32_t i = 0; i < t->tbl_count; ++i)
    if (t->tbl[i].key_is_int && t->tbl[i].ikey == want)
      return t->tbl[i].val;
  return NULL;
}

static int val_to_int(const ModVal* v) {
  if (!v) return 0;
  if (v->kind == MOD2_VAL_NUMBER) return (int)(int64_t)v->d;
  if (v->kind == MOD2_VAL_BOOL) return v->b ? 1 : 0;
  if (v->kind == MOD2_VAL_STRING && v->s) return (int)strtoll(v->s, NULL, 10);
  return 0;
}
static double val_to_double(const ModVal* v) {
  if (!v) return 0.0;
  if (v->kind == MOD2_VAL_NUMBER) return v->d;
  if (v->kind == MOD2_VAL_BOOL) return v->b ? 1.0 : 0.0;
  if (v->kind == MOD2_VAL_STRING && v->s) return strtod(v->s, NULL);
  return 0.0;
}
static bool val_to_bool(const ModVal* v) {
  if (!v || v->kind == MOD2_VAL_NIL) return false;
  if (v->kind == MOD2_VAL_BOOL) return v->b;
  if (v->kind == MOD2_VAL_NUMBER) return v->d != 0.0;
  return true;
}
static const char* val_to_str(const ModVal* v) {
  if (!v) return NULL;
  if (v->kind == MOD2_VAL_STRING) return v->s;
  return NULL;
}

static int MSABI p_get_param_num(void) { return (int)g_call.argc; }
static int MSABI p_get_param_int(int idx) { return val_to_int(get_arg(idx)); }
static double MSABI p_get_param_double(int idx) { return val_to_double(get_arg(idx)); }
static const char* MSABI p_get_param_string(int idx) { return val_to_str(get_arg(idx)); }
static void* MSABI p_get_param_data(int idx) {
  const ModVal* v = get_arg(idx);
  if (!v) return NULL;
  if (v->kind == MOD2_VAL_DATA) return v->data;
  if (v->kind == MOD2_VAL_LIGHTDATA) return (void*)(uintptr_t)v->ptr;
  return NULL;
}
static bool MSABI p_get_param_boolean(int idx) { return val_to_bool(get_arg(idx)); }
static int MSABI p_get_param_table_int(int idx, const char* k) { return val_to_int(table_lookup_str(idx, k)); }
static double MSABI p_get_param_table_double(int idx, const char* k) { return val_to_double(table_lookup_str(idx, k)); }
static const char* MSABI p_get_param_table_string(int idx, const char* k) { return val_to_str(table_lookup_str(idx, k)); }
static bool MSABI p_get_param_table_boolean(int idx, const char* k) { return val_to_bool(table_lookup_str(idx, k)); }
static int MSABI p_get_param_array_num(int idx) {
  const ModVal* t = get_arg(idx);
  if (!t || t->kind != MOD2_VAL_TABLE) return 0;
  int maxk = 0;
  for (uint32_t i = 0; i < t->tbl_count; ++i)
    if (t->tbl[i].key_is_int && t->tbl[i].ikey > maxk) maxk = t->tbl[i].ikey;
  return maxk;
}
static int MSABI p_get_param_array_int(int idx, int k) { return val_to_int(table_lookup_arr(idx, k)); }
static double MSABI p_get_param_array_double(int idx, int k) { return val_to_double(table_lookup_arr(idx, k)); }
static const char* MSABI p_get_param_array_string(int idx, int k) { return val_to_str(table_lookup_arr(idx, k)); }
static int MSABI p_get_param_type(int idx) {
  const ModVal* v = get_arg(idx);
  if (!v) return -1; /* NONE */
  switch (v->kind) {
    case MOD2_VAL_NIL: return 0;
    case MOD2_VAL_BOOL: return 1;
    case MOD2_VAL_LIGHTDATA: return 2;
    case MOD2_VAL_NUMBER: return 3;
    case MOD2_VAL_STRING: return 4;
    case MOD2_VAL_TABLE: return 5;
    case MOD2_VAL_DATA: return 7;
    default: return 0;
  }
}

static void MSABI p_push_result_int(int v) { add_res(MOD2_RES_INT)->i = v; }
static void MSABI p_push_result_double(double v) { add_res(MOD2_RES_DOUBLE)->d = v; }
static void MSABI p_push_result_boolean(bool v) { add_res(MOD2_RES_BOOL)->b = v; }
static void MSABI p_push_result_string(const char* v) { add_res(MOD2_RES_STRING)->s = strdup(v ? v : ""); }
static void MSABI p_push_result_data(const void* v) { add_res(MOD2_RES_DATA)->ptr = (uint64_t)(uintptr_t)v; }
static void MSABI p_push_result_array_int(const int* v, int n) {
  ModRes* r = add_res(MOD2_RES_ARRAY_INT);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) { r->ints = (int32_t*)malloc(r->count * sizeof(int32_t)); memcpy(r->ints, v, r->count * sizeof(int32_t)); }
}
static void MSABI p_push_result_array_double(const double* v, int n) {
  ModRes* r = add_res(MOD2_RES_ARRAY_DOUBLE);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) { r->doubles = (double*)malloc(r->count * sizeof(double)); memcpy(r->doubles, v, r->count * sizeof(double)); }
}
static void MSABI p_push_result_array_string(const char** v, int n) {
  ModRes* r = add_res(MOD2_RES_ARRAY_STRING);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) {
    r->strs = (char**)malloc(r->count * sizeof(char*));
    for (uint32_t i = 0; i < r->count; ++i) r->strs[i] = strdup(v[i] ? v[i] : "");
  }
}
static void MSABI p_push_result_array_boolean(const bool* v, int n) {
  ModRes* r = add_res(MOD2_RES_ARRAY_BOOL);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) {
    r->bools = (uint8_t*)malloc(r->count);
    for (uint32_t i = 0; i < r->count; ++i) r->bools[i] = v[i] ? 1 : 0;
  }
}
static void MSABI p_push_result_table_int(const char** k, const int* v, int n) {
  ModRes* r = add_res(MOD2_RES_TABLE_INT);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) {
    r->keys = (char**)malloc(r->count * sizeof(char*));
    r->ints = (int32_t*)malloc(r->count * sizeof(int32_t));
    for (uint32_t i = 0; i < r->count; ++i) { r->keys[i] = strdup(k[i] ? k[i] : ""); r->ints[i] = v[i]; }
  }
}
static void MSABI p_push_result_table_double(const char** k, const double* v, int n) {
  ModRes* r = add_res(MOD2_RES_TABLE_DOUBLE);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) {
    r->keys = (char**)malloc(r->count * sizeof(char*));
    r->doubles = (double*)malloc(r->count * sizeof(double));
    for (uint32_t i = 0; i < r->count; ++i) { r->keys[i] = strdup(k[i] ? k[i] : ""); r->doubles[i] = v[i]; }
  }
}
static void MSABI p_push_result_table_string(const char** k, const char** v, int n) {
  ModRes* r = add_res(MOD2_RES_TABLE_STRING);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) {
    r->keys = (char**)malloc(r->count * sizeof(char*));
    r->strs = (char**)malloc(r->count * sizeof(char*));
    for (uint32_t i = 0; i < r->count; ++i) { r->keys[i] = strdup(k[i] ? k[i] : ""); r->strs[i] = strdup(v[i] ? v[i] : ""); }
  }
}
static void MSABI p_push_result_table_boolean(const char** k, const bool* v, int n) {
  ModRes* r = add_res(MOD2_RES_TABLE_BOOL);
  r->count = n > 0 ? (uint32_t)n : 0;
  if (r->count) {
    r->keys = (char**)malloc(r->count * sizeof(char*));
    r->bools = (uint8_t*)malloc(r->count);
    for (uint32_t i = 0; i < r->count; ++i) { r->keys[i] = strdup(k[i] ? k[i] : ""); r->bools[i] = v[i] ? 1 : 0; }
  }
}
static void MSABI p_set_error(const char* msg) {
  free(g_call.err);
  g_call.err = strdup(msg ? msg : "module error");
}

static SCRIPT_MODULE_PARAM make_smp(void) {
  SCRIPT_MODULE_PARAM s;
  memset(&s, 0, sizeof(s));
  s.get_param_num = p_get_param_num;
  s.get_param_int = p_get_param_int;
  s.get_param_double = p_get_param_double;
  s.get_param_string = p_get_param_string;
  s.get_param_data = p_get_param_data;
  s.get_param_table_int = p_get_param_table_int;
  s.get_param_table_double = p_get_param_table_double;
  s.get_param_table_string = p_get_param_table_string;
  s.get_param_array_num = p_get_param_array_num;
  s.get_param_array_int = p_get_param_array_int;
  s.get_param_array_double = p_get_param_array_double;
  s.get_param_array_string = p_get_param_array_string;
  s.push_result_int = p_push_result_int;
  s.push_result_double = p_push_result_double;
  s.push_result_string = p_push_result_string;
  s.push_result_data = p_push_result_data;
  s.push_result_table_int = p_push_result_table_int;
  s.push_result_table_double = p_push_result_table_double;
  s.push_result_table_string = p_push_result_table_string;
  s.push_result_array_int = p_push_result_array_int;
  s.push_result_array_double = p_push_result_array_double;
  s.push_result_array_string = p_push_result_array_string;
  s.set_error = p_set_error;
  s.get_param_boolean = p_get_param_boolean;
  s.push_result_boolean = p_push_result_boolean;
  s.get_param_table_boolean = p_get_param_table_boolean;
  s.push_result_array_boolean = p_push_result_array_boolean;
  s.push_result_table_boolean = p_push_result_table_boolean;
  s.get_param_type = p_get_param_type;
  return s;
}

// ---- Binary IPC I/O ----
static bool read_all(int fd, void* buf, size_t n) {
  uint8_t* p = (uint8_t*)buf;
  while (n > 0) {
    ssize_t r = read(fd, p, n);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) return false;
    p += r;
    n -= (size_t)r;
  }
  return true;
}
static bool write_all(int fd, const void* buf, size_t n) {
  const uint8_t* p = (const uint8_t*)buf;
  while (n > 0) {
    ssize_t w = write(fd, p, n);
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return false;
    p += w;
    n -= (size_t)w;
  }
  return true;
}

typedef struct { const uint8_t* p; size_t pos; size_t len; } Reader;
static bool rd_bytes(Reader* r, void* dst, size_t n) {
  if (n > r->len - r->pos) return false;
  memcpy(dst, r->p + r->pos, n);
  r->pos += n;
  return true;
}
static bool rd_u8(Reader* r, uint8_t* v) { return rd_bytes(r, v, 1); }
static bool rd_u32(Reader* r, uint32_t* v) { return rd_bytes(r, v, 4); }
static bool rd_i32(Reader* r, int32_t* v) { return rd_bytes(r, v, 4); }
static bool rd_u64(Reader* r, uint64_t* v) { return rd_bytes(r, v, 8); }
static bool rd_f64(Reader* r, double* v) { return rd_bytes(r, v, 8); }
static bool rd_str(Reader* r, char** out) {
  uint32_t n = 0;
  if (!rd_u32(r, &n) || (size_t)n > r->len - r->pos) return false;
  char* s = (char*)malloc((size_t)n + 1);
  if (!s) return false;
  if (n) memcpy(s, r->p + r->pos, n);
  s[n] = '\0';
  r->pos += n;
  *out = s;
  return true;
}

static bool rd_val(Reader* r, ModVal* v) {
  memset(v, 0, sizeof(*v));
  if (!rd_u8(r, &v->kind)) return false;
  switch (v->kind) {
    case MOD2_VAL_NIL: return true;
    case MOD2_VAL_BOOL: { uint8_t b = 0; if (!rd_u8(r, &b)) return false; v->b = b != 0; return true; }
    case MOD2_VAL_NUMBER: return rd_f64(r, &v->d);
    case MOD2_VAL_STRING: return rd_str(r, &v->s);
    case MOD2_VAL_DATA: {
      if (!rd_u32(r, &v->data_len) || (size_t)v->data_len > r->len - r->pos) return false;
      v->data = (uint8_t*)malloc(v->data_len ? v->data_len : 1);
      if (!v->data) return false;
      if (v->data_len) memcpy(v->data, r->p + r->pos, v->data_len);
      r->pos += v->data_len;
      return true;
    }
    case MOD2_VAL_LIGHTDATA: return rd_u64(r, &v->ptr);
    case MOD2_VAL_TABLE: {
      if (!rd_u32(r, &v->tbl_count)) return false;
      v->tbl = (ModTableEntry*)calloc(v->tbl_count ? v->tbl_count : 1, sizeof(ModTableEntry));
      for (uint32_t i = 0; i < v->tbl_count; ++i) {
        uint8_t is_int = 0;
        if (!rd_u8(r, &is_int)) return false;
        v->tbl[i].key_is_int = is_int != 0;
        if (is_int) { if (!rd_i32(r, &v->tbl[i].ikey)) return false; }
        else { if (!rd_str(r, &v->tbl[i].skey)) return false; }
        v->tbl[i].val = (ModVal*)calloc(1, sizeof(ModVal));
        if (!rd_val(r, v->tbl[i].val)) return false;
      }
      return true;
    }
    default: return false;
  }
}

typedef struct { uint8_t* p; size_t len; size_t cap; } Writer;
static void wr_bytes(Writer* w, const void* src, size_t n) {
  if (w->len + n > w->cap) {
    size_t nc = w->cap ? w->cap * 2 : 1024;
    while (nc < w->len + n) nc *= 2;
    w->p = (uint8_t*)realloc(w->p, nc);
    w->cap = nc;
  }
  if (n) memcpy(w->p + w->len, src, n);
  w->len += n;
}
static void wr_u8(Writer* w, uint8_t v) { wr_bytes(w, &v, 1); }
static void wr_u32(Writer* w, uint32_t v) { wr_bytes(w, &v, 4); }
static void wr_i32(Writer* w, int32_t v) { wr_bytes(w, &v, 4); }
static void wr_u64(Writer* w, uint64_t v) { wr_bytes(w, &v, 8); }
static void wr_f64(Writer* w, double v) { wr_bytes(w, &v, 8); }
static void wr_str(Writer* w, const char* s) {
  uint32_t n = s ? (uint32_t)strlen(s) : 0;
  wr_u32(w, n);
  if (n) wr_bytes(w, s, n);
}

static bool send_frame(int fd, const Writer* w) {
  uint32_t len = (uint32_t)w->len;
  return write_all(fd, &len, 4) && (len == 0 || write_all(fd, w->p, len));
}

int main(void) {
  // Move binary IPC off stdin/stdout so module writes to stdout never corrupt frames,
  // and close any inherited fds (e.g. parent export pipes) so pclose() sees EOF.
  int ipc_in = dup(STDIN_FILENO);
  int ipc_out = dup(STDOUT_FILENO);
  dup2(STDERR_FILENO, STDOUT_FILENO);
  for (int fd = 3; fd < 1024; ++fd)
    if (fd != ipc_in && fd != ipc_out) close(fd);
  init_wait_buckets();
  init_per_thread_tls();

  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_sigaction = segv_handler;
  sa.sa_flags = SA_SIGINFO;
  sigaction(SIGSEGV, &sa, NULL);
  sigaction(SIGBUS, &sa, NULL);

  SCRIPT_MODULE_PARAM smp = make_smp();

  for (;;) {
    uint32_t frame_len = 0;
    if (!read_all(ipc_in, &frame_len, 4)) break;
    if (frame_len > PE_MAX_IMAGE_SIZE) break;
    uint8_t* frame = (uint8_t*)malloc(frame_len ? frame_len : 1);
    if (!frame) break;
    if (frame_len && !read_all(ipc_in, frame, frame_len)) { free(frame); break; }

    Reader rd = {frame, 0, frame_len};
    Writer wr = {NULL, 0, 0};
    uint8_t cmd = 0;
    if (!rd_u8(&rd, &cmd)) { free(frame); break; }

    if (cmd == MOD2_CMD_LOAD) {
      char* path = NULL;
      if (!rd_str(&rd, &path)) { free(frame); break; }
      uint32_t mod_id = 0;
      char err[256] = {0};
      if (load_mod2(path, &mod_id, err, sizeof(err))) {
        LoadedMod* m = &g_mods[mod_id];
        wr_u8(&wr, 1);
        wr_u32(&wr, mod_id);
        wr_str(&wr, m->info);
        wr_u32(&wr, m->fn_count);
        for (uint32_t i = 0; i < m->fn_count; ++i) wr_str(&wr, m->fn_names[i]);
      } else {
        wr_u8(&wr, 0);
        wr_str(&wr, err);
      }
      free(path);
    } else if (cmd == MOD2_CMD_CALL) {
      uint32_t mod_id = 0, fn_idx = 0, argc = 0;
      if (!rd_u32(&rd, &mod_id) || !rd_u32(&rd, &fn_idx) || !rd_u32(&rd, &argc)) {
        free(frame);
        break;
      }
      free_call(&g_call);
      g_call.argc = argc;
      g_call.args = (ModVal*)calloc(argc ? argc : 1, sizeof(ModVal));
      bool parse_ok = true;
      for (uint32_t i = 0; i < argc; ++i) {
        if (!rd_val(&rd, &g_call.args[i])) { parse_ok = false; break; }
      }
      if (!parse_ok || mod_id >= g_mod_count || fn_idx >= g_mods[mod_id].fn_count) {
        wr_u8(&wr, 0);
        wr_str(&wr, "invalid module or function index");
      } else {
        LoadedMod* m = &g_mods[mod_id];
        g_last_pe_base = m->base;
        if (m->fn_ptrs[fn_idx]) m->fn_ptrs[fn_idx](&smp);
        if (g_call.err) {
          wr_u8(&wr, 0);
          wr_str(&wr, g_call.err);
        } else {
          wr_u8(&wr, 1);
          wr_str(&wr, "");
          uint32_t mut_count = 0;
          for (uint32_t i = 0; i < g_call.argc; ++i)
            if (g_call.args[i].kind == MOD2_VAL_DATA) ++mut_count;
          wr_u32(&wr, mut_count);
          for (uint32_t i = 0; i < g_call.argc; ++i) {
            if (g_call.args[i].kind == MOD2_VAL_DATA) {
              wr_u32(&wr, i);
              wr_u32(&wr, g_call.args[i].data_len);
              wr_bytes(&wr, g_call.args[i].data, g_call.args[i].data_len);
            }
          }
          wr_u32(&wr, g_call.res_count);
          for (uint32_t i = 0; i < g_call.res_count; ++i) {
            const ModRes* r = &g_call.res[i];
            wr_u8(&wr, r->kind);
            switch (r->kind) {
              case MOD2_RES_INT: wr_i32(&wr, r->i); break;
              case MOD2_RES_DOUBLE: wr_f64(&wr, r->d); break;
              case MOD2_RES_BOOL: wr_u8(&wr, r->b ? 1 : 0); break;
              case MOD2_RES_STRING: wr_str(&wr, r->s); break;
              case MOD2_RES_DATA: wr_u64(&wr, r->ptr); break;
              case MOD2_RES_ARRAY_INT:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) wr_i32(&wr, r->ints[k]);
                break;
              case MOD2_RES_ARRAY_DOUBLE:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) wr_f64(&wr, r->doubles[k]);
                break;
              case MOD2_RES_ARRAY_STRING:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) wr_str(&wr, r->strs[k]);
                break;
              case MOD2_RES_ARRAY_BOOL:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) wr_u8(&wr, r->bools[k]);
                break;
              case MOD2_RES_TABLE_INT:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) { wr_str(&wr, r->keys[k]); wr_i32(&wr, r->ints[k]); }
                break;
              case MOD2_RES_TABLE_DOUBLE:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) { wr_str(&wr, r->keys[k]); wr_f64(&wr, r->doubles[k]); }
                break;
              case MOD2_RES_TABLE_STRING:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) { wr_str(&wr, r->keys[k]); wr_str(&wr, r->strs[k]); }
                break;
              case MOD2_RES_TABLE_BOOL:
                wr_u32(&wr, r->count);
                for (uint32_t k = 0; k < r->count; ++k) { wr_str(&wr, r->keys[k]); wr_u8(&wr, r->bools[k]); }
                break;
            }
          }
        }
      }
      free_call(&g_call);
    }

    bool sent = send_frame(ipc_out, &wr);
    free(wr.p);
    free(frame);
    if (!sent) break;
  }
  return 0;
}
