// Usage: node build.mjs --frontend <compiler-source> [--script <build.mjs>]. Checks that the builder accepts the
// supplied frontend by its content and reports every unusable input. Nothing is compiled.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {spawnSync} from 'node:child_process';

const {values} = parseArgs({options: {frontend: {type: 'string'}, script: {type: 'string'}}});
const frontend = path.resolve(values.frontend);
const script = path.resolve(values.script ?? path.join(path.dirname(fileURLToPath(import.meta.url)), '../build/build.mjs'));
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'cjcompat-build-test-'));
const git = (cwd, ...args) => {
  const run = spawnSync('git', ['-c', 'user.name=test', '-c', 'user.email=test@localhost', ...args], {cwd, encoding: 'utf8'});
  assert.equal(run.status, 0, run.stderr);
  return run.stdout.trim();
};

// A checkout with the two files the builder inspects. Other failures are produced from copies of it.
function checkout(name, edit = {}) {
  const root = path.join(work, name);
  for (const file of ['schema/CjoFormat.fbs', 'packages/ast/src/DeclNodes.cj']) {
    fs.mkdirSync(path.dirname(path.join(root, file)), {recursive: true});
    fs.writeFileSync(path.join(root, file), (edit[file] ?? (text => text))(fs.readFileSync(path.join(frontend, file), 'utf8')));
  }
  git(root, 'init', '-q'); git(root, 'add', '.'); git(root, 'commit', '-q', '-m', 'frontend');
  return root;
}
const attempt = args => {
  const run = spawnSync(process.execPath, [script, 'build', '--sdk', work, '--llvm', path.join(work, 'none'), '--build-dir', path.join(work, 'out'), ...args], {encoding: 'utf8'});
  assert.notEqual(run.status, 0);
  return run.stdout + run.stderr;
};
let failed = 0;
function check(label, body) {
  try { body(); console.log('PASS ' + label); } catch (error) { failed++; console.log('FAIL ' + label + ': ' + String(error.message).split('\n')[0]); }
}
try {
  const good = checkout('good');
  check('any revision with a supported schema is accepted', () => assert.match(attempt(['--frontend', good]), /frontend library is not built: .*ast@cjcj\.cjo/));
  check('--compiler-source is an alias', () => assert.match(attempt(['--compiler-source', good]), /frontend library is not built/));
  check('two different trees are rejected', () => assert.match(attempt(['--frontend', good, '--compiler-source', work]), /name different trees/));
  check('--frontend-ref asserts the revision', () => {
    assert.match(attempt(['--frontend', good, '--frontend-ref', '0'.repeat(40)]), new RegExp(`expected 0{40}, found ${git(good, 'rev-parse', 'HEAD')}`));
    assert.match(attempt(['--frontend', good, '--frontend-ref', git(good, 'rev-parse', 'HEAD')]), /frontend library is not built/);
  });
  check('an unversioned CJO schema is rejected', () => {
    const old = checkout('old-schema', {'schema/CjoFormat.fbs': text => text.replaceAll('CjoVersion', 'Unversioned')});
    assert.match(attempt(['--frontend', old]), /unsupported frontend: schema\/CjoFormat\.fbs has no CjoVersion/);
  });
  check('an AST without serialized body markers is rejected', () => {
    const old = checkout('old-ast', {'packages/ast/src/DeclNodes.cj': text => text.replaceAll('hasSerializedBody', 'removed')});
    assert.match(attempt(['--frontend', old]), /DeclNodes\.cj has no FuncBody\.hasSerializedBody/);
  });
} finally { fs.rmSync(work, {recursive: true, force: true}); }
process.exitCode = failed ? 1 : 0;
