# ANGLE's translator alone, with source lists read from ANGLE's own .gni files.
cmake_minimum_required(VERSION 3.24)
project(angle_translator LANGUAGES C CXX)
set(CMAKE_CXX_FLAGS_RELEASE "-O2")  # keep ANGLE asserts on, as the engine does

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

set(ANGLE_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../third_party/angle_src" CACHE PATH "ANGLE source checkout")
set(FILAMENT_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../third_party/filament_src" CACHE PATH "Filament source checkout")
get_filename_component(ANGLE_ROOT "${ANGLE_ROOT}" ABSOLUTE)
get_filename_component(FILAMENT_ROOT "${FILAMENT_ROOT}" ABSOLUTE)

function(angle_gni_list out file variable)
  file(READ "${file}" text)
  string(FIND "${text}" "${variable}" pos)
  if(pos EQUAL -1)
    message(FATAL_ERROR "${variable} not found in ${file}")
  endif()
  string(SUBSTRING "${text}" ${pos} -1 rest)
  string(FIND "${rest}" "[" open)
  string(FIND "${rest}" "]" close)
  if(open EQUAL -1 OR close EQUAL -1 OR close LESS open)
    message(FATAL_ERROR "${variable} in ${file} is not a simple source list")
  endif()
  math(EXPR body_pos "${open} + 1")
  math(EXPR body_len "${close} - ${open} - 1")
  string(SUBSTRING "${rest}" ${body_pos} ${body_len} body)
  string(REPLACE "
" ";" lines "${body}")
  set(result)
  foreach(line IN LISTS lines)
    if(line MATCHES "^[ 	]*\"([^\"]+)\"")
      list(APPEND result "${CMAKE_MATCH_1}")
    endif()
  endforeach()
  set(${out} ${result} PARENT_SCOPE)
endfunction()

function(angle_existing_compilables out)
  set(result)
  foreach(item IN LISTS ARGN)
    if(item MATCHES "\.(c|cc|cpp)$")
      if(NOT EXISTS "${ANGLE_ROOT}/${item}")
        message(FATAL_ERROR "ANGLE source missing: ${item}")
      endif()
      list(APPEND result "${ANGLE_ROOT}/${item}")
    endif()
  endforeach()
  set(${out} ${result} PARENT_SCOPE)
endfunction()

angle_gni_list(common_list "${ANGLE_ROOT}/src/libGLESv2.gni" libangle_common_sources)
angle_gni_list(xxhash_list "${ANGLE_ROOT}/src/libGLESv2.gni" xxhash_sources)
angle_gni_list(preprocessor_list "${ANGLE_ROOT}/src/compiler.gni" angle_preprocessor_sources)
angle_gni_list(translator_list "${ANGLE_ROOT}/src/compiler.gni" angle_translator_sources)
angle_gni_list(essl_symbols_list "${ANGLE_ROOT}/src/compiler.gni" angle_translator_essl_symbol_table_sources)
angle_gni_list(glsl_base_list "${ANGLE_ROOT}/src/compiler.gni" angle_translator_glsl_base_sources)
angle_gni_list(glsl_text_list "${ANGLE_ROOT}/src/compiler.gni" angle_translator_glsl_sources)
angle_gni_list(vulkan_base_list "${ANGLE_ROOT}/src/compiler.gni" angle_translator_glsl_and_vulkan_base_sources)
angle_gni_list(spirv_list "${ANGLE_ROOT}/src/compiler.gni" angle_translator_lib_spirv_sources)

if(WIN32)
  list(APPEND common_list src/common/system_utils_win.cpp src/common/system_utils_win32.cpp)
elseif(APPLE)
  list(APPEND common_list src/common/apple_platform_utils.mm src/common/system_utils_apple.cpp src/common/system_utils_posix.cpp src/common/system_utils_mac.cpp)
else()
  list(APPEND common_list src/common/system_utils_linux.cpp src/common/system_utils_posix.cpp)
endif()
list(APPEND common_list src/common/backtrace_utils_noop.cpp src/common/angle_version_info.cpp
  src/common/spirv/angle_spirv_utils.cpp src/common/spirv/spirv_instruction_builder_autogen.cpp
  src/common/CompiledShaderState.cpp)

angle_existing_compilables(common_sources ${common_list})
angle_existing_compilables(xxhash_sources ${xxhash_list})
angle_existing_compilables(preprocessor_sources ${preprocessor_list})
angle_existing_compilables(translator_sources ${translator_list})
angle_existing_compilables(essl_symbols_sources ${essl_symbols_list})
angle_existing_compilables(glsl_base_sources ${glsl_base_list})
angle_existing_compilables(glsl_text_sources ${glsl_text_list})
angle_existing_compilables(vulkan_base_sources ${vulkan_base_list})
angle_existing_compilables(spirv_sources ${spirv_list})

set(generated ${CMAKE_BINARY_DIR}/generated)
file(MAKE_DIRECTORY "${generated}")
string(MD5 program_version "${ANGLE_ROOT} translator-only")
string(SUBSTRING "${ANGLE_COMMIT}" 0 12 angle_short_commit)
if(NOT angle_short_commit)
  set(angle_short_commit "unknown hash")
endif()
file(WRITE "${generated}/ANGLEShaderProgramVersion.h" "#define ANGLE_PROGRAM_VERSION \"${program_version}\"\n#define ANGLE_PROGRAM_VERSION_HASH_SIZE 16\n")
file(WRITE "${generated}/angle_commit.h" "#define ANGLE_COMMIT_HASH \"${angle_short_commit}\"\n#define ANGLE_COMMIT_HASH_SIZE 12\n#define ANGLE_COMMIT_DATE \"${ANGLE_COMMIT_DATE}\"\n#define ANGLE_COMMIT_POSITION 0\n")

add_library(angle_translator STATIC
  ${common_sources}
  ${xxhash_sources}
  ${preprocessor_sources}
  ${translator_sources}
  ${essl_symbols_sources}
  ${glsl_base_sources}
  ${glsl_text_sources}
  ${vulkan_base_sources}
  ${spirv_sources})
set_target_properties(angle_translator PROPERTIES PREFIX "")

target_include_directories(angle_translator PUBLIC
  "${ANGLE_ROOT}/include"
  "${ANGLE_ROOT}/src"
  "${ANGLE_ROOT}/src/common/base"
  "${ANGLE_ROOT}/src/common/third_party/xxhash/src"
  "${FILAMENT_ROOT}/third_party/spirv-headers/include"
  "${FILAMENT_ROOT}/third_party/spirv-tools/include"
  "${generated}")
target_compile_definitions(angle_translator PUBLIC
  ANGLE_STANDALONE_BUILD
  ANGLE_ENABLE_VULKAN
  ANGLE_ENABLE_GLSL
  ANGLE_STATIC=1
  ANGLE_EXPORT=
  GL_GLES_PROTOTYPES=0
  EGL_EGL_PROTOTYPES=0)
if(WIN32)
  target_compile_definitions(angle_translator PUBLIC ANGLE_IS_WIN NOMINMAX _CRT_SECURE_NO_WARNINGS)
  target_link_libraries(angle_translator PUBLIC synchronization)
endif()
