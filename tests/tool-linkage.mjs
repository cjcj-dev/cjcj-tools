import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '..');
const tools = execFileSync(process.execPath, ['build.mjs', 'list'], {cwd: root, encoding: 'utf8'}).trim().split('\n');
const library = /(?:-l(?:['"]\s*,\s*['"]|\s*)|lib)(?:(?:std)?c\+\+|LLVM)/i;
const backend = /\bcodegen(?:@cjcj|['"])|cjselfhost_llvmshim\.o|cjc_llvm_backend\.o|libcjcj-llvm-passes/i;
const legacyFlatbuffers = /flatbuffers\.cjo|third_party[/\\]flatbuffers/i;

function checkConfigs() {
  const configs = ['cjpm.toml', 'build.mjs', 'packages/lsp/server/cjpm.toml', 'packages/lsp/protocol/cjpm.toml',
    'packages/cjprof/tests/recorder-status.mjs'];
  for (const name of tools) {
    const dir = `packages/${name}`;
    configs.push(`${dir}/cjpm.toml`);
    if (fs.existsSync(`${root}/${dir}/cjpm.toml.in`)) configs.push(`${dir}/cjpm.toml.in`);
  }
  for (const dir of ['packages/build', ...tools.map(name => `packages/${name}/build`)]) {
    for (const file of fs.readdirSync(path.join(root, dir))) {
      if (file.endsWith('.mjs') && !file.endsWith('.test.mjs')) configs.push(`${dir}/${file}`);
    }
  }
  const violations = [];
  for (const file of configs) {
    const text = fs.readFileSync(path.join(root, file), 'utf8');
    const hit = text.match(library) ?? text.match(backend) ?? text.match(legacyFlatbuffers);
    if (hit) violations.push(`${file}: ${hit[0]}`);
  }
  assert.equal(violations.length, 0, violations.join('\n'));
  console.log(`Checked ${configs.length} tool build configs`);
}

function checkElf(file) {
  const dynamic = execFileSync('readelf', ['-d', file], {encoding: 'utf8', env: {...process.env, LC_ALL: 'C'}});
  const needed = dynamic.split('\n').filter(line => line.includes('(NEEDED)'));
  assert.ok(needed.length, `Missing DT_NEEDED entries: ${file}`);
  console.log(file, needed.join('\n'));
  for (const line of needed) assert.doesNotMatch(line, library, `${file}: ${line}`);
}

checkConfigs();
// The workspace uses package names; the public installer uses command names.
if (path.resolve(process.argv[1]) === import.meta.filename && process.argv.length > 2) {
  const [layout, dir] = process.argv.slice(2);
  assert.ok(dir && ['--bin-dir', '--prefix'].includes(layout), 'Expected --bin-dir DIR or --prefix DIR');
  for (const tool of tools) {
    const binary = tool === 'lsp' ? 'cangjie-lsp' : tool;
    const pkg = {lsp: 'cangjie_lsp', 'cjtrace-recover': 'cjtrace_recover'}[tool] ?? tool;
    checkElf(layout === '--bin-dir' ? path.resolve(dir, pkg) : path.resolve(dir, tool, 'bin', binary));
  }
  if (layout === '--prefix') {
    for (const lib of ['libcjprof-cangjie.so', 'libcjprof-jni.so']) checkElf(path.resolve(dir, 'cjprof/lib', lib));
  }
}
