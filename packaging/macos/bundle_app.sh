#!/bin/zsh
# Packages a self-contained macOS Motolii.app bundle:
# - Copies libmotolii.dylib, GStreamer plugins, LGPL ffmpeg/ffprobe, and all transitive non-system dylibs
# - Rewrites every install name & dependency load path to @loader_path/... into Contents/Frameworks
# - Bundles filament_webgpu materials/skyboxes, runtime JS shims, and shelves/ into Contents/Resources
# - Audits Mach-O load paths & GStreamer plugins, signs inside-out, and optionally notarizes
# Usage: packaging/macos/bundle_app.sh [source.app] [dest.app]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC_APP="${1:-$REPO_ROOT/app/build/macos/Build/Products/Release/Motolii.app}"
DST_APP="${2:-$REPO_ROOT/app/build/release/Motolii.app}"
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

if [ ! -d "$SRC_APP" ]; then
  echo "error: source app not found at $SRC_APP" >&2
  exit 1
fi

ENGINE_DYLIB="$REPO_ROOT/engine/out/libmotolii.dylib"
if [ ! -f "$ENGINE_DYLIB" ]; then
  echo "error: engine library not found at $ENGINE_DYLIB (run engine/build.sh lib first)" >&2
  exit 1
fi

echo "==> Creating self-contained bundle: $DST_APP"
rm -rf "$DST_APP"
mkdir -p "$(dirname "$DST_APP")"
ditto "$SRC_APP" "$DST_APP"

FRAMEWORKS="$DST_APP/Contents/Frameworks"
RESOURCES="$DST_APP/Contents/Resources"
mkdir -p "$FRAMEWORKS" "$RESOURCES/engine/out"

# 1. Stage native binaries before relocation (libmotolii, workers/addons, LGPL ffmpeg/ffprobe, GStreamer plugins)
cp -f "$ENGINE_DYLIB" "$FRAMEWORKS/libmotolii.dylib"
chmod 755 "$FRAMEWORKS/libmotolii.dylib"

AUX_BINS="$(manifest_lines workers macos)"
while IFS= read -r aux_bin; do
  [ -n "$aux_bin" ] || continue
  if [ -f "$REPO_ROOT/engine/out/$aux_bin" ]; then
    mkdir -p "$(dirname "$RESOURCES/engine/out/$aux_bin")"
    cp -f "$REPO_ROOT/engine/out/$aux_bin" "$RESOURCES/engine/out/$aux_bin"
    chmod 755 "$RESOURCES/engine/out/$aux_bin"
  elif [[ "$aux_bin" == modules/mod_*.dylib ]]; then
    echo "ERROR: Missing required dynamic module: $REPO_ROOT/engine/out/$aux_bin" >&2
    exit 1
  fi
done <<< "$AUX_BINS"

FFMPEG_BIN_DST="$RESOURCES/engine/third_party/ffmpeg_lgpl/bin"
for ff_bin in ffmpeg ffprobe; do
  if [ -f "$REPO_ROOT/engine/third_party/ffmpeg_lgpl/bin/$ff_bin" ]; then
    mkdir -p "$FFMPEG_BIN_DST"
    cp -f "$REPO_ROOT/engine/third_party/ffmpeg_lgpl/bin/$ff_bin" "$FFMPEG_BIN_DST/$ff_bin"
    chmod 755 "$FFMPEG_BIN_DST/$ff_bin"
  fi
done

GST_PLUGINS_SRC=""
for gst_cand in /opt/homebrew/lib/gstreamer-1.0 /usr/local/lib/gstreamer-1.0; do
  if [ -d "$gst_cand" ]; then
    GST_PLUGINS_SRC="$gst_cand"
    break
  fi
done
if [ -n "$GST_PLUGINS_SRC" ]; then
  mkdir -p "$RESOURCES/gstreamer-1.0"
  # Copy essential media plugins only (keeps bundle compact while supporting mp4/mov/mkv/ogg/wav/png/jpeg/midi)
  GST_PLUGINS="$(manifest_lines gst_plugins macos libgst .dylib)"
  while IFS= read -r plugin; do
    [ -n "$plugin" ] || continue
    if [ -f "$GST_PLUGINS_SRC/$plugin" ]; then
      cp -f "$GST_PLUGINS_SRC/$plugin" "$RESOURCES/gstreamer-1.0/$plugin"
      chmod 755 "$RESOURCES/gstreamer-1.0/$plugin"
    fi
  done <<< "$GST_PLUGINS"
fi

# 2. Transitively collect & rewrite non-system dependencies for libmotolii, ffmpeg/ffprobe, and GStreamer plugins
python3 - "$DST_APP" "$REPO_ROOT" "$GST_PLUGINS_SRC" "$MANIFEST" <<'PY'
import json
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

dst_app = Path(sys.argv[1])
repo_root = Path(sys.argv[2])
gst_plugins_src = Path(sys.argv[3]) if sys.argv[3] else None
manifest = json.loads(Path(sys.argv[4]).read_text(encoding="utf-8"))

frameworks = dst_app / "Contents/Frameworks"
resources = dst_app / "Contents/Resources"
lgpl_ffmpeg_lib = repo_root / "engine/third_party/ffmpeg_lgpl/lib"

search_dirs = [
    frameworks,
    repo_root / "engine/out",
    repo_root / "engine/third_party/angle",
    repo_root / "engine/third_party/onnxruntime/lib",
    lgpl_ffmpeg_lib,
    Path("/opt/homebrew/lib"),
    Path("/usr/local/lib"),
]

def is_system(dep: str) -> bool:
    return (
        dep.startswith("/System/")
        or dep.startswith("/usr/lib/")
        or dep.startswith("@executable_path/")
    )

def resolve_dep(dep: str, parent_dir: Path, dep_name: str) -> Path | None:
    # Prefer our LGPL FFmpeg build over any Homebrew GPL FFmpeg dylib of the same SONAME.
    lgpl_cand = lgpl_ffmpeg_lib / dep_name
    if lgpl_cand.exists():
        return lgpl_cand.resolve()

    if dep.startswith("@loader_path/"):
        rel = dep[len("@loader_path/"):]
        cand = parent_dir / rel
        if cand.exists():
            return cand.resolve()
    elif dep.startswith("@rpath/"):
        name = dep[len("@rpath/"):]
        for d in [parent_dir, *search_dirs]:
            cand = d / name
            if cand.exists():
                return cand.resolve()
        return None
    else:
        p = Path(dep)
        if p.exists():
            return p.resolve()

    for d in [parent_dir, *search_dirs]:
        cand = d / dep_name
        if cand.exists():
            return cand.resolve()
    return None

def list_deps(binary: Path, is_dylib: bool) -> list[str]:
    out = subprocess.check_output(["otool", "-L", str(binary)], text=True)
    deps: list[str] = []
    seen: set[str] = set()
    self_id = f"@loader_path/{binary.name}"
    for line in out.splitlines():
        if not line.startswith("\t"):
            continue
        dep = line.strip().split(" (", 1)[0]
        if is_dylib and dep == self_id:
            continue
        if dep not in seen:
            seen.add(dep)
            deps.append(dep)
    return deps

# Queue order ensures LGPL FFmpeg dylibs are staged before GStreamer's libgstlibav plugin.
queue: list[tuple[Path, Path, bool]] = [
    (frameworks / "libmotolii.dylib", repo_root / "engine/out", True),
]

engine_out_dst = resources / "engine/out"
for item in manifest["workers_and_addons"]["macos"]:
    cand = engine_out_dst / item["name"]
    if cand.exists():
        queue.append((cand, (repo_root / "engine/out" / item["name"]).parent, bool(item["is_dylib"])))

ffmpeg_bin_dir = resources / "engine/third_party/ffmpeg_lgpl/bin"
for ff_bin in ("ffmpeg", "ffprobe"):
    cand = ffmpeg_bin_dir / ff_bin
    if cand.exists():
        queue.append((cand, repo_root / "engine/third_party/ffmpeg_lgpl/bin", False))

gst_dst_dir = resources / "gstreamer-1.0"
if gst_dst_dir.is_dir():
    gst_orig_dir = gst_plugins_src if gst_plugins_src is not None else gst_dst_dir
    for plugin in sorted(gst_dst_dir.glob("*.dylib")):
        queue.append((plugin, gst_orig_dir, True))

macho_magics = {
    b"\xfe\xed\xfa\xce",
    b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
}

def is_macho(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    try:
        with path.open("rb") as fh:
            return fh.read(4) in macho_magics
    except OSError:
        return False

def strip_non_relative_rpaths(binary: Path) -> None:
    # Strip non-relative build-machine LC_RPATH entries while keeping @-relative and system paths.
    lc_out = subprocess.check_output(["otool", "-arch", "all", "-l", str(binary)], text=True)
    lines = lc_out.splitlines()
    rpaths: list[str] = []
    seen: set[str] = set()
    for idx, line in enumerate(lines):
        if "cmd LC_RPATH" in line:
            for sub in lines[idx + 1 : idx + 5]:
                s = sub.strip()
                if s.startswith("path "):
                    rp = s[5:].rsplit(" (offset ", 1)[0]
                    keep = rp.startswith("@") or rp.startswith("/System/") or rp.startswith("/usr/lib/")
                    if not keep and rp not in seen:
                        seen.add(rp)
                        rpaths.append(rp)
                    break
    if not rpaths:
        return
    # Keep u+w on modified binaries so Step 5 inside-out codesign can re-sign them.
    orig_mode = stat.S_IMODE(binary.stat().st_mode)
    if not (orig_mode & 0o200):
        os.chmod(binary, orig_mode | 0o200)
    for rp in rpaths:
        subprocess.run(["install_name_tool", "-delete_rpath", rp, str(binary)], check=True)

processed: set[Path] = set()

while queue:
    target, orig_dir, is_dylib = queue.pop(0)
    resolved_target = target.resolve()
    if resolved_target in processed:
        continue
    processed.add(resolved_target)
    os.chmod(target, 0o755)

    if is_dylib:
        subprocess.run(
            ["install_name_tool", "-id", f"@loader_path/{target.name}", str(target)],
            check=True,
        )

    rel_fw = os.path.relpath(frameworks, target.parent)
    loader_prefix = "@loader_path" if rel_fw == "." else f"@loader_path/{rel_fw}"

    for dep in list_deps(target, is_dylib):
        if is_system(dep):
            continue
        if dep.startswith("@loader_path/"):
            already_relocated = (target.parent / dep[len("@loader_path/"):]).resolve()
            if already_relocated.exists():
                continue

        dep_name = Path(dep).name if not dep.startswith("@") else dep.split("/")[-1]
        dst = frameworks / dep_name
        if not dst.exists():
            resolved = resolve_dep(dep, orig_dir, dep_name)
            if resolved is None:
                print(f"error: unresolved dependency {dep} of {target}", file=sys.stderr)
                sys.exit(1)
            shutil.copy2(resolved, dst)
            os.chmod(dst, 0o755)
            queue.append((dst, resolved.parent, True))

        new_dep = f"{loader_prefix}/{dep_name}"
        if dep != new_dep:
            subprocess.run(
                ["install_name_tool", "-change", dep, new_dep, str(target)],
                check=True,
            )

    strip_non_relative_rpaths(target)

# Also strip leaked LC_RPATHs (e.g. /usr/local/lib/.) from embedded Flutter/plugin frameworks.
for fw_bin in sorted(frameworks.rglob("*")):
    if is_macho(fw_bin) and fw_bin.resolve() not in processed:
        strip_non_relative_rpaths(fw_bin)

print(f"Bundled and rewritten {len(processed)} Mach-O binaries (Frameworks: {len(list(frameworks.glob('*.dylib')))} dylibs)")
PY

# 3. Bundle Filament materials, IBL/skybox rooms, tiny runtime JS libraries, and shelves/
echo "==> Copying filament_webgpu, IBL rooms, and shelves/ into Resources"
rm -rf "$RESOURCES/engine/out/filament_webgpu" "$RESOURCES/shelves"
mkdir -p "$RESOURCES/engine/out/filament_webgpu/out"
cp -f "$REPO_ROOT/engine/out/filament_webgpu"/*.filamat "$RESOURCES/engine/out/filament_webgpu/"
IBL_ROOMS="$(manifest_lines ibl_rooms)"
while IFS= read -r room_dir; do
  [ -n "$room_dir" ] || continue
  if [ -d "$REPO_ROOT/engine/out/$room_dir" ]; then
    rm -rf "$RESOURCES/engine/out/$room_dir"
    ditto "$REPO_ROOT/engine/out/$room_dir" "$RESOURCES/engine/out/$room_dir"
    chmod -R a+rX "$RESOURCES/engine/out/$room_dir"
    ln -sfn "../../$room_dir" "$RESOURCES/engine/out/filament_webgpu/out/$room_dir"
  fi
done <<< "$IBL_ROOMS"

RUNTIME_FILES="$(manifest_lines runtime_files)"
while IFS= read -r rel_file; do
  [ -n "$rel_file" ] || continue
  if [ -f "$REPO_ROOT/$rel_file" ]; then
    mkdir -p "$RESOURCES/$(dirname "$rel_file")"
    cp -f "$REPO_ROOT/$rel_file" "$RESOURCES/$rel_file"
  fi
done <<< "$RUNTIME_FILES"

RUNTIME_DIRS="$(manifest_lines runtime_dirs)"
while IFS= read -r rel_dir; do
  [ -n "$rel_dir" ] || continue
  if [ -d "$REPO_ROOT/$rel_dir" ]; then
    rm -rf "$RESOURCES/$rel_dir"
    mkdir -p "$RESOURCES/$(dirname "$rel_dir")"
    ditto "$REPO_ROOT/$rel_dir" "$RESOURCES/$rel_dir"
  fi
done <<< "$RUNTIME_DIRS"
mkdir -p "$RESOURCES/engine/community/aviutl/compat"
cp -f "$REPO_ROOT/engine/community/aviutl/"*.lua "$REPO_ROOT/engine/community/aviutl/"*.wgsl "$RESOURCES/engine/community/aviutl/"
cp -f "$REPO_ROOT/engine/community/aviutl/compat/"*.lua "$RESOURCES/engine/community/aviutl/compat/"
ditto "$REPO_ROOT/shelves" "$RESOURCES/shelves"

# 4. Verify zero Homebrew, /usr/local, or user-home paths remain across ALL bundled Mach-O binaries
echo "==> Auditing all bundled Mach-O load paths"
python3 - "$DST_APP" <<'PY'
import re
import subprocess
import sys
from pathlib import Path

dst_app = Path(sys.argv[1])
macho_magics = {
    b"\xfe\xed\xfa\xce",
    b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
}

def is_macho(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    try:
        with path.open("rb") as fh:
            return fh.read(4) in macho_magics
    except OSError:
        return False

scan_roots = [
    dst_app / "Contents/MacOS",
    dst_app / "Contents/Frameworks",
    dst_app / "Contents/Resources/engine/out",
    dst_app / "Contents/Resources/gstreamer-1.0",
    dst_app / "Contents/Resources/engine/third_party/ffmpeg_lgpl/bin",
]

leak_re = re.compile(r"(/opt/homebrew/|/usr/local/|/opt/local/|/Users/)")
leaks: list[str] = []
missing_relocated: list[str] = []
audited = 0

for root in scan_roots:
    if not root.exists():
        continue
    candidates = [root] if root.is_file() else sorted(root.rglob("*"))
    for path in candidates:
        if not is_macho(path):
            continue
        audited += 1
        out = subprocess.check_output(["otool", "-L", str(path)], text=True)
        rel_bin = path.relative_to(dst_app)
        for line in out.splitlines():
            if not line.startswith("\t"):
                continue
            dep = line.strip().split(" (", 1)[0]
            if leak_re.search(dep):
                leaks.append(f"  {rel_bin} -> {dep}")
            elif dep.startswith("@loader_path/"):
                target = (path.parent / dep[len("@loader_path/"):]).resolve()
                if not target.exists():
                    missing_relocated.append(f"  {rel_bin} -> {dep} (missing: {target})")
        lc_lines = subprocess.check_output(["otool", "-arch", "all", "-l", str(path)], text=True).splitlines()
        for idx, l in enumerate(lc_lines):
            if "cmd LC_RPATH" in l:
                for sub in lc_lines[idx + 1 : idx + 5]:
                    s = sub.strip()
                    if s.startswith("path "):
                        rp = s[5:].rsplit(" (offset ", 1)[0]
                        if leak_re.search(rp):
                            leaks.append(f"  {rel_bin} -> LC_RPATH {rp}")
                        break

if leaks:
    print("error: leaked non-relocatable load paths found:", file=sys.stderr)
    print("\n".join(leaks), file=sys.stderr)
    sys.exit(1)
if missing_relocated:
    print("error: broken @loader_path targets found:", file=sys.stderr)
    print("\n".join(missing_relocated), file=sys.stderr)
    sys.exit(1)

print(f"OK: audited {audited} Mach-O binaries, 0 leaked external paths.")
PY

# 5. Inside-out code signing (replaces deprecated --deep): sign nested Mach-O binaries and frameworks bottom-up, then the outer app
IDENTITY="${MOTOLII_CODESIGN_IDENTITY:--}"
ENTITLEMENTS="$REPO_ROOT/app/macos/Runner/Release.entitlements"
echo "==> Inside-out signing $DST_APP (identity: $IDENTITY)"
python3 - "$DST_APP" "$IDENTITY" "$ENTITLEMENTS" <<'PY'
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path

dst_app = Path(sys.argv[1])
identity = sys.argv[2]
entitlements = Path(sys.argv[3])

macho_magics = {
    b"\xfe\xed\xfa\xce",
    b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
}

def is_macho(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    try:
        with path.open("rb") as fh:
            return fh.read(4) in macho_magics
    except OSError:
        return False

def sign(target: Path, extra: list[str] | None = None) -> None:
    cmd = ["codesign", "--force", "--sign", identity]
    if identity != "-":
        cmd += ["--options", "runtime", "--timestamp"]
    if extra:
        cmd += extra
    cmd.append(str(target))
    subprocess.run(cmd, check=True)

contents = dst_app / "Contents"
main_exec_name = dst_app.stem
info_plist = contents / "Info.plist"
if info_plist.is_file():
    with info_plist.open("rb") as fh:
        main_exec_name = plistlib.load(fh).get("CFBundleExecutable", main_exec_name)
main_exec = (contents / "MacOS" / main_exec_name).resolve()

nested_bundles = sorted(
    [p for p in contents.rglob("*") if p.is_dir() and not p.is_symlink()
     and p.suffix in {".framework", ".xpc", ".app", ".appex"}],
    key=lambda p: len(p.parts),
    reverse=True,
)
bundle_main_execs: set[Path] = {main_exec}
for bundle in nested_bundles:
    if bundle.suffix == ".framework":
        cand = bundle / "Versions/Current" / bundle.stem
        if cand.exists():
            bundle_main_execs.add(cand.resolve())
        cand_flat = bundle / bundle.stem
        if cand_flat.exists():
            bundle_main_execs.add(cand_flat.resolve())
    else:
        plist = bundle / "Contents/Info.plist"
        if plist.is_file():
            with plist.open("rb") as fh:
                bexec = plistlib.load(fh).get("CFBundleExecutable")
            if bexec and (bundle / "Contents/MacOS" / bexec).exists():
                bundle_main_execs.add((bundle / "Contents/MacOS" / bexec).resolve())

machos = sorted(
    [p for p in contents.rglob("*") if is_macho(p) and p.resolve() not in bundle_main_execs],
    key=lambda p: len(p.parts),
    reverse=True,
)
# Hardened Runtime child executables do not inherit outer .app entitlements; apply least-privilege per worker.
worker_entitlement_specs = {
    "motolii_ae_worker": {"com.apple.security.cs.disable-library-validation": True},
    "motolii_mod2_worker": {"com.apple.security.cs.allow-unsigned-executable-memory": True},
}
with tempfile.TemporaryDirectory(prefix="motolii-ent-") as ent_tmp:
    ent_files: dict[str, Path] = {}
    for worker_name, spec in worker_entitlement_specs.items():
        ep = Path(ent_tmp) / f"{worker_name}.entitlements"
        with ep.open("wb") as fh:
            plistlib.dump(spec, fh)
        ent_files[worker_name] = ep

    for binary in machos:
        extra = (
            ["--entitlements", str(ent_files[binary.name])]
            if binary.name in ent_files
            else None
        )
        sign(binary, extra)
    for bundle in nested_bundles:
        sign(bundle)

    # Preserve hardened-runtime entitlements (allow-jit for LuaJIT, disable-library-validation for plugins).
    app_extra = ["--entitlements", str(entitlements)] if entitlements.is_file() else []
    sign(dst_app, app_extra)
print(f"OK: inside-out signed {len(machos)} Mach-O binaries, {len(nested_bundles)} nested bundles, and {dst_app.name}.")
PY

codesign --verify --deep --strict "$DST_APP"
echo "OK: codesign --verify --deep --strict passed."

# 6. Standalone GStreamer plugin smoke audit (zero Homebrew fallback; run before slow notarization upload)
GST_PLUGIN_DST="$RESOURCES/gstreamer-1.0"
if [ "${MOTOLII_SKIP_GST_AUDIT:-0}" != "1" ] && [ -d "$GST_PLUGIN_DST" ]; then
  GST_INSPECT="$(command -v gst-inspect-1.0 || true)"
  if [ -n "$GST_INSPECT" ]; then
    echo "==> Auditing bundled GStreamer plugins in $GST_PLUGIN_DST"
    FRAMEWORKS_ABS="$(cd "$FRAMEWORKS" && pwd)"
    GST_PLUGIN_DST_ABS="$(cd "$GST_PLUGIN_DST" && pwd)"
    GST_AUDIT_TMP="$(mktemp -d /tmp/motolii-gst-audit.XXXXXX)"
    TMP_REG="$GST_AUDIT_TMP/registry.bin"
    trap 'rm -rf "$GST_AUDIT_TMP"' EXIT
    AUDIT_ELEMENTS=()
    AUDIT_LINES="$(manifest_lines gstreamer_audit_elements)"
    while IFS= read -r elem; do
      [ -n "$elem" ] || continue
      AUDIT_ELEMENTS+=("$elem")
    done <<< "$AUDIT_LINES"
    MISSING_ELEMENTS=()
    for elem in "${AUDIT_ELEMENTS[@]}"; do
      # DYLD_LIBRARY_PATH + GST_REGISTRY_FORK=no keeps host gst-inspect-1.0 on the bundle's libgstreamer/GLib (avoids duplicate GType registration).
      OUT="$(env -i PATH=/usr/bin:/bin \
        DYLD_LIBRARY_PATH="$FRAMEWORKS_ABS" \
        GST_REGISTRY_FORK=no \
        GST_PLUGIN_PATH_1_0="$GST_PLUGIN_DST_ABS" \
        GST_PLUGIN_SYSTEM_PATH_1_0="$GST_PLUGIN_DST_ABS" \
        GST_REGISTRY_1_0="$TMP_REG" \
        "$GST_INSPECT" "$elem" 2>/dev/null || true)"
      if ! printf '%s\n' "$OUT" | grep -Fq "$GST_PLUGIN_DST_ABS/"; then
        MISSING_ELEMENTS+=("$elem")
      fi
    done
    rm -rf "$GST_AUDIT_TMP"
    trap - EXIT
    if [ "${#MISSING_ELEMENTS[@]}" -gt 0 ]; then
      echo "error: bundled GStreamer plugins failed smoke audit for elements: ${MISSING_ELEMENTS[*]}" >&2
      exit 1
    fi
    echo "OK: all ${#AUDIT_ELEMENTS[@]} critical GStreamer elements loaded strictly from $GST_PLUGIN_DST_ABS."
  else
    echo "note: gst-inspect-1.0 not found on build host; skipping standalone GStreamer smoke audit"
  fi
fi

# 7. Optional notarization and stapling when a Developer ID identity and notarytool profile are provided
if [ -n "${MOTOLII_NOTARY_PROFILE:-}" ]; then
  if [ "$IDENTITY" = "-" ]; then
    echo "warning: skipping notarization because MOTOLII_CODESIGN_IDENTITY is ad-hoc (-)" >&2
  else
    echo "==> Notarizing $DST_APP with profile $MOTOLII_NOTARY_PROFILE"
    NOTARY_TMP_DIR="$(mktemp -d /tmp/motolii-notary.XXXXXX)"
    NOTARY_ZIP="$NOTARY_TMP_DIR/$(basename "$DST_APP").zip"
    trap 'rm -rf "$NOTARY_TMP_DIR"' EXIT
    ditto -c -k --keepParent "$DST_APP" "$NOTARY_ZIP"
    xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$MOTOLII_NOTARY_PROFILE" --wait
    xcrun stapler staple "$DST_APP"
    rm -rf "$NOTARY_TMP_DIR"
    trap - EXIT
    echo "OK: notarized and stapled $DST_APP."
  fi
fi

echo "==> Done: $DST_APP ($(du -sh "$DST_APP" | awk '{print $1}'))"
