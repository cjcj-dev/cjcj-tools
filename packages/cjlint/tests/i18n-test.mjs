#!/usr/bin/env node
import assert from 'node:assert/strict';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';

const {values:v}=parseArgs({options:{prefix:{type:'string'}}});
assert.ok(v.prefix, '--prefix required');
const source=path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const exe=path.resolve(v.prefix, 'bin', process.platform === 'win32' ? 'cjlint.exe' : 'cjlint');

function cleanEnv(locale) {
  const env={...process.env, LANG:locale};
  for (const name of ['CJCJ_LANG', 'LC_ALL', 'LC_MESSAGES']) delete env[name];
  return env;
}

function run(args, env) {
  return spawnSync(exe, args, {cwd:source, env, encoding:'utf8'});
}

let result=run(['--lang=zh', '--help'], cleanEnv('en_US.UTF-8'));
assert.equal(result.status, 0, 'zh help exits successfully');
assert.match(result.stdout, /^用法：cjlint/m, 'zh help uses Chinese usage text');
assert.doesNotMatch(result.stdout, /^Usage:/m, 'zh help does not use English usage text');

result=run(['--lang', 'en', '--help'], cleanEnv('zh_CN.UTF-8'));
assert.equal(result.status, 0, 'en help exits successfully');
assert.match(result.stdout, /^Usage: cjlint/m, 'en help uses English usage text');

result=run(['--help'], cleanEnv('zh_CN.UTF-8'));
assert.equal(result.status, 0, 'LANG zh_CN help exits successfully');
assert.match(result.stdout, /^用法：cjlint/m, 'LANG zh_CN selects Chinese');

result=run(['--lang=en', '--help'], cleanEnv('zh_CN.UTF-8'));
assert.equal(result.status, 0, 'explicit English override exits successfully');
assert.match(result.stdout, /^Usage: cjlint/m, '--lang=en overrides LANG=zh_CN.UTF-8');

result=run(['--lang=fr', '--help'], cleanEnv('zh_CN.UTF-8'));
assert.equal(result.status, 1, 'invalid --lang exits with an error');
assert.match(result.stderr, /--lang 值无效：fr|Invalid --lang value: fr/, 'invalid --lang reports a localized error');
