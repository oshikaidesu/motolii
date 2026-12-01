#!/bin/zsh
# ANGLE's shader translator alone (not EGL/GLES): pinned upstream, sparsely fetched, CMake-built for deps/angle/CMakeLists.txt.
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"   # (the machine's one build lock, taken here: tools/build_lock.sh)

# chromium/8194 branch head, 2026-11-29 (Sun Nov 29 08:28:05 2026).
ANGLE_COMMIT=07f9e37e36e071305869f9cc2585bc4b5ecb605e
ANGLE_COMMIT_DATE='2026-11-29 08:28:05 +0000'
SRC="$PWD/third_party/angle_src"
PATCHES="$PWD/deps/patches/angle"

if [ ! -d "$SRC/.git" ]; then
    mkdir -p "$SRC"
    git -C "$SRC" init -q
    git -C "$SRC" remote add origin https://chromium.googlesource.com/angle/angle
fi
git -C "$SRC" remote set-url origin https://chromium.googlesource.com/angle/angle
git -C "$SRC" config core.sparseCheckout true
git -C "$SRC" config core.sparseCheckoutCone false
cat > "$SRC/.git/info/sparse-checkout" <<SPARSE
/LICENSE
/BUILD.gn
/gni/angle.gni
/include/**
/src/compiler.gni
/src/libGLESv2.gni
/src/common/**
/src/compiler/**
SPARSE
if [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" != "$ANGLE_COMMIT" ]; then
    git -C "$SRC" fetch --depth 1 --filter=blob:none origin "$ANGLE_COMMIT"
    git -C "$SRC" checkout -q FETCH_HEAD
fi
git -C "$SRC" sparse-checkout reapply
if [ -d "$PATCHES" ]; then
    for patch in "$PATCHES"/*.patch(N); do
        (cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$patch" 2>/dev/null || git apply --ignore-whitespace "$patch"; })
    done
fi

FILAMENT="$PWD/third_party/filament_src"
BUILD="$SRC/out/translator"
mkdir -p "$BUILD"
WINDOWS=()
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    FILAMENT=$(cygpath -m "$FILAMENT")
fi
[ -f "$BUILD/build.ninja" ] || cmake -S deps/angle -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release -DANGLE_ROOT="$SRC" -DFILAMENT_ROOT="$FILAMENT" -DANGLE_COMMIT="$ANGLE_COMMIT" -DANGLE_COMMIT_DATE="$ANGLE_COMMIT_DATE" $WINDOWS
ninja -C "$BUILD" angle_translator
