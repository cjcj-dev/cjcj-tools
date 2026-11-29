import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync, spawn} from 'node:child_process';
import {once} from 'node:events';

const [bin,dir] = process.argv.slice(2);
fs.mkdirSync(dir,{recursive:true});
const other=fs.mkdtempSync('/dev/shm/cjprof-copy-');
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
