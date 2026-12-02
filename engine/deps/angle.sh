#!/bin/zsh
# Google ANGLE (BSD-3-Clause): genuine OpenGL ES 2.0/3.0 (WebGL 1/2) on Metal
# with EGL_ANGLE_iosurface_client_buffer zero-copy sharing to Google Dawn.
# Fetched once into third_party/angle/ (include/, libEGL.dylib, libGLESv2.dylib).
#   ./deps/angle.sh
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"

TAG=chromium-7151_rev1
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64)  name=angle-macos-arm64.tar.gz; SHA=fea89ee72ebb3426ef8fd5ec90db463f9b06beb74ea858a1091bcef5a2e99b73 ;;
    Darwin-x86_64) name=angle-macos-x64.tar.gz;   SHA= ;;
    *) echo "angle: no prebuilt release is pinned for $(uname -s) $(uname -m) yet"; exit 1 ;;
esac

OUT=$PWD/third_party/angle
[ -f "$OUT/libEGL.dylib" ] && [ -f "$OUT/libGLESv2.dylib" ] && exit 0
[ -n "$SHA" ] || { echo "angle ($name): no SHA-256 is pinned for this platform yet"; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
URL="https://github.com/kivy/angle-builder/releases/download/$TAG/$name"
curl -fSL --retry 3 "$URL" -o "$tmp/$name"
got=$(shasum -a 256 "$tmp/$name" | awk '{print $1}')
if [ "$got" != "$SHA" ]; then
    echo "angle: SHA-256 mismatch (expected $SHA, got $got)" >&2
    exit 1
fi
mkdir -p "$OUT"
tar -xzf "$tmp/$name" -C "$OUT"
if [ "$(uname -s)" = "Darwin" ]; then
    install_name_tool -id "@rpath/libEGL.dylib" "$OUT/libEGL.dylib"
    install_name_tool -id "@rpath/libGLESv2.dylib" "$OUT/libGLESv2.dylib"
    codesign -f -s - "$OUT/libEGL.dylib" "$OUT/libGLESv2.dylib"
fi
echo "angle: installed $TAG into $OUT"
