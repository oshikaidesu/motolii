#ifndef MOTOLII_STAGE_RENDER_FILAMENT_PLATFORM_H_
#define MOTOLII_STAGE_RENDER_FILAMENT_PLATFORM_H_
// Creates a Filament WebGPUPlatform bridging Motolii's DawnHost into Filament.

namespace filament::backend {
class Platform;
}  // namespace filament::backend

namespace motolii {
class DawnHost;

filament::backend::Platform* create_filament_webgpu_platform(const DawnHost& host);
void destroy_filament_webgpu_platform(filament::backend::Platform* platform);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_FILAMENT_PLATFORM_H_
