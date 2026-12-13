#!/usr/bin/env bash
# Packages a self-contained Linux release directory for Motolii (engine, assets, GStreamer plugins, RPATHs, and ldd audit).
# Usage: packaging/linux/bundle_linux.sh [source_bundle_dir] [dest_dir]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ARCH="${MOTOLII_LINUX_ARCH:-x64}"
SRC_DIR="${1:-$REPO_ROOT/app/build/linux/$ARCH/release/bundle}"
DST_DIR="${2:-$REPO_ROOT/dist/motolii-linux}"
MANIFEST="$REPO_ROOT/packaging/bundle_manifest.json"

if [ ! -f "$MANIFEST" ]; then
  echo "error: bundle manifest not found at $MANIFEST" >&2
  exit 1
fi

manifest_lines() {
  python3 - "$MANIFEST" "$@" <<'PY'
import json
import sys
from pathlib import Path

m = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
key = sys.argv[2]
if key == "gst_plugins":
    os_name, prefix, suffix = sys.argv[3], sys.argv[4], sys.argv[5]
    items = [f"{prefix}{s}{suffix}" for s in m["gstreamer_plugins"]["common"] + m["gstreamer_plugins"][os_name]]
elif key == "workers":
    items = [x["name"] if isinstance(x, dict) else x for x in m["workers_and_addons"][sys.argv[3]]]
else:
    items = m[key]
for item in items:
    print(item)
PY
}

if [ ! -d "$SRC_DIR" ]; then
  echo "error: Flutter Linux release bundle not found at $SRC_DIR" >&2
  exit 1
fi

ENGINE_OUT="$REPO_ROOT/engine/out"
ENGINE_SO="$ENGINE_OUT/libmotolii.so"
if [ ! -f "$ENGINE_SO" ]; then
  echo "error: engine library not found at $ENGINE_SO (run engine/build.sh lib first)" >&2
  exit 1
fi

echo "==> Creating self-contained Linux bundle: $DST_DIR"
rm -rf "$DST_DIR"
mkdir -p "$DST_DIR/lib" "$DST_DIR/engine/out/filament_webgpu"
cp -a "$SRC_DIR/." "$DST_DIR/"

# 1. Stage libmotolii.so beside the Flutter binary so shelf_folders.cpp resolves adjacent engine/ and shelves/.
cp -f "$ENGINE_SO" "$DST_DIR/libmotolii.so"
chmod 755 "$DST_DIR/libmotolii.so"

shopt -s nullglob
for extra_so in "$ENGINE_OUT"/*.so "$ENGINE_OUT"/*.so.*; do
  [ "$(basename "$extra_so")" = "libmotolii.so" ] && continue
  cp -a "$extra_so" "$DST_DIR/lib/"
done

AUX_BINS="$(manifest_lines workers linux)"
while IFS= read -r bin_name; do
  [ -n "$bin_name" ] || continue
  if [ -f "$ENGINE_OUT/$bin_name" ]; then
    cp -f "$ENGINE_OUT/$bin_name" "$DST_DIR/engine/out/$bin_name"
    chmod 755 "$DST_DIR/engine/out/$bin_name"
  fi
done <<< "$AUX_BINS"

# 2. Bundle Filament materials, IBL rooms, LGPL ffmpeg/ffprobe, runtime JS/data assets, AviUtl scripts, and shelves/
FILAMATS=("$ENGINE_OUT"/filament_webgpu/*.filamat)
if [ "${#FILAMATS[@]}" -eq 0 ]; then
  echo "error: expected compiled .filamat materials in $ENGINE_OUT/filament_webgpu/" >&2
  exit 1
fi
cp -f "${FILAMATS[@]}" "$DST_DIR/engine/out/filament_webgpu/"

IBL_ROOMS="$(manifest_lines ibl_rooms)"
while IFS= read -r room; do
  [ -n "$room" ] || continue
  if [ -d "$ENGINE_OUT/$room" ]; then
    cp -a "$ENGINE_OUT/$room" "$DST_DIR/engine/out/$room"
  fi
done <<< "$IBL_ROOMS"

FFMPEG_BIN_SRC="$REPO_ROOT/engine/third_party/ffmpeg_lgpl/bin"
FFMPEG_BIN_DST="$DST_DIR/engine/third_party/ffmpeg_lgpl/bin"
for ff_bin in ffmpeg ffprobe; do
  if [ -f "$FFMPEG_BIN_SRC/$ff_bin" ]; then
    mkdir -p "$FFMPEG_BIN_DST"
    cp -f "$FFMPEG_BIN_SRC/$ff_bin" "$FFMPEG_BIN_DST/$ff_bin"
    chmod 755 "$FFMPEG_BIN_DST/$ff_bin"
  fi
done
FFMPEG_LIB_SRC="$REPO_ROOT/engine/third_party/ffmpeg_lgpl/lib"
if [ -d "$FFMPEG_LIB_SRC" ]; then
  for ff_so in "$FFMPEG_LIB_SRC"/*.so "$FFMPEG_LIB_SRC"/*.so.*; do
    cp -a "$ff_so" "$DST_DIR/lib/"
  done
fi
ONNX_LIB_SRC="$REPO_ROOT/engine/third_party/onnxruntime/lib"
if [ -d "$ONNX_LIB_SRC" ]; then
  for onnx_so in "$ONNX_LIB_SRC"/*.so*; do
    cp -a "$onnx_so" "$DST_DIR/lib/"
  done
fi

RUNTIME_FILES="$(manifest_lines runtime_files)"
while IFS= read -r rel_file; do
  [ -n "$rel_file" ] || continue
  if [ -f "$REPO_ROOT/$rel_file" ]; then
    mkdir -p "$DST_DIR/$(dirname "$rel_file")"
    cp -f "$REPO_ROOT/$rel_file" "$DST_DIR/$rel_file"
  fi
done <<< "$RUNTIME_FILES"

RUNTIME_DIRS="$(manifest_lines runtime_dirs)"
while IFS= read -r rel_dir; do
  [ -n "$rel_dir" ] || continue
  if [ -d "$REPO_ROOT/$rel_dir" ]; then
    mkdir -p "$DST_DIR/$(dirname "$rel_dir")"
    cp -a "$REPO_ROOT/$rel_dir" "$DST_DIR/$rel_dir"
  fi
done <<< "$RUNTIME_DIRS"

if [ ! -d "$REPO_ROOT/shelves" ] || [ -z "$(ls -A "$REPO_ROOT/shelves")" ]; then
  echo "error: expected non-empty shelves/ directory at $REPO_ROOT/shelves" >&2
  exit 1
fi
cp -a "$REPO_ROOT/shelves" "$DST_DIR/shelves"

AVIUTL_SRC="$REPO_ROOT/engine/community/aviutl"
AVIUTL_DST="$DST_DIR/engine/community/aviutl"
mkdir -p "$AVIUTL_DST/compat"
AVIUTL_CORE=("$AVIUTL_SRC"/*.lua "$AVIUTL_SRC"/*.wgsl)
AVIUTL_COMPAT=("$AVIUTL_SRC"/compat/*.lua)
if [ "${#AVIUTL_CORE[@]}" -eq 0 ]; then
  echo "error: expected AviUtl .lua/.wgsl core assets in $AVIUTL_SRC/" >&2
  exit 1
fi
if [ "${#AVIUTL_COMPAT[@]}" -eq 0 ]; then
  echo "error: expected AviUtl compat .lua assets in $AVIUTL_SRC/compat/" >&2
  exit 1
fi
cp -f "${AVIUTL_CORE[@]}" "$AVIUTL_DST/"
cp -f "${AVIUTL_COMPAT[@]}" "$AVIUTL_DST/compat/"

# 3. Bundle required GStreamer .so plugins
GST_PLUGINS_SRC=""
if command -v pkg-config >/dev/null 2>&1; then
  GST_PLUGINS_SRC="$(pkg-config --variable=pluginsdir gstreamer-1.0 2>/dev/null || true)"
fi
if [ -z "$GST_PLUGINS_SRC" ] || [ ! -d "$GST_PLUGINS_SRC" ]; then
  for gst_cand in \
    /usr/lib/x86_64-linux-gnu/gstreamer-1.0 \
    /usr/lib/aarch64-linux-gnu/gstreamer-1.0 \
    /usr/lib64/gstreamer-1.0 \
    /usr/lib/gstreamer-1.0; do
    if [ -d "$gst_cand" ]; then
      GST_PLUGINS_SRC="$gst_cand"
      break
    fi
  done
fi

GST_PLUGIN_DST="$DST_DIR/gstreamer-1.0"
if [ -n "$GST_PLUGINS_SRC" ] && [ -d "$GST_PLUGINS_SRC" ]; then
  mkdir -p "$GST_PLUGIN_DST"
  GST_PLUGINS="$(manifest_lines gst_plugins linux libgst .so)"
  while IFS= read -r plugin; do
    [ -n "$plugin" ] || continue
    if [ -f "$GST_PLUGINS_SRC/$plugin" ]; then
      cp -fL "$GST_PLUGINS_SRC/$plugin" "$GST_PLUGIN_DST/$plugin"
      chmod 755 "$GST_PLUGIN_DST/$plugin"
    fi
  done <<< "$GST_PLUGINS"
fi

# 4. Rewrite RPATHs to $ORIGIN / $ORIGIN/lib when patchelf is installed
if command -v patchelf >/dev/null 2>&1; then
  echo "==> Patching ELF RPATHs via patchelf"
  patchelf --set-rpath '$ORIGIN:$ORIGIN/lib' "$DST_DIR/libmotolii.so"
  while IFS= read -r bin_name; do
    [ -n "$bin_name" ] || continue
    if [ -f "$DST_DIR/engine/out/$bin_name" ]; then
      patchelf --set-rpath '$ORIGIN:$ORIGIN/../..:$ORIGIN/../../lib' "$DST_DIR/engine/out/$bin_name"
    fi
  done <<< "$AUX_BINS"
  for ff_bin in ffmpeg ffprobe; do
    if [ -f "$FFMPEG_BIN_DST/$ff_bin" ]; then
      patchelf --set-rpath '$ORIGIN:$ORIGIN/../../../../lib' "$FFMPEG_BIN_DST/$ff_bin"
    fi
  done
  for gst_so in "$GST_PLUGIN_DST"/*.so; do
    patchelf --set-rpath '$ORIGIN:$ORIGIN/..:$ORIGIN/../lib' "$gst_so"
  done
  # DT_RUNPATH is non-transitive on Linux; set $ORIGIN on bundled libs so direct ./motolii launch resolves siblings.
  for lib_so in "$DST_DIR/lib"/*.so*; do
    [ -L "$lib_so" ] && continue
    [ -f "$lib_so" ] || continue
    chmod u+w "$lib_so"
    patchelf --set-rpath '$ORIGIN' "$lib_so"
  done
else
  echo "note: patchelf not found; motolii.sh will supply LD_LIBRARY_PATH at launch"
fi
shopt -u nullglob

# 5. Create standalone launcher pinning GStreamer plugin paths inside the bundle
cat >"$DST_DIR/motolii.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
export GST_PLUGIN_PATH_1_0="$DIR/gstreamer-1.0"
export GST_PLUGIN_SYSTEM_PATH_1_0="$DIR/gstreamer-1.0"
export GST_REGISTRY_FORK=no
export LD_LIBRARY_PATH="$DIR:$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$DIR/motolii" "$@"
SH
chmod 755 "$DST_DIR/motolii.sh"

# 6. Audit dynamic library resolution via ldd
if command -v ldd >/dev/null 2>&1; then
  echo "==> Auditing ELF shared library dependencies via ldd"
  AUDIT_TARGETS=("$DST_DIR/libmotolii.so")
  [ -f "$DST_DIR/engine/out/motolii_ae_worker" ] && AUDIT_TARGETS+=("$DST_DIR/engine/out/motolii_ae_worker")
  [ -f "$DST_DIR/engine/out/motolii_acp_host" ] && AUDIT_TARGETS+=("$DST_DIR/engine/out/motolii_acp_host")
  MISSING_LIBS=""
  for target in "${AUDIT_TARGETS[@]}"; do
    LDD_OUT="$(LD_LIBRARY_PATH="$DST_DIR:$DST_DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$target" 2>&1 || true)"
    NOT_FOUND="$(printf '%s\n' "$LDD_OUT" | grep 'not found' || true)"
    if [ -n "$NOT_FOUND" ]; then
      MISSING_LIBS="${MISSING_LIBS}  $(basename "$target"):\n${NOT_FOUND}\n"
    fi
  done
  if [ -n "$MISSING_LIBS" ]; then
    printf 'error: missing shared libraries reported by ldd:\n%b' "$MISSING_LIBS" >&2
    exit 1
  fi
  echo "OK: audited ${#AUDIT_TARGETS[@]} ELF binaries, 0 missing shared libraries."
else
  echo "error: ldd not found; cannot audit ELF shared library dependencies" >&2
  exit 1
fi

echo "==> Done: $DST_DIR ($(du -sh "$DST_DIR" | awk '{print $1}'))"
