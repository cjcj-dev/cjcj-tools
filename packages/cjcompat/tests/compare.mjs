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
const compare = (before, after, extra = []) => exec(binary, ['--old', before, '--new', after, '--import-path', modules, ...extra]);
let failed = 0;
function check(label, body) {
  try { body(); console.log('PASS ' + label); } catch (error) { failed++; console.log('FAIL ' + label + ': ' + String(error.message).split('\n')[0]); }
}
const leaf = 'public func leaf(x: Int64): Int64 { x + 1 }\n';
const base = library('base', leaf);
const compatible = run => { assert.equal(run.rc, 0, run.text); assert.match(run.text, /Compatible!/); };

check('identical libraries are compatible', () => compatible(compare(base, base)));
check('module assembly and inline assembly are not part of the interface', () => {
  const assembly = library('assembly', 'globalAsm("cjcompat_marker:", "ret")\n' +
    'func fence(): Unit { unsafe { asm("nop") } }\n' + leaf);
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
check('distinct nominal generic types Box<T> and Other<T> are not equated', () => {
  const decls = 'public class Box<T> {}\npublic class Other<T> {}\n';
  const a = library('gen-box', decls + 'public func wrap<T>(x: Box<T>): Box<T> { x }\n');
  const b = library('gen-other', decls + 'public func wrap<T>(x: Other<T>): Other<T> { x }\n');
  const run = compare(a, b);
  assert.doesNotMatch(run.text, /Compatible!/);
});
check('deleting overload f(Int64) does not consume sibling f(Bool)', () => {
  const both = library('ovl-both', 'public func f(x: Int64): Int64 { x }\npublic func f(x: Bool): Bool { x }\n');
  const onlyBool = library('ovl-bool', 'public func f(x: Bool): Bool { x }\n');
  const run = compare(both, onlyBool);
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /deleted/i);
  assert.doesNotMatch(run.text, /parameter type/i);
});
check('exhaustive enum growing from 256 to 257 only triggers exhaustive rule', () => {
  const ctors = n => Array.from({length: n}, (_, i) => `C${i}`).join(' | ');
  const e256 = library('enum-256', `public enum E { ${ctors(256)} }\n`);
  const e257 = library('enum-257', `public enum E { ${ctors(257)} }\n`);
  const run = compare(e256, e257);
  assert.match(run.text, /exhaustive enum/i);
  assert.doesNotMatch(run.text, /non-exhaustive enum/i);
});
check('public type alias losing public access is reported', () => {
  const pub = library('alias-pub', 'public type Num = Int64\n');
  const priv = library('alias-priv', 'type Num = Int64\n');
  const run = compare(pub, priv, ['--api']);
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /type alias/i);
});
check('appending defaulted ctor param still reports dropped default in API mode', () => {
  const a = library('ctor-def-a', 'public class C { public init(x!: Int64 = 1) {} }\n');
  const b = library('ctor-def-b', 'public class C { public init(x!: Int64, y!: Int64 = 2) {} }\n');
  const run = compare(a, b, ['--api']);
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /default/i);
});
check('reordering named parameters still reports dropped default in API mode', () => {
  const a = library('named-reord-a', 'public func fn(x!: Int64 = 1, y!: Int64 = 2): Int64 { x + y }\n');
  const b = library('named-reord-b', 'public func fn(y!: Int64 = 2, x!: Int64): Int64 { x + y }\n');
  const run = compare(a, b, ['--api']);
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /default/i);
});
check('closed class swapping fields while appending a new field reports order change', () => {
  const a = library('order-a', 'public class C { public var x: Int64 = 1\npublic var y: Int64 = 2 }\n');
  const b = library('order-b', 'public class C { public var y: Int64 = 2\npublic var x: Int64 = 1\npublic var z: Int64 = 3 }\n');
  const run = compare(a, b, ['--abi']);
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /order/i);
});
check('generic constraints catch moved bounds, offsetting counts, unrelated multi-bound replacement, and bound type args', () => {
  const ifaces = 'public interface A {}\npublic interface B {}\npublic interface C {}\npublic interface G<T> {}\n';
  const movedA = library('gc-move-a', ifaces + 'public func f<T, U>(x: T, y: U): Unit where T <: A {}\n');
  const movedB = library('gc-move-b', ifaces + 'public func f<T, U>(x: T, y: U): Unit where U <: A {}\n');
  assert.doesNotMatch(compare(movedA, movedB, ['--api']).text, /Compatible!/);

  const offA = library('gc-off-a', ifaces + 'public func f<T, U>(x: T, y: U): Unit where T <: A & B, U <: C {}\n');
  const offB = library('gc-off-b', ifaces + 'public func f<T, U>(x: T, y: U): Unit where T <: A, U <: B & C {}\n');
  assert.doesNotMatch(compare(offA, offB, ['--api']).text, /Compatible!/);

  const multiA = library('gc-multi-a', ifaces + 'public func f<T>(x: T): Unit where T <: A & B {}\n');
  const multiB = library('gc-multi-b', ifaces + 'public func f<T>(x: T): Unit where T <: A & C {}\n');
  assert.doesNotMatch(compare(multiA, multiB, ['--api']).text, /Compatible!/);

  const argA = library('gc-arg-a', ifaces + 'public func f<T>(x: T): Unit where T <: G<Int64> {}\n');
  const argB = library('gc-arg-b', ifaces + 'public func f<T>(x: T): Unit where T <: G<Bool> {}\n');
  assert.doesNotMatch(compare(argA, argB, ['--api']).text, /Compatible!/);
});
check('same-key public import becoming private is reported', () => {
  const a = library('imp-pub', 'public import std.collection.ArrayList\n' + leaf);
  const b = library('imp-priv', 'import std.collection.ArrayList\n' + leaf);
  const run = compare(a, b, ['--api']);
  assert.doesNotMatch(run.text, /Compatible!/);
  assert.match(run.text, /import/i);
});
check('const initializer checks call arguments and expression kind mismatches', () => {
  const helper = 'public const func identity(v: Int64): Int64 { v }\npublic const TWO: Int64 = 2\n';
  const callA = library('val-call-a', helper + 'public const X: Int64 = identity(1)\n');
  const callB = library('val-call-b', helper + 'public const X: Int64 = identity(2)\n');
  assert.doesNotMatch(compare(callA, callB).text, /Compatible!/);

  const litA = library('val-lit-a', helper + 'public const X: Int64 = 1\n');
  const refB = library('val-ref-b', helper + 'public const X: Int64 = TWO\n');
  assert.doesNotMatch(compare(litA, refB).text, /Compatible!/);
});
process.exitCode = failed ? 1 : 0;
