#!/bin/zsh
# opentime (Pixar / Academy Software Foundation OpenTimelineIO, Apache-2.0):
# dependency-free C++ RationalTime / TimeRange / TimeTransform time core.
# Fetched once (sparse checkout of src/opentime + LICENSE.txt) into third_party/opentime
# and compiled directly as a STATIC CMake target in engine/CMakeLists.txt.
#   ./deps/opentime.sh
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"
L=$PWD/third_party/opentime
if [ ! -f "$L/src/opentime/rationalTime.cpp" ]; then
    rm -rf "$L"
    mkdir -p "$L"
    git init -q "$L"
    git -C "$L" -c core.hooksPath=/dev/null remote add origin https://github.com/AcademySoftwareFoundation/OpenTimelineIO.git
    git -C "$L" config core.sparseCheckout true
    printf "src/opentime/\nLICENSE.txt\n" > "$L/.git/info/sparse-checkout"
    git -C "$L" -c core.hooksPath=/dev/null fetch -q --depth 1 origin v0.17.0
    git -C "$L" checkout -q FETCH_HEAD
fi
