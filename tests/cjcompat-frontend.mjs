import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {createFrontend} from './fixtures/cjcompat-frontend.mjs';

const root = fs.mkdtempSync(path.join(process.env.RELEASE_EVIDENCE_TEST_ROOT ?? os.tmpdir(), 'cjcompat-frontend-'));
const producer = fileURLToPath(new URL('../packages/cjcompat/build/build.mjs', import.meta.url));
const source = path.join(root, 'compiler');
const sdk = path.join(root, 'sdk');
const libs = path.join(root, 'libs');
const sha = createFrontend(source, libs);
const marker = path.join(root, 'compiler-reached');
fs.mkdirSync(path.join(sdk, 'bin'), {recursive: true});
for (const file of ['shim.o', 'config.o', 'libLLVM.so']) fs.writeFileSync(path.join(root, file), '');

// Stop at the compiler boundary, after input validation and metadata recording.
fs.writeFileSync(path.join(sdk, 'bin/cjc'), `#!/usr/bin/env node
require('node:fs').writeFileSync(process.env.CJCOMPAT_FRONTEND_TEST_MARKER, JSON.stringify(process.argv));
process.exit(73);
`, {mode: 0o755});

const commands = [];
function build(label, ref, expectedError) {
  const dir = path.join(root, label);
  fs.rmSync(marker, {force: true});
  const args = [producer, 'build', '--sdk', sdk, '--compiler-source', source, '--compiler-libs', libs,
    '--shim', path.join(root, 'shim.o'), '--llvm', path.join(root, 'libLLVM.so'),
    '--runtime-config', path.join(root, 'config.o'), '--build-dir', dir];
  if (ref !== undefined) args.push('--frontend-ref', ref);
  const result = spawnSync(process.execPath, args, {
    encoding: 'utf8', env: {...process.env, GIT_CEILING_DIRECTORIES: root, CJCOMPAT_FRONTEND_TEST_MARKER: marker},
  });
  commands.push({label, argv: [process.execPath, ...args], rc: result.status, signal: result.signal});
  fs.writeFileSync(path.join(root, label + '.stdout'), result.stdout ?? '');
  fs.writeFileSync(path.join(root, label + '.stderr'), result.stderr ?? '');
  fs.writeFileSync(path.join(root, 'commands.json'), JSON.stringify(commands, null, 2));
  assert.ifError(result.error);
  assert.equal(result.status, expectedError ? 1 : 73, label + ': ' + result.stderr);
  assert.equal(fs.existsSync(marker), !expectedError, label);
  if (expectedError) {
    assert.match(result.stderr, expectedError);
  } else {
    const facts = JSON.parse(fs.readFileSync(path.join(dir, 'inputs.json')));
    assert.equal(facts.compilerRevision, sha);
    assert.equal(facts.compilerSource, source);
  }
}

build('explicit-match', sha);
build('default');
build('mismatch', '0'.repeat(40), /frontend revision mismatch/);
build('short', sha.slice(0, 7), /full source commit/);
fs.renameSync(source + '/.git', source + '/.git-held');
try {
  build('archive', sha, /frontend must be a Git checkout/);
} finally {
  fs.renameSync(source + '/.git-held', source + '/.git');
}
const schema = path.join(source, 'schema/CjoFormat.fbs');
fs.renameSync(schema, schema + '.held');
try {
  build('missing-schema', sha, /unsupported frontend: missing schema\/CjoFormat\.fbs/);
} finally {
  fs.renameSync(schema + '.held', schema);
}
build('restored-match', sha);
console.log('CJCOMPAT_FIXED_SOURCE_MATCH_REJECT_RESTORE_PASS ' + root);
