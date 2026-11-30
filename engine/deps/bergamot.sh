#!/bin/zsh
# Bergamot Translator (Mozilla / Firefox Translations, MPL-2.0): offline neural machine
# translation CLI used by Inspector card guides (GuideTranslator). Built into a standalone
# executable `out/bergamot` so libmotolii stays light and macOS/Windows share one path.
#   ./deps/bergamot.sh
set -e
cd "$(dirname "$0")/.."
source tools/build_lock.sh; build_lock "$@"
B=$PWD/third_party/bergamot
OUT=$PWD/out/bergamot
WINDOWS=()
if [[ $OSTYPE == (msys|cygwin)* ]]; then
  OUT=$PWD/out/bergamot.exe
  WINDOWS=(-DUSE_MKL=OFF)
fi
if [ ! -d "$B" ]; then
  git clone --depth 1 --recurse-submodules --shallow-submodules https://github.com/browsermt/bergamot-translator.git "$B"
fi
for P in "$PWD/deps/patches/bergamot/marian_clang17_vla.patch" \
         "$PWD/deps/patches/bergamot/marian_zlib_macos.patch"; do
  (cd "$B/3rd_party/marian-dev" && { git apply --ignore-whitespace --reverse --check "$P" 2>/dev/null || git apply --ignore-whitespace "$P"; })
done
if [ ! -f "$OUT" ]; then
  cmake -S "$B" -B "$B/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCOMPILE_TESTS=OFF -DCOMPILE_UNIT_TESTS=OFF -DCOMPILE_CUDA=OFF \
    -DUSE_SENTENCEPIECE=ON -DUSE_MKL=OFF -DUSE_STATIC_LIBS=ON \
    -DSSPLIT_COMPILE_LIBRARY_ONLY=ON $WINDOWS
  cmake --build "$B/build" --target bergamot -j 4
  mkdir -p "$PWD/out"
  if [ -f "$B/build/app/bergamot.exe" ]; then
    cp "$B/build/app/bergamot.exe" "$OUT"
  else
    cp "$B/build/app/bergamot" "$OUT"
  fi
fi
