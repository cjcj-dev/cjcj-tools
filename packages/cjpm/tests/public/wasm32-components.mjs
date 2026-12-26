#!/usr/bin/env zx
// Usage: zx wasm32-components.mjs <cjpm> <new-work-dir>, with CANGJIE_HOME set. A recording cjc stands in for the
// compiler, so the checks need no WASI Preview 2 or 3 libraries.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [cjpm, work] = process.argv.slice(-2).map(arg => path.resolve(arg));
assert(!fs.existsSync(work), 'use a new work directory');
const sdk = process.env.CANGJIE_HOME, home = path.join(work, 'sdk'), log = path.join(work, 'argv.jsonl');
const write = (file, text) => { fs.mkdirSync(path.dirname(file), {recursive: true}); fs.writeFileSync(file, text); };
fs.mkdirSync(home, {recursive: true});
for (const name of fs.readdirSync(sdk)) if (name !== 'bin') fs.symlinkSync(path.join(sdk, name), path.join(home, name));
write(path.join(home, 'bin/cjc'), `#!/usr/bin/env node
const fs = require('fs'), path = require('path');
const args = process.argv.slice(2);
if (args.some(arg => ['-v', '--version', '-h', '--help', '--scan-dependency'].includes(arg))) {
  const run = require('child_process').spawnSync(${JSON.stringify(path.join(sdk, 'bin/cjc'))}, args, {stdio: 'inherit'});
  process.exit(run.status);
}
fs.appendFileSync(${JSON.stringify(log)}, JSON.stringify(args) + '\\n');
const value = name => { const i = args.findIndex(arg => arg === name || arg.startsWith(name + '='));
  return i < 0 ? undefined : args[i].includes('=') ? args[i].slice(name.length + 1) : args[i + 1]; };
const out = value('--output-dir') ?? '.', file = value('-o') ?? value('--output') ?? 'main', pkg = value('-p') ?? value('--package');
fs.mkdirSync(out, {recursive: true});
fs.writeFileSync(path.join(out, file), 'x');
for (const name of ['demo', 'demo.sub']) if (pkg === undefined || (name === 'demo.sub') === pkg.endsWith('sub')) fs.writeFileSync(path.join(out, name + '.cjo'), 'x');
`);
fs.chmodSync(path.join(home, 'bin/cjc'), 0o755);

let count = 0;
function build(args, manifest = '') {
  const project = path.join(work, 'project' + ++count);
  write(path.join(project, 'cjpm.toml'), `[package]\nname = "demo"\nversion = "1.0.0"\ncjc-version = "1.0.0"\noutput-type = "executable"\n${manifest}`);
  write(path.join(project, 'src/main.cj'), 'package demo\nimport demo.sub.*\nmain(): Int64 { value() }\n');
  write(path.join(project, 'src/sub/sub.cj'), 'package demo.sub\npublic func value(): Int64 { 0 }\n');
  write(path.join(project, 'demo.wit'), 'package demo:demo;\nworld app {}\n');
  write(path.join(project, 'adapter.wasm'), 'adapter');
  write(path.join(project, 'default.profdata'), 'profile');
  fs.rmSync(log, {force: true});
  const invoke = (extra = []) => spawnSync(cjpm, ['build', '-V', ...args, ...extra], {cwd: project, encoding: 'utf8',
    env: {...process.env, CANGJIE_HOME: home, PATH: path.join(home, 'bin') + ':' + process.env.PATH}});
  const calls = () => fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n').map(line => JSON.parse(line))
    .filter(args => args.length > 1) : []; // A single argument is cjpm probing for the obj output type.
  const run = invoke();
  return {project, rc: run.status, text: run.stdout + run.stderr, calls: calls(), again() { fs.rmSync(log, {force: true}); const next = invoke(); return {rc: next.status, calls: calls()}; }};
}
const results = [];
function check(label, body) {
  try { body(); results.push({label, pass: true}); } catch (error) { results.push({label, pass: false, error: String(error.message).slice(0, 600)}); }
  console.log((results.at(-1).pass ? 'PASS ' : 'FAIL ') + label + (results.at(-1).pass ? '' : ': ' + results.at(-1).error.split('\n')[0]));
}
const succeed = run => { assert.equal(run.rc, 0, run.text); assert(run.calls.length >= 2, 'both packages compiled'); return run; };
const product = run => run.calls.find(args => args.includes('--output-type=exe')), library = run => run.calls.find(args => args.includes('--output-type=staticlib'));

for (const [alias, triple] of [['wasm32-wasip2', 'wasm32-unknown-wasip2'], ['wasm32-wasip3', 'wasm32-unknown-wasip3']]) {
  for (const target of [alias, triple]) check('target ' + target, () => {
    const run = succeed(build(['--target', target]));
    for (const args of run.calls) assert(args.includes('--target=' + triple));
    assert(fs.existsSync(path.join(run.project, 'target', triple, 'release')), 'one output directory for all spellings');
    assert.match(product(run).join(' '), /\.wasm/);
  });
  check('manifest section for ' + alias, () => {
    const run = succeed(build(['--target', triple], `[target.${alias}]\ncompile-option = "--cfg section=on"\n`));
    assert(product(run).includes('section=on'));
  });
}
check('Preview 1 stays wasm32-unknown-wasi', () => {
  for (const args of succeed(build(['--target', 'wasm32-wasip1'])).calls) assert(args.includes('--target=wasm32-unknown-wasi'));
});
check('Wasm feature options reach every package', () => {
  const flags = ['--wasm-async', '--wasm-jspi', '--wasm-stack-switching', '--wasm-wide-arithmetic', '--wasm-fp16'];
  for (const args of succeed(build(['--target', 'wasm32-wasip3', ...flags])).calls) for (const flag of flags) assert(args.includes(flag), flag);
});
check('component options reach only the product', () => {
  const run = succeed(build(['--target', 'wasm32-wasip2', '--wasm-wit', 'demo.wit', '--wasm-world=app', '--wasm-adapter', 'adapter.wasm']));
  const real = file => fs.realpathSync(path.join(run.project, file));
  for (const flag of ['--wasm-wit=' + real('demo.wit'), '--wasm-world=app', '--wasm-adapter=' + real('adapter.wasm')]) {
    assert(product(run).includes(flag), flag);
    assert(!library(run).includes(flag), 'library got ' + flag);
  }
});
check('editing the WIT file rebuilds the product', () => {
  const run = succeed(build(['-i', '--target', 'wasm32-wasip2', '--wasm-wit', 'demo.wit']));
  assert.equal(run.again().calls.length, 0, 'unchanged inputs');
  fs.appendFileSync(path.join(run.project, 'demo.wit'), '// changed\n');
  assert(run.again().calls.some(args => args.includes('--output-type=exe')), 'changed WIT');
});
check('host options reach every package', () => {
  const run = succeed(build(['--freestanding', '--runtime-abi', 'cangjie', '--target-features=+sse4.2', '--diff-opt', '--pgo-use', 'default.profdata']));
  for (const args of run.calls) for (const flag of ['--freestanding', '--runtime-abi=cangjie', '--target-features=+sse4.2', '--diff-opt',
    '--pgo-use=' + fs.realpathSync(path.join(run.project, 'default.profdata'))]) assert(args.includes(flag), flag);
});
check('--pgo-gen takes only a joined value', () => {
  for (const args of succeed(build(['--pgo-gen', '--freestanding'])).calls) assert(args.includes('--pgo-gen') && args.includes('--freestanding'));
  for (const args of succeed(build(['--pgo-gen=out.profraw'])).calls) assert(args.includes('--pgo-gen=out.profraw'));
});
for (const [args, message] of [
  [['--target', 'wasm32-wasip4'], /wasm32-wasip4.*not supported.*wasm32-wasip3/],
  [['--wasm-jspi'], /'--wasm-jspi' requires a Wasm target/],
  [['--target', 'wasm32-wasip2', '--wasm-async'], /only supported for wasm32-wasip3/],
  [['--target', 'wasm32-wasip2', '--wasm-threads'], /'--wasm-threads' is not supported/],
  [['--target', 'wasm32-wasip1', '--wasm-wit', 'demo.wit'], /requires a component target/],
  [['--target', 'wasm32-wasip2', '--wasm-world', 'app'], /'--wasm-world' requires '--wasm-wit'/],
  [['--target', 'wasm32-wasip2', '--wasm-wit', 'missing.wit'], /missing\.wit' does not exist/],
  [['--target', 'wasm32-wasip2', '--wasm-wit'], /'--wasm-wit' option needs a value/],
  [['--target', 'wasm32-wasip2', '--pgo-gen'], /'--pgo-gen' is not supported for Wasm/],
  [['--runtime-abi', 'other'], /invalid '--runtime-abi' value 'other'/],
]) check('reject ' + args.join(' '), () => {
  const run = build(args);
  assert.notEqual(run.rc, 0); assert.match(run.text, message); assert.equal(run.calls.length, 0, 'nothing compiled');
});
write(path.join(work, 'assertions.json'), JSON.stringify(results, null, 2) + '\n');
const failed = results.filter(row => !row.pass).length;
console.log(`${results.length - failed}/${results.length} passed`);
process.exit(failed ? 1 : 0);
