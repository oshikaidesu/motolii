#!/bin/zsh
# The build: out/libmotolii.dylib (what the app loads) and out/edit_wgpu (the same calls from a shell).
#   ./build.sh              the dependencies (deps/; first time Filament from source, about 5 minutes on an M4), the
#                           materials (materials/build.sh), then CMake (CMakeLists.txt), which compiles what changed
#   ./build.sh lib          the same, only the library; then restart the app (a native library cannot be hot reloaded)
#   ./build.sh edit         the same, only edit_wgpu and the library (skips C++ test targets)
#   ./build.sh test [name]      the same, then the C++ tests in parallel (optional module name or ctest -R filter)
#   ./build.sh sanitize [name]  ASan + UBSan build and C++ tests (optional ctest -R filter)
# On Windows: MSYS2's zsh inside the VS x64 developer prompt, with GStreamer's MSVC installer, vcpkg's x64-windows
# (sqlite3[session] luajit quickjs-ng gtest) and Corrosion said by GSTREAMER_1_0_ROOT_MSVC_X86_64, MOTOLII_LIBRARIES
# and MOTOLII_CORROSION (docs/archive/engine/WINDOWS.md):  set MSYS2_PATH_TYPE=inherit, then <msys64>\usr\bin\zsh engine/build.sh
set -e
cd "$(dirname "$0")"

# Fast no-op check for `lib` and `edit`: hashes (path, mtime_ns, size) of all engine sources and outputs so unchanged
# builds skip the build lock, CMake glob checks, Ninja, and Cargo in ~30 ms while catching any edit, add, delete, or checkout.
_build_sig() {
    python3 - "$1" <<'PY'
import hashlib, os, sys
mode = sys.argv[1]
h = hashlib.sha256()
roots = ['base', 'community', 'core', 'deps', 'document', 'entry', 'gpu', 'materials',
         'media', 'motion', 'preview', 'shelf', 'stage',
         'third_party/js/lottie', 'third_party/opentime/src/opentime',
         'third_party/stylo_src']
singles = ['CMakeLists.txt', 'build.sh', 'out/deps.stamp', 'out/cmake/build.ninja']
ext = '.dll' if sys.platform in ('win32', 'msys', 'cygwin') else '.dylib'
mods = [f'out/modules/mod_{m}{ext}' for m in ('aviutl', 'vision', 'media', 'render_filament')] if sys.platform == 'darwin' else []
outputs = [f'out/libmotolii{ext}'] + mods + (['out/edit_wgpu' + ('.exe' if ext == '.dll' else '')] if mode == 'edit' else [])
for p in singles + outputs:
    if not os.path.exists(p):
        sys.exit(1)
    st = os.stat(p)
    h.update(f'{p}\0{st.st_mtime_ns}\0{st.st_size}\n'.encode())
for root in roots:
    if not os.path.isdir(root):
        continue
    for dp, dns, fns in os.walk(root):
        dns[:] = sorted(d for d in dns if d not in ('target', '__pycache__', '.git', 'build', 'out'))
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            h.update(f'{p}\0{st.st_mtime_ns}\0{st.st_size}\n'.encode())
print(h.hexdigest())
PY
}

if [[ ( "$1" == "lib" || "$1" == "edit" ) && -z "$MOTOLII_FORCE_BUILD" && -z "$MOTOLII_BUILD_DRY" && -f "out/build.$1.sig" ]]; then
    _cur_sig=$(_build_sig "$1" 2>/dev/null) || _cur_sig=""
    if [[ -n "$_cur_sig" && "$_cur_sig" == "$(cat "out/build.$1.sig" 2>/dev/null)" ]]; then
        exit 0
    fi
fi

source tools/build_lock.sh; build_lock "$@"   # one build at a time on this machine
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    # What deps/ builds by hand is compiled for MSVC's runtime DLL, as Filament and the engine are.
    export CC=clang CXX=clang++ AR=llvm-ar CFLAGS=-fms-runtime-lib=dll MSYS=winsymlinks:nativestrict
    WINDOWS=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DGSTREAMER=$(cygpath -ms "$GSTREAMER_1_0_ROOT_MSVC_X86_64")
             -DLIBRARIES=$(cygpath -m $MOTOLII_LIBRARIES) -DCorrosion_DIR=$(cygpath -m $MOTOLII_CORROSION)/lib/cmake/Corrosion)
fi

# Dependencies and materials: run when one of their scripts or sources is newer than the last run (out/deps.stamp).
# Each deps script fetches one library into third_party/ and builds it with its own build system.
mkdir -p out
if [ ! -f out/deps.stamp ] || [ -n "$(find build.sh deps materials -newer out/deps.stamp -print -quit)" ]; then
    ./deps/filament.sh
    THORVG=third_party/thorvg_src
    [ -f $THORVG/build_dawn/src/libthorvg-1.a ] || ./deps/thorvg.sh
    PKG_CONFIG_PATH=$THORVG/dawn_pc meson configure $THORVG/build_dawn -Dengines=cpu,wg -Dextra=lottie_exp   # meson falls back to the CPU engine alone when it reconfigures itself
    ninja -C $THORVG/build_dawn
    ./deps/libtess2.sh
    ./deps/opentime.sh
    ./deps/psd_sdk.sh
    ./deps/jolt.sh
    ./deps/curve_fit_nd.sh
    ./deps/ffmpeg.sh
    # The one dependency the rest can be built without (entry/calls_map.cpp). When it is fetched later, delete
    # out/cmake/CMakeCache.txt so that CMake links it.
    ./deps/onnxruntime.sh || echo "onnxruntime: not fetched; this build is without the shelf maps' image likeness" >&2
    ./deps/angle.sh || echo "angle: not fetched for this platform; native GLES/WebGL host disabled" >&2
    ./deps/iris.sh
    ./deps/midi_roll.sh
    [ -f third_party/skia_src/out/graphite_dawn/libpathops.a ] && [ -f third_party/skia_src/out/graphite_dawn/libsvg.a ] || ./deps/skia.sh
    ./deps/absent_motion.sh
    ./deps/stylo.sh
    ./deps/aexlo.sh
    ../app/acp_host/build.sh

    ./materials/build.sh
    touch out/deps.stamp
fi

# Pin the newer Homebrew ninja on macOS so older shims (e.g. conda/asdf ninja 1.10) do not trigger build-log resets.
NINJA_ARG=()
if [[ $OSTYPE == darwin* && -x /opt/homebrew/bin/ninja ]]; then
    NINJA_ARG=(-DCMAKE_MAKE_PROGRAM=/opt/homebrew/bin/ninja)
fi
# Only the first time (no build.ninja yet). After that cmake --build (ninja) re-runs CMake itself when a
# CMakeLists.txt is newer, and re-globs the CONFIGURE_DEPENDS headers, so configuring again here is redundant.
[ -f out/cmake/build.ninja ] || cmake -S . -B out/cmake -G Ninja -DCMAKE_EXPORT_COMPILE_COMMANDS=ON $NINJA_ARG $WINDOWS > /dev/null
# Windows looks for a DLL's own DLLs on PATH, not beside it: those not in GStreamer's folder go beside
# libmotolii.dll, a folder the runner puts on PATH with GStreamer's (app/windows/runner/main.cpp).
[[ $OSTYPE == (msys|cygwin)* ]] && cp -u third_party/onnxruntime/lib/*.dll(N) third_party/ffmpeg_lgpl/bin/*.dll(N) $MOTOLII_LIBRARIES/bin/*.dll(N) out/

JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 8)
case "$1" in
  lib)      EXTRA_TGT=()
            grep -q "^build motolii_modules: phony" out/cmake/build.ninja 2>/dev/null && EXTRA_TGT+=(motolii_modules)
            grep -q "^build motolii_workers: phony" out/cmake/build.ninja 2>/dev/null && EXTRA_TGT+=(motolii_workers)
            cmake --build out/cmake --target motolii "${EXTRA_TGT[@]}"
            _build_sig lib > out/build.lib.sig 2>/dev/null || true ;;
  edit)     EXTRA_TGT=()
            grep -q "^build motolii_modules: phony" out/cmake/build.ninja 2>/dev/null && EXTRA_TGT+=(motolii_modules)
            grep -q "^build motolii_workers: phony" out/cmake/build.ninja 2>/dev/null && EXTRA_TGT+=(motolii_workers)
            cmake --build out/cmake --target edit_wgpu "${EXTRA_TGT[@]}"
            _build_sig edit > out/build.edit.sig 2>/dev/null || true ;;
  test)     if [[ -n "$2" ]]; then
              target=""
              for cand in "$2" "${2}_test" "motolii_${2}_test" "motolii_community_${2}_test" "motolii_stage_${2}_test"; do
                if grep -q "^build ${cand}: phony" out/cmake/build.ninja 2>/dev/null; then
                  target="$cand"; break
                fi
              done
              if [[ -n "$target" ]]; then
                cmake --build out/cmake --target "$target" && "./out/${target}"
              else
                cmake --build out/cmake && ctest --test-dir out/cmake -j "$JOBS" --output-on-failure -R "$2"
              fi
            else
              cmake --build out/cmake && ctest --test-dir out/cmake -j "$JOBS" --output-on-failure
            fi ;;
  sanitize) cmake -S . -B out/cmake_san -G Ninja -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DMOTOLII_SANITIZE=ON $NINJA_ARG $WINDOWS > /dev/null
            SAN_FILTER=()
            if [[ -n "$2" ]]; then SAN_FILTER=(-R "$2"); fi
            cmake --build out/cmake_san && \
            ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1 \
              ctest --test-dir out/cmake_san -j "$JOBS" --output-on-failure "${SAN_FILTER[@]}" ;;
  *)        cmake --build out/cmake
            _build_sig lib > out/build.lib.sig 2>/dev/null || true
            _build_sig edit > out/build.edit.sig 2>/dev/null || true ;;
esac
build_unlock
