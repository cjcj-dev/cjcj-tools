import assert from 'node:assert/strict';
import { accessSync, constants, realpathSync } from 'node:fs';
import { basename, isAbsolute, join } from 'node:path';
import test from 'node:test';
import { command, pkg, project, read, script } from './support.mjs';

function observe(p, body = '', imports = '') {
  const keys = [
    'OUT_DIR', 'TARGET', 'HOST', 'NUM_JOBS', 'OPT_LEVEL', 'DEBUG', 'PROFILE',
    'CJPM_TARGET_DIR', 'CJPM_MANIFEST_DIR', 'CJPM_MANIFEST_LINKS', 'CJPM_PKG_NAME', 'CJPM_PKG_VERSION',
    'CJPM_CJC', 'CJPM_AR', 'CJPM_SDK_ROOT', 'CJPM_CFG_TARGET_OS', 'CJPM_CFG_TARGET_ARCH',
    'CJPM_CFG_TARGET_ENV', 'CJPM_CFG_TARGET_FAMILY', 'CJPM_CFG_TARGET_POINTER_WIDTH',
    'CJPM_CFG_UNIX', 'CJPM_CFG_WINDOWS',
  ];
  p.write('build.cj', script(`
    let vars = [${keys.map(k => JSON.stringify(k)).join(', ')}]
    for (key in vars) {
        if (let Some(value) <- getVariable(key)) {
            File.appendTo(trace + ".env", (key + "=" + value + "\\n").toArray())
        }
    }
    File.writeTo(getVariable("OUT_DIR").getOrThrow() + "/created", "ok".toArray())
    ${body}`, imports));
  return () => {
    const lines = read(p.env.LC_TRACE + '.env').trimEnd().split('\n');
    return Object.fromEntries(lines.map(line => {
      const sep = line.indexOf('=');
      return [line.slice(0, sep), line.slice(sep + 1)];
    }));
  };
}

function host(p) {
  const info = command(p.dir, p.env, 'cjc', ['--version']);
  return (info.stdout + info.stderr).match(/Target:\s*(\S+)/i)[1];
}

for (const [profile, flags, level] of [['release', [], '2'], ['debug', ['-g'], '0']]) {
  test(`native ${profile} inputs and pre-created OUT_DIR`, t => {
    const p = project(t);
    pkg(p.dir, 'inputs', 'links = "foo"\nbuild = "build.cj"');
    const snapshot = observe(p);
    const target = host(p);
    const output = join(p.root, 'products');
    p.build([...flags, '--opt-level', level, '--target-dir', output]);
    p.runs(1);
    const { OUT_DIR, CJPM_CJC, CJPM_AR, CJPM_SDK_ROOT, ...values } = snapshot();
    assert.ok(isAbsolute(OUT_DIR) && realpathSync(OUT_DIR).startsWith(output + '/'), OUT_DIR);
    assert.equal(read(join(OUT_DIR, 'created')), 'ok');
    assert.equal(realpathSync(CJPM_SDK_ROOT), realpathSync(p.env.CANGJIE_HOME));
    assert.equal(realpathSync(CJPM_CJC), realpathSync(join(p.env.CANGJIE_HOME, 'bin/cjc')));
    if (CJPM_AR !== undefined) {
      assert.match(basename(CJPM_AR), /(?:^|-)ar(?:-\d+)?$/);
      accessSync(CJPM_AR, constants.X_OK);
    }
    assert.deepEqual(values, {
      TARGET: target, HOST: target, PROFILE: profile, OPT_LEVEL: level,
      DEBUG: String(profile === 'debug'), NUM_JOBS: '2',
      CJPM_TARGET_DIR: output, CJPM_MANIFEST_DIR: p.dir, CJPM_MANIFEST_LINKS: 'foo',
      CJPM_PKG_NAME: 'inputs', CJPM_PKG_VERSION: '1.2.3',
      CJPM_CFG_TARGET_OS: process.platform === 'darwin' ? 'macos' : 'linux',
      CJPM_CFG_TARGET_ARCH: target.split('-')[0],
      CJPM_CFG_TARGET_ENV: process.platform === 'darwin' ? '' : target.split('-').at(-1),
      CJPM_CFG_TARGET_FAMILY: 'unix', CJPM_CFG_TARGET_POINTER_WIDTH: '64', CJPM_CFG_UNIX: '1',
    });
  });
}

for (const [target, os, arch, abi, family, width] of [
  ['wasm32-unknown-wasi', 'wasi', 'wasm32', '', 'wasm', '32'],
  ['x86_64-w64-mingw32', 'windows', 'x86_64', 'mingw', 'windows', '64'],
]) {
  test(`HOST build-dependency runs before compiling for ${target}`, t => {
    const p = project(t);
    pkg(join(p.root, 'helper'), 'helper', '', 'public func proof(): String { "host-helper-ran" }', 'static');
    pkg(p.dir, 'consumer', '[build-dependencies]\nhelper = { path = "../helper" }');
    // Deliberately stop before invoking a cross compiler or linker.
    const snapshot = observe(p, 'println("cjpm::error=" + proof())', 'import helper.proof');
    const result = p.build(['--target', target], 'failure');
    assert.match(result.stderr, /host-helper-ran/);
    const values = snapshot();
    assert.equal(values.HOST, host(p));
    assert.equal(values.TARGET, target);
    assert.equal(values.CJPM_CFG_TARGET_OS, os);
    assert.equal(values.CJPM_CFG_TARGET_ARCH, arch);
    assert.equal(values.CJPM_CFG_TARGET_ENV, abi);
    assert.equal(values.CJPM_CFG_TARGET_FAMILY, family);
    assert.equal(values.CJPM_CFG_TARGET_POINTER_WIDTH, width);
    assert.equal(values.CJPM_CFG_WINDOWS, os === 'windows' ? '1' : undefined);
    assert.equal(values.CJPM_CFG_UNIX, undefined);
  });
}

test('build = false disables even compilation of build.cj', t => {
  const p = project(t);
  pkg(p.dir, 'disabled', 'build = false');
  p.write('build.cj', 'deliberately invalid syntax!');
  p.build();
  p.run('ok');
  pkg(p.dir, 'disabled');
  p.write('build.cj', script('println("cjpm::warning=default-script-ran")'));
  assert.match(p.build().stderr, /default-script-ran/);
  p.runs(1);
});

test('explicit script path replaces the default', t => {
  const p = project(t);
  pkg(p.dir, 'custom', 'build = "prepare.cj"');
  p.write('build.cj', 'deliberately invalid syntax!');
  p.write('prepare.cj', script('println("cjpm::warning=custom-script-ran")'));
  assert.match(p.build().stderr, /custom-script-ran/);
  p.runs(1);
});

test('build-dependencies provide code to build.cj in a successful native build', t => {
  const p = project(t);
  pkg(join(p.root, 'helper'), 'helper', '',
    'public func selected(): String { "cjpm::cjc-cfg=selection=helper" }', 'static');
  pkg(p.dir, 'client', '[build-dependencies]\nhelper = { path = "../helper" }', `
@When[selection == "helper"]
func value(): String { "from helper" }
main() { println(value()) }`);
  p.write('build.cj', script('println(selected())', 'import helper.selected'));
  p.build();
  p.runs(1);
  p.run('from helper');
});
