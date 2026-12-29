// POSIX, with the native and WASI SDK active. Use a fresh directory.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';

const [cjpm, work] = process.argv.slice(2).map(p => path.resolve(p));
const sdk = process.env.CANGJIE_HOME;
assert(cjpm && work && sdk && !fs.existsSync(work));
function write(file, text) {
  fs.mkdirSync(path.dirname(file), {recursive: true});
  fs.writeFileSync(file, text);
}
function pkg(root, name, type, source, deps = [], options = '') {
  write(root + '/' + name + '/cjpm.toml', '[package]\nname = "' + name + '"\nversion = "1.0.0"\n' +
    'cjc-version = "1.2.0"\noutput-type = "' + type + '"\n' + options + '\n[dependencies]\n' +
    deps.map(dep => dep + ' = { path = "../' + dep + '" }\n').join(''));
  write(root + '/' + name + '/src/main.cj', source);
}
function run(cwd, command, args = [], env = {}) {
  const result = spawnSync(command, args, {cwd, encoding: 'utf8', timeout: 90000, env: {...process.env, ...env}});
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  return result.stdout + result.stderr;
}

// Force deterministic timestamp collisions without depending on the clock.
// Freeze library interfaces so the only evidence of edits is in the link inputs.
const wrapper = work + '/freeze.mjs';
write(wrapper, `#!${process.execPath}
import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
const [cjc, ...args] = process.argv.slice(2);
const out = args.find(x => x.startsWith('--output-dir='))?.split('=')[1];
const result = spawnSync(cjc, args, {stdio: 'inherit'});
if (!result.status && out) {
  for (const name of fs.readdirSync(out)) {
    const file = path.join(out, name);
    if (!fs.statSync(file).isFile()) continue;
    if (name.endsWith('.cjo')) {
      if (fs.existsSync(file + '.original')) fs.copyFileSync(file + '.original', file);
      else fs.copyFileSync(file, file + '.original');
    }
    fs.utimesSync(file, 1700000000, 1700000000);
  }
}
process.exit(result.status ?? 1);
`);
fs.chmodSync(wrapper, 0o755);
for (const split of [false, true]) {
  const root = work + '/native-' + split, app = root + '/app';
  const build = () => run(app, cjpm, ['build', '-i', '-V', '-j', '2'], {CJPM_CJC_WRAPPER: wrapper});
  const output = () => run(app, app + '/target/release/bin/main').trim();
  const leaf = value => pkg(root, 'leaf', 'static', 'package leaf\npublic func value(): Int64 { ' + value + ' }\n');
  const macro = value => pkg(root, 'gen', 'static', 'macro package gen\nimport std.ast.*\n' +
    'public macro Number(input: Tokens): Tokens { quote(' + value + ') }\n');
  leaf(10);
  macro(1);
  pkg(root, 'app', 'executable', 'package app\nimport leaf.*\nimport gen.*\n' +
    'main(): Int64 { println(value() + @Number(0)); 0 }\n', ['leaf', 'gen']);
  fs.appendFileSync(app + '/cjpm.toml', '\n[profile.build]\ncompile-pipeline-parallel = ' + split + '\n');
  const log = build();
  assert.equal(log.includes('--output-type=obj'), split);
  assert.equal(output(), '11');
  assert.doesNotMatch(build(), /Compiling package/);
  leaf(20);
  build();
  assert.equal(output(), '21');
  macro(2);
  build();
  assert.equal(output(), '22');
  assert.doesNotMatch(build(), /Compiling package/);
  console.log('PASS fixed timestamps, split =', split);
}

// A private SDK view lets us change only a guest input without touching the SDK.
const home = work + '/sdk', modules = home + '/modules/wasm32_wasi_cjnative';
fs.cpSync(sdk + '/modules/wasm32_wasi_cjnative', modules, {recursive: true});
for (const dir of ['', '/modules']) {
  for (const entry of fs.readdirSync(sdk + dir)) {
    const file = dir + '/' + entry;
    if (!fs.existsSync(home + file)) fs.symlinkSync(sdk + file, home + file);
  }
}
for (const jobs of [1, 4]) {
  const root = work + '/mixed-' + jobs;
  write(root + '/cjpm.toml', '[workspace]\nmembers = ["app", "guest"]\n');
  pkg(root, 'leaf', 'static', 'package leaf\npublic func number(): Int64 { 42 }\n');
  pkg(root, 'shared', 'static', 'package shared\nimport leaf.*\npublic func value(): Int64 { number() }\n', ['leaf']);
  pkg(root, 'app', 'executable', 'package app\nimport shared.*\nmain(): Int64 { println(value()); 0 }\n', ['shared']);
  pkg(root, 'guest', 'compiler-plugin', 'package guest\nimport shared.*\nmain(): Int64 { value() - 42 }\n',
    ['shared'], 'plugin-target = "wasm"\nplugin-id = "guest"\n');
  const build = () => run(root, cjpm, ['build', '-i', '-V', '-j', String(jobs)], {CANGJIE_HOME: home});
  const log = build();
  for (const name of ['shared', 'leaf']) {
    for (const dir of ['release', 'wasm32-unknown-wasi/release']) {
      assert(fs.existsSync(root + '/target/' + dir + '/' + name + '/lib' + name + '.a'), log);
    }
  }
  assert.equal(run(root, root + '/target/release/bin/app').trim(), '42');
  assert.equal(fs.readFileSync(root + '/target/guest.wasm').subarray(0, 4).toString('hex'), '0061736d');
  assert.doesNotMatch(build(), /Compiling package/);
  write(modules + '/marker-' + jobs, 'guest SDK edit');
  const changed = build().split('\n').filter(line => line.includes('Compiling package'));
  assert(changed.some(line => line.includes('`guest`')));
  assert(changed.some(line => line.includes('`shared`')));
  assert(changed.every(line => line.includes('--target=wasm32-unknown-wasi')), changed.join('\n'));
  console.log('PASS mixed workspace, jobs =', jobs);
}
