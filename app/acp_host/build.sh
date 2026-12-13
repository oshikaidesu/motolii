#!/usr/bin/env bash
# Builds the official-SDK ACP sidecar host binary into engine/out/motolii_acp_host.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
EXT=""
TARGET_DIR="$ROOT/app/build/acp_host_target"
MANIFEST="$ROOT/app/acp_host/Cargo.toml"
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    EXT=".exe"
    if command -v cygpath >/dev/null 2>&1; then
      TARGET_DIR="$(cygpath -w "$TARGET_DIR")"
      MANIFEST="$(cygpath -w "$MANIFEST")"
    fi
    ;;
esac

mkdir -p "$ROOT/engine/out" "$ROOT/app/build/acp_host_target"
CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --manifest-path "$MANIFEST"
OUT="$ROOT/engine/out/motolii_acp_host${EXT}"
# Unlink before copying so macOS Apple Silicon never reuses a stale AMFI code-signature cache inode.
rm -f "$OUT"
cp "$ROOT/app/build/acp_host_target/release/motolii_acp_host${EXT}" "$OUT"
echo "Built $OUT"
