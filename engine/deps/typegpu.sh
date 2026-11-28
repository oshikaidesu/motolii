#!/bin/zsh
# Bundles TypeGPU + Acorn/tinyest-for-wgsl `'use gpu'` runtime transformer
# (MIT, engine/third_party/tsl/software-mansion__TypeGPU) into standalone ESM
# modules in engine/third_party/js/typegpu/ for QuickJS-ng.
set -e
cd "$(dirname "$0")/.."
SRC=$PWD/third_party/tsl/software-mansion__TypeGPU
OUT=$PWD/third_party/js/typegpu
WORK=$PWD/out/tgpu_build
rm -rf "$WORK" && mkdir -p "$WORK" "$OUT"
cd "$WORK"
npm init -y >/dev/null 2>&1
npm install --no-audit --no-fund esbuild acorn typed-binary tsover-runtime >/dev/null 2>&1
cat <<EOF > entry.mjs
import tgpuDefault from '$SRC/packages/typegpu/src/index.js';
import * as d from '$SRC/packages/typegpu/src/data/index.ts';
import * as std from '$SRC/packages/typegpu/src/std/index.ts';
export * from '$SRC/packages/typegpu/src/index.js';
export { d, std };
export default tgpuDefault;
EOF
cat <<'EOF' > transform_entry.mjs
import * as acorn from 'acorn';
import { transpileAcornFn } from 'tinyest-for-wgsl';

const META_VERSION = 2;
const SHELL_METHODS = new Set(['fn', 'vertexFn', 'fragmentFn', 'computeFn']);
const AUTONAME_METHODS = new Set([
  'struct', 'unstruct', 'arrayOf', 'disarrayOf', 'fn', 'vertexFn', 'fragmentFn',
  'computeFn', 'bindGroupLayout', 'slot', 'accessor', 'mutableAccessor',
]);

function hasUseGpu(fnNode) {
  const body = fnNode.body;
  if (!body || body.type !== 'BlockStatement' || !body.body.length) return false;
  const first = body.body[0];
  return (
    first.type === 'ExpressionStatement' &&
    ((first.directive === 'use gpu') ||
      (first.expression && first.expression.type === 'Literal' && first.expression.value === 'use gpu'))
  );
}

function isFnNode(n) {
  return n && (n.type === 'ArrowFunctionExpression' || n.type === 'FunctionExpression' || n.type === 'FunctionDeclaration');
}

function embedJSON(v) {
  return JSON.stringify(v).replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029');
}

function externalsToString(ext) {
  const entries = [];
  for (const [k, v] of ext) entries.push(`${JSON.stringify(k)}:() => ${v}`);
  return `{${entries.join(',')}}`;
}

export function transformTypeGpu(src) {
  if (!src.includes('use gpu') && !src.includes('typegpu') && !src.includes('tgpu')) {
    return src;
  }
  let ast;
  try {
    ast = acorn.parse(src, { ecmaVersion: 'latest', sourceType: 'module' });
  } catch {
    try {
      ast = acorn.parse(src, { ecmaVersion: 'latest', sourceType: 'script' });
    } catch {
      return src;
    }
  }

  const patches = [];
  function walk(node, parentName) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      for (const item of node) walk(item, undefined);
      return;
    }
    if (node.type === 'VariableDeclarator' && node.id && node.id.type === 'Identifier' && node.init) {
      const varName = node.id.name;
      walk(node.init, varName);
      if (node.init.type === 'CallExpression') {
        const callee = node.init.callee;
        let shouldAutoName = false;
        if (callee.type === 'MemberExpression' && callee.property.type === 'Identifier' && AUTONAME_METHODS.has(callee.property.name)) {
          shouldAutoName = true;
        } else if (callee.type === 'CallExpression' && callee.callee.type === 'MemberExpression' &&
                   callee.callee.property.type === 'Identifier' && SHELL_METHODS.has(callee.callee.property.name)) {
          shouldAutoName = true;
        }
        if (shouldAutoName) {
          patches.push({
            start: node.init.start,
            end: node.init.end,
            open: '(globalThis.__TYPEGPU_AUTONAME__ ?? (a => a))(',
            close: `, ${JSON.stringify(varName)})`,
          });
        }
      }
      return;
    }
    if (isFnNode(node) && hasUseGpu(node)) {
      const fnForTinyest = { ...node, body: { ...node.body, body: node.body.body.slice(1) } };
      const res = transpileAcornFn(fnForTinyest);
      const fnName = (node.id && node.id.name) || parentName || undefined;
      const meta = `{v:${META_VERSION},name:${fnName ? JSON.stringify(fnName) : 'undefined'},ast:${embedJSON({ params: res.params, body: res.body })},externals:${externalsToString(res.externalNames)}}`;
      if (node.type === 'FunctionDeclaration' && node.id) {
        patches.push({
          start: node.start,
          end: node.end,
          open: `let ${node.id.name} = (($ => (globalThis.__TYPEGPU_META__ ??= new WeakMap()).set($.f = (`,
          close: `), ${meta}) && $.f)({}));`,
        });
      } else {
        patches.push({
          start: node.start,
          end: node.end,
          open: `(($ => (globalThis.__TYPEGPU_META__ ??= new WeakMap()).set($.f = (`,
          close: `), ${meta}) && $.f)({}))`,
        });
      }
      return;
    }
    if (node.type === 'CallExpression' && node.callee.type === 'CallExpression' &&
        node.callee.callee.type === 'MemberExpression' &&
        node.callee.callee.property.type === 'Identifier' &&
        SHELL_METHODS.has(node.callee.callee.property.name) &&
        node.arguments.length === 1) {
      walk(node.callee, undefined);
      walk(node.arguments[0], parentName);
      return;
    }
    for (const key of Object.keys(node)) {
      if (key === 'start' || key === 'end' || key === 'loc' || key === 'type') continue;
      walk(node[key], undefined);
    }
  }
  walk(ast, undefined);
  if (!patches.length) return src;

  const edits = [];
  for (let i = 0; i < patches.length; i++) {
    const p = patches[i];
    edits.push({ pos: p.start, isClose: false, span: p.end - p.start, order: i, text: p.open });
    edits.push({ pos: p.end, isClose: true, span: p.end - p.start, order: i, text: p.close });
  }
  edits.sort((a, b) => {
    if (a.pos !== b.pos) return a.pos - b.pos;
    if (a.isClose !== b.isClose) return a.isClose ? -1 : 1;
    if (!a.isClose) return b.span - a.span || a.order - b.order;
    return a.span - b.span || b.order - a.order;
  });
  let out = '';
  let cursor = 0;
  for (const e of edits) {
    if (e.pos > cursor) out += src.slice(cursor, e.pos);
    out += e.text;
    cursor = e.pos;
  }
  if (cursor < src.length) out += src.slice(cursor);
  return out;
}
EOF
cat <<EOF > build.mjs
import * as esbuild from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';

const root = '$SRC';
const pkgJson = JSON.parse(fs.readFileSync(path.join(root, 'packages/typegpu/package.json'), 'utf8'));
const common = {
  bundle: true,
  format: 'esm',
  platform: 'neutral',
  target: 'es2022',
  mainFields: ['module', 'main'],
  nodePaths: [path.resolve('node_modules')],
  alias: {
    'tinyest': path.join(root, 'packages/tinyest/src/index.ts'),
    'tinyest-for-wgsl': path.join(root, 'packages/tinyest-for-wgsl/src/index.ts'),
  },
};

await esbuild.build({
  ...common,
  entryPoints: ['entry.mjs'],
  outfile: '$OUT/typegpu.mjs',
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

await esbuild.build({
  ...common,
  entryPoints: ['transform_entry.mjs'],
  outfile: '$OUT/transform.mjs',
});
EOF
node build.mjs
node --input-type=module -e "import fs from 'node:fs'; import { d, std } from '$OUT/typegpu.mjs';
  const ok = k => /^[A-Za-z_\$][\\w\$]*$/.test(k);
  fs.writeFileSync('$OUT/data.mjs', 'import { d } from \"typegpu\";\nexport const { ' + Object.keys(d).filter(ok).join(', ') + ' } = d;\nexport default d;\n');
  fs.writeFileSync('$OUT/std.mjs', 'import { std } from \"typegpu\";\nexport const { ' + Object.keys(std).filter(ok).join(', ') + ' } = std;\nexport default std;\n');"
cp "$SRC/LICENSE" "$OUT/LICENSE"
rm -rf "$WORK"
