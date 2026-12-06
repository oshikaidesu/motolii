#!/bin/zsh
# Regenerates app/lib/workspace/state/extensions/mcp/motolii_ops_schema_data.dart from C++ kinds.h.
set -e
cd "$(dirname "$0")/../.."
python3 - <<'EOF'
import ctypes, json

lib = ctypes.CDLL('engine/out/libmotolii.dylib')
lib.motolii_schema_json.restype = ctypes.c_char_p
raw = lib.motolii_schema_json().decode('utf-8')
json.loads(raw)  # sanity check
escaped = raw.replace('\\', '\\\\').replace("'", "\\'").replace('$', '\\$')
with open('app/lib/workspace/state/extensions/mcp/motolii_ops_schema_data.dart', 'w', encoding='utf-8') as f:
    f.write("// GENERATED FROM engine/document/kinds.h via motolii_schema_json() — DO NOT EDIT BY HAND.\n")
    f.write("// Refresh after editing engine/document/kinds.h with: ./app/tool/sync_schema.sh\n")
    f.write(f"const String motoliiEngineSchemaJson = '{escaped}';\n")
print('Synced motolii_ops_schema_data.dart from libmotolii.dylib')
EOF
