import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

for (const tool of ['hle','lsp']) {
  test(`${tool} refuses unowned directories and aliases before modifying files`, t => {
    const work = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'build safety-'));
    t.after(() => fs.rmSync(work, {recursive:true, force:true}));
    // Even a broken clean must never be exercised on the real checkout.
    const repo = path.join(work,'repo'), source = path.join(repo,'packages',tool);
    for (const dir of ['build',tool+'/build']) {
      fs.cpSync(path.resolve(import.meta.dirname,'../packages',dir),path.join(repo,'packages',dir),{recursive:true});
    }
    for (const dir of ['src','protocol']) fs.mkdirSync(path.join(source,dir));
    fs.writeFileSync(path.join(source,'cjpm.toml.in'),'');
    function invoke(dir, verb = 'build') {
      const args = tool==='hle' ? [verb,'--build-dir',dir] :
        ['--build',dir,'--sdk',work,'--frontend',source,'--cjpm',path.join(work,'missing')];
      return spawnSync(process.execPath,[path.join(source,'build/build.mjs'),...args],{
        cwd:work, encoding:'utf8',env:{...process.env,CANGJIE_HOME:work,CANGJIE_STDX_PATH:work}
      });
    }
    const unrelated = path.join(work,'unrelated');
    fs.mkdirSync(path.join(unrelated,'src'),{recursive:true});
    const sentinel = path.join(unrelated,'src/keep');
    fs.writeFileSync(sentinel,'unrelated');
    const alias = path.join(work,'alias');
    fs.symlinkSync(unrelated,alias,'junction');
    function refused(dir, verb) {
      const p = invoke(dir,verb);
      assert.equal(fs.readFileSync(sentinel,'utf8'),'unrelated');
      assert.equal(p.status,1);
      assert.match(p.stderr,/Unsafe build directory/);
    }
    for (const dir of [unrelated,alias,path.join(alias,'new'),repo,source,path.join(source,'src/new'),work]) {
      if (tool==='hle') refused(dir,'clean');
      refused(dir,'build');
    }
    assert.deepEqual(fs.readdirSync(unrelated),['src']);
    fs.writeFileSync(path.join(unrelated,'.cjcj-tool-build'),'wrong owner');
    refused(unrelated);
    const owned = path.join(work,'owned');
    invoke(owned);
    assert.ok(fs.statSync(path.join(owned,'.cjcj-tool-build')).isFile());
    if (tool==='hle') {
      assert.equal(invoke(owned,'clean').status,0);
      assert.ok(!fs.existsSync(owned));
      invoke(owned);
      fs.writeFileSync(path.join(owned,'keep'),'unrelated');
      assert.equal(invoke(owned,'clean').status,0);
      assert.deepEqual(fs.readdirSync(owned),['keep']);
    } else {
      fs.writeFileSync(path.join(owned,'src/stale'),'old mirror');
      invoke(owned);
      assert.ok(!fs.existsSync(path.join(owned,'src/stale')));
      fs.rmdirSync(path.join(owned,'src'));
      fs.symlinkSync(path.join(unrelated,'src'),path.join(owned,'src'),'junction');
      refused(owned);
    }
  });
}
