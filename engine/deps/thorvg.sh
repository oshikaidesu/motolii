#!/bin/zsh
# ThorVG's WebGPU engine on the Dawn that Filament's WebGPU backend is built with (deps/filament.sh first).
# ThorVG: its official source at the commit of its main we use, fetched once into third_party/thorvg_src, with deps/patches/thorvg/: thorvg_z.patch
# (a 3D layer's third number kept and said: LottieAnimation::pose, for motion/lottie_motion.h; nothing drawn changes) and
# thorvg_over.patch (a texture target of type 2 is drawn over, not replaced: the desk's marks on its picture, stage/live.h) and
# thorvg_matte_clip.patch (an alpha matte of one opaque shape is a clipper, as ThorVG makes a single mask one) and
# thorvg_texture.patch (Picture::load of a texture already on the device, read as it is: a thing's effects in any order,
# ThorVG's taking the picture the step before made, stage_steps) and thorvg_ttc.patch (a collection's first face) and
# thorvg_otf_guard.patch (a real number in a CFF dictionary is stepped over, and a letter that points outside the file stops, not the program), and built
# against Dawn's webgpu.h: its build asks pkg-config for `wgpu_native`, and is given a file of that name that points at Dawn.
#   ./deps/thorvg.sh            builds ThorVG (once) and the probe, runs it
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"   # (the machine's one build lock, taken here: tools/build_lock.sh)
F=$PWD/third_party/filament_src
T=$PWD/third_party/thorvg_src
ARCH=arm64 LINK=(-framework Cocoa -framework Metal -framework QuartzCore -framework IOSurface -framework IOKit -framework CoreVideo)
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    ARCH=x86_64 LINK=($CFLAGS -DTVG_STATIC -ld3d12 -ld3d11 -ldxgi -ldxguid -lonecore_apiset -luser32 -lgdi32 -lole32)   # (Dawn's D3D12; ThorVG static, not a DLL's import)
    export CC=clang-cl CXX=clang-cl   # (ThorVG's C++17 has designated initializers, which cl takes only as C++20)
fi
[ -d $T ] || { git init -q $T && git -C $T -c core.hooksPath=/dev/null fetch -q --depth 1 https://github.com/thorvg/thorvg 920324543b0377d14f34ebcd561f27590ddb55de && git -C $T checkout -q FETCH_HEAD; }
git -C $T diff --quiet && git -C $T apply --ignore-whitespace $PWD/deps/patches/thorvg/thorvg_z.patch $PWD/deps/patches/thorvg/thorvg_wg_upload.patch $PWD/deps/patches/thorvg/thorvg_length.patch $PWD/deps/patches/thorvg/thorvg_over.patch $PWD/deps/patches/thorvg/thorvg_matte_clip.patch $PWD/deps/patches/thorvg/thorvg_texture.patch $PWD/deps/patches/thorvg/thorvg_ttc.patch $PWD/deps/patches/thorvg/thorvg_otf_guard.patch $PWD/deps/patches/thorvg/thorvg_wg_bounds_empty.patch
mkdir -p $T/dawn_pc
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    F_PC=$(cygpath -m "$F")
    # Native Windows meson hands Windows paths (D:/...) in PKG_CONFIG_PATH,
    # which MSYS2's POSIX /usr/bin/pkg-config splits on ':'. Prefer a native
    # Windows pkg-config (e.g. from GStreamer MSVC) when available.
    if [[ -z "${PKG_CONFIG:-}" && -n "${GSTREAMER_1_0_ROOT_MSVC_X86_64:-}" && -f "$GSTREAMER_1_0_ROOT_MSVC_X86_64/bin/pkg-config.exe" ]]; then
        export PKG_CONFIG=$(cygpath -w "$GSTREAMER_1_0_ROOT_MSVC_X86_64/bin/pkg-config.exe")
    fi
else
    F_PC=$F
fi
cat > $T/dawn_pc/wgpu_native.pc <<PC
Name: wgpu_native
Description: Dawn (from Filament's WebGPU build), under wgpu-native's name
Version: 0.0.0
Cflags: -I$F_PC/third_party/dawn/include -I$F_PC/out/wgpu/third_party/dawn/gen/include
Libs: -L$F_PC/out/wgpu_install/lib/$ARCH -lwebgpu_dawn
PC
[ -f $T/build_dawn/build.ninja ] || PKG_CONFIG_PATH=$T/dawn_pc meson setup $T/build_dawn $T -Dengines=cpu,wg -Dloaders=svg,lottie,ttf,otf,png,jpg -Dextra=lottie_exp \
    -Dthreads=true -Dstatic=true -Ddefault_library=static -Dbuildtype=release
PKG_CONFIG_PATH=$T/dawn_pc meson configure $T/build_dawn -Dengines=cpu,wg -Dloaders=svg,lottie,ttf,otf,png,jpg -Dextra=lottie_exp   # (a source whose options changed makes meson set itself up again with ThorVG's own defaults: the CPU engine alone)
ninja -C $T/build_dawn
clang++ -std=c++20 -O2 -I $T/inc -I $F/third_party/dawn/include -I $F/out/wgpu/third_party/dawn/gen/include gpu/thorvg_on_dawn.cpp \
    $T/build_dawn/src/libthorvg-1.a -L $F/out/wgpu_install/lib/$ARCH -lwebgpu_dawn $LINK -o out/thorvg_on_dawn
if [[ $OSTYPE == (msys|cygwin)* && -n "$CI" ]]; then
    ./out/thorvg_on_dawn || echo "thorvg_on_dawn: skipped on headless Windows CI"
else
    ./out/thorvg_on_dawn
fi
