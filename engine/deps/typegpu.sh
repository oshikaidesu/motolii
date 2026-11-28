#!/bin/zsh
# Bundles TypeGPU (MIT, engine/third_party/tsl/software-mansion__TypeGPU) into
# standalone ESM modules in engine/third_party/js/typegpu/ for QuickJS-ng.
set -e
cd "$(dirname "$0")/.."
SRC=$PWD/third_party/tsl/software-mansion__TypeGPU
OUT=$PWD/third_party/js/typegpu
WORK=$PWD/out/tgpu_build
rm -rf "$WORK" && mkdir -p "$WORK" "$OUT"
cd "$WORK"
npm init -y >/dev/null 2>&1
npm install --no-audit --no-fund esbuild typed-binary tsover-runtime >/dev/null 2>&1
cat <<EOF > entry.mjs
import tgpuDefault from '$SRC/packages/typegpu/src/index.js';
import * as d from '$SRC/packages/typegpu/src/data/index.ts';
import * as std from '$SRC/packages/typegpu/src/std/index.ts';
export * from '$SRC/packages/typegpu/src/index.js';
export { d, std };
export default tgpuDefault;
EOF
cat <<EOF > build.mjs
import * as esbuild from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';

const root = '$SRC';
const pkgJson = JSON.parse(fs.readFileSync(path.join(root, 'packages/typegpu/package.json'), 'utf8'));

await esbuild.build({
  entryPoints: ['entry.mjs'],
  bundle: true,
  format: 'esm',
  platform: 'neutral',
  target: 'es2022',
  outfile: '$OUT/typegpu.mjs',
  mainFields: ['module', 'main'],
  nodePaths: [path.resolve('node_modules')],
  alias: {
    'tinyest': path.join(root, 'packages/tinyest/src/index.ts'),
    'tinyest-for-wgsl': path.join(root, 'packages/tinyest-for-wgsl/src/index.ts'),
  },
  plugins: [{
    name: 'typegpu-version',
    setup(build) {
      build.onResolve({ filter: /^typegpu\/package\.json$/ }, () => ({ path: 'typegpu-pkg', namespace: 'virtual' }));
      build.onLoad({ filter: /.*/, namespace: 'virtual' }, () => ({
        contents: 'export const version = ' + JSON.stringify(pkgJson.version) + ';',
        loader: 'js',
      }));
    },
  }],
});
EOF
node build.mjs
node --input-type=module -e "import fs from 'node:fs'; import { d, std } from '$OUT/typegpu.mjs';
  const ok = k => /^[A-Za-z_\$][\\w\$]*$/.test(k);
  fs.writeFileSync('$OUT/data.mjs', 'import { d } from \"typegpu\";\nexport const { ' + Object.keys(d).filter(ok).join(', ') + ' } = d;\nexport default d;\n');
  fs.writeFileSync('$OUT/std.mjs', 'import { std } from \"typegpu\";\nexport const { ' + Object.keys(std).filter(ok).join(', ') + ' } = std;\nexport default std;\n');"
cp "$SRC/LICENSE" "$OUT/LICENSE"
rm -rf "$WORK"
