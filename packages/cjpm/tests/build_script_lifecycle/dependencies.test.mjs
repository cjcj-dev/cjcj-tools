import assert from 'node:assert/strict';
import { join } from 'node:path';
import test from 'node:test';
import { pkg, project, put, read, script } from './support.mjs';

function library(p, name, options, source, body) {
  const dir = join(p.root, name);
  pkg(dir, name, options, source, 'static');
  put(join(dir, 'build.cj'), script(body));
}

const importA = 'import alpha.number\nmain() { println(number()) }';
const alpha = 'public func number(): Int64 { 42 }';

test('direct dependency metadata is available before the consumer script, including on cache hits', t => {
  const p = project(t);
  library(p, 'alpha', 'links = "foo"', alpha, `
    File.appendTo(trace + ".dirs", (getVariable("OUT_DIR").getOrThrow() + "\\n").toArray())
    println("cjpm::metadata=root=/some/dir")
    println("cjpm::metadata=abi-tag.v2=a=b")
    println("cjpm::rerun-if-changed=src/main.cj")`);
  pkg(p.dir, 'beta', '[dependencies]\nalpha = { path = "../alpha" }', importA);
  p.write('build.cj', script(`
    File.appendTo(trace + ".dirs", (getVariable("OUT_DIR").getOrThrow() + "\\n").toArray())
    let root = getVariable("DEP_FOO_ROOT").getOrThrow()
    let tag = getVariable("DEP_FOO_ABI_TAG_V2").getOrThrow()
    File.appendTo(trace + ".metadata", (root + " " + tag + "\\n").toArray())
    println("cjpm::rerun-if-env-changed=LC_TEST_BETA")`));
  p.build();
  p.run('42');
  p.runs(2, 'both scripts');
  const dirs = read(p.env.LC_TRACE + '.dirs').trimEnd().split('\n');
  assert.equal(dirs.length, 2);
  assert.notEqual(dirs[0], dirs[1], 'each package needs its own OUT_DIR');
  p.env.LC_TEST_BETA = 'recheck';
  p.build();
  p.runs(3, 'only beta reruns');
  assert.equal(read(p.env.LC_TRACE + '.metadata'), '/some/dir a=b\n'.repeat(2));
});

test('links normalization and direct-only visibility across three packages', t => {
  const p = project(t);
  library(p, 'alpha', 'links = "foo-sys"', alpha, 'println("cjpm::metadata=root=/private")');
  library(p, 'beta', 'links = "bridge"\n[dependencies]\nalpha = { path = "../alpha" }',
    'import alpha.number\npublic func forwarded(): Int64 { number() }', `
    let root = getVariable("DEP_FOO_SYS_ROOT").getOrThrow()
    println("cjpm::metadata=observed=" + root)`);
  pkg(p.dir, 'gamma', '[dependencies]\nbeta = { path = "../beta" }',
    'import beta.forwarded\nmain() { println(forwarded()) }');
  p.write('build.cj', script(`
    let direct = getVariable("DEP_BRIDGE_OBSERVED").getOrThrow()
    let indirect = getVariable("DEP_FOO_SYS_ROOT") ?? "absent"
    File.writeTo(trace + ".seen", (direct + " " + indirect).toArray())`));
  p.build();
  assert.equal(read(p.env.LC_TRACE + '.seen'), '/private absent');
  p.run('42');
});

test('metadata without links cannot export under the package name', t => {
  const p = project(t);
  library(p, 'alpha', '', alpha, 'println("cjpm::metadata=root=/private")');
  pkg(p.dir, 'beta', '[dependencies]\nalpha = { path = "../alpha" }', importA);
  p.write('build.cj', script(`
    let value = getVariable("DEP_ALPHA_ROOT") ?? "absent"
    File.writeTo(trace + ".seen", value.toArray())`));
  // The contract allows rejection of the directive or ignoring it.
  const result = p.build([], 'either');
  if (result.status === 0) {
    p.runs(2);
    assert.equal(read(p.env.LC_TRACE + '.seen'), 'absent');
  } else {
    p.runs(1);
    assert.match(result.stderr, /metadata/i);
    assert.match(result.stderr, /links/i);
  }
});
