#!/usr/bin/env python3
"""Motolii Invariant Police (static scanner).

Detects "silent suppression / hidden static decision" patterns across engine/:
  1. `doc_on(...)` binary 0-vs-nonzero / keyframe-existence gates
  2. `working_camera.on` leaking into world/facing/evaluation semantics
  3. Silent pipeline fallback / capability gates (`FallbackFilament`,
     `can_expand_sheet`, `extrude3d`, `doc_lit`, `doc_bevel`, `clipped64x`)
  4. Implicit cross-property defaults (`doc_usual_on`, `card_word`, `doc_scale_z`)
  5. Hard silent `std::clamp` / `reset()` drops in shape/path deformation
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from dataclasses import asdict, dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKIP_PARTS = {
    "third_party",
    "deps",
    "out",
    "build",
    ".git",
    "target",
    "node_modules",
}


@dataclass(frozen=True)
class Arrest:
    category: str
    severity: str
    path: str
    line: int
    code: str
    reason: str


RULES: list[tuple[str, str, re.Pattern[str], str, list[str]]] = [
    (
        "zero_gate_doc_on",
        "HIGH",
        re.compile(r"\bdoc_on\s*\("),
        "Binary 0-vs-nonzero / keyframe-existence branch (breaks 0->eps continuity & keyframed-0 parity)",
        ["engine/document", "engine/stage"],
    ),
    (
        "working_camera_leak",
        "HIGH",
        re.compile(r"\bworking_camera\.on\b"),
        "Edit View flag checked in engine (audit: must never alter 2.5D facing or Camera View semantics)",
        ["engine/document/evaluate", "engine/document/match"],
    ),
    (
        "silent_pipeline_fork",
        "HIGH",
        re.compile(
            r"\b(FallbackFilament|can_expand_sheet|extrude3d|clipped64x|flatBypass)\b"
        ),
        "Pipeline fork / capability gate (risk of silent clipping, color pop, or feature drop)",
        ["engine/document", "engine/stage"],
    ),
    (
        "implicit_lighting_or_bevel",
        "HIGH",
        re.compile(r"\b(doc_lit|doc_bevel|card_word|doc_scale_z|doc_usual_on)\s*\("),
        "Implicit cross-property default / shading override (risk of hidden state jump)",
        ["engine/document"],
    ),
    (
        "zero_threshold_branch",
        "MED",
        re.compile(
            r"(?:scale_z|metallic|emissive|depth|feather|orthoMix|perspective|photo_round)"
            r"[^;\n]{0,40}(?:!=\s*0|==\s*0|>\s*1e-4|>\s*0\.001|>=\s*0\.999|<=\s*0\.005)"
        ),
        "Hard threshold around 0/1 boundary on continuous parameter",
        ["engine/document", "engine/stage"],
    ),
    (
        "silent_path_clamp_or_drop",
        "MED",
        re.compile(r"std::clamp\s*\([^;\n]*(?:st\.a|round|bloat|zigzag|offset|inner|points)"),
        "Silent parameter clamp in shape/path operator",
        ["engine/stage/canvas"],
    ),
    (
        "forbidden_dart_flag_whitelist",
        "CRITICAL",
        re.compile(r"the document has no "),
        "Inspector writeFlags MUST NOT reject view flags via hardcoded whitelist",
        ["app/lib/workspace/inspector_feed"],
    ),
    (
        "document_stage_size_leak",
        "HIGH",
        re.compile(r"\b(?:d\.stage|stage)->(?:w|h)\b|\b(?:build\.s|s)\.(?:w|h)\b"),
        "Model layer (engine/document/) referencing render-target s.w/s.h (prefer doc_comp_wide/high)",
        ["engine/document"],
    ),
]

# Eternal, context-independent test hygiene laws (zero false-positive physical invariants).
# Format: (category, severity, regex, reason, rel_dirs, suffix_tuple)
TEST_HYGIENE_RULES: list[
    tuple[str, str, re.Pattern[str], str, list[str], tuple[str, ...]]
] = [
    (
        "test_permanent_disabled",
        "CRITICAL",
        re.compile(r"TEST(?:_F|_P)?\s*\([^)]*DISABLED_"),
        "Permanently DISABLED_ C++ test (fix or delete — never commit dead tests)",
        ["engine"],
        ("_test.cpp", "_test.cc"),
    ),
    (
        "test_static_golden_or_skip_gate",
        "CRITICAL",
        re.compile(r"\b(?:matchesGoldenFile|skipUnlessEveryTest)\s*\("),
        "Static PNG golden or hidden CI-skip gate in Dart tests (banned — use ./app/tool/snap.sh or marionette_flutter for disposable visual checks)",
        ["app/test", "app/integration_test"],
        (".dart",),
    ),
    (
        "test_wall_clock_threshold",
        "CRITICAL",
        re.compile(
            r"EXPECT_(?:LT|LE)\s*\([^;\n]*(?:\bms\b|avg_ms|elapsed_ms|duration_ms|tsl_ms)"
        ),
        "Wall-clock timing threshold in C++ test (flaky; use deterministic counters)",
        ["engine"],
        ("_test.cpp", "_test.cc"),
    ),
    (
        "test_hardcoded_personal_path",
        "CRITICAL",
        re.compile(
            r"""['"](?:/Users/|/home/|C:\\Users\\)(?!me/|u/|user/|alice/|bob/|test/|example/)[A-Za-z0-9._-]+/"""
        ),
        "Hardcoded developer home path in test or tool script",
        ["engine", "app/test", "app/tool"],
        ("_test.cpp", "_test.cc", "_test.dart", ".py"),
    ),
]

# Cross-platform C++ header hygiene rules (does NOT skip lines starting with '#').
HEADER_HYGIENE_RULES: list[
    tuple[str, str, re.Pattern[str], str, list[str], tuple[str, ...]]
] = [
    (
        "windows_h_in_engine_header",
        "CRITICAL",
        re.compile(r"^#\s*include\s*[<\"](?:windows|winsock2|wingdi)\.h[>\"]", re.IGNORECASE),
        "Windows SDK header included from shared engine header (leaks OPAQUE/min/max/far macros; isolate in .cpp)",
        ["engine"],
        (".h", ".hpp"),
    ),
]

# Strict ceilings enforced in --ratchet mode (may only go DOWN, never up).
RATCHET_CEILINGS: dict[str, int] = {
    "forbidden_dart_flag_whitelist": 0,
    "test_permanent_disabled": 0,
    "test_static_golden_or_skip_gate": 0,
    "test_wall_clock_threshold": 0,
    "test_hardcoded_personal_path": 0,
    "windows_h_in_engine_header": 0,
    "zero_gate_doc_on": 5,
    "working_camera_leak": 3,
    "implicit_lighting_or_bevel": 20,
    "zero_threshold_branch": 13,
    "document_stage_size_leak": 0,
    "silent_path_clamp_or_drop": 32,
    "silent_pipeline_fork": 25,
}


def _walk_pruned(rel_dirs: list[str]) -> list[Path]:
    out: list[Path] = []
    for rel in rel_dirs:
        base = ROOT / rel
        if not base.exists():
            continue
        for root, dirs, files in os.walk(base):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_PARTS)
            rpath = Path(root)
            for fn in sorted(files):
                out.append(rpath / fn)
    return out


def iter_sources(rel_dirs: list[str]) -> list[Path]:
    out: list[Path] = []
    for p in _walk_pruned(rel_dirs):
        if p.suffix not in {".cpp", ".cc", ".h", ".hpp", ".dart"}:
            continue
        if (
            p.name.endswith("_test.cpp")
            or p.name.endswith("_test.cc")
            or p.name.endswith("_test.dart")
        ):
            continue
        out.append(p)
    return out


def iter_test_files(rel_dirs: list[str], suffixes: tuple[str, ...]) -> list[Path]:
    out: list[Path] = []
    for p in _walk_pruned(rel_dirs):
        if p.name == "dlcov_references_test.dart":
            continue
        if not any(p.name.endswith(sfx) for sfx in suffixes):
            continue
        out.append(p)
    return out


def scan() -> list[Arrest]:
    arrests: list[Arrest] = []
    seen: set[tuple[str, str, int]] = set()
    for category, severity, rx, reason, dirs in RULES:
        for path in iter_sources(dirs):
            rel = path.relative_to(ROOT).as_posix()
            for lineno, raw in enumerate(
                path.read_text(errors="ignore").splitlines(), start=1
            ):
                stripped = raw.strip()
                if stripped.startswith("//") or stripped.startswith("*"):
                    continue
                if rx.search(stripped):
                    key = (category, rel, lineno)
                    if key in seen:
                        continue
                    seen.add(key)
                    arrests.append(
                        Arrest(
                            category=category,
                            severity=severity,
                            path=rel,
                            line=lineno,
                            code=stripped[:120],
                            reason=reason,
                        )
                    )
    for category, severity, rx, reason, dirs, suffixes in TEST_HYGIENE_RULES:
        for path in iter_test_files(dirs, suffixes):
            rel = path.relative_to(ROOT).as_posix()
            for lineno, raw in enumerate(
                path.read_text(errors="ignore").splitlines(), start=1
            ):
                stripped = raw.strip()
                if (
                    stripped.startswith("//")
                    or stripped.startswith("*")
                    or stripped.startswith("#")
                ):
                    continue
                if rx.search(stripped):
                    key = (category, rel, lineno)
                    if key in seen:
                        continue
                    seen.add(key)
                    arrests.append(
                        Arrest(
                            category=category,
                            severity=severity,
                            path=rel,
                            line=lineno,
                            code=stripped[:120],
                            reason=reason,
                        )
                    )
    for category, severity, rx, reason, dirs, suffixes in HEADER_HYGIENE_RULES:
        for path in iter_test_files(dirs, suffixes):
            rel = path.relative_to(ROOT).as_posix()
            for lineno, raw in enumerate(
                path.read_text(errors="ignore").splitlines(), start=1
            ):
                stripped = raw.strip()
                if stripped.startswith("//") or stripped.startswith("*"):
                    continue
                if rx.search(stripped):
                    key = (category, rel, lineno)
                    if key in seen:
                        continue
                    seen.add(key)
                    arrests.append(
                        Arrest(
                            category=category,
                            severity=severity,
                            path=rel,
                            line=lineno,
                            code=stripped[:120],
                            reason=reason,
                        )
                    )
    return arrests


def main() -> int:
    ap = argparse.ArgumentParser(description="Motolii static invariant police")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    ap.add_argument(
        "--category", default="", help="Filter by single category name"
    )
    ap.add_argument(
        "--ratchet",
        action="store_true",
        help="Fail non-zero if any category exceeds its ratchet ceiling",
    )
    args = ap.parse_args()

    arrests = scan()
    if args.category:
        arrests = [a for a in arrests if a.category == args.category]

    if args.json:
        print(json.dumps([asdict(a) for a in arrests], indent=2, ensure_ascii=False))
        return 0

    by_cat: dict[str, list[Arrest]] = {}
    for a in arrests:
        by_cat.setdefault(a.category, []).append(a)

    if args.ratchet:
        failures: list[str] = []
        for cat, ceil in RATCHET_CEILINGS.items():
            cnt = len(by_cat.get(cat, []))
            status = "OK" if cnt <= ceil else "FAIL"
            print(f"  [{status:4s}] {cat:32s}: {cnt:3d} / {ceil:3d} ceiling")
            if cnt > ceil:
                failures.append(f"{cat} ({cnt} > {ceil})")
                for a in by_cat.get(cat, []):
                    print(f"         -> {a.path}:{a.line}: {a.code}")
        if failures:
            print("INVARIANT POLICE RATCHET FAILED:", ", ".join(failures), file=sys.stderr)
            return 1
        return 0

    print(f"=== Motolii Static Invariant Police: {len(arrests)} findings ===")
    for cat, items in by_cat.items():
        print(f"\n[{items[0].severity}] {cat} ({len(items)} hits) — {items[0].reason}")
        for a in items:
            print(f"  {a.path}:{a.line}: {a.code}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
