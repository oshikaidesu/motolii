#!/usr/bin/env bash
# Unified mechanical architecture gate for Motolii:
#   - Boundary & invariant guards (ast-grep, path_check, invariant_police, FFI/Filament/readback limits)
#   - Diff-scoped function complexity ratchet + structural health telemetry (tools/arch_stats.py)
#   - Duplication % (jscpd) & Dart static analysis
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

QUICK=0
if [[ "${1:-}" == "--quick" ]]; then
  QUICK=1
fi

echo "=== [1/5] ast-grep architectural rules (app/ + engine/) ==="
(cd app && ast-grep scan)
(cd engine && ast-grep scan)

echo "=== [2/5] path_check + invariant_police ==="
python3 .githooks/path_check.py --all
python3 tools/invariant_police.py --ratchet

echo "=== [3/5] Boundary invariants, diff-fn complexity & architecture telemetry ==="
python3 tools/arch_stats.py --gate

if [[ "$QUICK" -eq 0 ]]; then
  echo "=== [4/5] jscpd duplication check (engine/stage + engine/entry + app/lib/bridge) ==="
  npx --yes jscpd --silent --threshold 1.0 --min-lines 15 --min-tokens 80 \
    --ignore "**/third_party/**,**/deps/**,**/out/**,**/*_test.cpp,**/motolii_bindings.dart" \
    engine/stage engine/entry app/lib/bridge

  echo "=== [5/5] dart analyze lib ==="
  (cd app && dart analyze lib)
else
  echo "=== [4-5/5] skipped (--quick) ==="
fi

echo "GATE PASS"
