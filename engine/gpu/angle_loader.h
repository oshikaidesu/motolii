#ifndef MOTOLII_GPU_ANGLE_LOADER_H_
#define MOTOLII_GPU_ANGLE_LOADER_H_

// Loads Google ANGLE's libEGL.dylib and libGLESv2.dylib with RTLD_LOCAL so
// ANGLE's GLES symbols (e.g. glGetString) never collide in the process-global
// namespace with macOS OpenGL.framework used by GStreamer / system frameworks.

#define EGL_EGL_PROTOTYPES 0
#define GL_GLES_PROTOTYPES 0
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <GLES2/gl2ext_angle.h>

#include <dlfcn.h>

#include <mutex>
#include <string>

namespace motolii::angle_dyn {

#define MOTOLII_ANGLE_EGL_FUNCS(X)                                             \
  X(PFNEGLBINDTEXIMAGEPROC, eglBindTexImage)                                   \
  X(PFNEGLCHOOSECONFIGPROC, eglChooseConfig)                                   \
  X(PFNEGLCREATECONTEXTPROC, eglCreateContext)                                 \
  X(PFNEGLCREATEPBUFFERFROMCLIENTBUFFERPROC, eglCreatePbufferFromClientBuffer) \
  X(PFNEGLCREATEPBUFFERSURFACEPROC, eglCreatePbufferSurface)                   \
  X(PFNEGLCREATESYNCPROC, eglCreateSync)                                       \
  X(PFNEGLDESTROYCONTEXTPROC, eglDestroyContext)                               \
  X(PFNEGLDESTROYSURFACEPROC, eglDestroySurface)                               \
  X(PFNEGLDESTROYSYNCPROC, eglDestroySync)                                     \
  X(PFNEGLGETCONFIGATTRIBPROC, eglGetConfigAttrib)                             \
  X(PFNEGLGETPLATFORMDISPLAYPROC, eglGetPlatformDisplay)                       \
  X(PFNEGLGETPROCADDRESSPROC, eglGetProcAddress)                               \
  X(PFNEGLINITIALIZEPROC, eglInitialize)                                       \
  X(PFNEGLMAKECURRENTPROC, eglMakeCurrent)                                     \
  X(PFNEGLQUERYSTRINGPROC, eglQueryString)                                     \
  X(PFNEGLRELEASETEXIMAGEPROC, eglReleaseTexImage)                             \
  X(PFNEGLTERMINATEPROC, eglTerminate)                                         \
  X(PFNEGLWAITSYNCPROC, eglWaitSync)

#define MOTOLII_ANGLE_GL_FUNCS(X)                            \
  X(PFNGLACTIVETEXTUREPROC, glActiveTexture)                 \
  X(PFNGLATTACHSHADERPROC, glAttachShader)                   \
  X(PFNGLBINDATTRIBLOCATIONPROC, glBindAttribLocation)       \
  X(PFNGLBINDBUFFERPROC, glBindBuffer)                       \
  X(PFNGLBINDFRAMEBUFFERPROC, glBindFramebuffer)             \
  X(PFNGLBINDTEXTUREPROC, glBindTexture)                     \
  X(PFNGLBINDVERTEXARRAYPROC, glBindVertexArray)             \
  X(PFNGLBUFFERDATAPROC, glBufferData)                       \
  X(PFNGLCHECKFRAMEBUFFERSTATUSPROC, glCheckFramebufferStatus) \
  X(PFNGLCLEARPROC, glClear)                                 \
  X(PFNGLCLEARCOLORPROC, glClearColor)                       \
  X(PFNGLCOMPILESHADERPROC, glCompileShader)                 \
  X(PFNGLCREATEPROGRAMPROC, glCreateProgram)                 \
  X(PFNGLCREATESHADERPROC, glCreateShader)                   \
  X(PFNGLDELETEBUFFERSPROC, glDeleteBuffers)                 \
  X(PFNGLDELETEFRAMEBUFFERSPROC, glDeleteFramebuffers)       \
  X(PFNGLDELETEPROGRAMPROC, glDeleteProgram)                 \
  X(PFNGLDELETESHADERPROC, glDeleteShader)                   \
  X(PFNGLDELETETEXTURESPROC, glDeleteTextures)               \
  X(PFNGLDELETEVERTEXARRAYSPROC, glDeleteVertexArrays)       \
  X(PFNGLDISABLEPROC, glDisable)                             \
  X(PFNGLDISABLEVERTEXATTRIBARRAYPROC, glDisableVertexAttribArray) \
  X(PFNGLDRAWARRAYSPROC, glDrawArrays)                       \
  X(PFNGLENABLEVERTEXATTRIBARRAYPROC, glEnableVertexAttribArray) \
  X(PFNGLFINISHPROC, glFinish)                               \
  X(PFNGLFLUSHPROC, glFlush)                                 \
  X(PFNGLFRAMEBUFFERTEXTURE2DPROC, glFramebufferTexture2D)   \
  X(PFNGLGENBUFFERSPROC, glGenBuffers)                       \
  X(PFNGLGENFRAMEBUFFERSPROC, glGenFramebuffers)             \
  X(PFNGLGENTEXTURESPROC, glGenTextures)                     \
  X(PFNGLGENVERTEXARRAYSPROC, glGenVertexArrays)             \
  X(PFNGLGETACTIVEUNIFORMPROC, glGetActiveUniform)           \
  X(PFNGLGETATTRIBLOCATIONPROC, glGetAttribLocation)         \
  X(PFNGLGETERRORPROC, glGetError)                           \
  X(PFNGLGETPROGRAMINFOLOGPROC, glGetProgramInfoLog)         \
  X(PFNGLGETPROGRAMIVPROC, glGetProgramiv)                   \
  X(PFNGLGETSHADERINFOLOGPROC, glGetShaderInfoLog)           \
  X(PFNGLGETSHADERIVPROC, glGetShaderiv)                     \
  X(PFNGLGETUNIFORMLOCATIONPROC, glGetUniformLocation)       \
  X(PFNGLLINKPROGRAMPROC, glLinkProgram)                     \
  X(PFNGLPIXELSTOREIPROC, glPixelStorei)                     \
  X(PFNGLSHADERSOURCEPROC, glShaderSource)                   \
  X(PFNGLTEXIMAGE2DPROC, glTexImage2D)                       \
  X(PFNGLTEXPARAMETERIPROC, glTexParameteri)                 \
  X(PFNGLTEXSUBIMAGE2DPROC, glTexSubImage2D)                 \
  X(PFNGLUNIFORM1FPROC, glUniform1f)                         \
  X(PFNGLUNIFORM1IPROC, glUniform1i)                         \
  X(PFNGLUNIFORM2FPROC, glUniform2f)                         \
  X(PFNGLUNIFORM2FVPROC, glUniform2fv)                       \
  X(PFNGLUNIFORM3FVPROC, glUniform3fv)                       \
  X(PFNGLUNIFORM4FPROC, glUniform4f)                         \
  X(PFNGLUNIFORM4FVPROC, glUniform4fv)                       \
  X(PFNGLUSEPROGRAMPROC, glUseProgram)                       \
  X(PFNGLVERTEXATTRIBPOINTERPROC, glVertexAttribPointer)     \
  X(PFNGLVIEWPORTPROC, glViewport)

struct AngleTable {
#define DECL(type, name) type p_##name = nullptr;
  MOTOLII_ANGLE_EGL_FUNCS(DECL)
  MOTOLII_ANGLE_GL_FUNCS(DECL)
#undef DECL
  void* egl_lib = nullptr;
  void* gles_lib = nullptr;
  bool loaded = false;
};

inline AngleTable& table() {
  static AngleTable t;
  return t;
}

inline bool ensure_loaded(std::string* error = nullptr) {
  static std::mutex mu;
  std::lock_guard<std::mutex> lock(mu);
  AngleTable& t = table();
  if (t.loaded) return true;

  auto open_angle = [](const char* lib_name) -> void* {
    const std::string candidates[] = {
#ifdef MOTOLII_ANGLE_DIR
        std::string(MOTOLII_ANGLE_DIR) + "/" + lib_name,
#endif
        std::string(lib_name),
    };
    for (const auto& p : candidates) {
      if (void* h = dlopen(p.c_str(), RTLD_NOW | RTLD_LOCAL)) return h;
    }
    return nullptr;
  };

  t.gles_lib = open_angle("libGLESv2.dylib");
  t.egl_lib = open_angle("libEGL.dylib");
  if (!t.egl_lib || !t.gles_lib) {
    if (error) {
      const char* de = dlerror();
      *error = std::string("dlopen(ANGLE RTLD_LOCAL) failed: ") + (de ? de : "");
    }
    return false;
  }

#define LOAD_EGL(type, name)                                         \
  t.p_##name = reinterpret_cast<type>(dlsym(t.egl_lib, #name));      \
  if (!t.p_##name) {                                                 \
    if (error) *error = std::string("missing ANGLE symbol: ") + #name; \
    return false;                                                    \
  }
  MOTOLII_ANGLE_EGL_FUNCS(LOAD_EGL)
#undef LOAD_EGL

#define LOAD_GL(type, name)                                          \
  t.p_##name = reinterpret_cast<type>(dlsym(t.gles_lib, #name));     \
  if (!t.p_##name && t.p_eglGetProcAddress)                          \
    t.p_##name = reinterpret_cast<type>(t.p_eglGetProcAddress(#name)); \
  if (!t.p_##name) {                                                 \
    if (error) *error = std::string("missing ANGLE GL symbol: ") + #name; \
    return false;                                                    \
  }
  MOTOLII_ANGLE_GL_FUNCS(LOAD_GL)
#undef LOAD_GL

  t.loaded = true;
  return true;
}

}  // namespace motolii::angle_dyn

#define eglBindTexImage motolii::angle_dyn::table().p_eglBindTexImage
#define eglChooseConfig motolii::angle_dyn::table().p_eglChooseConfig
#define eglCreateContext motolii::angle_dyn::table().p_eglCreateContext
#define eglCreatePbufferFromClientBuffer motolii::angle_dyn::table().p_eglCreatePbufferFromClientBuffer
#define eglCreatePbufferSurface motolii::angle_dyn::table().p_eglCreatePbufferSurface
#define eglCreateSync motolii::angle_dyn::table().p_eglCreateSync
#define eglDestroyContext motolii::angle_dyn::table().p_eglDestroyContext
#define eglDestroySurface motolii::angle_dyn::table().p_eglDestroySurface
#define eglDestroySync motolii::angle_dyn::table().p_eglDestroySync
#define eglGetConfigAttrib motolii::angle_dyn::table().p_eglGetConfigAttrib
#define eglGetPlatformDisplay motolii::angle_dyn::table().p_eglGetPlatformDisplay
#define eglGetProcAddress motolii::angle_dyn::table().p_eglGetProcAddress
#define eglInitialize motolii::angle_dyn::table().p_eglInitialize
#define eglMakeCurrent motolii::angle_dyn::table().p_eglMakeCurrent
#define eglQueryString motolii::angle_dyn::table().p_eglQueryString
#define eglReleaseTexImage motolii::angle_dyn::table().p_eglReleaseTexImage
#define eglTerminate motolii::angle_dyn::table().p_eglTerminate
#define eglWaitSync motolii::angle_dyn::table().p_eglWaitSync
#define glActiveTexture motolii::angle_dyn::table().p_glActiveTexture
#define glAttachShader motolii::angle_dyn::table().p_glAttachShader
#define glBindAttribLocation motolii::angle_dyn::table().p_glBindAttribLocation
#define glBindBuffer motolii::angle_dyn::table().p_glBindBuffer
#define glBindFramebuffer motolii::angle_dyn::table().p_glBindFramebuffer
#define glBindTexture motolii::angle_dyn::table().p_glBindTexture
#define glBindVertexArray motolii::angle_dyn::table().p_glBindVertexArray
#define glBufferData motolii::angle_dyn::table().p_glBufferData
#define glCheckFramebufferStatus motolii::angle_dyn::table().p_glCheckFramebufferStatus
#define glClear motolii::angle_dyn::table().p_glClear
#define glClearColor motolii::angle_dyn::table().p_glClearColor
#define glCompileShader motolii::angle_dyn::table().p_glCompileShader
#define glCreateProgram motolii::angle_dyn::table().p_glCreateProgram
#define glCreateShader motolii::angle_dyn::table().p_glCreateShader
#define glDeleteBuffers motolii::angle_dyn::table().p_glDeleteBuffers
#define glDeleteFramebuffers motolii::angle_dyn::table().p_glDeleteFramebuffers
#define glDeleteProgram motolii::angle_dyn::table().p_glDeleteProgram
#define glDeleteShader motolii::angle_dyn::table().p_glDeleteShader
#define glDeleteTextures motolii::angle_dyn::table().p_glDeleteTextures
#define glDeleteVertexArrays motolii::angle_dyn::table().p_glDeleteVertexArrays
#define glDisable motolii::angle_dyn::table().p_glDisable
#define glDisableVertexAttribArray motolii::angle_dyn::table().p_glDisableVertexAttribArray
#define glDrawArrays motolii::angle_dyn::table().p_glDrawArrays
#define glEnableVertexAttribArray motolii::angle_dyn::table().p_glEnableVertexAttribArray
#define glFinish motolii::angle_dyn::table().p_glFinish
#define glFlush motolii::angle_dyn::table().p_glFlush
#define glFramebufferTexture2D motolii::angle_dyn::table().p_glFramebufferTexture2D
#define glGenBuffers motolii::angle_dyn::table().p_glGenBuffers
#define glGenFramebuffers motolii::angle_dyn::table().p_glGenFramebuffers
#define glGenTextures motolii::angle_dyn::table().p_glGenTextures
#define glGenVertexArrays motolii::angle_dyn::table().p_glGenVertexArrays
#define glGetActiveUniform motolii::angle_dyn::table().p_glGetActiveUniform
#define glGetAttribLocation motolii::angle_dyn::table().p_glGetAttribLocation
#define glGetError motolii::angle_dyn::table().p_glGetError
#define glGetProgramInfoLog motolii::angle_dyn::table().p_glGetProgramInfoLog
#define glGetProgramiv motolii::angle_dyn::table().p_glGetProgramiv
#define glGetShaderInfoLog motolii::angle_dyn::table().p_glGetShaderInfoLog
#define glGetShaderiv motolii::angle_dyn::table().p_glGetShaderiv
#define glGetUniformLocation motolii::angle_dyn::table().p_glGetUniformLocation
#define glLinkProgram motolii::angle_dyn::table().p_glLinkProgram
#define glPixelStorei motolii::angle_dyn::table().p_glPixelStorei
#define glShaderSource motolii::angle_dyn::table().p_glShaderSource
#define glTexImage2D motolii::angle_dyn::table().p_glTexImage2D
#define glTexParameteri motolii::angle_dyn::table().p_glTexParameteri
#define glTexSubImage2D motolii::angle_dyn::table().p_glTexSubImage2D
#define glUniform1f motolii::angle_dyn::table().p_glUniform1f
#define glUniform1i motolii::angle_dyn::table().p_glUniform1i
#define glUniform2f motolii::angle_dyn::table().p_glUniform2f
#define glUniform2fv motolii::angle_dyn::table().p_glUniform2fv
#define glUniform3fv motolii::angle_dyn::table().p_glUniform3fv
#define glUniform4f motolii::angle_dyn::table().p_glUniform4f
#define glUniform4fv motolii::angle_dyn::table().p_glUniform4fv
#define glUseProgram motolii::angle_dyn::table().p_glUseProgram
#define glVertexAttribPointer motolii::angle_dyn::table().p_glVertexAttribPointer
#define glViewport motolii::angle_dyn::table().p_glViewport

#endif  // MOTOLII_GPU_ANGLE_LOADER_H_
