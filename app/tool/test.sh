#!/usr/bin/env bash
# Fast Flutter test runner using `flutter test --no-pub` (skips pub check and unrelated/skipped suites).
#   ./app/tool/test.sh                   tests affected by changed Dart files (via import graph reverse lookup)
#   ./app/tool/test.sh --main            all main specification tests (excludes skipUnlessEveryTest & real-engine a11y)
#   ./app/tool/test.sh --all             every test (--dart-define=MOTOLII_RUN_EVERY_TEST=yes)
#   ./app/tool/test.sh <path-or-word>    matching test file(s) only (extra flutter test flags after `--` or `-*`)
set -e
cd "$(dirname "$0")/.."   # app/

# Refresh package_config only when pubspec changed, so every normal run stays `--no-pub`.
if [ ! -f .dart_tool/package_config.json ] || [ pubspec.yaml -nt .dart_tool/package_config.json ] ||
   { [ -f pubspec.lock ] && [ pubspec.lock -nt .dart_tool/package_config.json ]; }; then
    flutter pub get > /dev/null
fi

python3 - "$@" <<'PY'
import collections, glob, os, re, subprocess, sys

args = sys.argv[1:]
mode = 'changed'
patterns = []
extra = []
after_dd = False
for a in args:
    if after_dd:
        extra.append(a)
    elif a == '--':
        after_dd = True
    elif a in ('--main', '-m'):
        mode = 'main'
    elif a in ('--all', '-a'):
        mode = 'all'
    elif a == '--changed':
        mode = 'changed'
    elif a.startswith('-'):
        extra.append(a)
    else:
        patterns.append(a)
        mode = 'filter'

# Skip auto-generated dlcov helper if left over in the working tree.
all_tests = sorted(
    t for t in glob.glob('test/**/*_test.dart', recursive=True)
    if os.path.basename(t) != 'dlcov_references_test.dart'
)

def has_every_guard(path):
    try:
        return 'skipUnlessEveryTest()' in open(path, errors='ignore').read()
    except OSError:
        return False

def is_main_test(path):
    if path == 'test/accessibility_guidelines_test.dart':
        return False
    return not has_every_guard(path)

if mode == 'all':
    cmd = ['flutter', 'test', '--no-pub', '--dart-define=MOTOLII_RUN_EVERY_TEST=yes'] + extra + all_tests
    print(f'test.sh: running EVERY test ({len(all_tests)} files, --no-pub)', flush=True)
    sys.exit(subprocess.call(cmd))

if mode == 'main':
    targets = [t for t in all_tests if is_main_test(t)]
    cmd = ['flutter', 'test', '--no-pub'] + extra + targets
    print(f'test.sh: running {len(targets)} main test file(s) (--no-pub)', flush=True)
    sys.exit(subprocess.call(cmd))

if mode == 'filter':
    targets = []
    for p in patterns:
        norm = p[len('app/'):] if p.startswith('app/') else p
        if os.path.isfile(norm):
            targets.append(norm)
        elif os.path.isdir(norm):
            targets.extend(sorted(glob.glob(os.path.join(norm, '**/*_test.dart'), recursive=True)))
        else:
            targets.extend(t for t in all_tests if norm in t)
    targets = sorted(set(t for t in targets if os.path.basename(t) != 'dlcov_references_test.dart'))
    if not targets:
        print(f'test.sh: no test files matched: {" ".join(patterns)}', file=sys.stderr)
        sys.exit(2)
    defines = ['--dart-define=MOTOLII_RUN_EVERY_TEST=yes'] if any(has_every_guard(t) for t in targets) else []
    cmd = ['flutter', 'test', '--no-pub'] + defines + extra + targets
    print(f'test.sh: running {len(targets)} matched test file(s) (--no-pub)', flush=True)
    sys.exit(subprocess.call(cmd))

# mode == 'changed': find changed Dart files and reverse-walk Dart imports/exports/parts to affected tests.
r = subprocess.run(['git', 'status', '--porcelain=v1', '-uall'], capture_output=True, text=True)
if r.returncode != 0:
    targets = [t for t in all_tests if is_main_test(t)]
    cmd = ['flutter', 'test', '--no-pub'] + extra + targets
    print(f'test.sh: git unavailable; running {len(targets)} main test file(s) (--no-pub)', flush=True)
    sys.exit(subprocess.call(cmd))

changed_lib = set()
changed_tests = set()
for line in r.stdout.splitlines():
    if len(line) < 4:
        continue
    p = line[3:].split(' -> ')[-1].strip()
    if p.startswith('app/lib/') and p.endswith('.dart'):
        rel = p[len('app/'):]
        if os.path.isfile(rel):
            changed_lib.add(os.path.normpath(rel))
    elif p.startswith('app/test/') and p.endswith('_test.dart'):
        rel = p[len('app/'):]
        if os.path.isfile(rel) and os.path.basename(rel) != 'dlcov_references_test.dart':
            changed_tests.add(os.path.normpath(rel))

if not changed_lib and not changed_tests:
    print('test.sh: ok: 0 changed Dart files (pass --main for main tests, --all for every test)')
    sys.exit(0)

# Build reverse dependency graph across lib/ and test/.
IMPORT_RE = re.compile(r"""^\s*(?:import|export|part(?:\s+of)?)\s+['"]([^'"]+)['"]""", re.MULTILINE)
rev = collections.defaultdict(set)
dart_files = glob.glob('lib/**/*.dart', recursive=True) + glob.glob('test/**/*.dart', recursive=True)
for f in dart_files:
    nf = os.path.normpath(f)
    try:
        src = open(nf, errors='ignore').read()
    except OSError:
        continue
    base = os.path.dirname(nf)
    for uri in IMPORT_RE.findall(src):
        if uri.startswith('dart:'):
            continue
        if uri.startswith('package:motolii/'):
            dep = os.path.normpath(os.path.join('lib', uri[len('package:motolii/'):]))
        elif uri.startswith('package:'):
            continue
        else:
            dep = os.path.normpath(os.path.join(base, uri))
        rev[dep].add(nf)

seen = set(changed_lib) | set(changed_tests)
q = collections.deque(seen)
while q:
    cur = q.popleft()
    for nxt in rev.get(cur, ()):
        if nxt not in seen:
            seen.add(nxt)
            q.append(nxt)

# Include directly edited tests unconditionally; for transitively reached tests keep main tests by default.
targets = sorted(
    t for t in seen
    if t.endswith('_test.dart') and (t in changed_tests or is_main_test(t))
)
if not targets:
    print(f'test.sh: ok: 0 main tests reference the {len(changed_lib)} changed lib file(s) (pass --main to run all main tests)')
    sys.exit(0)

defines = ['--dart-define=MOTOLII_RUN_EVERY_TEST=yes'] if any(t in changed_tests and has_every_guard(t) for t in targets) else []
cmd = ['flutter', 'test', '--no-pub'] + defines + extra + targets
print(f'test.sh: running {len(targets)} affected test file(s) (--no-pub): {", ".join(targets[:5])}{" ..." if len(targets) > 5 else ""}', flush=True)
sys.exit(subprocess.call(cmd))
PY