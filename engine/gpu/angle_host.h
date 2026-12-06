#ifndef MOTOLII_GPU_ANGLE_HOST_H_
#define MOTOLII_GPU_ANGLE_HOST_H_
// Native OpenGL ES 2.0/3.0 (WebGL 1/2) host backed by Google ANGLE on Metal.
// Draws directly into unified SharedImages (zero-copy IOSurface + MTLSharedEvent
// SharedFence sync) with zero GLSL->WGSL translation.

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

class SharedImage;

struct AngleUniformInfo {
  std::string name;
  int location = -1;
  uint32_t gl_type = 0;  // GL_FLOAT, GL_FLOAT_VEC2..4, GL_INT, GL_SAMPLER_2D...
  int size = 1;
};

struct AngleUniformValue {
  std::string name;
  int count = 1;  // 1..4 floats (or 1 int when is_int)
  float f[4] = {0.f, 0.f, 0.f, 0.f};
  int i = 0;
  bool is_int = false;
};

// Pure ANGLE offscreen FBO texture for intermediate / persistent multi-pass
// targets (RGBA8 or RGBA16F without IOSurface overhead).
class AngleRenderTarget {
 public:
  ~AngleRenderTarget();
  AngleRenderTarget(const AngleRenderTarget&) = delete;
  AngleRenderTarget& operator=(const AngleRenderTarget&) = delete;

  uint32_t width() const;
  uint32_t height() const;
  bool is_float() const;
  void clear();

 private:
  friend class AngleHost;
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit AngleRenderTarget(std::unique_ptr<Impl> impl);
};

// Pure ANGLE 2D texture for CPU-uploaded strips (e.g. ISF audio / audioFFT).
class AngleTexture {
 public:
  ~AngleTexture();
  AngleTexture(const AngleTexture&) = delete;
  AngleTexture& operator=(const AngleTexture&) = delete;

  uint32_t width() const;
  uint32_t height() const;
  bool upload_rgba8(uint32_t w, uint32_t h, const uint8_t* rgba);

 private:
  friend class AngleHost;
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit AngleTexture(std::unique_ptr<Impl> impl);
};

struct AngleSamplerBinding {
  std::string name;
  SharedImage* shared = nullptr;
  const AngleRenderTarget* target = nullptr;
  const AngleTexture* texture = nullptr;
};

// Compiled native GLSL ES 1.00 or 3.00 shader program on Google ANGLE.
class AngleProgram {
 public:
  ~AngleProgram();
  AngleProgram(const AngleProgram&) = delete;
  AngleProgram& operator=(const AngleProgram&) = delete;

  const std::vector<AngleUniformInfo>& uniforms() const;

 private:
  friend class AngleHost;
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit AngleProgram(std::unique_ptr<Impl> impl);
};

class AngleHost {
 public:
  ~AngleHost();
  AngleHost(const AngleHost&) = delete;
  AngleHost& operator=(const AngleHost&) = delete;

  // Initializes a headless Google ANGLE EGL/GLES3 context on Metal.
  static std::shared_ptr<AngleHost> create(std::string* error = nullptr);

  // True when EGL_ANGLE_metal_shared_event_sync is available for zero-stall
  // GPU-to-GPU synchronization with Google Dawn.
  bool has_shared_event_sync() const;

  // Allocates a pure ANGLE offscreen target for intermediate multi-pass FBOs.
  std::unique_ptr<AngleRenderTarget> create_render_target(
      uint32_t w, uint32_t h, bool is_float = false,
      std::string* error = nullptr);

  // Allocates an uploadable GLES texture (e.g. audio / audioFFT strips).
  std::unique_ptr<AngleTexture> create_texture(std::string* error = nullptr);

  // Compiles unmodified GLSL ES 1.00 or 3.00 shaders on ANGLE and reflects
  // active uniforms via standard glGetActiveUniform. Pass nullptr for
  // `vertex_glsl` to use the built-in fullscreen triangle vertex shader.
  std::unique_ptr<AngleProgram> compile_program(
      const char* vertex_glsl, const char* fragment_glsl,
      std::string* error = nullptr);
  std::unique_ptr<AngleProgram> compile_fragment(
      const char* fragment_glsl, std::string* error = nullptr);

  // Renders one fullscreen pass directly into `target` (zero-copy SharedImage
  // with GPU-to-GPU SharedFence sync, zero CPU stall).
  bool draw(const AngleProgram& program, SharedImage& target,
            const std::vector<AngleUniformValue>& uniforms = {},
            const std::vector<std::pair<std::string, SharedImage*>>& textures =
                {});

  // Renders one pass into either a SharedImage or an intermediate
  // AngleRenderTarget with mixed sampler bindings.
  bool draw_pass(const AngleProgram& program, SharedImage* shared_target,
                 AngleRenderTarget* offscreen_target,
                 const std::vector<AngleUniformValue>& uniforms,
                 const std::vector<AngleSamplerBinding>& bindings);

  // Cached fullscreen textured passthrough program (`uniform sampler2D src`)
  // owned by this AngleHost for copying persistent FBOs to SharedImages.
  const AngleProgram* passthrough_program();

 private:
  friend class SharedImage;
  friend class AngleRenderTarget;
  friend class AngleTexture;
  friend class AngleProgram;

  // Internal zero-copy IOSurface + MTLSharedEvent hooks used by SharedImage.
  // Returns a safe detach closure (capturing weak host ref) on success.
  bool attach_iosurface(void* iosurface, uint32_t w, uint32_t h,
                        bool is_float16, uint32_t* gl_tex_out,
                        uint32_t* gl_fbo_out, uint32_t* gl_target_out,
                        std::function<void()>* detach_out);
  bool wait_mtl_shared_event(void* mtl_event, uint64_t value);
  bool signal_mtl_shared_event(void** mtl_event_out, uint64_t* value_out);

  struct Impl;
  std::shared_ptr<Impl> impl_;
  explicit AngleHost(std::shared_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_ANGLE_HOST_H_
