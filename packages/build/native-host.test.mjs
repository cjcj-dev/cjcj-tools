import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

import {frontendLlvmLibraries} from './native-host.mjs';

test('frontendLlvmLibraries derives matching libLLVM-Foundation-<ver>.dll on win32', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cjcj-tools-llvm-'));
  try {
    const llvm23 = path.join(dir, 'libLLVM-23.1.dll');
    const foundation23 = path.join(dir, 'libLLVM-Foundation-23.1.dll');
    fs.writeFileSync(llvm23, '');
    fs.writeFileSync(foundation23, '');

    assert.deepEqual(frontendLlvmLibraries(llvm23, 'win32'), [llvm23, foundation23]);
    assert.deepEqual(frontendLlvmLibraries(llvm23, 'linux'), [llvm23]);

    const llvm15 = path.join(dir, 'libLLVM-15.dll');
    const foundation15 = path.join(dir, 'libLLVM-Foundation-15.dll');
    fs.writeFileSync(llvm15, '');
    fs.writeFileSync(foundation15, '');
    assert.deepEqual(frontendLlvmLibraries(llvm15, 'win32'), [llvm15, foundation15]);

    const llvm24 = path.join(dir, 'libLLVM-24.0.dll');
    fs.writeFileSync(llvm24, '');
    assert.deepEqual(frontendLlvmLibraries(llvm24, 'win32'), [llvm24]);
  } finally {
    fs.rmSync(dir, {recursive: true, force: true});
  }
});
