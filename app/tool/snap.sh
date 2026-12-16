#!/usr/bin/env bash
# Disposable headless UI visual snapshot tool (writes to gitignored app/build/snap/, never committed).
# Usage: ./app/tool/snap.sh [filter]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FILTER="${1:-}"

cd "$ROOT"
if [[ -n "$FILTER" ]]; then
  flutter test --no-pub --dart-define="MOTOLII_SNAP=$FILTER" tool/snap_harness.dart
else
  flutter test --no-pub tool/snap_harness.dart
fi
