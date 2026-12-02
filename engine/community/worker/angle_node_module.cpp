// Google ANGLE (OpenGL ES 3.0 / WebGL 2.0 + WebGL 1.0) Node.js N-API native addon (angle.node)
// with Motolii zero-copy macOS IOSurface default-FBO support (EGL_ANGLE_iosurface_client_buffer).
// Runs unmodified GLSL ES 1.00 / 3.00 directly on ANGLE (Metal on macOS, D3D11 on Windows).

#ifndef NAPI_DISABLE_CPP_EXCEPTIONS
#define NAPI_DISABLE_CPP_EXCEPTIONS
#endif

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurface.h>
#endif

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <GLES2/gl2ext_angle.h>
#include <napi.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace {

// ---- WebGL-specific enum constants (not part of core GLES3 headers) ----
constexpr uint32_t kUnpackFlipYWebGL = 0x9240;
constexpr uint32_t kUnpackPremultiplyAlphaWebGL = 0x9241;
constexpr uint32_t kContextLostWebGL = 0x9242;
constexpr uint32_t kUnpackColorspaceConversionWebGL = 0x9243;
constexpr uint32_t kBrowserDefaultWebGL = 0x9244;
constexpr uint32_t kUnmaskedVendorWebGL = 0x9245;
constexpr uint32_t kUnmaskedRendererWebGL = 0x9246;
constexpr uint32_t kHalfFloatOes = 0x8D61;
constexpr uint32_t kTextureMaxAnisotropyExt = 0x84FE;
constexpr uint32_t kMaxTextureMaxAnisotropyExt = 0x84FF;
constexpr uint32_t kSrgbExt = 0x8C40;
constexpr uint32_t kSrgbAlphaExt = 0x8C42;
constexpr uint32_t kSrgb8Alpha8Ext = 0x8C43;
constexpr uint32_t kFramebufferAttachmentColorEncodingExt = 0x8210;
constexpr uint32_t kFramebufferAttachmentComponentTypeExt = 0x8211;
constexpr uint32_t kUnsignedNormalizedExt = 0x8C17;
constexpr uint32_t kFragmentShaderDerivativeHintOes = 0x8B8B;

// ---- Distinct N-API type tags for WebGL object handles ----
constexpr napi_type_tag kBufferTag = {0x4a12c8e0f1034d11ull, 0x91e7b02c54a60811ull};
constexpr napi_type_tag kShaderTag = {0x4a12c8e0f1034d12ull, 0x91e7b02c54a60812ull};
constexpr napi_type_tag kProgramTag = {0x4a12c8e0f1034d13ull, 0x91e7b02c54a60813ull};
constexpr napi_type_tag kTextureTag = {0x4a12c8e0f1034d14ull, 0x91e7b02c54a60814ull};
constexpr napi_type_tag kFramebufferTag = {0x4a12c8e0f1034d15ull, 0x91e7b02c54a60815ull};
constexpr napi_type_tag kRenderbufferTag = {0x4a12c8e0f1034d16ull, 0x91e7b02c54a60816ull};
constexpr napi_type_tag kVertexArrayTag = {0x4a12c8e0f1034d17ull, 0x91e7b02c54a60817ull};
constexpr napi_type_tag kUniformLocationTag = {0x4a12c8e0f1034d18ull, 0x91e7b02c54a60818ull};

struct GlHandle {
  GLuint id = 0;
};

struct UniformLocHandle {
  GLint loc = -1;
};

Napi::Value WrapGlHandle(Napi::Env env, const napi_type_tag& tag, GLuint id) {
  if (id == 0) return env.Null();
  Napi::Object obj = Napi::Object::New(env);
  auto* h = new GlHandle{id};
  napi_status st = napi_wrap(
      env, obj, h,
      [](napi_env, void* data, void*) { delete static_cast<GlHandle*>(data); },
      nullptr, nullptr);
  if (st != napi_ok) {
    delete h;
    return env.Null();
  }
  napi_type_tag_object(env, obj, &tag);
  return obj;
}

GlHandle* UnwrapGlHandlePtr(Napi::Env env, Napi::Value val,
                            const napi_type_tag& tag) {
  if (!val.IsObject()) return nullptr;
  bool match = false;
  if (napi_check_object_type_tag(env, val, &tag, &match) != napi_ok || !match)
    return nullptr;
  void* raw = nullptr;
  if (napi_unwrap(env, val, &raw) != napi_ok) return nullptr;
  return static_cast<GlHandle*>(raw);
}

bool UnwrapGlHandle(Napi::Env env, Napi::Value val, const napi_type_tag& tag,
                    GLuint* out_id, bool allow_null = true) {
  if (val.IsNull() || val.IsUndefined()) {
    if (!allow_null) return false;
    *out_id = 0;
    return true;
  }
  if (allow_null && val.IsNumber() && val.As<Napi::Number>().Int32Value() == 0) {
    *out_id = 0;
    return true;
  }
  GlHandle* h = UnwrapGlHandlePtr(env, val, tag);
  if (!h) return false;
  *out_id = h->id;
  return true;
}

Napi::Value WrapUniformLocation(Napi::Env env, GLint loc) {
  if (loc < 0) return env.Null();
  Napi::Object obj = Napi::Object::New(env);
  auto* h = new UniformLocHandle{loc};
  napi_status st = napi_wrap(
      env, obj, h,
      [](napi_env, void* data, void*) {
        delete static_cast<UniformLocHandle*>(data);
      },
      nullptr, nullptr);
  if (st != napi_ok) {
    delete h;
    return env.Null();
  }
  napi_type_tag_object(env, obj, &kUniformLocationTag);
  return obj;
}

bool UnwrapUniformLocation(Napi::Env env, Napi::Value val, GLint* out_loc) {
  if (val.IsNull() || val.IsUndefined()) {
    *out_loc = -1;
    return false;
  }
  if (val.IsNumber()) {
    *out_loc = val.As<Napi::Number>().Int32Value();
    return *out_loc >= 0;
  }
  if (!val.IsObject()) {
    *out_loc = -1;
    return false;
  }
  bool match = false;
  if (napi_check_object_type_tag(env, val, &kUniformLocationTag, &match) !=
          napi_ok ||
      !match) {
    *out_loc = -1;
    return false;
  }
  void* raw = nullptr;
  if (napi_unwrap(env, val, &raw) != napi_ok || !raw) {
    *out_loc = -1;
    return false;
  }
  *out_loc = static_cast<UniformLocHandle*>(raw)->loc;
  return *out_loc >= 0;
}

// ---- TypedArray / ArrayBuffer / JS Array extraction helpers ----

struct BufferSlice {
  uint8_t* data = nullptr;
  size_t byte_length = 0;
  size_t element_size = 1;
};

bool ExtractBufferView(Napi::Value val, BufferSlice* out) {
  if (val.IsTypedArray()) {
    Napi::TypedArray ta = val.As<Napi::TypedArray>();
    out->data = static_cast<uint8_t*>(ta.ArrayBuffer().Data()) + ta.ByteOffset();
    out->byte_length = ta.ByteLength();
    out->element_size = ta.ElementSize();
    return true;
  }
  if (val.IsDataView()) {
    Napi::DataView dv = val.As<Napi::DataView>();
    out->data = static_cast<uint8_t*>(dv.ArrayBuffer().Data()) + dv.ByteOffset();
    out->byte_length = dv.ByteLength();
    out->element_size = 1;
    return true;
  }
  if (val.IsArrayBuffer()) {
    Napi::ArrayBuffer ab = val.As<Napi::ArrayBuffer>();
    out->data = static_cast<uint8_t*>(ab.Data());
    out->byte_length = ab.ByteLength();
    out->element_size = 1;
    return true;
  }
  return false;
}

bool ApplyOptionalRange(const Napi::CallbackInfo& info, size_t offset_idx,
                        size_t length_idx, BufferSlice* slice) {
  if (info.Length() > offset_idx && info[offset_idx].IsNumber()) {
    const int64_t elem_off = info[offset_idx].As<Napi::Number>().Int64Value();
    if (elem_off < 0) return false;
    const size_t byte_off = static_cast<size_t>(elem_off) * slice->element_size;
    if (byte_off > slice->byte_length) return false;
    slice->data += byte_off;
    slice->byte_length -= byte_off;
  }
  if (info.Length() > length_idx && info[length_idx].IsNumber()) {
    const int64_t elem_len = info[length_idx].As<Napi::Number>().Int64Value();
    if (elem_len < 0) return false;
    if (elem_len > 0) {
      const size_t req_bytes =
          static_cast<size_t>(elem_len) * slice->element_size;
      if (req_bytes > slice->byte_length) return false;
      slice->byte_length = req_bytes;
    }
  }
  return true;
}

// Reads float sequence from Float32Array (zero-copy when possible) or JS Array / TypedArray.
bool ExtractFloatSequence(const Napi::CallbackInfo& info, size_t val_idx,
                          size_t offset_idx, size_t length_idx,
                          const float** out_ptr, size_t* out_count,
                          std::vector<float>* scratch) {
  if (info.Length() <= val_idx) return false;
  Napi::Value val = info[val_idx];
  size_t elem_off = 0;
  size_t elem_len = 0;
  if (info.Length() > offset_idx && info[offset_idx].IsNumber()) {
    const int64_t o = info[offset_idx].As<Napi::Number>().Int64Value();
    if (o < 0) return false;
    elem_off = static_cast<size_t>(o);
  }
  if (info.Length() > length_idx && info[length_idx].IsNumber()) {
    const int64_t l = info[length_idx].As<Napi::Number>().Int64Value();
    if (l < 0) return false;
    elem_len = static_cast<size_t>(l);
  }

  if (val.IsTypedArray()) {
    Napi::TypedArray ta = val.As<Napi::TypedArray>();
    if (ta.TypedArrayType() == napi_float32_array) {
      Napi::Float32Array f32 = val.As<Napi::Float32Array>();
      const size_t total = f32.ElementLength();
      if (elem_off > total) return false;
      const size_t avail = total - elem_off;
      const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
      *out_ptr = f32.Data() + elem_off;
      *out_count = count;
      return true;
    }
  }
  if (val.IsArray()) {
    Napi::Array arr = val.As<Napi::Array>();
    const size_t total = arr.Length();
    if (elem_off > total) return false;
    const size_t avail = total - elem_off;
    const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
    scratch->resize(count);
    for (size_t i = 0; i < count; ++i) {
      (*scratch)[i] =
          arr.Get(static_cast<uint32_t>(elem_off + i)).ToNumber().FloatValue();
    }
    *out_ptr = scratch->data();
    *out_count = count;
    return true;
  }
  return false;
}

bool ExtractIntSequence(const Napi::CallbackInfo& info, size_t val_idx,
                        size_t offset_idx, size_t length_idx,
                        const GLint** out_ptr, size_t* out_count,
                        std::vector<GLint>* scratch) {
  if (info.Length() <= val_idx) return false;
  Napi::Value val = info[val_idx];
  size_t elem_off = 0;
  size_t elem_len = 0;
  if (info.Length() > offset_idx && info[offset_idx].IsNumber()) {
    const int64_t o = info[offset_idx].As<Napi::Number>().Int64Value();
    if (o < 0) return false;
    elem_off = static_cast<size_t>(o);
  }
  if (info.Length() > length_idx && info[length_idx].IsNumber()) {
    const int64_t l = info[length_idx].As<Napi::Number>().Int64Value();
    if (l < 0) return false;
    elem_len = static_cast<size_t>(l);
  }

  if (val.IsTypedArray()) {
    Napi::TypedArray ta = val.As<Napi::TypedArray>();
    if (ta.TypedArrayType() == napi_int32_array) {
      Napi::Int32Array i32 = val.As<Napi::Int32Array>();
      const size_t total = i32.ElementLength();
      if (elem_off > total) return false;
      const size_t avail = total - elem_off;
      const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
      *out_ptr = reinterpret_cast<const GLint*>(i32.Data() + elem_off);
      *out_count = count;
      return true;
    }
  }
  if (val.IsArray()) {
    Napi::Array arr = val.As<Napi::Array>();
    const size_t total = arr.Length();
    if (elem_off > total) return false;
    const size_t avail = total - elem_off;
    const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
    scratch->resize(count);
    for (size_t i = 0; i < count; ++i) {
      (*scratch)[i] = static_cast<GLint>(
          arr.Get(static_cast<uint32_t>(elem_off + i)).ToNumber().Int32Value());
    }
    *out_ptr = scratch->data();
    *out_count = count;
    return true;
  }
  return false;
}

bool ExtractUintSequence(const Napi::CallbackInfo& info, size_t val_idx,
                         size_t offset_idx, size_t length_idx,
                         const GLuint** out_ptr, size_t* out_count,
                         std::vector<GLuint>* scratch) {
  if (info.Length() <= val_idx) return false;
  Napi::Value val = info[val_idx];
  size_t elem_off = 0;
  size_t elem_len = 0;
  if (info.Length() > offset_idx && info[offset_idx].IsNumber()) {
    const int64_t o = info[offset_idx].As<Napi::Number>().Int64Value();
    if (o < 0) return false;
    elem_off = static_cast<size_t>(o);
  }
  if (info.Length() > length_idx && info[length_idx].IsNumber()) {
    const int64_t l = info[length_idx].As<Napi::Number>().Int64Value();
    if (l < 0) return false;
    elem_len = static_cast<size_t>(l);
  }

  if (val.IsTypedArray()) {
    Napi::TypedArray ta = val.As<Napi::TypedArray>();
    if (ta.TypedArrayType() == napi_uint32_array) {
      Napi::Uint32Array u32 = val.As<Napi::Uint32Array>();
      const size_t total = u32.ElementLength();
      if (elem_off > total) return false;
      const size_t avail = total - elem_off;
      const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
      *out_ptr = reinterpret_cast<const GLuint*>(u32.Data() + elem_off);
      *out_count = count;
      return true;
    }
  }
  if (val.IsArray()) {
    Napi::Array arr = val.As<Napi::Array>();
    const size_t total = arr.Length();
    if (elem_off > total) return false;
    const size_t avail = total - elem_off;
    const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
    scratch->resize(count);
    for (size_t i = 0; i < count; ++i) {
      (*scratch)[i] = static_cast<GLuint>(
          arr.Get(static_cast<uint32_t>(elem_off + i))
              .ToNumber()
              .Uint32Value());
    }
    *out_ptr = scratch->data();
    *out_count = count;
    return true;
  }
  return false;
}

// ---- Texture format normalization & WebGL pixel-unpack transforms ----

size_t BytesPerPixel(GLenum format, GLenum type) {
  size_t comps = 0;
  switch (format) {
    case GL_RED:
    case GL_RED_INTEGER:
    case GL_ALPHA:
    case GL_LUMINANCE:
    case GL_DEPTH_COMPONENT:
      comps = 1;
      break;
    case GL_RG:
    case GL_RG_INTEGER:
    case GL_LUMINANCE_ALPHA:
      comps = 2;
      break;
    case GL_RGB:
    case GL_RGB_INTEGER:
      comps = 3;
      break;
    case GL_RGBA:
    case GL_RGBA_INTEGER:
    case GL_BGRA_EXT:
      comps = 4;
      break;
    default:
      return 0;
  }
  switch (type) {
    case GL_UNSIGNED_BYTE:
    case GL_BYTE:
      return comps;
    case GL_UNSIGNED_SHORT:
    case GL_SHORT:
    case GL_HALF_FLOAT:
      return comps * 2;
    case GL_UNSIGNED_INT:
    case GL_INT:
    case GL_FLOAT:
      return comps * 4;
    case GL_UNSIGNED_SHORT_5_6_5:
    case GL_UNSIGNED_SHORT_4_4_4_4:
    case GL_UNSIGNED_SHORT_5_5_5_1:
      return 2;
    case GL_UNSIGNED_INT_2_10_10_10_REV:
    case GL_UNSIGNED_INT_10F_11F_11F_REV:
    case GL_UNSIGNED_INT_5_9_9_9_REV:
    case GL_UNSIGNED_INT_24_8:
      return 4;
    default:
      return 0;
  }
}

GLenum NormalizeTexType(GLenum type) {
  return (type == kHalfFloatOes) ? GL_HALF_FLOAT : type;
}

// Maps WebGL1 unsized internalformat + float/depth types to valid GLES3 sized internalformats.
GLint NormalizeInternalFormat(GLint internalformat, GLenum type) {
  if (type == GL_FLOAT) {
    if (internalformat == GL_RGBA) return GL_RGBA32F;
    if (internalformat == GL_RGB) return GL_RGB32F;
    if (internalformat == GL_RG) return GL_RG32F;
    if (internalformat == GL_RED) return GL_R32F;
  } else if (type == GL_HALF_FLOAT) {
    if (internalformat == GL_RGBA) return GL_RGBA16F;
    if (internalformat == GL_RGB) return GL_RGB16F;
    if (internalformat == GL_RG) return GL_RG16F;
    if (internalformat == GL_RED) return GL_R16F;
  } else if (internalformat == GL_DEPTH_COMPONENT) {
    if (type == GL_UNSIGNED_SHORT) return GL_DEPTH_COMPONENT16;
    if (type == GL_UNSIGNED_INT) return GL_DEPTH_COMPONENT24;
  } else if (internalformat == GL_DEPTH_STENCIL &&
             type == GL_UNSIGNED_INT_24_8) {
    return GL_DEPTH24_STENCIL8;
  }
  return internalformat;
}

const void* MaybeTransformUnpackPixels(const void* src, size_t byte_len,
                                       GLsizei width, GLsizei height,
                                       GLenum format, GLenum type,
                                       bool flip_y, bool premultiply,
                                       GLint unpack_alignment,
                                       std::vector<uint8_t>* scratch) {
  if (!src || (!flip_y && !premultiply) || width <= 0 || height <= 0) {
    return src;
  }
  const size_t bpp = BytesPerPixel(format, type);
  if (bpp == 0) return src;
  const size_t align = static_cast<size_t>(std::max<GLint>(1, unpack_alignment));
  const size_t row_bytes = static_cast<size_t>(width) * bpp;
  const size_t stride = (row_bytes + align - 1) / align * align;
  const size_t needed =
      (height > 1 ? stride * static_cast<size_t>(height - 1) : 0) + row_bytes;
  if (byte_len < needed) return src;

  scratch->resize(stride * static_cast<size_t>(height));
  const auto* in_bytes = static_cast<const uint8_t*>(src);
  for (GLsizei y = 0; y < height; ++y) {
    const GLsizei src_y = flip_y ? (height - 1 - y) : y;
    std::memcpy(scratch->data() + static_cast<size_t>(y) * stride,
                in_bytes + static_cast<size_t>(src_y) * stride, row_bytes);
  }
  if (premultiply && (format == GL_RGBA || format == GL_BGRA_EXT)) {
    if (type == GL_UNSIGNED_BYTE) {
      for (GLsizei y = 0; y < height; ++y) {
        uint8_t* row = scratch->data() + static_cast<size_t>(y) * stride;
        for (GLsizei x = 0; x < width; ++x) {
          uint8_t* px = row + static_cast<size_t>(x) * 4;
          const uint32_t a = px[3];
          px[0] = static_cast<uint8_t>((px[0] * a + 127) / 255);
          px[1] = static_cast<uint8_t>((px[1] * a + 127) / 255);
          px[2] = static_cast<uint8_t>((px[2] * a + 127) / 255);
        }
      }
    } else if (type == GL_FLOAT) {
      for (GLsizei y = 0; y < height; ++y) {
        auto* row = reinterpret_cast<float*>(scratch->data() +
                                             static_cast<size_t>(y) * stride);
        for (GLsizei x = 0; x < width; ++x) {
          float* px = row + static_cast<size_t>(x) * 4;
          const float a = px[3];
          px[0] *= a;
          px[1] *= a;
          px[2] *= a;
        }
      }
    }
  }
  return scratch->data();
}

// ---- Extension string matching ----

bool HasToken(const char* list, const char* token) {
  if (!list || !token) return false;
  const size_t n = std::strlen(token);
  const char* p = list;
  while ((p = std::strstr(p, token)) != nullptr) {
    const bool left = (p == list || p[-1] == ' ');
    const bool right = (p[n] == '\0' || p[n] == ' ');
    if (left && right) return true;
    p += n;
  }
  return false;
}

// ---- Shared ANGLE EGLDisplay (ref-counted across contexts in the process) ----

struct AngleDisplay {
  EGLDisplay display = EGL_NO_DISPLAY;
  EGLConfig config = nullptr;
  EGLint io_tex_target = EGL_TEXTURE_2D;
  GLenum gl_tex_target = GL_TEXTURE_2D;
  bool has_iosurface_client_buffer = false;
  bool es3_supported = true;

  static std::shared_ptr<AngleDisplay> Acquire(std::string* error) {
    static std::weak_ptr<AngleDisplay> s_weak;
    if (auto existing = s_weak.lock()) return existing;

    auto d = std::shared_ptr<AngleDisplay>(new AngleDisplay());
#if defined(__APPLE__)
    const EGLAttrib display_attrs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE,
        EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
        EGL_NONE,
    };
#elif defined(_WIN32)
    const EGLAttrib display_attrs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE,
        EGL_PLATFORM_ANGLE_TYPE_D3D11_ANGLE,
        EGL_NONE,
    };
#else
    const EGLAttrib display_attrs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE,
        EGL_PLATFORM_ANGLE_TYPE_DEFAULT_ANGLE,
        EGL_NONE,
    };
#endif

    d->display = eglGetPlatformDisplay(
        EGL_PLATFORM_ANGLE_ANGLE,
        reinterpret_cast<void*>(EGL_DEFAULT_DISPLAY), display_attrs);
    if (d->display == EGL_NO_DISPLAY) {
      d->display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    }
    if (d->display == EGL_NO_DISPLAY) {
      if (error) *error = "ANGLE eglGetPlatformDisplay failed";
      return nullptr;
    }

    EGLint major = 0, minor = 0;
    if (eglInitialize(d->display, &major, &minor) != EGL_TRUE) {
      if (error) *error = "ANGLE eglInitialize failed";
      return nullptr;
    }

    const char* egl_exts = eglQueryString(d->display, EGL_EXTENSIONS);
    d->has_iosurface_client_buffer =
        HasToken(egl_exts, "EGL_ANGLE_iosurface_client_buffer");

    const EGLint cfg_attrs_es3[] = {
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_SURFACE_TYPE,    EGL_PBUFFER_BIT,
        EGL_RED_SIZE,        8,
        EGL_GREEN_SIZE,      8,
        EGL_BLUE_SIZE,       8,
        EGL_ALPHA_SIZE,      8,
        EGL_NONE,
    };
    EGLint num_cfg = 0;
    if (eglChooseConfig(d->display, cfg_attrs_es3, &d->config, 1, &num_cfg) !=
            EGL_TRUE ||
        num_cfg < 1) {
      d->es3_supported = false;
      const EGLint cfg_attrs_es2[] = {
          EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
          EGL_SURFACE_TYPE,    EGL_PBUFFER_BIT,
          EGL_RED_SIZE,        8,
          EGL_GREEN_SIZE,      8,
          EGL_BLUE_SIZE,       8,
          EGL_ALPHA_SIZE,      8,
          EGL_NONE,
      };
      if (eglChooseConfig(d->display, cfg_attrs_es2, &d->config, 1, &num_cfg) !=
              EGL_TRUE ||
          num_cfg < 1) {
        if (error) *error = "ANGLE eglChooseConfig failed for GLES3/GLES2";
        return nullptr;
      }
    }

    EGLint target_attr = EGL_TEXTURE_2D;
    if (eglGetConfigAttrib(d->display, d->config,
                           EGL_BIND_TO_TEXTURE_TARGET_ANGLE,
                           &target_attr) == EGL_TRUE) {
      d->io_tex_target = target_attr;
      d->gl_tex_target = (target_attr == EGL_TEXTURE_RECTANGLE_ANGLE)
                             ? GL_TEXTURE_RECTANGLE_ANGLE
                             : GL_TEXTURE_2D;
    }

    s_weak = d;
    return d;
  }

  ~AngleDisplay() {
    if (display != EGL_NO_DISPLAY) {
      eglTerminate(display);
      display = EGL_NO_DISPLAY;
    }
  }

 private:
  AngleDisplay() = default;
};

// ---- WebGL2RenderingContext N-API ObjectWrap ----

class AngleWebGLContext : public Napi::ObjectWrap<AngleWebGLContext> {
 public:
  static Napi::Function InitClass(Napi::Env env);

  explicit AngleWebGLContext(const Napi::CallbackInfo& info);
  ~AngleWebGLContext() override;

 private:
  // Context helpers
  bool MakeCurrent() const;
  bool CreateOffscreenDefaultFBO(uint32_t w, uint32_t h);
  void DestroyOffscreenDefaultFBO();
  void ReleaseIOSurface();
  void DestroyAll();
  GLuint ActiveDefaultFBO() const {
    return has_iosurface_ ? iosurface_fbo_ : offscreen_fbo_;
  }
  void SyncFramebufferBindings();
  void UpdateCanvasDims(Napi::Env env);
  bool HasGlExtension(const char* name);
  Napi::Value BindSelfMethod(Napi::Env env, Napi::Object self,
                             const char* method_name);

  // Accessors
  Napi::Value GetDrawingBufferWidth(const Napi::CallbackInfo& info);
  Napi::Value GetDrawingBufferHeight(const Napi::CallbackInfo& info);

  // Motolii IOSurface & lifecycle extensions
  Napi::Value BindIOSurface(const Napi::CallbackInfo& info);
  Napi::Value UnbindIOSurface(const Napi::CallbackInfo& info);
  Napi::Value Present(const Napi::CallbackInfo& info);
  Napi::Value Resize(const Napi::CallbackInfo& info);
  Napi::Value Destroy(const Napi::CallbackInfo& info);

  // Context info
  Napi::Value GetContextAttributes(const Napi::CallbackInfo& info);
  Napi::Value IsContextLost(const Napi::CallbackInfo& info);

  // Viewport / scissor / clear / state
  void Viewport(const Napi::CallbackInfo& info);
  void Scissor(const Napi::CallbackInfo& info);
  void Clear(const Napi::CallbackInfo& info);
  void ClearColor(const Napi::CallbackInfo& info);
  void ClearDepth(const Napi::CallbackInfo& info);
  void ClearStencil(const Napi::CallbackInfo& info);
  void Enable(const Napi::CallbackInfo& info);
  void Disable(const Napi::CallbackInfo& info);
  Napi::Value IsEnabled(const Napi::CallbackInfo& info);
  void BlendFunc(const Napi::CallbackInfo& info);
  void BlendFuncSeparate(const Napi::CallbackInfo& info);
  void BlendEquation(const Napi::CallbackInfo& info);
  void BlendEquationSeparate(const Napi::CallbackInfo& info);
  void BlendColor(const Napi::CallbackInfo& info);
  void DepthFunc(const Napi::CallbackInfo& info);
  void DepthMask(const Napi::CallbackInfo& info);
  void DepthRange(const Napi::CallbackInfo& info);
  void CullFace(const Napi::CallbackInfo& info);
  void FrontFace(const Napi::CallbackInfo& info);
  void ColorMask(const Napi::CallbackInfo& info);
  void LineWidth(const Napi::CallbackInfo& info);
  void PolygonOffset(const Napi::CallbackInfo& info);
  void SampleCoverage(const Napi::CallbackInfo& info);
  void Hint(const Napi::CallbackInfo& info);
  void StencilFunc(const Napi::CallbackInfo& info);
  void StencilFuncSeparate(const Napi::CallbackInfo& info);
  void StencilMask(const Napi::CallbackInfo& info);
  void StencilMaskSeparate(const Napi::CallbackInfo& info);
  void StencilOp(const Napi::CallbackInfo& info);
  void StencilOpSeparate(const Napi::CallbackInfo& info);

  // Buffers
  Napi::Value CreateBuffer(const Napi::CallbackInfo& info);
  void BindBuffer(const Napi::CallbackInfo& info);
  void BindBufferBase(const Napi::CallbackInfo& info);
  void BindBufferRange(const Napi::CallbackInfo& info);
  void BufferData(const Napi::CallbackInfo& info);
  void BufferSubData(const Napi::CallbackInfo& info);
  void DeleteBuffer(const Napi::CallbackInfo& info);
  Napi::Value IsBuffer(const Napi::CallbackInfo& info);

  // Shaders & programs
  Napi::Value CreateShader(const Napi::CallbackInfo& info);
  void ShaderSource(const Napi::CallbackInfo& info);
  void CompileShader(const Napi::CallbackInfo& info);
  Napi::Value GetShaderParameter(const Napi::CallbackInfo& info);
  Napi::Value GetShaderInfoLog(const Napi::CallbackInfo& info);
  Napi::Value GetShaderPrecisionFormat(const Napi::CallbackInfo& info);
  void DeleteShader(const Napi::CallbackInfo& info);
  Napi::Value IsShader(const Napi::CallbackInfo& info);

  Napi::Value CreateProgram(const Napi::CallbackInfo& info);
  void AttachShader(const Napi::CallbackInfo& info);
  void DetachShader(const Napi::CallbackInfo& info);
  void LinkProgram(const Napi::CallbackInfo& info);
  void ValidateProgram(const Napi::CallbackInfo& info);
  Napi::Value GetProgramParameter(const Napi::CallbackInfo& info);
  Napi::Value GetProgramInfoLog(const Napi::CallbackInfo& info);
  void UseProgram(const Napi::CallbackInfo& info);
  void DeleteProgram(const Napi::CallbackInfo& info);
  Napi::Value IsProgram(const Napi::CallbackInfo& info);
  void BindAttribLocation(const Napi::CallbackInfo& info);
  Napi::Value GetActiveAttrib(const Napi::CallbackInfo& info);
  Napi::Value GetActiveUniform(const Napi::CallbackInfo& info);
  Napi::Value GetUniformBlockIndex(const Napi::CallbackInfo& info);
  void UniformBlockBinding(const Napi::CallbackInfo& info);

  // Attributes & VAOs
  Napi::Value GetAttribLocation(const Napi::CallbackInfo& info);
  Napi::Value GetUniformLocation(const Napi::CallbackInfo& info);
  void EnableVertexAttribArray(const Napi::CallbackInfo& info);
  void DisableVertexAttribArray(const Napi::CallbackInfo& info);
  void VertexAttribPointer(const Napi::CallbackInfo& info);
  void VertexAttribIPointer(const Napi::CallbackInfo& info);
  void VertexAttribDivisor(const Napi::CallbackInfo& info);
  void VertexAttrib1f(const Napi::CallbackInfo& info);
  void VertexAttrib2f(const Napi::CallbackInfo& info);
  void VertexAttrib3f(const Napi::CallbackInfo& info);
  void VertexAttrib4f(const Napi::CallbackInfo& info);
  void VertexAttrib1fv(const Napi::CallbackInfo& info);
  void VertexAttrib2fv(const Napi::CallbackInfo& info);
  void VertexAttrib3fv(const Napi::CallbackInfo& info);
  void VertexAttrib4fv(const Napi::CallbackInfo& info);

  Napi::Value CreateVertexArray(const Napi::CallbackInfo& info);
  void BindVertexArray(const Napi::CallbackInfo& info);
  void DeleteVertexArray(const Napi::CallbackInfo& info);
  Napi::Value IsVertexArray(const Napi::CallbackInfo& info);

  // Uniforms
  void Uniform1f(const Napi::CallbackInfo& info);
  void Uniform2f(const Napi::CallbackInfo& info);
  void Uniform3f(const Napi::CallbackInfo& info);
  void Uniform4f(const Napi::CallbackInfo& info);
  void Uniform1i(const Napi::CallbackInfo& info);
  void Uniform2i(const Napi::CallbackInfo& info);
  void Uniform3i(const Napi::CallbackInfo& info);
  void Uniform4i(const Napi::CallbackInfo& info);
  void Uniform1ui(const Napi::CallbackInfo& info);
  void Uniform2ui(const Napi::CallbackInfo& info);
  void Uniform3ui(const Napi::CallbackInfo& info);
  void Uniform4ui(const Napi::CallbackInfo& info);
  void Uniform1fv(const Napi::CallbackInfo& info);
  void Uniform2fv(const Napi::CallbackInfo& info);
  void Uniform3fv(const Napi::CallbackInfo& info);
  void Uniform4fv(const Napi::CallbackInfo& info);
  void Uniform1iv(const Napi::CallbackInfo& info);
  void Uniform2iv(const Napi::CallbackInfo& info);
  void Uniform3iv(const Napi::CallbackInfo& info);
  void Uniform4iv(const Napi::CallbackInfo& info);
  void Uniform1uiv(const Napi::CallbackInfo& info);
  void Uniform2uiv(const Napi::CallbackInfo& info);
  void Uniform3uiv(const Napi::CallbackInfo& info);
  void Uniform4uiv(const Napi::CallbackInfo& info);
  void UniformMatrix2fv(const Napi::CallbackInfo& info);
  void UniformMatrix3fv(const Napi::CallbackInfo& info);
  void UniformMatrix4fv(const Napi::CallbackInfo& info);

  // Textures & pixel store
  Napi::Value CreateTexture(const Napi::CallbackInfo& info);
  void ActiveTexture(const Napi::CallbackInfo& info);
  void BindTexture(const Napi::CallbackInfo& info);
  void TexImage2D(const Napi::CallbackInfo& info);
  void TexSubImage2D(const Napi::CallbackInfo& info);
  void TexStorage2D(const Napi::CallbackInfo& info);
  void CopyTexImage2D(const Napi::CallbackInfo& info);
  void CopyTexSubImage2D(const Napi::CallbackInfo& info);
  void TexParameteri(const Napi::CallbackInfo& info);
  void TexParameterf(const Napi::CallbackInfo& info);
  void GenerateMipmap(const Napi::CallbackInfo& info);
  void PixelStorei(const Napi::CallbackInfo& info);
  void DeleteTexture(const Napi::CallbackInfo& info);
  Napi::Value IsTexture(const Napi::CallbackInfo& info);

  // Framebuffers & renderbuffers
  Napi::Value CreateFramebuffer(const Napi::CallbackInfo& info);
  void BindFramebuffer(const Napi::CallbackInfo& info);
  void FramebufferTexture2D(const Napi::CallbackInfo& info);
  void FramebufferRenderbuffer(const Napi::CallbackInfo& info);
  Napi::Value CheckFramebufferStatus(const Napi::CallbackInfo& info);
  void DeleteFramebuffer(const Napi::CallbackInfo& info);
  Napi::Value IsFramebuffer(const Napi::CallbackInfo& info);
  void DrawBuffers(const Napi::CallbackInfo& info);
  void ReadBuffer(const Napi::CallbackInfo& info);
  void BlitFramebuffer(const Napi::CallbackInfo& info);

  Napi::Value CreateRenderbuffer(const Napi::CallbackInfo& info);
  void BindRenderbuffer(const Napi::CallbackInfo& info);
  void RenderbufferStorage(const Napi::CallbackInfo& info);
  void RenderbufferStorageMultisample(const Napi::CallbackInfo& info);
  void DeleteRenderbuffer(const Napi::CallbackInfo& info);
  Napi::Value IsRenderbuffer(const Napi::CallbackInfo& info);

  // Drawing
  void DrawArrays(const Napi::CallbackInfo& info);
  void DrawElements(const Napi::CallbackInfo& info);
  void DrawArraysInstanced(const Napi::CallbackInfo& info);
  void DrawElementsInstanced(const Napi::CallbackInfo& info);

  // Queries, extensions, sync, readback
  Napi::Value GetParameter(const Napi::CallbackInfo& info);
  Napi::Value GetError(const Napi::CallbackInfo& info);
  Napi::Value GetExtension(const Napi::CallbackInfo& info);
  Napi::Value GetSupportedExtensions(const Napi::CallbackInfo& info);
  void Finish(const Napi::CallbackInfo& info);
  void Flush(const Napi::CallbackInfo& info);
  void ReadPixels(const Napi::CallbackInfo& info);

  // ---- State ----
  std::shared_ptr<AngleDisplay> display_;
  EGLContext context_ = EGL_NO_CONTEXT;
  EGLSurface dummy_surface_ = EGL_NO_SURFACE;
  bool is_es3_ = true;
  bool destroyed_ = false;

  uint32_t drawing_width_ = 1;
  uint32_t drawing_height_ = 1;

  // Context attributes
  bool opt_alpha_ = true;
  bool opt_depth_ = true;
  bool opt_stencil_ = false;
  bool opt_antialias_ = false;
  bool opt_preserve_drawing_buffer_ = true;
  bool opt_premultiplied_alpha_ = true;

  // Internal offscreen default FBO (used when no IOSurface is bound)
  GLuint offscreen_fbo_ = 0;
  GLuint offscreen_color_tex_ = 0;
  GLuint offscreen_depth_rbo_ = 0;

  // Zero-copy macOS IOSurface default FBO
  bool has_iosurface_ = false;
  uint32_t iosurface_id_ = 0;
  uint32_t iosurface_w_ = 0;
  uint32_t iosurface_h_ = 0;
#ifdef __APPLE__
  IOSurfaceRef iosurface_ref_ = nullptr;
#endif
  EGLSurface iosurface_pbuffer_ = EGL_NO_SURFACE;
  GLuint iosurface_tex_ = 0;
  GLuint iosurface_fbo_ = 0;
  GLuint iosurface_depth_rbo_ = 0;

  // Virtualized default framebuffer bindings (0 = WebGL default framebuffer)
  GLuint bound_draw_fbo_ = 0;
  GLuint bound_read_fbo_ = 0;

  // WebGL pixel store flags
  bool unpack_flip_y_ = false;
  bool unpack_premultiply_alpha_ = false;
  GLenum unpack_colorspace_ = kBrowserDefaultWebGL;
  GLint unpack_alignment_ = 4;

  // Owned synthetic canvas shim (only updated if caller didn't supply options.canvas)
  bool owns_canvas_shim_ = false;
  Napi::ObjectReference canvas_shim_ref_;
};

// ---- Lifecycle & FBO management ----

AngleWebGLContext::AngleWebGLContext(const Napi::CallbackInfo& info)
    : Napi::ObjectWrap<AngleWebGLContext>(info) {
  Napi::Env env = info.Env();

  uint32_t w = 1;
  uint32_t h = 1;
  if (info.Length() >= 1 && info[0].IsNumber()) {
    const int64_t v = info[0].As<Napi::Number>().Int64Value();
    w = static_cast<uint32_t>(std::max<int64_t>(1, v));
  }
  if (info.Length() >= 2 && info[1].IsNumber()) {
    const int64_t v = info[1].As<Napi::Number>().Int64Value();
    h = static_cast<uint32_t>(std::max<int64_t>(1, v));
  }

  Napi::Value custom_canvas = env.Undefined();
  if (info.Length() >= 3 && info[2].IsObject() && !info[2].IsNull()) {
    Napi::Object opts = info[2].As<Napi::Object>();
    auto read_bool = [&](const char* key, bool def) {
      if (opts.Has(key)) {
        Napi::Value v = opts.Get(key);
        if (!v.IsUndefined()) return v.ToBoolean().Value();
      }
      return def;
    };
    opt_alpha_ = read_bool("alpha", true);
    opt_depth_ = read_bool("depth", true);
    opt_stencil_ = read_bool("stencil", false);
    opt_antialias_ = read_bool("antialias", false);
    opt_preserve_drawing_buffer_ = read_bool("preserveDrawingBuffer", true);
    opt_premultiplied_alpha_ = read_bool("premultipliedAlpha", true);
    if (opts.Has("canvas")) {
      Napi::Value cv = opts.Get("canvas");
      if (!cv.IsUndefined()) custom_canvas = cv;
    }
  }

  std::string err;
  display_ = AngleDisplay::Acquire(&err);
  if (!display_) {
    destroyed_ = true;
    Napi::Error::New(env, err.empty() ? "Failed to acquire ANGLE EGLDisplay"
                                      : err)
        .ThrowAsJavaScriptException();
    return;
  }

  if (display_->es3_supported) {
    const EGLint ctx_attrs3[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    context_ = eglCreateContext(display_->display, display_->config,
                                EGL_NO_CONTEXT, ctx_attrs3);
    is_es3_ = (context_ != EGL_NO_CONTEXT);
  }
  if (context_ == EGL_NO_CONTEXT) {
    const EGLint ctx_attrs2[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    context_ = eglCreateContext(display_->display, display_->config,
                                EGL_NO_CONTEXT, ctx_attrs2);
    is_es3_ = false;
  }
  if (context_ == EGL_NO_CONTEXT) {
    destroyed_ = true;
    Napi::Error::New(env, "ANGLE eglCreateContext failed")
        .ThrowAsJavaScriptException();
    return;
  }

  const EGLint pb_attrs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
  dummy_surface_ =
      eglCreatePbufferSurface(display_->display, display_->config, pb_attrs);
  if (dummy_surface_ == EGL_NO_SURFACE || !MakeCurrent()) {
    DestroyAll();
    Napi::Error::New(env,
                     "ANGLE eglCreatePbufferSurface / eglMakeCurrent failed")
        .ThrowAsJavaScriptException();
    return;
  }

  drawing_width_ = w;
  drawing_height_ = h;
  if (!CreateOffscreenDefaultFBO(w, h)) {
    DestroyAll();
    Napi::Error::New(env, "Failed to allocate ANGLE default framebuffer")
        .ThrowAsJavaScriptException();
    return;
  }

  SyncFramebufferBindings();
  glViewport(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h));
  glScissor(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h));
  glClearColor(0.0f, 0.0f, 0.0f, 0.0f);
  glClearDepthf(1.0f);
  glClearStencil(0);
  glClear(GL_COLOR_BUFFER_BIT |
          (opt_depth_ ? GL_DEPTH_BUFFER_BIT : 0) |
          (opt_stencil_ ? GL_STENCIL_BUFFER_BIT : 0));

  Napi::Object self = info.This().As<Napi::Object>();
  if (!custom_canvas.IsUndefined()) {
    self.Set("canvas", custom_canvas);
    owns_canvas_shim_ = false;
  } else {
    Napi::Object shim = Napi::Object::New(env);
    shim.Set("width", Napi::Number::New(env, w));
    shim.Set("height", Napi::Number::New(env, h));
    self.Set("canvas", shim);
    canvas_shim_ref_ = Napi::Persistent(shim);
    owns_canvas_shim_ = true;
  }
}

AngleWebGLContext::~AngleWebGLContext() { DestroyAll(); }

bool AngleWebGLContext::MakeCurrent() const {
  if (destroyed_ || !display_ || display_->display == EGL_NO_DISPLAY ||
      context_ == EGL_NO_CONTEXT || dummy_surface_ == EGL_NO_SURFACE) {
    return false;
  }
  if (eglGetCurrentContext() == context_ &&
      eglGetCurrentDisplay() == display_->display) {
    return true;
  }
  return eglMakeCurrent(display_->display, dummy_surface_, dummy_surface_,
                        context_) == EGL_TRUE;
}

bool AngleWebGLContext::CreateOffscreenDefaultFBO(uint32_t w, uint32_t h) {
  DestroyOffscreenDefaultFBO();
  if (!MakeCurrent()) return false;

  GLint prev_tex2d = 0;
  GLint prev_rbo = 0;
  glGetIntegerv(GL_TEXTURE_BINDING_2D, &prev_tex2d);
  glGetIntegerv(GL_RENDERBUFFER_BINDING, &prev_rbo);

  glGenTextures(1, &offscreen_color_tex_);
  glBindTexture(GL_TEXTURE_2D, offscreen_color_tex_);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glTexImage2D(GL_TEXTURE_2D, 0, opt_alpha_ ? GL_RGBA8 : GL_RGB8,
               static_cast<GLsizei>(w), static_cast<GLsizei>(h), 0,
               opt_alpha_ ? GL_RGBA : GL_RGB, GL_UNSIGNED_BYTE, nullptr);

  glGenFramebuffers(1, &offscreen_fbo_);
  glBindFramebuffer(GL_FRAMEBUFFER, offscreen_fbo_);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                         offscreen_color_tex_, 0);

  if (opt_depth_ || opt_stencil_) {
    glGenRenderbuffers(1, &offscreen_depth_rbo_);
    glBindRenderbuffer(GL_RENDERBUFFER, offscreen_depth_rbo_);
    if (is_es3_) {
      glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8,
                            static_cast<GLsizei>(w), static_cast<GLsizei>(h));
      glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT,
                                GL_RENDERBUFFER, offscreen_depth_rbo_);
    } else {
      glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16,
                            static_cast<GLsizei>(w), static_cast<GLsizei>(h));
      glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT,
                                GL_RENDERBUFFER, offscreen_depth_rbo_);
    }
  }

  const GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(prev_tex2d));
  glBindRenderbuffer(GL_RENDERBUFFER, static_cast<GLuint>(prev_rbo));
  SyncFramebufferBindings();

  if (status != GL_FRAMEBUFFER_COMPLETE) {
    DestroyOffscreenDefaultFBO();
    return false;
  }
  return true;
}

void AngleWebGLContext::DestroyOffscreenDefaultFBO() {
  if (!display_ || context_ == EGL_NO_CONTEXT) return;
  if (MakeCurrent()) {
    if (offscreen_fbo_) {
      glDeleteFramebuffers(1, &offscreen_fbo_);
      offscreen_fbo_ = 0;
    }
    if (offscreen_depth_rbo_) {
      glDeleteRenderbuffers(1, &offscreen_depth_rbo_);
      offscreen_depth_rbo_ = 0;
    }
    if (offscreen_color_tex_) {
      glDeleteTextures(1, &offscreen_color_tex_);
      offscreen_color_tex_ = 0;
    }
  }
}

void AngleWebGLContext::ReleaseIOSurface() {
  if (display_ && display_->display != EGL_NO_DISPLAY &&
      context_ != EGL_NO_CONTEXT && MakeCurrent()) {
    if (iosurface_fbo_) {
      glDeleteFramebuffers(1, &iosurface_fbo_);
      iosurface_fbo_ = 0;
    }
    if (iosurface_depth_rbo_) {
      glDeleteRenderbuffers(1, &iosurface_depth_rbo_);
      iosurface_depth_rbo_ = 0;
    }
    if (iosurface_pbuffer_ != EGL_NO_SURFACE) {
      eglReleaseTexImage(display_->display, iosurface_pbuffer_,
                         EGL_BACK_BUFFER);
      eglDestroySurface(display_->display, iosurface_pbuffer_);
      iosurface_pbuffer_ = EGL_NO_SURFACE;
    }
    if (iosurface_tex_) {
      glDeleteTextures(1, &iosurface_tex_);
      iosurface_tex_ = 0;
    }
  }
#ifdef __APPLE__
  if (iosurface_ref_) {
    CFRelease(iosurface_ref_);
    iosurface_ref_ = nullptr;
  }
#endif
  has_iosurface_ = false;
  iosurface_id_ = 0;
  iosurface_w_ = 0;
  iosurface_h_ = 0;
}

void AngleWebGLContext::DestroyAll() {
  if (destroyed_) return;
  ReleaseIOSurface();
  DestroyOffscreenDefaultFBO();
  if (display_ && display_->display != EGL_NO_DISPLAY) {
    if (eglGetCurrentContext() == context_) {
      eglMakeCurrent(display_->display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                     EGL_NO_CONTEXT);
    }
    if (dummy_surface_ != EGL_NO_SURFACE) {
      eglDestroySurface(display_->display, dummy_surface_);
      dummy_surface_ = EGL_NO_SURFACE;
    }
    if (context_ != EGL_NO_CONTEXT) {
      eglDestroyContext(display_->display, context_);
      context_ = EGL_NO_CONTEXT;
    }
  }
  display_.reset();
  destroyed_ = true;
}

void AngleWebGLContext::SyncFramebufferBindings() {
  const GLuint def = ActiveDefaultFBO();
  if (is_es3_) {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER,
                      bound_draw_fbo_ ? bound_draw_fbo_ : def);
    glBindFramebuffer(GL_READ_FRAMEBUFFER,
                      bound_read_fbo_ ? bound_read_fbo_ : def);
  } else {
    glBindFramebuffer(GL_FRAMEBUFFER, bound_draw_fbo_ ? bound_draw_fbo_ : def);
  }
}

void AngleWebGLContext::UpdateCanvasDims(Napi::Env env) {
  if (owns_canvas_shim_ && !canvas_shim_ref_.IsEmpty()) {
    Napi::Object shim = canvas_shim_ref_.Value();
    shim.Set("width", Napi::Number::New(env, drawing_width_));
    shim.Set("height", Napi::Number::New(env, drawing_height_));
  }
}

bool AngleWebGLContext::HasGlExtension(const char* name) {
  if (!MakeCurrent() || !name) return false;
  if (is_es3_) {
    GLint num = 0;
    glGetIntegerv(GL_NUM_EXTENSIONS, &num);
    for (GLint i = 0; i < num; ++i) {
      const char* ext =
          reinterpret_cast<const char*>(glGetStringi(GL_EXTENSIONS, i));
      if (ext && std::strcmp(ext, name) == 0) return true;
    }
    return false;
  }
  const char* exts = reinterpret_cast<const char*>(glGetString(GL_EXTENSIONS));
  return HasToken(exts, name);
}

Napi::Value AngleWebGLContext::BindSelfMethod(Napi::Env env, Napi::Object self,
                                              const char* method_name) {
  Napi::Value fn_val = self.Get(method_name);
  if (!fn_val.IsFunction()) return env.Undefined();
  Napi::Function fn = fn_val.As<Napi::Function>();
  Napi::Value bind_val = fn.Get("bind");
  if (!bind_val.IsFunction()) return fn;
  return bind_val.As<Napi::Function>().Call(fn, {self});
}

// ---- Accessors ----

Napi::Value AngleWebGLContext::GetDrawingBufferWidth(
    const Napi::CallbackInfo& info) {
  return Napi::Number::New(info.Env(), drawing_width_);
}

Napi::Value AngleWebGLContext::GetDrawingBufferHeight(
    const Napi::CallbackInfo& info) {
  return Napi::Number::New(info.Env(), drawing_height_);
}

// ---- Motolii IOSurface & Lifecycle Extensions ----

// bindIOSurface(iosurfaceId, width, height) -> boolean
// Binds an existing macOS IOSurfaceID as the default FBO color attachment (BGRA8)
// via EGL_ANGLE_iosurface_client_buffer + depth/stencil renderbuffer. Zero CPU copy.
Napi::Value AngleWebGLContext::BindIOSurface(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
#ifdef __APPLE__
  if (!MakeCurrent() || !display_->has_iosurface_client_buffer) {
    return Napi::Boolean::New(env, false);
  }
  const uint32_t id = (info.Length() >= 1 && info[0].IsNumber())
                          ? info[0].As<Napi::Number>().Uint32Value()
                          : 0u;
  if (id == 0) {
    ReleaseIOSurface();
    SyncFramebufferBindings();
    return Napi::Boolean::New(env, true);
  }
  if (info.Length() < 3 || !info[1].IsNumber() || !info[2].IsNumber()) {
    return Napi::Boolean::New(env, false);
  }
  const uint32_t w = info[1].As<Napi::Number>().Uint32Value();
  const uint32_t h = info[2].As<Napi::Number>().Uint32Value();
  if (w == 0 || h == 0) return Napi::Boolean::New(env, false);

  // Fast path: same retained IOSurface and dimensions already attached.
  if (has_iosurface_ && iosurface_id_ == id && iosurface_w_ == w &&
      iosurface_h_ == h) {
    SyncFramebufferBindings();
    return Napi::Boolean::New(env, true);
  }

  IOSurfaceRef surf = IOSurfaceLookup(static_cast<IOSurfaceID>(id));
  if (!surf) {
    std::fprintf(stderr, "[angle.node] IOSurfaceLookup(%u) failed\n", id);
    return Napi::Boolean::New(env, false);
  }

  const EGLint pbuf_attrs[] = {
      EGL_WIDTH,
      static_cast<EGLint>(w),
      EGL_HEIGHT,
      static_cast<EGLint>(h),
      EGL_IOSURFACE_PLANE_ANGLE,
      0,
      EGL_TEXTURE_TARGET,
      display_->io_tex_target,
      EGL_TEXTURE_INTERNAL_FORMAT_ANGLE,
      GL_BGRA_EXT,
      EGL_TEXTURE_FORMAT,
      EGL_TEXTURE_RGBA,
      EGL_TEXTURE_TYPE_ANGLE,
      GL_UNSIGNED_BYTE,
      EGL_IOSURFACE_USAGE_HINT_ANGLE,
      EGL_IOSURFACE_READ_HINT_ANGLE | EGL_IOSURFACE_WRITE_HINT_ANGLE,
      EGL_NONE,
  };
  EGLSurface pb = eglCreatePbufferFromClientBuffer(
      display_->display, EGL_IOSURFACE_ANGLE, surf, display_->config,
      pbuf_attrs);
  if (pb == EGL_NO_SURFACE) {
    std::fprintf(stderr,
                 "[angle.node] eglCreatePbufferFromClientBuffer failed "
                 "(id=%u, %ux%u, eglErr=0x%x)\n",
                 id, w, h, eglGetError());
    CFRelease(surf);
    return Napi::Boolean::New(env, false);
  }

  GLint prev_tex = 0;
  const GLenum binding_pname =
      (display_->gl_tex_target == GL_TEXTURE_RECTANGLE_ANGLE)
          ? GL_TEXTURE_BINDING_RECTANGLE_ANGLE
          : GL_TEXTURE_BINDING_2D;
  glGetIntegerv(binding_pname, &prev_tex);
  GLint prev_rbo = 0;
  glGetIntegerv(GL_RENDERBUFFER_BINDING, &prev_rbo);

  GLuint tex = 0;
  glGenTextures(1, &tex);
  glBindTexture(display_->gl_tex_target, tex);
  glTexParameteri(display_->gl_tex_target, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(display_->gl_tex_target, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(display_->gl_tex_target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(display_->gl_tex_target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  if (eglBindTexImage(display_->display, pb, EGL_BACK_BUFFER) != EGL_TRUE) {
    std::fprintf(stderr, "[angle.node] eglBindTexImage failed (eglErr=0x%x)\n",
                 eglGetError());
    glBindTexture(display_->gl_tex_target, static_cast<GLuint>(prev_tex));
    glDeleteTextures(1, &tex);
    eglDestroySurface(display_->display, pb);
    CFRelease(surf);
    return Napi::Boolean::New(env, false);
  }

  GLuint fbo = 0;
  GLuint depth_rbo = 0;
  glGenFramebuffers(1, &fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         display_->gl_tex_target, tex, 0);

  if (opt_depth_ || opt_stencil_) {
    glGenRenderbuffers(1, &depth_rbo);
    glBindRenderbuffer(GL_RENDERBUFFER, depth_rbo);
    if (is_es3_) {
      glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8,
                            static_cast<GLsizei>(w), static_cast<GLsizei>(h));
      glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT,
                                GL_RENDERBUFFER, depth_rbo);
    } else {
      glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16,
                            static_cast<GLsizei>(w), static_cast<GLsizei>(h));
      glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT,
                                GL_RENDERBUFFER, depth_rbo);
    }
  }

  const GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  glBindTexture(display_->gl_tex_target, static_cast<GLuint>(prev_tex));
  glBindRenderbuffer(GL_RENDERBUFFER, static_cast<GLuint>(prev_rbo));

  if (status != GL_FRAMEBUFFER_COMPLETE) {
    std::fprintf(stderr,
                 "[angle.node] IOSurface FBO incomplete (status=0x%x)\n",
                 status);
    glDeleteFramebuffers(1, &fbo);
    if (depth_rbo) glDeleteRenderbuffers(1, &depth_rbo);
    eglReleaseTexImage(display_->display, pb, EGL_BACK_BUFFER);
    eglDestroySurface(display_->display, pb);
    glDeleteTextures(1, &tex);
    CFRelease(surf);
    SyncFramebufferBindings();
    return Napi::Boolean::New(env, false);
  }

  // Commit new IOSurface attachment after confirming completeness.
  ReleaseIOSurface();
  iosurface_ref_ = surf;
  iosurface_pbuffer_ = pb;
  iosurface_tex_ = tex;
  iosurface_fbo_ = fbo;
  iosurface_depth_rbo_ = depth_rbo;
  iosurface_id_ = id;
  iosurface_w_ = w;
  iosurface_h_ = h;
  has_iosurface_ = true;

  const bool size_changed = (drawing_width_ != w || drawing_height_ != h);
  drawing_width_ = w;
  drawing_height_ = h;
  SyncFramebufferBindings();
  if (size_changed) {
    glViewport(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h));
    glScissor(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h));
  }
  UpdateCanvasDims(env);
  return Napi::Boolean::New(env, true);
#else
  (void)info;
  return Napi::Boolean::New(env, false);
#endif
}

Napi::Value AngleWebGLContext::UnbindIOSurface(const Napi::CallbackInfo& info) {
  ReleaseIOSurface();
  if (MakeCurrent()) SyncFramebufferBindings();
  return info.Env().Undefined();
}

// present(wait = true) / flushToSurface(wait = true) -> boolean
// Flushes GL commands directly into the bound IOSurface with zero CPU pixel copy.
// wait=true (default) calls glFinish() so cross-process readers (e.g. Dawn host)
// observe completed GPU rendering; wait=false issues a non-blocking glFlush().
Napi::Value AngleWebGLContext::Present(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return Napi::Boolean::New(env, false);
  const bool wait = (info.Length() >= 1 && info[0].IsBoolean())
                        ? info[0].As<Napi::Boolean>().Value()
                        : true;
  if (wait) {
    glFinish();
  } else {
    glFlush();
  }
  return Napi::Boolean::New(env, true);
}

Napi::Value AngleWebGLContext::Resize(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2 || !info[0].IsNumber() ||
      !info[1].IsNumber()) {
    return Napi::Boolean::New(env, false);
  }
  const uint32_t w = static_cast<uint32_t>(
      std::max<int64_t>(1, info[0].As<Napi::Number>().Int64Value()));
  const uint32_t h = static_cast<uint32_t>(
      std::max<int64_t>(1, info[1].As<Napi::Number>().Int64Value()));
  if (!has_iosurface_) {
    if (!CreateOffscreenDefaultFBO(w, h)) return Napi::Boolean::New(env, false);
    drawing_width_ = w;
    drawing_height_ = h;
    SyncFramebufferBindings();
    glViewport(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h));
    glScissor(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h));
    UpdateCanvasDims(env);
  }
  return Napi::Boolean::New(env, true);
}

Napi::Value AngleWebGLContext::Destroy(const Napi::CallbackInfo& info) {
  DestroyAll();
  return info.Env().Undefined();
}

// ---- Context Attributes & State ----

Napi::Value AngleWebGLContext::GetContextAttributes(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (destroyed_) return env.Null();
  Napi::Object o = Napi::Object::New(env);
  o.Set("alpha", Napi::Boolean::New(env, opt_alpha_));
  o.Set("antialias", Napi::Boolean::New(env, opt_antialias_));
  o.Set("depth", Napi::Boolean::New(env, opt_depth_));
  o.Set("desynchronized", Napi::Boolean::New(env, false));
  o.Set("failIfMajorPerformanceCaveat", Napi::Boolean::New(env, false));
  o.Set("powerPreference", Napi::String::New(env, "high-performance"));
  o.Set("premultipliedAlpha", Napi::Boolean::New(env, opt_premultiplied_alpha_));
  o.Set("preserveDrawingBuffer",
        Napi::Boolean::New(env, opt_preserve_drawing_buffer_));
  o.Set("stencil", Napi::Boolean::New(env, opt_stencil_));
  return o;
}

Napi::Value AngleWebGLContext::IsContextLost(const Napi::CallbackInfo& info) {
  return Napi::Boolean::New(info.Env(), destroyed_);
}

// ---- Viewport / Scissor / Clear / Render State ----

void AngleWebGLContext::Viewport(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glViewport(info[0].ToNumber().Int32Value(), info[1].ToNumber().Int32Value(),
             info[2].ToNumber().Int32Value(), info[3].ToNumber().Int32Value());
}

void AngleWebGLContext::Scissor(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glScissor(info[0].ToNumber().Int32Value(), info[1].ToNumber().Int32Value(),
            info[2].ToNumber().Int32Value(), info[3].ToNumber().Int32Value());
}

void AngleWebGLContext::Clear(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glClear(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::ClearColor(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glClearColor(info[0].ToNumber().FloatValue(), info[1].ToNumber().FloatValue(),
               info[2].ToNumber().FloatValue(), info[3].ToNumber().FloatValue());
}

void AngleWebGLContext::ClearDepth(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glClearDepthf(info[0].ToNumber().FloatValue());
}

void AngleWebGLContext::ClearStencil(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glClearStencil(info[0].ToNumber().Int32Value());
}

void AngleWebGLContext::Enable(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glEnable(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::Disable(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glDisable(info[0].ToNumber().Uint32Value());
}

Napi::Value AngleWebGLContext::IsEnabled(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(
      env, glIsEnabled(info[0].ToNumber().Uint32Value()) == GL_TRUE);
}

void AngleWebGLContext::BlendFunc(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glBlendFunc(info[0].ToNumber().Uint32Value(),
              info[1].ToNumber().Uint32Value());
}

void AngleWebGLContext::BlendFuncSeparate(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glBlendFuncSeparate(info[0].ToNumber().Uint32Value(),
                      info[1].ToNumber().Uint32Value(),
                      info[2].ToNumber().Uint32Value(),
                      info[3].ToNumber().Uint32Value());
}

void AngleWebGLContext::BlendEquation(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glBlendEquation(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::BlendEquationSeparate(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glBlendEquationSeparate(info[0].ToNumber().Uint32Value(),
                          info[1].ToNumber().Uint32Value());
}

void AngleWebGLContext::BlendColor(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glBlendColor(info[0].ToNumber().FloatValue(), info[1].ToNumber().FloatValue(),
               info[2].ToNumber().FloatValue(), info[3].ToNumber().FloatValue());
}

void AngleWebGLContext::DepthFunc(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glDepthFunc(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::DepthMask(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glDepthMask(info[0].ToBoolean().Value() ? GL_TRUE : GL_FALSE);
}

void AngleWebGLContext::DepthRange(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glDepthRangef(info[0].ToNumber().FloatValue(),
                info[1].ToNumber().FloatValue());
}

void AngleWebGLContext::CullFace(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glCullFace(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::FrontFace(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glFrontFace(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::ColorMask(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glColorMask(info[0].ToBoolean().Value() ? GL_TRUE : GL_FALSE,
              info[1].ToBoolean().Value() ? GL_TRUE : GL_FALSE,
              info[2].ToBoolean().Value() ? GL_TRUE : GL_FALSE,
              info[3].ToBoolean().Value() ? GL_TRUE : GL_FALSE);
}

void AngleWebGLContext::LineWidth(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glLineWidth(info[0].ToNumber().FloatValue());
}

void AngleWebGLContext::PolygonOffset(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glPolygonOffset(info[0].ToNumber().FloatValue(),
                  info[1].ToNumber().FloatValue());
}

void AngleWebGLContext::SampleCoverage(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glSampleCoverage(info[0].ToNumber().FloatValue(),
                   info[1].ToBoolean().Value() ? GL_TRUE : GL_FALSE);
}

void AngleWebGLContext::Hint(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glHint(info[0].ToNumber().Uint32Value(), info[1].ToNumber().Uint32Value());
}

void AngleWebGLContext::StencilFunc(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  glStencilFunc(info[0].ToNumber().Uint32Value(),
                info[1].ToNumber().Int32Value(),
                info[2].ToNumber().Uint32Value());
}

void AngleWebGLContext::StencilFuncSeparate(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glStencilFuncSeparate(info[0].ToNumber().Uint32Value(),
                        info[1].ToNumber().Uint32Value(),
                        info[2].ToNumber().Int32Value(),
                        info[3].ToNumber().Uint32Value());
}

void AngleWebGLContext::StencilMask(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glStencilMask(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::StencilMaskSeparate(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glStencilMaskSeparate(info[0].ToNumber().Uint32Value(),
                        info[1].ToNumber().Uint32Value());
}

void AngleWebGLContext::StencilOp(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  glStencilOp(info[0].ToNumber().Uint32Value(),
              info[1].ToNumber().Uint32Value(),
              info[2].ToNumber().Uint32Value());
}

void AngleWebGLContext::StencilOpSeparate(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glStencilOpSeparate(info[0].ToNumber().Uint32Value(),
                      info[1].ToNumber().Uint32Value(),
                      info[2].ToNumber().Uint32Value(),
                      info[3].ToNumber().Uint32Value());
}

// ---- Buffers ----

Napi::Value AngleWebGLContext::CreateBuffer(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return env.Null();
  GLuint id = 0;
  glGenBuffers(1, &id);
  return WrapGlHandle(env, kBufferTag, id);
}

void AngleWebGLContext::BindBuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[1], kBufferTag, &id)) return;
  glBindBuffer(info[0].ToNumber().Uint32Value(), id);
}

void AngleWebGLContext::BindBufferBase(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 3) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[2], kBufferTag, &id)) return;
  glBindBufferBase(info[0].ToNumber().Uint32Value(),
                   info[1].ToNumber().Uint32Value(), id);
}

void AngleWebGLContext::BindBufferRange(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 5) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[2], kBufferTag, &id)) return;
  glBindBufferRange(info[0].ToNumber().Uint32Value(),
                    info[1].ToNumber().Uint32Value(), id,
                    static_cast<GLintptr>(info[3].ToNumber().Int64Value()),
                    static_cast<GLsizeiptr>(info[4].ToNumber().Int64Value()));
}

void AngleWebGLContext::BufferData(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  const GLenum target = info[0].ToNumber().Uint32Value();
  const GLenum usage = info[2].ToNumber().Uint32Value();
  if (info[1].IsNumber()) {
    const int64_t size = info[1].As<Napi::Number>().Int64Value();
    glBufferData(target, static_cast<GLsizeiptr>(std::max<int64_t>(0, size)),
                 nullptr, usage);
    return;
  }
  if (info[1].IsNull() || info[1].IsUndefined()) {
    glBufferData(target, 0, nullptr, usage);
    return;
  }
  BufferSlice slice;
  if (!ExtractBufferView(info[1], &slice)) return;
  if (!ApplyOptionalRange(info, 3, 4, &slice)) return;
  glBufferData(target, static_cast<GLsizeiptr>(slice.byte_length), slice.data,
               usage);
}

void AngleWebGLContext::BufferSubData(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  const GLenum target = info[0].ToNumber().Uint32Value();
  const GLintptr dst_offset =
      static_cast<GLintptr>(info[1].ToNumber().Int64Value());
  BufferSlice slice;
  if (!ExtractBufferView(info[2], &slice)) return;
  if (!ApplyOptionalRange(info, 3, 4, &slice)) return;
  glBufferSubData(target, dst_offset,
                  static_cast<GLsizeiptr>(slice.byte_length), slice.data);
}

void AngleWebGLContext::DeleteBuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kBufferTag);
  if (h && h->id) {
    glDeleteBuffers(1, &h->id);
    h->id = 0;
  }
}

Napi::Value AngleWebGLContext::IsBuffer(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kBufferTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsBuffer(id) == GL_TRUE);
}

// ---- Shaders & Programs ----

Napi::Value AngleWebGLContext::CreateShader(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  const GLuint id = glCreateShader(info[0].ToNumber().Uint32Value());
  return WrapGlHandle(env, kShaderTag, id);
}

void AngleWebGLContext::ShaderSource(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kShaderTag, &id, false)) return;
  const std::string src = info[1].ToString().Utf8Value();
  const char* ptr = src.c_str();
  const GLint len = static_cast<GLint>(src.size());
  glShaderSource(id, 1, &ptr, &len);
}

void AngleWebGLContext::CompileShader(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kShaderTag, &id, false)) return;
  glCompileShader(id);
}

Napi::Value AngleWebGLContext::GetShaderParameter(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return env.Null();
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kShaderTag, &id, false)) return env.Null();
  const GLenum pname = info[1].ToNumber().Uint32Value();
  GLint val = 0;
  glGetShaderiv(id, pname, &val);
  if (pname == GL_DELETE_STATUS || pname == GL_COMPILE_STATUS) {
    return Napi::Boolean::New(env, val != 0);
  }
  return Napi::Number::New(env, val);
}

Napi::Value AngleWebGLContext::GetShaderInfoLog(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kShaderTag, &id, false)) return env.Null();
  GLint len = 0;
  glGetShaderiv(id, GL_INFO_LOG_LENGTH, &len);
  if (len <= 1) return Napi::String::New(env, "");
  std::string log(static_cast<size_t>(len), '\0');
  GLsizei written = 0;
  glGetShaderInfoLog(id, len, &written, log.data());
  log.resize(static_cast<size_t>(std::max<GLsizei>(0, written)));
  return Napi::String::New(env, log);
}

Napi::Value AngleWebGLContext::GetShaderPrecisionFormat(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return env.Null();
  GLint range[2] = {0, 0};
  GLint precision = 0;
  glGetShaderPrecisionFormat(info[0].ToNumber().Uint32Value(),
                             info[1].ToNumber().Uint32Value(), range,
                             &precision);
  Napi::Object out = Napi::Object::New(env);
  out.Set("rangeMin", Napi::Number::New(env, range[0]));
  out.Set("rangeMax", Napi::Number::New(env, range[1]));
  out.Set("precision", Napi::Number::New(env, precision));
  return out;
}

void AngleWebGLContext::DeleteShader(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kShaderTag);
  if (h && h->id) {
    glDeleteShader(h->id);
    h->id = 0;
  }
}

Napi::Value AngleWebGLContext::IsShader(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kShaderTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsShader(id) == GL_TRUE);
}

Napi::Value AngleWebGLContext::CreateProgram(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return env.Null();
  return WrapGlHandle(env, kProgramTag, glCreateProgram());
}

void AngleWebGLContext::AttachShader(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  GLuint prog = 0, shader = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog, false)) return;
  if (!UnwrapGlHandle(info.Env(), info[1], kShaderTag, &shader, false)) return;
  glAttachShader(prog, shader);
}

void AngleWebGLContext::DetachShader(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  GLuint prog = 0, shader = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog, false)) return;
  if (!UnwrapGlHandle(info.Env(), info[1], kShaderTag, &shader, false)) return;
  glDetachShader(prog, shader);
}

void AngleWebGLContext::LinkProgram(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GLuint prog = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog, false)) return;
  glLinkProgram(prog);
}

void AngleWebGLContext::ValidateProgram(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GLuint prog = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog, false)) return;
  glValidateProgram(prog);
}

Napi::Value AngleWebGLContext::GetProgramParameter(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return env.Null();
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return env.Null();
  const GLenum pname = info[1].ToNumber().Uint32Value();
  GLint val = 0;
  glGetProgramiv(prog, pname, &val);
  if (pname == GL_DELETE_STATUS || pname == GL_LINK_STATUS ||
      pname == GL_VALIDATE_STATUS) {
    return Napi::Boolean::New(env, val != 0);
  }
  return Napi::Number::New(env, val);
}

Napi::Value AngleWebGLContext::GetProgramInfoLog(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return env.Null();
  GLint len = 0;
  glGetProgramiv(prog, GL_INFO_LOG_LENGTH, &len);
  if (len <= 1) return Napi::String::New(env, "");
  std::string log(static_cast<size_t>(len), '\0');
  GLsizei written = 0;
  glGetProgramInfoLog(prog, len, &written, log.data());
  log.resize(static_cast<size_t>(std::max<GLsizei>(0, written)));
  return Napi::String::New(env, log);
}

void AngleWebGLContext::UseProgram(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GLuint prog = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog)) return;
  glUseProgram(prog);
}

void AngleWebGLContext::DeleteProgram(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kProgramTag);
  if (h && h->id) {
    glDeleteProgram(h->id);
    h->id = 0;
  }
}

Napi::Value AngleWebGLContext::IsProgram(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsProgram(id) == GL_TRUE);
}

void AngleWebGLContext::BindAttribLocation(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  GLuint prog = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog, false)) return;
  const std::string name = info[2].ToString().Utf8Value();
  glBindAttribLocation(prog, info[1].ToNumber().Uint32Value(), name.c_str());
}

Napi::Value AngleWebGLContext::GetActiveAttrib(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return env.Null();
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return env.Null();
  GLint max_len = 0;
  glGetProgramiv(prog, GL_ACTIVE_ATTRIBUTE_MAX_LENGTH, &max_len);
  std::vector<char> buf(static_cast<size_t>(std::max<GLint>(1, max_len)));
  GLsizei len = 0;
  GLint size = 0;
  GLenum type = 0;
  glGetActiveAttrib(prog, info[1].ToNumber().Uint32Value(),
                    static_cast<GLsizei>(buf.size()), &len, &size, &type,
                    buf.data());
  if (len == 0 && size == 0 && type == 0) return env.Null();
  Napi::Object out = Napi::Object::New(env);
  out.Set("name", Napi::String::New(env, buf.data(), static_cast<size_t>(len)));
  out.Set("size", Napi::Number::New(env, size));
  out.Set("type", Napi::Number::New(env, type));
  return out;
}

Napi::Value AngleWebGLContext::GetActiveUniform(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return env.Null();
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return env.Null();
  GLint max_len = 0;
  glGetProgramiv(prog, GL_ACTIVE_UNIFORM_MAX_LENGTH, &max_len);
  std::vector<char> buf(static_cast<size_t>(std::max<GLint>(1, max_len)));
  GLsizei len = 0;
  GLint size = 0;
  GLenum type = 0;
  glGetActiveUniform(prog, info[1].ToNumber().Uint32Value(),
                     static_cast<GLsizei>(buf.size()), &len, &size, &type,
                     buf.data());
  if (len == 0 && size == 0 && type == 0) return env.Null();
  Napi::Object out = Napi::Object::New(env);
  out.Set("name", Napi::String::New(env, buf.data(), static_cast<size_t>(len)));
  out.Set("size", Napi::Number::New(env, size));
  out.Set("type", Napi::Number::New(env, type));
  return out;
}

Napi::Value AngleWebGLContext::GetUniformBlockIndex(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2)
    return Napi::Number::New(env, GL_INVALID_INDEX);
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return Napi::Number::New(env, GL_INVALID_INDEX);
  const std::string name = info[1].ToString().Utf8Value();
  return Napi::Number::New(env, glGetUniformBlockIndex(prog, name.c_str()));
}

void AngleWebGLContext::UniformBlockBinding(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 3) return;
  GLuint prog = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kProgramTag, &prog, false)) return;
  glUniformBlockBinding(prog, info[1].ToNumber().Uint32Value(),
                        info[2].ToNumber().Uint32Value());
}

// ---- Attributes & VAOs ----

Napi::Value AngleWebGLContext::GetAttribLocation(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return Napi::Number::New(env, -1);
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return Napi::Number::New(env, -1);
  const std::string name = info[1].ToString().Utf8Value();
  return Napi::Number::New(env, glGetAttribLocation(prog, name.c_str()));
}

Napi::Value AngleWebGLContext::GetUniformLocation(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 2) return env.Null();
  GLuint prog = 0;
  if (!UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return env.Null();
  const std::string name = info[1].ToString().Utf8Value();
  return WrapUniformLocation(env, glGetUniformLocation(prog, name.c_str()));
}

void AngleWebGLContext::EnableVertexAttribArray(
    const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glEnableVertexAttribArray(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::DisableVertexAttribArray(
    const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glDisableVertexAttribArray(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::VertexAttribPointer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 6) return;
  const uintptr_t offset =
      static_cast<uintptr_t>(info[5].ToNumber().Int64Value());
  glVertexAttribPointer(info[0].ToNumber().Uint32Value(),
                        info[1].ToNumber().Int32Value(),
                        info[2].ToNumber().Uint32Value(),
                        info[3].ToBoolean().Value() ? GL_TRUE : GL_FALSE,
                        info[4].ToNumber().Int32Value(),
                        reinterpret_cast<const void*>(offset));
}

void AngleWebGLContext::VertexAttribIPointer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 5) return;
  const uintptr_t offset =
      static_cast<uintptr_t>(info[4].ToNumber().Int64Value());
  glVertexAttribIPointer(info[0].ToNumber().Uint32Value(),
                         info[1].ToNumber().Int32Value(),
                         info[2].ToNumber().Uint32Value(),
                         info[3].ToNumber().Int32Value(),
                         reinterpret_cast<const void*>(offset));
}

void AngleWebGLContext::VertexAttribDivisor(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2) return;
  glVertexAttribDivisor(info[0].ToNumber().Uint32Value(),
                        info[1].ToNumber().Uint32Value());
}

void AngleWebGLContext::VertexAttrib1f(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  glVertexAttrib1f(info[0].ToNumber().Uint32Value(),
                   info[1].ToNumber().FloatValue());
}

void AngleWebGLContext::VertexAttrib2f(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  glVertexAttrib2f(info[0].ToNumber().Uint32Value(),
                   info[1].ToNumber().FloatValue(),
                   info[2].ToNumber().FloatValue());
}

void AngleWebGLContext::VertexAttrib3f(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  glVertexAttrib3f(info[0].ToNumber().Uint32Value(),
                   info[1].ToNumber().FloatValue(),
                   info[2].ToNumber().FloatValue(),
                   info[3].ToNumber().FloatValue());
}

void AngleWebGLContext::VertexAttrib4f(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 5) return;
  glVertexAttrib4f(info[0].ToNumber().Uint32Value(),
                   info[1].ToNumber().FloatValue(),
                   info[2].ToNumber().FloatValue(),
                   info[3].ToNumber().FloatValue(),
                   info[4].ToNumber().FloatValue());
}

void AngleWebGLContext::VertexAttrib1fv(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 99, 99, &ptr, &count, &tmp) && count >= 1) {
    glVertexAttrib1fv(info[0].ToNumber().Uint32Value(), ptr);
  }
}

void AngleWebGLContext::VertexAttrib2fv(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 99, 99, &ptr, &count, &tmp) && count >= 2) {
    glVertexAttrib2fv(info[0].ToNumber().Uint32Value(), ptr);
  }
}

void AngleWebGLContext::VertexAttrib3fv(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 99, 99, &ptr, &count, &tmp) && count >= 3) {
    glVertexAttrib3fv(info[0].ToNumber().Uint32Value(), ptr);
  }
}

void AngleWebGLContext::VertexAttrib4fv(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 99, 99, &ptr, &count, &tmp) && count >= 4) {
    glVertexAttrib4fv(info[0].ToNumber().Uint32Value(), ptr);
  }
}

Napi::Value AngleWebGLContext::CreateVertexArray(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || !is_es3_) return env.Null();
  GLuint id = 0;
  glGenVertexArrays(1, &id);
  return WrapGlHandle(env, kVertexArrayTag, id);
}

void AngleWebGLContext::BindVertexArray(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 1) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[0], kVertexArrayTag, &id)) return;
  glBindVertexArray(id);
}

void AngleWebGLContext::DeleteVertexArray(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kVertexArrayTag);
  if (h && h->id) {
    glDeleteVertexArrays(1, &h->id);
    h->id = 0;
  }
}

Napi::Value AngleWebGLContext::IsVertexArray(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || !is_es3_ || info.Length() < 1)
    return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kVertexArrayTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsVertexArray(id) == GL_TRUE);
}

// ---- Uniforms ----

void AngleWebGLContext::Uniform1f(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform1f(loc, info[1].ToNumber().FloatValue());
}

void AngleWebGLContext::Uniform2f(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 3 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform2f(loc, info[1].ToNumber().FloatValue(),
              info[2].ToNumber().FloatValue());
}

void AngleWebGLContext::Uniform3f(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 4 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform3f(loc, info[1].ToNumber().FloatValue(),
              info[2].ToNumber().FloatValue(), info[3].ToNumber().FloatValue());
}

void AngleWebGLContext::Uniform4f(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 5 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform4f(loc, info[1].ToNumber().FloatValue(),
              info[2].ToNumber().FloatValue(), info[3].ToNumber().FloatValue(),
              info[4].ToNumber().FloatValue());
}

void AngleWebGLContext::Uniform1i(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform1i(loc, info[1].ToNumber().Int32Value());
}

void AngleWebGLContext::Uniform2i(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 3 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform2i(loc, info[1].ToNumber().Int32Value(),
              info[2].ToNumber().Int32Value());
}

void AngleWebGLContext::Uniform3i(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 4 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform3i(loc, info[1].ToNumber().Int32Value(),
              info[2].ToNumber().Int32Value(), info[3].ToNumber().Int32Value());
}

void AngleWebGLContext::Uniform4i(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 5 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform4i(loc, info[1].ToNumber().Int32Value(),
              info[2].ToNumber().Int32Value(), info[3].ToNumber().Int32Value(),
              info[4].ToNumber().Int32Value());
}

void AngleWebGLContext::Uniform1ui(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform1ui(loc, info[1].ToNumber().Uint32Value());
}

void AngleWebGLContext::Uniform2ui(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 3 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform2ui(loc, info[1].ToNumber().Uint32Value(),
               info[2].ToNumber().Uint32Value());
}

void AngleWebGLContext::Uniform3ui(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 4 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform3ui(loc, info[1].ToNumber().Uint32Value(),
               info[2].ToNumber().Uint32Value(),
               info[3].ToNumber().Uint32Value());
}

void AngleWebGLContext::Uniform4ui(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 5 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  glUniform4ui(loc, info[1].ToNumber().Uint32Value(),
               info[2].ToNumber().Uint32Value(),
               info[3].ToNumber().Uint32Value(),
               info[4].ToNumber().Uint32Value());
}

void AngleWebGLContext::Uniform1fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count > 0) {
    glUniform1fv(loc, static_cast<GLsizei>(count), ptr);
  }
}

void AngleWebGLContext::Uniform2fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 2) {
    glUniform2fv(loc, static_cast<GLsizei>(count / 2), ptr);
  }
}

void AngleWebGLContext::Uniform3fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 3) {
    glUniform3fv(loc, static_cast<GLsizei>(count / 3), ptr);
  }
}

void AngleWebGLContext::Uniform4fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 4) {
    glUniform4fv(loc, static_cast<GLsizei>(count / 4), ptr);
  }
}

void AngleWebGLContext::Uniform1iv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLint> tmp;
  if (ExtractIntSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count > 0) {
    glUniform1iv(loc, static_cast<GLsizei>(count), ptr);
  }
}

void AngleWebGLContext::Uniform2iv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLint> tmp;
  if (ExtractIntSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 2) {
    glUniform2iv(loc, static_cast<GLsizei>(count / 2), ptr);
  }
}

void AngleWebGLContext::Uniform3iv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLint> tmp;
  if (ExtractIntSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 3) {
    glUniform3iv(loc, static_cast<GLsizei>(count / 3), ptr);
  }
}

void AngleWebGLContext::Uniform4iv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLint> tmp;
  if (ExtractIntSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 4) {
    glUniform4iv(loc, static_cast<GLsizei>(count / 4), ptr);
  }
}

void AngleWebGLContext::Uniform1uiv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLuint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLuint> tmp;
  if (ExtractUintSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count > 0) {
    glUniform1uiv(loc, static_cast<GLsizei>(count), ptr);
  }
}

void AngleWebGLContext::Uniform2uiv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLuint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLuint> tmp;
  if (ExtractUintSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 2) {
    glUniform2uiv(loc, static_cast<GLsizei>(count / 2), ptr);
  }
}

void AngleWebGLContext::Uniform3uiv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLuint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLuint> tmp;
  if (ExtractUintSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 3) {
    glUniform3uiv(loc, static_cast<GLsizei>(count / 3), ptr);
  }
}

void AngleWebGLContext::Uniform4uiv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || !is_es3_ || info.Length() < 2 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLuint* ptr = nullptr;
  size_t count = 0;
  std::vector<GLuint> tmp;
  if (ExtractUintSequence(info, 1, 2, 3, &ptr, &count, &tmp) && count >= 4) {
    glUniform4uiv(loc, static_cast<GLsizei>(count / 4), ptr);
  }
}

void AngleWebGLContext::UniformMatrix2fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 3 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLboolean transpose = info[1].ToBoolean().Value() ? GL_TRUE : GL_FALSE;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 2, 3, 4, &ptr, &count, &tmp) && count >= 4) {
    glUniformMatrix2fv(loc, static_cast<GLsizei>(count / 4), transpose, ptr);
  }
}

void AngleWebGLContext::UniformMatrix3fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 3 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLboolean transpose = info[1].ToBoolean().Value() ? GL_TRUE : GL_FALSE;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 2, 3, 4, &ptr, &count, &tmp) && count >= 9) {
    glUniformMatrix3fv(loc, static_cast<GLsizei>(count / 9), transpose, ptr);
  }
}

void AngleWebGLContext::UniformMatrix4fv(const Napi::CallbackInfo& info) {
  GLint loc = -1;
  if (!MakeCurrent() || info.Length() < 3 ||
      !UnwrapUniformLocation(info.Env(), info[0], &loc))
    return;
  const GLboolean transpose = info[1].ToBoolean().Value() ? GL_TRUE : GL_FALSE;
  const float* ptr = nullptr;
  size_t count = 0;
  std::vector<float> tmp;
  if (ExtractFloatSequence(info, 2, 3, 4, &ptr, &count, &tmp) && count >= 16) {
    glUniformMatrix4fv(loc, static_cast<GLsizei>(count / 16), transpose, ptr);
  }
}

// ---- Textures & Pixel Store ----

Napi::Value AngleWebGLContext::CreateTexture(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return env.Null();
  GLuint id = 0;
  glGenTextures(1, &id);
  return WrapGlHandle(env, kTextureTag, id);
}

void AngleWebGLContext::ActiveTexture(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glActiveTexture(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::BindTexture(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[1], kTextureTag, &id)) return;
  glBindTexture(info[0].ToNumber().Uint32Value(), id);
}

void AngleWebGLContext::TexImage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const size_t n = info.Length();

  // 6-argument convenience overload: (target, level, internalformat, format, type, source)
  if (n == 6 && info[5].IsObject() && !info[5].IsNull()) {
    const GLenum target = info[0].ToNumber().Uint32Value();
    const GLint level = info[1].ToNumber().Int32Value();
    GLint internalformat = info[2].ToNumber().Int32Value();
    const GLenum format = info[3].ToNumber().Uint32Value();
    const GLenum type = NormalizeTexType(info[4].ToNumber().Uint32Value());
    if (is_es3_) internalformat = NormalizeInternalFormat(internalformat, type);

    Napi::Object src_obj = info[5].As<Napi::Object>();
    if (!src_obj.Has("width") || !src_obj.Has("height") || !src_obj.Has("data"))
      return;
    const GLsizei w = src_obj.Get("width").ToNumber().Int32Value();
    const GLsizei h = src_obj.Get("height").ToNumber().Int32Value();
    BufferSlice slice;
    if (!ExtractBufferView(src_obj.Get("data"), &slice)) return;
    std::vector<uint8_t> scratch;
    const void* pixels = MaybeTransformUnpackPixels(
        slice.data, slice.byte_length, w, h, format, type, unpack_flip_y_,
        unpack_premultiply_alpha_, unpack_alignment_, &scratch);
    glTexImage2D(target, level, internalformat, w, h, 0, format, type, pixels);
    return;
  }

  // Standard 9-arg / WebGL2 10-arg overload:
  // (target, level, internalformat, width, height, border, format, type, pixels[, srcOffset])
  if (n < 9) return;
  const GLenum target = info[0].ToNumber().Uint32Value();
  const GLint level = info[1].ToNumber().Int32Value();
  GLint internalformat = info[2].ToNumber().Int32Value();
  const GLsizei width = info[3].ToNumber().Int32Value();
  const GLsizei height = info[4].ToNumber().Int32Value();
  const GLint border = info[5].ToNumber().Int32Value();
  const GLenum format = info[6].ToNumber().Uint32Value();
  const GLenum type = NormalizeTexType(info[7].ToNumber().Uint32Value());
  if (is_es3_) internalformat = NormalizeInternalFormat(internalformat, type);

  if (info[8].IsNull() || info[8].IsUndefined()) {
    glTexImage2D(target, level, internalformat, width, height, border, format,
                 type, nullptr);
    return;
  }
  if (info[8].IsNumber()) {
    // WebGL2 PBO byte offset when PIXEL_UNPACK_BUFFER is bound.
    const uintptr_t pbo_off =
        static_cast<uintptr_t>(info[8].As<Napi::Number>().Int64Value());
    glTexImage2D(target, level, internalformat, width, height, border, format,
                 type, reinterpret_cast<const void*>(pbo_off));
    return;
  }

  BufferSlice slice;
  if (!ExtractBufferView(info[8], &slice)) return;
  if (!ApplyOptionalRange(info, 9, 99, &slice)) return;
  std::vector<uint8_t> scratch;
  const void* pixels = MaybeTransformUnpackPixels(
      slice.data, slice.byte_length, width, height, format, type,
      unpack_flip_y_, unpack_premultiply_alpha_, unpack_alignment_, &scratch);
  glTexImage2D(target, level, internalformat, width, height, border, format,
               type, pixels);
}

void AngleWebGLContext::TexSubImage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const size_t n = info.Length();

  // 7-argument convenience overload: (target, level, xoffset, yoffset, format, type, source)
  if (n == 7 && info[6].IsObject() && !info[6].IsNull()) {
    const GLenum target = info[0].ToNumber().Uint32Value();
    const GLint level = info[1].ToNumber().Int32Value();
    const GLint xoff = info[2].ToNumber().Int32Value();
    const GLint yoff = info[3].ToNumber().Int32Value();
    const GLenum format = info[4].ToNumber().Uint32Value();
    const GLenum type = NormalizeTexType(info[5].ToNumber().Uint32Value());
    Napi::Object src_obj = info[6].As<Napi::Object>();
    if (!src_obj.Has("width") || !src_obj.Has("height") || !src_obj.Has("data"))
      return;
    const GLsizei w = src_obj.Get("width").ToNumber().Int32Value();
    const GLsizei h = src_obj.Get("height").ToNumber().Int32Value();
    BufferSlice slice;
    if (!ExtractBufferView(src_obj.Get("data"), &slice)) return;
    std::vector<uint8_t> scratch;
    const void* pixels = MaybeTransformUnpackPixels(
        slice.data, slice.byte_length, w, h, format, type, unpack_flip_y_,
        unpack_premultiply_alpha_, unpack_alignment_, &scratch);
    glTexSubImage2D(target, level, xoff, yoff, w, h, format, type, pixels);
    return;
  }

  if (n < 9) return;
  const GLenum target = info[0].ToNumber().Uint32Value();
  const GLint level = info[1].ToNumber().Int32Value();
  const GLint xoff = info[2].ToNumber().Int32Value();
  const GLint yoff = info[3].ToNumber().Int32Value();
  const GLsizei width = info[4].ToNumber().Int32Value();
  const GLsizei height = info[5].ToNumber().Int32Value();
  const GLenum format = info[6].ToNumber().Uint32Value();
  const GLenum type = NormalizeTexType(info[7].ToNumber().Uint32Value());

  if (info[8].IsNull() || info[8].IsUndefined()) {
    glTexSubImage2D(target, level, xoff, yoff, width, height, format, type,
                    nullptr);
    return;
  }
  if (info[8].IsNumber()) {
    const uintptr_t pbo_off =
        static_cast<uintptr_t>(info[8].As<Napi::Number>().Int64Value());
    glTexSubImage2D(target, level, xoff, yoff, width, height, format, type,
                    reinterpret_cast<const void*>(pbo_off));
    return;
  }

  BufferSlice slice;
  if (!ExtractBufferView(info[8], &slice)) return;
  if (!ApplyOptionalRange(info, 9, 99, &slice)) return;
  std::vector<uint8_t> scratch;
  const void* pixels = MaybeTransformUnpackPixels(
      slice.data, slice.byte_length, width, height, format, type,
      unpack_flip_y_, unpack_premultiply_alpha_, unpack_alignment_, &scratch);
  glTexSubImage2D(target, level, xoff, yoff, width, height, format, type,
                  pixels);
}

void AngleWebGLContext::TexStorage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 5) return;
  glTexStorage2D(info[0].ToNumber().Uint32Value(),
                 info[1].ToNumber().Int32Value(),
                 info[2].ToNumber().Uint32Value(),
                 info[3].ToNumber().Int32Value(),
                 info[4].ToNumber().Int32Value());
}

void AngleWebGLContext::CopyTexImage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 8) return;
  glCopyTexImage2D(info[0].ToNumber().Uint32Value(),
                   info[1].ToNumber().Int32Value(),
                   info[2].ToNumber().Uint32Value(),
                   info[3].ToNumber().Int32Value(),
                   info[4].ToNumber().Int32Value(),
                   info[5].ToNumber().Int32Value(),
                   info[6].ToNumber().Int32Value(),
                   info[7].ToNumber().Int32Value());
}

void AngleWebGLContext::CopyTexSubImage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 8) return;
  glCopyTexSubImage2D(info[0].ToNumber().Uint32Value(),
                      info[1].ToNumber().Int32Value(),
                      info[2].ToNumber().Int32Value(),
                      info[3].ToNumber().Int32Value(),
                      info[4].ToNumber().Int32Value(),
                      info[5].ToNumber().Int32Value(),
                      info[6].ToNumber().Int32Value(),
                      info[7].ToNumber().Int32Value());
}

void AngleWebGLContext::TexParameteri(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  glTexParameteri(info[0].ToNumber().Uint32Value(),
                  info[1].ToNumber().Uint32Value(),
                  info[2].ToNumber().Int32Value());
}

void AngleWebGLContext::TexParameterf(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  glTexParameterf(info[0].ToNumber().Uint32Value(),
                  info[1].ToNumber().Uint32Value(),
                  info[2].ToNumber().FloatValue());
}

void AngleWebGLContext::GenerateMipmap(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  glGenerateMipmap(info[0].ToNumber().Uint32Value());
}

void AngleWebGLContext::PixelStorei(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  const uint32_t pname = info[0].ToNumber().Uint32Value();
  if (pname == kUnpackFlipYWebGL) {
    unpack_flip_y_ = info[1].ToBoolean().Value();
    return;
  }
  if (pname == kUnpackPremultiplyAlphaWebGL) {
    unpack_premultiply_alpha_ = info[1].ToBoolean().Value();
    return;
  }
  if (pname == kUnpackColorspaceConversionWebGL) {
    unpack_colorspace_ = info[1].ToNumber().Uint32Value();
    return;
  }
  const GLint param = info[1].ToNumber().Int32Value();
  if (pname == GL_UNPACK_ALIGNMENT) unpack_alignment_ = param;
  glPixelStorei(pname, param);
}

void AngleWebGLContext::DeleteTexture(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kTextureTag);
  if (h && h->id) {
    glDeleteTextures(1, &h->id);
    h->id = 0;
  }
}

Napi::Value AngleWebGLContext::IsTexture(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kTextureTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsTexture(id) == GL_TRUE);
}

// ---- Framebuffers & Renderbuffers ----

Napi::Value AngleWebGLContext::CreateFramebuffer(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return env.Null();
  GLuint id = 0;
  glGenFramebuffers(1, &id);
  return WrapGlHandle(env, kFramebufferTag, id);
}

void AngleWebGLContext::BindFramebuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  const GLenum target = info[0].ToNumber().Uint32Value();
  GLuint fb = 0;
  if (!UnwrapGlHandle(info.Env(), info[1], kFramebufferTag, &fb)) return;

  const GLuint actual = fb ? fb : ActiveDefaultFBO();
  if (target == GL_FRAMEBUFFER) {
    bound_draw_fbo_ = fb;
    bound_read_fbo_ = fb;
    glBindFramebuffer(GL_FRAMEBUFFER, actual);
  } else if (target == GL_DRAW_FRAMEBUFFER) {
    bound_draw_fbo_ = fb;
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, actual);
  } else if (target == GL_READ_FRAMEBUFFER) {
    bound_read_fbo_ = fb;
    glBindFramebuffer(GL_READ_FRAMEBUFFER, actual);
  } else {
    glBindFramebuffer(target, actual);
  }
}

void AngleWebGLContext::FramebufferTexture2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 5) return;
  GLuint tex = 0;
  if (!UnwrapGlHandle(info.Env(), info[3], kTextureTag, &tex)) return;
  glFramebufferTexture2D(info[0].ToNumber().Uint32Value(),
                         info[1].ToNumber().Uint32Value(),
                         info[2].ToNumber().Uint32Value(), tex,
                         info[4].ToNumber().Int32Value());
}

void AngleWebGLContext::FramebufferRenderbuffer(
    const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  GLuint rbo = 0;
  if (!UnwrapGlHandle(info.Env(), info[3], kRenderbufferTag, &rbo)) return;
  glFramebufferRenderbuffer(info[0].ToNumber().Uint32Value(),
                            info[1].ToNumber().Uint32Value(),
                            info[2].ToNumber().Uint32Value(), rbo);
}

Napi::Value AngleWebGLContext::CheckFramebufferStatus(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Number::New(env, 0);
  return Napi::Number::New(
      env, glCheckFramebufferStatus(info[0].ToNumber().Uint32Value()));
}

void AngleWebGLContext::DeleteFramebuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kFramebufferTag);
  if (h && h->id) {
    const GLuint id = h->id;
    bool rebind = false;
    if (bound_draw_fbo_ == id) {
      bound_draw_fbo_ = 0;
      rebind = true;
    }
    if (bound_read_fbo_ == id) {
      bound_read_fbo_ = 0;
      rebind = true;
    }
    glDeleteFramebuffers(1, &h->id);
    h->id = 0;
    if (rebind) SyncFramebufferBindings();
  }
}

Napi::Value AngleWebGLContext::IsFramebuffer(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kFramebufferTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsFramebuffer(id) == GL_TRUE);
}

void AngleWebGLContext::DrawBuffers(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 1 || !info[0].IsArray())
    return;
  Napi::Array arr = info[0].As<Napi::Array>();
  std::vector<GLenum> bufs(arr.Length());
  for (uint32_t i = 0; i < arr.Length(); ++i) {
    GLenum b = arr.Get(i).ToNumber().Uint32Value();
    // WebGL default framebuffer uses GL_BACK, but our virtual default FBO uses COLOR_ATTACHMENT0.
    if (b == GL_BACK && bound_draw_fbo_ == 0) b = GL_COLOR_ATTACHMENT0;
    bufs[i] = b;
  }
  glDrawBuffers(static_cast<GLsizei>(bufs.size()), bufs.data());
}

void AngleWebGLContext::ReadBuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 1) return;
  GLenum src = info[0].ToNumber().Uint32Value();
  if (src == GL_BACK && bound_read_fbo_ == 0) src = GL_COLOR_ATTACHMENT0;
  glReadBuffer(src);
}

void AngleWebGLContext::BlitFramebuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 10) return;
  glBlitFramebuffer(
      info[0].ToNumber().Int32Value(), info[1].ToNumber().Int32Value(),
      info[2].ToNumber().Int32Value(), info[3].ToNumber().Int32Value(),
      info[4].ToNumber().Int32Value(), info[5].ToNumber().Int32Value(),
      info[6].ToNumber().Int32Value(), info[7].ToNumber().Int32Value(),
      info[8].ToNumber().Uint32Value(), info[9].ToNumber().Uint32Value());
}

Napi::Value AngleWebGLContext::CreateRenderbuffer(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return env.Null();
  GLuint id = 0;
  glGenRenderbuffers(1, &id);
  return WrapGlHandle(env, kRenderbufferTag, id);
}

void AngleWebGLContext::BindRenderbuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 2) return;
  GLuint id = 0;
  if (!UnwrapGlHandle(info.Env(), info[1], kRenderbufferTag, &id)) return;
  glBindRenderbuffer(info[0].ToNumber().Uint32Value(), id);
}

void AngleWebGLContext::RenderbufferStorage(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  GLenum internalformat = info[1].ToNumber().Uint32Value();
  if (is_es3_ && internalformat == GL_DEPTH_STENCIL) {
    internalformat = GL_DEPTH24_STENCIL8;
  }
  glRenderbufferStorage(info[0].ToNumber().Uint32Value(), internalformat,
                        info[2].ToNumber().Int32Value(),
                        info[3].ToNumber().Int32Value());
}

void AngleWebGLContext::RenderbufferStorageMultisample(
    const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 5) return;
  GLenum internalformat = info[2].ToNumber().Uint32Value();
  if (internalformat == GL_DEPTH_STENCIL) internalformat = GL_DEPTH24_STENCIL8;
  glRenderbufferStorageMultisample(
      info[0].ToNumber().Uint32Value(), info[1].ToNumber().Int32Value(),
      internalformat, info[3].ToNumber().Int32Value(),
      info[4].ToNumber().Int32Value());
}

void AngleWebGLContext::DeleteRenderbuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapGlHandlePtr(info.Env(), info[0], kRenderbufferTag);
  if (h && h->id) {
    glDeleteRenderbuffers(1, &h->id);
    h->id = 0;
  }
}

Napi::Value AngleWebGLContext::IsRenderbuffer(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return Napi::Boolean::New(env, false);
  GLuint id = 0;
  if (!UnwrapGlHandle(env, info[0], kRenderbufferTag, &id, false))
    return Napi::Boolean::New(env, false);
  return Napi::Boolean::New(env, glIsRenderbuffer(id) == GL_TRUE);
}

// ---- Drawing ----

void AngleWebGLContext::DrawArrays(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  glDrawArrays(info[0].ToNumber().Uint32Value(), info[1].ToNumber().Int32Value(),
               info[2].ToNumber().Int32Value());
}

void AngleWebGLContext::DrawElements(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 4) return;
  const uintptr_t offset =
      static_cast<uintptr_t>(info[3].ToNumber().Int64Value());
  glDrawElements(info[0].ToNumber().Uint32Value(),
                 info[1].ToNumber().Int32Value(),
                 info[2].ToNumber().Uint32Value(),
                 reinterpret_cast<const void*>(offset));
}

void AngleWebGLContext::DrawArraysInstanced(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 4) return;
  glDrawArraysInstanced(info[0].ToNumber().Uint32Value(),
                        info[1].ToNumber().Int32Value(),
                        info[2].ToNumber().Int32Value(),
                        info[3].ToNumber().Int32Value());
}

void AngleWebGLContext::DrawElementsInstanced(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || !is_es3_ || info.Length() < 5) return;
  const uintptr_t offset =
      static_cast<uintptr_t>(info[3].ToNumber().Int64Value());
  glDrawElementsInstanced(info[0].ToNumber().Uint32Value(),
                          info[1].ToNumber().Int32Value(),
                          info[2].ToNumber().Uint32Value(),
                          reinterpret_cast<const void*>(offset),
                          info[4].ToNumber().Int32Value());
}

// ---- Queries, Extensions, Sync, ReadPixels ----

Napi::Value AngleWebGLContext::GetParameter(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  const uint32_t pname = info[0].ToNumber().Uint32Value();

  // WebGL-specific pixel store & debug queries
  switch (pname) {
    case kUnpackFlipYWebGL:
      return Napi::Boolean::New(env, unpack_flip_y_);
    case kUnpackPremultiplyAlphaWebGL:
      return Napi::Boolean::New(env, unpack_premultiply_alpha_);
    case kUnpackColorspaceConversionWebGL:
      return Napi::Number::New(env, unpack_colorspace_);
    case GL_VENDOR:
    case kUnmaskedVendorWebGL: {
      const char* s = reinterpret_cast<const char*>(glGetString(GL_VENDOR));
      return Napi::String::New(env, s ? s : "Google Inc. (ANGLE)");
    }
    case GL_RENDERER:
    case kUnmaskedRendererWebGL: {
      const char* s = reinterpret_cast<const char*>(glGetString(GL_RENDERER));
      return Napi::String::New(env, s ? s : "ANGLE");
    }
    case GL_VERSION: {
      const char* s = reinterpret_cast<const char*>(glGetString(GL_VERSION));
      std::string ver = is_es3_ ? "WebGL 2.0 (" : "WebGL 1.0 (";
      ver += (s ? s : "OpenGL ES");
      ver += ")";
      return Napi::String::New(env, ver);
    }
    case GL_SHADING_LANGUAGE_VERSION: {
      const char* s =
          reinterpret_cast<const char*>(glGetString(GL_SHADING_LANGUAGE_VERSION));
      std::string ver =
          is_es3_ ? "WebGL GLSL ES 3.00 (" : "WebGL GLSL ES 1.00 (";
      ver += (s ? s : "OpenGL ES GLSL ES");
      ver += ")";
      return Napi::String::New(env, ver);
    }

    // Virtualized default framebuffer bindings
    case GL_FRAMEBUFFER_BINDING:  // also GL_DRAW_FRAMEBUFFER_BINDING
      return bound_draw_fbo_ ? WrapGlHandle(env, kFramebufferTag, bound_draw_fbo_)
                             : env.Null();
    case GL_READ_FRAMEBUFFER_BINDING:
      return bound_read_fbo_ ? WrapGlHandle(env, kFramebufferTag, bound_read_fbo_)
                             : env.Null();

    // Object handle bindings
    case GL_CURRENT_PROGRAM: {
      GLint id = 0;
      glGetIntegerv(GL_CURRENT_PROGRAM, &id);
      return id ? WrapGlHandle(env, kProgramTag, static_cast<GLuint>(id))
                : env.Null();
    }
    case GL_ARRAY_BUFFER_BINDING:
    case GL_ELEMENT_ARRAY_BUFFER_BINDING:
    case GL_UNIFORM_BUFFER_BINDING:
    case GL_COPY_READ_BUFFER_BINDING:
    case GL_COPY_WRITE_BUFFER_BINDING:
    case GL_PIXEL_PACK_BUFFER_BINDING:
    case GL_PIXEL_UNPACK_BUFFER_BINDING:
    case GL_TRANSFORM_FEEDBACK_BUFFER_BINDING: {
      GLint id = 0;
      glGetIntegerv(pname, &id);
      return id ? WrapGlHandle(env, kBufferTag, static_cast<GLuint>(id))
                : env.Null();
    }
    case GL_RENDERBUFFER_BINDING: {
      GLint id = 0;
      glGetIntegerv(GL_RENDERBUFFER_BINDING, &id);
      return id ? WrapGlHandle(env, kRenderbufferTag, static_cast<GLuint>(id))
                : env.Null();
    }
    case GL_TEXTURE_BINDING_2D:
    case GL_TEXTURE_BINDING_CUBE_MAP:
    case GL_TEXTURE_BINDING_3D:
    case GL_TEXTURE_BINDING_2D_ARRAY: {
      GLint id = 0;
      glGetIntegerv(pname, &id);
      return id ? WrapGlHandle(env, kTextureTag, static_cast<GLuint>(id))
                : env.Null();
    }
    case GL_VERTEX_ARRAY_BINDING: {
      GLint id = 0;
      glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &id);
      return id ? WrapGlHandle(env, kVertexArrayTag, static_cast<GLuint>(id))
                : env.Null();
    }

    // Boolean parameters
    case GL_BLEND:
    case GL_CULL_FACE:
    case GL_DEPTH_TEST:
    case GL_DEPTH_WRITEMASK:
    case GL_DITHER:
    case GL_POLYGON_OFFSET_FILL:
    case GL_SAMPLE_ALPHA_TO_COVERAGE:
    case GL_SAMPLE_COVERAGE:
    case GL_SAMPLE_COVERAGE_INVERT:
    case GL_SCISSOR_TEST:
    case GL_STENCIL_TEST:
    case GL_RASTERIZER_DISCARD: {
      GLboolean v = GL_FALSE;
      glGetBooleanv(pname, &v);
      return Napi::Boolean::New(env, v != GL_FALSE);
    }
    case GL_COLOR_WRITEMASK: {
      GLboolean v[4] = {GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE};
      glGetBooleanv(GL_COLOR_WRITEMASK, v);
      Napi::Array arr = Napi::Array::New(env, 4);
      for (uint32_t i = 0; i < 4; ++i)
        arr.Set(i, Napi::Boolean::New(env, v[i] != GL_FALSE));
      return arr;
    }

    // Scalar float parameters
    case GL_DEPTH_CLEAR_VALUE:
    case GL_LINE_WIDTH:
    case GL_POLYGON_OFFSET_FACTOR:
    case GL_POLYGON_OFFSET_UNITS:
    case GL_SAMPLE_COVERAGE_VALUE:
    case GL_MAX_TEXTURE_LOD_BIAS:
    case kMaxTextureMaxAnisotropyExt: {
      GLfloat v = 0.0f;
      glGetFloatv(pname, &v);
      return Napi::Number::New(env, v);
    }

    // Float2 parameters
    case GL_ALIASED_LINE_WIDTH_RANGE:
    case GL_ALIASED_POINT_SIZE_RANGE:
    case GL_DEPTH_RANGE: {
      auto arr = Napi::Float32Array::New(env, 2);
      glGetFloatv(pname, arr.Data());
      return arr;
    }

    // Float4 parameters
    case GL_BLEND_COLOR:
    case GL_COLOR_CLEAR_VALUE: {
      auto arr = Napi::Float32Array::New(env, 4);
      glGetFloatv(pname, arr.Data());
      return arr;
    }

    // Int2 parameters
    case GL_MAX_VIEWPORT_DIMS: {
      auto arr = Napi::Int32Array::New(env, 2);
      glGetIntegerv(pname, reinterpret_cast<GLint*>(arr.Data()));
      return arr;
    }

    // Int4 parameters
    case GL_SCISSOR_BOX:
    case GL_VIEWPORT: {
      auto arr = Napi::Int32Array::New(env, 4);
      glGetIntegerv(pname, reinterpret_cast<GLint*>(arr.Data()));
      return arr;
    }

    case GL_COMPRESSED_TEXTURE_FORMATS: {
      GLint num = 0;
      glGetIntegerv(GL_NUM_COMPRESSED_TEXTURE_FORMATS, &num);
      auto arr = Napi::Uint32Array::New(env, static_cast<size_t>(std::max(0, num)));
      if (num > 0) {
        glGetIntegerv(GL_COMPRESSED_TEXTURE_FORMATS,
                      reinterpret_cast<GLint*>(arr.Data()));
      }
      return arr;
    }

    default: {
      GLint v = 0;
      glGetIntegerv(pname, &v);
      return Napi::Number::New(env, v);
    }
  }
}

Napi::Value AngleWebGLContext::GetError(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return Napi::Number::New(env, kContextLostWebGL);
  return Napi::Number::New(env, glGetError());
}

Napi::Value AngleWebGLContext::GetExtension(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  const std::string name = info[0].ToString().Utf8Value();
  Napi::Object self = info.This().As<Napi::Object>();

  if (name == "EXT_color_buffer_float") {
    if (is_es3_ && HasGlExtension("GL_EXT_color_buffer_float"))
      return Napi::Object::New(env);
    return env.Null();
  }
  if (name == "EXT_color_buffer_half_float") {
    if (HasGlExtension("GL_EXT_color_buffer_half_float") ||
        HasGlExtension("GL_EXT_color_buffer_float")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("RGBA16F_EXT", Napi::Number::New(env, GL_RGBA16F));
      ext.Set("RGB16F_EXT", Napi::Number::New(env, GL_RGB16F));
      ext.Set("FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE_EXT",
              Napi::Number::New(env, kFramebufferAttachmentComponentTypeExt));
      ext.Set("UNSIGNED_NORMALIZED_EXT",
              Napi::Number::New(env, kUnsignedNormalizedExt));
      return ext;
    }
    return env.Null();
  }
  if (name == "EXT_float_blend") {
    if (HasGlExtension("GL_EXT_float_blend")) return Napi::Object::New(env);
    return env.Null();
  }
  if (name == "OES_texture_float_linear") {
    if (HasGlExtension("GL_OES_texture_float_linear"))
      return Napi::Object::New(env);
    return env.Null();
  }
  if (name == "OES_texture_half_float_linear") {
    if (is_es3_ || HasGlExtension("GL_OES_texture_half_float_linear"))
      return Napi::Object::New(env);
    return env.Null();
  }
  if (name == "OES_texture_float") {
    if (is_es3_ || HasGlExtension("GL_OES_texture_float"))
      return Napi::Object::New(env);
    return env.Null();
  }
  if (name == "OES_texture_half_float") {
    if (is_es3_ || HasGlExtension("GL_OES_texture_half_float")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("HALF_FLOAT_OES", Napi::Number::New(env, kHalfFloatOes));
      return ext;
    }
    return env.Null();
  }
  if (name == "OES_element_index_uint") {
    if (is_es3_ || HasGlExtension("GL_OES_element_index_uint"))
      return Napi::Object::New(env);
    return env.Null();
  }
  if (name == "OES_standard_derivatives") {
    if (is_es3_ || HasGlExtension("GL_OES_standard_derivatives")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("FRAGMENT_SHADER_DERIVATIVE_HINT_OES",
              Napi::Number::New(env, kFragmentShaderDerivativeHintOes));
      return ext;
    }
    return env.Null();
  }
  if (name == "OES_vertex_array_object") {
    if (!is_es3_) return env.Null();
    Napi::Object ext = Napi::Object::New(env);
    ext.Set("VERTEX_ARRAY_BINDING_OES",
            Napi::Number::New(env, GL_VERTEX_ARRAY_BINDING));
    ext.Set("createVertexArrayOES",
            BindSelfMethod(env, self, "createVertexArray"));
    ext.Set("deleteVertexArrayOES",
            BindSelfMethod(env, self, "deleteVertexArray"));
    ext.Set("isVertexArrayOES", BindSelfMethod(env, self, "isVertexArray"));
    ext.Set("bindVertexArrayOES", BindSelfMethod(env, self, "bindVertexArray"));
    return ext;
  }
  if (name == "ANGLE_instanced_arrays") {
    if (!is_es3_) return env.Null();
    Napi::Object ext = Napi::Object::New(env);
    ext.Set("VERTEX_ATTRIB_ARRAY_DIVISOR_ANGLE",
            Napi::Number::New(env, GL_VERTEX_ATTRIB_ARRAY_DIVISOR));
    ext.Set("drawArraysInstancedANGLE",
            BindSelfMethod(env, self, "drawArraysInstanced"));
    ext.Set("drawElementsInstancedANGLE",
            BindSelfMethod(env, self, "drawElementsInstanced"));
    ext.Set("vertexAttribDivisorANGLE",
            BindSelfMethod(env, self, "vertexAttribDivisor"));
    return ext;
  }
  if (name == "WEBGL_draw_buffers") {
    if (!is_es3_) return env.Null();
    Napi::Object ext = Napi::Object::New(env);
    for (int i = 0; i < 8; ++i) {
      ext.Set("COLOR_ATTACHMENT" + std::to_string(i) + "_WEBGL",
              Napi::Number::New(env, GL_COLOR_ATTACHMENT0 + i));
      ext.Set("DRAW_BUFFER" + std::to_string(i) + "_WEBGL",
              Napi::Number::New(env, GL_DRAW_BUFFER0 + i));
    }
    ext.Set("MAX_COLOR_ATTACHMENTS_WEBGL",
            Napi::Number::New(env, GL_MAX_COLOR_ATTACHMENTS));
    ext.Set("MAX_DRAW_BUFFERS_WEBGL",
            Napi::Number::New(env, GL_MAX_DRAW_BUFFERS));
    ext.Set("drawBuffersWEBGL", BindSelfMethod(env, self, "drawBuffers"));
    return ext;
  }
  if (name == "EXT_texture_filter_anisotropic" ||
      name == "WEBKIT_EXT_texture_filter_anisotropic") {
    if (HasGlExtension("GL_EXT_texture_filter_anisotropic")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("TEXTURE_MAX_ANISOTROPY_EXT",
              Napi::Number::New(env, kTextureMaxAnisotropyExt));
      ext.Set("MAX_TEXTURE_MAX_ANISOTROPY_EXT",
              Napi::Number::New(env, kMaxTextureMaxAnisotropyExt));
      return ext;
    }
    return env.Null();
  }
  if (name == "WEBGL_debug_renderer_info") {
    Napi::Object ext = Napi::Object::New(env);
    ext.Set("UNMASKED_VENDOR_WEBGL",
            Napi::Number::New(env, kUnmaskedVendorWebGL));
    ext.Set("UNMASKED_RENDERER_WEBGL",
            Napi::Number::New(env, kUnmaskedRendererWebGL));
    return ext;
  }
  if (name == "WEBGL_depth_texture") {
    if (is_es3_ || HasGlExtension("GL_OES_depth_texture")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("UNSIGNED_INT_24_8_WEBGL",
              Napi::Number::New(env, GL_UNSIGNED_INT_24_8));
      return ext;
    }
    return env.Null();
  }
  if (name == "EXT_blend_minmax") {
    if (is_es3_ || HasGlExtension("GL_EXT_blend_minmax")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("MIN_EXT", Napi::Number::New(env, GL_MIN));
      ext.Set("MAX_EXT", Napi::Number::New(env, GL_MAX));
      return ext;
    }
    return env.Null();
  }
  if (name == "EXT_sRGB") {
    if (is_es3_ || HasGlExtension("GL_EXT_sRGB")) {
      Napi::Object ext = Napi::Object::New(env);
      ext.Set("SRGB_EXT", Napi::Number::New(env, kSrgbExt));
      ext.Set("SRGB_ALPHA_EXT", Napi::Number::New(env, kSrgbAlphaExt));
      ext.Set("SRGB8_ALPHA8_EXT", Napi::Number::New(env, kSrgb8Alpha8Ext));
      ext.Set("FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING_EXT",
              Napi::Number::New(env, kFramebufferAttachmentColorEncodingExt));
      return ext;
    }
    return env.Null();
  }
  if (name == "EXT_shader_texture_lod" || name == "EXT_frag_depth") {
    return Napi::Object::New(env);
  }
  if (name == "WEBGL_lose_context") {
    Napi::Object ext = Napi::Object::New(env);
    ext.Set("loseContext", BindSelfMethod(env, self, "destroy"));
    ext.Set("restoreContext",
            Napi::Function::New(env, [](const Napi::CallbackInfo&) {}));
    return ext;
  }
  return env.Null();
}

Napi::Value AngleWebGLContext::GetSupportedExtensions(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent()) return env.Null();

  std::vector<const char*> exts;
  if (is_es3_) {
    if (HasGlExtension("GL_EXT_color_buffer_float"))
      exts.push_back("EXT_color_buffer_float");
    if (HasGlExtension("GL_EXT_color_buffer_half_float") ||
        HasGlExtension("GL_EXT_color_buffer_float"))
      exts.push_back("EXT_color_buffer_half_float");
    exts.push_back("OES_vertex_array_object");
    exts.push_back("ANGLE_instanced_arrays");
    exts.push_back("WEBGL_draw_buffers");
    exts.push_back("OES_texture_float");
    exts.push_back("OES_texture_half_float");
    exts.push_back("OES_texture_half_float_linear");
    exts.push_back("OES_element_index_uint");
    exts.push_back("OES_standard_derivatives");
    exts.push_back("WEBGL_depth_texture");
    exts.push_back("EXT_blend_minmax");
    exts.push_back("EXT_sRGB");
  }
  if (HasGlExtension("GL_OES_texture_float_linear"))
    exts.push_back("OES_texture_float_linear");
  if (HasGlExtension("GL_EXT_float_blend")) exts.push_back("EXT_float_blend");
  if (HasGlExtension("GL_EXT_texture_filter_anisotropic"))
    exts.push_back("EXT_texture_filter_anisotropic");
  exts.push_back("EXT_shader_texture_lod");
  exts.push_back("EXT_frag_depth");
  exts.push_back("WEBGL_debug_renderer_info");
  exts.push_back("WEBGL_lose_context");

  Napi::Array out = Napi::Array::New(env, exts.size());
  for (size_t i = 0; i < exts.size(); ++i) {
    out.Set(static_cast<uint32_t>(i), Napi::String::New(env, exts[i]));
  }
  return out;
}

void AngleWebGLContext::Finish(const Napi::CallbackInfo&) {
  if (!MakeCurrent()) return;
  glFinish();
}

void AngleWebGLContext::Flush(const Napi::CallbackInfo&) {
  if (!MakeCurrent()) return;
  glFlush();
}

void AngleWebGLContext::ReadPixels(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 7) return;
  const GLint x = info[0].ToNumber().Int32Value();
  const GLint y = info[1].ToNumber().Int32Value();
  const GLsizei width = info[2].ToNumber().Int32Value();
  const GLsizei height = info[3].ToNumber().Int32Value();
  const GLenum format = info[4].ToNumber().Uint32Value();
  const GLenum type = NormalizeTexType(info[5].ToNumber().Uint32Value());

  if (info[6].IsNumber()) {
    // WebGL2 PIXEL_PACK_BUFFER byte offset
    const uintptr_t pbo_off =
        static_cast<uintptr_t>(info[6].As<Napi::Number>().Int64Value());
    glReadPixels(x, y, width, height, format, type,
                 reinterpret_cast<void*>(pbo_off));
    return;
  }

  BufferSlice slice;
  if (!ExtractBufferView(info[6], &slice)) return;
  if (!ApplyOptionalRange(info, 7, 99, &slice)) return;
  glReadPixels(x, y, width, height, format, type, slice.data);
}

// ---- Class Registration & WebGL1/2 Constants ----

struct GlConstEntry {
  const char* name;
  uint32_t value;
};

const GlConstEntry kWebGLConstants[] = {
    // ClearBufferMask
    {"DEPTH_BUFFER_BIT", GL_DEPTH_BUFFER_BIT},
    {"STENCIL_BUFFER_BIT", GL_STENCIL_BUFFER_BIT},
    {"COLOR_BUFFER_BIT", GL_COLOR_BUFFER_BIT},
    // Primitives
    {"POINTS", GL_POINTS},
    {"LINES", GL_LINES},
    {"LINE_LOOP", GL_LINE_LOOP},
    {"LINE_STRIP", GL_LINE_STRIP},
    {"TRIANGLES", GL_TRIANGLES},
    {"TRIANGLE_STRIP", GL_TRIANGLE_STRIP},
    {"TRIANGLE_FAN", GL_TRIANGLE_FAN},
    // Blending factors & equations
    {"ZERO", GL_ZERO},
    {"ONE", GL_ONE},
    {"SRC_COLOR", GL_SRC_COLOR},
    {"ONE_MINUS_SRC_COLOR", GL_ONE_MINUS_SRC_COLOR},
    {"SRC_ALPHA", GL_SRC_ALPHA},
    {"ONE_MINUS_SRC_ALPHA", GL_ONE_MINUS_SRC_ALPHA},
    {"DST_ALPHA", GL_DST_ALPHA},
    {"ONE_MINUS_DST_ALPHA", GL_ONE_MINUS_DST_ALPHA},
    {"DST_COLOR", GL_DST_COLOR},
    {"ONE_MINUS_DST_COLOR", GL_ONE_MINUS_DST_COLOR},
    {"SRC_ALPHA_SATURATE", GL_SRC_ALPHA_SATURATE},
    {"CONSTANT_COLOR", GL_CONSTANT_COLOR},
    {"ONE_MINUS_CONSTANT_COLOR", GL_ONE_MINUS_CONSTANT_COLOR},
    {"CONSTANT_ALPHA", GL_CONSTANT_ALPHA},
    {"ONE_MINUS_CONSTANT_ALPHA", GL_ONE_MINUS_CONSTANT_ALPHA},
    {"FUNC_ADD", GL_FUNC_ADD},
    {"FUNC_SUBTRACT", GL_FUNC_SUBTRACT},
    {"FUNC_REVERSE_SUBTRACT", GL_FUNC_REVERSE_SUBTRACT},
    {"MIN", GL_MIN},
    {"MAX", GL_MAX},
    {"BLEND_EQUATION", GL_BLEND_EQUATION},
    {"BLEND_EQUATION_RGB", GL_BLEND_EQUATION_RGB},
    {"BLEND_EQUATION_ALPHA", GL_BLEND_EQUATION_ALPHA},
    {"BLEND_DST_RGB", GL_BLEND_DST_RGB},
    {"BLEND_SRC_RGB", GL_BLEND_SRC_RGB},
    {"BLEND_DST_ALPHA", GL_BLEND_DST_ALPHA},
    {"BLEND_SRC_ALPHA", GL_BLEND_SRC_ALPHA},
    {"BLEND_COLOR", GL_BLEND_COLOR},
    // Buffer objects
    {"ARRAY_BUFFER", GL_ARRAY_BUFFER},
    {"ELEMENT_ARRAY_BUFFER", GL_ELEMENT_ARRAY_BUFFER},
    {"ARRAY_BUFFER_BINDING", GL_ARRAY_BUFFER_BINDING},
    {"ELEMENT_ARRAY_BUFFER_BINDING", GL_ELEMENT_ARRAY_BUFFER_BINDING},
    {"UNIFORM_BUFFER", GL_UNIFORM_BUFFER},
    {"UNIFORM_BUFFER_BINDING", GL_UNIFORM_BUFFER_BINDING},
    {"COPY_READ_BUFFER", GL_COPY_READ_BUFFER},
    {"COPY_WRITE_BUFFER", GL_COPY_WRITE_BUFFER},
    {"PIXEL_PACK_BUFFER", GL_PIXEL_PACK_BUFFER},
    {"PIXEL_UNPACK_BUFFER", GL_PIXEL_UNPACK_BUFFER},
    {"TRANSFORM_FEEDBACK_BUFFER", GL_TRANSFORM_FEEDBACK_BUFFER},
    {"STREAM_DRAW", GL_STREAM_DRAW},
    {"STATIC_DRAW", GL_STATIC_DRAW},
    {"DYNAMIC_DRAW", GL_DYNAMIC_DRAW},
    {"STREAM_READ", GL_STREAM_READ},
    {"STATIC_READ", GL_STATIC_READ},
    {"DYNAMIC_READ", GL_DYNAMIC_READ},
    {"STREAM_COPY", GL_STREAM_COPY},
    {"STATIC_COPY", GL_STATIC_COPY},
    {"DYNAMIC_COPY", GL_DYNAMIC_COPY},
    {"BUFFER_SIZE", GL_BUFFER_SIZE},
    {"BUFFER_USAGE", GL_BUFFER_USAGE},
    // Cull face & front face
    {"FRONT", GL_FRONT},
    {"BACK", GL_BACK},
    {"FRONT_AND_BACK", GL_FRONT_AND_BACK},
    {"CW", GL_CW},
    {"CCW", GL_CCW},
    // Capabilities
    {"CULL_FACE", GL_CULL_FACE},
    {"BLEND", GL_BLEND},
    {"DITHER", GL_DITHER},
    {"STENCIL_TEST", GL_STENCIL_TEST},
    {"DEPTH_TEST", GL_DEPTH_TEST},
    {"SCISSOR_TEST", GL_SCISSOR_TEST},
    {"POLYGON_OFFSET_FILL", GL_POLYGON_OFFSET_FILL},
    {"SAMPLE_ALPHA_TO_COVERAGE", GL_SAMPLE_ALPHA_TO_COVERAGE},
    {"SAMPLE_COVERAGE", GL_SAMPLE_COVERAGE},
    {"RASTERIZER_DISCARD", GL_RASTERIZER_DISCARD},
    // Errors
    {"NO_ERROR", GL_NO_ERROR},
    {"INVALID_ENUM", GL_INVALID_ENUM},
    {"INVALID_VALUE", GL_INVALID_VALUE},
    {"INVALID_OPERATION", GL_INVALID_OPERATION},
    {"OUT_OF_MEMORY", GL_OUT_OF_MEMORY},
    {"INVALID_FRAMEBUFFER_OPERATION", GL_INVALID_FRAMEBUFFER_OPERATION},
    {"CONTEXT_LOST_WEBGL", kContextLostWebGL},
    // Depth / stencil functions & ops
    {"NEVER", GL_NEVER},
    {"LESS", GL_LESS},
    {"EQUAL", GL_EQUAL},
    {"LEQUAL", GL_LEQUAL},
    {"GREATER", GL_GREATER},
    {"NOTEQUAL", GL_NOTEQUAL},
    {"GEQUAL", GL_GEQUAL},
    {"ALWAYS", GL_ALWAYS},
    {"KEEP", GL_KEEP},
    {"REPLACE", GL_REPLACE},
    {"INCR", GL_INCR},
    {"DECR", GL_DECR},
    {"INVERT", GL_INVERT},
    {"INCR_WRAP", GL_INCR_WRAP},
    {"DECR_WRAP", GL_DECR_WRAP},
    // Data types
    {"BYTE", GL_BYTE},
    {"UNSIGNED_BYTE", GL_UNSIGNED_BYTE},
    {"SHORT", GL_SHORT},
    {"UNSIGNED_SHORT", GL_UNSIGNED_SHORT},
    {"INT", GL_INT},
    {"UNSIGNED_INT", GL_UNSIGNED_INT},
    {"FLOAT", GL_FLOAT},
    {"HALF_FLOAT", GL_HALF_FLOAT},
    {"UNSIGNED_SHORT_4_4_4_4", GL_UNSIGNED_SHORT_4_4_4_4},
    {"UNSIGNED_SHORT_5_5_5_1", GL_UNSIGNED_SHORT_5_5_5_1},
    {"UNSIGNED_SHORT_5_6_5", GL_UNSIGNED_SHORT_5_6_5},
    {"UNSIGNED_INT_2_10_10_10_REV", GL_UNSIGNED_INT_2_10_10_10_REV},
    {"UNSIGNED_INT_10F_11F_11F_REV", GL_UNSIGNED_INT_10F_11F_11F_REV},
    {"UNSIGNED_INT_5_9_9_9_REV", GL_UNSIGNED_INT_5_9_9_9_REV},
    {"UNSIGNED_INT_24_8", GL_UNSIGNED_INT_24_8},
    {"FLOAT_32_UNSIGNED_INT_24_8_REV", GL_FLOAT_32_UNSIGNED_INT_24_8_REV},
    // Pixel formats & sized internal formats
    {"DEPTH_COMPONENT", GL_DEPTH_COMPONENT},
    {"DEPTH_STENCIL", GL_DEPTH_STENCIL},
    {"ALPHA", GL_ALPHA},
    {"RGB", GL_RGB},
    {"RGBA", GL_RGBA},
    {"LUMINANCE", GL_LUMINANCE},
    {"LUMINANCE_ALPHA", GL_LUMINANCE_ALPHA},
    {"RED", GL_RED},
    {"RG", GL_RG},
    {"RED_INTEGER", GL_RED_INTEGER},
    {"RG_INTEGER", GL_RG_INTEGER},
    {"RGB_INTEGER", GL_RGB_INTEGER},
    {"RGBA_INTEGER", GL_RGBA_INTEGER},
    {"R8", GL_R8},
    {"RG8", GL_RG8},
    {"RGB8", GL_RGB8},
    {"RGBA8", GL_RGBA8},
    {"SRGB", GL_SRGB},
    {"SRGB8", GL_SRGB8},
    {"SRGB8_ALPHA8", GL_SRGB8_ALPHA8},
    {"R16F", GL_R16F},
    {"RG16F", GL_RG16F},
    {"RGB16F", GL_RGB16F},
    {"RGBA16F", GL_RGBA16F},
    {"R32F", GL_R32F},
    {"RG32F", GL_RG32F},
    {"RGB32F", GL_RGB32F},
    {"RGBA32F", GL_RGBA32F},
    {"R11F_G11F_B10F", GL_R11F_G11F_B10F},
    {"RGB10_A2", GL_RGB10_A2},
    {"RGBA4", GL_RGBA4},
    {"RGB5_A1", GL_RGB5_A1},
    {"RGB565", GL_RGB565},
    {"R8I", GL_R8I},
    {"R8UI", GL_R8UI},
    {"R16I", GL_R16I},
    {"R16UI", GL_R16UI},
    {"R32I", GL_R32I},
    {"R32UI", GL_R32UI},
    {"RG8I", GL_RG8I},
    {"RG8UI", GL_RG8UI},
    {"RG16I", GL_RG16I},
    {"RG16UI", GL_RG16UI},
    {"RG32I", GL_RG32I},
    {"RG32UI", GL_RG32UI},
    {"RGBA8I", GL_RGBA8I},
    {"RGBA8UI", GL_RGBA8UI},
    {"RGBA16I", GL_RGBA16I},
    {"RGBA16UI", GL_RGBA16UI},
    {"RGBA32I", GL_RGBA32I},
    {"RGBA32UI", GL_RGBA32UI},
    {"DEPTH_COMPONENT16", GL_DEPTH_COMPONENT16},
    {"DEPTH_COMPONENT24", GL_DEPTH_COMPONENT24},
    {"DEPTH_COMPONENT32F", GL_DEPTH_COMPONENT32F},
    {"DEPTH24_STENCIL8", GL_DEPTH24_STENCIL8},
    {"DEPTH32F_STENCIL8", GL_DEPTH32F_STENCIL8},
    {"STENCIL_INDEX8", GL_STENCIL_INDEX8},
    // Shaders & uniforms
    {"FRAGMENT_SHADER", GL_FRAGMENT_SHADER},
    {"VERTEX_SHADER", GL_VERTEX_SHADER},
    {"COMPILE_STATUS", GL_COMPILE_STATUS},
    {"LINK_STATUS", GL_LINK_STATUS},
    {"VALIDATE_STATUS", GL_VALIDATE_STATUS},
    {"DELETE_STATUS", GL_DELETE_STATUS},
    {"SHADER_TYPE", GL_SHADER_TYPE},
    {"ATTACHED_SHADERS", GL_ATTACHED_SHADERS},
    {"ACTIVE_UNIFORMS", GL_ACTIVE_UNIFORMS},
    {"ACTIVE_ATTRIBUTES", GL_ACTIVE_ATTRIBUTES},
    {"ACTIVE_UNIFORM_BLOCKS", GL_ACTIVE_UNIFORM_BLOCKS},
    {"CURRENT_PROGRAM", GL_CURRENT_PROGRAM},
    {"INVALID_INDEX", GL_INVALID_INDEX},
    {"LOW_FLOAT", GL_LOW_FLOAT},
    {"MEDIUM_FLOAT", GL_MEDIUM_FLOAT},
    {"HIGH_FLOAT", GL_HIGH_FLOAT},
    {"LOW_INT", GL_LOW_INT},
    {"MEDIUM_INT", GL_MEDIUM_INT},
    {"HIGH_INT", GL_HIGH_INT},
    {"FLOAT_VEC2", GL_FLOAT_VEC2},
    {"FLOAT_VEC3", GL_FLOAT_VEC3},
    {"FLOAT_VEC4", GL_FLOAT_VEC4},
    {"INT_VEC2", GL_INT_VEC2},
    {"INT_VEC3", GL_INT_VEC3},
    {"INT_VEC4", GL_INT_VEC4},
    {"UNSIGNED_INT_VEC2", GL_UNSIGNED_INT_VEC2},
    {"UNSIGNED_INT_VEC3", GL_UNSIGNED_INT_VEC3},
    {"UNSIGNED_INT_VEC4", GL_UNSIGNED_INT_VEC4},
    {"BOOL", GL_BOOL},
    {"BOOL_VEC2", GL_BOOL_VEC2},
    {"BOOL_VEC3", GL_BOOL_VEC3},
    {"BOOL_VEC4", GL_BOOL_VEC4},
    {"FLOAT_MAT2", GL_FLOAT_MAT2},
    {"FLOAT_MAT3", GL_FLOAT_MAT3},
    {"FLOAT_MAT4", GL_FLOAT_MAT4},
    {"SAMPLER_2D", GL_SAMPLER_2D},
    {"SAMPLER_CUBE", GL_SAMPLER_CUBE},
    {"SAMPLER_3D", GL_SAMPLER_3D},
    {"SAMPLER_2D_ARRAY", GL_SAMPLER_2D_ARRAY},
    {"SAMPLER_2D_SHADOW", GL_SAMPLER_2D_SHADOW},
    {"INT_SAMPLER_2D", GL_INT_SAMPLER_2D},
    {"UNSIGNED_INT_SAMPLER_2D", GL_UNSIGNED_INT_SAMPLER_2D},
    // Textures
    {"TEXTURE_2D", GL_TEXTURE_2D},
    {"TEXTURE_3D", GL_TEXTURE_3D},
    {"TEXTURE_2D_ARRAY", GL_TEXTURE_2D_ARRAY},
    {"TEXTURE_CUBE_MAP", GL_TEXTURE_CUBE_MAP},
    {"TEXTURE_CUBE_MAP_POSITIVE_X", GL_TEXTURE_CUBE_MAP_POSITIVE_X},
    {"TEXTURE_CUBE_MAP_NEGATIVE_X", GL_TEXTURE_CUBE_MAP_NEGATIVE_X},
    {"TEXTURE_CUBE_MAP_POSITIVE_Y", GL_TEXTURE_CUBE_MAP_POSITIVE_Y},
    {"TEXTURE_CUBE_MAP_NEGATIVE_Y", GL_TEXTURE_CUBE_MAP_NEGATIVE_Y},
    {"TEXTURE_CUBE_MAP_POSITIVE_Z", GL_TEXTURE_CUBE_MAP_POSITIVE_Z},
    {"TEXTURE_CUBE_MAP_NEGATIVE_Z", GL_TEXTURE_CUBE_MAP_NEGATIVE_Z},
    {"TEXTURE_BINDING_2D", GL_TEXTURE_BINDING_2D},
    {"TEXTURE_BINDING_CUBE_MAP", GL_TEXTURE_BINDING_CUBE_MAP},
    {"TEXTURE_BINDING_3D", GL_TEXTURE_BINDING_3D},
    {"TEXTURE_BINDING_2D_ARRAY", GL_TEXTURE_BINDING_2D_ARRAY},
    {"ACTIVE_TEXTURE", GL_ACTIVE_TEXTURE},
    {"TEXTURE_MAG_FILTER", GL_TEXTURE_MAG_FILTER},
    {"TEXTURE_MIN_FILTER", GL_TEXTURE_MIN_FILTER},
    {"TEXTURE_WRAP_S", GL_TEXTURE_WRAP_S},
    {"TEXTURE_WRAP_T", GL_TEXTURE_WRAP_T},
    {"TEXTURE_WRAP_R", GL_TEXTURE_WRAP_R},
    {"TEXTURE_BASE_LEVEL", GL_TEXTURE_BASE_LEVEL},
    {"TEXTURE_MAX_LEVEL", GL_TEXTURE_MAX_LEVEL},
    {"TEXTURE_MIN_LOD", GL_TEXTURE_MIN_LOD},
    {"TEXTURE_MAX_LOD", GL_TEXTURE_MAX_LOD},
    {"TEXTURE_COMPARE_MODE", GL_TEXTURE_COMPARE_MODE},
    {"TEXTURE_COMPARE_FUNC", GL_TEXTURE_COMPARE_FUNC},
    {"COMPARE_REF_TO_TEXTURE", GL_COMPARE_REF_TO_TEXTURE},
    {"NEAREST", GL_NEAREST},
    {"LINEAR", GL_LINEAR},
    {"NEAREST_MIPMAP_NEAREST", GL_NEAREST_MIPMAP_NEAREST},
    {"LINEAR_MIPMAP_NEAREST", GL_LINEAR_MIPMAP_NEAREST},
    {"NEAREST_MIPMAP_LINEAR", GL_NEAREST_MIPMAP_LINEAR},
    {"LINEAR_MIPMAP_LINEAR", GL_LINEAR_MIPMAP_LINEAR},
    {"REPEAT", GL_REPEAT},
    {"CLAMP_TO_EDGE", GL_CLAMP_TO_EDGE},
    {"MIRRORED_REPEAT", GL_MIRRORED_REPEAT},
    {"TEXTURE0", GL_TEXTURE0},
    {"TEXTURE1", GL_TEXTURE1},
    {"TEXTURE2", GL_TEXTURE2},
    {"TEXTURE3", GL_TEXTURE3},
    {"TEXTURE4", GL_TEXTURE4},
    {"TEXTURE5", GL_TEXTURE5},
    {"TEXTURE6", GL_TEXTURE6},
    {"TEXTURE7", GL_TEXTURE7},
    {"TEXTURE8", GL_TEXTURE8},
    {"TEXTURE9", GL_TEXTURE9},
    {"TEXTURE10", GL_TEXTURE10},
    {"TEXTURE11", GL_TEXTURE11},
    {"TEXTURE12", GL_TEXTURE12},
    {"TEXTURE13", GL_TEXTURE13},
    {"TEXTURE14", GL_TEXTURE14},
    {"TEXTURE15", GL_TEXTURE15},
    {"TEXTURE16", GL_TEXTURE16},
    {"TEXTURE17", GL_TEXTURE17},
    {"TEXTURE18", GL_TEXTURE18},
    {"TEXTURE19", GL_TEXTURE19},
    {"TEXTURE20", GL_TEXTURE20},
    {"TEXTURE21", GL_TEXTURE21},
    {"TEXTURE22", GL_TEXTURE22},
    {"TEXTURE23", GL_TEXTURE23},
    {"TEXTURE24", GL_TEXTURE24},
    {"TEXTURE25", GL_TEXTURE25},
    {"TEXTURE26", GL_TEXTURE26},
    {"TEXTURE27", GL_TEXTURE27},
    {"TEXTURE28", GL_TEXTURE28},
    {"TEXTURE29", GL_TEXTURE29},
    {"TEXTURE30", GL_TEXTURE30},
    {"TEXTURE31", GL_TEXTURE31},
    // Framebuffers & renderbuffers
    {"FRAMEBUFFER", GL_FRAMEBUFFER},
    {"READ_FRAMEBUFFER", GL_READ_FRAMEBUFFER},
    {"DRAW_FRAMEBUFFER", GL_DRAW_FRAMEBUFFER},
    {"FRAMEBUFFER_BINDING", GL_FRAMEBUFFER_BINDING},
    {"DRAW_FRAMEBUFFER_BINDING", GL_DRAW_FRAMEBUFFER_BINDING},
    {"READ_FRAMEBUFFER_BINDING", GL_READ_FRAMEBUFFER_BINDING},
    {"RENDERBUFFER", GL_RENDERBUFFER},
    {"RENDERBUFFER_BINDING", GL_RENDERBUFFER_BINDING},
    {"COLOR_ATTACHMENT0", GL_COLOR_ATTACHMENT0},
    {"COLOR_ATTACHMENT1", GL_COLOR_ATTACHMENT1},
    {"COLOR_ATTACHMENT2", GL_COLOR_ATTACHMENT2},
    {"COLOR_ATTACHMENT3", GL_COLOR_ATTACHMENT3},
    {"COLOR_ATTACHMENT4", GL_COLOR_ATTACHMENT4},
    {"COLOR_ATTACHMENT5", GL_COLOR_ATTACHMENT5},
    {"COLOR_ATTACHMENT6", GL_COLOR_ATTACHMENT6},
    {"COLOR_ATTACHMENT7", GL_COLOR_ATTACHMENT7},
    {"DEPTH_ATTACHMENT", GL_DEPTH_ATTACHMENT},
    {"STENCIL_ATTACHMENT", GL_STENCIL_ATTACHMENT},
    {"DEPTH_STENCIL_ATTACHMENT", GL_DEPTH_STENCIL_ATTACHMENT},
    {"NONE", GL_NONE},
    {"DRAW_BUFFER0", GL_DRAW_BUFFER0},
    {"DRAW_BUFFER1", GL_DRAW_BUFFER1},
    {"DRAW_BUFFER2", GL_DRAW_BUFFER2},
    {"DRAW_BUFFER3", GL_DRAW_BUFFER3},
    {"DRAW_BUFFER4", GL_DRAW_BUFFER4},
    {"DRAW_BUFFER5", GL_DRAW_BUFFER5},
    {"DRAW_BUFFER6", GL_DRAW_BUFFER6},
    {"DRAW_BUFFER7", GL_DRAW_BUFFER7},
    {"READ_BUFFER", GL_READ_BUFFER},
    {"FRAMEBUFFER_COMPLETE", GL_FRAMEBUFFER_COMPLETE},
    {"FRAMEBUFFER_INCOMPLETE_ATTACHMENT", GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT},
    {"FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT",
     GL_FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT},
    {"FRAMEBUFFER_INCOMPLETE_MULTISAMPLE",
     GL_FRAMEBUFFER_INCOMPLETE_MULTISAMPLE},
    {"FRAMEBUFFER_UNSUPPORTED", GL_FRAMEBUFFER_UNSUPPORTED},
    // Pixel store
    {"UNPACK_ALIGNMENT", GL_UNPACK_ALIGNMENT},
    {"PACK_ALIGNMENT", GL_PACK_ALIGNMENT},
    {"UNPACK_ROW_LENGTH", GL_UNPACK_ROW_LENGTH},
    {"UNPACK_SKIP_PIXELS", GL_UNPACK_SKIP_PIXELS},
    {"UNPACK_SKIP_ROWS", GL_UNPACK_SKIP_ROWS},
    {"PACK_ROW_LENGTH", GL_PACK_ROW_LENGTH},
    {"PACK_SKIP_PIXELS", GL_PACK_SKIP_PIXELS},
    {"PACK_SKIP_ROWS", GL_PACK_SKIP_ROWS},
    {"UNPACK_FLIP_Y_WEBGL", kUnpackFlipYWebGL},
    {"UNPACK_PREMULTIPLY_ALPHA_WEBGL", kUnpackPremultiplyAlphaWebGL},
    {"UNPACK_COLORSPACE_CONVERSION_WEBGL", kUnpackColorspaceConversionWebGL},
    {"BROWSER_DEFAULT_WEBGL", kBrowserDefaultWebGL},
    // VAOs & hints
    {"VERTEX_ARRAY_BINDING", GL_VERTEX_ARRAY_BINDING},
    {"VERTEX_ATTRIB_ARRAY_DIVISOR", GL_VERTEX_ATTRIB_ARRAY_DIVISOR},
    {"DONT_CARE", GL_DONT_CARE},
    {"FASTEST", GL_FASTEST},
    {"NICEST", GL_NICEST},
    {"GENERATE_MIPMAP_HINT", GL_GENERATE_MIPMAP_HINT},
    // Queries / limits
    {"VENDOR", GL_VENDOR},
    {"RENDERER", GL_RENDERER},
    {"VERSION", GL_VERSION},
    {"SHADING_LANGUAGE_VERSION", GL_SHADING_LANGUAGE_VERSION},
    {"VIEWPORT", GL_VIEWPORT},
    {"SCISSOR_BOX", GL_SCISSOR_BOX},
    {"COLOR_CLEAR_VALUE", GL_COLOR_CLEAR_VALUE},
    {"COLOR_WRITEMASK", GL_COLOR_WRITEMASK},
    {"DEPTH_CLEAR_VALUE", GL_DEPTH_CLEAR_VALUE},
    {"DEPTH_FUNC", GL_DEPTH_FUNC},
    {"DEPTH_RANGE", GL_DEPTH_RANGE},
    {"DEPTH_WRITEMASK", GL_DEPTH_WRITEMASK},
    {"CULL_FACE_MODE", GL_CULL_FACE_MODE},
    {"FRONT_FACE", GL_FRONT_FACE},
    {"LINE_WIDTH", GL_LINE_WIDTH},
    {"ALIASED_POINT_SIZE_RANGE", GL_ALIASED_POINT_SIZE_RANGE},
    {"ALIASED_LINE_WIDTH_RANGE", GL_ALIASED_LINE_WIDTH_RANGE},
    {"POLYGON_OFFSET_FACTOR", GL_POLYGON_OFFSET_FACTOR},
    {"POLYGON_OFFSET_UNITS", GL_POLYGON_OFFSET_UNITS},
    {"SAMPLE_COVERAGE_VALUE", GL_SAMPLE_COVERAGE_VALUE},
    {"SAMPLE_COVERAGE_INVERT", GL_SAMPLE_COVERAGE_INVERT},
    {"RED_BITS", GL_RED_BITS},
    {"GREEN_BITS", GL_GREEN_BITS},
    {"BLUE_BITS", GL_BLUE_BITS},
    {"ALPHA_BITS", GL_ALPHA_BITS},
    {"DEPTH_BITS", GL_DEPTH_BITS},
    {"STENCIL_BITS", GL_STENCIL_BITS},
    {"SUBPIXEL_BITS", GL_SUBPIXEL_BITS},
    {"MAX_TEXTURE_SIZE", GL_MAX_TEXTURE_SIZE},
    {"MAX_CUBE_MAP_TEXTURE_SIZE", GL_MAX_CUBE_MAP_TEXTURE_SIZE},
    {"MAX_3D_TEXTURE_SIZE", GL_MAX_3D_TEXTURE_SIZE},
    {"MAX_ARRAY_TEXTURE_LAYERS", GL_MAX_ARRAY_TEXTURE_LAYERS},
    {"MAX_RENDERBUFFER_SIZE", GL_MAX_RENDERBUFFER_SIZE},
    {"MAX_VIEWPORT_DIMS", GL_MAX_VIEWPORT_DIMS},
    {"MAX_VERTEX_ATTRIBS", GL_MAX_VERTEX_ATTRIBS},
    {"MAX_VERTEX_UNIFORM_VECTORS", GL_MAX_VERTEX_UNIFORM_VECTORS},
    {"MAX_FRAGMENT_UNIFORM_VECTORS", GL_MAX_FRAGMENT_UNIFORM_VECTORS},
    {"MAX_VARYING_VECTORS", GL_MAX_VARYING_VECTORS},
    {"MAX_VERTEX_UNIFORM_COMPONENTS", GL_MAX_VERTEX_UNIFORM_COMPONENTS},
    {"MAX_FRAGMENT_UNIFORM_COMPONENTS", GL_MAX_FRAGMENT_UNIFORM_COMPONENTS},
    {"MAX_TEXTURE_IMAGE_UNITS", GL_MAX_TEXTURE_IMAGE_UNITS},
    {"MAX_VERTEX_TEXTURE_IMAGE_UNITS", GL_MAX_VERTEX_TEXTURE_IMAGE_UNITS},
    {"MAX_COMBINED_TEXTURE_IMAGE_UNITS", GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS},
    {"MAX_DRAW_BUFFERS", GL_MAX_DRAW_BUFFERS},
    {"MAX_COLOR_ATTACHMENTS", GL_MAX_COLOR_ATTACHMENTS},
    {"MAX_SAMPLES", GL_MAX_SAMPLES},
    {"MAX_UNIFORM_BUFFER_BINDINGS", GL_MAX_UNIFORM_BUFFER_BINDINGS},
    {"MAX_UNIFORM_BLOCK_SIZE", GL_MAX_UNIFORM_BLOCK_SIZE},
    {"UNIFORM_BUFFER_OFFSET_ALIGNMENT", GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT},
    {"MAX_TEXTURE_LOD_BIAS", GL_MAX_TEXTURE_LOD_BIAS},
    {"COMPRESSED_TEXTURE_FORMATS", GL_COMPRESSED_TEXTURE_FORMATS},
    {"NUM_COMPRESSED_TEXTURE_FORMATS", GL_NUM_COMPRESSED_TEXTURE_FORMATS},
};

Napi::Function AngleWebGLContext::InitClass(Napi::Env env) {
  std::vector<PropertyDescriptor> props = {
      // Dynamic drawing buffer properties
      InstanceAccessor<&AngleWebGLContext::GetDrawingBufferWidth>(
          "drawingBufferWidth"),
      InstanceAccessor<&AngleWebGLContext::GetDrawingBufferHeight>(
          "drawingBufferHeight"),

      // Motolii zero-copy IOSurface & lifecycle extensions
      InstanceMethod<&AngleWebGLContext::BindIOSurface>("bindIOSurface"),
      InstanceMethod<&AngleWebGLContext::UnbindIOSurface>("unbindIOSurface"),
      InstanceMethod<&AngleWebGLContext::Present>("present"),
      InstanceMethod<&AngleWebGLContext::Present>("flushToSurface"),
      InstanceMethod<&AngleWebGLContext::Resize>("resize"),
      InstanceMethod<&AngleWebGLContext::Destroy>("destroy"),

      // Context info
      InstanceMethod<&AngleWebGLContext::GetContextAttributes>(
          "getContextAttributes"),
      InstanceMethod<&AngleWebGLContext::IsContextLost>("isContextLost"),

      // Viewport / scissor / clear / state
      InstanceMethod<&AngleWebGLContext::Viewport>("viewport"),
      InstanceMethod<&AngleWebGLContext::Scissor>("scissor"),
      InstanceMethod<&AngleWebGLContext::Clear>("clear"),
      InstanceMethod<&AngleWebGLContext::ClearColor>("clearColor"),
      InstanceMethod<&AngleWebGLContext::ClearDepth>("clearDepth"),
      InstanceMethod<&AngleWebGLContext::ClearStencil>("clearStencil"),
      InstanceMethod<&AngleWebGLContext::Enable>("enable"),
      InstanceMethod<&AngleWebGLContext::Disable>("disable"),
      InstanceMethod<&AngleWebGLContext::IsEnabled>("isEnabled"),
      InstanceMethod<&AngleWebGLContext::BlendFunc>("blendFunc"),
      InstanceMethod<&AngleWebGLContext::BlendFuncSeparate>(
          "blendFuncSeparate"),
      InstanceMethod<&AngleWebGLContext::BlendEquation>("blendEquation"),
      InstanceMethod<&AngleWebGLContext::BlendEquationSeparate>(
          "blendEquationSeparate"),
      InstanceMethod<&AngleWebGLContext::BlendColor>("blendColor"),
      InstanceMethod<&AngleWebGLContext::DepthFunc>("depthFunc"),
      InstanceMethod<&AngleWebGLContext::DepthMask>("depthMask"),
      InstanceMethod<&AngleWebGLContext::DepthRange>("depthRange"),
      InstanceMethod<&AngleWebGLContext::CullFace>("cullFace"),
      InstanceMethod<&AngleWebGLContext::FrontFace>("frontFace"),
      InstanceMethod<&AngleWebGLContext::ColorMask>("colorMask"),
      InstanceMethod<&AngleWebGLContext::LineWidth>("lineWidth"),
      InstanceMethod<&AngleWebGLContext::PolygonOffset>("polygonOffset"),
      InstanceMethod<&AngleWebGLContext::SampleCoverage>("sampleCoverage"),
      InstanceMethod<&AngleWebGLContext::Hint>("hint"),
      InstanceMethod<&AngleWebGLContext::StencilFunc>("stencilFunc"),
      InstanceMethod<&AngleWebGLContext::StencilFuncSeparate>(
          "stencilFuncSeparate"),
      InstanceMethod<&AngleWebGLContext::StencilMask>("stencilMask"),
      InstanceMethod<&AngleWebGLContext::StencilMaskSeparate>(
          "stencilMaskSeparate"),
      InstanceMethod<&AngleWebGLContext::StencilOp>("stencilOp"),
      InstanceMethod<&AngleWebGLContext::StencilOpSeparate>(
          "stencilOpSeparate"),

      // Buffers
      InstanceMethod<&AngleWebGLContext::CreateBuffer>("createBuffer"),
      InstanceMethod<&AngleWebGLContext::BindBuffer>("bindBuffer"),
      InstanceMethod<&AngleWebGLContext::BindBufferBase>("bindBufferBase"),
      InstanceMethod<&AngleWebGLContext::BindBufferRange>("bindBufferRange"),
      InstanceMethod<&AngleWebGLContext::BufferData>("bufferData"),
      InstanceMethod<&AngleWebGLContext::BufferSubData>("bufferSubData"),
      InstanceMethod<&AngleWebGLContext::DeleteBuffer>("deleteBuffer"),
      InstanceMethod<&AngleWebGLContext::IsBuffer>("isBuffer"),

      // Shaders & programs
      InstanceMethod<&AngleWebGLContext::CreateShader>("createShader"),
      InstanceMethod<&AngleWebGLContext::ShaderSource>("shaderSource"),
      InstanceMethod<&AngleWebGLContext::CompileShader>("compileShader"),
      InstanceMethod<&AngleWebGLContext::GetShaderParameter>(
          "getShaderParameter"),
      InstanceMethod<&AngleWebGLContext::GetShaderInfoLog>("getShaderInfoLog"),
      InstanceMethod<&AngleWebGLContext::GetShaderPrecisionFormat>(
          "getShaderPrecisionFormat"),
      InstanceMethod<&AngleWebGLContext::DeleteShader>("deleteShader"),
      InstanceMethod<&AngleWebGLContext::IsShader>("isShader"),

      InstanceMethod<&AngleWebGLContext::CreateProgram>("createProgram"),
      InstanceMethod<&AngleWebGLContext::AttachShader>("attachShader"),
      InstanceMethod<&AngleWebGLContext::DetachShader>("detachShader"),
      InstanceMethod<&AngleWebGLContext::LinkProgram>("linkProgram"),
      InstanceMethod<&AngleWebGLContext::ValidateProgram>("validateProgram"),
      InstanceMethod<&AngleWebGLContext::GetProgramParameter>(
          "getProgramParameter"),
      InstanceMethod<&AngleWebGLContext::GetProgramInfoLog>(
          "getProgramInfoLog"),
      InstanceMethod<&AngleWebGLContext::UseProgram>("useProgram"),
      InstanceMethod<&AngleWebGLContext::DeleteProgram>("deleteProgram"),
      InstanceMethod<&AngleWebGLContext::IsProgram>("isProgram"),
      InstanceMethod<&AngleWebGLContext::BindAttribLocation>(
          "bindAttribLocation"),
      InstanceMethod<&AngleWebGLContext::GetActiveAttrib>("getActiveAttrib"),
      InstanceMethod<&AngleWebGLContext::GetActiveUniform>("getActiveUniform"),
      InstanceMethod<&AngleWebGLContext::GetUniformBlockIndex>(
          "getUniformBlockIndex"),
      InstanceMethod<&AngleWebGLContext::UniformBlockBinding>(
          "uniformBlockBinding"),

      // Vertex attributes & VAOs
      InstanceMethod<&AngleWebGLContext::GetAttribLocation>(
          "getAttribLocation"),
      InstanceMethod<&AngleWebGLContext::GetUniformLocation>(
          "getUniformLocation"),
      InstanceMethod<&AngleWebGLContext::EnableVertexAttribArray>(
          "enableVertexAttribArray"),
      InstanceMethod<&AngleWebGLContext::DisableVertexAttribArray>(
          "disableVertexAttribArray"),
      InstanceMethod<&AngleWebGLContext::VertexAttribPointer>(
          "vertexAttribPointer"),
      InstanceMethod<&AngleWebGLContext::VertexAttribIPointer>(
          "vertexAttribIPointer"),
      InstanceMethod<&AngleWebGLContext::VertexAttribDivisor>(
          "vertexAttribDivisor"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib1f>("vertexAttrib1f"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib2f>("vertexAttrib2f"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib3f>("vertexAttrib3f"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib4f>("vertexAttrib4f"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib1fv>("vertexAttrib1fv"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib2fv>("vertexAttrib2fv"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib3fv>("vertexAttrib3fv"),
      InstanceMethod<&AngleWebGLContext::VertexAttrib4fv>("vertexAttrib4fv"),

      InstanceMethod<&AngleWebGLContext::CreateVertexArray>(
          "createVertexArray"),
      InstanceMethod<&AngleWebGLContext::BindVertexArray>("bindVertexArray"),
      InstanceMethod<&AngleWebGLContext::DeleteVertexArray>(
          "deleteVertexArray"),
      InstanceMethod<&AngleWebGLContext::IsVertexArray>("isVertexArray"),

      // Uniforms
      InstanceMethod<&AngleWebGLContext::Uniform1f>("uniform1f"),
      InstanceMethod<&AngleWebGLContext::Uniform2f>("uniform2f"),
      InstanceMethod<&AngleWebGLContext::Uniform3f>("uniform3f"),
      InstanceMethod<&AngleWebGLContext::Uniform4f>("uniform4f"),
      InstanceMethod<&AngleWebGLContext::Uniform1i>("uniform1i"),
      InstanceMethod<&AngleWebGLContext::Uniform2i>("uniform2i"),
      InstanceMethod<&AngleWebGLContext::Uniform3i>("uniform3i"),
      InstanceMethod<&AngleWebGLContext::Uniform4i>("uniform4i"),
      InstanceMethod<&AngleWebGLContext::Uniform1ui>("uniform1ui"),
      InstanceMethod<&AngleWebGLContext::Uniform2ui>("uniform2ui"),
      InstanceMethod<&AngleWebGLContext::Uniform3ui>("uniform3ui"),
      InstanceMethod<&AngleWebGLContext::Uniform4ui>("uniform4ui"),
      InstanceMethod<&AngleWebGLContext::Uniform1fv>("uniform1fv"),
      InstanceMethod<&AngleWebGLContext::Uniform2fv>("uniform2fv"),
      InstanceMethod<&AngleWebGLContext::Uniform3fv>("uniform3fv"),
      InstanceMethod<&AngleWebGLContext::Uniform4fv>("uniform4fv"),
      InstanceMethod<&AngleWebGLContext::Uniform1iv>("uniform1iv"),
      InstanceMethod<&AngleWebGLContext::Uniform2iv>("uniform2iv"),
      InstanceMethod<&AngleWebGLContext::Uniform3iv>("uniform3iv"),
      InstanceMethod<&AngleWebGLContext::Uniform4iv>("uniform4iv"),
      InstanceMethod<&AngleWebGLContext::Uniform1uiv>("uniform1uiv"),
      InstanceMethod<&AngleWebGLContext::Uniform2uiv>("uniform2uiv"),
      InstanceMethod<&AngleWebGLContext::Uniform3uiv>("uniform3uiv"),
      InstanceMethod<&AngleWebGLContext::Uniform4uiv>("uniform4uiv"),
      InstanceMethod<&AngleWebGLContext::UniformMatrix2fv>("uniformMatrix2fv"),
      InstanceMethod<&AngleWebGLContext::UniformMatrix3fv>("uniformMatrix3fv"),
      InstanceMethod<&AngleWebGLContext::UniformMatrix4fv>("uniformMatrix4fv"),

      // Textures & pixel store
      InstanceMethod<&AngleWebGLContext::CreateTexture>("createTexture"),
      InstanceMethod<&AngleWebGLContext::ActiveTexture>("activeTexture"),
      InstanceMethod<&AngleWebGLContext::BindTexture>("bindTexture"),
      InstanceMethod<&AngleWebGLContext::TexImage2D>("texImage2D"),
      InstanceMethod<&AngleWebGLContext::TexSubImage2D>("texSubImage2D"),
      InstanceMethod<&AngleWebGLContext::TexStorage2D>("texStorage2D"),
      InstanceMethod<&AngleWebGLContext::CopyTexImage2D>("copyTexImage2D"),
      InstanceMethod<&AngleWebGLContext::CopyTexSubImage2D>(
          "copyTexSubImage2D"),
      InstanceMethod<&AngleWebGLContext::TexParameteri>("texParameteri"),
      InstanceMethod<&AngleWebGLContext::TexParameterf>("texParameterf"),
      InstanceMethod<&AngleWebGLContext::GenerateMipmap>("generateMipmap"),
      InstanceMethod<&AngleWebGLContext::PixelStorei>("pixelStorei"),
      InstanceMethod<&AngleWebGLContext::DeleteTexture>("deleteTexture"),
      InstanceMethod<&AngleWebGLContext::IsTexture>("isTexture"),

      // Framebuffers & renderbuffers
      InstanceMethod<&AngleWebGLContext::CreateFramebuffer>(
          "createFramebuffer"),
      InstanceMethod<&AngleWebGLContext::BindFramebuffer>("bindFramebuffer"),
      InstanceMethod<&AngleWebGLContext::FramebufferTexture2D>(
          "framebufferTexture2D"),
      InstanceMethod<&AngleWebGLContext::FramebufferRenderbuffer>(
          "framebufferRenderbuffer"),
      InstanceMethod<&AngleWebGLContext::CheckFramebufferStatus>(
          "checkFramebufferStatus"),
      InstanceMethod<&AngleWebGLContext::DeleteFramebuffer>(
          "deleteFramebuffer"),
      InstanceMethod<&AngleWebGLContext::IsFramebuffer>("isFramebuffer"),
      InstanceMethod<&AngleWebGLContext::DrawBuffers>("drawBuffers"),
      InstanceMethod<&AngleWebGLContext::ReadBuffer>("readBuffer"),
      InstanceMethod<&AngleWebGLContext::BlitFramebuffer>("blitFramebuffer"),

      InstanceMethod<&AngleWebGLContext::CreateRenderbuffer>(
          "createRenderbuffer"),
      InstanceMethod<&AngleWebGLContext::BindRenderbuffer>("bindRenderbuffer"),
      InstanceMethod<&AngleWebGLContext::RenderbufferStorage>(
          "renderbufferStorage"),
      InstanceMethod<&AngleWebGLContext::RenderbufferStorageMultisample>(
          "renderbufferStorageMultisample"),
      InstanceMethod<&AngleWebGLContext::DeleteRenderbuffer>(
          "deleteRenderbuffer"),
      InstanceMethod<&AngleWebGLContext::IsRenderbuffer>("isRenderbuffer"),

      // Drawing
      InstanceMethod<&AngleWebGLContext::DrawArrays>("drawArrays"),
      InstanceMethod<&AngleWebGLContext::DrawElements>("drawElements"),
      InstanceMethod<&AngleWebGLContext::DrawArraysInstanced>(
          "drawArraysInstanced"),
      InstanceMethod<&AngleWebGLContext::DrawElementsInstanced>(
          "drawElementsInstanced"),

      // Queries, extensions, sync, readback
      InstanceMethod<&AngleWebGLContext::GetParameter>("getParameter"),
      InstanceMethod<&AngleWebGLContext::GetError>("getError"),
      InstanceMethod<&AngleWebGLContext::GetExtension>("getExtension"),
      InstanceMethod<&AngleWebGLContext::GetSupportedExtensions>(
          "getSupportedExtensions"),
      InstanceMethod<&AngleWebGLContext::Finish>("finish"),
      InstanceMethod<&AngleWebGLContext::Flush>("flush"),
      InstanceMethod<&AngleWebGLContext::ReadPixels>("readPixels"),
  };

  props.reserve(props.size() + std::size(kWebGLConstants) * 2);
  for (const auto& c : kWebGLConstants) {
    Napi::Number num = Napi::Number::New(env, c.value);
    props.push_back(InstanceValue(c.name, num, napi_enumerable));
    props.push_back(StaticValue(c.name, num, napi_enumerable));
  }

  return DefineClass(env, "WebGL2RenderingContext", props);
}

struct AddonData {
  Napi::FunctionReference ctor;
};

Napi::Value CreateContext(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  auto* data = env.GetInstanceData<AddonData>();
  if (!data || data->ctor.IsEmpty()) {
    Napi::Error::New(env, "angle.node is not initialized")
        .ThrowAsJavaScriptException();
    return env.Undefined();
  }
  std::vector<napi_value> args;
  args.reserve(info.Length());
  for (size_t i = 0; i < info.Length(); ++i) args.push_back(info[i]);
  return data->ctor.New(args);
}

}  // namespace

NAPI_MODULE_EXPORT Napi::Object Initialize(Napi::Env env, Napi::Object exports) {
  Napi::Function ctor = AngleWebGLContext::InitClass(env);
  auto* data = new AddonData();
  data->ctor = Napi::Persistent(ctor);
  env.SetInstanceData(data);

  exports.Set("createContext", Napi::Function::New<CreateContext>(env));
  exports.Set("WebGL2RenderingContext", ctor);
  return exports;
}

NODE_API_MODULE(addon, Initialize)
