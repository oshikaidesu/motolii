# The engine: out/libmotolii.dylib (what the app loads) and out/edit_wgpu (the same calls from a shell).
#
#   ./build.sh                    fetches and builds the dependencies (deps/), then runs this
#   cmake -S . -B out/cmake -G Ninja && cmake --build out/cmake      this alone, once the dependencies exist
#
# Each folder of ours is a module with a target of its own that names the modules it depends on; every .cpp and .mm
# is compiled by itself. The dependencies are not built here: each
# deps/<library>.sh fetches one into third_party/ and builds it with that library's own build system.
cmake_minimum_required(VERSION 3.24)
# Reuse sccache/ccache automatically when installed (disable with MOTOLII_NO_CACHE=1).
if(NOT DEFINED ENV{MOTOLII_NO_CACHE} AND NOT CMAKE_CXX_COMPILER_LAUNCHER)
  find_program(MOTOLII_COMPILER_CACHE NAMES sccache ccache)
  if(MOTOLII_COMPILER_CACHE)
    set(CMAKE_C_COMPILER_LAUNCHER "${MOTOLII_COMPILER_CACHE}")
    set(CMAKE_CXX_COMPILER_LAUNCHER "${MOTOLII_COMPILER_CACHE}")
    set(CMAKE_OBJCXX_COMPILER_LAUNCHER "${MOTOLII_COMPILER_CACHE}")
  endif()
endif()
project(motolii LANGUAGES C CXX)
if(APPLE)
  enable_language(OBJCXX)
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 20)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)   # out/cmake/compile_commands.json, for clangd and clang-tidy
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_CXX_FLAGS_RELEASE "-O2")      # asserts stay on, as the engine has always been built
set(CMAKE_OBJCXX_FLAGS_RELEASE "-O2")

set(ENGINE ${CMAKE_CURRENT_SOURCE_DIR})
set(THIRD_PARTY ${ENGINE}/third_party)
set(FILAMENT ${THIRD_PARTY}/filament_src)
set(FILAMENT_SDK ${FILAMENT}/out/wgpu_install)
set(DAWN_INCLUDES ${FILAMENT}/third_party/dawn/include ${FILAMENT}/out/wgpu/third_party/dawn/gen/include)
set(THORVG ${THIRD_PARTY}/thorvg_src)
set(SKIA ${THIRD_PARTY}/skia_src)
set(ABSENT_MOTION ${THIRD_PARTY}/AbsentMotion/app/src/main/cpp)
set(IRIS ${THIRD_PARTY}/iris)
set(OPENTIME ${THIRD_PARTY}/opentime)

# Where the libraries the engine links come from: Homebrew's on a Mac (Brewfile); on Windows GStreamer's official
# MSVC installer (GSTREAMER, with its pkg-config, libass) and vcpkg's x64-windows (LIBRARIES: SQLite with its session
# extension, LuaJIT, QuickJS-ng, googletest), as engine/build.sh passes them.
if(APPLE)
  execute_process(COMMAND brew --prefix OUTPUT_VARIABLE HOMEBREW OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
  set(SQLITE_INCLUDE ${HOMEBREW}/opt/sqlite/include)
  set(SQLITE_LIBRARY ${HOMEBREW}/opt/sqlite/lib/libsqlite3.dylib)
  set(LUAJIT_INCLUDE ${HOMEBREW}/opt/luajit/include/luajit-2.1)
  set(QUICKJS_INCLUDE ${HOMEBREW}/opt/quickjs-ng/include)
  set(ASS_INCLUDE ${HOMEBREW}/opt/libass/include)
  set(GTEST_DIR ${HOMEBREW}/opt/googletest)
else()
  set(GSTREAMER "$ENV{GSTREAMER_1_0_ROOT_MSVC_X86_64}" CACHE PATH "GStreamer's MSVC installation")
  set(LIBRARIES "" CACHE PATH "vcpkg's installed/x64-windows")
  set(PKG_CONFIG_EXECUTABLE ${GSTREAMER}/bin/pkg-config.exe)
  set(ENV{PKG_CONFIG_PATH} "${GSTREAMER}/lib/pkgconfig")
  set(SQLITE_INCLUDE ${LIBRARIES}/include)
  set(SQLITE_LIBRARY ${LIBRARIES}/lib/sqlite3.lib)
  set(LUAJIT_INCLUDE ${LIBRARIES}/include/luajit)
  set(LUAJIT_LIBRARY ${LIBRARIES}/lib/lua51.lib)
  set(QUICKJS_INCLUDE ${LIBRARIES}/include)
  set(QUICKJS_LIBRARY ${LIBRARIES}/lib/qjs.lib)
  set(ASS_INCLUDE ${GSTREAMER}/include)
  set(ASS_LIBRARY ${GSTREAMER}/lib/ass.lib)
  set(ZLIB_LIBRARY ${GSTREAMER}/lib/z.lib)
  set(GTEST_DIR ${LIBRARIES})
endif()

find_package(PkgConfig REQUIRED)
pkg_check_modules(GSTREAMER REQUIRED IMPORTED_TARGET gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0 gstreamer-pbutils-1.0 gstreamer-fft-1.0)
# FFmpeg's libraries are the LGPL-only build deps/ffmpeg.sh makes, never Homebrew's (it has GPL parts: libx264, libx265).
if(NOT EXISTS ${THIRD_PARTY}/ffmpeg_lgpl/lib/pkgconfig/libavcodec.pc)
  message(FATAL_ERROR "third_party/ffmpeg_lgpl is not built: run engine/deps/ffmpeg.sh")
endif()
set(ENV{PKG_CONFIG_PATH} "${THIRD_PARTY}/ffmpeg_lgpl/lib/pkgconfig")
pkg_check_modules(FFMPEG REQUIRED IMPORTED_TARGET libavformat libavcodec libavutil libswscale)

# ---- Sources with flags of their own: each reads another project's internal headers, built as that project builds.

# ThorVG's path operators, read with ThorVG's internal headers.
add_library(thorvg_path_operators OBJECT stage/canvas/thorvg_path_operators.cpp)
set_target_properties(thorvg_path_operators PROPERTIES CXX_STANDARD 17)
target_compile_options(thorvg_path_operators PRIVATE -fno-rtti -fno-exceptions)
target_compile_definitions(thorvg_path_operators PRIVATE TVG_STATIC $<$<PLATFORM_ID:Windows>:NOMINMAX>)   # (its min and max, not windows.h's)
target_include_directories(thorvg_path_operators PRIVATE ${THORVG}/build_dawn ${THORVG}/inc ${THORVG}/src/common
  ${THORVG}/src/renderer ${THORVG}/src/loaders/lottie)

# Skia's path operations (its Boolean).
add_library(skia_path_operations OBJECT stage/canvas/skia_path_operations.cpp stage/canvas/skia_svg_edit.cpp)
target_compile_options(skia_path_operations PRIVATE -fno-rtti -fno-exceptions)
target_compile_definitions(skia_path_operations PRIVATE NDEBUG)
target_include_directories(skia_path_operations PRIVATE ${SKIA} ${THORVG}/inc)

# AbsentMotion's own motion, scene, easing and text sources as they are, and our adapter to them.
add_library(absent_motion OBJECT community/absent_motion/absent_drawing.cpp community/absent_motion/absent_ends.cpp community/absent_motion/absent_motion.cpp
  ${ABSENT_MOTION}/motion.cpp ${ABSENT_MOTION}/scene.cpp ${ABSENT_MOTION}/easing.cpp ${ABSENT_MOTION}/textanim.cpp)
target_compile_options(absent_motion PRIVATE -fno-rtti -fvisibility=hidden)
target_compile_definitions(absent_motion PRIVATE NDEBUG)
target_include_directories(absent_motion PRIVATE ${SKIA} ${ABSENT_MOTION})
if(WIN32)   # (its <strings.h> and M_PI, POSIX's, from base/windows and MSVC's math.h)
  target_include_directories(absent_motion PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/base/windows)
  target_compile_definitions(absent_motion PRIVATE _USE_MATH_DEFINES)
endif()

# The flash check: EA's IRIS, in IRIS's own C++17 (its log lines pass runtime format strings, which C++20 refuses).
add_library(video_flash_check OBJECT media/video/video_flash_check.cpp)
set_target_properties(video_flash_check PROPERTIES CXX_STANDARD 17)
target_include_directories(video_flash_check PRIVATE ${IRIS}/IRIS/include ${IRIS}/IRIS/utils/include
  ${IRIS}/spdlog/include ${IRIS}/json/single_include ${IRIS}/opencv_out/include/opencv4)

# Shaders inspected by Filament's glslang + Dawn Tint (AviUtl2 HLSL -> WGSL).
add_library(aviutl_translation OBJECT community/aviutl/aviutl.cpp)
target_compile_definitions(aviutl_translation PRIVATE
  ENABLE_HLSL TINT_BUILD_SPV_READER=1 TINT_BUILD_WGSL_WRITER=1 TINT_BUILD_WGSL_READER=1
  $<$<PLATFORM_ID:Windows>:NOMINMAX WIN32_LEAN_AND_MEAN>)
target_include_directories(aviutl_translation PRIVATE
  ${FILAMENT}/third_party/libassimp/contrib/rapidjson/include ${SQLITE_INCLUDE}
  ${FILAMENT}/third_party/glslang ${FILAMENT}/third_party/spirv-tools/include ${FILAMENT}/libs/filamat/src
  ${FILAMENT}/third_party/dawn ${FILAMENT}/third_party/dawn/include ${FILAMENT}/out/wgpu/third_party/dawn/gen)

# ---- Other projects' libraries, each named once and linked by the module that uses it.

# Core Dawn + utility libraries for libmotolii.dylib (zero Filament static libs).
add_library(dawn_core_libraries INTERFACE)
if(APPLE)
  target_link_directories(dawn_core_libraries INTERFACE ${FILAMENT_SDK}/lib/arm64)
  target_link_libraries(dawn_core_libraries INTERFACE
    webgpu_dawn stb zstd abseil z
    "-framework Cocoa" "-framework Metal" "-framework CoreVideo"
    "-framework QuartzCore" "-framework IOSurface" "-framework IOKit"
    "-framework CoreGraphics" "-framework Accelerate")
else()
  target_link_directories(dawn_core_libraries INTERFACE ${FILAMENT_SDK}/lib/x86_64)
  target_link_libraries(dawn_core_libraries INTERFACE
    webgpu_dawn stb zstd abseil
    d3d12 d3d11 dxgi dxguid onecore_apiset user32 gdi32 shlwapi ws2_32 winmm ole32 opengl32 dwrite)
endif()

# Filament with its WebGPU backend, and our interop built inside Filament's own build (gpu/CMakeLists.txt).
add_library(filament_libraries INTERFACE)
add_library(filament_module_libraries INTERFACE)
if(APPLE)
  target_link_directories(filament_libraries INTERFACE ${FILAMENT_SDK}/lib/arm64)
  target_link_libraries(filament_libraries INTERFACE
    ${FILAMENT}/out/wgpu/filament/motolii_probe/libmotolii_interop.a
    gltfio gltfio_core dracodec matp filament backend webgpu_dawn bluegl bluevk filabridge filaflat utils geometry smol-v
    ibl filament-iblprefilter ktxreader stb uberzlib zstd shaders perfetto abseil meshoptimizer camutils image basis_transcoder uberarchive
    matdbg filamat civetweb viewer z
    "-framework Cocoa" "-framework Metal" "-framework CoreVideo"
    "-framework QuartzCore" "-framework IOSurface" "-framework IOKit"
    "-framework CoreGraphics" "-framework Accelerate")
  # For dynamic modules: bind to core's single Dawn via libdawn_proc.a (no duplicate webgpu_dawn).
  file(GLOB TINT_LIBRARIES CONFIGURE_DEPENDS ${FILAMENT}/out/wgpu/third_party/dawn/src/tint/libtint_*.a)
  set(DAWN_PROC_LIBS
    ${FILAMENT}/out/wgpu/third_party/dawn/src/dawn/libdawn_proc.a
    ${FILAMENT}/out/wgpu/third_party/dawn/src/dawn/common/libdawn_common.a
    ${FILAMENT}/out/wgpu/third_party/dawn/src/utils/libdawn_shared_utils.a)
  target_link_directories(filament_module_libraries INTERFACE ${FILAMENT_SDK}/lib/arm64)
  target_link_libraries(filament_module_libraries INTERFACE
    ${FILAMENT}/out/wgpu/filament/motolii_probe/libmotolii_interop.a
    gltfio gltfio_core dracodec matp filament backend bluegl bluevk filabridge filaflat utils geometry smol-v
    ibl filament-iblprefilter ktxreader stb uberzlib zstd shaders perfetto abseil meshoptimizer camutils image basis_transcoder uberarchive
    matdbg filamat civetweb viewer z
    ${TINT_LIBRARIES}
    ${DAWN_PROC_LIBS}
    "-framework Cocoa" "-framework Metal" "-framework CoreVideo"
    "-framework QuartzCore" "-framework IOSurface" "-framework IOKit"
    "-framework CoreGraphics" "-framework Accelerate")
else()
  # Filament builds no Vulkan loader (bluevk) on Windows; Dawn's D3D12 backend and Filament's Windows platform call
  # the system's libraries after it.
  target_link_directories(filament_libraries INTERFACE ${FILAMENT_SDK}/lib/x86_64)
  target_link_libraries(filament_libraries INTERFACE
    ${FILAMENT}/out/wgpu/filament/motolii_probe/motolii_interop.lib
    gltfio gltfio_core dracodec matp filament backend webgpu_dawn bluegl filabridge filaflat utils geometry smol-v
    ibl filament-iblprefilter ktxreader stb uberzlib zstd shaders perfetto abseil meshoptimizer camutils image basis_transcoder uberarchive
    matdbg filamat civetweb viewer
    d3d12 d3d11 dxgi dxguid onecore_apiset user32 gdi32 shlwapi ws2_32 winmm ole32 opengl32 dwrite)
  target_link_libraries(filament_module_libraries INTERFACE filament_libraries)
endif()
add_library(skia_libraries INTERFACE)
target_include_directories(skia_libraries INTERFACE
  ${SKIA}/modules/svg/include
  ${SKIA}/modules/skresources/include
  ${SKIA}/modules/skshaper/include)
target_link_libraries(skia_libraries INTERFACE
  ${SKIA}/out/graphite_dawn/libsvg.a
  ${SKIA}/out/graphite_dawn/libskshaper.a
  ${SKIA}/out/graphite_dawn/libskresources.a
  ${SKIA}/out/graphite_dawn/libexpat.a
  ${SKIA}/out/graphite_dawn/libpathops.a
  ${SKIA}/out/graphite_dawn/libskia.a)
if(APPLE)
  target_link_libraries(skia_libraries INTERFACE
    "-framework CoreText" "-framework CoreGraphics" "-framework CoreFoundation" "-framework ApplicationServices")
endif()

# ---- Sanitizers: ASan + UBSan (opt-in).  ./build.sh sanitize, or cmake -DMOTOLII_SANITIZE=ON.
option(MOTOLII_SANITIZE "Enable AddressSanitizer and UndefinedBehaviorSanitizer" OFF)
if(MOTOLII_SANITIZE)
  add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer -g)
  add_link_options(-fsanitize=address,undefined)
endif()

# ---- What every module is compiled with.

add_library(motolii_flags INTERFACE)
target_compile_options(motolii_flags INTERFACE -ffp-contract=off $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
target_compile_definitions(motolii_flags INTERFACE SQLITE_ENABLE_SESSION SQLITE_ENABLE_PREUPDATE_HOOK)
if(WIN32)
  # ThorVG is linked static, not as a DLL's import; windows.h without its min and max; M_PI from MSVC's math.h.
  # MOTOLII_EXPORTS: the engine's own code, which defines entry/motolii.h's calls the DLL shows.
  target_compile_definitions(motolii_flags INTERFACE TVG_STATIC NOMINMAX _USE_MATH_DEFINES _CRT_SECURE_NO_WARNINGS MOTOLII_EXPORTS)
  # POSIX's <strings.h> (base/windows/strings.h).
  target_include_directories(motolii_flags INTERFACE ${CMAKE_CURRENT_SOURCE_DIR}/base/windows)
endif()
target_include_directories(motolii_flags INTERFACE
  # Libraries Filament carries in its source tree, used under their own names: <rapidjson/...>, <zstd.h>,
  # <stb_truetype.h>, <cgltf.h>.
  ${FILAMENT}/third_party/libassimp/contrib/rapidjson/include ${FILAMENT}/third_party/zstd/lib
  ${FILAMENT}/third_party/stb ${FILAMENT}/third_party/cgltf
  ${FILAMENT_SDK}/include ${THORVG}/inc ${THORVG}/src/loaders/lottie ${DAWN_INCLUDES}
  ${THIRD_PARTY}/libtess2/Include ${THIRD_PARTY}/psd_sdk/src ${THIRD_PARTY}/curve_fit_nd/c ${SKIA} ${ABSENT_MOTION}
  ${THIRD_PARTY}/thermion_frame/include ${THIRD_PARTY}/qdtsne/include
  ${SQLITE_INCLUDE} ${LUAJIT_INCLUDE} ${QUICKJS_INCLUDE}
  ${THIRD_PARTY}/onnxruntime/include)

# ---- Modules: one target a folder, lowest first. A module lists the modules it includes headers from; CMake refuses
# a cycle between them. To add a file, add it to its module below.

# Small parts every module may use (JSON, subprocess, sandboxed worker, hashing, text/alpha utils).
add_library(motolii_base STATIC
  base/dynamic_module.cpp
  base/runtime_errors.cpp
  base/subprocess.cpp
  base/text_util.cpp
  base/worker_proc.cpp)
target_link_libraries(motolii_base PUBLIC motolii_flags)

if(NOT EXISTS ${OPENTIME}/src/opentime/rationalTime.cpp)
  message(FATAL_ERROR "third_party/opentime is not fetched: run engine/deps/opentime.sh")
endif()
add_library(opentime STATIC
  ${OPENTIME}/src/opentime/errorStatus.cpp
  ${OPENTIME}/src/opentime/rationalTime.cpp)
target_include_directories(opentime PUBLIC ${OPENTIME}/src)

# Minimal single-source document and reactive differential DAG core.
add_library(motolii_core STATIC
  core/document.cpp
  core/dag.cpp)
target_link_libraries(motolii_core PUBLIC motolii_flags motolii_base opentime)

# Adapter: absent motion code run as it is.
# Only part of AbsentMotion is compiled: what its scene.cpp would call to draw a whole scene is never reached, and
# the linker has to drop it before it looks for those functions.
if(APPLE)
  add_library(motolii_community_absent_motion STATIC $<TARGET_OBJECTS:absent_motion>)
  target_link_libraries(motolii_community_absent_motion PUBLIC skia_libraries)
  target_link_options(motolii_community_absent_motion PUBLIC -Wl,-dead_strip)
else()
  find_program(LLVM_LINK llvm-link)
  if(LLVM_LINK)
    # Windows' linker looks for them before it drops anything. So LLVM drops them itself: the objects as LLVM's own
    # code, joined, everything but our motolii:: calls made private (internalize), and what nothing reaches removed.
    target_compile_options(absent_motion PRIVATE -flto)
    set(ABSENT_KEPT ${CMAKE_CURRENT_BINARY_DIR}/absent_motion_kept.obj)
    add_custom_command(OUTPUT ${ABSENT_KEPT} DEPENDS $<TARGET_OBJECTS:absent_motion> COMMAND_EXPAND_LISTS VERBATIM
      COMMAND llvm-link $<TARGET_OBJECTS:absent_motion> -o absent_motion.bc
      COMMAND opt -passes=internalize,globaldce -internalize-public-api-list=*@motolii@@* absent_motion.bc -o absent_motion_kept.bc
      COMMAND ${CMAKE_CXX_COMPILER} -c -O2 absent_motion_kept.bc -o ${ABSENT_KEPT})
    add_library(motolii_community_absent_motion STATIC ${ABSENT_KEPT})
    set_target_properties(motolii_community_absent_motion PROPERTIES LINKER_LANGUAGE CXX)
  else()
    add_library(motolii_community_absent_motion STATIC $<TARGET_OBJECTS:absent_motion>)
    # Without llvm-link the linker sees every object: tell it to tolerate the symbols that scene.cpp and drawing.cpp
    # reference but that are never reached (macOS's -dead_strip drops them before resolution; lld-link cannot).
    target_link_options(motolii_community_absent_motion PUBLIC "LINKER:/FORCE:UNRESOLVED")
  endif()
  target_link_libraries(motolii_community_absent_motion PUBLIC skia_libraries)
endif()

# Adapter: quickjs code run as it is.
add_library(motolii_community_quickjs STATIC
  community/quickjs/panel_script.cpp
  community/quickjs/script.cpp
  community/quickjs/script_leva.cpp
  community/quickjs/tgpu_compile.cpp)
target_link_libraries(motolii_community_quickjs PUBLIC motolii_flags motolii_base motolii_shelf)
if(APPLE)
  target_link_directories(motolii_community_quickjs PUBLIC ${HOMEBREW}/opt/quickjs-ng/lib)
  target_link_libraries(motolii_community_quickjs PUBLIC qjs)
  target_link_options(motolii_community_quickjs PUBLIC -Wl,-rpath,${HOMEBREW}/opt/quickjs-ng/lib)
else()
  target_link_libraries(motolii_community_quickjs PUBLIC ${QUICKJS_LIBRARY})
endif()

# Swappable dynamic modules on POSIX/macOS (static fallback on Windows).
option(MOTOLII_DYNAMIC_MODULES "Load AviUtl/Vision/Media as dynamic mod_*.dylib modules" ${APPLE})

# Adapter: subtitles and lyrics (FFmpeg + libass). Implementation lives in mod_media when dynamic.
add_library(motolii_subtitles_objs OBJECT
  community/subtitles/subtitles.cpp
  community/subtitles/subtitles_from_ffmpeg.cpp)
target_include_directories(motolii_subtitles_objs PRIVATE ${ASS_INCLUDE})
target_link_libraries(motolii_subtitles_objs PRIVATE motolii_flags PkgConfig::FFMPEG)
add_library(motolii_community_subtitles_impl STATIC $<TARGET_OBJECTS:motolii_subtitles_objs>)
target_link_libraries(motolii_community_subtitles_impl PUBLIC motolii_flags motolii_base PkgConfig::FFMPEG)
if(APPLE)
  target_link_directories(motolii_community_subtitles_impl PUBLIC ${HOMEBREW}/opt/libass/lib)
  target_link_libraries(motolii_community_subtitles_impl PUBLIC ass)
  target_link_options(motolii_community_subtitles_impl PUBLIC -Wl,-rpath,${HOMEBREW}/opt/libass/lib)
else()
  target_link_libraries(motolii_community_subtitles_impl PUBLIC ${ASS_LIBRARY})
endif()
add_library(motolii_community_subtitles INTERFACE)
target_link_libraries(motolii_community_subtitles INTERFACE motolii_base)
if(NOT MOTOLII_DYNAMIC_MODULES)
  target_link_libraries(motolii_community_subtitles INTERFACE motolii_community_subtitles_impl)
endif()

# Adapter: CSS animations from CodePen on a text layer's letters (Blitz/Stylo in Rust).
# File-tracked custom command avoids invoking Cargo on pure-C++ incremental builds.
find_program(CARGO_EXECUTABLE cargo REQUIRED)
file(GLOB MOTOLII_CSS_RS CONFIGURE_DEPENDS "${ENGINE}/community/css/*.rs")
set(MOTOLII_CSS_TARGET_DIR "${CMAKE_BINARY_DIR}/cargo/css")
if(WIN32)
  set(MOTOLII_CSS_LIB "${MOTOLII_CSS_TARGET_DIR}/release/motolii_css.lib")
else()
  set(MOTOLII_CSS_LIB "${MOTOLII_CSS_TARGET_DIR}/release/libmotolii_css.a")
endif()
add_custom_command(
  OUTPUT "${MOTOLII_CSS_LIB}"
  COMMAND ${CMAKE_COMMAND} -E env --unset=CARGO_BUILD_TARGET
    ${CARGO_EXECUTABLE} build --release --locked --lib
    --manifest-path "${ENGINE}/community/css/Cargo.toml"
    --target-dir "${MOTOLII_CSS_TARGET_DIR}"
  DEPENDS ${MOTOLII_CSS_RS} "${ENGINE}/community/css/Cargo.toml" "${ENGINE}/community/css/Cargo.lock"
  WORKING_DIRECTORY "${ENGINE}/community/css"
  COMMENT "Building motolii_css Rust staticlib")
add_custom_target(motolii_css_build DEPENDS "${MOTOLII_CSS_LIB}")
add_library(motolii_css STATIC IMPORTED)
set_target_properties(motolii_css PROPERTIES IMPORTED_LOCATION "${MOTOLII_CSS_LIB}")
add_dependencies(motolii_css motolii_css_build)
if(WIN32)
  set_property(TARGET motolii_css APPEND PROPERTY INTERFACE_LINK_LIBRARIES
    ws2_32 userenv bcrypt ntdll advapi32 dbghelp synchronization)
elseif(UNIX AND NOT APPLE)
  set_property(TARGET motolii_css APPEND PROPERTY INTERFACE_LINK_LIBRARIES dl pthread m)
endif()
add_library(motolii_community_css INTERFACE)
target_link_libraries(motolii_community_css INTERFACE motolii_css)

# Adapter: after effects code run as it is.
# A build-time tool that pre-compiles lottie_shim.js and every module it reaches
# to QuickJS bytecode. The engine reads the bytecode on each Script load
# instead of parsing 7000 lines of lottie-web.
add_executable(lottie_precompile community/after_effects/lottie_precompile.cpp)
target_link_libraries(lottie_precompile PRIVATE motolii_flags)
target_include_directories(lottie_precompile PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}
  ${QUICKJS_INCLUDE})
if(APPLE)
  target_link_directories(lottie_precompile PRIVATE ${HOMEBREW}/opt/quickjs-ng/lib)
  target_link_libraries(lottie_precompile PRIVATE qjs)
  target_link_options(lottie_precompile PRIVATE -Wl,-rpath,${HOMEBREW}/opt/quickjs-ng/lib)
else()
  target_link_libraries(lottie_precompile PRIVATE ${QUICKJS_LIBRARY})
endif()

set(LOTTIE_BYTECODE_CC ${CMAKE_CURRENT_BINARY_DIR}/lottie_bytecode_generated.cc)
file(GLOB_RECURSE LOTTIE_SOURCES CONFIGURE_DEPENDS
  ${CMAKE_CURRENT_SOURCE_DIR}/third_party/js/lottie/*.js)
add_custom_command(
  OUTPUT ${LOTTIE_BYTECODE_CC}
  COMMAND lottie_precompile
    ${CMAKE_CURRENT_SOURCE_DIR}/third_party/js/lottie
    ${CMAKE_CURRENT_SOURCE_DIR}/community/after_effects/lottie_shim.js
    ${LOTTIE_BYTECODE_CC}
  DEPENDS lottie_precompile
    ${CMAKE_CURRENT_SOURCE_DIR}/community/after_effects/lottie_shim.js
    ${LOTTIE_SOURCES}
  COMMENT "Pre-compiling lottie_shim.js and its imports to QuickJS bytecode"
  VERBATIM)

add_library(motolii_community_after_effects STATIC
  community/after_effects/lottie_slots.cpp
  ${LOTTIE_BYTECODE_CC})
target_link_libraries(motolii_community_after_effects PUBLIC motolii_flags motolii_base motolii_community_quickjs)

# Primary Google Dawn host, Google ANGLE native GLES/WebGL host (zero-copy
# IOSurface bridge to Dawn), pure Dawn render/compositor passes, and legacy
# Filament interop headers (gpu/CMakeLists.txt builds libmotolii_interop.a).
add_library(motolii_gpu STATIC
  gpu/angle_host.cpp
  gpu/angle_prelude.cpp
  gpu/dawn_compositor.cpp
  gpu/dawn_host.cpp
  gpu/dawn_pass.cpp
  gpu/shared_image.cpp
  gpu/skia_graphite.cpp)
target_link_libraries(motolii_gpu PUBLIC motolii_flags motolii_base dawn_core_libraries skia_libraries)
if(APPLE AND EXISTS ${THIRD_PARTY}/angle/libEGL.dylib AND EXISTS ${THIRD_PARTY}/angle/libGLESv2.dylib)
  # Load ANGLE with RTLD_LOCAL via angle_loader.h so ANGLE's libGLESv2.dylib
  # never shadows macOS OpenGL.framework symbols (e.g. glGetString in GStreamer).
  target_compile_definitions(motolii_gpu PRIVATE
    MOTOLII_HAS_ANGLE=1
    MOTOLII_ANGLE_DIR="${THIRD_PARTY}/angle")
  target_include_directories(motolii_gpu PRIVATE ${THIRD_PARTY}/angle/include)
endif()

# Where the shelves are on disk.
add_library(motolii_shelf STATIC
  shelf/fx_entry.cpp
  shelf/shelf_folders.cpp
  shelf/wgsl_attributes.cpp)
target_link_libraries(motolii_shelf PUBLIC motolii_flags)

# Shared glslang preprocessor and AST reflection header view (impl lives in motolii_render_objs).
add_library(motolii_community_glsl INTERFACE)

# Adapter: sites code run as it is.
add_library(motolii_community_sites STATIC
  community/sites/site_adapter.cpp
  community/sites/adapter_net.cpp)
target_link_libraries(motolii_community_sites PUBLIC motolii_flags motolii_base motolii_community_subtitles)

# Adapter: native ANGLE ISF/GLSL validation + Tint WGSL reflection.
add_library(motolii_community_isf STATIC
  community/isf/isf.cpp
  community/isf/wgsl_frontend.cpp)
target_compile_definitions(motolii_community_isf PRIVATE
  TINT_BUILD_SPV_READER=1 TINT_BUILD_WGSL_WRITER=1 TINT_BUILD_WGSL_READER=1)
target_include_directories(motolii_community_isf PRIVATE
  ${FILAMENT}/third_party/libassimp/contrib/rapidjson/include
  ${FILAMENT}/third_party/dawn ${FILAMENT}/third_party/dawn/include ${FILAMENT}/out/wgpu/third_party/dawn/gen)
target_link_libraries(motolii_community_isf PUBLIC motolii_flags dawn_core_libraries motolii_base motolii_gpu motolii_community_quickjs)

# Adapter: playcanvas code run as it is (QuickJS runtime in core; Filament .mat compile in mod_render_filament).
add_library(motolii_community_playcanvas STATIC
  community/playcanvas/splatfx.cpp)
target_link_libraries(motolii_community_playcanvas PUBLIC motolii_flags motolii_base motolii_shelf motolii_community_quickjs)

# Filament render backend: scene, cameras, lights, 3D files. Loaded via mod_render_filament.dylib when dynamic.
add_library(motolii_render_objs OBJECT
  stage/render/filament_platform.cpp
  stage/render/gltf_model.cpp
  stage/render/point_cloud.cpp
  stage/render/render_draw.cpp
  $<IF:$<BOOL:${APPLE}>,stage/render/render_draw.mm,stage/render/render_draw_png.cpp>
  stage/render/render_facade.cpp
  stage/render/render_layers.cpp
  stage/render/render_stage.cpp
  community/glsl/glsl_frontend.cpp
  community/playcanvas/splatfx_compile.cpp
  stage/layer_effects/layer_points.cpp)
# Filament's backend libraries are built with -fno-rtti; match it for the
# WebGPUPlatform subclass in filament_platform.cpp.
set_source_files_properties(stage/render/filament_platform.cpp PROPERTIES
  COMPILE_OPTIONS "$<IF:$<CXX_COMPILER_ID:MSVC>,/GR-,-fno-rtti>")
target_link_libraries(motolii_render_objs PRIVATE motolii_flags)
add_library(motolii_stage_render_impl STATIC $<TARGET_OBJECTS:motolii_render_objs>)
target_link_libraries(motolii_stage_render_impl PUBLIC motolii_flags motolii_base motolii_gpu motolii_shelf motolii_community_playcanvas filament_libraries)
add_library(motolii_stage_render INTERFACE)
target_link_libraries(motolii_stage_render INTERFACE motolii_flags motolii_base motolii_gpu motolii_community_playcanvas)
if(NOT MOTOLII_DYNAMIC_MODULES)
  target_link_libraries(motolii_stage_render INTERFACE motolii_stage_render_impl)
endif()

# Screen effects.
add_library(motolii_stage_effects STATIC
  stage/effects/angle_plugin.cpp
  stage/effects/fx_runtime.cpp
  stage/effects/screen_compute.cpp
  stage/effects/screen_fuse.cpp
  stage/effects/screen_fx.cpp
  stage/effects/screen_pool.cpp
  stage/effects/screen_read.cpp
  stage/effects/screen_resources.cpp
  stage/effects/screen_upscale.cpp
  stage/effects/viewer_settings.cpp)
target_link_libraries(motolii_stage_effects PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_gpu motolii_shelf motolii_community_isf motolii_stage_render ${THORVG}/build_dawn/src/libthorvg-1.a)

# Adapter: three.js 3D solid geometry generation (shaders run natively via Dawn).
add_library(motolii_community_three STATIC
  community/three/solid_three.cpp
  community/three/solid_three_runtime.cpp)
target_link_libraries(motolii_community_three PUBLIC motolii_flags motolii_base motolii_shelf motolii_community_quickjs motolii_stage_effects)

# Adapter: AviUtl2 runtime (LuaJIT + HLSL). Loaded via mod_aviutl.dylib when dynamic.
add_library(motolii_aviutl_objs OBJECT
  community/aviutl/aviutl_fx.cpp
  community/aviutl/aviutl_fx_runtime.cpp
  community/aviutl/aviutl_load.cpp
  community/aviutl/aviutl_mod2.cpp
  community/aviutl/aviutl_obj.cpp
  community/aviutl/aviutl_obj_draw.cpp
  community/aviutl/aviutl_obj_effect.cpp
  community/aviutl/aviutl_pixels.cpp
  community/aviutl/aviutl_run.cpp)
target_link_libraries(motolii_aviutl_objs PRIVATE motolii_flags)
add_library(motolii_community_aviutl_impl STATIC
  $<TARGET_OBJECTS:motolii_aviutl_objs> $<TARGET_OBJECTS:aviutl_translation>)
target_link_libraries(motolii_community_aviutl_impl PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_gpu motolii_shelf motolii_community_isf motolii_stage_render motolii_stage_effects)
if(APPLE)
  target_link_directories(motolii_community_aviutl_impl PUBLIC ${HOMEBREW}/opt/luajit/lib)
  target_link_libraries(motolii_community_aviutl_impl PUBLIC luajit-5.1 iconv)
  target_link_options(motolii_community_aviutl_impl PUBLIC -Wl,-rpath,${HOMEBREW}/opt/luajit/lib)
else()
  target_link_libraries(motolii_community_aviutl_impl PUBLIC ${LUAJIT_LIBRARY})
endif()
add_library(motolii_community_aviutl INTERFACE)
target_link_libraries(motolii_community_aviutl INTERFACE motolii_flags motolii_base motolii_community_quickjs motolii_gpu motolii_shelf motolii_community_isf motolii_stage_render motolii_stage_effects)
if(NOT MOTOLII_DYNAMIC_MODULES)
  target_link_libraries(motolii_community_aviutl INTERFACE motolii_community_aviutl_impl)
endif()

# Adapter: native After Effects plugins (.plugin / .aex) run in an isolated
# motolii_ae_worker process via aexlo (potistudio, MIT; deps/aexlo.sh).
add_library(motolii_community_after_effects_plugin STATIC
  community/after_effects_plugin/ae_plugin.cpp
  community/after_effects_plugin/ae_plugin_fx.cpp
  community/after_effects_plugin/ae_plugin_runtime.cpp)
target_link_libraries(motolii_community_after_effects_plugin PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_shelf motolii_stage_render motolii_stage_effects)

# Media: pure C++ parts stay in core; GStreamer/FFmpeg/OpenCV/IRIS/CoreMIDI load via mod_media.dylib.
add_library(motolii_media STATIC
  media/midi/live_input.cpp
  media/media_globals.cpp
  media/midi/midi_roll.cpp)
target_link_libraries(motolii_media PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_gpu motolii_stage_render motolii_community_subtitles)
target_include_directories(motolii_media PUBLIC ${GSTREAMER_INCLUDE_DIRS})

add_library(motolii_media_objs OBJECT
  media/audio/audio_fx.cpp
  $<IF:$<BOOL:${APPLE}>,media/midi/live_midi_mac.mm,media/midi/live_midi_stub.cpp>
  media/media_probe.cpp
  media/midi/midi_notes.cpp
  media/audio/sound_level.cpp
  media/audio/sound_lipsync.cpp
  media/audio/sound_playback.cpp
  media/video/video_cv.cpp
  media/video/video_datamosh.cpp
  media/video/video_frame.cpp
  media/video/video_frames_for_scripts.cpp
  media/video/video_layer.cpp)
set_source_files_properties(media/video/video_cv.cpp PROPERTIES
  INCLUDE_DIRECTORIES "${IRIS}/opencv_out/include/opencv4")
target_link_libraries(motolii_media_objs PRIVATE motolii_flags PkgConfig::GSTREAMER PkgConfig::FFMPEG)
add_library(motolii_media_impl STATIC
  $<TARGET_OBJECTS:motolii_media_objs> $<TARGET_OBJECTS:video_flash_check>)
target_link_libraries(motolii_media_impl PUBLIC motolii_media)
target_link_directories(motolii_media_impl PUBLIC ${IRIS}/opencv_out/lib ${IRIS}/opencv_out/lib/opencv4/3rdparty)
if(APPLE)
  target_link_libraries(motolii_media_impl PUBLIC PkgConfig::GSTREAMER PkgConfig::FFMPEG ${IRIS}/lib/libiris.a
    opencv_features2d opencv_videoio opencv_imgcodecs opencv_imgproc opencv_core tegra_hal
    "-framework CoreMIDI" "-framework Foundation" "-framework AVFoundation" "-framework CoreMedia")
else()
  file(GLOB OPENCV_LIBRARIES ${IRIS}/opencv_out/lib/opencv_features2d*.lib ${IRIS}/opencv_out/lib/opencv_videoio*.lib
    ${IRIS}/opencv_out/lib/opencv_imgcodecs*.lib ${IRIS}/opencv_out/lib/opencv_imgproc*.lib ${IRIS}/opencv_out/lib/opencv_core*.lib)
  target_link_libraries(motolii_media_impl PUBLIC PkgConfig::GSTREAMER PkgConfig::FFMPEG ${IRIS}/lib/libiris.a ${OPENCV_LIBRARIES} ${ZLIB_LIBRARY}
    mfplat mf mfuuid mfreadwrite wmcodecdspuuid d3d11 dxgi shlwapi)
endif()
if(NOT MOTOLII_DYNAMIC_MODULES)
  target_link_libraries(motolii_media PUBLIC motolii_media_impl)
endif()

# Easing curves and Lottie motion.
add_library(motolii_motion STATIC
  motion/easing_curves.cpp
  motion/lottie_motion.cpp)
target_link_libraries(motolii_motion PUBLIC motolii_flags motolii_community_absent_motion)

# Adapter: Photoshop PSD/PSB layer reader (MolecularMatters/psd_sdk, BSD 2-Clause).
add_library(motolii_community_psd STATIC
  community/psd/psd_layers.cpp)
target_link_libraries(motolii_community_psd PUBLIC motolii_flags)
target_link_libraries(motolii_community_psd PUBLIC ${THIRD_PARTY}/psd_sdk/build_lib/libpsd_sdk.a)

# Adapter: rigid bodies moved by Jolt Physics as it is (deps/jolt.sh builds it and installs its CMake package).
if(NOT EXISTS ${THIRD_PARTY}/physics/JoltPhysics/Build/install/lib/libJolt.a AND
   NOT EXISTS ${THIRD_PARTY}/physics/JoltPhysics/Build/install/lib/Jolt.lib)
  message(FATAL_ERROR "third_party/physics/JoltPhysics is not built: run engine/deps/jolt.sh")
endif()
find_package(Jolt REQUIRED CONFIG PATHS ${THIRD_PARTY}/physics/JoltPhysics/Build/install NO_DEFAULT_PATH)
add_library(motolii_community_jolt STATIC
  community/jolt/rigid_bodies.cpp)
target_link_libraries(motolii_community_jolt PUBLIC motolii_flags motolii_base)
target_link_libraries(motolii_community_jolt PRIVATE Jolt::Jolt)

# Adapter: external expression workers (Python, Deno WebGPU, vork, etc.).
add_library(motolii_community_worker STATIC
  community/worker/worker_shm.cpp
  community/worker/worker_fx.cpp
  community/worker/worker_fx_draw.cpp
  community/worker/worker_fx_runtime.cpp)
target_link_libraries(motolii_community_worker PUBLIC motolii_flags motolii_base motolii_shelf motolii_community_quickjs motolii_gpu motolii_stage_effects)

# Adapter: script runner code run as it is.
add_library(motolii_community_script_runner STATIC
  community/script_runner/script_parameters.cpp
  community/script_runner/project_reads.cpp
  community/script_runner/script_natives.cpp
  community/script_runner/run_ae.cpp
  community/script_runner/run_cavalry.cpp
  community/script_runner/run_p5.cpp
  community/script_runner/script_runner.cpp)
target_link_libraries(motolii_community_script_runner PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_community_after_effects motolii_community_after_effects_plugin motolii_community_worker motolii_community_sites motolii_community_three motolii_community_aviutl motolii_community_subtitles motolii_media motolii_motion)


# 2D vector/canvas layers (Skia Graphite 2D rendering, ThorVG path geometry/Lottie, libtess2 3D extrusion).
add_library(motolii_stage_canvas STATIC
  stage/canvas/canvas_cache.cpp
  stage/canvas/canvas_change.cpp
  stage/canvas/canvas_cut.cpp
  stage/canvas/canvas_edge.cpp
  stage/canvas/canvas_extrude.cpp
  stage/canvas/canvas_flat.cpp
  stage/canvas/canvas_renderables.cpp
  stage/canvas/canvas_shape.cpp
  stage/canvas/canvas_sketch.cpp
  stage/canvas/canvas_sketch_graphite.cpp
  stage/canvas/canvas_type.cpp
  stage/canvas/canvas_vector.cpp
  stage/canvas/canvas_vector_sources.cpp
  stage/canvas/canvas_vector_stroke.cpp
  stage/canvas/image_pixels.cpp)
target_link_libraries(motolii_stage_canvas PUBLIC motolii_flags motolii_base motolii_community_css motolii_community_absent_motion motolii_gpu motolii_shelf motolii_stage_render motolii_community_script_runner)
target_sources(motolii_stage_canvas PRIVATE $<TARGET_OBJECTS:thorvg_path_operators> $<TARGET_OBJECTS:skia_path_operations>)
target_link_libraries(motolii_stage_canvas PUBLIC ${THORVG}/build_dawn/src/libthorvg-1.a skia_libraries
  ${THIRD_PARTY}/libtess2/build/libtess2.a)

# Adapter: generic recognition ports (Vision + Speech + ONNX). Loaded via mod_vision.dylib when dynamic.
add_library(motolii_vision_objs OBJECT
  $<IF:$<BOOL:${APPLE}>,community/vision/vision_mac.mm,community/vision/vision_stub.cpp>
  $<IF:$<BOOL:${APPLE}>,community/vision/speech_mac.mm,community/vision/speech_stub.cpp>
  community/vision/vision_likeness.cpp
  community/vision/vision_onnx.cpp
  community/vision/vision_fx.cpp
  community/vision/vision_fx_runtime.cpp)
target_link_libraries(motolii_vision_objs PRIVATE motolii_flags)
add_library(motolii_community_vision_impl STATIC $<TARGET_OBJECTS:motolii_vision_objs>)
target_link_libraries(motolii_community_vision_impl PUBLIC motolii_flags motolii_base motolii_shelf motolii_community_quickjs motolii_stage_effects)
if(APPLE)
  target_link_libraries(motolii_community_vision_impl PUBLIC "-framework Vision" "-framework Speech")
endif()
if(EXISTS ${THIRD_PARTY}/onnxruntime/lib)
  target_link_directories(motolii_community_vision_impl PUBLIC ${THIRD_PARTY}/onnxruntime/lib)
  target_link_libraries(motolii_community_vision_impl PUBLIC onnxruntime)
  if(APPLE)
    target_link_options(motolii_community_vision_impl PUBLIC -Wl,-rpath,${THIRD_PARTY}/onnxruntime/lib)
  endif()
endif()
add_library(motolii_community_vision INTERFACE)
target_link_libraries(motolii_community_vision INTERFACE motolii_flags motolii_base motolii_shelf motolii_community_quickjs motolii_stage_effects)
if(NOT MOTOLII_DYNAMIC_MODULES)
  target_link_libraries(motolii_community_vision INTERFACE motolii_community_vision_impl)
endif()

# A layer's own effect stack (GPU vertex deformer layer_points.cpp lives in mod_render_filament).
add_library(motolii_stage_layer_effects STATIC
  stage/layer_effects/fx_kind.cpp
  stage/layer_effects/layer_fx.cpp
  stage/layer_effects/layer_fx_plan.cpp
  stage/layer_effects/stage_fx.cpp
  stage/layer_effects/layer_fx_place.cpp)
target_link_libraries(motolii_stage_layer_effects PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_gpu motolii_stage_render motolii_stage_effects motolii_stage_canvas)

# The project (SQLite): its values, edits, evaluation at a time.
add_library(motolii_document STATIC
  document/cards.cpp
  document/edit/arrange.cpp
  document/edit/easings_put.cpp
  document/edit/fx_put.cpp
  document/edit/hold.cpp
  document/edit/keys_put.cpp
  document/edit/layer_edit.cpp
  document/edit/parent.cpp
  document/edit/paths.cpp
  document/edit/elements.cpp
  document/edit/presets.cpp
  document/edit/stroke_put.cpp
  document/edit/time_edit.cpp
  document/evaluate/bodies.cpp
  document/evaluate/camera.cpp
  document/evaluate/environment.cpp
  document/evaluate/evaluate.cpp
  document/evaluate/passes/evaluate_camera.cpp
  document/evaluate/passes/evaluate_clipping.cpp
  document/evaluate/passes/evaluate_copies.cpp
  document/evaluate/passes/evaluate_dawn.cpp
  document/evaluate/passes/evaluate_layers.cpp
  document/evaluate/passes/evaluate_lights.cpp
  document/evaluate/passes/evaluate_materials.cpp
  document/evaluate/passes/evaluate_scenes.cpp
  document/evaluate/passes/evaluate_shape.cpp
  document/evaluate/fx_list.cpp
  document/evaluate/material.cpp
  document/evaluate/moment_fx.cpp
  document/evaluate/moment_fx_aim.cpp
  document/evaluate/moment_fx_query.cpp
  document/evaluate/moment_fx_read.cpp
  document/evaluate/place.cpp
  document/evaluate/relations.cpp
  document/evaluate/shown.cpp
  document/evaluate/sketch.cpp
  document/evaluate/value_at.cpp
  document/evaluate/value_curve.cpp
  document/signals/signals_eval.cpp
  document/marks.cpp
  document/core_bridge.cpp
  document/match.cpp
  document/match/match_describe.cpp
  document/match/match_image.cpp
  document/match/match_layers.cpp
  document/match/match_light.cpp
  document/match/match_look.cpp
  document/match/match_models.cpp
  document/match/match_shape.cpp
  document/match/match_text.cpp
  document/match/match_video.cpp
  document/scripts/data_bind.cpp
  document/scripts/import_adapter.cpp
  document/scripts/expressions.cpp
  document/scripts/script_reads.cpp
  document/scripts/folders.cpp
  document/scripts/recipes.cpp
  document/scripts/scripts.cpp
  document/undo.cpp)
target_link_libraries(motolii_document PUBLIC motolii_flags motolii_base motolii_core motolii_community_absent_motion motolii_community_css motolii_community_quickjs motolii_community_after_effects motolii_community_after_effects_plugin motolii_shelf motolii_community_sites motolii_community_three motolii_community_isf motolii_community_playcanvas motolii_stage_render motolii_stage_effects motolii_community_aviutl motolii_community_vision motolii_community_worker motolii_media motolii_motion motolii_community_script_runner motolii_stage_canvas motolii_stage_layer_effects)
target_link_libraries(motolii_document PUBLIC motolii_community_jolt motolii_community_psd)
target_link_libraries(motolii_document PUBLIC ${SQLITE_LIBRARY}
  ${THIRD_PARTY}/curve_fit_nd/build/libcurve_fit_nd.a)

# The frame handed to the app.
add_library(motolii_stage STATIC
  stage/live.cpp
  $<IF:$<BOOL:${APPLE}>,stage/live_shared_mac.mm,stage/live_shared_windows.cpp>)
target_link_libraries(motolii_stage PUBLIC motolii_flags motolii_gpu motolii_stage_render motolii_stage_effects)

# The playback cache.
add_library(motolii_preview STATIC
  preview/playback_cache.cpp)
target_link_libraries(motolii_preview PUBLIC motolii_flags motolii_base motolii_community_quickjs motolii_shelf motolii_stage_render motolii_stage_canvas motolii_document motolii_stage)

# The C API the app calls (entry/motolii.h).
add_library(motolii_entry OBJECT
  entry/calls/calls.cpp
  entry/calls/calls_easing.cpp
  entry/calls/calls_files.cpp
  entry/calls/calls_find.cpp
  entry/calls/calls_fonts.cpp
  entry/calls/calls_later.cpp
  entry/calls/calls_later_animation.cpp
  entry/calls/calls_later_fx_paths.cpp
  entry/calls/calls_later_layers.cpp
  entry/calls/calls_map.cpp
  entry/calls/calls_shelf.cpp
  entry/calls/calls_sound.cpp
  entry/calls/calls_time.cpp
  entry/crash_report.cpp
  entry/export.cpp
  entry/register_fx_runtimes.cpp
  entry/render_thread.cpp
  entry/render_thread_loop.cpp
  entry/snapshot.cpp
  entry/window.cpp)
target_link_libraries(motolii_entry PUBLIC motolii_flags motolii_base motolii_community_css motolii_shelf motolii_stage_render motolii_media motolii_motion motolii_stage_canvas motolii_document motolii_stage motolii_preview)

# ---- What each module can include. Headers are written by their path from this folder ("stage/render/render.h"), so
# one include folder for everybody would let a module include any other. Instead each module is compiled with a folder
# of its own, out/cmake/views/<module>/, that holds links to the headers of the module itself and of the modules it
# links to (and theirs), and to nothing else. An include of a module it did not declare does not compile.

set(VIEWS ${CMAKE_BINARY_DIR}/views)
get_property(modules DIRECTORY PROPERTY BUILDSYSTEM_TARGETS)
list(FILTER modules INCLUDE REGEX "^motolii_")
list(REMOVE_ITEM modules motolii_flags motolii_css motolii_css_build motolii_subtitles_objs motolii_aviutl_objs motolii_media_objs motolii_vision_objs motolii_render_objs motolii_community_subtitles_impl motolii_community_aviutl_impl motolii_community_vision_impl motolii_media_impl motolii_stage_render_impl)

# motolii_stage_render -> stage/render, motolii_community_isf -> community/isf, motolii_document -> document
function(motolii_module_dir out module)
  string(REGEX REPLACE "^motolii_(community|stage)_" "\\1/" dir ${module})
  string(REGEX REPLACE "^motolii_" "" dir ${dir})
  set(${out} ${dir} PARENT_SCOPE)
endfunction()

# The headers a module owns: those under its folder, less those under the folder of a module inside it (stage/ and
# stage/render/).
foreach(module IN LISTS modules)
  motolii_module_dir(dir ${module})
  set(modules_inside "")
  foreach(other IN LISTS modules)
    motolii_module_dir(other_dir ${other})
    if(other_dir MATCHES "^${dir}/")
      list(APPEND modules_inside ${other_dir})
    endif()
  endforeach()
  file(GLOB_RECURSE headers CONFIGURE_DEPENDS RELATIVE ${ENGINE} ${ENGINE}/${dir}/*.h)
  foreach(inside IN LISTS modules_inside)
    list(FILTER headers EXCLUDE REGEX "^${inside}/")
  endforeach()
  set(headers_of_${module} ${headers})
endforeach()

foreach(module IN LISTS modules)
  set(todo ${module})
  set(reach "")
  while(todo)
    list(POP_FRONT todo next)
    if(NOT next IN_LIST reach)
      list(APPEND reach ${next})
      get_target_property(links ${next} INTERFACE_LINK_LIBRARIES)
      get_target_property(private_links ${next} LINK_LIBRARIES)
      foreach(link IN LISTS links private_links)
        if(link IN_LIST modules)
          list(APPEND todo ${link})
        endif()
      endforeach()
    endif()
  endwhile()
  set(view ${VIEWS}/${module})
  # Sync symlinks in place so re-configuring CMake never bumps mtimes of unchanged headers.
  file(MAKE_DIRECTORY ${view})
  set(want_links "third_party")
  set(tp_link "${view}/third_party")
  set(tp_ok FALSE)
  if(IS_SYMLINK "${tp_link}")
    file(READ_SYMLINK "${tp_link}" tp_cur)
    if(tp_cur STREQUAL "${THIRD_PARTY}")
      set(tp_ok TRUE)
    endif()
  endif()
  if(NOT tp_ok)
    file(REMOVE_RECURSE "${tp_link}")
    file(CREATE_LINK "${THIRD_PARTY}" "${tp_link}" SYMBOLIC)
  endif()
  foreach(visible IN LISTS reach)
    foreach(header IN LISTS headers_of_${visible})
      list(APPEND want_links "${header}")
      set(dst "${view}/${header}")
      set(src "${ENGINE}/${header}")
      set(ok FALSE)
      if(IS_SYMLINK "${dst}")
        file(READ_SYMLINK "${dst}" cur)
        if(cur STREQUAL "${src}")
          set(ok TRUE)
        endif()
      endif()
      if(NOT ok)
        get_filename_component(folder "${dst}" DIRECTORY)
        file(MAKE_DIRECTORY "${folder}")
        file(REMOVE "${dst}")
        file(CREATE_LINK "${src}" "${dst}" SYMBOLIC)
      endif()
    endforeach()
  endforeach()
  file(GLOB_RECURSE existing RELATIVE "${view}" "${view}/*.h")
  foreach(rel IN LISTS existing)
    if(NOT rel MATCHES "^third_party/" AND NOT rel IN_LIST want_links)
      file(REMOVE "${view}/${rel}")
    endif()
  endforeach()
  get_target_property(kind ${module} TYPE)
  if(NOT kind STREQUAL "INTERFACE_LIBRARY")
    target_include_directories(${module} PRIVATE ${view})
  endif()
endforeach()

# The sources that carry flags of their own are compiled for the module that links their objects.
foreach(pair thorvg_path_operators:motolii_stage_canvas skia_path_operations:motolii_stage_canvas
    absent_motion:motolii_community_absent_motion video_flash_check:motolii_media
    aviutl_translation:motolii_community_aviutl
    motolii_subtitles_objs:motolii_community_subtitles motolii_aviutl_objs:motolii_community_aviutl
    motolii_vision_objs:motolii_community_vision motolii_media_objs:motolii_media
    motolii_render_objs:motolii_stage_render)
  string(REPLACE ":" ";" pair ${pair})
  list(GET pair 0 objects)
  list(GET pair 1 owner)
  target_include_directories(${objects} PRIVATE ${VIEWS}/${owner})
endforeach()
target_include_directories(motolii_render_objs PRIVATE ${VIEWS}/motolii_shelf)
set_source_files_properties(community/glsl/glsl_frontend.cpp PROPERTIES
  INCLUDE_DIRECTORIES "${FILAMENT}/third_party/glslang;${FILAMENT}/libs/filamat/src;${VIEWS}/motolii_community_glsl")
set_source_files_properties(community/playcanvas/splatfx_compile.cpp PROPERTIES
  INCLUDE_DIRECTORIES "${VIEWS}/motolii_community_playcanvas;${VIEWS}/motolii_community_glsl")
set_source_files_properties(stage/layer_effects/layer_points.cpp PROPERTIES
  INCLUDE_DIRECTORIES "${VIEWS}/motolii_stage_layer_effects")

# ---- The library the app loads: the entry module's objects (the C API). Every other module is a static library
# reached through the dependencies the modules declare.

add_library(motolii SHARED
  third_party/thermion_frame/FrameScheduler.cpp)
target_link_libraries(motolii PRIVATE motolii_entry)
if(MOTOLII_DYNAMIC_MODULES)
  target_sources(motolii PRIVATE
    community/aviutl/aviutl_module_shim.cpp
    community/vision/vision_module_shim.cpp
    media/media_module_shim.cpp
    stage/render/render_module_shim.cpp)
  set_source_files_properties(community/aviutl/aviutl_module_shim.cpp PROPERTIES INCLUDE_DIRECTORIES "${VIEWS}/motolii_community_aviutl")
  set_source_files_properties(community/vision/vision_module_shim.cpp PROPERTIES INCLUDE_DIRECTORIES "${VIEWS}/motolii_community_vision")
  set_source_files_properties(media/media_module_shim.cpp PROPERTIES INCLUDE_DIRECTORIES "${VIEWS}/motolii_media")
  set_source_files_properties(stage/render/render_module_shim.cpp PROPERTIES INCLUDE_DIRECTORIES "${VIEWS}/motolii_stage_render")
endif()
set_target_properties(motolii PROPERTIES LIBRARY_OUTPUT_DIRECTORY ${ENGINE}/out INSTALL_NAME_DIR "@rpath" BUILD_WITH_INSTALL_NAME_DIR ON
  RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out PREFIX lib)   # (libmotolii.dll beside libmotolii.dylib's place: a DLL is a runtime file)

# ---- Swappable dynamic modules (engine/out/modules/mod_*.dylib) loaded via dlopen by libmotolii.dylib.
# Hide all module-internal symbols across OBJECT libs so only MOTOLII_MOD_EXPORT entry symbols are visible.
if(MOTOLII_DYNAMIC_MODULES)
  set_target_properties(
    motolii_aviutl_objs motolii_vision_objs motolii_media_objs motolii_subtitles_objs
    motolii_render_objs aviutl_translation video_flash_check
    PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)
  function(motolii_add_dynamic_module name entry_src view_owner)
    add_library(mod_${name} MODULE ${entry_src} ${ARGN})
    target_include_directories(mod_${name} PRIVATE ${VIEWS}/${view_owner})
    target_link_libraries(mod_${name} PRIVATE motolii_flags)
    set_target_properties(mod_${name} PROPERTIES
      PREFIX ""
      OUTPUT_NAME "mod_${name}"
      CXX_VISIBILITY_PRESET hidden
      VISIBILITY_INLINES_HIDDEN ON
      LIBRARY_OUTPUT_DIRECTORY ${ENGINE}/out/modules
      BUILD_RPATH "@loader_path/..;@loader_path")
    if(APPLE)
      # Resolve host libmotolii symbols dynamically against whichever image is loaded (incl. Flutter _liveCopy).
      set_target_properties(mod_${name} PROPERTIES SUFFIX ".dylib")
      target_link_options(mod_${name} PRIVATE -Wl,-undefined,dynamic_lookup -Wl,-dead_strip -Wl,-exported_symbol,_motolii_mod_${name}_ops)
    else()
      target_link_libraries(mod_${name} PRIVATE motolii)
      target_link_options(mod_${name} PRIVATE -Wl,-Bsymbolic)
    endif()
  endfunction()
  motolii_add_dynamic_module(aviutl community/aviutl/aviutl_module.cpp motolii_community_aviutl
    $<TARGET_OBJECTS:motolii_aviutl_objs> $<TARGET_OBJECTS:aviutl_translation>)
  if(APPLE)
    target_link_directories(mod_aviutl PRIVATE ${HOMEBREW}/opt/luajit/lib ${FILAMENT_SDK}/lib/arm64)
    target_link_libraries(mod_aviutl PRIVATE luajit-5.1 iconv
      ${THORVG}/build_dawn/src/libthorvg-1.a filamat filabridge filaflat utils smol-v shaders abseil
      ${TINT_LIBRARIES} ${DAWN_PROC_LIBS}
      "-framework CoreFoundation" "-framework CoreText" "-framework CoreGraphics" "-framework Metal" "-framework QuartzCore" "-framework IOSurface" "-framework IOKit" "-framework Foundation")
    target_link_options(mod_aviutl PRIVATE -Wl,-rpath,${HOMEBREW}/opt/luajit/lib)
  endif()

  motolii_add_dynamic_module(vision community/vision/vision_module_entry.cpp motolii_community_vision
    $<TARGET_OBJECTS:motolii_vision_objs>)
  if(APPLE)
    target_link_directories(mod_vision PRIVATE ${FILAMENT_SDK}/lib/arm64)
    target_link_libraries(mod_vision PRIVATE ${DAWN_PROC_LIBS}
      "-framework Vision" "-framework Speech" "-framework Foundation" "-framework CoreGraphics" "-framework CoreVideo" "-framework Metal" "-framework QuartzCore" "-framework IOSurface" "-framework IOKit")
  endif()
  if(EXISTS ${THIRD_PARTY}/onnxruntime/lib)
    target_link_directories(mod_vision PRIVATE ${THIRD_PARTY}/onnxruntime/lib)
    target_link_libraries(mod_vision PRIVATE onnxruntime)
    if(APPLE)
      target_link_options(mod_vision PRIVATE -Wl,-rpath,${THIRD_PARTY}/onnxruntime/lib)
    endif()
  endif()

  motolii_add_dynamic_module(media media/media_module_entry.cpp motolii_media
    $<TARGET_OBJECTS:motolii_media_objs> $<TARGET_OBJECTS:motolii_subtitles_objs> $<TARGET_OBJECTS:video_flash_check>)
  if(APPLE)
    target_link_directories(mod_media PRIVATE ${HOMEBREW}/opt/libass/lib ${IRIS}/opencv_out/lib ${IRIS}/opencv_out/lib/opencv4/3rdparty ${FILAMENT_SDK}/lib/arm64)
    target_link_libraries(mod_media PRIVATE PkgConfig::GSTREAMER PkgConfig::FFMPEG ass ${IRIS}/lib/libiris.a z
      opencv_features2d opencv_videoio opencv_imgcodecs opencv_imgproc opencv_core tegra_hal
      ${DAWN_PROC_LIBS}
      "-framework CoreMIDI" "-framework Foundation" "-framework AVFoundation" "-framework CoreMedia" "-framework CoreVideo" "-framework CoreGraphics" "-framework IOSurface" "-framework Metal" "-framework QuartzCore" "-framework IOKit")
    target_link_options(mod_media PRIVATE -Wl,-rpath,${HOMEBREW}/opt/libass/lib)
  endif()

  motolii_add_dynamic_module(render_filament stage/render/render_module_entry.cpp motolii_stage_layer_effects
    $<TARGET_OBJECTS:motolii_render_objs>)
  target_link_libraries(mod_render_filament PRIVATE filament_module_libraries)

  add_custom_target(motolii_modules ALL DEPENDS mod_aviutl mod_vision mod_media mod_render_filament)
endif()

# Standalone runtime workers & N-API addons (decoupled from libmotolii.dylib link critical path).
set(MOTOLII_WORKER_TARGETS "")

# ---- The shell: a project edited by one call a line (edit.sh).

add_executable(edit_wgpu entry/edit.cpp)
target_include_directories(edit_wgpu PRIVATE ${VIEWS}/motolii_entry)
target_link_libraries(edit_wgpu PRIVATE motolii)
if(APPLE)
  target_link_libraries(edit_wgpu PRIVATE PkgConfig::GSTREAMER)
endif()
set_target_properties(edit_wgpu PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out BUILD_RPATH "@executable_path")

# ---- Isolated x86_64 PE32+ worker for AviUtl2 .mod2 script modules (runs via Rosetta 2 on Apple Silicon).
if(APPLE OR (UNIX AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64)$"))
  add_executable(motolii_mod2_worker community/aviutl/aviutl_mod2_worker.c)
  target_include_directories(motolii_mod2_worker PRIVATE ${ENGINE})
  target_link_libraries(motolii_mod2_worker PRIVATE m pthread)
  set_target_properties(motolii_mod2_worker PROPERTIES
    C_STANDARD 11
    C_STANDARD_REQUIRED ON
    RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out)
  if(APPLE)
    set_target_properties(motolii_mod2_worker PROPERTIES OSX_ARCHITECTURES "x86_64")
  endif()
  list(APPEND MOTOLII_WORKER_TARGETS motolii_mod2_worker)
endif()

# ---- Official Google Dawn N-API addon (engine/out/dawn.node) + Motolii zero-copy IOSurface helpers.
set(DAWN_ROOT ${FILAMENT}/third_party/dawn)
set(DAWN_NODE_DIR ${DAWN_ROOT}/src/dawn/node)
set(DAWN_NODE_GEN ${CMAKE_BINARY_DIR}/dawn_node_gen)
set(DAWN_IDLGEN_DIR ${DAWN_ROOT}/tools/src/cmd/idlgen)
set(DAWN_WEBGPU_IDL ${DAWN_ROOT}/third_party/gpuweb/webgpu.idl)
set(DAWN_INTEROP_H ${DAWN_NODE_GEN}/src/dawn/node/interop/WebGPU.h)
set(DAWN_INTEROP_CPP ${DAWN_NODE_GEN}/src/dawn/node/interop/WebGPU.cpp)

find_program(GO_EXECUTABLE go PATHS ${HOMEBREW}/bin /usr/local/go/bin REQUIRED)
add_custom_command(
  COMMAND ${CMAKE_COMMAND} -E make_directory ${DAWN_NODE_GEN}/src/dawn/node/interop
  COMMAND ${GO_EXECUTABLE} run ${DAWN_IDLGEN_DIR}/main.go
    --template ${DAWN_NODE_DIR}/interop/WebGPU.h.tmpl
    --output ${DAWN_INTEROP_H}
    ${DAWN_NODE_DIR}/interop/Browser.idl
    ${DAWN_WEBGPU_IDL}
    ${DAWN_NODE_DIR}/interop/DawnExtensions.idl
  DEPENDS
    ${DAWN_IDLGEN_DIR}/main.go
    ${DAWN_NODE_DIR}/interop/WebGPU.h.tmpl
    ${DAWN_NODE_DIR}/interop/WebGPUCommon.tmpl
    ${DAWN_NODE_DIR}/interop/Browser.idl
    ${DAWN_WEBGPU_IDL}
    ${DAWN_NODE_DIR}/interop/DawnExtensions.idl
  OUTPUT ${DAWN_INTEROP_H}
  WORKING_DIRECTORY ${DAWN_IDLGEN_DIR}
  COMMENT "Generating Dawn dawn.node WebGPU.h from official WebIDL")
add_custom_command(
  COMMAND ${CMAKE_COMMAND} -E make_directory ${DAWN_NODE_GEN}/src/dawn/node/interop
  COMMAND ${GO_EXECUTABLE} run ${DAWN_IDLGEN_DIR}/main.go
    --template ${DAWN_NODE_DIR}/interop/WebGPU.cpp.tmpl
    --output ${DAWN_INTEROP_CPP}
    ${DAWN_NODE_DIR}/interop/Browser.idl
    ${DAWN_WEBGPU_IDL}
    ${DAWN_NODE_DIR}/interop/DawnExtensions.idl
  DEPENDS
    ${DAWN_IDLGEN_DIR}/main.go
    ${DAWN_NODE_DIR}/interop/WebGPU.cpp.tmpl
    ${DAWN_NODE_DIR}/interop/WebGPUCommon.tmpl
    ${DAWN_NODE_DIR}/interop/Browser.idl
    ${DAWN_WEBGPU_IDL}
    ${DAWN_NODE_DIR}/interop/DawnExtensions.idl
  OUTPUT ${DAWN_INTEROP_CPP}
  WORKING_DIRECTORY ${DAWN_IDLGEN_DIR}
  COMMENT "Generating Dawn dawn.node WebGPU.cpp from official WebIDL")

file(GLOB DAWN_NODE_BINDING_SRCS ${DAWN_NODE_DIR}/binding/*.cpp)
add_library(motolii_dawn_node SHARED
  community/worker/dawn_node_module.cpp
  ${DAWN_NODE_DIR}/ManualConstructors.cpp
  ${DAWN_NODE_DIR}/interop/Core.cpp
  ${DAWN_INTEROP_CPP}
  ${DAWN_INTEROP_H}
  ${DAWN_NODE_BINDING_SRCS})
set_target_properties(motolii_dawn_node PROPERTIES
  PREFIX ""
  OUTPUT_NAME "dawn"
  SUFFIX ".node"
  CXX_STANDARD 20 CXX_STANDARD_REQUIRED ON
  POSITION_INDEPENDENT_CODE ON
  LIBRARY_OUTPUT_DIRECTORY ${ENGINE}/out
  RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out)
target_include_directories(motolii_dawn_node PRIVATE
  ${DAWN_ROOT}
  ${DAWN_ROOT}/src
  ${FILAMENT}/out/wgpu/third_party/dawn/gen/src
  ${DAWN_NODE_GEN}
  ${DAWN_INCLUDES})
target_include_directories(motolii_dawn_node SYSTEM PRIVATE
  ${DAWN_ROOT}/third_party/node-addon-api
  ${DAWN_ROOT}/third_party/node-api-headers/include)
if(APPLE)
  target_link_directories(motolii_dawn_node PRIVATE ${FILAMENT_SDK}/lib/arm64)
  target_link_libraries(motolii_dawn_node PRIVATE
    webgpu_dawn
    ${FILAMENT}/out/wgpu/third_party/dawn/src/dawn/utils/libdawn_wgpu_utils.a
    ${FILAMENT}/out/wgpu/third_party/dawn/src/dawn/libdawn_proc.a
    "-framework Metal" "-framework QuartzCore" "-framework Foundation"
    "-framework CoreGraphics" "-framework IOSurface" "-framework IOKit" "-framework Cocoa")
  target_link_options(motolii_dawn_node PRIVATE "-Wl,-undefined,dynamic_lookup")
elseif(WIN32)
  # An addon on Windows imports Node-API from node.exe itself: the import library, from node-api-headers' own list.
  find_program(NODE_API_LIB_TOOL NAMES llvm-lib lib REQUIRED)
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|AARCH64|arm64|aarch64)")
    set(NODE_API_MACHINE arm64)
  else()
    set(NODE_API_MACHINE x64)
  endif()
  set(NODE_API_IMPLIB ${CMAKE_BINARY_DIR}/node_api.lib)
  add_custom_command(
    OUTPUT ${NODE_API_IMPLIB}
    COMMAND ${NODE_API_LIB_TOOL} /def:${DAWN_ROOT}/third_party/node-api-headers/def/node_api.def
      /out:${NODE_API_IMPLIB} /machine:${NODE_API_MACHINE} /name:node.exe
    DEPENDS ${DAWN_ROOT}/third_party/node-api-headers/def/node_api.def)
  add_custom_target(motolii_node_api_implib DEPENDS ${NODE_API_IMPLIB})
  add_dependencies(motolii_dawn_node motolii_node_api_implib)
  target_link_directories(motolii_dawn_node PRIVATE ${FILAMENT_SDK}/lib/x86_64)
  target_link_libraries(motolii_dawn_node PRIVATE
    ${NODE_API_IMPLIB} webgpu_dawn
    ${FILAMENT}/out/wgpu/third_party/dawn/src/dawn/utils/dawn_wgpu_utils.lib
    d3d12 dxgi dxguid onecore_apiset user32 gdi32 ole32)
endif()
list(APPEND MOTOLII_WORKER_TARGETS motolii_dawn_node)

# ---- Google ANGLE WebGL 2.0 / OpenGL ES 3.0 N-API addon (engine/out/angle.node)
if((APPLE AND EXISTS ${THIRD_PARTY}/angle/libEGL.dylib AND EXISTS ${THIRD_PARTY}/angle/libGLESv2.dylib) OR
   (WIN32 AND EXISTS ${THIRD_PARTY}/angle/libEGL.dll.lib AND EXISTS ${THIRD_PARTY}/angle/libGLESv2.dll.lib))
  find_package(Python3 REQUIRED COMPONENTS Interpreter)
  set(ANGLE_WEBGL_CONSTANTS_INC ${CMAKE_CURRENT_BINARY_DIR}/gen/angle_webgl_constants.inc)
  add_custom_command(
    OUTPUT ${ANGLE_WEBGL_CONSTANTS_INC}
    COMMAND ${Python3_EXECUTABLE}
      ${ENGINE}/community/worker/gen_webgl_constants.py
      --out ${ANGLE_WEBGL_CONSTANTS_INC}
      ${THIRD_PARTY}/angle/include/GLES2/gl2.h
      ${THIRD_PARTY}/angle/include/GLES3/gl3.h
    DEPENDS
      ${ENGINE}/community/worker/gen_webgl_constants.py
      ${THIRD_PARTY}/angle/include/GLES2/gl2.h
      ${THIRD_PARTY}/angle/include/GLES3/gl3.h
    COMMENT "Generating angle_webgl_constants.inc from ANGLE GLES headers")
  add_library(motolii_angle_node SHARED
    community/worker/angle_node_module.cpp
    ${ANGLE_WEBGL_CONSTANTS_INC})
  set_target_properties(motolii_angle_node PROPERTIES
    PREFIX ""
    OUTPUT_NAME "angle"
    SUFFIX ".node"
    CXX_STANDARD 20 CXX_STANDARD_REQUIRED ON
    POSITION_INDEPENDENT_CODE ON
    LIBRARY_OUTPUT_DIRECTORY ${ENGINE}/out
    RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out)
  target_include_directories(motolii_angle_node PRIVATE
    ${THIRD_PARTY}/angle/include
    ${CMAKE_CURRENT_BINARY_DIR}/gen)
  target_include_directories(motolii_angle_node SYSTEM PRIVATE
    ${DAWN_ROOT}/third_party/node-addon-api
    ${DAWN_ROOT}/third_party/node-api-headers/include)
  target_link_directories(motolii_angle_node PRIVATE ${THIRD_PARTY}/angle)
  if(APPLE)
    target_link_libraries(motolii_angle_node PRIVATE
      EGL GLESv2 "-framework CoreFoundation" "-framework IOSurface")
    target_link_options(motolii_angle_node PRIVATE
      "-Wl,-undefined,dynamic_lookup"
      "-Wl,-rpath,${THIRD_PARTY}/angle"
      "-Wl,-rpath,@loader_path")
  else()
    target_link_libraries(motolii_angle_node PRIVATE libEGL.dll libGLESv2.dll)
  endif()
  list(APPEND MOTOLII_WORKER_TARGETS motolii_angle_node)
endif()
add_custom_target(motolii_workers ALL DEPENDS ${MOTOLII_WORKER_TARGETS})

# ---- Tests: <name>_test.cpp beside the code it tests. Each module has a test program of its own, linked with that
# module and the modules it declares and nothing else, so a module is judged without building the rest:
#   cmake --build out/cmake --target motolii_motion_test && ctest --test-dir out/cmake -R '^Easing'

include(CTest)
if(BUILD_TESTING)
  # Homebrew's googletest (Brewfile), not one another toolchain on PATH happens to carry.
  find_package(GTest REQUIRED CONFIG PATHS ${GTEST_DIR} NO_DEFAULT_PATH)
  include(GoogleTest)
  # motolii_module_tests(<module target> <glob> ...): the module's own tests.
  function(motolii_module_tests module)
    file(GLOB tests CONFIGURE_DEPENDS ${ARGN})
    if(tests)
      add_executable(${module}_test ${tests})
      target_link_libraries(${module}_test PRIVATE ${module} GTest::gtest_main)
      target_include_directories(${module}_test PRIVATE ${VIEWS}/${module})
      # Beside the library in out/: the engine finds the shelves and its own parts from where its code is loaded.
      set_target_properties(${module}_test PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out)
      gtest_discover_tests(${module}_test DISCOVERY_MODE PRE_TEST)
    endif()
  endfunction()
  foreach(folder base core gpu shelf motion preview stage)
    motolii_module_tests(motolii_${folder} ${folder}/*_test.cpp)
  endforeach()
  foreach(folder media entry)
    motolii_module_tests(motolii_${folder} ${folder}/*_test.cpp ${folder}/*/*_test.cpp)
  endforeach()
  foreach(folder absent_motion after_effects after_effects_plugin aviutl isf jolt playcanvas quickjs script_runner sites three worker)
    motolii_module_tests(motolii_community_${folder} community/${folder}/*_test.cpp)
  endforeach()
  if(MOTOLII_DYNAMIC_MODULES)
    foreach(t motolii_media_test motolii_entry_test motolii_community_sites_test motolii_community_script_runner_test motolii_stage_canvas_test)
      if(TARGET ${t})
        target_link_libraries(${t} PRIVATE motolii_media_impl motolii_community_subtitles_impl)
      endif()
    endforeach()
    if(TARGET motolii_community_aviutl_test)
      target_link_libraries(motolii_community_aviutl_test PRIVATE motolii_community_aviutl_impl)
    endif()
    if(TARGET motolii_community_script_runner_test)
      target_link_libraries(motolii_community_script_runner_test PRIVATE motolii_community_aviutl_impl)
    endif()
    if(TARGET motolii_entry_test)
      target_link_libraries(motolii_entry_test PRIVATE motolii_community_aviutl_impl motolii_community_vision_impl)
    endif()
  endif()
  if(TARGET motolii_community_worker_test)
    add_dependencies(motolii_community_worker_test motolii_dawn_node)
    if(TARGET motolii_angle_node)
      add_dependencies(motolii_community_worker_test motolii_angle_node)
    endif()
  endif()
  if(TARGET motolii_community_aviutl_test AND TARGET motolii_mod2_worker)
    add_dependencies(motolii_community_aviutl_test motolii_mod2_worker)
  endif()
  foreach(folder render canvas effects layer_effects)
    motolii_module_tests(motolii_stage_${folder} stage/${folder}/*_test.cpp)
  endforeach()
  motolii_module_tests(motolii_document document/*_test.cpp document/*/*_test.cpp)
  if(MOTOLII_DYNAMIC_MODULES)
    foreach(t motolii_stage_render_test motolii_stage_canvas_test motolii_stage_effects_test
        motolii_stage_layer_effects_test motolii_document_test
        motolii_entry_test motolii_media_test motolii_community_aviutl_test
        motolii_community_after_effects_plugin_test motolii_community_script_runner_test
        motolii_community_worker_test)
      if(TARGET ${t})
        target_link_libraries(${t} PRIVATE motolii_stage_render_impl)
      endif()
    endforeach()
  endif()
  if(TARGET motolii_document_test)
    target_sources(motolii_document_test PRIVATE entry/register_fx_runtimes.cpp)
    if(MOTOLII_DYNAMIC_MODULES)
      target_link_libraries(motolii_document_test PRIVATE motolii_media_impl motolii_community_subtitles_impl motolii_community_aviutl_impl motolii_community_vision_impl)
    endif()
  endif()
  if(MOTOLII_DYNAMIC_MODULES)
    add_executable(motolii_dynamic_modules_test entry/dynamic_modules_smoke.cpp)
    target_include_directories(motolii_dynamic_modules_test PRIVATE ${VIEWS}/motolii_entry)
    target_link_libraries(motolii_dynamic_modules_test PRIVATE motolii motolii_flags GTest::gtest_main)
    set_target_properties(motolii_dynamic_modules_test PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${ENGINE}/out BUILD_RPATH "@executable_path")
    add_dependencies(motolii_dynamic_modules_test motolii_modules)
    gtest_discover_tests(motolii_dynamic_modules_test DISCOVERY_MODE PRE_TEST)
  endif()
endif()
