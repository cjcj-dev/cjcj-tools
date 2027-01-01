#!/usr/bin/env node
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {parseArgs} from 'node:util';

const {values} = parseArgs({options: {prefix: {type: 'string'}, work: {type: 'string'}}});
const exe = path.resolve(values.prefix, 'bin', process.platform === 'win32' ? 'cjlint.exe' : 'cjlint');
const root = path.resolve(values.work);
const src = path.join(root, 'src');
const report = path.join(root, 'report.json');
fs.mkdirSync(root);
fs.mkdirSync(src);
fs.mkdirSync(path.join(root, 'config'));
fs.writeFileSync(path.join(root, 'config/cjlint_rule_list.json'),
    JSON.stringify({RuleList: ['AssertlessTest', 'SleepInTest']}));
const git = (...args) => execFileSync('git', args, {cwd: root});
git('init', '-q');
const file = path.join(src, '我的 suite_test.cj');
const original = `@Test
func legacy(): Unit {
    sleep(Duration.second)
}
`;
fs.writeFileSync(file, original);
git('add', 'src');
git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'baseline');

function lint(ref, expected, joined = false) {
    fs.rmSync(report, {force: true});
    const args = joined ? ['--ratchet-diff=' + ref] : ['--ratchet-diff', ref];
    const r = spawnSync(exe, ['-f', src, '-o', report, '-c', root, ...args],
        {cwd: root, encoding: 'utf8'});
    assert.equal(r.status, expected, r.stderr);
    if (!fs.existsSync(report)) {
        assert.equal(expected, 1);
        assert.match(r.stderr, /Git|git|revision/i);
        return null;
    }
    return JSON.parse(fs.readFileSync(report, 'utf8')).map(f => [f.defectType, f.line]);
}

assert.deepEqual(lint('HEAD', 0), []);
fs.writeFileSync(file, '// move old findings\n' + original + '\n@Test\nfunc extra(): Unit {}\n');
git('add', 'src');
assert.deepEqual(lint('HEAD', 1, true), [['G_TST_01_assertless_test', 8]]);
fs.writeFileSync(file, original.replace('second', 'millisecond'));
assert.deepEqual(lint('HEAD', 1), [['G_TST_02_sleep_in_test', 3]]);
fs.writeFileSync(file, original.replace('    sleep(Duration.second)\n', ''));
assert.deepEqual(lint('HEAD', 0), []);
fs.writeFileSync(path.join(src, 'new_test.cj'), '@Test\nfunc newCase(): Unit {}\n');
assert.deepEqual(lint('HEAD', 1), [['G_TST_01_assertless_test', 2]]);
assert.equal(lint('no-such-ref', 1), null);
console.log('PASS changed lines against a Git ref and named test rules');
