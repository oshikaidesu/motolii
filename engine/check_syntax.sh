#!/bin/zsh
# The C++ checked without building: clang's -fsyntax-only with the flags CMake gives it
# (out/cmake/compile_commands.json, written by `cmake -S . -B out/cmake -G Ninja`). Nothing is written and no build
# lock is needed. Prints clang's errors; "ok: <count> sources" when there are none.
#   ./engine/check_syntax.sh                      changed sources (and dependents of changed headers via .o.d)
#   ./engine/check_syntax.sh --all                every source
#   ./engine/check_syntax.sh document/undo.cpp    the sources whose path contains the word
cd "$(dirname "$0")"
[ -f out/cmake/compile_commands.json ] || cmake -S . -B out/cmake -G Ninja > /dev/null || exit 1
python3 - "$1" <<'PY'
import glob, json, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

arg = sys.argv[1] if len(sys.argv) > 1 else ''
all_units = [u for u in json.load(open('out/cmake/compile_commands.json'))
             if '/third_party/' not in u['file']]
engine_dir = os.path.realpath('.')
by_file = {os.path.realpath(u['file']): u for u in all_units}

def changed_units():
    r = subprocess.run(['git', 'status', '--porcelain=v1', '-uall'], capture_output=True, text=True)
    if r.returncode != 0:
        return None
    changed_cpp, changed_hdr = set(), set()
    for line in r.stdout.splitlines():
        if len(line) < 4:
            continue
        path = line[3:].split(' -> ')[-1].strip()
        if not path.startswith('engine/'):
            continue
        rel = path[len('engine/'):]
        full = os.path.realpath(rel)
        if rel.endswith(('.cpp', '.mm', '.cc', '.c')):
            if full in by_file:
                changed_cpp.add(full)
        elif rel.endswith(('.h', '.hpp')):
            changed_hdr.add(rel)
    if not changed_cpp and not changed_hdr:
        return []
    selected = set(changed_cpp)
    if changed_hdr:
        dep_files = glob.glob('out/cmake/**/*.o.d', recursive=True)
        if not dep_files:
            return None
        for dpath in dep_files:
            try:
                txt = open(dpath, errors='ignore').read()
            except OSError:
                continue
            if any(h in txt for h in changed_hdr):
                # Map CMakeFiles/<target>.dir/<rel>.o.d -> <rel>
                m = dpath.split('.dir/', 1)
                if len(m) == 2 and m[1].endswith('.o.d'):
                    src = os.path.realpath(m[1][:-4])
                    if src in by_file:
                        selected.add(src)
    return [by_file[f] for f in sorted(selected)]

if arg in ('--all', '-a'):
    units = all_units
elif arg:
    units = [u for u in all_units if arg in u['file']]
else:
    units = changed_units()
    if units is None:
        units = all_units
    elif not units:
        print(f'ok: 0 changed sources (pass --all for all {len(all_units)})')
        sys.exit(0)

def check(u):
    command = u['command'].split(' -o ')[0] + ' -fsyntax-only -Wno-everything ' + u['file']
    return subprocess.run(command, shell=True, cwd=u['directory'], capture_output=True, text=True).stderr

workers = max(1, os.cpu_count() or 8)
with ThreadPoolExecutor(workers) as pool:
    errors = [e for e in pool.map(check, units) if e]
print('\n'.join(errors) if errors else f'ok: {len(units)} sources')
sys.exit(1 if errors else 0)
PY
