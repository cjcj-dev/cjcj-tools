#!/usr/bin/env zx
// Usage: zx low-level.mjs <cjhead> <new-work-dir>, with CANGJIE_HOME set. Checks the header output for module assembly,
// ABI and layout annotations, JavaScript exports, local signatures and declarations written by macros.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';

const [binary, work] = process.argv.slice(-2).map(arg => path.resolve(arg));
assert(!fs.existsSync(work), 'use a new work directory');
fs.mkdirSync(work, {recursive: true});
const fixtures = path.join(path.dirname(fileURLToPath(import.meta.url)), 'fixtures');
const exec = (file, args) => spawnSync(file, args, {encoding: 'utf8', cwd: work});
const results = [];
function check(label, body) {
  try { body(); results.push({label, pass: true}); } catch (error) { results.push({label, pass: false, error: String(error.message).slice(0, 600)}); }
  console.log((results.at(-1).pass ? 'PASS ' : 'FAIL ') + label + (results.at(-1).pass ? '' : ': ' + results.at(-1).error.split('\n')[0]));
}
function head(name, args = [], input = path.join(fixtures, name)) {
  const out = path.join(work, name), run = exec(binary, ['-i', input, '-o', out, ...args]);
  assert.equal(run.status, 0, run.stdout + run.stderr);
  return fs.readFileSync(path.join(out, 'api.cj.d'), 'utf8');
}

check('annotations stay and module assembly is omitted', () => {
  const text = head('low-level');
  for (const kept of ['@C[align: 64]', '@C[packed]', '@RuntimeFn', 'visible']) assert(text.includes(kept), kept);
  assert.doesNotMatch(text, /globalAsm|cjhead_asm_marker|hidden/);
});
check('local signatures follow --enable-local-mode', () => {
  const input = path.join(work, 'local-input');
  fs.mkdirSync(input);
  fs.writeFileSync(path.join(input, 'api.cj'), `package locals
public class Box {}
public func plain(value: Box): Unit {}
public func optional(value: Box @ local?): Unit {}
public func borrowed(value: Box @ local!): Unit {}
`);
  const text = head('locals', ['--enable-local-mode'], input);
  assert.match(text, /func plain\(value: Box\)/);
  assert.doesNotMatch(text, /func (optional|borrowed)/);
});
check('JavaScript exports need the wasm32-js target', () => {
  assert.match(head('wasm-js', ['--target', 'wasm32-js']), /@JSExport\s+public func add\(a: Int32, b: Int32\): Int32/);
  assert.notEqual(exec(binary, ['-i', path.join(fixtures, 'wasm-js'), '-o', path.join(work, 'host')]).status, 0);
  assert.match(exec(binary, ['-i', path.join(fixtures, 'wasm-js'), '--target', 'bogus']).stdout, /Unsupported target: bogus/);
});
check('declarations written by a macro keep their signatures', () => {
  const macros = path.join(work, 'macros');
  fs.mkdirSync(macros);
  const compiled = exec(path.join(process.env.CANGJIE_HOME, 'bin/cjc'), ['--compile-macro', '-p', path.join(fixtures, 'asm-macro-def'), '--output-dir', macros]);
  assert.equal(compiled.status, 0, compiled.stdout + compiled.stderr);
  const library = path.join(macros, fs.readdirSync(macros).find(name => name.startsWith('lib-macro_')));
  const text = head('asm-macro-use', ['--import-path', macros, '--macro-path', library]);
  assert.match(text, /public func expanded\(\): Int64/);
  assert.match(text, /public func generated\(text!: String = "a \\"quoted\\" value"\): String/);
  assert.doesNotMatch(text, /globalAsm|cjhead_expanded_marker|747474/);
});
fs.writeFileSync(path.join(work, 'assertions.json'), JSON.stringify(results, null, 2));
console.log(`${results.filter(r => r.pass).length}/${results.length} passed`);
process.exitCode = results.every(r => r.pass) ? 0 : 1;
