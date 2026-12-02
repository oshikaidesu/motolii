// Implements AngleHost: native Google ANGLE (OpenGL ES 3.0 on Metal) with
// EGL_ANGLE_iosurface_client_buffer zero-copy sharing into Google Dawn.
#include "gpu/angle_host.h"

#if defined(__APPLE__) && defined(MOTOLII_HAS_ANGLE)

#include <CoreFoundation/CoreFoundation.h>
#include <CoreVideo/CoreVideo.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <GLES2/gl2ext_angle.h>
#include <IOSurface/IOSurface.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <string>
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

bool is_es300_source(const char* src) {
  if (!src) return false;
  while (*src == ' ' || *src == '\t' || *src == '\r' || *src == '\n') ++src;
  return std::strncmp(src, "#version 300", 12) == 0;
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
    if (error) *error = log.empty() ? "GLSL shader compile failed" : log;
    glDeleteShader(s);
    return 0;
  }
  return s;
}

IOSurfaceRef create_bgra_iosurface(uint32_t w, uint32_t h) {
  const uint32_t bpp = 4;
  const uint32_t bpr = (w * bpp + 15u) & ~15u;
  const uint32_t alloc = bpr * h;
  const uint32_t fmt = kCVPixelFormatType_32BGRA;

  CFStringRef keys[6] = {
      kIOSurfaceWidth,           kIOSurfaceHeight,
      kIOSurfaceBytesPerElement, kIOSurfaceBytesPerRow,
      kIOSurfaceAllocSize,       kIOSurfacePixelFormat,
  };
  int32_t vals[6] = {(int32_t)w, (int32_t)h,   (int32_t)bpp,
                     (int32_t)bpr, (int32_t)alloc, (int32_t)fmt};
  CFNumberRef nums[6];
  for (int i = 0; i < 6; ++i)
    nums[i] = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &vals[i]);
  CFDictionaryRef dict = CFDictionaryCreate(
      kCFAllocatorDefault, reinterpret_cast<const void**>(keys),
      reinterpret_cast<const void**>(nums), 6, &kCFTypeDictionaryKeyCallBacks,
      &kCFTypeDictionaryValueCallBacks);
  for (int i = 0; i < 6; ++i) CFRelease(nums[i]);
  IOSurfaceRef surf = IOSurfaceCreate(dict);
  CFRelease(dict);
  return surf;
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

  bool make_current() const {
    return eglMakeCurrent(display, dummy_surface, dummy_surface, context) ==
           EGL_TRUE;
  }

  ~Impl() {
    if (display != EGL_NO_DISPLAY) {
      if (context != EGL_NO_CONTEXT) {
        make_current();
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

struct AngleSharedSurface::Impl {
  std::shared_ptr<AngleHost::Impl> host;
  uint32_t width = 0;
  uint32_t height = 0;
  IOSurfaceRef iosurface = nullptr;
  EGLSurface egl_pbuffer = EGL_NO_SURFACE;
  GLuint gl_tex = 0;
  GLuint gl_fbo = 0;
  WGPUSharedTextureMemory dawn_mem = nullptr;
  WGPUTexture dawn_tex = nullptr;
  mutable bool dawn_in_access = false;

  ~Impl() {
    if (dawn_in_access && dawn_mem && dawn_tex) {
      WGPUSharedTextureMemoryEndAccessState ended{};
      wgpuSharedTextureMemoryEndAccess(dawn_mem, dawn_tex, &ended);
      wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
      dawn_in_access = false;
    }
    if (dawn_tex) wgpuTextureRelease(dawn_tex);
    if (dawn_mem) wgpuSharedTextureMemoryRelease(dawn_mem);
    if (host && host->display != EGL_NO_DISPLAY) {
      host->make_current();
      if (gl_fbo) glDeleteFramebuffers(1, &gl_fbo);
      if (egl_pbuffer != EGL_NO_SURFACE) {
        eglReleaseTexImage(host->display, egl_pbuffer, EGL_BACK_BUFFER);
        eglDestroySurface(host->display, egl_pbuffer);
      }
      if (gl_tex) glDeleteTextures(1, &gl_tex);
    }
    if (iosurface) CFRelease(iosurface);
  }
};

AngleSharedSurface::AngleSharedSurface(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleSharedSurface::~AngleSharedSurface() = default;

uint32_t AngleSharedSurface::width() const { return impl_ ? impl_->width : 0; }
uint32_t AngleSharedSurface::height() const {
  return impl_ ? impl_->height : 0;
}
WGPUTexture AngleSharedSurface::dawn_texture() const {
  return impl_ ? impl_->dawn_tex : nullptr;
}
void* AngleSharedSurface::native_surface() const {
  return impl_ ? static_cast<void*>(impl_->iosurface) : nullptr;
}

bool AngleSharedSurface::begin_dawn_read() const {
  if (!impl_ || !impl_->dawn_mem || !impl_->dawn_tex) return false;
  if (impl_->dawn_in_access) return true;
  WGPUSharedTextureMemoryBeginAccessDescriptor desc{};
  desc.concurrentRead = false;
  desc.initialized = true;
  if (wgpuSharedTextureMemoryBeginAccess(impl_->dawn_mem, impl_->dawn_tex,
                                         &desc) != WGPUStatus_Success) {
    return false;
  }
  impl_->dawn_in_access = true;
  return true;
}

void AngleSharedSurface::end_dawn_read() const {
  if (!impl_ || !impl_->dawn_in_access || !impl_->dawn_mem || !impl_->dawn_tex)
    return;
  WGPUSharedTextureMemoryEndAccessState ended{};
  wgpuSharedTextureMemoryEndAccess(impl_->dawn_mem, impl_->dawn_tex, &ended);
  wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
  impl_->dawn_in_access = false;
}

struct AngleProgram::Impl {
  std::shared_ptr<AngleHost::Impl> host;
  GLuint program = 0;
  GLint pos_loc = -1;
  std::vector<AngleUniformInfo> uniforms;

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

std::shared_ptr<AngleHost> AngleHost::create(std::string* error) {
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

  static constexpr float kTri[6] = {-1.f, -1.f, 3.f, -1.f, -1.f, 3.f};
  glGenVertexArrays(1, &impl->quad_vao);
  glBindVertexArray(impl->quad_vao);
  glGenBuffers(1, &impl->quad_vbo);
  glBindBuffer(GL_ARRAY_BUFFER, impl->quad_vbo);
  glBufferData(GL_ARRAY_BUFFER, sizeof(kTri), kTri, GL_STATIC_DRAW);
  glBindVertexArray(0);

  return std::shared_ptr<AngleHost>(new AngleHost(std::move(impl)));
}

std::unique_ptr<AngleSharedSurface> AngleHost::create_shared_surface(
    const DawnHost& dawn, uint32_t w, uint32_t h, std::string* error) {
  if (!impl_ || !dawn.device() || !w || !h) {
    if (error) *error = "invalid arguments to create_shared_surface";
    return nullptr;
  }
  if (!impl_->make_current()) {
    if (error) *error = "eglMakeCurrent failed";
    return nullptr;
  }

  auto s = std::make_unique<AngleSharedSurface::Impl>();
  s->host = impl_;
  s->width = w;
  s->height = h;
  s->iosurface = create_bgra_iosurface(w, h);
  if (!s->iosurface) {
    if (error) *error = "IOSurfaceCreate failed";
    return nullptr;
  }

  // Bind the IOSurface as a zero-copy EGL pbuffer texture in ANGLE.
  const EGLint pbuf_attrs[] = {
      EGL_WIDTH, (EGLint)w,
      EGL_HEIGHT, (EGLint)h,
      EGL_IOSURFACE_PLANE_ANGLE, 0,
      EGL_TEXTURE_TARGET, impl_->io_tex_target,
      EGL_TEXTURE_INTERNAL_FORMAT_ANGLE, GL_BGRA_EXT,
      EGL_TEXTURE_FORMAT, EGL_TEXTURE_RGBA,
      EGL_TEXTURE_TYPE_ANGLE, GL_UNSIGNED_BYTE,
      EGL_IOSURFACE_USAGE_HINT_ANGLE,
      EGL_IOSURFACE_READ_HINT_ANGLE | EGL_IOSURFACE_WRITE_HINT_ANGLE,
      EGL_NONE,
  };
  s->egl_pbuffer = eglCreatePbufferFromClientBuffer(
      impl_->display, EGL_IOSURFACE_ANGLE, s->iosurface, impl_->config,
      pbuf_attrs);
  if (s->egl_pbuffer == EGL_NO_SURFACE) {
    if (error) *error = "eglCreatePbufferFromClientBuffer(IOSurface) failed";
    return nullptr;
  }

  glGenTextures(1, &s->gl_tex);
  glBindTexture(impl_->gl_tex_target, s->gl_tex);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(impl_->gl_tex_target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  if (eglBindTexImage(impl_->display, s->egl_pbuffer, EGL_BACK_BUFFER) !=
      EGL_TRUE) {
    if (error) *error = "eglBindTexImage(IOSurface) failed";
    return nullptr;
  }

  glGenFramebuffers(1, &s->gl_fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, s->gl_fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         impl_->gl_tex_target, s->gl_tex, 0);
  const GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  if (status != GL_FRAMEBUFFER_COMPLETE) {
    if (error) *error = "ANGLE FBO over IOSurface is incomplete";
    return nullptr;
  }

  // Import the exact same IOSurface zero-copy into Google Dawn.
  WGPUSharedTextureMemoryIOSurfaceDescriptor io_desc{};
  io_desc.chain.sType = WGPUSType_SharedTextureMemoryIOSurfaceDescriptor;
  io_desc.ioSurface = s->iosurface;
  WGPUSharedTextureMemoryDescriptor mem_desc{};
  mem_desc.nextInChain = &io_desc.chain;
  s->dawn_mem = wgpuDeviceImportSharedTextureMemory(dawn.device(), &mem_desc);
  if (!s->dawn_mem) {
    if (error) *error = "wgpuDeviceImportSharedTextureMemory(IOSurface) failed";
    return nullptr;
  }

  WGPUTextureDescriptor td{};
  td.label = {"angle_dawn_shared_iosurface", WGPU_STRLEN};
  td.usage = WGPUTextureUsage_TextureBinding |
             WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc |
             WGPUTextureUsage_CopyDst;
  td.dimension = WGPUTextureDimension_2D;
  td.size = {w, h, 1};
  td.format = WGPUTextureFormat_BGRA8Unorm;
  td.mipLevelCount = 1;
  td.sampleCount = 1;
  s->dawn_tex = wgpuSharedTextureMemoryCreateTexture(s->dawn_mem, &td);
  if (!s->dawn_tex) {
    if (error) *error = "wgpuSharedTextureMemoryCreateTexture failed";
    return nullptr;
  }

  return std::unique_ptr<AngleSharedSurface>(
      new AngleSharedSurface(std::move(s)));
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
  const char* vs_src =
      (vertex_glsl && *vertex_glsl) ? vertex_glsl : (es3 ? kVsEs300 : kVsEs100);
  GLuint vs = compile_shader(GL_VERTEX_SHADER, vs_src, error);
  if (!vs) return nullptr;
  GLuint fs = compile_shader(GL_FRAGMENT_SHADER, fragment_glsl, error);
  if (!fs) {
    glDeleteShader(vs);
    return nullptr;
  }

  GLuint prog = glCreateProgram();
  glAttachShader(prog, vs);
  glAttachShader(prog, fs);
  glBindAttribLocation(prog, 0, "a_pos");
  glLinkProgram(prog);
  glDeleteShader(vs);
  glDeleteShader(fs);

  GLint linked = 0;
  glGetProgramiv(prog, GL_LINK_STATUS, &linked);
  if (!linked) {
    GLint len = 0;
    glGetProgramiv(prog, GL_INFO_LOG_LENGTH, &len);
    std::string log((size_t)std::max(1, len), '\0');
    glGetProgramInfoLog(prog, (GLsizei)log.size(), nullptr, log.data());
    while (!log.empty() && log.back() == '\0') log.pop_back();
    if (error) *error = log.empty() ? "GLSL program link failed" : log;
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
    p->uniforms.push_back(std::move(info));
  }

  return std::unique_ptr<AngleProgram>(new AngleProgram(std::move(p)));
}

std::unique_ptr<AngleProgram> AngleHost::compile_fragment(
    const char* fragment_glsl, std::string* error) {
  return compile_program(nullptr, fragment_glsl, error);
}

bool AngleHost::draw(
    const AngleProgram& program, AngleSharedSurface& target,
    const std::vector<AngleUniformValue>& uniforms,
    const std::vector<std::pair<std::string, AngleSharedSurface*>>& textures) {
  if (!impl_ || !program.impl_ || !target.impl_) return false;
  if (!impl_->make_current()) return false;

  // Ensure Dawn is not holding shared-memory access while ANGLE writes.
  target.end_dawn_read();

  glBindFramebuffer(GL_FRAMEBUFFER, target.impl_->gl_fbo);
  glViewport(0, 0, (GLsizei)target.impl_->width, (GLsizei)target.impl_->height);
  glDisable(GL_DEPTH_TEST);
  glDisable(GL_BLEND);
  glClearColor(0.f, 0.f, 0.f, 0.f);
  glClear(GL_COLOR_BUFFER_BIT);

  glUseProgram(program.impl_->program);
  for (const AngleUniformValue& u : uniforms) {
    const GLint loc =
        glGetUniformLocation(program.impl_->program, u.name.c_str());
    if (loc < 0) continue;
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

  int unit = 0;
  for (const auto& [uname, surf] : textures) {
    if (!surf || !surf->impl_) continue;
    const GLint loc =
        glGetUniformLocation(program.impl_->program, uname.c_str());
    if (loc < 0) continue;
    glActiveTexture(GL_TEXTURE0 + unit);
    glBindTexture(impl_->gl_tex_target, surf->impl_->gl_tex);
    glUniform1i(loc, unit);
    ++unit;
  }

  glBindVertexArray(impl_->quad_vao);
  glBindBuffer(GL_ARRAY_BUFFER, impl_->quad_vbo);
  const GLuint loc = program.impl_->pos_loc >= 0 ? (GLuint)program.impl_->pos_loc : 0u;
  glEnableVertexAttribArray(loc);
  glVertexAttribPointer(loc, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
  glDrawArrays(GL_TRIANGLES, 0, 3);
  glDisableVertexAttribArray(loc);
  glBindVertexArray(0);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);

  // Flush Metal commands so Dawn sees completed IOSurface contents immediately.
  glFinish();
  return true;
}

}  // namespace motolii

#else

namespace motolii {

struct AngleHost::Impl {};
struct AngleSharedSurface::Impl {};
struct AngleProgram::Impl {};

AngleSharedSurface::AngleSharedSurface(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleSharedSurface::~AngleSharedSurface() = default;
uint32_t AngleSharedSurface::width() const { return 0; }
uint32_t AngleSharedSurface::height() const { return 0; }
WGPUTexture AngleSharedSurface::dawn_texture() const { return nullptr; }
void* AngleSharedSurface::native_surface() const { return nullptr; }
bool AngleSharedSurface::begin_dawn_read() const { return false; }
void AngleSharedSurface::end_dawn_read() const {}

AngleProgram::AngleProgram(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
AngleProgram::~AngleProgram() = default;
const std::vector<AngleUniformInfo>& AngleProgram::uniforms() const {
  static const std::vector<AngleUniformInfo> kEmpty;
  return kEmpty;
}

AngleHost::AngleHost(std::shared_ptr<Impl> impl) : impl_(std::move(impl)) {}
AngleHost::~AngleHost() = default;

std::shared_ptr<AngleHost> AngleHost::create(std::string* error) {
  if (error) *error = "Google ANGLE is not enabled in this build";
  return nullptr;
}
std::unique_ptr<AngleSharedSurface> AngleHost::create_shared_surface(
    const DawnHost&, uint32_t, uint32_t, std::string* error) {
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
    const AngleProgram&, AngleSharedSurface&,
    const std::vector<AngleUniformValue>&,
    const std::vector<std::pair<std::string, AngleSharedSurface*>>&) {
  return false;
}

}  // namespace motolii

#endif
