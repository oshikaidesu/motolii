#!/bin/zsh
# engine/deps/filament.sh: Filament 1.77.2 built from source WITH its WebGPU (Dawn) backend, plus filament_dawn_compute.patch
# (compute; a shorter wait; the device lent out and Texture::Builder::import filled in, for stage/canvas/canvas.h).
# The prebuilt SDK in third_party/filament has no WebGPU backend; this builds a second Filament beside it and
# leaves that one alone. First build: about 5 minutes on an M4 (4 min 55 s from a fresh clone, 10/27; Dawn is most of it).
# Called by build.sh (the build); by hand only to build Filament alone:   ./deps/filament.sh
set -e
cd "$(dirname "$0")/.."
ENGINE_OUT="$PWD/out"
source tools/build_lock.sh; build_lock "$@"   # (the machine's one build lock, taken here: tools/build_lock.sh)
GPU="$PWD/gpu"   # (gpu/CMakeLists.txt: what of ours Filament's own build builds, MOTOLII_PROBE_DIR below)
SRC="$PWD/third_party/filament_src"
P="$PWD/deps/patches"   # (what Motolii changes in Filament, its glslang and its Tint: deps/patches/<library>/)
if [ ! -d "$SRC" ]; then
    git clone --depth 1 --branch v1.77.2 https://github.com/google/filament.git "$SRC"
    (cd "$SRC" && git apply --ignore-whitespace "$P/filament/filament_dawn_compute.patch" && git apply --ignore-whitespace "$P/glslang/glslang_hlsl.patch")   # (glslang_hlsl: its HLSL front end built in, AviUtl2's shaders: community/aviutl/aviutl.cpp)
fi
# (Filament's WebGPU viewport turned to WebGPU's top-left origin, as its own scissor() does: upstream's TODO in
#  beginRenderPass, still there on main 10/27. Put on a tree made before it too, once)
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_viewport.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_viewport.patch"; })
# (a depth-only pass keeps a material's fragment stage: without it a shadow is its whole quad, whatever it cuts away)
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_depth_fragment.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_depth_fragment.patch"; })
# (View::pick reads RG32Uint into RGBA32Uint; copy directly instead of failing through WebGPUBlitter's float shader)
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_pick.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_pick.patch"; })
(cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/tint/tint_msl_let.patch" 2>/dev/null || git apply --ignore-whitespace "$P/tint/tint_msl_let.patch"; })   # (a first open of a 立体 took 76 s in Apple's compiler, on one shader, for a `const`)
# (dawn.node, CMakeLists.txt: Dawn's DEPS fetch these only under its dawn_node condition, so they come here, at its pins)
for dep in gpuweb node-addon-api node-api-headers; do
    D="$SRC/third_party/dawn/third_party/$dep"
    [ -d "$D" ] && continue
    PYTHON=""
    for py in python3 python; do
        candidate="$(command -v "$py" 2>/dev/null || true)"
        [ -n "$candidate" ] || continue
        if "$candidate" -c 'import sys; raise SystemExit(sys.version_info[0] < 3)' >/dev/null 2>&1; then
            PYTHON="$candidate"
            break
        fi
    done
    [ -n "$PYTHON" ] || { echo "deps/filament.sh: python is required to read Dawn's DEPS" >&2; exit 1; }
    DEPS_PATH="$SRC/third_party/dawn/DEPS"
    if [[ $OSTYPE == (msys|cygwin)* ]] && command -v cygpath >/dev/null 2>&1; then
        DEPS_PATH="$(cygpath -m "$DEPS_PATH")"
    fi
    pin="$("$PYTHON" - "$DEPS_PATH" "third_party/$dep" <<'PY'
import ast
import sys

deps_path, wanted = sys.argv[1], sys.argv[2]
tree = ast.parse(open(deps_path, encoding="utf-8").read(), deps_path)
vars_map = {}
deps_node = None
for node in tree.body:
    if not isinstance(node, ast.Assign):
        continue
    names = {t.id for t in node.targets if isinstance(t, ast.Name)}
    if "vars" in names and isinstance(node.value, ast.Dict):
        for key, value in zip(node.value.keys, node.value.values):
            if isinstance(key, ast.Constant) and isinstance(key.value, str):
                try:
                    vars_map[key.value] = ast.literal_eval(value)
                except (ValueError, SyntaxError):
                    pass
    if "deps" in names:
        deps_node = node.value
if not isinstance(deps_node, ast.Dict):
    raise SystemExit("no deps dict in " + deps_path)
entry = None
for key, value in zip(deps_node.keys, deps_node.values):
    if isinstance(key, ast.Constant) and key.value == wanted:
        entry = ast.literal_eval(value)
        break
if not isinstance(entry, dict) or not isinstance(entry.get("url"), str):
    raise SystemExit("no pin for " + wanted + " in " + deps_path)
url = entry["url"]
for name, value in vars_map.items():
    url = url.replace("{" + name + "}", str(value))
if "{" in url or "@" not in url:
    raise SystemExit("unresolved pin for " + wanted + ": " + url)
repo, rev = url.rsplit("@", 1)
print(repo)
print(rev)
PY
)"
    repo=""
    rev=""
    {
        IFS= read -r repo
        IFS= read -r rev
    } <<< "$pin"
    [ -n "$repo" ] && [ -n "$rev" ] || { echo "deps/filament.sh: no pin for $dep in Dawn's DEPS" >&2; exit 1; }
    { git init -q "$D" && git -C "$D" fetch -q --depth 1 "$repo" "$rev" && git -C "$D" checkout -q FETCH_HEAD; } || { rm -rf "$D"; exit 1; }
done
WINDOWS=()
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    # (Dawn on D3D12 and the DXGI handles the live frames and videos are shared by: stage/live_shared_windows.cpp)
    (cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/filament_webgpu_windows.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/filament_webgpu_windows.patch"; })
    # (Enable Dawn D3D12 DXC shader compiler via external Windows SDK dxil.dll + dxcompiler.dll so SM 6.x shaders never fall back to FXC E_FAIL)
    (cd "$SRC" && { git apply --ignore-whitespace --reverse --check "$P/filament/dawn_external_dxc.patch" 2>/dev/null || git apply --ignore-whitespace "$P/filament/dawn_external_dxc.patch"; })
    # Filament builds on Windows with MSVC alone, and refuses MSYS2's environment; the runtime DLL, as the engine's.
    # (Dawn loads d3dcompiler_47.dll from System32 as fallback; dxil.dll + dxcompiler.dll are loaded from the app/module dir.)
    WINDOWS=(-DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl -DUSE_STATIC_CRT=OFF -DDAWN_FORCE_SYSTEM_COMPONENT_LOAD=ON -DMOTOLII_DAWN_EXTERNAL_DXC=ON)
    GPU=$(cygpath -m "$GPU")
    unset MSYSTEM
fi
mkdir -p "$SRC/out/wgpu"
cd "$SRC/out/wgpu"
NEED_CMAKE=0
if [ ! -f build.ninja ]; then
    NEED_CMAKE=1
elif [[ $OSTYPE == (msys|cygwin)* ]] && ! grep -q "MOTOLII_DAWN_EXTERNAL_DXC.*=ON" CMakeCache.txt 2>/dev/null; then
    NEED_CMAKE=1
fi
[ "$NEED_CMAKE" = "1" ] && cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -DFILAMENT_SUPPORTS_WEBGPU=ON -DFILAMENT_SKIP_SAMPLES=ON \
    -DFILAMENT_BUILD_TESTING=OFF -DCMAKE_INSTALL_PREFIX=../wgpu_install -DMOTOLII_PROBE_DIR="$GPU" $WINDOWS ../..
ninja matc
ninja motolii_interop > /dev/null
ninja install > /dev/null   # (the headers and libraries the renderer builds against: ../wgpu_install, CMAKE_INSTALL_PREFIX above)
if [[ $OSTYPE == (msys|cygwin)* ]]; then
    # Stage Windows SDK dxil.dll + dxcompiler.dll into engine/out for Dawn D3D12 DXC (SM 6.x).
    mkdir -p "$ENGINE_OUT"
    SDK_BIN=""
    SDK_ROOTS=("/c/Program Files (x86)/Windows Kits/10")
    if [ -n "${WindowsSdkDir:-}" ]; then
        SDK_ROOTS=("$(cygpath -u "$WindowsSdkDir")" "${SDK_ROOTS[@]}")
    fi
    for sdk_root in "${SDK_ROOTS[@]}"; do
        for cand in "${sdk_root%/}/bin/"*/x64(N); do
            [ -f "$cand/dxcompiler.dll" ] && [ -f "$cand/dxil.dll" ] && SDK_BIN="$cand"
        done
        [ -n "$SDK_BIN" ] && break
    done
    if [ -z "$SDK_BIN" ]; then
        echo "error: Windows SDK dxil.dll / dxcompiler.dll not found (required for Dawn D3D12 DXC)" >&2
        exit 1
    fi
    cp -f "$SDK_BIN/dxil.dll" "$SDK_BIN/dxcompiler.dll" "$ENGINE_OUT/"
fi
