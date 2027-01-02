// Usage: node coverage.mjs CJCOV (with the SDK compiler on PATH)
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

const tool = path.resolve(process.argv[2]);

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'coverage-'));
  t.after(() => fs.rmSync(root, {recursive: true, force: true}));
  const output = path.join(root, 'out');
  fs.mkdirSync(output);
  function compile(name, source) {
    fs.writeFileSync(path.join(root, `${name}.cj`), source);
    const exe = path.join(root, process.platform === 'win32' ? `${name}.exe` : name);
    execFileSync('cjc', ['-j4', '--coverage', `${name}.cj`, '-o', exe], {cwd: root});
    return () => execFileSync(exe, [], {cwd: root});
  }
  function run(...args) {
    const result = spawnSync(tool, ['--lang=en', '-r', root, '-o', output, ...args], {
      env: {...process.env, PATH: '', CANGJIE_HOME: ''}, encoding: 'utf8', timeout: 60000,
    });
    assert.ifError(result.error);
    return {code: result.status, text: result.stdout + result.stderr};
  }
  function kept() {
    const files = fs.readdirSync(output, {recursive: true}).filter(f => f.endsWith('.gcov'));
    assert.equal(files.length, 1);
    return fs.readFileSync(path.join(output, files[0]), 'utf8');
  }
  return {root, output, report: path.join(output, 'index.html'), compile, run, kept};
}

test('empty roots report missing notes without clearing output', t => {
  const {run, report} = fixture(t);
  fs.writeFileSync(report, 'previous');
  const result = run();
  assert.equal(result.code, 1);
  assert.match(result.text, /no \*\.gcno files/);
  assert.doesNotMatch(result.text, /parse cmd failed/);
  assert.equal(fs.readFileSync(report, 'utf8'), 'previous');
});

function compileDemo(compile) {
  return compile('demo', `main(args: Array<String>) {
    if (args.isEmpty()) {
        println("yes")
    } else {
        println("no")
    }
}
`);
}

test('read compiler notes and branch counts without external tools', t => {
  const {root, output, report, compile, run, kept} = fixture(t);
  const other = path.join(root, 'other.gcov');
  fs.writeFileSync(other, 'unrelated');
  const execute = compileDemo(compile);
  const lines = () => JSON.parse(fs.readFileSync(path.join(output, 'coverage.json'))).fileLists;
  const unrun = run('-j');
  assert.equal(unrun.code, 0, unrun.text);
  assert.deepEqual(lines(), [{filepath: 'demo.cj', totalLines: 4, hitLines: []}]);
  execute();
  const covered = run('-j', '-b', '--keep');
  assert.equal(covered.code, 0, covered.text);
  assert.deepEqual(lines(), [{filepath: 'demo.cj', totalLines: 4, hitLines: [1, 2, 3]}]);
  const gcov = kept();
  assert.match(gcov, /branch\s+0 taken 1/);
  assert.match(gcov, /branch\s+1 taken 0/);
  assert.equal(fs.readFileSync(other, 'utf8'), 'unrelated');

  const file = path.join(root, fs.readdirSync(root).find(name => name.endsWith('.gcda')));
  const data = fs.readFileSync(file);
  const previous = fs.readFileSync(report);
  const stale = Buffer.from(data);
  stale[8] ^= 1; // The compilation stamp follows the magic and version.
  for (const invalid of [data.subarray(0, 10), stale]) {
    fs.writeFileSync(file, invalid);
    const failed = run();
    assert.equal(failed.code, 1);
    assert.match(failed.text, /\.gcda/);
    assert.deepEqual(fs.readFileSync(report), previous);
    assert.equal(kept(), gcov);
  }
});

test('reject truncated B11* records without replacing the coverage report', async t => {
  const {root, output, compile, run} = fixture(t);
  const execute = compileDemo(compile);
  execute();
  const result = run('-j');
  assert.equal(result.code, 0, result.text);
  const report = path.join(output, 'coverage.json');
  const previous = fs.readFileSync(report);
  assert.deepEqual(JSON.parse(previous).fileLists, [{filepath: 'demo.cj', totalLines: 4, hitLines: [1, 2, 3]}]);

  for (const ext of ['.gcno', '.gcda']) {
    const file = path.join(root, fs.readdirSync(root).find(name => name.endsWith(ext)));
    const bytes = fs.readFileSync(file);
    assert.deepEqual(bytes.subarray(-8), Buffer.alloc(8));
    const cuts = [bytes.length - 8, bytes.length - 4];
    if (ext === '.gcno') {
      // The last LINES record maps the only unexecuted line (5). Dropping it would report 100%.
      const lastLines = bytes.length - 8 - 40;
      assert.equal(bytes.readUInt32LE(lastLines), 0x01450000);
      assert.equal(bytes.readUInt32LE(lastLines + 4), 8);
      assert.equal(bytes.readUInt32LE(lastLines + 28), 5);
      cuts.unshift(lastLines);
    }
    for (const end of cuts) {
      await t.test(`${ext} cut at ${end} of ${bytes.length} bytes`, () => {
        fs.writeFileSync(file, bytes.subarray(0, end));
        const failed = run('-j');
        assert.equal(failed.code, 1, failed.text);
        assert.match(failed.text, /Truncated coverage record/);
        assert.deepEqual(fs.readFileSync(report), previous);
      });
    }
    fs.writeFileSync(file, bytes);
  }
});

test('a loop body counts executions, not constituent blocks', t => {
  const {compile, run, kept} = fixture(t);
  const execute = compile('loop', `func parity(n: Int64): Int64 {
    if (n % 2 == 0) {
        return 1
    }
    return 2
}
main() {
    var x = 0
    for (i in 0..5) {
        x += parity(i)
    }
    println(x)
}
`);
  execute();
  const result = run('-k');
  assert.equal(result.code, 0, result.text);
  const gcov = kept();
  assert.match(gcov, /^5:10: +x \+= parity/m);
  assert.doesNotMatch(gcov, /^branch/m);
});
