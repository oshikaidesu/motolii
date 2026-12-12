// Implements AngleHost: native Google ANGLE (OpenGL ES 3.0 on Metal) with
// zero-copy IOSurface + EGL_ANGLE_metal_shared_event_sync SharedImage bridge.
#include "gpu/angle_host.h"

#include "base/runtime_errors.h"
#include "gpu/shared_image.h"

#if defined(__APPLE__) && defined(MOTOLII_HAS_ANGLE)

#include <CoreFoundation/CoreFoundation.h>
#include "gpu/angle_loader.h"

#include <algorithm>
#include <cstring>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace motolii {

namespace {

constexpr const char* kVsEs100 = R"(
attribute vec2 a_pos;
varying vec2 v_uv;
varying vec2 isf_FragNormCoord;
varying vec2 vv_FragNormCoord;
void main() {
  vec2 uv = a_pos * 0.5 + 0.5;
  v_uv = uv;
  isf_FragNormCoord = uv;
  vv_FragNormCoord = uv;
  gl_Position = vec4(a_pos, 0.0, 1.0);
}
)";

constexpr const char* kVsEs300 = R"(#version 300 es
in vec2 a_pos;
out vec2 v_uv;
out vec2 isf_FragNormCoord;
out vec2 vv_FragNormCoord;
void main() {
  vec2 uv = a_pos * 0.5 + 0.5;
  v_uv = uv;
  isf_FragNormCoord = uv;
  vv_FragNormCoord = uv;
  gl_Position = vec4(a_pos, 0.0, 1.0);
}
)";

constexpr const char* kPassThroughFs = R"(#version 300 es
precision highp float;
in vec2 v_uv;
uniform sampler2D src;
out vec4 fragColor;
void main() { fragColor = texture(src, v_uv); }
)";

bool is_es300_source(const char* src) {
  if (!src) return false;
  while (*src == ' ' || *src == '\t' || *src == '\r' || *src == '\n') ++src;
  return std::strncmp(src, "#version 300", 12) == 0;
}

bool has_egl_extension(const char* exts, const char* name) {
  if (!exts || !name) return false;
  const size_t nlen = std::strlen(name);
  const char* p = exts;
  while ((p = std::strstr(p, name)) != nullptr) {
    const bool left = (p == exts || p[-1] == ' ');
    const bool right = (p[nlen] == '\0' || p[nlen] == ' ');
    if (left && right) return true;
    p += nlen;
  }
  return false;
}

GLuint compile_shader(GLenum type, const char* src, std::string* error) {
  GLuint s = glCreateShader(type);
  glShaderSource(s, 1, &src, nullptr);
  glCompileShader(s);
  GLint ok = 0;
  glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
  if (!ok) {
    GLint len = 0;
    glGetShaderiv(s, GL_INFO_LOG_LENGTH, &len);
    std::string log((size_t)std::max(1, len), '\0');
    glGetShaderInfoLog(s, (GLsizei)log.size(), nullptr, log.data());
    while (!log.empty() && log.back() == '\0') log.pop_back();
    const std::string msg =
        log.empty() ? "GLSL shader compile failed" : log;
    if (error) *error = msg;
    report_runtime_error("angle", msg);
    glDeleteShader(s);
    return 0;
  }
  return s;
}

}  // namespace

struct AngleHost::Impl {
  EGLDisplay display = EGL_NO_DISPLAY;
  EGLConfig config = nullptr;
  EGLContext context = EGL_NO_CONTEXT;
  EGLSurface dummy_surface = EGL_NO_SURFACE;
  EGLint io_tex_target = EGL_TEXTURE_2D;
  GLenum gl_tex_target = GL_TEXTURE_2D;
  GLuint quad_vbo = 0;
  GLuint quad_vao = 0;
  GLuint vs_es100 = 0;
  GLuint vs_es300 = 0;
  std::unique_ptr<AngleProgram> passthrough_prog;
  bool shared_event_sync = false;
  PFNEGLCOPYMETALSHAREDEVENTANGLEPROC copy_shared_event = nullptr;
  void* shared_event = nullptr;  // Single reusable MTLSharedEvent* (owned)
  uint64_t shared_event_value = 0;

  bool make_current() const {
    return eglMakeCurrent(display, dummy_surface, dummy_surface, context) ==
           EGL_TRUE;
  }

  ~Impl() {
    passthrough_prog.reset();
    if (shared_event) {
      CFRelease(shared_event);
      shared_event = nullptr;
    }
    if (display != EGL_NO_DISPLAY) {
      if (context != EGL_NO_CONTEXT) {
        make_current();
        if (vs_es100) glDeleteShader(vs_es100);
        if (vs_es300) glDeleteShader(vs_es300);
        if (quad_vao) glDeleteVertexArrays(1, &quad_vao);
        if (quad_vbo) glDeleteBuffers(1, &quad_vbo);
      }
      eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
      if (dummy_surface != EGL_NO_SURFACE)
        eglDestroySurface(display, dummy_surface);
      if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
      eglTerminate(display);
    }
  }
};

struct AngleRenderTarget::Impl {
  std::shared_ptr<AngleHost::Impl> host;
  uint32_t width = 0;
  uint32_t height = 0;
  bool is_float = false;
  GLuint gl_tex = 0;
  GLuint gl_fbo = 0;

  ~Impl() {
    if (host && host->display != EGL_NO_DISPLAY) {
      host->make_current();
      if (gl_fbo) glDeleteFramebuffers(1, &gl_fbo);
      if (gl_tex) glDeleteTextures(1, &gl_tex);
    }
  }
};

AngleRenderTarget::AngleRenderTarget(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleRenderTarget::~AngleRenderTarget() = default;
uint32_t AngleRenderTarget::width() const { return impl_ ? impl_->width : 0; }
uint32_t AngleRenderTarget::height() const { return impl_ ? impl_->height : 0; }
bool AngleRenderTarget::is_float() const {
  return impl_ ? impl_->is_float : false;
}
void AngleRenderTarget::clear() {
  if (!impl_ || !impl_->host || !impl_->gl_fbo) return;
  if (!impl_->host->make_current()) return;
  glBindFramebuffer(GL_FRAMEBUFFER, impl_->gl_fbo);
  glViewport(0, 0, (GLsizei)impl_->width, (GLsizei)impl_->height);
  glClearColor(0.f, 0.f, 0.f, 0.f);
  glClear(GL_COLOR_BUFFER_BIT);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
}

struct AngleTexture::Impl {
  std::shared_ptr<AngleHost::Impl> host;
  uint32_t width = 0;
  uint32_t height = 0;
  GLuint gl_tex = 0;

  ~Impl() {
    if (host && host->display != EGL_NO_DISPLAY && gl_tex) {
      host->make_current();
      glDeleteTextures(1, &gl_tex);
    }
  }
};

AngleTexture::AngleTexture(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleTexture::~AngleTexture() = default;
uint32_t AngleTexture::width() const { return impl_ ? impl_->width : 0; }
uint32_t AngleTexture::height() const { return impl_ ? impl_->height : 0; }
bool AngleTexture::upload_rgba8(uint32_t w, uint32_t h, const uint8_t* rgba) {
  if (!impl_ || !impl_->host || !w || !h || !rgba) return false;
  if (!impl_->host->make_current()) return false;
  glBindTexture(GL_TEXTURE_2D, impl_->gl_tex);
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  if (impl_->width == w && impl_->height == h) {
    glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, (GLsizei)w, (GLsizei)h, GL_RGBA,
                    GL_UNSIGNED_BYTE, rgba);
  } else {
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, (GLsizei)w, (GLsizei)h, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, rgba);
    impl_->width = w;
    impl_->height = h;
  }
  glBindTexture(GL_TEXTURE_2D, 0);
  return true;
}

struct AngleProgram::Impl {
  struct SamplerLocs {
    GLint sampler = -1;
    GLint img_size = -1;
    GLint img_rect = -1;
    GLint flip = -1;
  };

  std::shared_ptr<AngleHost::Impl> host;
  GLuint program = 0;
  GLint pos_loc = -1;
  std::vector<AngleUniformInfo> uniforms;
  std::unordered_map<std::string, GLint> uniform_locs;
  std::unordered_map<std::string, SamplerLocs> sampler_locs;

  ~Impl() {
    if (host && host->display != EGL_NO_DISPLAY && program) {
      host->make_current();
      glDeleteProgram(program);
    }
  }
};

AngleProgram::AngleProgram(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleProgram::~AngleProgram() = default;

const std::vector<AngleUniformInfo>& AngleProgram::uniforms() const {
  static const std::vector<AngleUniformInfo> kEmpty;
  return impl_ ? impl_->uniforms : kEmpty;
}

AngleHost::AngleHost(std::shared_ptr<Impl> impl) : impl_(std::move(impl)) {}
AngleHost::~AngleHost() = default;

bool AngleHost::has_shared_event_sync() const {
  return impl_ && impl_->shared_event_sync;
}

std::shared_ptr<AngleHost> AngleHost::create(std::string* error) {
  if (!angle_dyn::ensure_loaded(error)) return nullptr;
  auto impl = std::make_shared<Impl>();

  const EGLAttrib display_attrs[] = {
      EGL_PLATFORM_ANGLE_TYPE_ANGLE,
      EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
      EGL_NONE,
  };
  impl->display = eglGetPlatformDisplay(
      EGL_PLATFORM_ANGLE_ANGLE,
      reinterpret_cast<void*>(EGL_DEFAULT_DISPLAY), display_attrs);
  if (impl->display == EGL_NO_DISPLAY) {
    if (error) *error = "eglGetPlatformDisplay(ANGLE Metal) failed";
    return nullptr;
  }

  EGLint major = 0, minor = 0;
  if (eglInitialize(impl->display, &major, &minor) != EGL_TRUE) {
    if (error) *error = "eglInitialize failed";
    return nullptr;
  }

  const char* exts = eglQueryString(impl->display, EGL_EXTENSIONS);
  if (has_egl_extension(exts, "EGL_ANGLE_metal_shared_event_sync")) {
    impl->copy_shared_event =
        reinterpret_cast<PFNEGLCOPYMETALSHAREDEVENTANGLEPROC>(
            eglGetProcAddress("eglCopyMetalSharedEventANGLE"));
    impl->shared_event_sync = (impl->copy_shared_event != nullptr);
  }

  const EGLint cfg_attrs[] = {
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
      EGL_SURFACE_TYPE,    EGL_PBUFFER_BIT,
      EGL_RED_SIZE,        8,
      EGL_GREEN_SIZE,      8,
      EGL_BLUE_SIZE,       8,
      EGL_ALPHA_SIZE,      8,
      EGL_NONE,
  };
  EGLint num_cfg = 0;
  if (eglChooseConfig(impl->display, cfg_attrs, &impl->config, 1, &num_cfg) !=
          EGL_TRUE ||
      num_cfg < 1) {
    if (error) *error = "eglChooseConfig failed for GLES3";
    return nullptr;
  }

  EGLint target_attr = EGL_TEXTURE_2D;
  if (eglGetConfigAttrib(impl->display, impl->config,
                         EGL_BIND_TO_TEXTURE_TARGET_ANGLE,
                         &target_attr) == EGL_TRUE) {
    impl->io_tex_target = target_attr;
    impl->gl_tex_target = (target_attr == EGL_TEXTURE_RECTANGLE_ANGLE)
                              ? GL_TEXTURE_RECTANGLE_ANGLE
                              : GL_TEXTURE_2D;
  }

  const EGLint ctx_attrs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
  impl->context =
      eglCreateContext(impl->display, impl->config, EGL_NO_CONTEXT, ctx_attrs);
  if (impl->context == EGL_NO_CONTEXT) {
    if (error) *error = "eglCreateContext(GLES3) failed";
    return nullptr;
  }

  const EGLint pb_attrs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
  impl->dummy_surface =
      eglCreatePbufferSurface(impl->display, impl->config, pb_attrs);
  if (impl->dummy_surface == EGL_NO_SURFACE || !impl->make_current()) {
    if (error) *error = "eglCreatePbufferSurface / eglMakeCurrent failed";
    return nullptr;
  }

  // Fullscreen quad with exact [0, 1] corner UVs (required by ISF custom .vs
  // shaders that clamp or offset isf_FragNormCoord per vertex).
  static constexpr float kQuad[8] = {-1.f, -1.f, 1.f, -1.f,
                                     -1.f, 1.f,  1.f, 1.f};
  glGenVertexArrays(1, &impl->quad_vao);
  glBindVertexArray(impl->quad_vao);
  glGenBuffers(1, &impl->quad_vbo);
  glBindBuffer(GL_ARRAY_BUFFER, impl->quad_vbo);
  glBufferData(GL_ARRAY_BUFFER, sizeof(kQuad), kQuad, GL_STATIC_DRAW);
  glBindVertexArray(0);

  return std::shared_ptr<AngleHost>(new AngleHost(std::move(impl)));
}

bool AngleHost::attach_iosurface(void* iosurface, uint32_t w, uint32_t h,
                                 bool is_float16, uint32_t* gl_tex_out,
                                 uint32_t* gl_fbo_out, uint32_t* gl_target_out,
                                 std::function<void()>* detach_out) {
  if (!impl_ || !iosurface || !w || !h || !impl_->make_current()) return false;

  const EGLint internal_fmt = is_float16 ? GL_RGBA : GL_BGRA_EXT;
  const EGLint pixel_type = is_float16 ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE;
  const EGLint pbuf_attrs[] = {
      EGL_WIDTH, (EGLint)w,
      EGL_HEIGHT, (EGLint)h,
      EGL_IOSURFACE_PLANE_ANGLE, 0,
      EGL_TEXTURE_TARGET, impl_->io_tex_target,
      EGL_TEXTURE_INTERNAL_FORMAT_ANGLE, internal_fmt,
      EGL_TEXTURE_FORMAT, EGL_TEXTURE_RGBA,
      EGL_TEXTURE_TYPE_ANGLE, pixel_type,
      EGL_IOSURFACE_USAGE_HINT_ANGLE,
      EGL_IOSURFACE_READ_HINT_ANGLE | EGL_IOSURFACE_WRITE_HINT_ANGLE,
      EGL_NONE,
  };
  EGLSurface pb = eglCreatePbufferFromClientBuffer(
      impl_->display, EGL_IOSURFACE_ANGLE, iosurface, impl_->config,
      pbuf_attrs);
  if (pb == EGL_NO_SURFACE) return false;

  GLuint tex = 0;
  glGenTextures(1, &tex);
  glBindTexture(impl_->gl_tex_target, tex);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  if (eglBindTexImage(impl_->display, pb, EGL_BACK_BUFFER) != EGL_TRUE) {
    glDeleteTextures(1, &tex);
    eglDestroySurface(impl_->display, pb);
    return false;
  }

  GLuint fbo = 0;
  glGenFramebuffers(1, &fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         impl_->gl_tex_target, tex, 0);
  const GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  if (status != GL_FRAMEBUFFER_COMPLETE) {
    glDeleteFramebuffers(1, &fbo);
    eglReleaseTexImage(impl_->display, pb, EGL_BACK_BUFFER);
    eglDestroySurface(impl_->display, pb);
    glDeleteTextures(1, &tex);
    return false;
  }

  *gl_tex_out = tex;
  *gl_fbo_out = fbo;
  if (gl_target_out) *gl_target_out = (uint32_t)impl_->gl_tex_target;
  if (detach_out) {
    std::weak_ptr<Impl> weak_host = impl_;
    *detach_out = [weak_host, pb, tex, fbo]() {
      if (auto h = weak_host.lock()) {
        if (h->display == EGL_NO_DISPLAY) return;
        h->make_current();
        if (fbo) {
          GLuint f = fbo;
          glDeleteFramebuffers(1, &f);
        }
        if (pb != EGL_NO_SURFACE) {
          eglReleaseTexImage(h->display, pb, EGL_BACK_BUFFER);
          eglDestroySurface(h->display, pb);
        }
        if (tex) {
          GLuint t = tex;
          glDeleteTextures(1, &t);
        }
      }
    };
  }
  return true;
}

bool AngleHost::wait_mtl_shared_event(void* mtl_event, uint64_t value) {
  if (!impl_ || !impl_->shared_event_sync || !mtl_event) return false;
  if (!impl_->make_current()) return false;
  const EGLAttrib attrs[] = {
      EGL_SYNC_METAL_SHARED_EVENT_OBJECT_ANGLE,
      reinterpret_cast<EGLAttrib>(mtl_event),
      EGL_SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_LO_ANGLE,
      static_cast<EGLAttrib>(value & 0xFFFFFFFFu),
      EGL_SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_HI_ANGLE,
      static_cast<EGLAttrib>((value >> 32) & 0xFFFFFFFFu),
      EGL_SYNC_CONDITION,
      EGL_SYNC_METAL_SHARED_EVENT_SIGNALED_ANGLE,
      EGL_NONE,
  };
  EGLSync sync =
      eglCreateSync(impl_->display, EGL_SYNC_METAL_SHARED_EVENT_ANGLE, attrs);
  if (sync == EGL_NO_SYNC) return false;
  const EGLBoolean ok = eglWaitSync(impl_->display, sync, 0);
  eglDestroySync(impl_->display, sync);
  return ok == EGL_TRUE;
}

bool AngleHost::signal_mtl_shared_event(void** mtl_event_out,
                                        uint64_t* value_out) {
  if (!impl_ || !impl_->make_current()) return false;
  if (!impl_->shared_event_sync || !impl_->copy_shared_event) {
    glFinish();
    return false;
  }
  const uint64_t next_val = ++impl_->shared_event_value;
  EGLSync sync = EGL_NO_SYNC;
  if (!impl_->shared_event) {
    const EGLAttrib attrs[] = {
        EGL_SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_LO_ANGLE,
        static_cast<EGLAttrib>(next_val & 0xFFFFFFFFu),
        EGL_SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_HI_ANGLE,
        static_cast<EGLAttrib>((next_val >> 32) & 0xFFFFFFFFu),
        EGL_NONE,
    };
    sync = eglCreateSync(impl_->display, EGL_SYNC_METAL_SHARED_EVENT_ANGLE,
                         attrs);
    if (sync == EGL_NO_SYNC) {
      glFinish();
      return false;
    }
    impl_->shared_event = impl_->copy_shared_event(impl_->display, sync);
  } else {
    const EGLAttrib attrs[] = {
        EGL_SYNC_METAL_SHARED_EVENT_OBJECT_ANGLE,
        reinterpret_cast<EGLAttrib>(impl_->shared_event),
        EGL_SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_LO_ANGLE,
        static_cast<EGLAttrib>(next_val & 0xFFFFFFFFu),
        EGL_SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_HI_ANGLE,
        static_cast<EGLAttrib>((next_val >> 32) & 0xFFFFFFFFu),
        EGL_NONE,
    };
    sync = eglCreateSync(impl_->display, EGL_SYNC_METAL_SHARED_EVENT_ANGLE,
                         attrs);
  }
  if (sync == EGL_NO_SYNC || !impl_->shared_event) {
    if (sync != EGL_NO_SYNC) eglDestroySync(impl_->display, sync);
    glFinish();
    return false;
  }
  // GPU-only flush: ANGLE encodes the MTLSharedEvent signal without CPU stall.
  glFlush();
  eglDestroySync(impl_->display, sync);
  CFRetain(impl_->shared_event);
  *mtl_event_out = impl_->shared_event;
  *value_out = next_val;
  return true;
}

std::unique_ptr<AngleRenderTarget> AngleHost::create_render_target(
    uint32_t w, uint32_t h, bool is_float, std::string* error) {
  if (!impl_ || !w || !h) {
    if (error) *error = "invalid arguments to create_render_target";
    return nullptr;
  }
  if (!impl_->make_current()) {
    if (error) *error = "eglMakeCurrent failed";
    return nullptr;
  }
  auto rt = std::make_unique<AngleRenderTarget::Impl>();
  rt->host = impl_;
  rt->width = w;
  rt->height = h;
  rt->is_float = is_float;

  glGenTextures(1, &rt->gl_tex);
  glBindTexture(GL_TEXTURE_2D, rt->gl_tex);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  if (is_float) {
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, (GLsizei)w, (GLsizei)h, 0,
                 GL_RGBA, GL_HALF_FLOAT, nullptr);
  } else {
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, (GLsizei)w, (GLsizei)h, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, nullptr);
  }

  glGenFramebuffers(1, &rt->gl_fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, rt->gl_fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                         rt->gl_tex, 0);
  GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  if (status != GL_FRAMEBUFFER_COMPLETE && is_float) {
    rt->is_float = false;
    glBindTexture(GL_TEXTURE_2D, rt->gl_tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, (GLsizei)w, (GLsizei)h, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, nullptr);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                           rt->gl_tex, 0);
    status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  }
  if (status != GL_FRAMEBUFFER_COMPLETE) {
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    if (error) *error = "ANGLE offscreen FBO is incomplete";
    return nullptr;
  }
  glViewport(0, 0, (GLsizei)w, (GLsizei)h);
  glClearColor(0.f, 0.f, 0.f, 0.f);
  glClear(GL_COLOR_BUFFER_BIT);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  return std::unique_ptr<AngleRenderTarget>(
      new AngleRenderTarget(std::move(rt)));
}

std::unique_ptr<AngleTexture> AngleHost::create_texture(std::string* error) {
  if (!impl_ || !impl_->make_current()) {
    if (error) *error = "invalid AngleHost";
    return nullptr;
  }
  auto t = std::make_unique<AngleTexture::Impl>();
  t->host = impl_;
  glGenTextures(1, &t->gl_tex);
  glBindTexture(GL_TEXTURE_2D, t->gl_tex);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glBindTexture(GL_TEXTURE_2D, 0);
  return std::unique_ptr<AngleTexture>(new AngleTexture(std::move(t)));
}

std::unique_ptr<AngleProgram> AngleHost::compile_program(
    const char* vertex_glsl, const char* fragment_glsl, std::string* error) {
  if (!impl_ || !fragment_glsl || !*fragment_glsl) {
    if (error) *error = "empty GLSL source";
    return nullptr;
  }
  if (!impl_->make_current()) {
    if (error) *error = "eglMakeCurrent failed";
    return nullptr;
  }

  const bool es3 = is_es300_source(fragment_glsl);
  const bool custom_vs = (vertex_glsl && *vertex_glsl);
  GLuint vs = 0;
  if (custom_vs) {
    vs = compile_shader(GL_VERTEX_SHADER, vertex_glsl, error);
    if (!vs) return nullptr;
  } else {
    GLuint& cached_vs = es3 ? impl_->vs_es300 : impl_->vs_es100;
    if (!cached_vs) {
      cached_vs = compile_shader(GL_VERTEX_SHADER, es3 ? kVsEs300 : kVsEs100,
                                 error);
      if (!cached_vs) return nullptr;
    }
    vs = cached_vs;
  }
  GLuint fs = compile_shader(GL_FRAGMENT_SHADER, fragment_glsl, error);
  if (!fs) {
    if (custom_vs) glDeleteShader(vs);
    return nullptr;
  }

  GLuint prog = glCreateProgram();
  glAttachShader(prog, vs);
  glAttachShader(prog, fs);
  glBindAttribLocation(prog, 0, "a_pos");
  glLinkProgram(prog);
  if (custom_vs) glDeleteShader(vs);
  glDeleteShader(fs);

  GLint linked = 0;
  glGetProgramiv(prog, GL_LINK_STATUS, &linked);
  if (!linked) {
    GLint len = 0;
    glGetProgramiv(prog, GL_INFO_LOG_LENGTH, &len);
    std::string log((size_t)std::max(1, len), '\0');
    glGetProgramInfoLog(prog, (GLsizei)log.size(), nullptr, log.data());
    while (!log.empty() && log.back() == '\0') log.pop_back();
    const std::string msg = log.empty() ? "GLSL program link failed" : log;
    if (error) *error = msg;
    report_runtime_error("angle", msg);
    glDeleteProgram(prog);
    return nullptr;
  }

  auto p = std::make_unique<AngleProgram::Impl>();
  p->host = impl_;
  p->program = prog;
  p->pos_loc = glGetAttribLocation(prog, "a_pos");

  GLint active = 0, max_name = 0;
  glGetProgramiv(prog, GL_ACTIVE_UNIFORMS, &active);
  glGetProgramiv(prog, GL_ACTIVE_UNIFORM_MAX_LENGTH, &max_name);
  std::vector<char> name_buf((size_t)std::max(1, max_name));
  p->uniforms.reserve((size_t)std::max(0, active));
  p->uniform_locs.reserve((size_t)std::max(0, active) * 2u);
  for (GLint i = 0; i < active; ++i) {
    GLsizei len = 0;
    GLint size = 0;
    GLenum type = 0;
    glGetActiveUniform(prog, (GLuint)i, (GLsizei)name_buf.size(), &len, &size,
                       &type, name_buf.data());
    AngleUniformInfo info;
    info.name.assign(name_buf.data(), (size_t)len);
    info.location = glGetUniformLocation(prog, info.name.c_str());
    info.gl_type = (uint32_t)type;
    info.size = (int)size;
    if (info.location >= 0) {
      p->uniform_locs.emplace(info.name, info.location);
      if (info.name.size() > 3 &&
          info.name.compare(info.name.size() - 3, 3, "[0]") == 0) {
        p->uniform_locs.emplace(info.name.substr(0, info.name.size() - 3),
                                info.location);
      }
    }
    p->uniforms.push_back(std::move(info));
  }

  auto lookup_loc = [&](const std::string& n) -> GLint {
    auto it = p->uniform_locs.find(n);
    return it != p->uniform_locs.end() ? it->second : -1;
  };
  auto register_sampler = [&](const std::string& base) {
    if (base.empty() || p->sampler_locs.count(base)) return;
    AngleProgram::Impl::SamplerLocs sl;
    sl.sampler = lookup_loc(base);
    sl.img_size = lookup_loc("_" + base + "_imgSize");
    sl.img_rect = lookup_loc("_" + base + "_imgRect");
    sl.flip = lookup_loc("_" + base + "_flip");
    if (sl.sampler >= 0 || sl.img_size >= 0 || sl.img_rect >= 0 || sl.flip >= 0)
      p->sampler_locs.emplace(base, sl);
  };
  for (const AngleUniformInfo& info : p->uniforms) {
    if (info.gl_type == GL_SAMPLER_2D ||
        info.gl_type == GL_SAMPLER_2D_RECT_ANGLE ||
        info.gl_type == GL_INT_SAMPLER_2D ||
        info.gl_type == GL_UNSIGNED_INT_SAMPLER_2D) {
      register_sampler(info.name);
    } else if (info.name.size() > 6 && info.name[0] == '_') {
      const std::string_view sv(info.name);
      if (sv.ends_with("_imgSize"))
        register_sampler(std::string(sv.substr(1, sv.size() - 9)));
      else if (sv.ends_with("_imgRect"))
        register_sampler(std::string(sv.substr(1, sv.size() - 9)));
      else if (sv.ends_with("_flip"))
        register_sampler(std::string(sv.substr(1, sv.size() - 6)));
    }
  }

  return std::unique_ptr<AngleProgram>(new AngleProgram(std::move(p)));
}

const AngleProgram* AngleHost::passthrough_program() {
  if (!impl_) return nullptr;
  if (!impl_->passthrough_prog) {
    impl_->passthrough_prog = compile_fragment(kPassThroughFs);
  }
  return impl_->passthrough_prog.get();
}

std::unique_ptr<AngleProgram> AngleHost::compile_fragment(
    const char* fragment_glsl, std::string* error) {
  return compile_program(nullptr, fragment_glsl, error);
}

bool AngleHost::draw_pass(const AngleProgram& program,
                          SharedImage* shared_target,
                          AngleRenderTarget* offscreen_target,
                          const std::vector<AngleUniformValue>& uniforms,
                          const std::vector<AngleSamplerBinding>& bindings) {
  if (!impl_ || !program.impl_) return false;
  if (!shared_target && !offscreen_target) return false;
  if (!impl_->make_current()) return false;

  GLuint fbo = 0;
  uint32_t tw = 0, th = 0;
  if (shared_target) {
    uint32_t unused_tex = 0;
    if (!shared_target->begin_angle(*this, &unused_tex, &fbo)) return false;
    tw = shared_target->width();
    th = shared_target->height();
  } else {
    if (!offscreen_target->impl_) return false;
    fbo = offscreen_target->impl_->gl_fbo;
    tw = offscreen_target->impl_->width;
    th = offscreen_target->impl_->height;
  }

  // Acquire all SharedImage sampler inputs (issues GPU-side SharedFence waits).
  std::vector<SharedImage*> acquired_inputs;
  struct ResolvedBinding {
    const std::string* name;
    GLuint tex;
    GLenum tgt;
    uint32_t w;
    uint32_t h;
  };
  std::vector<ResolvedBinding> resolved;
  resolved.reserve(bindings.size());
  for (const AngleSamplerBinding& b : bindings) {
    if (b.shared) {
      uint32_t tex = 0, unused_fbo = 0, tgt = GL_TEXTURE_2D;
      if (!b.shared->begin_angle(*this, &tex, &unused_fbo, &tgt)) continue;
      acquired_inputs.push_back(b.shared);
      resolved.push_back({&b.name, (GLuint)tex, (GLenum)tgt, b.shared->width(),
                          b.shared->height()});
    } else if (b.target && b.target->impl_) {
      resolved.push_back({&b.name, b.target->impl_->gl_tex, GL_TEXTURE_2D,
                          b.target->impl_->width, b.target->impl_->height});
    } else if (b.texture && b.texture->impl_) {
      resolved.push_back({&b.name, b.texture->impl_->gl_tex, GL_TEXTURE_2D,
                          b.texture->impl_->width, b.texture->impl_->height});
    }
  }

  glBindFramebuffer(GL_FRAMEBUFFER, fbo);
  glViewport(0, 0, (GLsizei)tw, (GLsizei)th);
  glDisable(GL_DEPTH_TEST);
  glDisable(GL_BLEND);
  glClearColor(0.f, 0.f, 0.f, 0.f);
  glClear(GL_COLOR_BUFFER_BIT);

  glUseProgram(program.impl_->program);
  const auto& ulocs = program.impl_->uniform_locs;
  for (const AngleUniformValue& u : uniforms) {
    const auto it = ulocs.find(u.name);
    if (it == ulocs.end() || it->second < 0) continue;
    const GLint loc = it->second;
    if (u.is_int) {
      glUniform1i(loc, u.i);
    } else if (u.count == 1) {
      glUniform1f(loc, u.f[0]);
    } else if (u.count == 2) {
      glUniform2fv(loc, 1, u.f);
    } else if (u.count == 3) {
      glUniform3fv(loc, 1, u.f);
    } else {
      glUniform4fv(loc, 1, u.f);
    }
  }

  const auto& slocs = program.impl_->sampler_locs;
  int unit = 0;
  for (const ResolvedBinding& rb : resolved) {
    const auto it = slocs.find(*rb.name);
    if (it == slocs.end()) continue;
    const auto& sl = it->second;
    if (sl.sampler >= 0) {
      glActiveTexture(GL_TEXTURE0 + unit);
      glBindTexture(rb.tgt, rb.tex);
      glUniform1i(sl.sampler, unit);
      ++unit;
    }
    if (rb.w && rb.h) {
      if (sl.img_size >= 0)
        glUniform2f(sl.img_size, (float)rb.w, (float)rb.h);
      if (sl.img_rect >= 0)
        glUniform4f(sl.img_rect, 0.f, 0.f, (float)rb.w, (float)rb.h);
      if (sl.flip >= 0) glUniform1i(sl.flip, 0);
    }
  }

  glBindVertexArray(impl_->quad_vao);
  glBindBuffer(GL_ARRAY_BUFFER, impl_->quad_vbo);
  const GLuint loc =
      program.impl_->pos_loc >= 0 ? (GLuint)program.impl_->pos_loc : 0u;
  glEnableVertexAttribArray(loc);
  glVertexAttribPointer(loc, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
  glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
  glDisableVertexAttribArray(loc);
  glBindVertexArray(0);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);

  if (const GLenum glErr = glGetError(); glErr != GL_NO_ERROR) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "GLES draw error 0x%x", (unsigned)glErr);
    report_runtime_error("angle", buf);
  }

  for (SharedImage* in_img : acquired_inputs) in_img->end_angle(*this, false);
  if (shared_target) {
    shared_target->set_origin(SharedImageOrigin::BottomLeft);
    shared_target->end_angle(*this, true);
  }
  return true;
}

bool AngleHost::draw(
    const AngleProgram& program, SharedImage& target,
    const std::vector<AngleUniformValue>& uniforms,
    const std::vector<std::pair<std::string, SharedImage*>>& textures) {
  std::vector<AngleSamplerBinding> bindings;
  bindings.reserve(textures.size());
  for (const auto& [name, img] : textures) {
    AngleSamplerBinding b;
    b.name = name;
    b.shared = img;
    bindings.push_back(std::move(b));
  }
  return draw_pass(program, &target, nullptr, uniforms, bindings);
}

}  // namespace motolii

#else

namespace motolii {

struct AngleHost::Impl {};
struct AngleRenderTarget::Impl {};
struct AngleTexture::Impl {};
struct AngleProgram::Impl {};

AngleRenderTarget::AngleRenderTarget(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleRenderTarget::~AngleRenderTarget() = default;
uint32_t AngleRenderTarget::width() const { return 0; }
uint32_t AngleRenderTarget::height() const { return 0; }
bool AngleRenderTarget::is_float() const { return false; }
void AngleRenderTarget::clear() {}

AngleTexture::AngleTexture(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleTexture::~AngleTexture() = default;
uint32_t AngleTexture::width() const { return 0; }
uint32_t AngleTexture::height() const { return 0; }
bool AngleTexture::upload_rgba8(uint32_t, uint32_t, const uint8_t*) {
  return false;
}

AngleProgram::AngleProgram(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleProgram::~AngleProgram() = default;
const std::vector<AngleUniformInfo>& AngleProgram::uniforms() const {
  static const std::vector<AngleUniformInfo> kEmpty;
  return kEmpty;
}

AngleHost::AngleHost(std::shared_ptr<Impl> impl) : impl_(std::move(impl)) {}
AngleHost::~AngleHost() = default;
bool AngleHost::has_shared_event_sync() const { return false; }

std::shared_ptr<AngleHost> AngleHost::create(std::string* error) {
  if (error) *error = "Google ANGLE is not enabled in this build";
  return nullptr;
}
std::unique_ptr<AngleRenderTarget> AngleHost::create_render_target(
    uint32_t, uint32_t, bool, std::string* error) {
  if (error) *error = "Google ANGLE is not enabled in this build";
  return nullptr;
}
std::unique_ptr<AngleTexture> AngleHost::create_texture(std::string* error) {
  if (error) *error = "Google ANGLE is not enabled in this build";
  return nullptr;
}
std::unique_ptr<AngleProgram> AngleHost::compile_program(const char*,
                                                         const char*,
                                                         std::string* error) {
  if (error) *error = "Google ANGLE is not enabled in this build";
  return nullptr;
}
std::unique_ptr<AngleProgram> AngleHost::compile_fragment(const char*,
                                                          std::string* error) {
  if (error) *error = "Google ANGLE is not enabled in this build";
  return nullptr;
}
bool AngleHost::draw(
    const AngleProgram&, SharedImage&,
    const std::vector<AngleUniformValue>&,
    const std::vector<std::pair<std::string, SharedImage*>>&) {
  return false;
}
bool AngleHost::draw_pass(const AngleProgram&, SharedImage*,
                          AngleRenderTarget*,
                          const std::vector<AngleUniformValue>&,
                          const std::vector<AngleSamplerBinding>&) {
  return false;
}
const AngleProgram* AngleHost::passthrough_program() { return nullptr; }
bool AngleHost::attach_iosurface(void*, uint32_t, uint32_t, bool, uint32_t*,
                                 uint32_t*, uint32_t*, std::function<void()>*) {
  return false;
}
bool AngleHost::wait_mtl_shared_event(void*, uint64_t) { return false; }
bool AngleHost::signal_mtl_shared_event(void**, uint64_t*) { return false; }

}  // namespace motolii

#endif
