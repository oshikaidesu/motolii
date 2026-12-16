#!/usr/bin/env python3
"""Motolii architecture health statistics & diff-scoped quality gate.

Replaces raw total line-count caps (which suffer from Goodhart's Law) with:
  1. Hard boundary invariants (Filament includes, CPU readbacks, dylib links, FFI surface).
  2. Diff-scoped function complexity ratchet (via lizard: blocks newly bloated functions
     and any CCN/NLOC regression on already-complex touched functions, without blocking
     legitimate small fixes or clean modular additions).
  3. Non-blocking structural telemetry: Glue Ratio, Shelf/Core Ratio, file size P50/P90/P99,
     cross-module include fan-out, and 30-day churn x size Hotspots Top 5.
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import os
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

SKIP_DIRS = {
    "third_party",
    "deps",
    "out",
    "build",
    ".git",
    "target",
    "node_modules",
    ".dart_tool",
    "shelves",
}
CODE_EXTS = {".cpp", ".cc", ".c", ".h", ".hpp", ".mm", ".dart", ".rs"}
ENGINE_EXTS = {".cpp", ".cc", ".c", ".h", ".hpp", ".mm", ".rs"}
SHELF_EXTS = {".js", ".wgsl", ".glsl", ".lua", ".css", ".anm2", ".tra2"}


def count_nloc_text(text: str, single_quote_strings: bool = False) -> int:
    """Count non-blank, non-comment code lines (safe for Rust lifetimes `'a`)."""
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
    return count_nloc_text(
        p.read_text(errors="ignore"), p.suffix.lower() in {".dart", ".js"}
    )


def iter_files(root_dir: str, exts: set[str], skip_shelves: bool = True):
    root = Path(root_dir)
    if not root.exists():
        return
    skip = SKIP_DIRS if skip_shelves else (SKIP_DIRS - {"shelves"})
    for dp, dns, fns in os.walk(root):
        dns[:] = [d for d in dns if d not in skip and not d.startswith(".")]
        for f in fns:
            p = Path(dp) / f
            if p.suffix.lower() in exts:
                yield p


def is_prod_code(p: Path) -> bool:
    if p.suffix.lower() not in CODE_EXTS:
        return False
    if p.name.endswith(("_test.cpp", "_test.cc", "_test.dart")):
        return False
    if p.name in {"motolii_bindings.dart", "render_module_shim.cpp"}:
        return False
    if any(s in SKIP_DIRS for s in p.parts):
        return False
    return True


def percentile(sorted_vals: list[int], q: float) -> int:
    if not sorted_vals:
        return 0
    idx = min(len(sorted_vals) - 1, max(0, int(round((len(sorted_vals) - 1) * q))))
    return sorted_vals[idx]


def count_ffi_exports() -> int:
    h = Path("engine/entry/motolii.h")
    if not h.is_file():
        return 0
    clean = re.sub(r"//.*?$|/\*.*?\*/", "", h.read_text(errors="ignore"), flags=re.S | re.M)
    return len(set(re.findall(r"\b(motolii_[a-zA-Z0-9_]+)\s*\(", clean)))


def parse_diff_hunks() -> tuple[dict[str, set[int]], list[tuple[str, int, str]]]:
    """Return ({rel_path: changed_new_lines}, packed_line_violations) against HEAD."""
    diff_txt = subprocess.check_output(
        ["git", "diff", "HEAD", "-U0", "--"], text=True, errors="ignore"
    )
    touched_lines: dict[str, set[int]] = {}
    packed: list[tuple[str, int, str]] = []
    cur_rel = ""
    cur_line = 0
    hunk_rx = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")

    def check_packed(rel: str, line_text: str):
        s = line_text.rstrip("\r\n")
        st = s.strip()
        if not st or st.startswith(("//", "/*", "*", "#include", "#pragma", "extern ")):
            return
        if '"' in st or "'" in st:
            return
        if len(s) > 120:
            packed.append((rel, len(s), st[:90]))
        elif (
            len(s) > 95
            and "; " in st
            and not st.startswith(("for (", "for("))
        ):
            packed.append((rel, len(s), st[:90]))

    for dline in diff_txt.splitlines():
        if dline.startswith("+++ b/"):
            cur_rel = dline[6:]
            cur_line = 0
        elif dline.startswith("@@"):
            m = hunk_rx.match(dline)
            if m and cur_rel and is_prod_code(Path(cur_rel)):
                start = int(m.group(1))
                count = int(m.group(2)) if m.group(2) is not None else 1
                cur_line = start
                if count == 0:
                    touched_lines.setdefault(cur_rel, set()).add(max(1, start))
        elif dline.startswith("+") and not dline.startswith("+++"):
            if cur_rel:
                p = Path(cur_rel)
                if is_prod_code(p):
                    touched_lines.setdefault(cur_rel, set()).add(cur_line)
                    check_packed(cur_rel, dline[1:])
            cur_line += 1

    # Include untracked new production code files (all lines touched).
    status_out = subprocess.check_output(["git", "status", "--porcelain"], text=True)
    for line in status_out.splitlines():
        if line.startswith("?? "):
            rel = line[3:].strip()
            p = Path(rel)
            if p.is_file() and is_prod_code(p):
                n = sum(1 for _ in p.open("rb"))
                touched_lines[rel] = set(range(1, n + 1))

    return touched_lines, packed


def run_lizard_csv(paths: list[str]) -> dict[str, list[dict]]:
    if not paths:
        return {}
    cmd = ["uvx", "lizard", "--csv", *paths]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    by_file: dict[str, list[dict]] = {}
    reader = csv.reader(io.StringIO(proc.stdout))
    for row in reader:
        if len(row) < 11:
            continue
        try:
            nloc = int(row[0])
            ccn = int(row[1])
            start = int(row[9])
            end = int(row[10])
        except ValueError:
            continue
        file_path = row[6]
        fn_name = row[7]
        by_file.setdefault(file_path, []).append(
            {"name": fn_name, "nloc": nloc, "ccn": ccn, "start": start, "end": end}
        )
    return by_file


def check_diff_complexity(
    touched_lines: dict[str, set[int]], max_ccn: int, max_nloc: int
) -> tuple[list[str], list[str]]:
    """Fail only when a touched function crosses ceiling or worsens an already-over ceiling."""
    lizard_exts = {".cpp", ".cc", ".c", ".h", ".hpp", ".mm", ".dart"}
    target_files = [
        rel
        for rel in sorted(touched_lines)
        if Path(rel).is_file() and Path(rel).suffix.lower() in lizard_exts
    ]
    if not target_files:
        return [], []

    cur_map = run_lizard_csv(target_files)
    # Match keys normalized by posix path.
    norm_cur = {Path(k).as_posix(): v for k, v in cur_map.items()}

    candidates: list[tuple[str, dict]] = []
    for rel in target_files:
        lines = touched_lines[rel]
        for fn in norm_cur.get(rel, []):
            if fn["ccn"] <= max_ccn and fn["nloc"] <= max_nloc:
                continue
            if any(fn["start"] <= ln <= fn["end"] for ln in lines):
                candidates.append((rel, fn))

    if not candidates:
        return [], []

    # Compare against HEAD baseline for touched files that have over-ceiling functions.
    head_needed = sorted({rel for rel, _ in candidates})
    head_fns: dict[str, dict[str, tuple[int, int]]] = {}
    with tempfile.TemporaryDirectory() as tmp:
        tmp_paths: list[str] = []
        tmp_to_rel: dict[str, str] = {}
        for idx, rel in enumerate(head_needed):
            try:
                old = subprocess.check_output(
                    ["git", "show", f"HEAD:{rel}"], stderr=subprocess.DEVNULL
                )
            except subprocess.CalledProcessError:
                continue
            tp = Path(tmp) / f"f{idx}{Path(rel).suffix}"
            tp.write_bytes(old)
            tmp_paths.append(str(tp))
            tmp_to_rel[tp.as_posix()] = rel
        if tmp_paths:
            old_map = run_lizard_csv(tmp_paths)
            for k, fns in old_map.items():
                rel = tmp_to_rel.get(Path(k).as_posix())
                if not rel:
                    continue
                bucket: dict[str, tuple[int, int]] = {}
                for fn in fns:
                    prev = bucket.get(fn["name"])
                    if prev is None or fn["ccn"] > prev[0]:
                        bucket[fn["name"]] = (fn["ccn"], fn["nloc"])
                head_fns[rel] = bucket

    failures: list[str] = []
    notes: list[str] = []
    for rel, fn in candidates:
        prev = head_fns.get(rel, {}).get(fn["name"])
        if prev is None:
            failures.append(
                f"New complex fn {rel}:{fn['start']} {fn['name']} "
                f"(CCN={fn['ccn']}/{max_ccn}, NLOC={fn['nloc']}/{max_nloc})"
            )
            continue
        prev_ccn, prev_nloc = prev
        ccn_worse = fn["ccn"] > max_ccn and fn["ccn"] > prev_ccn
        nloc_worse = fn["nloc"] > max_nloc and fn["nloc"] > prev_nloc
        if ccn_worse or nloc_worse:
            failures.append(
                f"Complexity regression {rel}:{fn['start']} {fn['name']} "
                f"(CCN {prev_ccn}->{fn['ccn']}, NLOC {prev_nloc}->{fn['nloc']})"
            )
        else:
            notes.append(
                f"{rel}:{fn['start']} {fn['name']} "
                f"(CCN {prev_ccn}->{fn['ccn']}, NLOC {prev_nloc}->{fn['nloc']}, non-regressing)"
            )
    return failures, notes


def compute_stats(cpp_prod: list[Path], bridge_files: list[Path]):
    eng_nlocs: dict[str, int] = {}
    entry_nloc = 0
    for p in cpp_prod:
        n = file_nloc(p)
        rel = p.as_posix()
        eng_nlocs[rel] = n
        if len(p.parts) >= 2 and p.parts[1] == "entry":
            entry_nloc += n

    app_prod = [p for p in iter_files("app/lib", {".dart"}) if is_prod_code(p)]
    app_nlocs = {p.as_posix(): file_nloc(p) for p in app_prod}
    bridge_nloc = sum(app_nlocs.get(p.as_posix(), file_nloc(p)) for p in bridge_files)
    shelf_nloc = sum(file_nloc(p) for p in iter_files("shelves", SHELF_EXTS, skip_shelves=False))

    eng_total = sum(eng_nlocs.values())
    core_nloc = max(1, eng_total - entry_nloc)
    glue_nloc = entry_nloc + bridge_nloc
    glue_ratio = 100.0 * glue_nloc / core_nloc
    shelf_ratio = 100.0 * shelf_nloc / core_nloc

    # Cross-module include fan-out inside engine/
    inc_rx = re.compile(r'^\s*#include\s+"([a-zA-Z0-9_]+)/', re.M)
    known_mods = {
        p.parts[1] for p in cpp_prod if len(p.parts) >= 3
    }
    cross_edges: Counter[tuple[str, str]] = Counter()
    for p in cpp_prod:
        if len(p.parts) < 3:
            continue
        src_mod = p.parts[1]
        for m in inc_rx.finditer(p.read_text(errors="ignore")):
            dst_mod = m.group(1)
            if dst_mod in known_mods and dst_mod != src_mod:
                cross_edges[(src_mod, dst_mod)] += 1

    # 30-day churn x NLOC hotspots (CodeScene method)
    churn: Counter[str] = Counter()
    try:
        log = subprocess.check_output(
            [
                "git",
                "log",
                "--since=30 days ago",
                "--name-only",
                "--pretty=format:",
                "--",
                "engine",
                "app/lib",
            ],
            text=True,
            errors="ignore",
        )
        for line in log.splitlines():
            rel = line.strip()
            if rel in eng_nlocs or rel in app_nlocs:
                churn[rel] += 1
    except Exception:
        pass

    all_nlocs = {**eng_nlocs, **app_nlocs}
    hotspots = sorted(
        ((c * all_nlocs[f], c, all_nlocs[f], f) for f, c in churn.items()),
        reverse=True,
    )[:5]

    eng_sorted = sorted(eng_nlocs.values())
    app_sorted = sorted(app_nlocs.values())
    return {
        "core_nloc": core_nloc,
        "entry_nloc": entry_nloc,
        "bridge_nloc": bridge_nloc,
        "glue_ratio": glue_ratio,
        "shelf_nloc": shelf_nloc,
        "shelf_ratio": shelf_ratio,
        "eng_dist": (
            len(eng_sorted),
            percentile(eng_sorted, 0.50),
            percentile(eng_sorted, 0.90),
            percentile(eng_sorted, 0.99),
            eng_sorted[-1] if eng_sorted else 0,
        ),
        "app_dist": (
            len(app_sorted),
            percentile(app_sorted, 0.50),
            percentile(app_sorted, 0.90),
            percentile(app_sorted, 0.99),
            app_sorted[-1] if app_sorted else 0,
        ),
        "cross_total": sum(cross_edges.values()),
        "cross_top": cross_edges.most_common(5),
        "hotspots": hotspots,
    }


def print_stats(st: dict):
    print("--- Architecture Health Telemetry (informational, non-blocking) ---")
    print(
        f"  Glue Ratio       : {st['glue_ratio']:5.2f}% "
        f"(entry {st['entry_nloc']:,d} + bridge {st['bridge_nloc']:,d} / core {st['core_nloc']:,d} NLOC)"
    )
    print(
        f"  Shelf/Core Ratio : {st['shelf_ratio']:5.2f}% "
        f"(shelves {st['shelf_nloc']:,d} / core {st['core_nloc']:,d} NLOC)"
    )
    en, e50, e90, e99, emax = st["eng_dist"]
    an, a50, a90, a99, amax = st["app_dist"]
    print(f"  Engine File NLOC : n={en:3d}  P50={e50:3d}  P90={e90:4d}  P99={e99:4d}  Max={emax:4d}")
    print(f"  App    File NLOC : n={an:3d}  P50={a50:3d}  P90={a90:4d}  P99={a99:4d}  Max={amax:4d}")
    top_edges = ", ".join(f"{a}->{b}:{c}" for (a, b), c in st["cross_top"])
    print(f"  Cross-Mod Fanout : {st['cross_total']:,d} edges ({top_edges})")
    if st["hotspots"]:
        print("  30d Hotspots (churn x NLOC):")
        for score, c, n, f in st["hotspots"]:
            print(f"    - {f} ({c} edits x {n} NLOC = {score:,d})")


def tarjan_cycles(adj: dict[str, set[str]]) -> list[list[str]]:
    """Return sorted strongly connected components of size >= 2 (true cycles)."""
    nodes = sorted(set(adj) | {v for vs in adj.values() for v in vs})
    idx = 0
    stack: list[str] = []
    on_stack: set[str] = set()
    indices: dict[str, int] = {}
    low: dict[str, int] = {}
    cycles: list[list[str]] = []

    def dfs(v: str) -> None:
        nonlocal idx
        indices[v] = low[v] = idx
        idx += 1
        stack.append(v)
        on_stack.add(v)
        for w in sorted(adj.get(v, ())):
            if w not in indices:
                dfs(w)
                low[v] = min(low[v], low[w])
            elif w in on_stack:
                low[v] = min(low[v], indices[w])
        if low[v] == indices[v]:
            comp: list[str] = []
            while True:
                w = stack.pop()
                on_stack.remove(w)
                comp.append(w)
                if w == v:
                    break
            if len(comp) > 1:
                cycles.append(sorted(comp))

    for n in nodes:
        if n not in indices:
            dfs(n)
    return cycles


def count_layer_boundary_edges(
    cpp_prod: list[Path],
) -> tuple[dict[str, int], list[str]]:
    """Count tracked cross-layer edges and cycles in engine/ and app/lib/."""
    inc_rx = re.compile(r'^\s*#include\s+"([a-zA-Z0-9_]+)(?:/([a-zA-Z0-9_]+))?', re.M)
    stage_to_comm = 0
    doc_to_stage = 0
    script_runner_to_stage = 0
    sc_adj: dict[str, set[str]] = {}
    for p in cpp_prod:
        if len(p.parts) < 3:
            continue
        src = p.parts[1]
        src_sub = p.parts[2] if len(p.parts) >= 4 else ""
        is_script_runner = src == "community" and src_sub == "script_runner"
        if src not in {"stage", "document", "community"}:
            continue
        for m in inc_rx.finditer(p.read_text(errors="ignore")):
            dst = m.group(1)
            dst_sub = m.group(2) or ""
            if src == "stage" and dst == "community":
                stage_to_comm += 1
            elif src == "document" and dst == "stage":
                doc_to_stage += 1
            elif is_script_runner and dst == "stage":
                script_runner_to_stage += 1
            if src in {"stage", "community"} and dst in {"stage", "community"} and src_sub and dst_sub:
                sk, dk = f"{src}/{src_sub}", f"{dst}/{dst_sub}"
                if sk != dk:
                    sc_adj.setdefault(sk, set()).add(dk)

    sc_cycles = [
        c for c in tarjan_cycles(sc_adj)
        if any(x.startswith("stage/") for x in c) and any(x.startswith("community/") for x in c)
    ]

    dart_rx = re.compile(
        r"""^\s*import\s+['"](?:package:motolii/)?([^'"]+)['"]""", re.M
    )
    app_adj: dict[str, set[str]] = {}
    widgets_to_ws = 0
    widgets_to_storage = 0
    inspector_to_storage = 0
    bridge_to_high_storage = 0
    ws_state_to_ui = 0
    ws_ui_dirs = {
        "agent", "code", "commands", "dock", "inspector_feed",
        "stage", "timeline", "tool_panel", "top_bar", "window",
    }
    for p in iter_files("app/lib", {".dart"}):
        if p.name == "motolii_bindings.dart" or len(p.parts) < 4:
            continue
        src_layer = p.parts[2]
        is_ws_state = src_layer == "workspace" and len(p.parts) >= 5 and p.parts[3] == "state"
        for m in dart_rx.finditer(p.read_text(errors="ignore")):
            imp = m.group(1)
            dst_layer = imp.split("/", 1)[0] if "/" in imp else ""
            if dst_layer and dst_layer != src_layer:
                app_adj.setdefault(src_layer, set()).add(dst_layer)
            if src_layer == "widgets":
                if imp.startswith("workspace/") or "/workspace/" in imp:
                    widgets_to_ws += 1
                if imp.startswith("storage/") or "/storage/" in imp:
                    widgets_to_storage += 1
            elif src_layer == "inspector":
                if imp.startswith("storage/") or "/storage/" in imp:
                    inspector_to_storage += 1
            elif src_layer == "bridge":
                if imp.startswith("storage/") and not imp.startswith("storage/io/"):
                    bridge_to_high_storage += 1
            elif is_ws_state and imp.startswith("workspace/"):
                parts = imp.split("/")
                if len(parts) >= 3 and parts[1] in ws_ui_dirs:
                    ws_state_to_ui += 1

    app_cycles = tarjan_cycles(app_adj)
    cycle_details: list[str] = []
    for c in app_cycles:
        cycle_details.append(f"app_top_layer cycle: {' <-> '.join(c)}")
    for c in sc_cycles:
        cycle_details.append(f"stage_community cycle: {' <-> '.join(c)}")

    return {
        "app_top_layer_cycles": len(app_cycles),
        "stage_community_cycles": len(sc_cycles),
        "widgets_to_workspace_imports": widgets_to_ws,
        "widgets_to_storage_imports": widgets_to_storage,
        "inspector_to_storage_imports": inspector_to_storage,
        "bridge_to_high_storage_imports": bridge_to_high_storage,
        "workspace_state_to_ui_imports": ws_state_to_ui,
        "stage_to_community_includes": stage_to_comm,
        "script_runner_to_stage_includes": script_runner_to_stage,
        "document_to_stage_includes": doc_to_stage,
    }, cycle_details


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--gate", action="store_true", help="Run boundary & diff-complexity gate")
    ap.add_argument("--stats", action="store_true", help="Print structural health telemetry")
    args = ap.parse_args()
    if not args.gate and not args.stats:
        args.stats = True

    base = json.loads(Path("tools/gate_baseline.json").read_text())
    cpp_prod = [
        p
        for p in iter_files("engine", ENGINE_EXTS)
        if not p.name.endswith(("_test.cpp", "_test.cc"))
    ]
    bridge_files = list(iter_files("app/lib/bridge", {".dart"}))

    errors: list[str] = []
    if args.gate:
        fil_rx = re.compile(r'#include\s+[<"]filament/')
        rb_rx = re.compile(
            r"readPixels\s*\(|wgpuBufferMapAsync\s*\(|MapAsync\s*\(|"
            r"glReadPixels\s*\(|CVPixelBufferLockBaseAddress\s*\("
        )
        fil_count = 0
        rb_count = 0
        for p in cpp_prod:
            txt = p.read_text(errors="ignore")
            if fil_rx.search(txt):
                fil_count += 1
            if rb_rx.search(txt):
                rb_count += 1

        dylib_links = None
        dylib = Path("engine/out/libmotolii.dylib")
        if dylib.exists():
            try:
                out = subprocess.check_output(["otool", "-L", str(dylib)], text=True)
                dylib_links = max(
                    0, len([l for l in out.splitlines()[1:] if l.strip()]) - 1
                )
            except Exception:
                dylib_links = None

        boundary_metrics, cycle_details = count_layer_boundary_edges(cpp_prod)
        metrics = {
            "filament_include_files": fil_count,
            "cpu_readback_files": rb_count,
            "ffi_exported_functions": count_ffi_exports(),
            **boundary_metrics,
        }
        if dylib_links is not None:
            metrics["dylib_external_links"] = dylib_links

        for k, v in metrics.items():
            lim = base[k]
            status = "OK" if v <= lim else "FAIL"
            print(f"  [{status:4s}] {k:31s}: {v:7,d} / {lim:7,d} ceiling")
            if v > lim:
                errors.append(f"{k} exceeded ceiling ({v} > {lim})")
        for detail in cycle_details:
            print(f"  [FAIL] {detail}")

        touched_lines, packed = parse_diff_hunks()
        for rel, ln, snippet in packed[:10]:
            msg = f"Line packing ({ln} chars): {rel}: {snippet}"
            print(f"  [FAIL] {msg}")
            errors.append(msg)

        max_ccn = base["max_touched_fn_ccn"]
        max_nloc = base["max_touched_fn_nloc"]
        cx_fails, cx_notes = check_diff_complexity(touched_lines, max_ccn, max_nloc)
        for note in cx_notes[:8]:
            print(f"  [OK  ] Diff complexity: {note}")
        for fail in cx_fails:
            print(f"  [FAIL] {fail}")
            errors.append(fail)
        if not cx_fails and not cx_notes:
            print(f"  [OK  ] diff_fn_complexity       : all touched fns <= CCN {max_ccn} / NLOC {max_nloc}")

    if args.stats or args.gate:
        st = compute_stats(cpp_prod, bridge_files)
        print_stats(st)

    if errors:
        print("GATE CHECK FAILED:", "; ".join(errors), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
