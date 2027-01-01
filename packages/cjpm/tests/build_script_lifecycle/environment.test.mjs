import assert from 'node:assert/strict';
import { existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { command, pkg, project, put, read, script } from './support.mjs';

const executable = process.env.CJPM || 'cjpm';

// A script without directives: cjpm runs it for every hook with the hook name as the argument.
const hooks = name => `import std.env.getVariable
import std.fs.File
main(args: Array<String>): Int64 {
    let trace = getVariable("LC_TRACE").getOrThrow()
    let targetDir = getVariable("CJPM_TARGET_DIR") ?? "unset"
    File.appendTo(trace, "${name} \${args[0]} \${targetDir}\\n".toArray())
    0
}
`;

const lines = p => read(p.env.LC_TRACE).split('\n').filter(line => line !== '');

test('hooks of the package and its dependencies receive the target directory', t => {
  const p = project(t);
  pkg(join(p.root, 'dep'), 'dep', '', 'public func answer() { 42 }', 'static');
  put(join(p.root, 'dep/build.cj'), hooks('dep'));
  pkg(p.dir, 'app', '[dependencies]\ndep = { path = "../dep" }');
  p.write('build.cj', hooks('app'));
  const phases = ['app pre-build', 'dep pre-build', 'dep post-build', 'app post-build'];

  p.build();
  assert.deepEqual(lines(p), phases.map(phase => `${phase} ${join(p.dir, 'target')}`));

  // Relative to the working directory, like the build products.
  put(p.env.LC_TRACE, '');
  p.build(['--target-dir', '../out']);
  assert.ok(existsSync(join(p.root, 'out/release/bin/main')));
  assert.deepEqual(lines(p), phases.map(phase => `${phase} ${join(p.root, 'out')}`));

  put(p.env.LC_TRACE, '');
  command(p.dir, p.env, executable, ['run', '--skip-build', '--target-dir', '../out']);
  assert.deepEqual(lines(p), ['pre-run', 'post-run'].map(phase => `app ${phase} ${join(p.root, 'out')}`));

  put(p.env.LC_TRACE, '');
  command(p.dir, p.env, executable, ['clean', '--target-dir', '../out']);
  assert.deepEqual(lines(p), [`app pre-clean ${join(p.root, 'out')}`]);
  command(p.dir, p.env, executable, ['clean']);
  assert.equal(lines(p)[1], `app pre-clean ${join(p.dir, 'target')}`);
});

test('packages which differ only in the organization run their own scripts', t => {
  const p = project(t);
  for (const name of ['first', 'second']) {
    pkg(join(p.root, name), 'util', `organization = "${name}"`, '', 'static');
    put(join(p.root, name, 'src/main.cj'), `package ${name}::util\npublic func f() { 0 }\n`);
    put(join(p.root, name, 'build.cj'), hooks(name));
  }
  pkg(p.dir, 'app', `[dependencies]
"first::util" = { path = "../first" }
"second::util" = { path = "../second" }`);
  p.build();
  assert.deepEqual(lines(p).map(line => line.split(' ').slice(0, 2).join(' ')).sort(),
    ['first post-build', 'first pre-build', 'second post-build', 'second pre-build']);
});

test('a path with spaces is usable for build scripts and their dependencies', t => {
  const p = project(t);
  const dir = join(p.root, 'with two spaces', 'app');
  mkdirSync(dir, { recursive: true });
  pkg(join(dir, '../helper'), 'helper', '', 'public func message(): String { "from helper" }', 'static');
  pkg(dir, 'app', '[build-dependencies]\nhelper = { path = "../helper" }');
  put(join(dir, 'build.cj'), script('println("cjpm::warning=" + message())', 'import helper.message'));
  const result = command(dir, p.env, executable, ['build']);
  assert.match(result.stderr, /from helper/);
  assert.equal(command(dir, p.env, join(dir, 'target/release/bin/main'), []).stdout.trim(), 'ok');
});

for (const home of [undefined, '']) {
  test(`cjpm builds when HOME is ${home === undefined ? 'unset' : 'empty'}`, t => {
    const p = project(t);
    pkg(p.dir, 'app');
    if (home === undefined) delete p.env.HOME;
    else p.env.HOME = home;
    const result = p.build();
    assert.match(result.stderr, /HOME/);
  });
}
