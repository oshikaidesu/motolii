#!/bin/zsh
# Skia (chrome/m149) built with Graphite on Motolii's shared Dawn headers plus
# pathops, official modules/svg (SkSVGDOM), and macOS CoreText font host.
# Out comes third_party/skia_src/out/graphite_dawn/{libskia.a,libpathops.a,libsvg.a,libskshaper.a,libskresources.a}.
#   ./deps/skia.sh
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"   # (the machine's one build lock, taken here: tools/build_lock.sh)
K=$PWD/third_party/skia_src
DAWN_INC=$PWD/third_party/filament_src/third_party/dawn/include
DAWN_GEN=$PWD/third_party/filament_src/out/wgpu/third_party/dawn/gen/include
[ -d $K ] || { mkdir -p $K && git init -q $K && git -C $K -c core.hooksPath=/dev/null fetch -q --depth 1 https://skia.googlesource.com/skia 9bb16a741cdbcbde46a0d4caf8ac73f4d07a89e2 && git -C $K checkout -q FETCH_HEAD; }   # (chrome/m149 as it stood when fetched)
# On Windows: Windows' Python is python, and gn is told so; Skia is compiled by clang-cl for the runtime DLL, as the engine
# is; its objects are .obj and its library skia.lib, which is copied to the Mac's name.
PYTHON=python3 GN=() WINDOWS= O=o A=ar MAC_FONT=true
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    PYTHON=python GN=(--script-executable=$(python -c 'import sys;print(sys.executable)' | tr '\\' '/')) O=obj A=$AR MAC_FONT=false
    WINDOWS=" clang_win=\"$(cygpath -ms "${$(command -v clang-cl):h:h}")\" extra_cflags=[\"/MD\"]"
    DAWN_INC=$(cygpath -m "$DAWN_INC")
    DAWN_GEN=$(cygpath -m "$DAWN_GEN")
fi
[ -x $K/bin/gn ] || (cd $K && $PYTHON bin/fetch-gn > /dev/null)
# SVG pulls in libexpat; Skia's DEPS pin it outside the main shallow Skia checkout.
EXPAT=$K/third_party/externals/expat
[ -f $EXPAT/expat/lib/xmlparse.c ] || { mkdir -p $EXPAT && git init -q $EXPAT && git -C $EXPAT -c core.hooksPath=/dev/null fetch -q --depth 1 https://chromium.googlesource.com/external/github.com/libexpat/libexpat.git 6154446fccefbf3ca644894f598969113b0c7bcd && git -C $EXPAT checkout -q FETCH_HEAD; }
# Wire Skia's Dawn target to reuse Motolii's existing Filament Dawn headers without rebuilding Dawn.
grep -q skia_external_dawn_include_dirs $K/third_party/dawn/args.gni || $PYTHON - "$K/third_party/dawn/args.gni" "$K/third_party/dawn/BUILD.gn" <<'PY'
import sys
args_p, build_p = sys.argv[1], sys.argv[2]
with open(args_p) as f: s = f.read()
s = s.replace("  dawn_enable_vulkan = is_linux || is_android\n}",
              "  dawn_enable_vulkan = is_linux || is_android\n  skia_external_dawn_include_dirs = []\n}")
with open(args_p, "w") as f: f.write(s)
with open(build_p) as f: b = f.read()
b = b.replace('config("dawn_api_config") {\n  if (!is_canvaskit) {',
              'config("dawn_api_config") {\n  if (skia_external_dawn_include_dirs != []) {\n    include_dirs = skia_external_dawn_include_dirs\n  } else if (!is_canvaskit) {')
b = b.replace('  libs += [ "$root_out_dir/$_dawn_lib_name" ]',
              '  if (skia_external_dawn_include_dirs == []) { libs += [ "$root_out_dir/$_dawn_lib_name" ] }')
b = b.replace('group("dawn") {\n  public_deps = [ ":dawn_cmake" ]',
              'group("dawn") {\n  if (skia_external_dawn_include_dirs == []) { public_deps = [ ":dawn_cmake" ] }')
with open(build_p, "w") as f: f.write(b)
PY
ARGS="is_official_build=true is_debug=false skia_enable_graphite=true skia_use_dawn=true dawn_enable_metal=$MAC_FONT skia_external_dawn_include_dirs=[\"$DAWN_INC\",\"$DAWN_GEN\"] skia_enable_ganesh=false skia_enable_pdf=false skia_enable_discrete_gpu=false skia_enable_skottie=false skia_enable_svg=true skia_enable_skshaper=true skia_use_dng_sdk=false skia_use_expat=true skia_use_system_expat=false skia_use_freetype=false skia_use_fontconfig=false skia_use_fonthost_mac=$MAC_FONT skia_use_gl=false skia_use_harfbuzz=false skia_use_icu=false skia_use_libjpeg_turbo_encode=false skia_use_libjpeg_turbo_decode=false skia_use_libpng_encode=false skia_use_libpng_decode=false skia_use_libwebp_encode=false skia_use_libwebp_decode=false skia_use_piex=false skia_use_xps=false skia_use_zlib=false skia_enable_spirv_validation=false skia_use_lua=false skia_use_wuffs=false skia_use_partition_alloc=false skia_use_perfetto=false skia_enable_fontmgr_empty=true$WINDOWS"
if [ ! -f $K/out/graphite_dawn/build.ninja ] || ! grep -q "skia_enable_svg = true" $K/out/graphite_dawn/args.gn 2>/dev/null; then
    (cd $K && bin/gn gen out/graphite_dawn $GN --args="$ARGS" > /dev/null)
fi
ninja -C $K/out/graphite_dawn skia pathops modules/svg:svg modules/skshaper:skshaper modules/skresources:skresources > /dev/null
[ -f $K/out/graphite_dawn/skia.lib ] && cp $K/out/graphite_dawn/skia.lib $K/out/graphite_dawn/libskia.a
[ -f $K/out/graphite_dawn/svg.lib ] && cp $K/out/graphite_dawn/svg.lib $K/out/graphite_dawn/libsvg.a
[ -f $K/out/graphite_dawn/skshaper.lib ] && cp $K/out/graphite_dawn/skshaper.lib $K/out/graphite_dawn/libskshaper.a
[ -f $K/out/graphite_dawn/skresources.lib ] && cp $K/out/graphite_dawn/skresources.lib $K/out/graphite_dawn/libskresources.a
[ -f $K/out/graphite_dawn/expat.lib ] && cp $K/out/graphite_dawn/expat.lib $K/out/graphite_dawn/libexpat.a
$A rcs $K/out/graphite_dawn/libpathops.a $K/out/graphite_dawn/obj/src/pathops/*.$O   # (its path ops, a part of its own: union, difference, intersection, xor; Cavalry's Boolean)
