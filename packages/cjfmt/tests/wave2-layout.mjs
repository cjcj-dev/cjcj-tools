import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [fmt,root]=process.argv.slice(2);
const template=fs.readFileSync(new URL('../config/cangjie-format.toml',import.meta.url),'utf8');
const cases=[
 ['list',28,'let a=[101,102,103,104,105,106,107,108]\nprintln(a[0])',s=>assert.match(s,/\[\n +101, 102,/),'101'],
 ['comment',34,'println("1234567890") // keep this',s=>{assert.match(s,/println\(\n/);assert(s.split('\n').every(l=>l.length<=34));},'1234567890'],
 ['literal',22,'println("this very long  literal stays intact")',s=>assert(s.includes('"this very long  literal stays intact"')),'this very long  literal stays intact']
];
let failed=0;
for(const [name,width,code,check,expected] of cases){
 const dir=path.join(root,name);fs.mkdirSync(dir,{recursive:true});
 const input=path.join(dir,'in.cj'),first=path.join(dir,'first.cj'),second=path.join(dir,'second.cj'),conf=path.join(dir,'config.toml');
 fs.writeFileSync(conf,template.replace('Length = 120','Length = '+width));fs.writeFileSync(input,'main(){\n'+code+'\n}\n');
 function run(cmd,args) {const p=spawnSync(cmd,args,{encoding:'utf8'});console.log(JSON.stringify({cmd,args,rc:p.status,err:p.stderr}));assert.equal(p.status,0);return p.stdout;}
 try{
   run(fmt,['-f',input,'-o',first,'-c',conf]);const text=fs.readFileSync(first,'utf8');check(text);
   run(fmt,['-f',first,'-o',second,'-c',conf]);assert.equal(fs.readFileSync(second,'utf8'),text);
   const exe=path.join(dir,'program');run(path.join(process.env.CANGJIE_HOME,'bin/cjc'),[first,'-o',exe]);
   assert.equal(run(exe,[]).trim(),expected);console.log('PASS',name);
 }catch(e){failed++;console.log('FAIL',name,e.message);}
}
process.exitCode=failed?1:0;
