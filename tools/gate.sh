#!/usr/bin/env bash
# Unified mechanical architecture gate for Motolii (runs external OSS detectors
# + structural ratchet ceilings). Every parallel worker MUST pass this gate
# before finishing; never relax `tools/gate_baseline.json` or ast-grep baselines.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

QUICK=0
if [[ "${1:-}" == "--quick" ]]; then
  QUICK=1
fi

echo "=== [1/6] ast-grep architectural rules (app/ + engine/) ==="
(cd app && ast-grep scan)
(cd engine && ast-grep scan)

echo "=== [2/6] path_check + invariant_police ==="
python3 .githooks/path_check.py --all
python3 tools/invariant_police.py --ratchet

echo "=== [3/6] Structural ratchet (tools/gate_baseline.json) ==="
python3 - <<'PY'
import json, re, subprocess, sys
from pathlib import Path

base = json.loads(Path("tools/gate_baseline.json").read_text())
skip = {"third_party", "deps", "out", "build", ".git", "target", "node_modules", ".dart_tool", "shelves"}

def iter_code(root_dir, exts):
    for p in Path(root_dir).rglob("*"):
        if any(s in skip for s in p.parts) or not p.is_file():
            continue
        if p.suffix.lower() in exts:
            yield p

def count_nloc_text(text: str, single_quote_strings: bool = False) -> int:
    """Count non-blank, non-comment code lines so comment edits cannot game the ratchet."""
    nloc = 0
    in_block = False
    for line in text.splitlines():
        i, n = 0, len(line)
        has_code = False
        in_dq = False
        in_sq = False
        while i < n:
            ch = line[i]
            nxt = line[i + 1] if i + 1 < n else ""
            if in_block:
                if ch == "*" and nxt == "/":
                    in_block = False
                    i += 2
                else:
                    i += 1
                continue
            if in_dq:
                has_code = True
                if ch == "\\" and i + 1 < n:
                    i += 2
                elif ch == '"':
                    in_dq = False
                    i += 1
                else:
                    i += 1
                continue
            if in_sq:
                has_code = True
                if ch == "\\" and i + 1 < n:
                    i += 2
                elif ch == "'":
                    in_sq = False
                    i += 1
                else:
                    i += 1
                continue
            if ch == "/" and nxt == "/":
                break
            if ch == "/" and nxt == "*":
                in_block = True
                i += 2
                continue
            if ch == '"':
                has_code = True
                in_dq = True
                i += 1
                continue
            if single_quote_strings and ch == "'":
                has_code = True
                in_sq = True
                i += 1
                continue
            if not ch.isspace():
                has_code = True
            i += 1
        if has_code:
            nloc += 1
    return nloc

def file_nloc(p: Path) -> int:
    return count_nloc_text(p.read_text(errors="ignore"), p.suffix.lower() == ".dart")

cpp_prod = [
    p for p in iter_code("engine", {".cpp", ".cc", ".c", ".h", ".hpp", ".mm", ".rs"})
    if not p.name.endswith("_test.cpp") and not p.name.endswith("_test.cc")
]
bridge_files = list(iter_code("app/lib/bridge", {".dart"}))

engine_nloc = sum(file_nloc(p) for p in cpp_prod)
bridge_nloc = sum(file_nloc(p) for p in bridge_files)

fil_rx = re.compile(r'#include\s+[<"]filament/')
rb_rx = re.compile(r'readPixels\s*\(|wgpuBufferMapAsync\s*\(|MapAsync\s*\(|glReadPixels\s*\(|CVPixelBufferLockBaseAddress\s*\(')

fil_files = []
rb_files = []
for p in cpp_prod:
    txt = p.read_text(errors="ignore")
    if fil_rx.search(txt):
        fil_files.append(p.as_posix())
    if rb_rx.search(txt):
        rb_files.append(p.as_posix())

dylib_links = None
dylib = Path("engine/out/libmotolii.dylib")
if dylib.exists():
    try:
        out = subprocess.check_output(["otool", "-L", str(dylib)], text=True)
        dylib_links = max(0, len([l for l in out.splitlines()[1:] if l.strip()]) - 1)
    except Exception:
        dylib_links = None

# Check new/modified files against max_new_or_touched_file_nloc (ignore pre-existing >1000 NLOC files unless they grew).
diff_out = subprocess.check_output(["git", "status", "--porcelain"], text=True)
oversized = []
max_nloc = base["max_new_or_touched_file_nloc"]
for line in diff_out.splitlines():
    if len(line) < 4:
        continue
    st = line[:2]
    rel = line[3:].strip().split(" -> ")[-1]
    p = Path(rel)
    if not p.is_file() or p.suffix.lower() not in {".cpp", ".cc", ".c", ".h", ".hpp", ".mm", ".dart", ".rs"}:
        continue
    if p.name.endswith("_test.cpp") or p.name.endswith("_test.dart") or p.name == "motolii_bindings.dart":
        continue
    if any(s in skip for s in p.parts):
        continue
    cur_n = file_nloc(p)
    if cur_n > max_nloc:
        # Allow editing an existing >1000 NLOC file only if its code NLOC shrank or stayed <= HEAD.
        prev_n = None
        if "?" not in st:
            try:
                old = subprocess.check_output(["git", "show", f"HEAD:{rel}"], stderr=subprocess.DEVNULL).decode("utf-8", errors="ignore")
                prev_n = count_nloc_text(old, p.suffix.lower() == ".dart")
            except Exception:
                prev_n = None
        if prev_n is None or cur_n > prev_n:
            oversized.append((rel, prev_n or 0, cur_n))

metrics = {
    "filament_include_files": len(fil_files),
    "cpu_readback_files": len(rb_files),
    "engine_prod_nloc": engine_nloc,
    "bridge_nloc": bridge_nloc,
}
if dylib_links is not None:
    metrics["dylib_external_links"] = dylib_links

errors = []
for k, v in metrics.items():
    lim = base[k]
    status = "OK" if v <= lim else "FAIL"
    print(f"  [{status:4s}] {k:24s}: {v:7,d} / {lim:7,d} ceiling")
    if v > lim:
        errors.append(f"{k} exceeded ceiling ({v} > {lim})")

for rel, prev_n, cur_n in oversized:
    msg = f"File bloat: {rel} has {cur_n} NLOC (was {prev_n}, ceiling {max_nloc})"
    print(f"  [FAIL] {msg}")
    errors.append(msg)

# Anti-line-packing guard: reject newly added/modified non-string code lines > 120 chars
# or > 95 chars packing multiple statements (excluding shims, tests, and generated bindings).
packed_lines = []
def check_packed(rel, line_text):
    s = line_text.rstrip("\r\n")
    st = s.strip()
    if not st or st.startswith(("//", "/*", "*", "#include", "#pragma", "extern ")):
        return
    if '"' in st or "'" in st:
        return
    if len(s) > 120:
        packed_lines.append((rel, len(s), st[:90]))
    elif len(s) > 95 and "; " in st and not st.startswith("for (") and not st.startswith("for("):
        packed_lines.append((rel, len(s), st[:90]))

diff_txt = subprocess.check_output(["git", "diff", "HEAD", "-U0", "--"], text=True, errors="ignore")
cur_rel = ""
for dline in diff_txt.splitlines():
    if dline.startswith("+++ b/"):
        cur_rel = dline[6:]
    elif dline.startswith("+") and not dline.startswith("+++"):
        p = Path(cur_rel)
        if (p.suffix.lower() in {".cpp", ".cc", ".c", ".h", ".hpp", ".mm", ".dart", ".rs"}
                and not p.name.endswith(("_test.cpp", "_test.cc", "_test.dart"))
                and p.name not in {"motolii_bindings.dart", "render_module_shim.cpp"}
                and not any(sk in skip for sk in p.parts)):
            check_packed(cur_rel, dline[1:])

for rel, ln, snippet in packed_lines[:10]:
    msg = f"Line packing ({ln} chars): {rel}: {snippet}"
    print(f"  [FAIL] {msg}")
    errors.append(msg)

if errors:
    print("RATCHET FAILED:", "; ".join(errors), file=sys.stderr)
    sys.exit(1)
PY

echo "=== [4/6] lizard complexity check (changed/new code files) ==="
CHANGED_FILES=$(git status --porcelain | awk '{print $NF}' | grep -E '\.(cpp|cc|c|h|hpp|mm|dart)$' | grep -v '_test\.' | grep -v 'motolii_bindings\.dart' || true)
if [[ -n "$CHANGED_FILES" ]]; then
  EXISTING=()
  while IFS= read -r f; do
    [[ -f "$f" ]] && EXISTING+=("$f")
  done <<< "$CHANGED_FILES"
  if [[ ${#EXISTING[@]} -gt 0 ]]; then
    # Report warnings on changed files (strict failure on newly added files with CCN>40 or NLOC>250).
    NEW_FILES=$(git status --porcelain | awk '$1 == "??" || $1 == "A" {print $2}' | grep -E '\.(cpp|cc|c|h|hpp|mm|dart)$' | grep -v '_test\.' || true)
    if [[ -n "$NEW_FILES" ]]; then
      uvx lizard -C 40 -L 250 -w $NEW_FILES
    else
      echo "  (no new code files; reporting summary on touched files)"
      uvx lizard -C 40 -L 250 -w "${EXISTING[@]}" || true
    fi
  fi
else
  echo "  (no changed code files)"
fi

if [[ "$QUICK" -eq 0 ]]; then
  echo "=== [5/6] jscpd duplication check (engine/stage + engine/entry + app/lib/bridge) ==="
  npx --yes jscpd --silent --threshold 1.0 --min-lines 15 --min-tokens 80 \
    --ignore "**/third_party/**,**/deps/**,**/out/**,**/*_test.cpp,**/motolii_bindings.dart" \
    engine/stage engine/entry app/lib/bridge

  echo "=== [6/6] dart analyze lib ==="
  (cd app && dart analyze lib)
else
  echo "=== [5-6/6] skipped (--quick) ==="
fi

echo "GATE PASS"
