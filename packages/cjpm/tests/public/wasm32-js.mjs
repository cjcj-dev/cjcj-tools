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

function run(name, dir, args, expected, pattern) {
  check(name, () => {
    const [command, ...argv] = args;
    const result = spawnSync(command, argv, {
      cwd: path.join(work, dir), encoding: 'utf8', maxBuffer: 16 << 20,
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
  project('api', 'dynamic', `
import provider.current
@JSExport
public func answer(): Int32 { current() }
`, '\n[target.wasm32-js.dependencies]\nprovider = { path = "../provider" }\n');
  const product = `${release}/api/api`;
  write('api/consume.mjs', `
import assert from 'node:assert/strict';
import init, {answer} from './${product}.mjs';
await init();
assert.equal(answer(), Number(process.argv[2]));
console.log('provider returned', answer());
`);
  run('build-js-library', 'api', [cjpm, ...build], 0, /cjpm build success/);
  const files = suffix => path.join(work, 'api', `${product}${suffix}`);
  check('wasm-adapter-and-declarations', () => {
    assert.equal(fs.readFileSync(files('.wasm')).subarray(0, 4).toString('hex'), '0061736d');
    assert.match(fs.readFileSync(files('.d.mts'), 'utf8'), /\banswer\b/);
    assert.match(fs.readFileSync(files('.mjs'), 'utf8'), /\.providers\//);
    const lib = path.join(work, 'api', release, 'provider/libprovider.a');
    assert.equal(fs.readFileSync(lib).subarray(0, 8).toString(), '!<arch>\n');
    assert(fs.existsSync(path.join(path.dirname(lib), 'provider.cjo')));
  });
  let packagedHelper;
  check('packaged-relative-provider-and-helper', () => {
    const providers = files('.providers');
    const packageDir = fs.readdirSync(providers).find(entry => fs.existsSync(path.join(providers, entry, 'clock.mjs')));
    assert(packageDir, 'expected the dependency provider under a package-specific directory');
    packagedHelper = path.join(providers, packageDir, 'helpers/clock-base.mjs');
    assert.equal(fs.readFileSync(packagedHelper, 'utf8'), 'export const value = 41;\n');
  });
  run('consume-js-library', 'api', [process.execPath, 'consume.mjs', '41'], 0, /provider returned 41/);
  const mtimes = () => ['.wasm', '.mjs', '.d.mts'].map(ext => fs.statSync(files(ext), {bigint: true}).mtimeNs);
  let originalMtimes;
  check('snapshot-product', () => { originalMtimes = mtimes(); });
  run('unchanged-build', 'api', [cjpm, ...build], 0, /cjpm build success/);
  check('unchanged-build-keeps-products', () => assert.deepEqual(mtimes(), originalMtimes));

  const sourceHelper = path.join(work, 'provider/helpers/clock-base.mjs');
  const originalTime = fs.statSync(sourceHelper);
  write('provider/helpers/clock-base.mjs', 'export const value = 42;\n');
  fs.utimesSync(sourceHelper, originalTime.atime, originalTime.mtime);
  run('rebuild-changed-asset', 'api', [cjpm, ...build], 0, /Compiling package `provider`/);
  run('consume-repackaged-asset', 'api', [process.execPath, 'consume.mjs', '42'], 0, /provider returned 42/);

  for (const [name, file] of [['adapter', files('.mjs')], ['declaration', files('.d.mts')], ['provider-file', packagedHelper]]) {
    check(`delete-${name}`, () => fs.unlinkSync(file));
    run(`rebuild-missing-${name}`, 'api', [cjpm, ...build], 0, /Compiling package `api`/);
    check(`restore-${name}`, () => assert(fs.existsSync(file)));
  }

  project('app', 'executable', 'main(): Int64 { println("JS_APP_EXECUTED"); 0 }\n');
  run('run-js', 'app', [cjpm, 'run', '--target', target], 0, /JS_APP_EXECUTED/);
  run('run-js-alias-skip-build', 'app', [cjpm, 'run', '--target', 'wasm32-unknown-js', '--skip-build'], 0, /JS_APP_EXECUTED/);
  check('app-has-no-provider-directory', () => {
    const bin = path.join(work, 'app', release, 'bin');
    assert(fs.existsSync(path.join(bin, 'main.mjs')));
    assert(!fs.existsSync(path.join(bin, 'main.providers')));
  });
  check('sdk-unittest-layout', () => assert(fs.existsSync(path.join(std, 'std.unittest.cjo')),
    'SDK must include the JavaScript std.unittest to run guest tests'));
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
