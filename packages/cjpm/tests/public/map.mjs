#!/usr/bin/env node
// End-to-end CLI tests for `cjpm map [--json] [--cycles] [--hotspots]`.
// Usage: node map.mjs CJPM WORK_DIR
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const [cjpm, workArg] = process.argv.slice(2);
if (!cjpm || !workArg) throw Error('usage: map.mjs CJPM WORK_DIR');
const cjpmBin = path.resolve(cjpm);
const work = path.resolve(workArg);
const cjpmRepo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');

fs.rmSync(work, {recursive: true, force: true});
fs.mkdirSync(work, {recursive: true});

function run(args, cwd = work, extraEnv = {}) {
  const env = {...process.env, ...extraEnv};
  for (const k of ['CJCJ_LANG', 'LC_ALL', 'LC_MESSAGES', 'LANG']) {
    if (!(k in extraEnv)) delete env[k];
  }
  return spawnSync(cjpmBin, args, {cwd, env, encoding: 'utf8', maxBuffer: 8 * 1024 * 1024});
}

let passed = 0;
function test(name, fn) {
  fn();
  passed++;
  console.log(`PASS ${name}`);
}

test('map help text in English and Chinese with matching options', () => {
  const en = run(['map', '--help'], work, {CJCJ_LANG: 'en'});
  assert.equal(en.status, 0, en.stderr);
  assert.match(en.stdout, /Usage:\s+cjpm map/);
  assert.match(en.stdout, /--json/);
  assert.match(en.stdout, /--cycles/);
  assert.match(en.stdout, /--hotspots/);

  const zh = run(['map', '--help'], work, {CJCJ_LANG: 'zh'});
  assert.equal(zh.status, 0, zh.stderr);
  assert.match(zh.stdout, /用法：/);

  const options = s => [...s.matchAll(/^ {2}(-.*?) {2,}/gm)].map(m => m[1]);
  assert.deepEqual(options(zh.stdout), options(en.stdout));
  assert.ok(options(en.stdout).includes('--lang <auto|zh|en>'));
});

test('map on real cjpm repository produces valid JSON, DAG edges, zero cycles, and hotspots', () => {
  const r = run(['map', '--json', '--cycles', '--hotspots', '--limit', '5'], cjpmRepo);
  assert.equal(r.status, 0, r.stderr);
  const data = JSON.parse(r.stdout);
  assert.equal(data.workspace, 'cjpm');
  assert.ok(data.summary.packages >= 6, `expected >= 6 packages, got ${data.summary.packages}`);
  assert.ok(data.summary.files >= 50, `expected >= 50 files, got ${data.summary.files}`);
  assert.ok(data.summary.symbols >= 100, `expected >= 100 symbols, got ${data.summary.symbols}`);
  assert.ok(data.edges.length >= 5, `expected >= 5 edges, got ${data.edges.length}`);
  assert.deepEqual(data.cycles, []);
  assert.equal(data.hotspots.largestSymbols.length, 5);
  assert.equal(data.hotspots.complexSymbols.length, 5);
  assert.ok(data.hotspots.coupledPackages.length >= 5);
  assert.ok(data.edges.some(e => e.from === 'cjpm.command' && e.to === 'cjpm.implement'));
  assert.ok(data.symbols.some(s => s.pkg === 'cjpm.implement' && s.name === 'findTarjanCycles' && s.kind === 'func'));
});

test('map --package filter scopes output cleanly', () => {
  const r = run(['map', '--json', '-p', 'cjpm.util'], cjpmRepo);
  assert.equal(r.status, 0, r.stderr);
  const data = JSON.parse(r.stdout);
  assert.equal(data.packages.length, 1);
  assert.equal(data.packages[0].name, 'cjpm.util');
  assert.ok(data.symbols.every(s => s.pkg === 'cjpm.util'));
});

test('map resolves qualified imports only for the matching workspace organization', () => {
  const ws = path.join(work, 'qualified_ws');
  fs.mkdirSync(ws);
  fs.writeFileSync(path.join(ws, 'cjpm.toml'), '[workspace]\nmembers = ["a", "b"]\n');
  for (const name of ['a', 'b']) {
    fs.mkdirSync(path.join(ws, name, 'src'), {recursive: true});
    fs.writeFileSync(path.join(ws, name, 'cjpm.toml'),
      `[package]\nname = "${name}"\nversion = "1.0.0"\ncjc-version = "1.0.0"\noutput-type = "static"\n`);
  }
  fs.writeFileSync(path.join(ws, 'a/src/a.cj'), 'package a\nimport b.*\n');
  fs.writeFileSync(path.join(ws, 'b/src/b.cj'), 'package b\nimport vendor::a.*\n');
  function report() {
    const r = run(['map', '--json', '--cycles'], ws);
    assert.equal(r.status, 0, r.stderr);
    return JSON.parse(r.stdout);
  }
  const external = report();
  assert.deepEqual(external.edges.map(e => [e.from, e.to]), [['a', 'b']]);
  assert.deepEqual(external.cycles, []);

  fs.appendFileSync(path.join(ws, 'a/cjpm.toml'), 'organization = "vendor"\n');
  assert.deepEqual(report().cycles, [['a', 'b']]);

  fs.writeFileSync(path.join(ws, 'a/src/a.cj'), 'package vendor::a\nimport b.*\npublic func entry() {}\n');
  fs.writeFileSync(path.join(ws, 'b/src/b.cj'), 'package b\nimport vendor::a.entry\n');
  assert.deepEqual(report().cycles, [['b', 'vendor::a']]);
});

test('map on cyclic workspace detects Tarjan SCC cycles in JSON and compact text', () => {
  const ws = path.join(work, 'cyclic_ws');
  fs.mkdirSync(path.join(ws, 'mod_a/src/a'), {recursive: true});
  fs.mkdirSync(path.join(ws, 'mod_b/src/b'), {recursive: true});
  fs.mkdirSync(path.join(ws, 'mod_c/src/c'), {recursive: true});
  fs.writeFileSync(path.join(ws, 'cjpm.toml'), `[workspace]\nmembers = ["mod_a", "mod_b", "mod_c"]\n`);
  for (const name of ['mod_a', 'mod_b', 'mod_c']) {
    fs.writeFileSync(path.join(ws, name, 'cjpm.toml'),
      `[package]\ncjc-version = "1.0.0"\nname = "${name}"\nversion = "1.0.0"\noutput-type = "static"\n`);
  }
  fs.writeFileSync(path.join(ws, 'mod_a/src/a/a.cj'), `package mod_a.a
import mod_b.b.stepB
import mod_c.c.leafC

public func entryA(n: Int64): Int64 {
    if (n > 0 && n < 10) {
        return stepB(n) + leafC(n)
    }
    return 0
}
`);
  fs.writeFileSync(path.join(ws, 'mod_b/src/b/b.cj'), `package mod_b.b
import mod_a.a.entryA

public func stepB(n: Int64): Int64 {
    return entryA(n - 1)
}
`);
  fs.writeFileSync(path.join(ws, 'mod_c/src/c/c.cj'), `package mod_c.c
public func leafC(n: Int64): Int64 { return n }
`);
  fs.writeFileSync(path.join(ws, 'mod_c/src/c/c_test.cj'), `package mod_c.c
@Test
func testLeaf(): Unit {}
`);

  const jsonRun = run(['map', '--json', '--cycles', '--hotspots', '--no-tests'], ws);
  assert.equal(jsonRun.status, 0, jsonRun.stderr);
  const data = JSON.parse(jsonRun.stdout);
  assert.equal(data.summary.packages, 3);
  assert.equal(data.summary.files, 3);
  assert.equal(data.files.length, 3);
  assert.deepEqual(data.files[0].imports, ['mod_b.b.stepB', 'mod_c.c.leafC']);
  assert.equal(data.files[0].symbols, 1);
  assert.equal(data.summary.cycles, 1);
  assert.deepEqual(data.cycles, [['mod_a.a', 'mod_b.b']]);
  assert.equal(data.hotspots.complexSymbols[0].name, 'entryA');

  const textRun = run(['map', '--cycles', '--hotspots', '--no-tests'], ws);
  assert.equal(textRun.status, 0, textRun.stderr);
  assert.match(textRun.stdout, /cycles:\n  cycle: mod_a\.a, mod_b\.b/);
  assert.match(textRun.stdout, /hotspots\.largest_symbols:/);
  assert.match(textRun.stdout, /hotspots\.coupled_packages:/);
  assert.doesNotMatch(textRun.stdout, /cjpm map success/);
});

test('show supports qualified names, signatures, callers and test exclusion', () => {
  const ws = path.join(work, 'cyclic_ws');
  const sig = run(['show', 'mod_b.b.stepB', '--sig'], ws);
  assert.equal(sig.status, 0, sig.stderr);
  assert.equal(sig.stdout.trim(), 'public func stepB(n: Int64): Int64');
  const result = run(['show', '--json', 'stepB', '--callers'], ws);
  assert.equal(result.status, 0, result.stderr);
  const {definitions, callers} = JSON.parse(result.stdout);
  assert.equal(definitions[0].signature, sig.stdout.trim());
  assert.equal(definitions[0].line, 4);
  assert.deepEqual(callers.map(c => [c.qualified, c.line]), [['mod_a.a.entryA', 7]]);
  assert.match(run(['show', 'stepB', '--callers'], ws).stdout, /a.cj:7 mod_a.a.entryA/);
  assert.equal(run(['show', 'testLeaf'], ws).status, 0);
  for (const args of [[], ['testLeaf', '--no-tests'], ['missing'], ['a', 'b'], ['--bogus']]) {
    assert.equal(run(['show', ...args], ws).status, 1);
  }
});

test('map rejects invalid options cleanly', () => {
  assert.equal(run(['map', '--limit', '0'], cjpmRepo).status, 1);
  assert.equal(run(['map', '--limit', 'abc'], cjpmRepo).status, 1);
  assert.equal(run(['map', '--bogus'], cjpmRepo).status, 1);
  const empty = path.join(work, 'empty_dir');
  fs.mkdirSync(empty, {recursive: true});
  assert.equal(run(['map'], empty).status, 1);
});

console.log(JSON.stringify({tests: passed, passed}));
