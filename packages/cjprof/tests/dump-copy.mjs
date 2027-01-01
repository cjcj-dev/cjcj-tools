import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync, spawn} from 'node:child_process';
import {once} from 'node:events';

const [bin,dir,otherDevice='/dev/shm'] = process.argv.slice(2);
fs.mkdirSync(dir,{recursive:true});
const other=fs.mkdtempSync(path.join(otherDevice,'cjprof-copy-'));
const bytes=Buffer.alloc(140001, 42);
const source=path.join(dir,'item_data.dat');
const child=spawn(process.execPath,['-e',`process.on('SIGUSR1',()=>require('fs').writeFileSync('item_data.dat',Buffer.alloc(140001,42))); console.log('ready'); setInterval(()=>{},1000)`],{cwd:dir,stdio:['ignore','pipe','inherit']});
try {
  await once(child.stdout,'data');
  assert.notEqual(fs.statSync(dir).dev, fs.statSync(other).dev);
  const failures=[];
  for(const [target,rc] of [[path.join(other,'dump'),0],[other,1],[path.join(dir,'ordinary'),0]]){
    const result=spawnSync(bin,['heap','-d',String(child.pid),'-o',target],{timeout:5000,encoding:'utf8'});
    console.log(target,result.status,result.stdout);
    try {
      assert.equal(result.status,rc);
      assert.deepEqual(fs.readFileSync(rc ? source : target),bytes);
      assert.equal(fs.existsSync(source),!!rc);
      console.log('PASS',target);
    } catch(e) { failures.push([target,e.message]);console.error('FAIL',target); }
  }
  assert.deepEqual(failures,[]);
}finally{child.kill();await once(child,'exit');fs.rmSync(other,{recursive:true,force:true});}

// Exercise real directory permission failures. For root, drop only the permission
// override in the CLI; keep the same uid so signaling the producer is permitted.
const previous=Buffer.from('previous dump');
for(const phase of ['before-publish','after-publish']){
  const root=fs.mkdtempSync(path.join(dir,'permissions-'));
  const cwd=path.join(root,'producer'),ready=path.join(root,'ready');
  const dstDir=fs.mkdtempSync(path.join(otherDevice,'cjprof-target-'));
  const target=path.join(dstDir,'dump'),src=path.join(cwd,'item_data.dat');
  fs.mkdirSync(cwd);fs.mkdirSync(ready);
  fs.writeFileSync(target,previous);fs.writeFileSync(path.join(ready,'item_data.dat'),bytes);
  // Publish the finished source and its directory permissions together, so
  // no consumer can race between observing the bytes and observing the mode.
  if(phase==='after-publish')fs.chmodSync(ready,0o555);
  else fs.chmodSync(dstDir,0o555);
  const child=spawn(process.execPath,['-e',`const fs=require('node:fs');
    process.on('SIGUSR1',()=>fs.renameSync(process.argv[1],process.argv[2]));
    console.log('ready');setInterval(()=>{},1000)`,ready,cwd],{cwd,stdio:['ignore','pipe','inherit']});
  try{
    await once(child.stdout,'data');
    assert.notEqual(fs.statSync(cwd).dev,fs.statSync(dstDir).dev);
    const args=[bin,'heap','-d',String(child.pid),'-o',target];
    if(process.getuid()===0)args.unshift('setpriv','--bounding-set=-dac_override','--');
    const result=spawnSync(args[0],args.slice(1),{timeout:5000,encoding:'utf8'});
    const diagnostic=result.stdout+result.stderr;
    console.log(phase,result.status,diagnostic);
    const published=phase==='after-publish';
    assert.deepEqual(fs.readFileSync(src),bytes);
    assert.deepEqual(fs.readFileSync(target),published?bytes:previous);
    assert.equal(result.status,published?2:1);
    assert(diagnostic.includes(published?`published to '${target}'; source not removed: '${src}'`:`not published to '${target}'`),diagnostic);
    console.log('PASS',phase);
  }finally{
    child.kill();await once(child,'exit');
    for(const d of [cwd,ready,dstDir])if(fs.existsSync(d))fs.chmodSync(d,0o755);
    fs.rmSync(root,{recursive:true,force:true});fs.rmSync(dstDir,{recursive:true,force:true});
  }
}
