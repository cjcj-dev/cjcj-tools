#!/usr/bin/env zx
import {windows, tuple, darwinToolTarget, frontendArchives, frontendCxxLibraries, frontendLlvmLibraries, executable as exe, buildEnv, loaderEnv, installDlls} from '../../build/native-host.mjs';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import {parseArgs} from 'node:util';
import {createHash} from 'node:crypto';
const tool=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const {positionals,values:v}=parseArgs({allowPositionals:true,options:{sdk:{type:'string'},frontend:{type:'string'},'compiler-source':{type:'string'},'frontend-ref':{type:'string'},'compiler-libs':{type:'string'},'tools-revision':{type:'string'},'runtime-config':{type:'string'},shim:{type:'string'},llvm:{type:'string'},'build-dir':{type:'string'},prefix:{type:'string'},output:{type:'string'},type:{type:'string',default:'release'},jobs:{type:'string',default:'4'}}});
const command=positionals[0],build=path.resolve(v['build-dir']??path.join(tool,'build/cangjie-build'));
fs.mkdirSync(build,{recursive:true});
const records=[];
function run(argv,cwd=tool,env=process.env){
 const start=new Date().toISOString(); const p=spawnSync(argv[0],argv.slice(1),{cwd,env,stdio:'inherit'});
 records.push({argv,cwd,start,end:new Date().toISOString(),rc:p.status,signal:p.signal,error:p.error?.message??null});
 fs.writeFileSync(path.join(build,command+'-commands.json'),JSON.stringify(records,null,2)+'\n');
 if(p.error||p.signal||p.status!==0)process.exit(p.status??1);
}
function required(name){if(!v[name])throw Error('--'+name+' is required');return path.resolve(v[name]);}
// cjcompat reads CJOs only through the frontend, so the checkout must have the versioned
// CJO schema and the serialized-body marker, and its libraries must be built.
function inspectFrontend(source,libs){
 const need=(file,pattern,what)=>{
  const full=path.join(source,file);
  if(!fs.existsSync(full))throw Error('unsupported frontend: missing '+file+' in '+source);
  const text=fs.readFileSync(full,'utf8');
  if(!pattern.test(text))throw Error('unsupported frontend: '+file+' has no '+what);
  return text;
 };
 const schema=need('schema/CjoFormat.fbs',/\bstruct\s+CjoVersion\b/,'CjoVersion');
 need('packages/ast/src/DeclNodes.cj',/\bhasSerializedBody\b/,'FuncBody.hasSerializedBody');
 for(const name of ['ast','basic','frontend','mangle','modules','sema','utils']){
  const cjo=path.join(libs,name+'@cjcj',name+'@cjcj.cjo');
  if(!fs.existsSync(cjo))throw Error('frontend library is not built: '+cjo);
 }
 return createHash('sha256').update(schema).digest('hex');
}
if(command==='build'){
 if(v.frontend&&v['compiler-source']&&path.resolve(v.frontend)!==path.resolve(v['compiler-source']))throw Error('--frontend and --compiler-source name different trees');
 v.frontend??=v['compiler-source'];
 const sdk=required('sdk'),source=required('frontend'),llvm=required('llvm');
 const libs=path.resolve(v['compiler-libs']??path.join(source,'target/release')),shim=path.resolve(v.shim??path.join(source,'runtime_shim/cjselfhost_llvmshim.o'));
 if(!['release','debug'].includes(v.type)||!/^\d+$/.test(v.jobs)||Number(v.jobs)<1)throw Error('invalid build type/jobs');
 // The supplied tree selects the frontend. --frontend-ref only asserts its revision.
 const revision=spawnSync('git',['rev-parse','HEAD'],{cwd:source,encoding:'utf8'}),frontendRevision=revision.stdout?.trim()??'';
 if(revision.status!==0||!/^[0-9a-f]{40}$/.test(frontendRevision))throw Error('frontend must be a Git checkout: '+source);
 if(v['frontend-ref']!==undefined){
  if(!/^[0-9a-f]{40}$/.test(v['frontend-ref']))throw Error('frontend-ref must be a full source commit');
  if(frontendRevision!==v['frontend-ref'])throw Error('frontend revision mismatch: expected '+v['frontend-ref']+', found '+frontendRevision);
 }
 const cjoSchema=inspectFrontend(source,libs);
 for(const input of [shim,llvm])if(!fs.existsSync(input))throw Error('missing build input: '+input);
 const darwinTarget=darwinToolTarget(),platform=darwinTarget?'darwin':process.platform;
 // --llvm is a linker input. In a cross build, cjc loads the LLVM of its own SDK.
 const hostLlvm=darwinTarget?path.join(sdk,'third_party/llvm/lib'):path.dirname(llvm);
 const env={...buildEnv(sdk),TMPDIR:process.env.TMPDIR??build,
 ...loaderEnv([path.join(sdk,'runtime/lib',tuple),path.join(sdk,'tools/lib'),hostLlvm])};
 delete env.LD_PRELOAD;delete env.LD_AUDIT;
 const argv=[exe(path.join(sdk,'bin/cjc')),'-p',path.join(tool,'src'),'--import-path='+libs,'-j'+v.jobs,'--error-count-limit','all',v.type==='debug'?'-g':'-O2',...(darwinTarget?['--target='+darwinTarget]:[])];
 // Link the compiler's existing Cangjie libraries, including subpackages.
 // Native support is exactly the compiler's preexisting LLVM/OS shim; there
 // is no C++ cjcompat, libcangjie-lsp or compatibility business layer.
 const archives=[];
 const excluded=new Set(['compiler_unittest@cjcj','driver@cjcj','frontend_tool@cjcj']);
 for(const entry of fs.readdirSync(libs,{withFileTypes:true}).sort((a,b)=>a.name.localeCompare(b.name))){
  if(!entry.isDirectory()||!entry.name.endsWith('@cjcj')||excluded.has(entry.name))continue;
  const dir=path.join(libs,entry.name);argv.push('-L',dir);
  for(const file of fs.readdirSync(dir).filter(f=>/^lib.*\.a$/.test(f)).sort()){
   archives.push(path.join(dir,file));
  }
 }
 const runtime=path.resolve(v['runtime-config']??path.join(source,'runtime_shim/cjc_runtime_config.o'));
 const codegenArchive=path.join(libs,'codegen@cjcj/libcodegen@cjcj.a');
 const backendBundled=fs.existsSync(codegenArchive)&&fs.readFileSync(codegenArchive).includes('cjc_llvm_backend.o');
 const supportNames=backendBundled?['libcjselfhost_support.a']:['cjc_llvm_backend.o','libcjcj-llvm-passes.a','libcjselfhost_support.a'];
 const nativeSupport=supportNames.map(name=>path.join(path.dirname(shim),name)).filter(file=>fs.existsSync(file));
 const links=[...frontendArchives(archives,platform),runtime,shim,...nativeSupport,...frontendLlvmLibraries(llvm,platform),...frontendCxxLibraries(platform)];
 for(const input of links)argv.push('--link-option',input);
 argv.push('-o',exe(path.join(build,'cjcompat')));
 const ownRevision=spawnSync('git',['rev-parse','HEAD'],{cwd:tool,encoding:'utf8'});
 const toolsRevision=v['tools-revision']??(ownRevision.status===0?ownRevision.stdout.trim():null);
 if(toolsRevision!==null&&!/^[0-9a-f]{40}$/.test(toolsRevision))throw Error('tools revision must be a full Git SHA');
 const inputs={toolsRevision,compilerSource:source,compilerRevision:frontendRevision,cjoSchema,libs,sdk,runtime,shim,nativeSupport,llvm,archives,type:v.type,jobs:Number(v.jobs),scope:'host; target runtime rebuild separate'};
 fs.writeFileSync(path.join(build,'inputs.json'),JSON.stringify(inputs,null,2)+'\n');
 run(argv,tool,env);
 const executable=exe(path.join(build,'cjcompat'));
 inputs.executable={bytes:fs.statSync(executable).size,sha256:createHash('sha256').update(fs.readFileSync(executable)).digest('hex')};
 fs.writeFileSync(path.join(build,'inputs.json'),JSON.stringify(inputs,null,2)+'\n');
}else if(command==='install'){
 const prefix=required('prefix');fs.mkdirSync(path.join(prefix,'bin'),{recursive:true});
 const product=exe(path.join(build,'cjcompat'));
 fs.copyFileSync(product,exe(path.join(prefix,'bin/cjcompat')));fs.chmodSync(exe(path.join(prefix,'bin/cjcompat')),0o755);
 if(windows){const {sdk,llvm}=JSON.parse(fs.readFileSync(path.join(build,'inputs.json')));installDlls({sdk,llvm,images:[product],prefix});}
 fs.mkdirSync(path.join(prefix,'share/cjcompat'),{recursive:true});
 fs.copyFileSync(path.join(build,'inputs.json'),path.join(prefix,'share/cjcompat/build-inputs.json'));
}else if(command==='package'){
 const prefix=required('prefix'),output=required('output');
 if(output===prefix||output.startsWith(prefix+path.sep))throw Error('archive must be outside installation');
 run(['tar','-czf',output,'-C',prefix,'.']);
}else{throw Error('usage: build.mjs build|install|package --sdk ... --frontend ... [--frontend-ref SHA] [--compiler-libs ...] [--shim ...] --llvm ... --build-dir ... --prefix ... --output ...');}
