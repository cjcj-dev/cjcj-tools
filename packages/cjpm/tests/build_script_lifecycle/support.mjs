import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';

const cjpm = process.env.CJPM || 'cjpm';
const executable = cjpm.includes('/') ? resolve(cjpm) : cjpm;

export function command(cwd, env, tool, args, expected = 'success') {
  const result = spawnSync(tool, args, { cwd, env, encoding: 'utf8', timeout: 120_000 });
  if (result.error) throw result.error;
  const { status, signal, stdout, stderr } = result;
  const detail = `${cwd}: ${tool} ${args.join(' ')} exited ${signal ?? status}\n${stdout}\n${stderr}`;
  assert.equal(signal, null, detail);
  if (expected === 'success') assert.equal(status, 0, detail);
  else if (expected === 'failure') assert.ok(status > 0, detail);
  else assert.equal(expected, 'either');
  return result;
}

export function put(file, contents) {
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, contents);
}

export const read = file => readFileSync(file, 'utf8');

export function pkg(dir, name, options = '', source = 'main() { println("ok") }', type = 'executable') {
  put(join(dir, 'cjpm.toml'), `[package]
name = "${name}"
version = "1.2.3"
cjc-version = "1.0.0"
output-type = "${type}"
${options}
`);
  put(join(dir, 'src/main.cj'), `package ${name}\n${source}\n`);
}

// Keep observations outside the package, even when cjpm watches the entire tree.
// Ignore the separate legacy post-build hook. Count every execution of the build step.
export function script(body, imports = '') {
  return `import std.env.getVariable
import std.fs.File
${imports}
main(args: Array<String>): Int64 {
    if (!args.isEmpty() && args[0] == "post-build") { return 0 }
    let trace = getVariable("LC_TRACE").getOrThrow()
    File.appendTo(trace, "run\\n".toArray())
    ${body}
    0
}
`;
}

export function project(t) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'cjpm-lifecycle-')));
  if (process.env.KEEP_WORK) t.diagnostic(root);
  else t.after(() => rmSync(root, { recursive: true, force: true }));

  const dir = join(root, 'app');
  const env = { ...process.env };
  for (const key of Object.keys(env)) {
    if (/^(CJPM_|DEP_|LC_TEST_|CANGJIE_COMPILER_LAUNCHER$)/.test(key) ||
        ['CJC', 'OUT_DIR', 'HOST', 'TARGET', 'PROFILE', 'DEBUG', 'NUM_JOBS', 'OPT_LEVEL'].includes(key)) {
      delete env[key];
    }
  }
  env.LC_TRACE = join(root, 'runs');
  put(env.LC_TRACE, '');
  const write = (file, contents) => put(join(dir, file), contents);
  function build(args = [], expected = 'success') {
    return command(dir, env, executable, ['build', '-j', '2', ...args], expected);
  }
  function run(expected, profile = 'release') {
    const bin = join(dir, 'target', profile, 'bin/main');
    assert.equal(command(dir, env, bin, []).stdout.trim(), expected, bin);
  }
  function runs(count, phase) {
    assert.equal(read(env.LC_TRACE), 'run\n'.repeat(count), phase);
  }
  return { root, dir, env, write, build, run, runs };
}
