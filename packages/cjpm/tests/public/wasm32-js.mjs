// cjpm consumer suite for JavaScript Wasm products and their companion files.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const [cjpmArg, workArg, mode] = process.argv.slice(2);
assert(cjpmArg && workArg && (!mode || mode === '--paths-only'),
  'usage: node wasm32-js.mjs <cjpm> <new-work-dir> [--paths-only]');
const cjpm = path.resolve(cjpmArg);
const work = path.resolve(workArg);
assert(!fs.existsSync(work) || fs.readdirSync(work).length === 0, 'use a new empty work directory');
const target = 'wasm32-js';
const build = ['build', '--target', target, '-i', '-V'];
const release = 'target/wasm32-js/release';
const results = [];

function write(file, value) {
  const absolute = path.join(work, file);
  fs.mkdirSync(path.dirname(absolute), {recursive: true});
  fs.writeFileSync(absolute, value);
}

function project(name, type, source, settings = '') {
  write(`${name}/cjpm.toml`, `[package]
name = "${name}"
version = "1.0.0"
cjc-version = "1.0.0"
output-type = "${type}"
${settings}`);
  write(`${name}/src/lib.cj`, `package ${name}\n${source}`);
}

function check(name, body) {
  try {
    body();
    results.push({name, pass: true});
  } catch (error) {
    results.push({name, pass: false, error: String(error.stack ?? error)});
  }
}

function run(name, dir, args, expected, pattern, env = {}) {
  check(name, () => {
    const [command, ...argv] = args;
    const result = spawnSync(command, argv, {
      cwd: path.join(work, dir), encoding: 'utf8', maxBuffer: 16 << 20, env: {...process.env, ...env},
    });
    const output = `${result.stdout ?? ''}${result.stderr ?? ''}`.replace(/\x1b\[[0-9;]*m/g, '');
    write(`logs/${name}.log`, `${JSON.stringify({args, status: result.status, signal: result.signal})}\n${output}`);
    assert.ifError(result.error);
    assert.equal(result.status, expected, output);
    assert.match(output, pattern);
  });
}

const nativeMain = 'main(): Int64 { println("PATH_CONTROL"); 0 }\n';
write('invalid-sibling/helper.mjs', 'export const outside = 1;\n');
write('invalid/helper.mjs', 'export const local = 1;\n');
fs.symlinkSync('../invalid-sibling', path.join(work, 'invalid/linked-directory'), 'dir');
fs.symlinkSync('../invalid-sibling/helper.mjs', path.join(work, 'invalid/linked-file.mjs'), 'file');
const invalidAssets = [
  ['parent-traversal', '../invalid-sibling/helper.mjs', /escapes package root/],
  ['absolute-path', path.join(work, 'invalid-sibling/helper.mjs'), /escapes package root/],
  ['symlink-directory', 'linked-directory/helper.mjs', /escapes package root/],
  ['symlink-file', 'linked-file.mjs', /escapes package root/],
  ['missing-asset', 'missing.mjs', /existing regular file/],
  ['directory-asset', 'src', /existing regular file/],
];
for (const [name, asset, diagnostic] of invalidAssets) {
  project('invalid', 'executable', nativeMain, `\n[target.${target}]\njs-assets = [${JSON.stringify(asset)}]\n`);
  run(name, 'invalid', [cjpm, ...build], 1, new RegExp(`js-assets.*${diagnostic.source}`));
}
run('native-path-control', 'invalid', [cjpm, 'run'], 0, /PATH_CONTROL/);
for (const command of ['build', 'run', 'test']) {
  run(`reject-native-${command}-wasm-threads`, 'invalid', [cjpm, command, '--wasm-threads'],
    1, /'--wasm-threads' requires a Wasm target/);
}
run('reject-native-cross-wasm-threads', 'invalid',
  [cjpm, 'build', '--target', 'aarch64-unknown-linux-gnu', '--wasm-threads'],
  1, /'--wasm-threads' requires a Wasm target/);

if (mode !== '--paths-only') {
  const sdk = process.env.CANGJIE_HOME ?? '';
  const std = path.join(sdk, 'modules/wasm32_js_cjnative/std');
  check('sdk-layout', () => assert(fs.existsSync(path.join(std, 'std.core.cjo')), 'SDK must include wasm32_js_cjnative'));

  project('provider', 'dynamic', `
@JS[module: "./clock.mjs"]
foreign func ticks(): Int32
public func current(): Int32 { ticks() }
`, '\n[target.wasm32-js]\njs-assets = ["./helpers//clock-base.mjs"]\n');
  write('provider/clock.mjs', 'import {value} from "./helpers/clock-base.mjs";\nexport function ticks() { return value; }\n');
  write('provider/helpers/clock-base.mjs', 'export const value = 41;\n');
  project('middle', 'static', `
import provider.current
public func readClock(): Int32 { current() }
`, '\n[target.wasm32-js.dependencies]\nprovider = { path = "../provider" }\n');
  const apiDependencies = '\n[target.wasm32-js.dependencies]\nmiddle = { path = "../middle" }\n';
  project('api', 'dynamic', `
import middle.readClock
@JSExport
public func answer(): Int32 { readClock() }
`, apiDependencies + "\n[profile.build]\ncompile-pipeline-parallel = true\n");
  const product = `${release}/api/api`;
  write('api/consume.mjs', `
import assert from 'node:assert/strict';
import init, {answer} from './${product}.mjs';
await init();
assert.equal(answer(), Number(process.argv[2]));
console.log('provider returned', answer());
`);
  const apiRelease = path.join(work, 'api', release);
  const providerCjo = path.join(apiRelease, 'provider/provider.cjo');
  // Keep the provider CJO and middle products byte- and timestamp-stable during the asset edits.
  write('compiler-bin/cjc', `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const {spawnSync, execFileSync} = require('node:child_process');
const args = process.argv.slice(2);
const outputArg = args.find(arg => arg.startsWith('--output-dir='))?.slice('--output-dir='.length);
const output = outputArg && path.resolve(outputArg);
const root = process.env.CJPM_CONTRACT_STABLE_DEPS;
const filenames = root && output === path.join(root, 'provider') ? ['provider.cjo']
  : root && output === path.join(root, 'middle') ? ['middle.cjo', 'libmiddle.a'] : [];
const saved = filenames.map(file => path.join(output, file)).filter(file => fs.existsSync(file));
for (const file of saved) execFileSync('cp', ['-p', file, file + '.saved']);
let result;
try {
  result = spawnSync('cjc', args, {
    stdio: 'inherit', env: {...process.env, PATH: process.env.CJPM_CONTRACT_ORIGINAL_PATH},
  });
} finally {
  for (const file of saved) fs.renameSync(file + '.saved', file);
}
if (result.error) throw result.error;
process.exitCode = result.status ?? 1;
`);
  fs.chmodSync(path.join(work, 'compiler-bin/cjc'), 0o755);
  const compilerEnv = {
    PATH: path.join(work, 'compiler-bin') + path.delimiter + process.env.PATH,
    CJPM_CONTRACT_ORIGINAL_PATH: process.env.PATH,
  };
  const stableCjoEnv = {...compilerEnv, CJPM_CONTRACT_STABLE_DEPS: apiRelease};
  const snapshotCjo = () => ({
    mtime: fs.statSync(providerCjo, {bigint: true}).mtimeNs,
    bytes: fs.readFileSync(providerCjo),
  });
  run('build-js-library', 'api', [cjpm, ...build], 0, /cjpm build success/, compilerEnv);
  const files = suffix => path.join(work, 'api', `${product}${suffix}`);
  check('wasm-adapter-and-declarations', () => {
    assert.equal(fs.readFileSync(files('.wasm')).subarray(0, 4).toString('hex'), '0061736d');
    assert.match(fs.readFileSync(files('.d.mts'), 'utf8'), /\banswer\b/);
    assert.match(fs.readFileSync(files('.mjs'), 'utf8'), /\.providers\//);
    for (const dep of ['middle', 'provider']) {
      const dir = path.join(apiRelease, dep);
      assert.equal(fs.readFileSync(path.join(dir, `lib${dep}.a`)).subarray(0, 8).toString(), '!<arch>\n');
      assert(fs.existsSync(path.join(dir, `${dep}.cjo`)));
    }
  });
  function providerHelper(providers) {
    const packageDir = fs.readdirSync(providers).find(entry => fs.existsSync(path.join(providers, entry, 'clock.mjs')));
    assert(packageDir, 'expected the dependency provider under a package-specific directory');
    return path.join(providers, packageDir, 'helpers/clock-base.mjs');
  }
  let packagedHelper;
  check('packaged-relative-provider-and-helper', () => {
    packagedHelper = providerHelper(files('.providers'));
    assert.equal(fs.readFileSync(packagedHelper, 'utf8'), 'export const value = 41;\n');
  });
  run('consume-js-library', 'api', [process.execPath, 'consume.mjs', '41'], 0, /provider returned 41/);
  const mtimes = () => ['.wasm', '.mjs', '.d.mts'].map(ext => fs.statSync(files(ext), {bigint: true}).mtimeNs);
  let originalMtimes;
  check('snapshot-product', () => { originalMtimes = mtimes(); });
  run('unchanged-build', 'api', [cjpm, ...build], 0, /cjpm build success/, compilerEnv);
  check('unchanged-build-keeps-products', () => assert.deepEqual(mtimes(), originalMtimes));

  const archive = path.join(apiRelease, 'provider/libprovider.a');
  for (const [name, locate] of [
    ['archive-manifest', () => archive + '.wasm-js-exports'],
    ['archive-provider', () => providerHelper(archive + '.providers')],
  ]) {
    check(`delete-${name}`, () => fs.unlinkSync(locate()));
    run(`rebuild-missing-${name}`, 'api', [cjpm, ...build], 0, /Compiling package `provider`/, compilerEnv);
    check(`restore-${name}`, () => assert(fs.existsSync(locate())));
  }

  function editAsset(value) {
    const sourceHelper = path.join(work, 'provider/helpers/clock-base.mjs');
    const originalTime = fs.statSync(sourceHelper);
    write('provider/helpers/clock-base.mjs', `export const value = ${value};\n`);
    fs.utimesSync(sourceHelper, originalTime.atime, originalTime.mtime);
  }
  let buildCjo;
  check('snapshot-build-provider-cjo', () => { buildCjo = snapshotCjo(); });
  editAsset(42);
  run('rebuild-changed-transitive-asset', 'api', [cjpm, ...build],
    0, /(?=[\s\S]*Compiling package `provider`)(?=[\s\S]*Compiling package `api`)/, stableCjoEnv);
  check('build-provider-cjo-unchanged', () => assert.deepEqual(snapshotCjo(), buildCjo));
  run('consume-repackaged-asset', 'api', [process.execPath, 'consume.mjs', '42'], 0, /provider returned 42/);

  for (const [name, file] of [['manifest', files('.wasm.wasm-js-exports')],
    ['adapter', files('.mjs')], ['declaration', files('.d.mts')], ['provider-file', packagedHelper]]) {
    check(`delete-${name}`, () => fs.unlinkSync(file));
    run(`rebuild-missing-${name}`, 'api', [cjpm, ...build], 0, /Compiling package `api`/, compilerEnv);
    check(`restore-${name}`, () => assert(fs.existsSync(file)));
  }

  run('consume-restored-api', 'api', [process.execPath, 'consume.mjs', '42'], 0, /provider returned 42/);

  project('app', 'executable', 'main(): Int64 { println("JS_APP_EXECUTED"); 0 }\n');
  run('run-js', 'app', [cjpm, 'run', '--target', target], 0, /JS_APP_EXECUTED/);
  run('run-js-alias-skip-build', 'app', [cjpm, 'run', '--target', 'wasm32-unknown-js', '--skip-build'], 0, /JS_APP_EXECUTED/);
  check('app-has-no-provider-directory', () => {
    const bin = path.join(work, 'app', release, 'bin');
    assert(fs.existsSync(path.join(bin, 'main.mjs')));
    assert(!fs.existsSync(path.join(bin, 'main.providers')));
  });
  run('cache-js-app', 'app', [cjpm, ...build], 0, /cjpm build success/);
  for (const suffix of ['.wasm.wasm-js-exports', '.mjs', '.d.mts']) {
    const file = path.join(work, 'app', release, 'bin/main' + suffix);
    check('delete-app' + suffix, () => fs.unlinkSync(file));
    run('rebuild-app' + suffix, 'app', [cjpm, ...build], 0, /Compiling package `app`/);
    check('restore-app' + suffix, () => assert(fs.existsSync(file)));
  }
  check('sdk-unittest-layout', () => assert(fs.existsSync(path.join(std, 'std.unittest.cjo')),
    'SDK must include the JavaScript std.unittest to run guest tests'));
  project('api', 'static', 'import middle.readClock\npublic func answer(): Int32 { readClock() }\n', apiDependencies);
  write('api/src/lib_test.cj', `package api
import std.unittest.*
import std.unittest.testmacro.*
@Test
func transitiveProviderTest(): Unit { @Expect(answer() > 0, true) }
`);
  const test = ['test', '--target', target, '-i', '-V', '--no-run'];
  const testFinished = /Finished `test` profile compilation/;
  const testProduct = path.join(work, 'api', release, 'unittest_bin/api');
  const readTestHelper = () => fs.readFileSync(providerHelper(testProduct + '.providers'), 'utf8');
  const testMtime = () => fs.statSync(testProduct + '.wasm', {bigint: true}).mtimeNs;
  run('test-js-transitive-provider', 'api', [cjpm, ...test], 0, testFinished, compilerEnv);
  let testCjo, originalTestMtime;
  check('test-product-contains-provider', () => {
    assert.equal(readTestHelper(), 'export const value = 42;\n');
    testCjo = snapshotCjo();
    originalTestMtime = testMtime();
  });
  run('unchanged-transitive-test', 'api', [cjpm, ...test], 0, testFinished, compilerEnv);
  check('unchanged-test-keeps-product', () => assert.equal(testMtime(), originalTestMtime));
  editAsset(43);
  // Warm the production cache without building api's test, so only the test fingerprint sees the edit.
  run('warm-transitive-production-cache', 'api', [cjpm, ...test, '--module', 'provider'],
    0, /Compiling package `provider`/, stableCjoEnv);
  check('warm-build-leaves-api-test-untouched', () => {
    assert.equal(testMtime(), originalTestMtime);
    assert.equal(readTestHelper(), 'export const value = 42;\n');
  });
  run('test-changed-transitive-asset', 'api', [cjpm, ...test], 0,
    /^(?![\s\S]*Compiling package `provider`)[\s\S]*Finished `test` profile compilation/, stableCjoEnv);
  check('test-provider-cjo-unchanged', () => assert.deepEqual(snapshotCjo(), testCjo));
  check('test-repackages-transitive-asset', () => {
    assert.equal(readTestHelper(), 'export const value = 43;\n');
    assert.notEqual(testMtime(), originalTestMtime);
  });
  write('app/src/lib_test.cj', `package app
import std.unittest.*
import std.unittest.testmacro.*
@Test
func guestTest(): Unit { @Expect(2 + 3, 5) }
`);
  run('run-js-tests', 'app', [cjpm, 'test', '--target', target], 0, /guestTest/);
}

write('results.json', JSON.stringify(results, null, 2));
for (const {name, pass, error} of results) console.log(pass ? `PASS ${name}` : `FAIL ${name}\n${error}`);
const failed = results.filter(result => !result.pass).length;
console.log(`WASM32_JS_FAILS=${failed} of ${results.length}`);
process.exitCode = failed === 0 ? 0 : 1;
