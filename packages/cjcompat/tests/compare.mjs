// Usage: node compare.mjs <cjcompat> <new-work-dir>, with CANGJIE_HOME set to an SDK of the same CJO version.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [binary, work] = process.argv.slice(-2).map(arg => path.resolve(arg));
assert(!fs.existsSync(work), 'use a new work directory');
const sdk = process.env.CANGJIE_HOME;
const modules = path.join(sdk, 'modules', fs.readdirSync(path.join(sdk, 'modules')).find(name => !name.startsWith('wasm32')));
const exec = (file, args) => { const run = spawnSync(file, args, {encoding: 'utf8'}); return {rc: run.status, text: run.stdout + run.stderr}; };
function library(name, source) {
  const dir = path.join(work, name);
  fs.mkdirSync(path.join(dir, 'src'), {recursive: true});
  fs.writeFileSync(path.join(dir, 'src/lib.cj'), 'package lib\n' + source);
  const run = exec(path.join(sdk, 'bin/cjc'), ['-p', path.join(dir, 'src'), '--output-type=staticlib', '--output-dir', dir]);
  assert.equal(run.rc, 0, run.text);
  return path.join(dir, 'lib.cjo');
}
const compare = (before, after) => exec(binary, ['--old', before, '--new', after, '--import-path', modules]);
let failed = 0;
function check(label, body) {
  try { body(); console.log('PASS ' + label); } catch (error) { failed++; console.log('FAIL ' + label + ': ' + String(error.message).split('\n')[0]); }
}
const leaf = 'public func leaf(x: Int64): Int64 { x + 1 }\n';
const base = library('base', leaf);
const compatible = run => { assert.equal(run.rc, 0, run.text); assert.match(run.text, /Compatible!/); };

check('identical libraries are compatible', () => compatible(compare(base, base)));
check('module assembly and inline assembly are not part of the interface', () => {
  const assembly = library('assembly', 'global_asm!("cjcompat_marker:", "ret")\n' +
    'func fence(): Unit { unsafe { asm!("nop") } }\n' + leaf);
  compatible(compare(base, assembly));
  compatible(compare(assembly, base));
});
check('@RuntimeFn keeps the Cangjie calling convention', () => {
  const runtime = library('runtime', '@RuntimeFn\n' + leaf);
  compatible(compare(base, runtime));
  compatible(compare(runtime, base));
});
check('a changed return type is reported', () => {
  const run = compare(base, library('result', leaf.replace('): Int64 { x + 1 }', '): Int32 { Int32(x) }')));
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /return/i);
});
check('an added interface function is judged by its default implementation', () => {
  const plain = library('interface', 'public interface I { func first(): Int64\nfunc last(): Int64 }\n');
  const abstracted = library('interface-abstract', 'public interface I { func first(): Int64\nfunc added(): Int64\nfunc last(): Int64 }\n');
  const defaulted = library('interface-default', 'public interface I { func first(): Int64\nfunc added(): Int64 { 1 }\nfunc last(): Int64 }\n');
  assert.match(compare(plain, abstracted).text, /without a default implementation/);
  assert.doesNotMatch(compare(plain, defaulted).text, /without a default implementation/);
});
process.exitCode = failed ? 1 : 0;
