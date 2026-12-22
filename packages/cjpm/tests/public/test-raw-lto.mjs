#!/usr/bin/env node
// node test-raw-lto.mjs <cjpm> <fresh-work-dir>: options accepted by `cjpm build` also work in `cjpm test`.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [cjpm, work] = process.argv.slice(2).map(file => path.resolve(file));
assert(!fs.existsSync(work), 'use a fresh work directory');
let failed = 0;
for (const [index, option] of ['--lto=none','--lto none','--lto=full --lto=none'].entries()) {
  const project = work+'/'+index;
  fs.mkdirSync(project+'/src', {recursive:true});
  fs.writeFileSync(project+'/cjpm.toml', '[package]\nname = "raw"\nversion = "1.0.0"\ncjc-version = "1.0.0"\n'+
    'output-type = "static"\ncompile-option = '+JSON.stringify(option)+'\n');
  fs.writeFileSync(project+'/src/lib.cj', 'package raw\npublic func value(): Int64 { 41 }\n');
  fs.writeFileSync(project+'/src/lib_test.cj',
    'package raw\nimport std.unittest.*\nimport std.unittest.testmacro.*\n@Test\nfunc check(): Unit { @Expect(value(), 41) }\n');
  for (const command of ['build','test']) {
    const p = spawnSync(cjpm, [command,'-V'], {cwd:project, encoding:'utf8'});
    fs.writeFileSync(project+'/'+command+'.log', p.stdout+p.stderr);
    if (p.status !== 0) failed++;
    console.log((p.status === 0 ? 'ok   ' : 'FAIL ')+command+' '+option+' rc='+p.status);
  }
}
console.log(failed ? 'TEST_RAW_LTO_FAIL '+failed : 'TEST_RAW_LTO_PASS');
process.exit(failed ? 1 : 0);
