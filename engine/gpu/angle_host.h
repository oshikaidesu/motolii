#ifndef MOTOLII_GPU_ANGLE_HOST_H_
#define MOTOLII_GPU_ANGLE_HOST_H_
// Native OpenGL ES 2.0/3.0 (WebGL 1/2) host backed by Google ANGLE on Metal
// with zero-copy IOSurface sharing straight into Google Dawn (DawnHost).
// Runs GLSL ES 1.00 / 3.00 unmodified — zero SPIR-V/Tint/WGSL translation.

#include <webgpu/webgpu.h>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "gpu/dawn_host.h"

namespace motolii {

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

// Zero-copy shared GPU surface backed by one OS surface (IOSurface on macOS),
// writable by Google ANGLE (GLES) and readable zero-copy by Google Dawn (WGPU).
class AngleSharedSurface {
 public:
  ~AngleSharedSurface();
  AngleSharedSurface(const AngleSharedSurface&) = delete;
  AngleSharedSurface& operator=(const AngleSharedSurface&) = delete;

  uint32_t width() const;
  uint32_t height() const;
  WGPUTexture dawn_texture() const;
  void* native_surface() const;  // IOSurfaceRef on macOS

  // Acquires/releases Dawn shared memory access around Dawn passes that read
  // this surface after ANGLE finishes drawing into it.
  bool begin_dawn_read() const;
  void end_dawn_read() const;

 private:
  friend class AngleHost;
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit AngleSharedSurface(std::unique_ptr<Impl> impl);
};

// Compiled native GLSL ES 1.00 or 3.00 fragment program on Google ANGLE.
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

  // Allocates a zero-copy surface shared between this ANGLE host and DawnHost.
  std::unique_ptr<AngleSharedSurface> create_shared_surface(
      const DawnHost& dawn, uint32_t w, uint32_t h,
      std::string* error = nullptr);

  // Compiles unmodified GLSL ES 1.00 or 3.00 shaders on ANGLE and reflects
  // active uniforms via standard glGetActiveUniform. Pass nullptr for
  // `vertex_glsl` to use the built-in fullscreen triangle vertex shader.
  std::unique_ptr<AngleProgram> compile_program(
      const char* vertex_glsl, const char* fragment_glsl,
      std::string* error = nullptr);
  std::unique_ptr<AngleProgram> compile_fragment(
      const char* fragment_glsl, std::string* error = nullptr);

  // Renders one fullscreen pass of `program` directly into `target` (zero-copy
  // IOSurface), binding optional input shared surfaces and uniform values.
  bool draw(const AngleProgram& program, AngleSharedSurface& target,
            const std::vector<AngleUniformValue>& uniforms = {},
            const std::vector<std::pair<std::string, AngleSharedSurface*>>&
                textures = {});

 private:
  friend class AngleSharedSurface;
  friend class AngleProgram;
  struct Impl;
  std::shared_ptr<Impl> impl_;
  explicit AngleHost(std::shared_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_ANGLE_HOST_H_
