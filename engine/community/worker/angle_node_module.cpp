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
#include <initializer_list>
#include <limits>
#include <memory>
#include <string>
#include <tuple>
#include <type_traits>
#include <utility>
#include <vector>

namespace {

// ---- WebGL-only enum constants (not part of Khronos GLES headers) ----
constexpr uint32_t kUnpackFlipYWebGL = 0x9240;
constexpr uint32_t kUnpackPremultiplyAlphaWebGL = 0x9241;
constexpr uint32_t kContextLostWebGL = 0x9242;
constexpr uint32_t kUnpackColorspaceConversionWebGL = 0x9243;
constexpr uint32_t kBrowserDefaultWebGL = 0x9244;
constexpr uint32_t kUnmaskedVendorWebGL = 0x9245;
constexpr uint32_t kUnmaskedRendererWebGL = 0x9246;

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

template <typename T>
Napi::Value WrapTagged(Napi::Env env, const napi_type_tag& tag, T value) {
  Napi::Object obj = Napi::Object::New(env);
  auto* h = new T(value);
  napi_status st = napi_wrap(
      env, obj, h,
      [](napi_env, void* data, void*) { delete static_cast<T*>(data); },
      nullptr, nullptr);
  if (st != napi_ok) {
    delete h;
    return env.Null();
  }
  napi_type_tag_object(env, obj, &tag);
  return obj;
}

template <typename T>
T* UnwrapTaggedPtr(Napi::Env env, Napi::Value val, const napi_type_tag& tag) {
  if (!val.IsObject()) return nullptr;
  bool match = false;
  if (napi_check_object_type_tag(env, val, &tag, &match) != napi_ok || !match)
    return nullptr;
  void* raw = nullptr;
  if (napi_unwrap(env, val, &raw) != napi_ok) return nullptr;
  return static_cast<T*>(raw);
}

Napi::Value WrapGlHandle(Napi::Env env, const napi_type_tag& tag, GLuint id) {
  return id == 0 ? env.Null() : WrapTagged(env, tag, GlHandle{id});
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
  GlHandle* h = UnwrapTaggedPtr<GlHandle>(env, val, tag);
  if (!h) return false;
  *out_id = h->id;
  return true;
}

Napi::Value WrapUniformLocation(Napi::Env env, GLint loc) {
  return loc < 0 ? env.Null()
                 : WrapTagged(env, kUniformLocationTag, UniformLocHandle{loc});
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
  UniformLocHandle* h =
      UnwrapTaggedPtr<UniformLocHandle>(env, val, kUniformLocationTag);
  if (!h) {
    *out_loc = -1;
    return false;
  }
  *out_loc = h->loc;
  return *out_loc >= 0;
}

// ---- Compile-time C++20 GL function traits & JS argument adapters ----

template <typename Sig>
struct FnTraits;

template <typename R, typename... Args>
struct FnTraits<R (GL_APIENTRY*)(Args...)> {
  using Ret = R;
  using ArgsTuple = std::tuple<Args...>;
  static constexpr size_t kArity = sizeof...(Args);
};

struct Auto {};

template <const napi_type_tag* Tag, bool AllowNull = true>
struct Handle {
  using GlType = GLuint;
  GLuint value = 0;
  bool Parse(Napi::Env env, Napi::Value v) {
    return UnwrapGlHandle(env, v, *Tag, &value, AllowNull);
  }
  GLuint Get() const { return value; }
};

template <typename T>
struct AutoArg {
  using GlType = T;
  // Hold std::string storage for const GLchar* so .c_str() outlives the GL call.
  using Storage =
      std::conditional_t<std::is_same_v<T, const GLchar*>, std::string, T>;
  Storage value{};
  bool Parse(Napi::Env, Napi::Value v) {
    if constexpr (std::is_same_v<T, GLboolean>) {
      value = v.ToBoolean().Value() ? GL_TRUE : GL_FALSE;
    } else if constexpr (std::is_same_v<T, GLfloat>) {
      value = v.ToNumber().FloatValue();
    } else if constexpr (std::is_same_v<T, GLint>) {  // also GLsizei
      value = v.ToNumber().Int32Value();
    } else if constexpr (std::is_same_v<T, GLuint>) {  // also GLenum, GLbitfield
      value = v.ToNumber().Uint32Value();
    } else if constexpr (std::is_same_v<T, GLintptr> ||
                         std::is_same_v<T, GLsizeiptr>) {
      value = static_cast<T>(v.ToNumber().Int64Value());
    } else if constexpr (std::is_same_v<T, const GLchar*>) {
      value = v.ToString().Utf8Value();
    } else {
      static_assert(!sizeof(T), "Unsupported GL parameter type in AutoArg");
    }
    return true;
  }
  T Get() const {
    if constexpr (std::is_same_v<T, const GLchar*>) {
      return value.c_str();
    } else {
      return value;
    }
  }
};

// Rejects numeric byte offsets when no buffer is bound so GLES never treats
// an untrusted JS number as a client-side pointer.
template <GLenum BindingPname>
struct BufferOffset {
  using GlType = const void*;
  const void* value = nullptr;
  bool Parse(Napi::Env, Napi::Value v) {
    if (!v.IsNumber()) return false;
    const double d = v.As<Napi::Number>().DoubleValue();
    if (!std::isfinite(d) || d < 0.0 ||
        d > static_cast<double>(std::numeric_limits<int64_t>::max()))
      return false;
    GLint bound = 0;
    glGetIntegerv(BindingPname, &bound);
    if (bound == 0) return false;
    value = reinterpret_cast<const void*>(
        static_cast<uintptr_t>(static_cast<uint64_t>(d)));
    return true;
  }
  const void* Get() const { return value; }
};

template <typename GlTuple, typename... Specs>
struct ArgParsers;

template <typename... GlParams>
struct ArgParsers<std::tuple<GlParams...>> {
  using Type = std::tuple<AutoArg<GlParams>...>;
};

template <typename... GlParams, typename... Specs>
  requires(sizeof...(Specs) > 0 && sizeof...(Specs) == sizeof...(GlParams))
struct ArgParsers<std::tuple<GlParams...>, Specs...> {
  template <typename Spec, typename GlParam>
  using Resolve =
      std::conditional_t<std::is_same_v<Spec, Auto>, AutoArg<GlParam>, Spec>;
  static_assert((std::is_same_v<typename Resolve<Specs, GlParams>::GlType,
                                GlParams> &&
                 ...),
                "Spec GlType mismatch with GL function parameter");
  using Type = std::tuple<Resolve<Specs, GlParams>...>;
};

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
  if (slice->element_size == 0) return false;
  if (info.Length() > offset_idx && info[offset_idx].IsNumber()) {
    const double d = info[offset_idx].As<Napi::Number>().DoubleValue();
    const size_t max_elems = slice->byte_length / slice->element_size;
    if (!std::isfinite(d) || d < 0.0 || d > static_cast<double>(max_elems))
      return false;
    const size_t elem_off = static_cast<size_t>(d);
    if (elem_off > max_elems) return false;
    const size_t byte_off = elem_off * slice->element_size;
    slice->data += byte_off;
    slice->byte_length -= byte_off;
  }
  if (info.Length() > length_idx && info[length_idx].IsNumber()) {
    const double d = info[length_idx].As<Napi::Number>().DoubleValue();
    const size_t max_elems = slice->byte_length / slice->element_size;
    if (!std::isfinite(d) || d < 0.0 || d > static_cast<double>(max_elems))
      return false;
    const size_t elem_len = static_cast<size_t>(d);
    if (elem_len > max_elems) return false;
    if (elem_len > 0) {
      slice->byte_length = elem_len * slice->element_size;
    }
  }
  return true;
}

// Reads a numeric sequence from a matching TypedArray (zero-copy) or JS Array.
template <typename T>
bool ExtractSequence(const Napi::CallbackInfo& info, size_t val_idx,
                     size_t offset_idx, size_t length_idx, const T** out_ptr,
                     size_t* out_count, std::vector<T>* scratch) {
  if (info.Length() <= val_idx) return false;
  Napi::Value val = info[val_idx];
  size_t elem_off = 0, elem_len = 0;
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
  using TypedArr = std::conditional_t<
      std::is_same_v<T, float>, Napi::Float32Array,
      std::conditional_t<std::is_same_v<T, GLint>, Napi::Int32Array,
                         Napi::Uint32Array>>;
  constexpr napi_typedarray_type kTag =
      std::is_same_v<T, float> ? napi_float32_array
      : std::is_same_v<T, GLint> ? napi_int32_array
                                 : napi_uint32_array;

  if (val.IsTypedArray() && val.As<Napi::TypedArray>().TypedArrayType() == kTag) {
    TypedArr ta = val.As<TypedArr>();
    const size_t total = ta.ElementLength();
    if (elem_off > total) return false;
    const size_t avail = total - elem_off;
    *out_ptr = reinterpret_cast<const T*>(ta.Data() + elem_off);
    *out_count = elem_len > 0 ? std::min(avail, elem_len) : avail;
    return true;
  }
  if (val.IsArray()) {
    Napi::Array arr = val.As<Napi::Array>();
    const size_t total = arr.Length();
    if (elem_off > total) return false;
    const size_t avail = total - elem_off;
    const size_t count = elem_len > 0 ? std::min(avail, elem_len) : avail;
    scratch->resize(count);
    for (size_t i = 0; i < count; ++i) {
      Napi::Number n = arr.Get(static_cast<uint32_t>(elem_off + i)).ToNumber();
      if constexpr (std::is_same_v<T, float>) {
        (*scratch)[i] = n.FloatValue();
      } else if constexpr (std::is_same_v<T, GLint>) {
        (*scratch)[i] = static_cast<GLint>(n.Int32Value());
      } else {
        (*scratch)[i] = static_cast<GLuint>(n.Uint32Value());
      }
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
    case GL_DEPTH_STENCIL:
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
  return (type == GL_HALF_FLOAT_OES) ? GL_HALF_FLOAT : type;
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

bool RequiredPixelBytes(GLsizei width, GLsizei height, GLenum format,
                        GLenum type, GLint alignment, size_t* out_needed,
                        size_t* out_row_bytes = nullptr,
                        size_t* out_stride = nullptr, GLint row_length = 0,
                        GLint skip_pixels = 0, GLint skip_rows = 0,
                        size_t* out_skip_bytes = nullptr) {
  if (width < 0 || height < 0 || row_length < 0 || skip_pixels < 0 ||
      skip_rows < 0)
    return false;
  if (width == 0 || height == 0) {
    if (out_needed) *out_needed = 0;
    if (out_row_bytes) *out_row_bytes = 0;
    if (out_stride) *out_stride = 0;
    if (out_skip_bytes) *out_skip_bytes = 0;
    return true;
  }
  const size_t bpp = BytesPerPixel(format, type);
  if (bpp == 0) return false;
  const size_t w = static_cast<size_t>(width);
  const size_t h = static_cast<size_t>(height);
  const size_t align = static_cast<size_t>(
      (alignment == 1 || alignment == 2 || alignment == 4 || alignment == 8)
          ? alignment
          : 4);
  constexpr size_t kMax = std::numeric_limits<size_t>::max();
  if (w > kMax / bpp) return false;
  const size_t row_bytes = w * bpp;
  const size_t row_pixels =
      row_length > 0 ? static_cast<size_t>(row_length) : w;
  if (row_pixels > kMax / bpp) return false;
  const size_t raw_stride = row_pixels * bpp;
  if (raw_stride > kMax - (align - 1)) return false;
  const size_t stride = ((raw_stride + align - 1) / align) * align;
  if (h - 1 > kMax / stride) return false;
  const size_t prev_rows = (h - 1) * stride;
  if (prev_rows > kMax - row_bytes) return false;
  size_t needed = prev_rows + row_bytes;
  const size_t sr = static_cast<size_t>(skip_rows);
  const size_t sp = static_cast<size_t>(skip_pixels);
  if (sr > kMax / stride) return false;
  const size_t sr_bytes = sr * stride;
  if (sp > kMax / bpp) return false;
  const size_t sp_bytes = sp * bpp;
  if (sr_bytes > kMax - sp_bytes) return false;
  const size_t skip_bytes = sr_bytes + sp_bytes;
  if (needed > kMax - skip_bytes) return false;
  needed += skip_bytes;
  if (out_needed) *out_needed = needed;
  if (out_row_bytes) *out_row_bytes = row_bytes;
  if (out_stride) *out_stride = stride;
  if (out_skip_bytes) *out_skip_bytes = skip_bytes;
  return true;
}

bool MaybeTransformUnpackPixels(const void* src, size_t byte_len,
                                GLsizei width, GLsizei height, GLenum format,
                                GLenum type, bool flip_y, bool premultiply,
                                GLint unpack_alignment, GLint row_length,
                                GLint skip_pixels, GLint skip_rows,
                                std::vector<uint8_t>* scratch,
                                const void** out_pixels) {
  if (!src) {
    *out_pixels = nullptr;
    return true;
  }
  size_t needed = 0, row_bytes = 0, stride = 0, skip_bytes = 0;
  if (!RequiredPixelBytes(width, height, format, type, unpack_alignment,
                          &needed, &row_bytes, &stride, row_length, skip_pixels,
                          skip_rows, &skip_bytes) ||
      byte_len < needed) {
    return false;
  }
  if ((!flip_y && !premultiply) || width == 0 || height == 0) {
    *out_pixels = src;
    return true;
  }
  constexpr size_t kMax = std::numeric_limits<size_t>::max();
  const size_t h = static_cast<size_t>(height);
  if (stride > 0 && (h > kMax / stride || skip_bytes > kMax - stride * h))
    return false;

  scratch->assign(skip_bytes + stride * h, 0);
  const auto* in_bytes = static_cast<const uint8_t*>(src);
  for (GLsizei y = 0; y < height; ++y) {
    const GLsizei src_y = flip_y ? (height - 1 - y) : y;
    std::memcpy(scratch->data() + skip_bytes + static_cast<size_t>(y) * stride,
                in_bytes + skip_bytes + static_cast<size_t>(src_y) * stride,
                row_bytes);
  }
  if (premultiply && (format == GL_RGBA || format == GL_BGRA_EXT)) {
    if (type == GL_UNSIGNED_BYTE) {
      for (GLsizei y = 0; y < height; ++y) {
        uint8_t* row =
            scratch->data() + skip_bytes + static_cast<size_t>(y) * stride;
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
        auto* row = reinterpret_cast<float*>(
            scratch->data() + skip_bytes + static_cast<size_t>(y) * stride);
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
  *out_pixels = scratch->data();
  return true;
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
        EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
        EGL_NONE,
    };
#elif defined(_WIN32)
    const EGLAttrib display_attrs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_D3D11_ANGLE,
        EGL_NONE,
    };
#else
    const EGLAttrib display_attrs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_DEFAULT_ANGLE,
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

    auto choose = [&](EGLint renderable) {
      const EGLint attrs[] = {
          EGL_RENDERABLE_TYPE, renderable,
          EGL_SURFACE_TYPE,    EGL_PBUFFER_BIT,
          EGL_RED_SIZE,        8,
          EGL_GREEN_SIZE,      8,
          EGL_BLUE_SIZE,       8,
          EGL_ALPHA_SIZE,      8,
          EGL_NONE,
      };
      EGLint num = 0;
      return eglChooseConfig(d->display, attrs, &d->config, 1, &num) ==
                 EGL_TRUE &&
             num >= 1;
    };
    if (!choose(EGL_OPENGL_ES3_BIT)) {
      d->es3_supported = false;
      if (!choose(EGL_OPENGL_ES2_BIT)) {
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

  // Host-only lifecycle/IOSurface API (exposed as module functions, never on gl prototype).
  bool BindIOSurfaceHost(Napi::Env env, uint32_t id, uint32_t w, uint32_t h);
  void UnbindIOSurfaceHost();
  bool FlushToSurfaceHost(bool wait);
  void DestroyHost() { DestroyAll(); }

 private:
  // Context helpers
  bool MakeCurrent() const;
  void AttachDepthStencilRbo(uint32_t w, uint32_t h, GLuint* out_rbo);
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
  bool ResolveSourceObjectPixels(Napi::Object src_obj, GLenum format,
                                 GLenum type, GLsizei* out_w, GLsizei* out_h,
                                 std::vector<uint8_t>* scratch,
                                 const void** out_pixels) const;
  bool ResolveArgPixels(const Napi::CallbackInfo& info, size_t arg_idx,
                        GLsizei width, GLsizei height, GLenum format,
                        GLenum type, bool allow_null,
                        std::vector<uint8_t>* scratch,
                        const void** out_pixels) const;

  // ---- Compile-time auto-bound GL wrappers ----
  template <auto Fn, bool Es3Only = false, int64_t Fallback = 0,
            typename... Specs>
  auto GlCall(const Napi::CallbackInfo& info)
      -> std::conditional_t<std::is_void_v<typename FnTraits<decltype(Fn)>::Ret>,
                            void, Napi::Value> {
    using Traits = FnTraits<decltype(Fn)>;
    using Ret = typename Traits::Ret;
    using Parsers = typename ArgParsers<typename Traits::ArgsTuple, Specs...>::Type;
    constexpr size_t N = Traits::kArity;

    auto fail = [&]() {
      if constexpr (!std::is_void_v<Ret>) {
        Napi::Env env = info.Env();
        if constexpr (std::is_same_v<Ret, GLboolean>) {
          return Napi::Boolean::New(env, false);
        } else {
          return Napi::Number::New(env, static_cast<Ret>(Fallback));
        }
      }
    };

    if (!MakeCurrent() || (Es3Only && !is_es3_) || info.Length() < N) {
      return fail();
    }
    Parsers parsed{};
    const bool ok = [&]<size_t... Is>(std::index_sequence<Is...>) {
      return (std::get<Is>(parsed).Parse(info.Env(), info[Is]) && ...);
    }(std::make_index_sequence<N>{});
    if (!ok) return fail();

    return [&]<size_t... Is>(std::index_sequence<Is...>) {
      if constexpr (std::is_void_v<Ret>) {
        Fn(std::get<Is>(parsed).Get()...);
      } else {
        const Ret res = Fn(std::get<Is>(parsed).Get()...);
        Napi::Env env = info.Env();
        if constexpr (std::is_same_v<Ret, GLboolean>) {
          return Napi::Boolean::New(env, res == GL_TRUE);
        } else {
          return Napi::Number::New(env, res);
        }
      }
    }(std::make_index_sequence<N>{});
  }

  template <auto GenFn, const napi_type_tag* Tag, bool Es3Only = false>
  Napi::Value GlGenObj(const Napi::CallbackInfo& info) {
    Napi::Env env = info.Env();
    if (!MakeCurrent() || (Es3Only && !is_es3_)) return env.Null();
    GLuint id = 0;
    GenFn(1, &id);
    return WrapGlHandle(env, *Tag, id);
  }

  template <auto CreateFn, const napi_type_tag* Tag>
  Napi::Value GlCreateObj(const Napi::CallbackInfo& info) {
    using Traits = FnTraits<decltype(CreateFn)>;
    constexpr size_t N = Traits::kArity;
    Napi::Env env = info.Env();
    if (!MakeCurrent() || info.Length() < N) return env.Null();
    typename ArgParsers<typename Traits::ArgsTuple>::Type parsed{};
    [&]<size_t... Is>(std::index_sequence<Is...>) {
      (void)(std::get<Is>(parsed).Parse(env, info[Is]) && ...);
    }(std::make_index_sequence<N>{});
    const GLuint id = [&]<size_t... Is>(std::index_sequence<Is...>) {
      return CreateFn(std::get<Is>(parsed).Get()...);
    }(std::make_index_sequence<N>{});
    return WrapGlHandle(env, *Tag, id);
  }

  template <auto DelFn, const napi_type_tag* Tag, bool Es3Only = false>
  void GlDeleteObj(const Napi::CallbackInfo& info) {
    if (!MakeCurrent() || (Es3Only && !is_es3_) || info.Length() < 1) return;
    GlHandle* h = UnwrapTaggedPtr<GlHandle>(info.Env(), info[0], *Tag);
    if (h && h->id) {
      if constexpr (std::is_invocable_v<decltype(DelFn), GLuint>) {
        DelFn(h->id);
      } else {
        DelFn(1, &h->id);
      }
      h->id = 0;
    }
  }

  template <auto GetIvFn, const napi_type_tag* Tag, bool IsProgram>
  Napi::Value GlObjectParam(const Napi::CallbackInfo& info) {
    Napi::Env env = info.Env();
    GLuint id = 0;
    if (!MakeCurrent() || info.Length() < 2 ||
        !UnwrapGlHandle(env, info[0], *Tag, &id, false))
      return env.Null();
    const GLenum pname = info[1].ToNumber().Uint32Value();
    GLint val = 0;
    GetIvFn(id, pname, &val);
    const bool is_bool =
        pname == GL_DELETE_STATUS ||
        (!IsProgram && pname == GL_COMPILE_STATUS) ||
        (IsProgram && (pname == GL_LINK_STATUS || pname == GL_VALIDATE_STATUS));
    return is_bool ? Napi::Value(Napi::Boolean::New(env, val != 0))
                   : Napi::Value(Napi::Number::New(env, val));
  }

  template <auto GetIvFn, auto GetLogFn, const napi_type_tag* Tag>
  Napi::Value GlInfoLog(const Napi::CallbackInfo& info) {
    Napi::Env env = info.Env();
    GLuint id = 0;
    if (!MakeCurrent() || info.Length() < 1 ||
        !UnwrapGlHandle(env, info[0], *Tag, &id, false))
      return env.Null();
    GLint len = 0;
    GetIvFn(id, GL_INFO_LOG_LENGTH, &len);
    if (len <= 1) return Napi::String::New(env, "");
    std::string log(static_cast<size_t>(len), '\0');
    GLsizei written = 0;
    GetLogFn(id, len, &written, log.data());
    log.resize(static_cast<size_t>(std::max<GLsizei>(0, written)));
    return Napi::String::New(env, log);
  }

  template <auto GetActiveFn, GLenum MaxLenEnum>
  Napi::Value GlActiveInfo(const Napi::CallbackInfo& info) {
    Napi::Env env = info.Env();
    GLuint prog = 0;
    if (!MakeCurrent() || info.Length() < 2 ||
        !UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
      return env.Null();
    GLint max_len = 0;
    glGetProgramiv(prog, MaxLenEnum, &max_len);
    std::vector<char> buf(static_cast<size_t>(std::max<GLint>(1, max_len)));
    GLsizei len = 0;
    GLint size = 0;
    GLenum type = 0;
    GetActiveFn(prog, info[1].ToNumber().Uint32Value(),
                static_cast<GLsizei>(buf.size()), &len, &size, &type, buf.data());
    if (len == 0 && size == 0 && type == 0) return env.Null();
    Napi::Object out = Napi::Object::New(env);
    out.Set("name", Napi::String::New(env, buf.data(), static_cast<size_t>(len)));
    out.Set("size", Napi::Number::New(env, size));
    out.Set("type", Napi::Number::New(env, type));
    return out;
  }

  template <auto GlFn, size_t N>
  void GlAttribFv(const Napi::CallbackInfo& info) {
    if (!MakeCurrent()) return;
    const float* ptr = nullptr;
    size_t count = 0;
    std::vector<float> tmp;
    if (ExtractSequence<float>(info, 1, 99, 99, &ptr, &count, &tmp) && count >= N)
      GlFn(info[0].ToNumber().Uint32Value(), ptr);
  }

  template <auto GlFn, bool Es3Only = false>
  void GlUniformScalar(const Napi::CallbackInfo& info) {
    using Traits = FnTraits<decltype(GlFn)>;
    constexpr size_t N = Traits::kArity;
    GLint loc = -1;
    if (!MakeCurrent() || (Es3Only && !is_es3_) || info.Length() < N ||
        !UnwrapUniformLocation(info.Env(), info[0], &loc))
      return;
    [&]<size_t... Is>(std::index_sequence<Is...>) {
      std::tuple<AutoArg<std::tuple_element_t<Is + 1, typename Traits::ArgsTuple>>...>
          args{};
      (std::get<Is>(args).Parse(info.Env(), info[Is + 1]), ...);
      GlFn(loc, std::get<Is>(args).Get()...);
    }(std::make_index_sequence<N - 1>{});
  }

  template <auto GlFn, size_t Comps, bool Es3Only = false>
  void GlUniformVec(const Napi::CallbackInfo& info) {
    using PtrT = std::tuple_element_t<2, typename FnTraits<decltype(GlFn)>::ArgsTuple>;
    using ElemT = std::remove_const_t<std::remove_pointer_t<PtrT>>;
    GLint loc = -1;
    if (!MakeCurrent() || (Es3Only && !is_es3_) || info.Length() < 2 ||
        !UnwrapUniformLocation(info.Env(), info[0], &loc))
      return;
    const ElemT* ptr = nullptr;
    size_t count = 0;
    std::vector<ElemT> tmp;
    if (ExtractSequence<ElemT>(info, 1, 2, 3, &ptr, &count, &tmp) &&
        count >= Comps)
      GlFn(loc, static_cast<GLsizei>(count / Comps), ptr);
  }

  template <auto GlFn, size_t Elems>
  void GlUniformMat(const Napi::CallbackInfo& info) {
    GLint loc = -1;
    if (!MakeCurrent() || info.Length() < 3 ||
        !UnwrapUniformLocation(info.Env(), info[0], &loc))
      return;
    const GLboolean transpose =
        info[1].ToBoolean().Value() ? GL_TRUE : GL_FALSE;
    const float* ptr = nullptr;
    size_t count = 0;
    std::vector<float> tmp;
    if (ExtractSequence<float>(info, 2, 3, 4, &ptr, &count, &tmp) &&
        count >= Elems)
      GlFn(loc, static_cast<GLsizei>(count / Elems), transpose, ptr);
  }

  // ---- Static PropertyDescriptor factories for InitClass ----
  template <auto Fn, typename... Specs>
  static PropertyDescriptor Bind(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlCall<Fn, false, 0, Specs...>>(name);
  }
  template <auto Fn, typename... Specs>
  static PropertyDescriptor BindEs3(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlCall<Fn, true, 0, Specs...>>(name);
  }
  template <auto Fn, bool Es3, int64_t Fb, typename... Specs>
  static PropertyDescriptor BindFb(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlCall<Fn, Es3, Fb, Specs...>>(name);
  }
  template <auto Fn, const napi_type_tag* Tag, bool Es3 = false>
  static PropertyDescriptor BindGen(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlGenObj<Fn, Tag, Es3>>(name);
  }
  template <auto Fn, const napi_type_tag* Tag>
  static PropertyDescriptor BindCreate(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlCreateObj<Fn, Tag>>(name);
  }
  template <auto Fn, const napi_type_tag* Tag, bool Es3 = false>
  static PropertyDescriptor BindDel(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlDeleteObj<Fn, Tag, Es3>>(name);
  }
  template <auto Fn, const napi_type_tag* Tag, bool Es3 = false>
  static PropertyDescriptor BindIs(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlCall<Fn, Es3, 0, Handle<Tag, false>>>(name);
  }
  template <auto Fn, bool Es3 = false>
  static PropertyDescriptor BindUnif(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlUniformScalar<Fn, Es3>>(name);
  }
  template <auto Fn, size_t Comps, bool Es3 = false>
  static PropertyDescriptor BindUnifV(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlUniformVec<Fn, Comps, Es3>>(name);
  }
  template <auto Fn, size_t Elems>
  static PropertyDescriptor BindUnifM(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlUniformMat<Fn, Elems>>(name);
  }
  template <auto Fn, size_t N>
  static PropertyDescriptor BindAttrV(const char* name) {
    return InstanceMethod<&AngleWebGLContext::GlAttribFv<Fn, N>>(name);
  }

  // ---- Custom methods (lifecycle, IOSurface FBO virtualization, WebGL transforms) ----
  Napi::Value GetDrawingBufferWidth(const Napi::CallbackInfo& info);
  Napi::Value GetDrawingBufferHeight(const Napi::CallbackInfo& info);
  Napi::Value Resize(const Napi::CallbackInfo& info);
  Napi::Value GetContextAttributes(const Napi::CallbackInfo& info);
  Napi::Value IsContextLost(const Napi::CallbackInfo& info);
  void BufferData(const Napi::CallbackInfo& info);
  void BufferSubData(const Napi::CallbackInfo& info);
  void ShaderSource(const Napi::CallbackInfo& info);
  Napi::Value GetShaderPrecisionFormat(const Napi::CallbackInfo& info);
  Napi::Value GetUniformLocation(const Napi::CallbackInfo& info);
  void TexImage2D(const Napi::CallbackInfo& info);
  void TexSubImage2D(const Napi::CallbackInfo& info);
  void PixelStorei(const Napi::CallbackInfo& info);
  void BindFramebuffer(const Napi::CallbackInfo& info);
  void DeleteFramebuffer(const Napi::CallbackInfo& info);
  void DrawBuffers(const Napi::CallbackInfo& info);
  void ReadBuffer(const Napi::CallbackInfo& info);
  void RenderbufferStorage(const Napi::CallbackInfo& info);
  void RenderbufferStorageMultisample(const Napi::CallbackInfo& info);
  Napi::Value GetParameter(const Napi::CallbackInfo& info);
  Napi::Value GetExtension(const Napi::CallbackInfo& info);
  Napi::Value GetSupportedExtensions(const Napi::CallbackInfo& info);
  void ReadPixels(const Napi::CallbackInfo& info);

  // ---- State ----
  std::shared_ptr<AngleDisplay> display_;
  EGLContext context_ = EGL_NO_CONTEXT;
  EGLSurface dummy_surface_ = EGL_NO_SURFACE;
  bool is_es3_ = true;
  bool destroyed_ = false;

  uint32_t drawing_width_ = 1;
  uint32_t drawing_height_ = 1;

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
  GLint unpack_row_length_ = 0;
  GLint unpack_skip_pixels_ = 0;
  GLint unpack_skip_rows_ = 0;
  GLint pack_alignment_ = 4;
  GLint pack_row_length_ = 0;
  GLint pack_skip_pixels_ = 0;
  GLint pack_skip_rows_ = 0;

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
    w = static_cast<uint32_t>(
        std::max<int64_t>(1, info[0].As<Napi::Number>().Int64Value()));
  }
  if (info.Length() >= 2 && info[1].IsNumber()) {
    h = static_cast<uint32_t>(
        std::max<int64_t>(1, info[1].As<Napi::Number>().Int64Value()));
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

void AngleWebGLContext::AttachDepthStencilRbo(uint32_t w, uint32_t h,
                                              GLuint* out_rbo) {
  if (!opt_depth_ && !opt_stencil_) return;
  glGenRenderbuffers(1, out_rbo);
  glBindRenderbuffer(GL_RENDERBUFFER, *out_rbo);
  glRenderbufferStorage(GL_RENDERBUFFER,
                        is_es3_ ? GL_DEPTH24_STENCIL8 : GL_DEPTH_COMPONENT16,
                        static_cast<GLsizei>(w), static_cast<GLsizei>(h));
  glFramebufferRenderbuffer(
      GL_FRAMEBUFFER,
      is_es3_ ? GL_DEPTH_STENCIL_ATTACHMENT : GL_DEPTH_ATTACHMENT,
      GL_RENDERBUFFER, *out_rbo);
}

bool AngleWebGLContext::CreateOffscreenDefaultFBO(uint32_t w, uint32_t h) {
  DestroyOffscreenDefaultFBO();
  if (!MakeCurrent()) return false;

  GLint prev_tex2d = 0, prev_rbo = 0;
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
  AttachDepthStencilRbo(w, h, &offscreen_depth_rbo_);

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
  if (!display_ || context_ == EGL_NO_CONTEXT || !MakeCurrent()) return;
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

// ---- Accessors & Motolii IOSurface / Lifecycle Extensions ----

Napi::Value AngleWebGLContext::GetDrawingBufferWidth(
    const Napi::CallbackInfo& info) {
  return Napi::Number::New(info.Env(), drawing_width_);
}

Napi::Value AngleWebGLContext::GetDrawingBufferHeight(
    const Napi::CallbackInfo& info) {
  return Napi::Number::New(info.Env(), drawing_height_);
}

// Binds an existing macOS IOSurfaceID as the default FBO color attachment (BGRA8)
// via EGL_ANGLE_iosurface_client_buffer + depth/stencil renderbuffer. Zero CPU copy.
bool AngleWebGLContext::BindIOSurfaceHost(Napi::Env env, uint32_t id,
                                          uint32_t w, uint32_t h) {
#ifdef __APPLE__
  if (!MakeCurrent() || !display_->has_iosurface_client_buffer) {
    return false;
  }
  if (id == 0) {
    ReleaseIOSurface();
    SyncFramebufferBindings();
    return true;
  }
  if (w == 0 || h == 0) return false;

  // Fast path: same retained IOSurface and dimensions already attached.
  if (has_iosurface_ && iosurface_id_ == id && iosurface_w_ == w &&
      iosurface_h_ == h) {
    SyncFramebufferBindings();
    return true;
  }

  IOSurfaceRef surf = IOSurfaceLookup(static_cast<IOSurfaceID>(id));
  if (!surf) {
    std::fprintf(stderr, "[angle.node] IOSurfaceLookup(%u) failed\n", id);
    return false;
  }
  if (w > IOSurfaceGetWidth(surf) || h > IOSurfaceGetHeight(surf)) {
    std::fprintf(
        stderr,
        "[angle.node] IOSurface %u (%zux%zu) smaller than requested (%ux%u)\n",
        id, IOSurfaceGetWidth(surf), IOSurfaceGetHeight(surf), w, h);
    CFRelease(surf);
    return false;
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
    return false;
  }

  GLint prev_tex = 0, prev_rbo = 0;
  const GLenum binding_pname =
      (display_->gl_tex_target == GL_TEXTURE_RECTANGLE_ANGLE)
          ? GL_TEXTURE_BINDING_RECTANGLE_ANGLE
          : GL_TEXTURE_BINDING_2D;
  glGetIntegerv(binding_pname, &prev_tex);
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
    return false;
  }

  GLuint fbo = 0, depth_rbo = 0;
  glGenFramebuffers(1, &fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         display_->gl_tex_target, tex, 0);
  AttachDepthStencilRbo(w, h, &depth_rbo);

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
    return false;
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
  return true;
#else
  (void)env;
  (void)id;
  (void)w;
  (void)h;
  return false;
#endif
}

void AngleWebGLContext::UnbindIOSurfaceHost() {
  ReleaseIOSurface();
  if (MakeCurrent()) SyncFramebufferBindings();
}

// Flushes GL commands directly into the bound IOSurface with zero CPU pixel copy.
// wait=true (default) calls glFinish() for cross-process readers; wait=false uses glFlush().
bool AngleWebGLContext::FlushToSurfaceHost(bool wait) {
  if (!MakeCurrent()) return false;
  if (wait) {
    glFinish();
  } else {
    glFlush();
  }
  return true;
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

// ---- Context Attributes & Custom GL Methods ----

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
  if (!ExtractBufferView(info[1], &slice) ||
      !ApplyOptionalRange(info, 3, 4, &slice))
    return;
  glBufferData(target, static_cast<GLsizeiptr>(slice.byte_length), slice.data,
               usage);
}

void AngleWebGLContext::BufferSubData(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 3) return;
  const GLenum target = info[0].ToNumber().Uint32Value();
  const GLintptr dst_offset =
      static_cast<GLintptr>(info[1].ToNumber().Int64Value());
  BufferSlice slice;
  if (!ExtractBufferView(info[2], &slice) ||
      !ApplyOptionalRange(info, 3, 4, &slice))
    return;
  glBufferSubData(target, dst_offset,
                  static_cast<GLsizeiptr>(slice.byte_length), slice.data);
}

void AngleWebGLContext::ShaderSource(const Napi::CallbackInfo& info) {
  GLuint id = 0;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapGlHandle(info.Env(), info[0], kShaderTag, &id, false))
    return;
  const std::string src = info[1].ToString().Utf8Value();
  const char* ptr = src.c_str();
  const GLint len = static_cast<GLint>(src.size());
  glShaderSource(id, 1, &ptr, &len);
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

Napi::Value AngleWebGLContext::GetUniformLocation(
    const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  GLuint prog = 0;
  if (!MakeCurrent() || info.Length() < 2 ||
      !UnwrapGlHandle(env, info[0], kProgramTag, &prog, false))
    return env.Null();
  const std::string name = info[1].ToString().Utf8Value();
  return WrapUniformLocation(env, glGetUniformLocation(prog, name.c_str()));
}

bool AngleWebGLContext::ResolveSourceObjectPixels(
    Napi::Object src_obj, GLenum format, GLenum type, GLsizei* out_w,
    GLsizei* out_h, std::vector<uint8_t>* scratch,
    const void** out_pixels) const {
  if (!src_obj.Has("width") || !src_obj.Has("height") || !src_obj.Has("data"))
    return false;
  if (is_es3_) {
    GLint pbo = 0;
    glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, &pbo);
    if (pbo != 0) return false;
  }
  *out_w = src_obj.Get("width").ToNumber().Int32Value();
  *out_h = src_obj.Get("height").ToNumber().Int32Value();
  BufferSlice slice;
  if (!ExtractBufferView(src_obj.Get("data"), &slice)) return false;
  return MaybeTransformUnpackPixels(
      slice.data, slice.byte_length, *out_w, *out_h, format, type,
      unpack_flip_y_, unpack_premultiply_alpha_, unpack_alignment_,
      unpack_row_length_, unpack_skip_pixels_, unpack_skip_rows_, scratch,
      out_pixels);
}

bool AngleWebGLContext::ResolveArgPixels(const Napi::CallbackInfo& info,
                                         size_t arg_idx, GLsizei width,
                                         GLsizei height, GLenum format,
                                         GLenum type, bool allow_null,
                                         std::vector<uint8_t>* scratch,
                                         const void** out_pixels) const {
  GLint pbo = 0;
  if (is_es3_) glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, &pbo);
  if (info[arg_idx].IsNull() || info[arg_idx].IsUndefined()) {
    if (!allow_null && pbo == 0) return false;
    *out_pixels = nullptr;
    return true;
  }
  if (info[arg_idx].IsNumber()) {
    // Reject numeric PBO offsets unless PIXEL_UNPACK_BUFFER is actually bound.
    if (!is_es3_ || pbo == 0) return false;
    const double d = info[arg_idx].As<Napi::Number>().DoubleValue();
    if (!std::isfinite(d) || d < 0.0 ||
        d > static_cast<double>(std::numeric_limits<int64_t>::max()))
      return false;
    *out_pixels = reinterpret_cast<const void*>(
        static_cast<uintptr_t>(static_cast<uint64_t>(d)));
    return true;
  }
  if (pbo != 0) return false;
  BufferSlice slice;
  if (!ExtractBufferView(info[arg_idx], &slice) ||
      !ApplyOptionalRange(info, arg_idx + 1, 99, &slice))
    return false;
  return MaybeTransformUnpackPixels(
      slice.data, slice.byte_length, width, height, format, type,
      unpack_flip_y_, unpack_premultiply_alpha_, unpack_alignment_,
      unpack_row_length_, unpack_skip_pixels_, unpack_skip_rows_, scratch,
      out_pixels);
}

void AngleWebGLContext::TexImage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const size_t n = info.Length();
  std::vector<uint8_t> scratch;
  const void* pixels = nullptr;

  if (n == 6 && info[5].IsObject() && !info[5].IsNull()) {
    const GLenum target = info[0].ToNumber().Uint32Value();
    const GLint level = info[1].ToNumber().Int32Value();
    GLint internalformat = info[2].ToNumber().Int32Value();
    const GLenum format = info[3].ToNumber().Uint32Value();
    const GLenum type = NormalizeTexType(info[4].ToNumber().Uint32Value());
    if (is_es3_) internalformat = NormalizeInternalFormat(internalformat, type);
    GLsizei w = 0, h = 0;
    if (!ResolveSourceObjectPixels(info[5].As<Napi::Object>(), format, type, &w,
                                   &h, &scratch, &pixels))
      return;
    glTexImage2D(target, level, internalformat, w, h, 0, format, type, pixels);
    return;
  }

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
  if (!ResolveArgPixels(info, 8, width, height, format, type, true, &scratch,
                        &pixels))
    return;
  glTexImage2D(target, level, internalformat, width, height, border, format,
               type, pixels);
}

void AngleWebGLContext::TexSubImage2D(const Napi::CallbackInfo& info) {
  if (!MakeCurrent()) return;
  const size_t n = info.Length();
  std::vector<uint8_t> scratch;
  const void* pixels = nullptr;

  if (n == 7 && info[6].IsObject() && !info[6].IsNull()) {
    const GLenum target = info[0].ToNumber().Uint32Value();
    const GLint level = info[1].ToNumber().Int32Value();
    const GLint xoff = info[2].ToNumber().Int32Value();
    const GLint yoff = info[3].ToNumber().Int32Value();
    const GLenum format = info[4].ToNumber().Uint32Value();
    const GLenum type = NormalizeTexType(info[5].ToNumber().Uint32Value());
    GLsizei w = 0, h = 0;
    if (!ResolveSourceObjectPixels(info[6].As<Napi::Object>(), format, type, &w,
                                   &h, &scratch, &pixels))
      return;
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
  if (!ResolveArgPixels(info, 8, width, height, format, type, false, &scratch,
                        &pixels))
    return;
  glTexSubImage2D(target, level, xoff, yoff, width, height, format, type,
                  pixels);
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
  const bool valid_align = (param == 1 || param == 2 || param == 4 || param == 8);
  if (pname == GL_UNPACK_ALIGNMENT && valid_align) unpack_alignment_ = param;
  if (pname == GL_PACK_ALIGNMENT && valid_align) pack_alignment_ = param;
  if (is_es3_ && param >= 0) {
    if (pname == GL_UNPACK_ROW_LENGTH) unpack_row_length_ = param;
    else if (pname == GL_UNPACK_SKIP_PIXELS) unpack_skip_pixels_ = param;
    else if (pname == GL_UNPACK_SKIP_ROWS) unpack_skip_rows_ = param;
    else if (pname == GL_PACK_ROW_LENGTH) pack_row_length_ = param;
    else if (pname == GL_PACK_SKIP_PIXELS) pack_skip_pixels_ = param;
    else if (pname == GL_PACK_SKIP_ROWS) pack_skip_rows_ = param;
  }
  glPixelStorei(pname, param);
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

void AngleWebGLContext::DeleteFramebuffer(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 1) return;
  GlHandle* h = UnwrapTaggedPtr<GlHandle>(info.Env(), info[0], kFramebufferTag);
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

// ---- Queries, Extensions & ReadPixels ----

Napi::Value AngleWebGLContext::GetParameter(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  const uint32_t pname = info[0].ToNumber().Uint32Value();

  auto get_handle = [&](const napi_type_tag& tag) {
    GLint id = 0;
    glGetIntegerv(pname, &id);
    return id ? WrapGlHandle(env, tag, static_cast<GLuint>(id)) : env.Null();
  };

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
      return Napi::String::New(
          env, std::string(is_es3_ ? "WebGL 2.0 (" : "WebGL 1.0 (") +
                   (s ? s : "OpenGL ES") + ")");
    }
    case GL_SHADING_LANGUAGE_VERSION: {
      const char* s = reinterpret_cast<const char*>(
          glGetString(GL_SHADING_LANGUAGE_VERSION));
      return Napi::String::New(
          env,
          std::string(is_es3_ ? "WebGL GLSL ES 3.00 (" : "WebGL GLSL ES 1.00 (") +
              (s ? s : "OpenGL ES GLSL ES") + ")");
    }

    // Virtualized default framebuffer bindings
    case GL_FRAMEBUFFER_BINDING:  // also GL_DRAW_FRAMEBUFFER_BINDING
      return bound_draw_fbo_ ? WrapGlHandle(env, kFramebufferTag, bound_draw_fbo_)
                             : env.Null();
    case GL_READ_FRAMEBUFFER_BINDING:
      return bound_read_fbo_ ? WrapGlHandle(env, kFramebufferTag, bound_read_fbo_)
                             : env.Null();

    // Object handle bindings
    case GL_CURRENT_PROGRAM:
      return get_handle(kProgramTag);
    case GL_ARRAY_BUFFER_BINDING:
    case GL_ELEMENT_ARRAY_BUFFER_BINDING:
    case GL_UNIFORM_BUFFER_BINDING:
    case GL_COPY_READ_BUFFER_BINDING:
    case GL_COPY_WRITE_BUFFER_BINDING:
    case GL_PIXEL_PACK_BUFFER_BINDING:
    case GL_PIXEL_UNPACK_BUFFER_BINDING:
    case GL_TRANSFORM_FEEDBACK_BUFFER_BINDING:
      return get_handle(kBufferTag);
    case GL_RENDERBUFFER_BINDING:
      return get_handle(kRenderbufferTag);
    case GL_TEXTURE_BINDING_2D:
    case GL_TEXTURE_BINDING_CUBE_MAP:
    case GL_TEXTURE_BINDING_3D:
    case GL_TEXTURE_BINDING_2D_ARRAY:
      return get_handle(kTextureTag);
    case GL_VERTEX_ARRAY_BINDING:
      return get_handle(kVertexArrayTag);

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
    case GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT: {
      GLfloat v = 0.0f;
      glGetFloatv(pname, &v);
      return Napi::Number::New(env, v);
    }

    // Float2 / Float4 parameters
    case GL_ALIASED_LINE_WIDTH_RANGE:
    case GL_ALIASED_POINT_SIZE_RANGE:
    case GL_DEPTH_RANGE: {
      auto arr = Napi::Float32Array::New(env, 2);
      glGetFloatv(pname, arr.Data());
      return arr;
    }
    case GL_BLEND_COLOR:
    case GL_COLOR_CLEAR_VALUE: {
      auto arr = Napi::Float32Array::New(env, 4);
      glGetFloatv(pname, arr.Data());
      return arr;
    }

    // Int2 / Int4 parameters
    case GL_MAX_VIEWPORT_DIMS: {
      auto arr = Napi::Int32Array::New(env, 2);
      glGetIntegerv(pname, reinterpret_cast<GLint*>(arr.Data()));
      return arr;
    }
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

Napi::Value AngleWebGLContext::GetExtension(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (!MakeCurrent() || info.Length() < 1) return env.Null();
  const std::string name = info[0].ToString().Utf8Value();
  Napi::Object self = info.This().As<Napi::Object>();

  auto make_ext =
      [&](std::initializer_list<std::pair<const char*, uint32_t>> consts = {},
          std::initializer_list<std::pair<const char*, const char*>> methods =
              {}) -> Napi::Object {
    Napi::Object ext = Napi::Object::New(env);
    for (const auto& [k, v] : consts) ext.Set(k, Napi::Number::New(env, v));
    for (const auto& [k, m] : methods) ext.Set(k, BindSelfMethod(env, self, m));
    return ext;
  };

  if (name == "EXT_color_buffer_float") {
    return (is_es3_ && HasGlExtension("GL_EXT_color_buffer_float"))
               ? Napi::Value(make_ext())
               : env.Null();
  }
  if (name == "EXT_color_buffer_half_float") {
    if (!HasGlExtension("GL_EXT_color_buffer_half_float") &&
        !HasGlExtension("GL_EXT_color_buffer_float"))
      return env.Null();
    return make_ext({
        {"RGBA16F_EXT", GL_RGBA16F},
        {"RGB16F_EXT", GL_RGB16F},
        {"FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE_EXT",
         GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE_EXT},
        {"UNSIGNED_NORMALIZED_EXT", GL_UNSIGNED_NORMALIZED_EXT},
    });
  }
  if (name == "EXT_float_blend") {
    return HasGlExtension("GL_EXT_float_blend") ? Napi::Value(make_ext())
                                                : env.Null();
  }
  if (name == "OES_texture_float_linear") {
    return HasGlExtension("GL_OES_texture_float_linear")
               ? Napi::Value(make_ext())
               : env.Null();
  }
  if (name == "OES_texture_half_float_linear") {
    return (is_es3_ || HasGlExtension("GL_OES_texture_half_float_linear"))
               ? Napi::Value(make_ext())
               : env.Null();
  }
  if (name == "OES_texture_float") {
    return (is_es3_ || HasGlExtension("GL_OES_texture_float"))
               ? Napi::Value(make_ext())
               : env.Null();
  }
  if (name == "OES_texture_half_float") {
    return (is_es3_ || HasGlExtension("GL_OES_texture_half_float"))
               ? Napi::Value(make_ext({{"HALF_FLOAT_OES", GL_HALF_FLOAT_OES}}))
               : env.Null();
  }
  if (name == "OES_element_index_uint") {
    return (is_es3_ || HasGlExtension("GL_OES_element_index_uint"))
               ? Napi::Value(make_ext())
               : env.Null();
  }
  if (name == "OES_standard_derivatives") {
    return (is_es3_ || HasGlExtension("GL_OES_standard_derivatives"))
               ? Napi::Value(make_ext({{"FRAGMENT_SHADER_DERIVATIVE_HINT_OES",
                                        GL_FRAGMENT_SHADER_DERIVATIVE_HINT_OES}}))
               : env.Null();
  }
  if (name == "OES_vertex_array_object") {
    if (!is_es3_) return env.Null();
    return make_ext({{"VERTEX_ARRAY_BINDING_OES", GL_VERTEX_ARRAY_BINDING}},
                    {{"createVertexArrayOES", "createVertexArray"},
                     {"deleteVertexArrayOES", "deleteVertexArray"},
                     {"isVertexArrayOES", "isVertexArray"},
                     {"bindVertexArrayOES", "bindVertexArray"}});
  }
  if (name == "ANGLE_instanced_arrays") {
    if (!is_es3_) return env.Null();
    return make_ext(
        {{"VERTEX_ATTRIB_ARRAY_DIVISOR_ANGLE", GL_VERTEX_ATTRIB_ARRAY_DIVISOR}},
        {{"drawArraysInstancedANGLE", "drawArraysInstanced"},
         {"drawElementsInstancedANGLE", "drawElementsInstanced"},
         {"vertexAttribDivisorANGLE", "vertexAttribDivisor"}});
  }
  if (name == "WEBGL_draw_buffers") {
    if (!is_es3_) return env.Null();
    Napi::Object ext = make_ext(
        {{"MAX_COLOR_ATTACHMENTS_WEBGL", GL_MAX_COLOR_ATTACHMENTS},
         {"MAX_DRAW_BUFFERS_WEBGL", GL_MAX_DRAW_BUFFERS}},
        {{"drawBuffersWEBGL", "drawBuffers"}});
    for (int i = 0; i < 8; ++i) {
      ext.Set("COLOR_ATTACHMENT" + std::to_string(i) + "_WEBGL",
              Napi::Number::New(env, GL_COLOR_ATTACHMENT0 + i));
      ext.Set("DRAW_BUFFER" + std::to_string(i) + "_WEBGL",
              Napi::Number::New(env, GL_DRAW_BUFFER0 + i));
    }
    return ext;
  }
  if (name == "EXT_texture_filter_anisotropic" ||
      name == "WEBKIT_EXT_texture_filter_anisotropic") {
    if (!HasGlExtension("GL_EXT_texture_filter_anisotropic")) return env.Null();
    return make_ext({
        {"TEXTURE_MAX_ANISOTROPY_EXT", GL_TEXTURE_MAX_ANISOTROPY_EXT},
        {"MAX_TEXTURE_MAX_ANISOTROPY_EXT", GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT},
    });
  }
  if (name == "WEBGL_debug_renderer_info") {
    return make_ext({{"UNMASKED_VENDOR_WEBGL", kUnmaskedVendorWebGL},
                     {"UNMASKED_RENDERER_WEBGL", kUnmaskedRendererWebGL}});
  }
  if (name == "WEBGL_depth_texture") {
    return (is_es3_ || HasGlExtension("GL_OES_depth_texture"))
               ? Napi::Value(
                     make_ext({{"UNSIGNED_INT_24_8_WEBGL", GL_UNSIGNED_INT_24_8}}))
               : env.Null();
  }
  if (name == "EXT_blend_minmax") {
    return (is_es3_ || HasGlExtension("GL_EXT_blend_minmax"))
               ? Napi::Value(make_ext({{"MIN_EXT", GL_MIN}, {"MAX_EXT", GL_MAX}}))
               : env.Null();
  }
  if (name == "EXT_sRGB") {
    if (!is_es3_ && !HasGlExtension("GL_EXT_sRGB")) return env.Null();
    return make_ext({
        {"SRGB_EXT", GL_SRGB_EXT},
        {"SRGB_ALPHA_EXT", GL_SRGB_ALPHA_EXT},
        {"SRGB8_ALPHA8_EXT", GL_SRGB8_ALPHA8_EXT},
        {"FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING_EXT",
         GL_FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING_EXT},
    });
  }
  if (name == "EXT_shader_texture_lod" || name == "EXT_frag_depth") {
    return make_ext();
  }
  if (name == "WEBGL_lose_context") {
    Napi::Object ext = make_ext();
    auto self_ref = std::make_shared<Napi::ObjectReference>(Napi::Persistent(self));
    ext.Set("loseContext",
            Napi::Function::New(env, [self_ref](const Napi::CallbackInfo&) {
              if (!self_ref->IsEmpty()) {
                if (auto* ctx = Napi::ObjectWrap<AngleWebGLContext>::Unwrap(
                        self_ref->Value())) {
                  ctx->DestroyHost();
                }
              }
            }));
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
    for (const char* e : {"OES_vertex_array_object", "ANGLE_instanced_arrays",
                          "WEBGL_draw_buffers", "OES_texture_float",
                          "OES_texture_half_float",
                          "OES_texture_half_float_linear",
                          "OES_element_index_uint", "OES_standard_derivatives",
                          "WEBGL_depth_texture", "EXT_blend_minmax", "EXT_sRGB"})
      exts.push_back(e);
  }
  if (HasGlExtension("GL_OES_texture_float_linear"))
    exts.push_back("OES_texture_float_linear");
  if (HasGlExtension("GL_EXT_float_blend")) exts.push_back("EXT_float_blend");
  if (HasGlExtension("GL_EXT_texture_filter_anisotropic"))
    exts.push_back("EXT_texture_filter_anisotropic");
  for (const char* e : {"EXT_shader_texture_lod", "EXT_frag_depth",
                        "WEBGL_debug_renderer_info", "WEBGL_lose_context"})
    exts.push_back(e);

  Napi::Array out = Napi::Array::New(env, exts.size());
  for (size_t i = 0; i < exts.size(); ++i)
    out.Set(static_cast<uint32_t>(i), Napi::String::New(env, exts[i]));
  return out;
}

void AngleWebGLContext::ReadPixels(const Napi::CallbackInfo& info) {
  if (!MakeCurrent() || info.Length() < 7) return;
  const GLint x = info[0].ToNumber().Int32Value();
  const GLint y = info[1].ToNumber().Int32Value();
  const GLsizei width = info[2].ToNumber().Int32Value();
  const GLsizei height = info[3].ToNumber().Int32Value();
  const GLenum format = info[4].ToNumber().Uint32Value();
  const GLenum type = NormalizeTexType(info[5].ToNumber().Uint32Value());
  if (width < 0 || height < 0) return;

  GLint pbo = 0;
  if (is_es3_) glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &pbo);

  if (info[6].IsNumber()) {
    // Reject numeric PBO offsets unless PIXEL_PACK_BUFFER is bound.
    if (!is_es3_ || pbo == 0) return;
    const double d = info[6].As<Napi::Number>().DoubleValue();
    if (!std::isfinite(d) || d < 0.0 ||
        d > static_cast<double>(std::numeric_limits<int64_t>::max()))
      return;
    glReadPixels(
        x, y, width, height, format, type,
        reinterpret_cast<void*>(static_cast<uintptr_t>(static_cast<uint64_t>(d))));
    return;
  }
  if (pbo != 0) return;

  BufferSlice slice;
  if (!ExtractBufferView(info[6], &slice) ||
      !ApplyOptionalRange(info, 7, 99, &slice))
    return;
  size_t needed = 0;
  if (!RequiredPixelBytes(width, height, format, type, pack_alignment_, &needed,
                          nullptr, nullptr, pack_row_length_, pack_skip_pixels_,
                          pack_skip_rows_) ||
      slice.byte_length < needed)
    return;
  glReadPixels(x, y, width, height, format, type, slice.data);
}

// ---- Class Registration & Generated WebGL1/2 Constants ----

struct GlConstEntry {
  const char* name;
  uint32_t value;
};

const GlConstEntry kWebGLConstants[] = {
#include "angle_webgl_constants.inc"
};

Napi::Function AngleWebGLContext::InitClass(Napi::Env env) {
  using Self = AngleWebGLContext;
  std::vector<PropertyDescriptor> props = {
      // Dynamic drawing buffer properties
      InstanceAccessor<&Self::GetDrawingBufferWidth>("drawingBufferWidth"),
      InstanceAccessor<&Self::GetDrawingBufferHeight>("drawingBufferHeight"),
      InstanceMethod<&Self::Resize>("resize"),

      // Context info
      InstanceMethod<&Self::GetContextAttributes>("getContextAttributes"),
      InstanceMethod<&Self::IsContextLost>("isContextLost"),

      // Viewport / scissor / clear / state
      Bind<glViewport>("viewport"),
      Bind<glScissor>("scissor"),
      Bind<glClear>("clear"),
      Bind<glClearColor>("clearColor"),
      Bind<glClearDepthf>("clearDepth"),
      Bind<glClearStencil>("clearStencil"),
      Bind<glEnable>("enable"),
      Bind<glDisable>("disable"),
      Bind<glIsEnabled>("isEnabled"),
      Bind<glBlendFunc>("blendFunc"),
      Bind<glBlendFuncSeparate>("blendFuncSeparate"),
      Bind<glBlendEquation>("blendEquation"),
      Bind<glBlendEquationSeparate>("blendEquationSeparate"),
      Bind<glBlendColor>("blendColor"),
      Bind<glDepthFunc>("depthFunc"),
      Bind<glDepthMask>("depthMask"),
      Bind<glDepthRangef>("depthRange"),
      Bind<glCullFace>("cullFace"),
      Bind<glFrontFace>("frontFace"),
      Bind<glColorMask>("colorMask"),
      Bind<glLineWidth>("lineWidth"),
      Bind<glPolygonOffset>("polygonOffset"),
      Bind<glSampleCoverage>("sampleCoverage"),
      Bind<glHint>("hint"),
      Bind<glStencilFunc>("stencilFunc"),
      Bind<glStencilFuncSeparate>("stencilFuncSeparate"),
      Bind<glStencilMask>("stencilMask"),
      Bind<glStencilMaskSeparate>("stencilMaskSeparate"),
      Bind<glStencilOp>("stencilOp"),
      Bind<glStencilOpSeparate>("stencilOpSeparate"),

      // Buffers
      BindGen<glGenBuffers, &kBufferTag>("createBuffer"),
      Bind<glBindBuffer, Auto, Handle<&kBufferTag>>("bindBuffer"),
      BindEs3<glBindBufferBase, Auto, Auto, Handle<&kBufferTag>>("bindBufferBase"),
      BindEs3<glBindBufferRange, Auto, Auto, Handle<&kBufferTag>, Auto, Auto>("bindBufferRange"),
      InstanceMethod<&Self::BufferData>("bufferData"),
      InstanceMethod<&Self::BufferSubData>("bufferSubData"),
      BindDel<glDeleteBuffers, &kBufferTag>("deleteBuffer"),
      BindIs<glIsBuffer, &kBufferTag>("isBuffer"),

      // Shaders & programs
      BindCreate<glCreateShader, &kShaderTag>("createShader"),
      InstanceMethod<&Self::ShaderSource>("shaderSource"),
      Bind<glCompileShader, Handle<&kShaderTag, false>>("compileShader"),
      InstanceMethod<&Self::GlObjectParam<glGetShaderiv, &kShaderTag, false>>("getShaderParameter"),
      InstanceMethod<&Self::GlInfoLog<glGetShaderiv, glGetShaderInfoLog, &kShaderTag>>("getShaderInfoLog"),
      InstanceMethod<&Self::GetShaderPrecisionFormat>("getShaderPrecisionFormat"),
      BindDel<glDeleteShader, &kShaderTag>("deleteShader"),
      BindIs<glIsShader, &kShaderTag>("isShader"),

      BindCreate<glCreateProgram, &kProgramTag>("createProgram"),
      Bind<glAttachShader, Handle<&kProgramTag, false>, Handle<&kShaderTag, false>>("attachShader"),
      Bind<glDetachShader, Handle<&kProgramTag, false>, Handle<&kShaderTag, false>>("detachShader"),
      Bind<glLinkProgram, Handle<&kProgramTag, false>>("linkProgram"),
      Bind<glValidateProgram, Handle<&kProgramTag, false>>("validateProgram"),
      InstanceMethod<&Self::GlObjectParam<glGetProgramiv, &kProgramTag, true>>("getProgramParameter"),
      InstanceMethod<&Self::GlInfoLog<glGetProgramiv, glGetProgramInfoLog, &kProgramTag>>("getProgramInfoLog"),
      Bind<glUseProgram, Handle<&kProgramTag>>("useProgram"),
      BindDel<glDeleteProgram, &kProgramTag>("deleteProgram"),
      BindIs<glIsProgram, &kProgramTag>("isProgram"),
      Bind<glBindAttribLocation, Handle<&kProgramTag, false>, Auto, Auto>("bindAttribLocation"),
      InstanceMethod<&Self::GlActiveInfo<glGetActiveAttrib, GL_ACTIVE_ATTRIBUTE_MAX_LENGTH>>("getActiveAttrib"),
      InstanceMethod<&Self::GlActiveInfo<glGetActiveUniform, GL_ACTIVE_UNIFORM_MAX_LENGTH>>("getActiveUniform"),
      BindFb<glGetUniformBlockIndex, true, GL_INVALID_INDEX, Handle<&kProgramTag, false>, Auto>("getUniformBlockIndex"),
      BindEs3<glUniformBlockBinding, Handle<&kProgramTag, false>, Auto, Auto>("uniformBlockBinding"),

      // Vertex attributes & VAOs
      BindFb<glGetAttribLocation, false, -1, Handle<&kProgramTag, false>, Auto>("getAttribLocation"),
      InstanceMethod<&Self::GetUniformLocation>("getUniformLocation"),
      Bind<glEnableVertexAttribArray>("enableVertexAttribArray"),
      Bind<glDisableVertexAttribArray>("disableVertexAttribArray"),
      Bind<glVertexAttribPointer, Auto, Auto, Auto, Auto, Auto, BufferOffset<GL_ARRAY_BUFFER_BINDING>>("vertexAttribPointer"),
      BindEs3<glVertexAttribIPointer, Auto, Auto, Auto, Auto, BufferOffset<GL_ARRAY_BUFFER_BINDING>>("vertexAttribIPointer"),
      BindEs3<glVertexAttribDivisor>("vertexAttribDivisor"),
      Bind<glVertexAttrib1f>("vertexAttrib1f"),
      Bind<glVertexAttrib2f>("vertexAttrib2f"),
      Bind<glVertexAttrib3f>("vertexAttrib3f"),
      Bind<glVertexAttrib4f>("vertexAttrib4f"),
      BindAttrV<glVertexAttrib1fv, 1>("vertexAttrib1fv"),
      BindAttrV<glVertexAttrib2fv, 2>("vertexAttrib2fv"),
      BindAttrV<glVertexAttrib3fv, 3>("vertexAttrib3fv"),
      BindAttrV<glVertexAttrib4fv, 4>("vertexAttrib4fv"),

      BindGen<glGenVertexArrays, &kVertexArrayTag, true>("createVertexArray"),
      BindEs3<glBindVertexArray, Handle<&kVertexArrayTag>>("bindVertexArray"),
      BindDel<glDeleteVertexArrays, &kVertexArrayTag, true>("deleteVertexArray"),
      BindIs<glIsVertexArray, &kVertexArrayTag, true>("isVertexArray"),

      // Uniforms
      BindUnif<glUniform1f>("uniform1f"),
      BindUnif<glUniform2f>("uniform2f"),
      BindUnif<glUniform3f>("uniform3f"),
      BindUnif<glUniform4f>("uniform4f"),
      BindUnif<glUniform1i>("uniform1i"),
      BindUnif<glUniform2i>("uniform2i"),
      BindUnif<glUniform3i>("uniform3i"),
      BindUnif<glUniform4i>("uniform4i"),
      BindUnif<glUniform1ui, true>("uniform1ui"),
      BindUnif<glUniform2ui, true>("uniform2ui"),
      BindUnif<glUniform3ui, true>("uniform3ui"),
      BindUnif<glUniform4ui, true>("uniform4ui"),
      BindUnifV<glUniform1fv, 1>("uniform1fv"),
      BindUnifV<glUniform2fv, 2>("uniform2fv"),
      BindUnifV<glUniform3fv, 3>("uniform3fv"),
      BindUnifV<glUniform4fv, 4>("uniform4fv"),
      BindUnifV<glUniform1iv, 1>("uniform1iv"),
      BindUnifV<glUniform2iv, 2>("uniform2iv"),
      BindUnifV<glUniform3iv, 3>("uniform3iv"),
      BindUnifV<glUniform4iv, 4>("uniform4iv"),
      BindUnifV<glUniform1uiv, 1, true>("uniform1uiv"),
      BindUnifV<glUniform2uiv, 2, true>("uniform2uiv"),
      BindUnifV<glUniform3uiv, 3, true>("uniform3uiv"),
      BindUnifV<glUniform4uiv, 4, true>("uniform4uiv"),
      BindUnifM<glUniformMatrix2fv, 4>("uniformMatrix2fv"),
      BindUnifM<glUniformMatrix3fv, 9>("uniformMatrix3fv"),
      BindUnifM<glUniformMatrix4fv, 16>("uniformMatrix4fv"),

      // Textures & pixel store
      BindGen<glGenTextures, &kTextureTag>("createTexture"),
      Bind<glActiveTexture>("activeTexture"),
      Bind<glBindTexture, Auto, Handle<&kTextureTag>>("bindTexture"),
      InstanceMethod<&Self::TexImage2D>("texImage2D"),
      InstanceMethod<&Self::TexSubImage2D>("texSubImage2D"),
      BindEs3<glTexStorage2D>("texStorage2D"),
      Bind<glCopyTexImage2D>("copyTexImage2D"),
      Bind<glCopyTexSubImage2D>("copyTexSubImage2D"),
      Bind<glTexParameteri>("texParameteri"),
      Bind<glTexParameterf>("texParameterf"),
      Bind<glGenerateMipmap>("generateMipmap"),
      InstanceMethod<&Self::PixelStorei>("pixelStorei"),
      BindDel<glDeleteTextures, &kTextureTag>("deleteTexture"),
      BindIs<glIsTexture, &kTextureTag>("isTexture"),

      // Framebuffers & renderbuffers
      BindGen<glGenFramebuffers, &kFramebufferTag>("createFramebuffer"),
      InstanceMethod<&Self::BindFramebuffer>("bindFramebuffer"),
      Bind<glFramebufferTexture2D, Auto, Auto, Auto, Handle<&kTextureTag>, Auto>("framebufferTexture2D"),
      Bind<glFramebufferRenderbuffer, Auto, Auto, Auto, Handle<&kRenderbufferTag>>("framebufferRenderbuffer"),
      Bind<glCheckFramebufferStatus>("checkFramebufferStatus"),
      InstanceMethod<&Self::DeleteFramebuffer>("deleteFramebuffer"),
      BindIs<glIsFramebuffer, &kFramebufferTag>("isFramebuffer"),
      InstanceMethod<&Self::DrawBuffers>("drawBuffers"),
      InstanceMethod<&Self::ReadBuffer>("readBuffer"),
      BindEs3<glBlitFramebuffer>("blitFramebuffer"),

      BindGen<glGenRenderbuffers, &kRenderbufferTag>("createRenderbuffer"),
      Bind<glBindRenderbuffer, Auto, Handle<&kRenderbufferTag>>("bindRenderbuffer"),
      InstanceMethod<&Self::RenderbufferStorage>("renderbufferStorage"),
      InstanceMethod<&Self::RenderbufferStorageMultisample>("renderbufferStorageMultisample"),
      BindDel<glDeleteRenderbuffers, &kRenderbufferTag>("deleteRenderbuffer"),
      BindIs<glIsRenderbuffer, &kRenderbufferTag>("isRenderbuffer"),

      // Drawing
      Bind<glDrawArrays>("drawArrays"),
      Bind<glDrawElements, Auto, Auto, Auto, BufferOffset<GL_ELEMENT_ARRAY_BUFFER_BINDING>>("drawElements"),
      BindEs3<glDrawArraysInstanced>("drawArraysInstanced"),
      BindEs3<glDrawElementsInstanced, Auto, Auto, Auto, BufferOffset<GL_ELEMENT_ARRAY_BUFFER_BINDING>, Auto>("drawElementsInstanced"),

      // Queries, extensions, sync, readback
      InstanceMethod<&Self::GetParameter>("getParameter"),
      BindFb<glGetError, false, kContextLostWebGL>("getError"),
      InstanceMethod<&Self::GetExtension>("getExtension"),
      InstanceMethod<&Self::GetSupportedExtensions>("getSupportedExtensions"),
      Bind<glFinish>("finish"),
      Bind<glFlush>("flush"),
      InstanceMethod<&Self::ReadPixels>("readPixels"),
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

AngleWebGLContext* UnwrapContext(Napi::Env env, Napi::Value val) {
  auto* data = env.GetInstanceData<AddonData>();
  if (!data || data->ctor.IsEmpty() || !val.IsObject()) return nullptr;
  Napi::Object obj = val.As<Napi::Object>();
  if (!obj.InstanceOf(data->ctor.Value())) return nullptr;
  return Napi::ObjectWrap<AngleWebGLContext>::Unwrap(obj);
}

Napi::Value BindIOSurfaceHostFn(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() < 2) return Napi::Boolean::New(env, false);
  auto* ctx = UnwrapContext(env, info[0]);
  if (!ctx) return Napi::Boolean::New(env, false);
  const uint32_t id = info[1].IsNumber()
                          ? info[1].As<Napi::Number>().Uint32Value()
                          : 0u;
  if (id == 0) {
    return Napi::Boolean::New(env, ctx->BindIOSurfaceHost(env, 0, 0, 0));
  }
  if (info.Length() < 4 || !info[2].IsNumber() || !info[3].IsNumber()) {
    return Napi::Boolean::New(env, false);
  }
  const uint32_t w = info[2].As<Napi::Number>().Uint32Value();
  const uint32_t h = info[3].As<Napi::Number>().Uint32Value();
  return Napi::Boolean::New(env, ctx->BindIOSurfaceHost(env, id, w, h));
}

Napi::Value UnbindIOSurfaceHostFn(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() >= 1) {
    if (auto* ctx = UnwrapContext(env, info[0])) ctx->UnbindIOSurfaceHost();
  }
  return env.Undefined();
}

Napi::Value FlushToSurfaceHostFn(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() < 1) return Napi::Boolean::New(env, false);
  auto* ctx = UnwrapContext(env, info[0]);
  if (!ctx) return Napi::Boolean::New(env, false);
  const bool wait = (info.Length() >= 2 && info[1].IsBoolean())
                        ? info[1].As<Napi::Boolean>().Value()
                        : true;
  return Napi::Boolean::New(env, ctx->FlushToSurfaceHost(wait));
}

Napi::Value DestroyContextHostFn(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() >= 1) {
    if (auto* ctx = UnwrapContext(env, info[0])) ctx->DestroyHost();
  }
  return env.Undefined();
}

}  // namespace

NAPI_MODULE_EXPORT Napi::Object Initialize(Napi::Env env, Napi::Object exports) {
  Napi::Function ctor = AngleWebGLContext::InitClass(env);
  auto* data = new AddonData();
  data->ctor = Napi::Persistent(ctor);
  env.SetInstanceData(data);

  exports.Set("createContext", Napi::Function::New<CreateContext>(env));
  exports.Set("bindIOSurface", Napi::Function::New<BindIOSurfaceHostFn>(env));
  exports.Set("unbindIOSurface", Napi::Function::New<UnbindIOSurfaceHostFn>(env));
  exports.Set("flushToSurface", Napi::Function::New<FlushToSurfaceHostFn>(env));
  exports.Set("destroyContext", Napi::Function::New<DestroyContextHostFn>(env));
  exports.Set("WebGL2RenderingContext", ctor);
  return exports;
}

NODE_API_MODULE(addon, Initialize)
