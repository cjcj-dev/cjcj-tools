#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {parseArgs} from 'node:util';

const {values: v} = parseArgs({options: {prefix: {type: 'string'}, work: {type: 'string'}}});
assert.ok(v.prefix && v.work, '--prefix and --work are required');
const prefix = path.resolve(v.prefix);
const work = path.resolve(v.work);
const exe = path.join(prefix, 'bin', process.platform === 'win32' ? 'cjlint.exe' : 'cjlint');
fs.rmSync(work, {recursive: true, force: true});
fs.mkdirSync(work, {recursive: true});

const env = {...process.env};
for (const k of ['CANGJIE_HOME', 'CANGJIE_PATH', 'LD_LIBRARY_PATH', 'LD_PRELOAD', 'LD_AUDIT']) delete env[k];
const macroSdkFile = path.join(prefix, 'macro-sdk');
const macroSdk = fs.existsSync(macroSdkFile) ? fs.readFileSync(macroSdkFile, 'utf8').trim() : (process.env.CANGJIE_HOME ?? '');

const checks = [];
function runLint(name, args, extraEnv = {}) {
  const r = spawnSync(exe, args, {cwd: work, env: {...env, ...extraEnv}, encoding: 'utf8', maxBuffer: 2 * 1024 * 1024});
  fs.writeFileSync(path.join(work, `${name}.stdout`), r.stdout ?? '');
  fs.writeFileSync(path.join(work, `${name}.stderr`), r.stderr ?? '');
  return r;
}

function setupCase(name, rules, files) {
  const root = path.join(work, name);
  const src = path.join(root, 'src');
  fs.mkdirSync(src, {recursive: true});
  fs.mkdirSync(path.join(root, 'config'), {recursive: true});
  fs.writeFileSync(path.join(root, 'config/cjlint_rule_list.json'), JSON.stringify({RuleList: rules}));
  for (const [rel, content] of Object.entries(files)) {
    const full = path.join(src, rel);
    fs.mkdirSync(path.dirname(full), {recursive: true});
    fs.writeFileSync(full, content);
  }
  return {root, src, report: path.join(root, 'report.json')};
}

function check(name, fn) {
  try {
    fn();
    checks.push({name, pass: true});
  } catch (e) {
    checks.push({name, pass: false, error: e.message});
    throw e;
  }
}

const ALL_TST = ['G.TST.01', 'G.TST.02', 'G.TST.03'];

// 1. G.TST.01 AssertlessTest cases
check('tst01-assertless-testcase-positive', () => {
  const {root, src, report} = setupCase('tst01-pos', ALL_TST, {
    'suite_test.cj': `@Test
class Suite {
    @TestCase
    func noChecks(): Unit {
        let x = 1 + 2
        println(x)
    }
}
`
  });
  const r = runLint('tst01-pos', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].defectType, 'G_TST_01_assertless_test');
  assert.match(rows[0].description, /G\.TST\.01:.*noChecks/);
});

check('tst01-top-level-test-positive', () => {
  const {root, src, report} = setupCase('tst01-top', ALL_TST, {
    'top_test.cj': `@Test
func topEmpty(): Unit {
    let a = 42
}
`
  });
  const r = runLint('tst01-top', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].defectType, 'G_TST_01_assertless_test');
});

check('tst01-uncalled-local-assert-still-flagged', () => {
  const {root, src, report} = setupCase('tst01-uncalled', ALL_TST, {
    'uncalled_test.cj': `@Test
class Suite {
    @TestCase
    func sneaky(): Unit {
        func neverCalled(): Unit {
            @Assert(true)
        }
        let _ = 1
    }
}
`
  });
  const r = runLint('tst01-uncalled', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].defectType, 'G_TST_01_assertless_test');
});

check('tst01-cyclic-helpers-without-assert-flagged', () => {
  const {root, src, report} = setupCase('tst01-cycle', ALL_TST, {
    'cycle_test.cj': `func ping(): Unit { pong() }
func pong(): Unit { ping() }
@Test
class Suite {
    @TestCase
    func cyclicNoAssert(): Unit {
        ping()
    }
}
`
  });
  const r = runLint('tst01-cycle', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].defectType, 'G_TST_01_assertless_test');
});

check('tst01-direct-macros-and-helpers-clean', () => {
  const {root, src, report} = setupCase('tst01-clean', ALL_TST, {
    'helpers.cj': `func checkLeaf(v: Int64): Unit {
    @Expect(v > 0)
}
func checkTwoHop(v: Int64): Unit {
    checkLeaf(v)
}
`,
    'suite_test.cj': `@Test
class Suite {
    func memberVerify(x: Int64): Unit {
        @Assert(x, 10)
    }

    @TestCase
    func directAssert(): Unit { @Assert(1, 1) }

    @TestCase
    func directExpect(): Unit { @Expect(true) }

    @TestCase
    func directFail(): Unit { @Fail("intentional") }

    @TestCase
    func directFailExpect(): Unit { @FailExpect("soft fail") }

    @TestCase
    func oneHopMethod(): Unit { this.memberVerify(10) }

    @TestCase
    func twoHopCrossFile(): Unit { checkTwoHop(5) }

    @TestCase
    func localHelperCalled(): Unit {
        func verifyLocal(): Unit { @Assert(true) }
        verifyLocal()
    }

    @TestCase
    @Skip
    func skippedWip(): Unit {}
}

func ordinaryNonTest(): Unit { let x = 1 }
`
  });
  const r = runLint('tst01-clean', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 0, JSON.stringify(rows));
});

check('tst01-ignore-comment-suppresses', () => {
  const {root, src, report} = setupCase('tst01-ignore', ALL_TST, {
    'ignore_test.cj': `@Test
class Suite {
    @TestCase
    func suppressed(): Unit { // cjlint-ignore !G.TST.01
        let x = 1
    }
}
`
  });
  const r = runLint('tst01-ignore', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 0);
});

// 2. G.TST.02 SleepInTest cases
check('tst02-sleep-in-test-positive-and-controls', () => {
  const {root, src, report} = setupCase('tst02', ALL_TST, {
    'sleep_test.cj': `func prodHelper(): Unit {
    sleep(Duration.millisecond * 5)
}
@Test
class Suite {
    @TestCase
    func bareSleep(): Unit {
        sleep(Duration.millisecond * 50)
        @Assert(true)
    }

    @TestCase
    func qualifiedSleep(): Unit {
        std.sync.sleep(Duration.second)
        @Assert(true)
    }

    @TestCase
    func spawnSleep(): Unit {
        spawn { sleep(Duration.millisecond) }
        @Assert(true)
    }

    @TestCase
    func unrelatedMethodClean(): Unit {
        dog.sleep()
        @Assert(true)
    }
}
`
  });
  const r = runLint('tst02', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 3, JSON.stringify(rows));
  assert.ok(rows.every(x => x.defectType === 'G_TST_02_sleep_in_test'));
  assert.deepEqual(rows.map(x => x.line), [8, 14, 20]);
});

// 3. G.TST.03 ConditionalAssert cases
check('tst03-conditional-assert-positives', () => {
  const {root, src, report} = setupCase('tst03-pos', ALL_TST, {
    'cond_test.cj': `func maybeCheck(flag: Bool): Unit {
    if (flag) { @Assert(true) }
}
@Test
class Suite {
    @TestCase
    func ifWithoutElse(flag: Bool): Unit {
        if (flag) { @Assert(true) }
    }

    @TestCase
    func matchWithEmptyArm(opt: Option<Int64>): Unit {
        match (opt) {
            case Some(v) => @Assert(v > 0)
            case None => ()
        }
    }

    @TestCase
    func dynamicForLoop(items: Array<Int64>): Unit {
        for (x in items) { @Assert(x > 0) }
    }

    @TestCase
    func whileLoop(cond: Bool): Unit {
        while (cond) { @Assert(true) }
    }

    @TestCase
    func tryCatchSwallows(): Unit {
        try {
            work()
            @Assert(true)
        } catch (_: Exception) {
            ()
        }
    }

    @TestCase
    func earlyReturnUnchecked(flag: Bool): Unit {
        if (flag) { return }
        @Assert(true)
    }

    @TestCase
    func conditionalHelper(flag: Bool): Unit {
        maybeCheck(flag)
    }
}
`
  });
  const r = runLint('tst03-pos', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 7, JSON.stringify(rows));
  assert.ok(rows.every(x => x.defectType === 'G_TST_03_conditional_assert'));
});

check('tst03-unconditional-controls-clean', () => {
  const {root, src, report} = setupCase('tst03-clean', ALL_TST, {
    'uncond_test.cj': `func alwaysCheck(v: Int64): Unit {
    @Assert(v > 0)
}
@Test
class Suite {
    @TestCase
    func bothIfElse(flag: Bool): Unit {
        if (flag) { @Assert(true) } else { @Fail("else") }
    }

    @TestCase
    func condPlusUncond(flag: Bool): Unit {
        if (flag) { @Expect(true) }
        @Assert(true)
    }

    @TestCase
    func exhaustiveMatch(opt: Option<Int64>): Unit {
        match (opt) {
            case Some(v) => @Assert(v > 0)
            case None => @Fail("missing")
        }
    }

    @TestCase
    func nonEmptyLiteralFor(): Unit {
        for (x in [1, 2, 3]) { @Assert(x > 0) }
    }

    @TestCase
    func nonEmptyRangeFor(): Unit {
        for (i in 0..3) { @Assert(i >= 0) }
    }

    @TestCase
    func doWhileRunsOnce(): Unit {
        do { @Assert(true) } while (false)
    }

    @TestCase
    func tryCatchBothAssert(): Unit {
        try {
            work()
            @Fail("should throw")
        } catch (_: Exception) {
            @Assert(true)
        }
    }

    @TestCase
    func earlyReturnChecked(flag: Bool): Unit {
        if (flag) {
            @Assert(true)
            return
        }
        @Assert(true)
    }

    @TestCase
    func unconditionalHelper(): Unit {
        alwaysCheck(1)
    }
}
`
  });
  const r = runLint('tst03-clean', ['-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 0, JSON.stringify(rows));
});

// 4. Default config (full frontend + SEMA + CHIR) on real @Test file
check('default-config-real-unittest-file', () => {
  const root = path.join(work, 'default-unittest');
  const src = path.join(root, 'src');
  fs.mkdirSync(src, {recursive: true});
  fs.writeFileSync(path.join(src, 'sample_test.cj'), `package sample
import std.unittest.*
import std.unittest.testmacro.*

@Test
class SampleTest {
    @TestCase
    func missingAssert(): Unit {
        let x: Int64 = 1
        println(x)
    }

    @TestCase
    func hasAssert(): Unit {
        @Assert(1 + 1, 2)
    }
}
`);
  const report = path.join(root, 'report.json');
  const r = runLint('default-unittest', ['-f', src, '-o', report], macroSdk ? {CANGJIE_HOME: macroSdk} : {});
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  const tst = rows.filter(x => x.defectType.startsWith('G_TST_'));
  assert.equal(tst.length, 1, JSON.stringify(tst));
  assert.equal(tst[0].defectType, 'G_TST_01_assertless_test');
});

check('test-quality-executable-paths-and-resolved-helpers', () => {
  const {root, src, report} = setupCase('paths', ALL_TST, {
    'paths_test.cj': `func verify(): Unit {}
func verify(x: Int64): Unit { @Assert(x == 1) }
func assertTrue(x: String): Unit { println(x) }
@Test
class Paths {
    @TestCase
    func dormant(): Unit { let f = { => @Assert(true) } }
    @TestCase
    func sleeps(): Unit {
        func unused(): Unit { sleep(Duration.second) }
        func called(): Unit { sleep(Duration.second) }
        called()
        called()
        @Assert(true)
    }
    @TestCase
    func siblings(): Unit {
        func inner(): Unit { @Assert(true) }
        func outer(): Unit { inner() }
        outer()
    }
    @TestCase
    func breaks(flag: Bool): Unit {
        for (i in 0..1) {
            if (flag) { break }
            @Assert(i == 0)
        }
    }
    @TestCase
    func checkedAfterLoop(flag: Bool): Unit {
        for (i in 0..1) { if (flag) { continue } }
        @Assert(true)
    }
    @TestCase
    func emptyOverload(): Unit { verify() }
    @TestCase
    func checkedOverload(): Unit { verify(1) }
    @TestCase
    func shadow(): Unit { assertTrue("just logging") }
}
`
  });
  const result = runLint('paths', ['-f', src, '-c', root, '-o', report]);
  assert.equal(result.status, 0, result.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.deepEqual(rows.map(r => [r.description.split(':')[0], r.description.split("'").at(-2)]), [
    ['G.TST.01', 'dormant'], ['G.TST.02', 'sleeps'], ['G.TST.03', 'breaks'],
    ['G.TST.01', 'emptyOverload'], ['G.TST.01', 'shadow']
  ]);
  assert.equal(rows[1].line, 11);
});

check('ratchet-directory-identity', () => {
  const moved = '@Test\nfunc moved(): Unit {}\n';
  const {root, src, report} = setupCase('directory-identity', ALL_TST, {
    'one/x_test.cj': 'package one\n' + moved,
    'two/x_test.cj': 'package two\n',
    'old/sub/x_test.cj': moved,
    'new/x_test.cj': moved
  });
  const dirs = (...names) => names.map(name => path.join(src, name)).join(' ');
  for (const [label, before, after] of [
    ['roots', dirs('one', 'two'), dirs('one', 'two')],
    ['suffix', dirs('old'), dirs('new')]
  ]) {
    const baseline = path.join(root, label + '.json');
    const base = runLint(label, ['-f', before, '-c', root, '-o', baseline]);
    assert.equal(base.status, 0, base.stderr);
    if (label === 'roots') {
      fs.writeFileSync(dirs('one/x_test.cj'), 'package one\n');
      fs.writeFileSync(dirs('two/x_test.cj'), 'package two\n' + moved);
    }
    const diff = runLint(label + '-diff', ['-f', after, '-c', root, '-o', report, '--baseline', baseline]);
    assert.equal(diff.status, 1, diff.stderr);
    assert.match(diff.stderr, /new=1, resolved=1/);
  }
});

// 5. --ratchet-diff / --baseline tests
check('ratchet-diff-unchanged-and-line-shifted-passes', () => {
  const rules = ['G.DCL.01', 'G.DCL.02', 'G.TST.01'];
  const {root, src, report: baseline} = setupCase('ratchet-base', rules, {
    'a.cj': `import std.unittest.*
import std.unittest.testmacro.*
public let x = 1
func f(): Unit {
    let v = 1
    if (true) {
        let v = 2
        println(v)
    }
    println(v)
}
@Test
class S {
    @TestCase
    func empty(): Unit { let y = 1 }
}
`
  });
  const sdkEnv = macroSdk ? {CANGJIE_HOME: macroSdk} : {};
  let r = runLint('ratchet-gen-base', ['-f', src, '-c', root, '-o', baseline], sdkEnv);
  assert.equal(r.status, 0, r.stderr);
  const baseRows = JSON.parse(fs.readFileSync(baseline, 'utf8'));
  assert.equal(baseRows.length, 3, JSON.stringify(baseRows));

  // Same code: exit 0, 0 new findings
  const outSame = path.join(root, 'same.json');
  r = runLint('ratchet-same', ['-f', src, '-c', root, '--ratchet-diff', baseline, '-o', outSame], sdkEnv);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(outSame, 'utf8')).length, 0);
  assert.match(r.stderr, /baseline=3, current=3, new=0, resolved=0/);

  // Shift every line down by 6 lines (including G.DCL.01 which embeds line numbers in description!): exit 0!
  fs.writeFileSync(path.join(src, 'a.cj'), '\n\n\n\n\n\n' + fs.readFileSync(path.join(src, 'a.cj'), 'utf8'));
  const outShift = path.join(root, 'shift.json');
  r = runLint('ratchet-shift', ['-f', src, '-c', root, '--ratchet-diff=' + baseline, '-o', outShift], sdkEnv);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(outShift, 'utf8')).length, 0);

  // Cross-worktree copy with different absolute path root: exit 0!
  const {root: root2, src: src2, report: outWT} = setupCase('ratchet-worktree', rules, {
    'a.cj': fs.readFileSync(path.join(src, 'a.cj'), 'utf8')
  });
  r = runLint('ratchet-worktree', ['-f', src2, '-c', root2, '--baseline', baseline, '-o', outWT], sdkEnv);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(outWT, 'utf8')).length, 0);

  // Add 1 new finding: exit 1, ONLY the new finding is emitted!
  fs.writeFileSync(path.join(src, 'b.cj'), 'public let newlyAdded = 2\n');
  const outNew = path.join(root, 'new.json');
  r = runLint('ratchet-new', ['-f', src, '-c', root, '--ratchet-diff', baseline, '-o', outNew], sdkEnv);
  assert.equal(r.status, 1, 'must fail when a new finding appears');
  const newRows = JSON.parse(fs.readFileSync(outNew, 'utf8'));
  assert.equal(newRows.length, 1, JSON.stringify(newRows));
  assert.ok(newRows[0].file.endsWith('/b.cj'));
  assert.match(newRows[0].description, /newlyAdded/);
  assert.match(r.stderr, /baseline=3, current=4, new=1, resolved=0/);

  // Net-zero swap (fix old finding in a.cj while keeping new finding in b.cj -> total 3 == 3): MUST STILL EXIT 1!
  fs.writeFileSync(path.join(src, 'a.cj'), fs.readFileSync(path.join(src, 'a.cj'), 'utf8').replace('public let x = 1', 'public let x: Int64 = 1'));
  const outSwap = path.join(root, 'swap.json');
  r = runLint('ratchet-swap', ['-f', src, '-c', root, '--ratchet-diff', baseline, '-o', outSwap], sdkEnv);
  assert.equal(r.status, 1, 'deleting one finding must not mask a new finding elsewhere');
  const swapRows = JSON.parse(fs.readFileSync(outSwap, 'utf8'));
  assert.equal(swapRows.length, 1);
  assert.ok(swapRows[0].file.endsWith('/b.cj'));
  assert.match(r.stderr, /baseline=3, current=3, new=1, resolved=1/);

  // Pay down debt (remove b.cj, keep fix in a.cj): exit 0, resolved=1!
  fs.unlinkSync(path.join(src, 'b.cj'));
  const outResolve = path.join(root, 'resolve.json');
  r = runLint('ratchet-resolve', ['-f', src, '-c', root, '--baseline=' + baseline, '-o', outResolve], sdkEnv);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(outResolve, 'utf8')).length, 0);
  assert.match(r.stderr, /baseline=3, current=2, new=0, resolved=1/);
});

check('ratchet-diff-duplicate-occurrence-fails', () => {
  const {root, src, report: baseline} = setupCase('ratchet-dup', ['G.TST.02'], {
    't_test.cj': `@Test
class S {
    @TestCase
    func flaky(): Unit {
        sleep(Duration.millisecond)
        @Assert(true)
    }
}
`
  });
  let r = runLint('ratchet-dup-base', ['-f', src, '-c', root, '-o', baseline]);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(baseline, 'utf8')).length, 1);

  // Add a second sleep in the same test function -> 2 occurrences vs 1 in baseline -> exit 1 with 1 new finding!
  fs.writeFileSync(path.join(src, 't_test.cj'), `@Test
class S {
    @TestCase
    func flaky(): Unit {
        sleep(Duration.millisecond)
        sleep(Duration.second)
        @Assert(true)
    }
}
`);
  const out = path.join(root, 'dup.json');
  r = runLint('ratchet-dup-new', ['-f', src, '-c', root, '--ratchet-diff', baseline, '-o', out]);
  assert.equal(r.status, 1);
  const rows = JSON.parse(fs.readFileSync(out, 'utf8'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].defectType, 'G_TST_02_sleep_in_test');
});

check('ratchet-diff-invalid-baseline-fails-closed', () => {
  const {root, src} = setupCase('ratchet-bad', ['G.DCL.02'], {
    'a.cj': 'public let x: Int64 = 1\n'
  });
  let r = runLint('ratchet-missing', ['-f', src, '-c', root, '--ratchet-diff', path.join(root, 'nope.json')]);
  assert.equal(r.status, 1);

  for (const option of ['--baseline', '--ratchet-diff']) {
    for (const args of [[option, ''], [option + '=']]) {
      const empty = runLint('empty-' + option + args.length, ['-f', src, '-c', root, ...args]);
      assert.equal(empty.status, 1);
      assert.ok(empty.stderr.includes('Option requires an argument: ' + option), empty.stderr);
    }
  }
  const malformed = path.join(root, 'bad.json');
  fs.writeFileSync(malformed, '{"not": "an array"}');
  r = runLint('ratchet-badjson', ['-f', src, '-c', root, '--ratchet-diff', malformed]);
  assert.equal(r.status, 1);
});

check('zh-locale-diagnostics-and-ratchet', () => {
  const {root, src, report} = setupCase('zh-tst', ALL_TST, {
    'a_test.cj': `@Test
class S {
    @TestCase
    func empty(): Unit { let x = 1 }
}
`
  });
  const r = runLint('zh-tst', ['--lang=zh', '-f', src, '-c', root, '-o', report]);
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(rows.length, 1);
  assert.match(rows[0].description, /G\.TST\.01：测试函数 'empty' 未执行任何断言/);
});

console.log(JSON.stringify({tests: checks.length, passed: checks.filter(c => c.pass).length}));
