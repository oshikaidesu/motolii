// Verifies Filament attaches to Motolii's DawnHost as a child on the same WGPUDevice.
#include "stage/render/filament_platform.h"

#include <filament/Engine.h>
#include <filament/Texture.h>
#include <gtest/gtest.h>
#include <webgpu/webgpu.h>

#include <string>

#include "gpu/dawn_host.h"

namespace motolii {
namespace {

TEST(FilamentPlatform, AttachesAsChildOnSameDawnDevice) {
  std::string err;
  auto host = DawnHost::create(&err);
  ASSERT_NE(host, nullptr) << err;

  filament::backend::Platform* plat = create_filament_webgpu_platform(*host);
  ASSERT_NE(plat, nullptr);
  filament::Engine* engine = filament::Engine::Builder()
                                 .backend(filament::Engine::Backend::WEBGPU)
                                 .platform(plat)
                                 .build();
  ASSERT_NE(engine, nullptr);

  WGPUTexture wtex = host->create_texture(
      4, 4, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "attach_probe");
  ASSERT_NE(wtex, nullptr);
  filament::Texture* ftex = filament::Texture::Builder()
                                .width(4)
                                .height(4)
                                .levels(1)
                                .format(filament::Texture::InternalFormat::RGBA8)
                                .usage(filament::Texture::Usage::SAMPLEABLE)
                                .import((intptr_t)wtex)
                                .build(*engine);
  ASSERT_NE(ftex, nullptr);
  engine->flushAndWait();
  engine->destroy(ftex);
  engine->flushAndWait();
  wgpuTextureRelease(wtex);
  filament::Engine::destroy(&engine);
  destroy_filament_webgpu_platform(plat);
  host->wait_idle();
}

}  // namespace
}  // namespace motolii
