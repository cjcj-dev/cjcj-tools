// Usage: node i18n.mjs TOOL
// Checks language selection of the built tool: '--lang', the environment and invalid values.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

const tool = path.resolve(process.argv[2]);
const help = ['--help'];
const wrong = ['heap', 'extra'];
const text = {
  help: {en: 'The supported commands are:', zh: '支持的命令：'},
  wrong: {en: 'unexpected heap operand extra', zh: 'heap 命令不接受的参数 extra'},
};

function run(args, env = {}, cwd) {
  const clean = {...process.env};
  for (const name of ['CJCJ_LANG', 'LC_ALL', 'LC_MESSAGES', 'LANG']) delete clean[name];
  const result = spawnSync(tool, args, {cwd, env: {...clean, ...env}, encoding: 'utf8', timeout: 60000});
  assert.equal(result.error, undefined);
  return {code: result.status, out: result.stdout, all: result.stdout + result.stderr};
}
const chinese = value => assert.match(value, /[\u4e00-\u9fff]/);
const english = value => assert.doesNotMatch(value, /[\u4e00-\u9fff]/);

function helpIn(language, args, env) {
  const result = run([...args, ...help], env);
  assert.equal(result.code, 0);
  assert.ok(result.all.includes(text.help[language]), result.all);
  assert.ok(result.all.includes('--lang'), result.all);
  (language === 'zh' ? chinese : english)(result.all);
}

test('help follows the environment', () => {
  helpIn('en', [], {});
  helpIn('zh', [], {LANG: 'zh_CN.UTF-8'});
  helpIn('en', [], {LANG: 'C.UTF-8'});
  helpIn('en', [], {LANG: 'fr_FR.UTF-8'});
});
test('environment precedence', () => {
  helpIn('zh', [], {CJCJ_LANG: 'zh', LC_ALL: 'C', LANG: 'en_US.UTF-8'});
  helpIn('en', [], {LC_ALL: 'C', LC_MESSAGES: 'zh_CN.UTF-8', LANG: 'zh_CN.UTF-8'});
  helpIn('zh', [], {LC_MESSAGES: 'zh_CN.UTF-8', LANG: 'en_US.UTF-8'});
});
test('--lang wins over the environment', () => {
  helpIn('en', ['--lang=en'], {CJCJ_LANG: 'zh', LANG: 'zh_CN.UTF-8'});
  helpIn('zh', ['--lang=zh'], {LANG: 'en_US.UTF-8'});
  helpIn('zh', ['--lang', 'ZH-cn'], {});
  helpIn('en', ['--lang', 'en_US'], {LANG: 'zh_CN.UTF-8'});
  helpIn('zh', ['--lang=auto'], {LANG: 'zh_CN.UTF-8'});
});
test('--lang after the other options', () => {
  const result = run([...help, '--lang=zh']);
  assert.equal(result.code, 0);
  assert.ok(result.all.includes(text.help.zh), result.all);
});
test('usage errors are localized', () => {
  for (const language of ['en', 'zh']) {
    const result = run([`--lang=${language}`, ...wrong]);
    assert.notEqual(result.code, 0);
    assert.ok(result.all.includes(text.wrong[language]), result.all);
  }
});
test('an invalid or missing --lang value fails cleanly', () => {
  for (const [args, env, expected] of [
    [['--lang=invalid', ...help], {}, "invalid value 'invalid'"],
    [['--lang=invalid', ...help], {LANG: 'zh_CN.UTF-8'}, "'invalid' 无效"],
    [['--lang'], {}, 'needs a value'],
  ]) {
    const result = run(args, env);
    assert.equal(result.code, 1);
    assert.equal(result.out, '');
    assert.ok(result.all.includes(expected), result.all);
    assert.doesNotMatch(result.all, /[Ee]xception|\bat /);
  }
});
test('arguments of the profiled command are not interpreted', t => {
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), 'cjprof-lang-'));
  t.after(() => fs.rmSync(cwd, {recursive: true, force: true}));
  for (const args of [['record', '--', 'true', '--lang=invalid'], ['record', '-f', '100', 'true', '--lang=invalid']]) {
    assert.doesNotMatch(run(args, {}, cwd).all, /option '--lang'/);
  }
  assert.match(run(['record', '-f', '100', '--lang=invalid', 'true'], {}, cwd).all, /option '--lang'/);
});
