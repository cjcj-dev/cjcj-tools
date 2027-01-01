#!/usr/bin/env zx
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {spawnSync} from 'node:child_process';
import {darwinToolTarget} from '../../build/native-host.mjs';
import {toolProduct} from '../../build/tool-product.mjs';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const argv=process.argv.slice(2);
for(let i=0;i<argv.length-1;i++)if(['-j','--jobs'].includes(argv[i])&&/^-[0-9]/.test(argv[i+1]))argv.splice(i,2,'--jobs='+argv[i+1]);
let parsed;
try { parsed=parseArgs({args:argv,allowPositionals:true,options:{
 'build-type':{type:'string',short:'t'},target:{type:'string'},'set-rpath':{type:'string'},
 'build-dir':{type:'string'},'native-only':{type:'boolean'},jobs:{type:'string',short:'j'},prefix:{type:'string'},help:{type:'boolean',short:'h'}
}}); }catch(error){console.error(error.message);process.exit(2);}
const {positionals,values:o}=parsed;
const build=path.resolve(o['build-dir']??path.join(root,'target'));
fs.mkdirSync(build,{recursive:true});
function run(argv){
 console.log(JSON.stringify({argv,cwd:build}));
 const p=spawnSync(argv[0],argv.slice(1),{cwd:build,stdio:'inherit',env:{...process.env,ZERO_AR_DATE:'1'}});
 if(p.error)throw p.error;
 if(p.signal){process.kill(process.pid,p.signal);throw Error('child signal '+p.signal);}
 if(p.status!==0)process.exit(p.status??1);
}
function copy(from,to){fs.mkdirSync(path.dirname(to),{recursive:true});fs.copyFileSync(from,to);fs.chmodSync(to,fs.statSync(from).mode);}
try {
 const command=positionals[0], dist=path.join(build,'dist'), out=path.join(build,'bin/cjpm');
 const product=toolProduct(dist,'cjpm',['cangjie-repo.toml']);
 if(o.help||!command){console.log('build -t release|debug [--target native|windows-x86_64|ohos-x86_64|ohos-aarch64] [-j N] [--set-rpath PATH]; install [--prefix DIR]; clean');}
 else if(command==='clean'){
   for(const p of [path.join(build,'bin'),dist])fs.rmSync(p,{recursive:true,force:true});
 } else if(command==='install'){
   const files=product.read(o.target);
   if(o.prefix)for(const name of files)copy(path.join(dist,name),path.resolve(o.prefix,name));
 } else if(command==='build'){
   if(!o['native-only'])product.invalidate();
   const sdk=process.env.CANGJIE_HOME,stdx=process.env.CANGJIE_STDX_PATH;
   if(!sdk||!stdx)throw Error('CANGJIE_HOME and CANGJIE_STDX_PATH are required');
   if(!['release','debug'].includes(o['build-type']))throw Error('build-type must be release or debug');
   const requestedJobs=Number(o.jobs??process.env.CANGJIE_BUILD_JOBS??os.availableParallelism());
   if(!Number.isSafeInteger(requestedJobs)||requestedJobs<1){console.error('jobs must be a positive integer');process.exit(2);}
   const jobs=Math.min(requestedJobs,os.availableParallelism());
   const target=o.target??'native', cross=target!=='native';
   if(cross&&(process.platform!=='linux'||!['windows-x86_64','ohos-x86_64','ohos-aarch64'].includes(target)))throw Error('unsupported cross target '+target);
   const darwinTarget=darwinToolTarget(target);
   const windows=cross?target==='windows-x86_64':process.platform==='win32',darwin=process.platform==='darwin'||darwinTarget!==null;
   const ohos=target.startsWith('ohos-');
   // There is no native watcher producer. Keep this public phase as an empty
   // dependency phase; never build or ship the retired C++/libuv watcher.
   if(o['native-only']){console.log('cjpm native-only: no native tool sources');process.exit(0);}
   fs.mkdirSync(out,{recursive:true});fs.mkdirSync(dist,{recursive:true});
   const cjc=path.join(sdk,'bin',process.platform==='win32'?'cjc.exe':'cjc');
   const common=['-j'+jobs,'--trimpath='+build,'--import-path',path.join(build,'bin')];
   common.push(o['build-type']==='debug'?'-g':'-O2');
   if(target==='windows-x86_64')common.push('--target=x86_64-windows-gnu');
   if(darwinTarget)common.push('--target='+darwinTarget);
   if(ohos){const arch=target.slice(5);common.push('--target='+arch+'-linux-ohos','--toolchain='+path.join(sdk,'lib','linux_ohos_'+arch+'_cjnative'));}
   const packages=['util','toml','config','watcher','implement','command'];
   for(const name of packages)run([cjc,...common,'-p',path.join(root,'src',name),'--import-path',stdx,'--output-type=staticlib','--output-dir',out,'-o','libcjpm.'+name+'.a']);
   const links=['-L',out,...[...packages].reverse().map(n=>'-lcjpm.'+n),'-L',stdx];
   for(const n of ['encoding.json','serialization.serialization','net.tls','net.http','net.tls.common','logger','log','encoding.url','encoding.json.stream','crypto.x509','crypto.keys','encoding.hex','crypto.crypto','crypto.digest','crypto.common','encoding.base64','compress','compress.zlib','compress.tar'])links.push('-lstdx.'+n);
   const extra=[];
   if(o['set-rpath']&&!windows)extra.push('--link-options='+(darwin?'-rpath '+o['set-rpath']:'--disable-new-dtags -rpath='+o['set-rpath']));
   if(windows){
     if(!process.env.MINGW_PATH)throw Error('MINGW_PATH is required');
     links.push('-L',path.join(process.env.MINGW_PATH,'x86_64-w64-mingw32/lib'),'-lcrypt32','-liphlpapi','-ldbghelp','-luserenv','-lole32','-lc++','-lunwind','-lpthread');
     extra.push('--link-options=--no-insert-timestamp'+(cross?' -static':''));
   }else if(darwin){links.push('-lc++','-ldl','-lpthread');}
   else {links.push('-lstdc++','-lgcc_s','-ldl','-lpthread');extra.push('--link-options=-z noexecstack -z relro -z now -s');}
   const binary=windows?'cjpm.exe':'cjpm';
   run([cjc,...common,'--import-path',stdx,...links,...extra,'-p',path.join(root,'src'),'-O2','--output-dir',out,'-o',binary]);
   copy(path.join(out,binary),path.join(dist,binary));copy(path.join(root,'config/cangjie-repo.toml'),path.join(dist,'cangjie-repo.toml'));
   product.publish(darwinTarget??target,o['build-type'],binary);
 }else throw Error('unknown command '+command);
}catch(error){console.error(error.stack);process.exitCode=1;}
