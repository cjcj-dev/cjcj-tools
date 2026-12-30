#!/usr/bin/env zx
import {windows, frontendCxxLibraries, frontendLlvmLibraries, hostTriple, tuple, executable as exe, buildEnv, loaderEnv, nativePackageOptions, installDlls} from '../../build/native-host.mjs';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
const source=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const {positionals,values:v}=parseArgs({allowPositionals:true,options:{sdk:{type:'string'},'cjpm-sdk':{type:'string'},'analysis-sdk':{type:'string'},'frontend-source':{type:'string'},'frontend-artifacts':{type:'string'},
  'frontend-ref':{type:'string'},'frontend-runtime-object':{type:'string'},'llvm-shim':{type:'string'},'llvm-library':{type:'string'},
  'build-dir':{type:'string'},prefix:{type:'string'},jobs:{type:'string',default:'4'}}});
const action=positionals[0],build=path.resolve(v['build-dir']??path.join(source,'build/cangjie-build'));
if(!['build','install'].includes(action))throw Error('Usage: build.mjs build --sdk <host-sdk> --frontend-source <fixed-cjcj-source> --frontend-ref <sha> --build-dir <dir> [--jobs N] | install --build-dir <dir> --prefix <dir>');
fs.mkdirSync(build,{recursive:true});
const evidence=path.join(build,'commands.json');
const commands=fs.existsSync(evidence)?JSON.parse(fs.readFileSync(evidence,'utf8')):[];
function run(name,argv,options={}) {
  const log=path.join(build,`${commands.length}-${name}`),out=fs.openSync(log+'.stdout','w'),err=fs.openSync(log+'.stderr','w');
  const begin=new Date().toISOString();
  const r=spawnSync(argv[0],argv.slice(1),{cwd:build,env:process.env,stdio:['ignore',out,err],...options});
  fs.closeSync(out);fs.closeSync(err);
  commands.push({name,argv,cwd:options.cwd??build,start:begin,end:new Date().toISOString(),rc:r.status,signal:r.signal,error:r.error?.message??null});
  fs.writeFileSync(evidence,JSON.stringify(commands,null,2)+'\n');
  console.log(`${name} rc=${r.status} signal=${r.signal}`);
  if(r.status!==0) {
    const stderr=fs.readFileSync(log+'.stderr','utf8');
    if(stderr) {
      const lines=stderr.split(/\r?\n/);
      if(lines.at(-1)==='')lines.pop();
      process.stderr.write(lines.slice(-80).join('\n')+'\n');
    }
    throw Error(`${name} failed; see ${log}.stderr`);
  }
}
const hash=f=>createHash('sha256').update(fs.readFileSync(f)).digest('hex');
try {
if(action==='build') {
  for(const key of ['sdk','frontend-source','frontend-ref','frontend-artifacts','frontend-runtime-object','llvm-shim','llvm-library'])if(!v[key])throw Error(`--${key} is required for the full frontend`);
  if(!/^[0-9a-f]{40}$/.test(v['frontend-ref']))throw Error('frontend-ref must be a full source commit');
  if(!/^[1-9][0-9]*$/.test(v.jobs))throw Error('jobs must be positive');
  const sdk=path.resolve(v.sdk),frontend=path.resolve(v['frontend-source']);
  const project=path.join(build,'project');
  fs.mkdirSync(project,{recursive:true});
  fs.cpSync(path.join(source,'src'),path.join(project,'src'),{recursive:true});
  const configObject=path.resolve(v['frontend-runtime-object']);
  const llvmShim=path.resolve(v['llvm-shim']),llvmLibrary=path.resolve(v['llvm-library']);
  for(const file of [configObject,llvmShim,llvmLibrary])if(!fs.statSync(file).isFile())throw Error('Missing frontend infrastructure input: '+file);
  const artifacts=path.resolve(v['frontend-artifacts']);
  const directories=['basic','utils','lex','option','ast','parse','flatbuffers','conditional_compilation','modules',
    'macro_pkg','meta_transformation','mangle','sema','chir','codegen','incremental_compilation','frontend'];
  // std.ast calls the frontend's macro context adapters in the host image.
  // ELF needs dynamic symbols (a static definition alone cannot interpose).
  // PE uses the frontend's registered callback table instead.
  const macroExports=process.platform==='linux'?['CJ_AST_*','CJ_CheckAddSpace','CJ_GetMacroPosition',
    'CJ_CheckParentContext','CJ_SetItemInfo','CJ_GetChildMessages'].map(s=>'--export-dynamic-symbol='+s)
    :process.platform==='darwin'?['-export_dynamic','-rpath','@executable_path/../lib']:[];
  const shims=path.dirname(configObject);
  const support=path.join(shims,'libcjselfhost_support.a');
  const linkInputs=[...macroExports,configObject,llvmShim,...(fs.existsSync(support)?[support]:[]),...frontendLlvmLibraries(llvmLibrary),...frontendCxxLibraries()];
  const manifest=fs.readFileSync(path.join(source,'cjpm.toml.in'),'utf8')
    .replace('@TARGET@',hostTriple)
    .replace('@OPTIONS@',()=>nativePackageOptions(project,linkInputs,'-O2'))
    .replace('@FRONTEND@',JSON.stringify(directories.map(p=>path.join(artifacts,p+'@cjcj'))));
  fs.writeFileSync(path.join(project,'cjpm.toml'),manifest);
  const cjpmSdk=path.resolve(v['cjpm-sdk']??sdk);
  const cjc=exe(path.join(sdk,'bin/cjc')),cjpm=exe(path.join(cjpmSdk,'tools/bin/cjpm'));
  const env={...buildEnv(sdk,cjpmSdk),
    ...loaderEnv([path.join(cjpmSdk,'runtime/lib',tuple),path.join(cjpmSdk,'lib',tuple),path.join(cjpmSdk,'third_party/llvm/lib'),path.join(cjpmSdk,'tools/lib')])};
  delete env.LD_PRELOAD;delete env.LD_AUDIT;
  // CJPM derives the real sema subpackage link closure from the supplied CJO
  // metadata, exactly as the normal shared frontend producer's consumer does.
  run('cangjie-build',[cjpm,'build','--target-dir',path.join(build,'target'),'-j',v.jobs],{cwd:project,env});
  const candidates=['target/release/bin/cjlint','target/release/bin/main'].map(p=>exe(path.join(build,p)));
  const executable=candidates.find(p=>fs.existsSync(p));
  if(!executable)throw Error('Normal cjpm build did not produce cjlint executable');
  if(process.platform==='linux')run('relocatable-loader-path',['patchelf','--set-rpath','$ORIGIN/../lib',executable]);
  const metadata={tool:'cjlint',language:'Cangjie',reference:'271b2f4c20be309205eca5e58bb09ffa24727a64',
    frontend:{ref:v['frontend-ref'],source:frontend,artifacts:v['frontend-artifacts'],runtimeObject:configObject,llvmShim,llvmLibrary},host:{sdk,compiler:cjc,sha256:hash(cjc)},packageManager:{sdk:cjpmSdk,executable:cjpm},
    executable,sha256:hash(executable),qualification:'host development; complete rule and target-runtime qualification pending'};
  if(v['analysis-sdk'])metadata.analysis={sdk:path.resolve(v['analysis-sdk']),scope:'explicit analysis modules; separate from host execution SDK'};
  fs.writeFileSync(path.join(build,'product.json'),JSON.stringify(metadata,null,2)+'\n');
} else {
  if(!v.prefix)throw Error('install requires --prefix');
  const metadata=JSON.parse(fs.readFileSync(path.join(build,'product.json'),'utf8'));
  if(hash(metadata.executable)!==metadata.sha256)throw Error('Build product changed before installation');
  const analysisSdk=v['analysis-sdk']?path.resolve(v['analysis-sdk']):metadata.analysis?.sdk;
  if(!analysisSdk)throw Error('install requires --analysis-sdk or a build with an explicit analysis SDK; host modules are not an implicit target');
  // Macro libraries execute on the host. The analysis SDK may contain only
  // target modules. Keep the public host driver with its runtime and backend.
  const macroSdk=metadata.host.sdk;
  fs.accessSync(path.join(macroSdk,'bin',process.platform==='win32'?'cjc.exe':'cjc'),fs.constants.X_OK);
  const analysisModules=path.join(analysisSdk,'modules');
  if(!fs.statSync(analysisModules).isDirectory())throw Error('Missing analysis SDK modules: '+analysisModules);
  const flatbuffersModules=path.join('third_party','flatbuffers','modules');
  const analysisFlatbuffers=path.join(analysisSdk,flatbuffersModules);
  // std.ast imports this CJO from the same analysis SDK.
  const flatbuffersCjo=path.join(analysisFlatbuffers,'flatbuffers.cjo');
  if(!fs.statSync(flatbuffersCjo,{throwIfNoEntry:false})?.isFile())throw Error('Missing analysis SDK dependency: '+flatbuffersCjo);
  metadata.analysis={sdk:analysisSdk,scope:'analysis module input; host runtime remains the recorded host SDK runtime'};
  const prefix=path.resolve(v.prefix);
  fs.mkdirSync(path.join(prefix,'bin'),{recursive:true});fs.mkdirSync(path.join(prefix,'lib'),{recursive:true});
  fs.copyFileSync(metadata.executable,exe(path.join(prefix,'bin/cjlint')));
  fs.chmodSync(exe(path.join(prefix,'bin/cjlint')),0o755);
  fs.cpSync(path.join(source,'config'),path.join(prefix,'config'),{recursive:true});
  // This standalone dependency is not a lint rule configuration or an SDK payload.
  fs.writeFileSync(path.join(prefix,'macro-sdk'),macroSdk);
  // Carry the actual host runtime dependencies; do not mix a target runtime into
  // a host build or copy the old libcjlint/libcangjie-lsp libraries.
  if(windows){
    installDlls({sdk:metadata.host.sdk,images:[metadata.executable],prefix,llvm:metadata.frontend.llvmLibrary,lint:true});
  }else if(process.platform==='darwin'){
    const runtimeDirectory=path.join('runtime/lib',tuple);
    fs.cpSync(path.join(macroSdk,runtimeDirectory),path.join(prefix,'lib'),{recursive:true,dereference:true});
    const llvm=metadata.frontend.llvmLibrary;
    fs.copyFileSync(fs.realpathSync(llvm),path.join(prefix,'lib',path.basename(llvm)));
    fs.mkdirSync(path.join(prefix,runtimeDirectory),{recursive:true});
    const runtimeLink=path.join(prefix,runtimeDirectory,'libcangjie-runtime.dylib');
    if(!fs.existsSync(runtimeLink))fs.symlinkSync('../../../lib/libcangjie-runtime.dylib',runtimeLink);
  }else{
  const lddEnv={...process.env,...loaderEnv([path.join(macroSdk,'runtime/lib',tuple),
    path.join(macroSdk,'lib',tuple),path.dirname(metadata.frontend.llvmLibrary)])};
  delete lddEnv.LD_PRELOAD;delete lddEnv.LD_AUDIT;
  const ldd=spawnSync('ldd',[metadata.executable],{encoding:'utf8',env:lddEnv});
  fs.writeFileSync(path.join(build,'install-ldd.stdout'),ldd.stdout??'');
  if(ldd.status!==0||(ldd.stdout??'').includes('not found'))throw Error('Cannot determine installed host runtime dependencies');
  for(const line of (ldd.stdout??'').split('\n')) {
    const match=line.match(/^\s*(\S+)\s+=>\s+(\/\S+)/);
    if(!match)continue;
    const [,name,file]=match;
    if(name.includes('cjlint')||name.includes('cangjie-lsp'))throw Error('Old C++ lint dependency is forbidden');
    if(file.startsWith(metadata.host.sdk+'/')||fs.realpathSync(file)===fs.realpathSync(metadata.frontend.llvmLibrary))fs.copyFileSync(fs.realpathSync(file),path.join(prefix,'lib',name));
  }
  const runtimeDirectory=path.join(prefix,'runtime/lib',tuple);fs.mkdirSync(runtimeDirectory,{recursive:true});
  const runtimeLink=path.join(runtimeDirectory,'libcangjie-runtime.so');
  if(!fs.existsSync(runtimeLink))fs.symlinkSync('../../../lib/libcangjie-runtime.so',runtimeLink);
  }
  fs.cpSync(analysisModules,path.join(prefix,'modules'),{recursive:true});
  fs.cpSync(analysisFlatbuffers,path.join(prefix,flatbuffersModules),{recursive:true});
  fs.writeFileSync(path.join(prefix,'cjlint-build.json'),JSON.stringify(metadata,null,2)+'\n');
  console.log(`installed ${prefix}`);
}
} finally {
  if(process.platform==='linux'&&fs.existsSync('/proc/self/cgroup')) {
    const group=fs.readFileSync('/proc/self/cgroup','utf8').trim().split('::').at(-1);
    const resource={group,at:new Date().toISOString()};
    for(const key of ['cpu.max','cpuset.cpus.effective','memory.max','memory.peak','memory.events','memory.swap.max','memory.swap.current']) {
      const file='/sys/fs/cgroup'+group+'/'+key;
      if(fs.existsSync(file))resource[key]=fs.readFileSync(file,'utf8').trim();
    }
    fs.writeFileSync(path.join(build,`resources-${action}-${commands.length}-${Date.now()}.json`),JSON.stringify(resource,null,2)+'\n');
  }
}
