# Built inside Filament's own build (both need the engine's private headers):
#   cmake -DMOTOLII_PROBE_DIR=<this folder> ...   (see filament_dawn_compute.patch, build.sh)
# Built inside Filament's own build (needs private BufferObject header for layer_points):
add_library(motolii_interop STATIC compute_interop.cpp)
target_link_libraries(motolii_interop PUBLIC filament)
# WebGPUPlatform.h includes Dawn's C++ header
target_include_directories(motolii_interop PRIVATE ${EXTERNAL}/dawn/include ${CMAKE_BINARY_DIR}/third_party/dawn/gen/include)
