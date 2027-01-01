#!/usr/bin/env zx
import {windows, frontendCxxLibraries, frontendLlvmLibraries, hostTriple, tuple, executable, buildEnv, loaderEnv, nativePackageOptions, installDlls} from '../../build/native-host.mjs';
import fs from 'node:fs';
import {prepareBuildDirectory} from '../../build/build-directory.mjs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {spawnSync} from 'node:child_process';
const {values:o}=parseArgs({options:Object.fromEntries(['phase','frontend','frontend-packages','cjcj-dir','runtime-config','sdk','cjpm','build','jobs','server','json-build','llvm-shim','llvm-library','install'].map(k=>[k,{type:'string'}]))});
if(o.phase && !['build','install'].includes(o.phase))throw Error('Invalid --phase');
function install(build,prefix) {
 const facts=JSON.parse(fs.readFileSync(build+'/server-build-command.json','utf8'));
 if(facts.rc!==0||!facts.inputs?.sdk||!facts.inputs?.llvmLibrary)throw Error('No successful normal server build with install inputs');
 fs.mkdirSync(prefix+'/bin',{recursive:true});fs.mkdirSync(prefix+'/lib',{recursive:true});
 fs.copyFileSync(executable(build+'/server/target/release/bin/main'),executable(prefix+'/bin/cangjie-lsp'));fs.chmodSync(executable(prefix+'/bin/cangjie-lsp'),0o755);
 if(windows){installDlls({sdk:facts.inputs.sdk,images:[executable(prefix+'/bin/cangjie-lsp')],prefix,llvm:facts.inputs.llvmLibrary});return;}
 fs.cpSync(path.join(facts.inputs.sdk,'runtime/lib',tuple),prefix+'/lib',{recursive:true,dereference:true});
 fs.copyFileSync(fs.realpathSync(facts.inputs.llvmLibrary),prefix+'/lib/'+path.basename(facts.inputs.llvmLibrary));
}
if(o.phase==='install') {
 if(!o.build||!o.install)throw Error('Install requires --build and --install');
 install(path.resolve(o.build),path.resolve(o.install));process.exit(0);
}
for(const k of ['sdk','cjpm','build'])if(!o[k])throw Error('Missing --'+k);
if(Boolean(o.frontend)===Boolean(o['frontend-packages']))throw Error('Select source --frontend or shared --frontend-packages');
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..'),build=path.resolve(o.build),frontend=o.frontend?path.resolve(o.frontend):null,sdk=path.resolve(o.sdk);
const cjpmSdk=path.resolve(path.dirname(o.cjpm),'../..');
const cjpmEnv={...buildEnv(sdk,cjpmSdk),
 ...loaderEnv([path.join(cjpmSdk,'runtime/lib',tuple),path.join(cjpmSdk,'lib',tuple),path.join(cjpmSdk,'third_party/llvm/lib'),path.join(cjpmSdk,'tools/lib')])};
delete cjpmEnv.LD_PRELOAD;delete cjpmEnv.LD_AUDIT;
const jobs=o.jobs??'4';if(!/^[1-9][0-9]*$/.test(jobs))throw Error('Invalid jobs');
prepareBuildDirectory(root,build,{inputs:[frontend??o['frontend-packages']]});
// CJPM requires src-dir inside its module. This is the normal build workspace
// copy of this tool's source; dependency packages remain the selected input.
function copySource(from,to) {
 fs.mkdirSync(to,{recursive:true});
 for(const e of fs.readdirSync(from,{withFileTypes:true})) {
  const a=path.join(from,e.name),b=path.join(to,e.name);
  if(e.isDirectory())copySource(a,b);
  else if(!fs.existsSync(b)||!fs.readFileSync(a).equals(fs.readFileSync(b)))fs.copyFileSync(a,b);
 }
 for(const e of fs.readdirSync(to))if(!fs.existsSync(path.join(from,e)))fs.rmSync(path.join(to,e),{recursive:true,force:true});
}
copySource(root+'/src',build+'/src');copySource(root+'/protocol',build+'/protocol');
let manifest=fs.readFileSync(root+'/cjpm.toml.in','utf8');
if(frontend){manifest=manifest.replaceAll('@FRONTEND@',frontend.replaceAll('\\','/'));}
else {
 manifest=manifest.replace(/^"cjcj::.*$/gm,'');
 const dirs=['basic','utils','lex','option','ast','parse','flatbuffers','conditional_compilation','modules','macro_pkg','meta_transformation','mangle','sema','chir','codegen','incremental_compilation','frontend'].map(name=>path.resolve(o['frontend-packages'],name+'@cjcj').replaceAll('\\','/'));
 manifest+='\n[target.'+hostTriple+'.bin-dependencies]\npath-option = '+JSON.stringify(dirs)+'\n';
}
if(o['runtime-config'])manifest=manifest.replace('output-type = "static"','output-type = "static"\n'+nativePackageOptions(build,[path.resolve(o['runtime-config'])]));
fs.writeFileSync(build+'/cjpm.toml',manifest);
const argv=[o.cjpm,'build','--target-dir',build+'/target','-j',jobs,'-V'];
const started=new Date().toISOString();
const r=spawnSync(argv[0],argv.slice(1),{cwd:build,env:cjpmEnv,stdio:'inherit'});
fs.writeFileSync(build+'/build-command.json',JSON.stringify({argv,cwd:build,started,ended:new Date().toISOString(),rc:r.status,signal:r.signal,error:r.error?.message??null},null,2));
if(r.status!==0)process.exit(r.status??1);
if(o.server){
 for(const key of ['frontend-packages','runtime-config','json-build','llvm-shim','llvm-library'])if(!o[key])throw Error('Server requires --'+key);
 const app=build+'/server';fs.mkdirSync(app,{recursive:true});copySource(root+'/server/src',app+'/src');
 const names=['basic','utils','lex','option','ast','parse','flatbuffers','conditional_compilation','modules','macro_pkg','meta_transformation','mangle','sema','chir','codegen','incremental_compilation','frontend'];
 const bins=names.map(name=>path.resolve(o['frontend-packages'],name+'@cjcj'));
 // The full Windows stdx install publishes CJOs and archives together.
 const installedStdx=path.resolve(o['json-build'],tuple,'static/stdx');
 const stdxModules=windows?installedStdx:path.resolve(o['json-build'],'modules',tuple,'stdx');
 const stdxLib=windows?installedStdx:path.resolve(o['json-build'],'lib',tuple);
 bins.push(build+'/target/release/cangjie_lsp_core',build+'/target/release/cangjie_lsp_protocol',stdxModules);
 const link=[o['runtime-config'],o['llvm-shim'],...frontendLlvmLibraries(o['llvm-library']),...frontendCxxLibraries(),
 path.join(stdxLib,'libstdx.encoding.json.a'),
 ...(windows?[path.join(stdxLib,'libstdx.encoding.jsonFFI.a')]:[]),
 path.join(stdxLib,'libstdx.serialization.serialization.a')];
 // ELF std.ast must call the compiler's macro-context adapters in this
 // executable. Its own C++ entry points expect a different context object.
 if(process.platform==='linux'){
  // Match the v0.0.9 compiler's runtime initialization for repeated in-process
  // SEMA. Older standalone shim bundles may not supply these objects.
  const checkout=o['cjcj-dir']??process.env.CJCJ_DIR;
  const shims=checkout?path.resolve(checkout,'runtime_shim'):path.dirname(path.resolve(o['runtime-config']));
  const support=path.join(shims,'libcjselfhost_support.a'),heap=path.join(shims,'cjc_heap_defaults.o');
  if(fs.existsSync(support))link.push(support);
  if(fs.existsSync(heap))link.push(heap,'--wrap=CJ_MRT_CjRuntimeInit','--wrap=CJ_MRT_CjRuntimeInitWithConfigV1');
  // Plugins loaded by the runtime need the installed std libraries too.
  // DT_RUNPATH only covers the executable's direct dependencies.
  link.push('--export-dynamic-symbol=CJ_*','--disable-new-dtags','-rpath','$ORIGIN/../lib');
 }
 if(process.platform==='darwin')link.push('-export_dynamic','-rpath','@executable_path/../lib');
 fs.writeFileSync(app+'/cjpm.toml','[package]\nname = "cangjie_lsp"\nversion = "0.1.0"\ncjc-version = "1.1.0"\noutput-type = "executable"\nsrc-dir = "src"\n'+nativePackageOptions(app,link,'',true)+'\n[target.'+hostTriple+'.bin-dependencies]\npath-option = '+JSON.stringify(bins)+'\n');
 const argv=[o.cjpm,'build','--target-dir',app+'/target','-j',jobs,'-V'],started=new Date().toISOString();
 const r=spawnSync(argv[0],argv.slice(1),{cwd:app,env:cjpmEnv,stdio:'inherit'});
 fs.writeFileSync(build+'/server-build-command.json',JSON.stringify({argv,cwd:app,started,ended:new Date().toISOString(),rc:r.status,signal:r.signal,error:r.error?.message??null,inputs:{sdk,frontendPackages:path.resolve(o['frontend-packages']),llvmLibrary:path.resolve(o['llvm-library']),runtimeConfig:path.resolve(o['runtime-config']),jsonBuild:path.resolve(o['json-build']),llvmShim:path.resolve(o['llvm-shim'])}},null,2));
 if(r.status!==0)process.exit(r.status??1);
 if(o.install)install(build,path.resolve(o.install));
}
