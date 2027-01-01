// Run with the public build inputs and strace on Linux. Only edit the temporary fixture.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {parseArgs} from 'node:util';

const {values: {work, inputs}} = parseArgs({options: {work: {type: 'string'}, inputs: {type: 'string'}}});
assert(work && inputs, '--work and --inputs required');
const root = path.resolve(import.meta.dirname, '../../../..');
const source = path.resolve(work, 'source');
const build = path.resolve(work, 'build');
const staged = path.join(build, 'cjfmt/workspace');
fs.mkdirSync(work);
for (const file of ['build.mjs', 'packages/build', 'packages/cjfmt/build', 'packages/cjfmt/src']) {
  fs.cpSync(path.join(root, file), path.join(source, file), {recursive: true});
}

function compile(label, expected, ...args) {
  const trace = path.resolve(work, label + '.execve');
  execFileSync('strace', ['-f', '-s', '65536', '-e', 'trace=execve', '-o', trace,
    process.execPath, path.join(source, 'build.mjs'), 'build', '--tool', 'cjfmt',
    '--inputs', path.resolve(inputs), '--build-root', build, ...args], {cwd: source, stdio: 'inherit'});
  // Version and dependency probes are allowed even on a cache hit.
  const commands = fs.readFileSync(trace, 'utf8').split('\n').filter(line =>
    line.includes('execve(') && line.endsWith('= 0') && line.includes('/bin/cjc"') &&
    !line.includes('"--scan-dependency"') && !/\["[^"]+", "(?:-v|--output-type=obj)"\]/.test(line));
  assert.equal(commands.length > 0, expected, label);
}

const mtimes = () => ['src/Main.cj', 'frontend-binaries/parse@cjcj/parse@cjcj.cjo', 'cjpm.toml', 'cangjie-repo.toml']
  .map(file => fs.statSync(path.join(staged, file), {bigint: true}).mtimeNs);
compile('initial', true);
const before = mtimes();
const product = path.join(build, 'cjfmt/cjfmt');
const binary = fs.readFileSync(product);
compile('unchanged', false);
compile('explicit-release', false, '--', '--build-type', 'release', '--jobs', '4');
assert.deepEqual(mtimes(), before);
assert(fs.readFileSync(product).equals(binary), 'cache hit changed the executable');

const fixture = 'CacheInput.cj';
const file = path.join(source, 'packages/cjfmt/src', fixture);
const write = value => fs.writeFileSync(file, `package cjfmt\nfunc cacheInput(): Int64 { ${value} }\n`);
write(1);
compile('added', true);
write(2);
compile('modified', true);
write(1);
compile('restored', true);
compile('unchanged-after-restore', false);
fs.unlinkSync(file);
compile('deleted', true);
assert(!fs.existsSync(path.join(staged, 'src', fixture)), 'deleted input still staged');
compile('unchanged-after-delete', false);
