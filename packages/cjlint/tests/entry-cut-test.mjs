#!/usr/bin/env zx
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {parseArgs} from 'node:util';
import {fileURLToPath} from 'node:url';

const {values:v}=parseArgs({options:{'build-dir':{type:'string'},prefix:{type:'string'},work:{type:'string'},jobs:{type:'string',default:'4'}}});
for (const key of ['build-dir','prefix','work']) assert.ok(v[key],`--${key} required`);
const source=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const tools=path.resolve(source,'../..');
const work=path.resolve(v.work);
fs.mkdirSync(work,{recursive:false});

const metadata=JSON.parse(fs.readFileSync(path.join(v['build-dir'],'product.json'),'utf8'));
const {frontend,host,packageManager,analysis}=metadata;
const commands=[];
function run(name,args,expected=0) {
  const out=fs.openSync(path.join(work,name+'.stdout'),'w');
  const err=fs.openSync(path.join(work,name+'.stderr'),'w');
  const r=spawnSync(args[0],args.slice(1),{cwd:work,stdio:['ignore',out,err]});
  fs.closeSync(out);
  fs.closeSync(err);
  commands.push({name,args,cwd:work,rc:r.status,signal:r.signal,error:r.error?.message??null});
  fs.writeFileSync(path.join(work,'commands.json'),JSON.stringify(commands,null,2)+'\n');
  assert.equal(r.status,expected,name);
}

function buildInstall(arm) {
  const build=path.join(work,arm,'build');
  const prefix=path.join(work,arm,'install');
  const args=[process.execPath,path.join(tools,'build.mjs')];
  run(arm+'-build',[...args,'build','--tool','cjlint','--build-root',build,'--',
    '--sdk',host.sdk,'--cjpm-sdk',packageManager.sdk,'--analysis-sdk',analysis.sdk,
    '--frontend-source',frontend.source,'--frontend-ref',frontend.ref,'--frontend-artifacts',frontend.artifacts,
    '--frontend-runtime-object',frontend.runtimeObject,'--llvm-shim',frontend.llvmShim,'--llvm-library',frontend.llvmLibrary,
    '--jobs',v.jobs]);
  run(arm+'-install',[...args,'install','--tool','cjlint','--build-root',build,'--prefix',prefix,'--','--analysis-sdk',analysis.sdk]);
  return prefix;
}

function test(name,prefix,selected,expected=0) {
  run(name,[process.execPath,path.join(source,'tests/product-test.mjs'),'--prefix',prefix,
    '--work',path.join(work,name),'--case',selected],expected);
}

test('candidate-target',v.prefix,'immutable-sdk-positive');
test('candidate-reassigned',v.prefix,'immutable-sdk-reassigned-control');
const file=path.join(source,'src/DataflowRules.cj');
const before=fs.readFileSync(file,'utf8');
const from='if (selected.contains("G.VAR.01")) { ImmutableCheck(findings, source).run(pkg, declarations, bodies) }';
const to='if (selected.contains("G.VAR.01")) { () }';
assert.equal(before.split(from).length,2,'one real CHIR consumer dispatch');
const line=before.slice(0,before.indexOf(from)).split('\n').length;
const relative='packages/cjlint/src/DataflowRules.cj';
fs.writeFileSync(path.join(work,'cut.diff'),`--- a/${relative}\n+++ b/${relative}\n@@ -${line},1 +${line},1 @@\n-    ${from}\n+    ${to}\n`);

try {
  fs.writeFileSync(file,before.replace(from,to));
  const cut=buildInstall('cut');
  test('cut-target',cut,'immutable-sdk-positive',1);
  const actual=JSON.parse(fs.readFileSync(path.join(work,'cut-target/commands.json'),'utf8'));
  assert.equal(actual.length,1);
  assert.equal(actual[0].rc,0,'product ran before the finding assertion');
  const assertions=JSON.parse(fs.readFileSync(path.join(work,'cut-target/assertions.json'),'utf8'));
  assert.equal(assertions[0].pass,false);
  assert.ok(assertions[0].error.includes('target rule diagnostics'),'target assertion executed');
  test('cut-immutable-control',cut,'immutable-sdk-let-control');
  test('cut-reassigned-control',cut,'immutable-sdk-reassigned-control');
  test('cut-independent-chir',cut,'spawn-mutex-global-positive');
  test('cut-sema-error-control',cut,'interface-mutation-positive');
} finally {
  fs.writeFileSync(file,before);
  assert.equal(fs.readFileSync(file,'utf8'),before);
  fs.writeFileSync(path.join(work,'source-restored.json'),JSON.stringify({file,restored:true})+'\n');
  const restored=buildInstall('restored');
  test('restored-target',restored,'immutable-sdk-positive');
  test('restored-reassigned',restored,'immutable-sdk-reassigned-control');
  test('restored-independent-chir',restored,'spawn-mutex-global-positive');
  test('restored-sema-error-control',restored,'interface-mutation-positive');
}
fs.writeFileSync(path.join(work,'result.json'),JSON.stringify({pass:true,commands:commands.length},null,2)+'\n');
