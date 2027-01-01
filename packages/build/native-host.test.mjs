import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {frontendSupport} from './native-host.mjs';

test('frontend support comes from the selected runtime configuration directory', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'frontend-'));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  const config = path.join(dir, 'cjc_runtime_config.o');
  const support = path.join(dir, 'libcjselfhost_support.a');
  fs.writeFileSync(path.join(dir, 'other.a'), '');
  assert.deepEqual(frontendSupport(config), []);
  fs.writeFileSync(support, '');
  assert.deepEqual(frontendSupport(config), [support]);
});
