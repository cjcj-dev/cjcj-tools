#!/usr/bin/env zx
// Run prebuilt executables by name through 'cjpm run --skip-build --name'. POSIX only: the executables are shell scripts.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
const [exeArg,outArg]=process.argv.slice(2);
assert(exeArg&&outArg,'usage: run-executable-name.mjs cjpm empty-directory');
const exe=path.resolve(exeArg),out=path.resolve(outArg),project=path.join(out,'project'),bin=path.join(project,'target/release/bin');
assert(!fs.existsSync(out)||fs.readdirSync(out).length===0,'use an empty directory');
fs.mkdirSync(path.join(project,'src'),{recursive:true});fs.mkdirSync(path.join(bin,'a'),{recursive:true});
fs.writeFileSync(path.join(project,'cjpm.toml'),'[package]\ncjc-version = "1.0.0"\nname = "app"\nversion = "1.0.0"\noutput-type = "executable"\n');
fs.writeFileSync(path.join(project,'src/main.cj'),'package app\nmain() {}\n');
const script=(file,name)=>fs.writeFileSync(file,`#!/bin/sh\necho 'RAN ${name}'\n`,{mode:0o755});
const run=(...args)=>spawnSync(exe,['run','--skip-build',...args],{cwd:project,encoding:'utf8'});
for(const name of ['main','main.exe','my-app_1.0','_app','pkg.sub','pkg@org','pkg.sub@org']) {
  script(path.join(bin,name),name);
  const result=run('--name',name);
  assert.equal(result.status,0,name+result.stdout+result.stderr);assert(result.stdout.includes('RAN '+name+'\n'),name);
}
// The organization is moved behind the package only for cross targets; no Wasm product exists here.
const wasm=run('--target','wasm32-wasi','--name','org::pkg');
assert.notEqual(wasm.status,0);assert.match(wasm.stdout+wasm.stderr,/can not find the '.*pkg@org\.wasm' file/);
// These files exist, so only the name check can stop them.
script(path.join(project,'target/release/outside'),'outside');script(path.join(bin,'a/b'),'a/b');script(path.join(bin,'a\\b'),'a\\b');
for(const name of ['../outside','../../../../../../../../../../bin/sh','/bin/sh','./main','a/b','a\\b','..','pkg@../outside','main\n','main;id']) {
  const result=run('--name',name);
  assert.notEqual(result.status,0,name);assert(!result.stdout.includes('RAN '),name);
  assert.match(result.stdout+result.stderr,/'--name' option expects a valid executable name/,JSON.stringify(name));
}
console.log('CJPM_RUN_EXECUTABLE_NAME_PASS');
