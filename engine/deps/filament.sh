#!/bin/zsh
# engine/deps/filament.sh: Filament 1.77.2 built from source WITH its WebGPU (Dawn) backend, plus filament_dawn_compute.patch
# (compute; a shorter wait; the device lent out and Texture::Builder::import filled in, for stage/canvas/canvas.h).
# The prebuilt SDK in third_party/filament has no WebGPU backend; this builds a second Filament beside it and
# leaves that one alone. First build: about 5 minutes on an M4 (4 min 55 s from a fresh clone, 10/27; Dawn is most of it).
# Called by build.sh (the build); by hand only to build Filament alone:   ./deps/filament.sh
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"   # (the machine's one build lock, taken here: tools/build_lock.sh)
GPU="$PWD/gpu"   # (gpu/CMakeLists.txt: what of ours Filament's own build builds, MOTOLII_PROBE_DIR below)
SRC="$PWD/third_party/filament_src"
P="$PWD/deps/patches"   # (what Motolii changes in Filament, its glslang and its Tint: deps/patches/<library>/)
[ -d "$SRC" ] || git clone --depth 1 --branch v1.77.2 https://github.com/google/filament.git "$SRC"
# (the two patches put on a fresh tree, and again on a tree made with older copies of them: the tree goes back to
#  v1.77.2 first, its build in out/ kept. Their checksum in $SRC/.motolii_patches says which copies the tree has;
#  a tree made before that file is put back once)
SUM=$(cat "$P/filament/filament_dawn_compute.patch" "$P/glslang/glslang_hlsl.patch" | { shasum 2>/dev/null || sha256sum; } | cut -c1-16)
if [ "$(cat "$SRC/.motolii_patches" 2>/dev/null)" != "$SUM" ]; then
    (cd "$SRC" && git checkout -q -f v1.77.2 && git clean -fdq && git apply --ignore-whitespace "$P/filament/filament_dawn_compute.patch" && git apply --ignore-whitespace "$P/glslang/glslang_hlsl.patch")   # (glslang_hlsl: its HLSL front end built in, AviUtl2's shaders: community/aviutl/aviutl.cpp)
    echo "$SUM" > "$SRC/.motolii_patches"
fi
# (Filament's WebGPU viewport turned to WebGPU's top-left origin, as its own scissor() does: upstream's TODO in
#  beginRenderPass, still there on main 10/27. Put on a tree made before it too, once)
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_viewport.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_viewport.patch"; })
# (a depth-only pass keeps a material's fragment stage: without it a shadow is its whole quad, whatever it cuts away)
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_depth_fragment.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_depth_fragment.patch"; })
# (View::pick reads RG32Uint into RGBA32Uint; copy directly instead of failing through WebGPUBlitter's float shader)
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_pick.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_pick.patch"; })
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/tint/tint_msl_let.patch" 2>/dev/null || git apply --ignore-whitespace "$P/tint/tint_msl_let.patch"; })   # (a first open of a 立体 took 76 s in Apple's compiler, on one shader, for a `const`)
WINDOWS=()
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    # (Dawn on D3D12 and the DXGI handles the live frames and videos are shared by: stage/live_shared_windows.cpp)
    (cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_windows.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_windows.patch"; })
    # Filament builds on Windows with MSVC alone, and refuses MSYS2's environment; the runtime DLL, as the engine's.
    # (Dawn loads d3dcompiler_47.dll from System32: the engine is a DLL the app copies about, out/live/)
    WINDOWS=(-DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl -DUSE_STATIC_CRT=OFF -DDAWN_FORCE_SYSTEM_COMPONENT_LOAD=ON)
    GPU=$(cygpath -m "$GPU")
    unset MSYSTEM
fi
mkdir -p "$SRC/out/wgpu"
cd "$SRC/out/wgpu"
[ -f build.ninja ] || cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -DFILAMENT_SUPPORTS_WEBGPU=ON -DFILAMENT_SKIP_SAMPLES=ON \
    -DFILAMENT_BUILD_TESTING=OFF -DCMAKE_INSTALL_PREFIX=../wgpu_install -DMOTOLII_PROBE_DIR="$GPU" $WINDOWS ../..
ninja matc
ninja install > /dev/null   # (the headers and libraries the renderer builds against: ../wgpu_install, CMAKE_INSTALL_PREFIX above)
