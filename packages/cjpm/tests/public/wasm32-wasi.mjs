// cjpm consumer suite for WASI Preview 1 commands and reactors.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const [cjpmArg, workArg] = process.argv.slice(2);
assert(cjpmArg && workArg, 'usage: wasm32-wasi.mjs <cjpm> <new-work-dir>');
const cjpm = path.resolve(cjpmArg), work = path.resolve(workArg);
assert(!fs.existsSync(work) || fs.readdirSync(work).length === 0, 'use a new empty work directory');
const home = process.env.CANGJIE_HOME;
const wasiStd = path.join(home ?? '', 'modules/wasm32_wasi_cjnative/std');
assert(home && fs.existsSync(path.join(wasiStd, 'std.core.cjo')), 'CANGJIE_HOME must include wasm32_wasi_cjnative');
const sdkNode = path.join(home, 'tools/bin/node');
const node = fs.existsSync(sdkNode) ? sdkNode : process.execPath;
const REL = 'target/wasm32-unknown-wasi/release';
// node flags cjpm passes to the runner (WasmRunner.command); direct-runner cases use the same set.
const NODE_FLAGS = ['--no-warnings', '--no-turbo-fast-api-calls'];

function write(file, text) { fs.mkdirSync(path.dirname(file), {recursive: true}); fs.writeFileSync(file, text); }
function module(name, type, deps, file, src) {
  const d = deps.map(x => `  ${x} = { path = "../${x}" }\n`).join('');
  write(path.join(work, name, 'cjpm.toml'), `[package]\n  cjc-version = "1.0.0"\n  name = "${name}"\n  version = "1.0.0"\n  output-type = "${type}"\n` + (d ? `\n[dependencies]\n${d}` : ''));
  write(path.join(work, name, 'src', file), src);
}
module('mathlib', 'static', [], 'fib.cj', 'package mathlib\n\npublic func fib(n: Int64): Int64 {\n    var a = 0\n    var b = 1\n    for (_ in 0..n) {\n        let t = a + b\n        a = b\n        b = t\n    }\n    return a\n}\n');
module('app', 'executable', ['mathlib'], 'main.cj', 'package app\n\nimport mathlib.fib\n\nmain(): Int64 {\n    let f = fib(10)\n    let g = fib(9)\n    println("fib(10)=${f} fib(9)=${g}")\n    return f + g - 60\n}\n');
module('zero', 'executable', ['mathlib'], 'main.cj', 'package zero\n\nimport mathlib.fib\n\nmain(): Int64 {\n    println("fib(10)=${fib(10)}")\n    return 0\n}\n');
module('twice', 'static', [], 'twice.cj', 'macro package twice\n\nimport std.ast.*\n\npublic macro Twice(input: Tokens): Tokens {\n    return quote(($input) + ($input))\n}\n');
module('appm', 'executable', ['twice'], 'main.cj', 'package appm\n\nimport twice.Twice\n\nmain(): Int64 {\n    println("twice(21)=${@Twice(21)}")\n    return 0\n}\n');
module('derived', 'executable', [], 'main.cj', 'package derived\n\nimport std.deriving.*\n\n@Derive[ToString]\nclass Point {\n    Point(let x: Int64, let y: Int64) {}\n}\n\nmain(): Int64 {\n    println("derived=${Point(3, 4)}")\n    return 0\n}\n');
module('athrow', 'executable', [], 'main.cj', 'package athrow\n\nmain(): Int64 {\n    throw Exception("boom")\n}\n');
module('reactor', 'dynamic', ['mathlib'], 'lib.cj', `package reactor
import mathlib.fib
@C
public func answer(): Int32 { Int32(fib(9)) }
`);

const results = [];
function run(name, dir, args, {env = {}, expectRc, expect}) {
  const p = spawnSync(args[0], args.slice(1), {cwd: path.join(work, dir), encoding: 'utf8', env: {...process.env, ...env}, maxBuffer: 16 << 20});
  const text = ((p.stdout ?? '') + (p.stderr ?? '')).replace(/\x1b\[[0-9;]*m/g, '');
  const pass = p.error === undefined && p.status === expectRc && expect.test(text);
  results.push({name, rc: p.status, expectRc, expect: String(expect), pass, tail: text.slice(-400)});
}
const sha = f => fs.existsSync(f) ? spawnSync('sha256sum', [f], {encoding: 'utf8'}).stdout.slice(0, 64) : null;
function fileCase(name, file, magic) {
  const ok = fs.existsSync(file) && fs.readFileSync(file).subarray(0, 4).toString('hex') === magic;
  results.push({name, rc: ok ? 0 : 1, expectRc: 0, expect: `${path.relative(work, file)} magic ${magic}`, pass: ok, tail: ''});
}

run('build-wasm32-wasi', 'app', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /cjpm build success/});
fileCase('artifact-main.wasm', path.join(work, 'app', REL, 'bin/main.wasm'), '0061736d');
fileCase('artifact-libmathlib.a', path.join(work, 'app', REL, 'mathlib/libmathlib.a'), '213c6172');
const first = sha(path.join(work, 'app', REL, 'bin/main.wasm'));
run('run-nonzero-like-native', 'app', [cjpm, 'run', '--target', 'wasm32-wasi', '--skip-build'], {expectRc: 1, expect: /fib\(10\)=55 fib\(9\)=34/});
run('runner-exact-status', 'app', [node, ...NODE_FLAGS, `${REL}/cjpm-wasi-runner.mjs`, `${REL}/bin/main.wasm`], {expectRc: 29, expect: /fib\(10\)=55/});
run('run-zero', 'zero', [cjpm, 'run', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /cjpm run finished/});
for (const alias of ['wasm32-wasip1', 'wasm32-unknown-wasi', 'wasm32-unknown-wasip1']) {
  fs.rmSync(path.join(work, 'app', 'target'), {recursive: true, force: true});
  run(`build-${alias}`, 'app', [cjpm, 'build', '--target', alias], {expectRc: 0, expect: /cjpm build success/});
  const s = sha(path.join(work, 'app', REL, 'bin/main.wasm'));
  results.push({name: `alias-${alias}-same-artifact`, rc: s === first ? 0 : 1, expectRc: 0, expect: `sha ${first}`, pass: s !== null && s === first, tail: String(s)});
}
for (const t of ['wasm32-unknown-unknown', 'wasm32-wasip4', 'wasm64-wasi', 'wasm32-unknown-emscripten', 'wasm32-wasi-threads']) {
  run(`reject-${t}`, 'app', [cjpm, 'build', '--target', t], {expectRc: 1, expect: new RegExp(`wasm target '${t}' is not supported`)});
}
run('run-rejects-non-wasm-target', 'app', [cjpm, 'run', '--target', 'aarch64-unknown-linux-gnu'], {expectRc: 1, expect: /supports wasm32-wasi and wasm32-js targets/});
if (fs.existsSync(path.join(wasiStd, 'std.unittest.cjo'))) {
  write(path.join(work, 'mathlib', 'src', 'fib_test.cj'),
    'package mathlib\nimport std.unittest.*\nimport std.unittest.testmacro.*\n@Test\nfunc fibonacci(): Unit { @Expect(fib(9), 34) }\n');
  run('run-wasi-tests', 'mathlib', [cjpm, 'test', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /fibonacci/});
} else {
  run('test-needs-wasm-std.unittest', 'app', [cjpm, 'test', '--target', 'wasm32-wasi'], {expectRc: 1, expect: /needs std\.unittest built for wasm32-wasi/});
  run('bench-needs-wasm-std.unittest', 'app', [cjpm, 'bench', '--target', 'wasm32-wasi'], {expectRc: 1, expect: /needs std\.unittest built for wasm32-wasi/});
}
run('build-target-dir', 'app', [cjpm, 'build', '--target', 'wasm32-wasi', '--target-dir', path.join(work, 'tdir')], {expectRc: 0, expect: /cjpm build success/});
fileCase('target-dir-artifact', path.join(work, 'tdir', 'wasm32-unknown-wasi/release/bin/main.wasm'), '0061736d');
run('run-missing-node-override', 'app', [cjpm, 'run', '--target', 'wasm32-wasi', '--skip-build'], {env: {CJPM_WASM_NODE: '/nonexistent/node'}, expectRc: 1, expect: /CJPM_WASM_NODE='\/nonexistent\/node' does not exist/});
// cjpm runs node with --no-turbo-fast-api-calls (V8 SIGSEGV in the WASI fd_write fast API on large memories); a shim records argv.
const shim = path.join(work, 'node-shim.sh'), argvLog = path.join(work, 'node-shim.argv');
write(shim, `#!/bin/sh\nprintf '%s\\n' "$@" > '${argvLog}'\nexec '${node}' "$@"\n`); fs.chmodSync(shim, 0o755);
run('run-node-flags', 'app', [cjpm, 'run', '--target', 'wasm32-wasi', '--skip-build'], {env: {CJPM_WASM_NODE: shim}, expectRc: 1, expect: /fib\(10\)=55 fib\(9\)=34/});
const argv = fs.existsSync(argvLog) ? fs.readFileSync(argvLog, 'utf8').split('\n') : [];
const flagsOk = NODE_FLAGS.every((f, i) => argv[i] === f) && /cjpm-wasi-runner\.mjs$/.test(argv[NODE_FLAGS.length] ?? '');
results.push({name: 'run-node-argv-fast-api-off', rc: flagsOk ? 0 : 1, expectRc: 0, expect: `argv starts ${NODE_FLAGS.join(' ')} <runner.mjs>`, pass: flagsOk, tail: argv.slice(0, 4).join(' ')});
const toml = path.join(work, 'app', 'cjpm.toml'), original = fs.readFileSync(toml, 'utf8');
const withToml = (extra, fn) => { fs.writeFileSync(toml, original + extra); try { fn(); } finally { fs.writeFileSync(toml, original); } };
withToml('\n[profile.build]\n  lto = "full"\n', () => run('reject-lto', 'app', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 1, expect: /profile\.build\.lto' \(LTO\) is not supported/}));
withToml('\n[target.wasm32-wasi]\n  compile-macros-for-target = "all"\n', () => run('reject-compile-macros-for-target', 'app', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 1, expect: /compile-macros-for-target' in .* is not supported/}));
withToml('\n[target.wasm32-wasi]\n  compile-option = "--wasm32-wasi-suite-no-such-option"\n', () => run('alias-target-section-applied', 'app', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 1, expect: /invalid option: '--wasm32-wasi-suite-no-such-option'/}));
for (const [a, b] of [['wasm32-wasi', 'wasm32-unknown-wasi'], ['wasm32-wasip1', 'wasm32-wasi']]) {
  withToml(`\n[target.${a}]\n  compile-option = "-O2"\n\n[target.${b}]\n  compile-option = "-O2"\n`, () => run(`reject-two-sections-${a}+${b}`, 'app', [cjpm, 'build', '--target', 'wasm32-wasi'],
    {expectRc: 1, expect: /all configure wasm32-unknown-wasi; keep exactly one of these sections/}));
}
const libToml = path.join(work, 'mathlib', 'cjpm.toml'), libOriginal = fs.readFileSync(libToml, 'utf8');
fs.writeFileSync(libToml, libOriginal.replace('output-type = "static"', 'output-type = "dynamic"'));
run('link-dynamic-dependency-as-static', 'app', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /cjpm build success/});
fileCase('dynamic-dependency-archive', path.join(work, 'app', REL, 'mathlib/libmathlib.a'), '213c6172');
run('build-reactor', 'reactor', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /cjpm build success/});
fileCase('reactor-module', path.join(work, 'reactor', REL, 'reactor/reactor.wasm'), '0061736d');
write(path.join(work, 'reactor', 'embed.mjs'), `
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {WASI} from 'node:wasi';
const wasi = new WASI({version: 'preview1', args: [], env: {}, preopens: {}});
const {instance} = await WebAssembly.instantiate(await readFile('${REL}/reactor/reactor.wasm'), wasi.getImportObject());
assert.equal(typeof instance.exports._initialize, 'function');
assert.equal(instance.exports._start, undefined);
wasi.initialize(instance);
assert.equal(instance.exports.answer(), 34);
console.log('reactor initialized and returned 34');
`);
run('initialize-reactor', 'reactor', [node, ...NODE_FLAGS, 'embed.mjs'], {expectRc: 0, expect: /reactor initialized and returned 34/});
fs.writeFileSync(libToml, libOriginal);
// Newer WASI runtimes report uncaught exceptions and exit 1. Older runtimes trap.
const uncaught = /An exception has occurred:\s*Exception: boom/;
run('runtime-exception-explicit', 'athrow', [cjpm, 'run', '--target', 'wasm32-wasi'], {expectRc: 1, expect: /throwing an exception|An exception has occurred:\s*Exception: boom/});
const reported = uncaught.test(results.at(-1).tail);
run('runtime-exception-status', 'athrow', [node, ...NODE_FLAGS, `${REL}/cjpm-wasi-runner.mjs`, `${REL}/bin/main.wasm`], {expectRc: reported ? 1 : 134, expect: reported ? uncaught : /throwing an exception/});

// Exercise the trap contract independently of the language runtime.
// (module (memory (export "memory") 1) (func (export "_start") unreachable))
write(path.join(work, 'athrow', 'trap.wasm'), Buffer.from(
  '0061736d01000000010401600000030201000503010001071302066d656d6f72790200065f737461727400000a05010300000b', 'hex'));
run('wasm-trap-status', 'athrow', [node, ...NODE_FLAGS, `${REL}/cjpm-wasi-runner.mjs`, 'trap.wasm'], {expectRc: 134, expect: /wasm trap: unreachable/});
// workspace: members build into one target dir; like native workspaces, `run` needs --name.
write(path.join(work, 'ws', 'cjpm.toml'), '[workspace]\n  members = ["app", "mathlib"]\n');
const noTarget = root => f => !path.relative(root, f).split(path.sep).includes('target');
for (const m of ['app', 'mathlib']) fs.cpSync(path.join(work, m), path.join(work, 'ws', m), {recursive: true, filter: noTarget(path.join(work, m))});
fs.writeFileSync(path.join(work, 'ws', 'app', 'cjpm.toml'), fs.readFileSync(path.join(work, 'app', 'cjpm.toml'), 'utf8'));
run('workspace-build', 'ws', [cjpm, 'build', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /cjpm build success/});
fileCase('workspace-artifact-app.wasm', path.join(work, 'ws', REL, 'bin/app.wasm'), '0061736d');
run('workspace-run-name', 'ws', [cjpm, 'run', '--target', 'wasm32-wasi', '--skip-build', '--name', 'app'], {expectRc: 1, expect: /fib\(10\)=55 fib\(9\)=34/});
// build.cj is compiled for the host with --cfg target=<canonical triple>.
fs.cpSync(path.join(work, 'zero'), path.join(work, 'scripted'), {recursive: true, filter: noTarget(path.join(work, 'zero'))});
write(path.join(work, 'scripted', 'build.cj'), 'import std.fs.*\nimport std.process.Process\n\n@When[target == "wasm32-unknown-wasi"]\nfunc which(): String { "wasm32-unknown-wasi" }\n\n@When[target != "wasm32-unknown-wasi"]\nfunc which(): String { "other" }\n\nfunc stagePreBuild(): Int64 {\n    File.writeTo("script-target.txt", which().toArray())\n    0\n}\n\nmain(): Int64 {\n    match (Process.current.arguments[0]) {\n        case "pre-build" => stagePreBuild()\n        case _ => 0\n    }\n}\n');
fs.writeFileSync(path.join(work, 'scripted', 'cjpm.toml'), fs.readFileSync(path.join(work, 'zero', 'cjpm.toml'), 'utf8').replace('name = "zero"', 'name = "scripted"'));
fs.writeFileSync(path.join(work, 'scripted', 'src', 'main.cj'), fs.readFileSync(path.join(work, 'zero', 'src', 'main.cj'), 'utf8').replace('package zero', 'package scripted'));
run('build-script-run', 'scripted', [cjpm, 'run', '--target', 'wasm32-wasi'], {expectRc: 0, expect: /cjpm run finished/});
const marker = path.join(work, 'scripted', 'script-target.txt');
const seen = fs.existsSync(marker) ? fs.readFileSync(marker, 'utf8') : 'MISSING';
results.push({name: 'build-script-sees-canonical-target', rc: seen === 'wasm32-unknown-wasi' ? 0 : 1, expectRc: 0, expect: 'script-target.txt == wasm32-unknown-wasi', pass: seen === 'wasm32-unknown-wasi', tail: seen});
// User macros compile for the host and expand for wasm32-wasi via host-module .cjo fallback
// (and continue to work when target std.ast.cjo is also present).
run('macro-compiles-for-host', 'appm', [cjpm, 'build', '-V', '--target', 'wasm32-wasi'], {
  expectRc: 0,
  expect: /(?=[\s\S]*Compiling package .twice.:(?:(?!--target)[^\n])*--compile-macro)(?=[\s\S]*Compiling package .appm.:[^\n]*--target=wasm32-unknown-wasi)/,
});
run('macro-runs-on-wasi', 'appm', [cjpm, 'run', '--target', 'wasm32-wasi', '--skip-build'], {
  expectRc: 0,
  expect: /twice\(21\)=42/,
});
run('derive-macro-builds-for-wasi', 'derived', [cjpm, 'build', '--target', 'wasm32-wasi'], {
  expectRc: 0,
  expect: /cjpm build success/,
});
run('derive-macro-runs-on-wasi', 'derived', [cjpm, 'run', '--target', 'wasm32-wasi', '--skip-build'], {
  expectRc: 0,
  expect: /derived=Point\(x: 3, y: 4\)/,
});

fs.writeFileSync(path.join(work, 'results.json'), JSON.stringify({cjpm, home, results}, null, 2));
const failed = results.filter(r => !r.pass);
for (const r of results) console.log(`${r.pass ? 'PASS' : 'FAIL'} ${r.name}: rc=${r.rc} expect rc=${r.expectRc} ${r.expect}`);
console.log(`WASM32_WASI_FAILS=${failed.length} of ${results.length}`);
process.exit(failed.length === 0 ? 0 : 1);
