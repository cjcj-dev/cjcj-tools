import assert from 'node:assert/strict';
import { chmodSync, copyFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { pkg, project, put, read, script } from './support.mjs';

// Inspect only real source compilations. cjpm can also invoke cjc for version
// checks, dependency analysis, script compilation and separate link steps.
function traceCompiler(p, option) {
  const driver = join(p.root, 'compiler.mjs');
  copyFileSync(new URL('./compiler.mjs', import.meta.url), driver);
  chmodSync(driver, 0o755);
  p.env.LC_COMPILER = join(p.env.CANGJIE_HOME, 'bin/cjc');
  p.env.LC_COMPILATIONS = join(p.root, 'compiler.jsonl');
  put(p.env.LC_COMPILATIONS, '');
  if (option !== '--cjc') p.env[option] = driver;
  return {
    driver,
    flags: option === '--cjc' ? ['--cjc', driver] : [],
    compilation(dir) {
      const records = read(p.env.LC_COMPILATIONS).trim().split('\n').filter(Boolean).map(JSON.parse);
      const call = records.findLast(({ args, cwd }) =>
        args.some((arg, i) => ['-p', '--package'].includes(arg) && resolve(cwd, args[i + 1]) === join(dir, 'src')));
      assert.ok(call, `${option} did not drive compilation of ${dir}/src: ${JSON.stringify(records)}`);
      return call;
    },
  };
}

for (const option of ['--cjc', 'CJPM_CJC', 'CJC']) {
  test(`${option} selects the compiler seen by the script and actually used`, t => {
    const p = project(t);
    pkg(p.dir, 'overridecheck');
    const trace = traceCompiler(p, option);
    p.write('build.cj', script(`
      File.writeTo(trace + ".driver", getVariable("CJPM_CJC").getOrThrow().toArray())`));
    p.build(trace.flags);
    assert.equal(read(p.env.LC_TRACE + '.driver'), trace.driver);
    trace.compilation(p.dir);
    p.run('ok');
  });
}

test('cjc-arg, cjc-cfg and cjc-env are scoped to the package and replayed on a cache hit', t => {
  const p = project(t);
  const dep = join(p.root, 'provider');
  pkg(dep, 'provider', '', `
@When[flavour == "berry"]
public func fruit(): String { "berry" }`, 'static');
  put(join(dep, 'input'), 'one');
  put(join(dep, 'build.cj'), script(`
    println("cjpm::rerun-if-changed=input")
    println("cjpm::cjc-arg=--int-overflow=wrapping")
    println("cjpm::cjc-cfg=flavour=berry")
    println("cjpm::cjc-cfg=enabledByScript")
    println("cjpm::cjc-env=LC_TEST_COMPILE=one=two words")`));
  pkg(p.dir, 'consumer', '[dependencies]\nprovider = { path = "../provider" }',
    'import provider.fruit\nmain() { println(fruit()) }');
  const trace = traceCompiler(p, 'CJPM_CJC');
  const file = join(dep, 'src/main.cj');
  for (const expected of ['berry', 'fresh']) {
    if (expected === 'fresh') {
      put(p.env.LC_COMPILATIONS, '');
      put(file, read(file).replace('{ "berry" }', '{ "fresh" }'));
    }
    p.build(trace.flags);
    p.runs(1, expected);
    p.run(expected);
    const provider = trace.compilation(dep);
    assert.equal(provider.value, 'one=two words');
    assert.ok(provider.args.includes('--int-overflow=wrapping'));
    assert.match(provider.args.join(' '), /--cfg[= ][^\n]*\bflavour=berry\b/);
    assert.match(provider.args.join(' '), /--cfg[= ][^\n]*\benabledByScript=/);
    if (expected === 'berry') {
      const consumer = trace.compilation(p.dir);
      assert.equal(consumer.value, undefined);
      assert.doesNotMatch(consumer.args.join(' '), /flavour=berry|enabledByScript|--int-overflow=wrapping/);
    }
  }
});

test('link-arg reaches the native linker', t => {
  const p = project(t);
  pkg(p.dir, 'mapcheck');
  const map = join(p.root, 'app.map');
  p.env.LC_MAP = map;
  const prefix = process.platform === 'darwin' ? '-map ' : '-Map=';
  p.write('build.cj', script(`println("cjpm::link-arg=${prefix}" + getVariable("LC_MAP").getOrThrow())`));
  p.build();
  assert.match(read(map), /\bmain\b|\.text|__TEXT/);
  p.run('ok');
});
