import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [fmt,root]=process.argv.slice(2);
const template=fs.readFileSync(new URL('../config/cangjie-format.toml',import.meta.url),'utf8');
const chain=fs.readFileSync(new URL('chain-comment.cj',import.meta.url),'utf8');
const plain=chain.replace(/ \/\/ keep\n +/, '');
const cases=[
 ['chain-comment',null,null,s=>{assert.notEqual(s,chain);assert.match(s,/class A \{/);assert.match(s,/\.next\(\) \/\/ keep\n +\.next\(\)/);},'7',chain],
 ['chain-flat',null,null,s=>assert.match(s,/a\.next\(\)\.next\(\)\.value\(\)/),'7',plain],
 ['chain-wrapped',22,null,s=>assert.match(s,/\n +\.next\(\)\n +\.value\(\)/),'7',plain],
 ['inline',80,'println(if (true) { "a  b" } else { "c" })',s=>assert.match(s,/    println\(if \(true\) \{\n        "a  b"\n    \} else/),'a  b'],
 ['wrapped',22,'println(if (12345 > 0) { 7 } else { 0 })',s=>assert.match(s,/    println\(\n        if/),'7'],
 ['list',28,'let a=[101,102,103,104,105,106,107,108]\nprintln(a[0])',s=>assert.match(s,/\[\n +101, 102,/),'101'],
 ['comment',34,'println("1234567890") // keep this',s=>{assert.match(s,/println\(\n/);assert(s.split('\n').every(l=>l.length<=34));},'1234567890'],
 ['interpolated',24,'println("${(if (true) { "a  b" } else { "c" })}")',s=>assert(s.split('\n').some(l=>l.includes('"${(if (true) { "a  b" } else { "c" })}"'))),'a  b'],
 ['literal',22,'println("this very long  literal stays intact")',s=>assert(s.includes('"this very long  literal stays intact"')),'this very long  literal stays intact'],
 ['star-only-block-comment',null,null,s=>{assert.match(s,/\/\* \*\//);assert.match(s,/\/\*\* \*\//);},'ok','/*\r\n**/\n/**\r\n**/\nmain() {\n    println("ok")\n}\n']
];
let failed=0;
for(const [name,width,code,check,expected,program] of cases){
 const dir=path.join(root,name);fs.mkdirSync(dir,{recursive:true});
 const input=path.join(dir,'in.cj'),first=path.join(dir,'first.cj'),second=path.join(dir,'second.cj'),conf=path.join(dir,'config.toml');
 fs.writeFileSync(conf,template.replace('Length = 120','Length = '+width));fs.writeFileSync(input,program??'main(){\n'+code+'\n}\n');
 function run(cmd,args) {const p=spawnSync(cmd,args,{encoding:'utf8'});console.log(JSON.stringify({cmd,args,rc:p.status,err:p.stderr}));assert.equal(p.status,0);return p.stdout;}
 try{
   const config=width===null?[]:['-c',conf];
   assert.doesNotMatch(run(fmt,['-f',input,'-o',first,...config]),/original source retained/i);const text=fs.readFileSync(first,'utf8');check(text);
   assert.doesNotMatch(run(fmt,['-f',first,'-o',second,...config]),/original source retained/i);assert.equal(fs.readFileSync(second,'utf8'),text);
   fs.utimesSync(second, 1, 1);
   const before=fs.statSync(second,{bigint:true}).mtimeNs;
   run(fmt,['-f',second,...config]);
   assert.equal(fs.statSync(second,{bigint:true}).mtimeNs,before,'unchanged input was rewritten');
   const exe=path.join(dir,'program');run(path.join(process.env.CANGJIE_HOME,'bin/cjc'),[first,'-o',exe]);
   assert.equal(run(exe,[]).trim(),expected);console.log('PASS',name);
 }catch(e){failed++;console.log('FAIL',name,e.message);}
}
process.exitCode=failed?1:0;
