import assert from 'node:assert/strict';
import { existsSync, symlinkSync, unlinkSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { pkg, project, put, script } from './support.mjs';

function watch(t, directives) {
  const p = project(t);
  pkg(p.dir, 'watcher');
  p.write('build.cj', script(directives));
  p.check = (expected, phase) => {
    p.build();
    p.runs(expected, phase);
  };
  return p;
}

test('relative and absolute inputs invalidate independently', t => {
  const p = watch(t, `
    println("cjpm::rerun-if-changed=data/input.txt")
    println("cjpm::rerun-if-changed=" + getVariable("LC_EXTERNAL").getOrThrow())`);
  const external = join(p.root, 'external');
  p.env.LC_EXTERNAL = external;
  put(external, 'one');
  p.write('data/input.txt', 'first');
  p.check(1, 'initial');
  p.check(1, 'no edits');
  p.write('unrelated', 'ignore');
  p.check(1, 'unwatched file');
  p.write('data/input.txt', 'second');
  p.check(2, 'relative changed');
  p.check(2, 'relative stable');
  put(external, 'two new bytes');
  p.check(3, 'absolute changed');
  p.check(3, 'absolute stable');
});

test('environment-only tracking covers unset, set, changed and removed', t => {
  const p = watch(t, 'println("cjpm::rerun-if-env-changed=LC_TEST_SWITCH")');
  p.check(1, 'unset');
  p.check(1, 'still unset');
  p.env.LC_TEST_NOISE = 'ignore';
  p.write('unrelated', 'ignore');
  p.check(1, 'other inputs');
  p.env.LC_TEST_SWITCH = 'a';
  p.check(2, 'set');
  p.check(2, 'same value');
  p.env.LC_TEST_SWITCH = 'b=c';
  p.check(3, 'changed');
  p.check(3, 'changed value stable');
  delete p.env.LC_TEST_SWITCH;
  p.check(4, 'removed');
  p.check(4, 'still removed');
});

test('default watch includes nested non-source files and excludes build products', t => {
  const p = watch(t, 'println("cjpm::warning=watch-default")');
  p.write('data/config', 'one');
  p.check(1, 'initial');
  p.check(1, 'generated files must not invalidate the script');
  p.write('data/config', 'second');
  p.check(2, 'edited');
  p.write('data/new', 'added');
  p.check(3, 'created');
  unlinkSync(join(p.dir, 'data/config'));
  p.check(4, 'deleted');
  p.check(4, 'unchanged');
});

test('script edits replace previous watches even when the old input is unchanged', t => {
  const p = watch(t, 'println("cjpm:rerun-if-changed=old")');
  p.write('old', '1');
  p.write('new', '1');
  p.check(1, 'initial');
  p.write('new', '22');
  p.check(1, 'single-colon watch ignores other files');
  p.write('build.cj', script('println("cjpm::rerun-if-changed=new")'));
  p.check(2, 'script edited');
  p.write('old', '222');
  p.check(2, 'old watch dropped');
  p.write('new', '333');
  p.check(3, 'new watch active');
});

test('warning goes to stderr and ordinary output is ignored', t => {
  const p = watch(t, `
    println("log cjpm::error=not-a-directive")
    println("cjpm::warning=missing-optional-header")
    println("cjpm:warning=legacy-spelling")`);
  const { stderr } = p.build();
  assert.match(stderr, /missing-optional-header/);
  assert.match(stderr, /legacy-spelling/);
  p.run('ok');
});

test('error aborts even with exit 0 and is never cached as success', t => {
  const p = watch(t, `
    println("cjpm::rerun-if-env-changed=LC_TEST_FIXED")
    if (getVariable("LC_TEST_FIXED").isNone()) {
        println("cjpm::error=required-header-missing")
    }`);
  for (let i = 0; i < 2; i++) {
    const { stderr } = p.build([], 'failure');
    assert.match(stderr, /required-header-missing/);
    assert.doesNotMatch(stderr, /panic|stack trace|unhandled exception|segmentation fault/i);
    assert.equal(existsSync(join(p.dir, 'target/release/bin/main')), false);
  }
  p.env.LC_TEST_FIXED = 'yes';
  p.build();
  p.run('ok');
});

test('file and environment watches in the same script are cumulative', t => {
  const p = watch(t, `
    println("cjpm::rerun-if-changed=config")
    println("cjpm::rerun-if-env-changed=LC_TEST_MODE")`);
  p.write('config', 'one');
  p.env.LC_TEST_MODE = 'default';
  p.check(1, 'initial');
  p.write('config', 'second');
  p.check(2, 'only file changed');
  p.env.LC_TEST_MODE = 'extended';
  p.check(3, 'only variable changed');
  p.check(3, 'both stable');
});

test('linked directories inside a watched tree are followed', { skip: process.platform === 'win32' }, t => {
  const p = watch(t, 'println("cjpm::rerun-if-changed=data")');
  const shared = join(p.root, 'shared');
  put(join(shared, 'input.txt'), 'one');
  p.write('data/local.txt', 'local');
  symlinkSync(shared, join(p.dir, 'data/shared'));
  p.check(1, 'initial');
  p.check(1, 'stable');
  put(join(shared, 'input.txt'), 'two new bytes');
  p.check(2, 'linked file changed');
  p.check(2, 'stable after change');
});

test('script output which is not UTF-8 does not fail the build', t => {
  const p = watch(t, '');
  p.write('build.cj', script(`
    getStdOut().write([0xFFu8, 0xFEu8, 10u8])
    println("cjpm::warning=still parsed")`, 'import std.env.getStdOut'));
  const result = p.build();
  assert.match(result.stdout + result.stderr, /still parsed/);
  p.runs(1, 'initial');
});
