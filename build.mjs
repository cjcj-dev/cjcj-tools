#!/usr/bin/env zx
// One public entry; each package retains its actual compiler/dependency closure.
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {spawnSync} from 'node:child_process';

const root=path.dirname(fileURLToPath(import.meta.url));
export const tools=['cjpm','cjfmt','hle','lsp','cjcov','cjtrace-recover','cjlint','cjprof','cjcompat','cjhead'];
const binaries={lsp:'cangjie-lsp'};
const args=process.argv.slice(2),phase=args.shift();
const separator=args.indexOf('--'),extra=separator<0?[]:args.splice(separator).slice(1);
const {values:o}=parseArgs({args,options:{tool:{type:'string',default:'all'},inputs:{type:'string'},'build-root':{type:'string'},prefix:{type:'string'},archive:{type:'string'},suite:{type:'string'},help:{type:'boolean'}}});
if(o.help||!phase){console.log('node build.mjs build|install|test|package|list --tool all|NAME[,NAME] [--inputs inputs.json] [--build-root target] [--prefix dist] [--archive file.tar.gz] [--suite tests/entry.mjs] [-- package arguments...]');process.exit(0);}
if(!['build','install','test','package','list'].includes(phase))throw Error('Unknown phase '+phase);
const selected=o.tool==='all'?tools:o.tool.split(',');
if(new Set(selected).size!==selected.length||selected.some(n=>!tools.includes(n)))throw Error('Unknown or duplicate tool '+o.tool);
if(phase==='list'){console.log(selected.join('\n'));process.exit(0);}
const inputs=o.inputs?JSON.parse(fs.readFileSync(path.resolve(o.inputs),'utf8')):{};
if(extra.length&&selected.length!==1)throw Error('Package arguments require one selected tool; use per-tool inputs for all');
const buildRoot=path.resolve(o['build-root']??path.join(root,'target'));
const prefix=path.resolve(o.prefix??path.join(root,'dist'));
function input(name){const row=inputs[name]??{};if(!row||typeof row!=='object'||Array.isArray(row))throw Error('Invalid inputs for '+name);return row;}
function installRoot(name){return selected.length===1?prefix:path.join(prefix,name);}
function option(argv,key,value){if(!argv.includes(key)&&!argv.some(a=>a.startsWith(key+'=')))argv.push(key,value);}
function run(argv,cwd,env,input){
 const r=spawnSync(argv[0],argv.slice(1),{cwd,env,input,stdio:input?['pipe','inherit','inherit']:'inherit'});
 if(r.error)throw r.error;
 if(r.signal){process.kill(process.pid,r.signal);throw Error('child signal '+r.signal);}
 if(r.status!==0)process.exit(r.status??1);
}

function receipt(name){return `.${name}-products.json`;}
function checkBinary(name,dir,files){
 const base='bin/'+(binaries[name]??name);
 const found=[base,base+'.exe'].filter(file=>files.includes(file));
 if(found.length!==1||!fs.lstatSync(path.join(dir,found[0])).isFile())throw Error('Expected one target executable for '+name);
}

// Inventory a fresh install, never the shared destination. Include empty
// directories and symlinks without descending into their targets.
function publish(name,stage){
 const entries=fs.readdirSync(stage,{recursive:true,withFileTypes:true});
 const files=entries.map(entry=>path.relative(stage,path.join(entry.parentPath,entry.name)).split(path.sep).join('/')).sort();
 checkBinary(name,stage,files);
 const destination=installRoot(name);
 fs.cpSync(stage,destination,{recursive:true,verbatimSymlinks:true});
 fs.writeFileSync(path.join(destination,receipt(name)),JSON.stringify(files));
}

function archiveMembers(name){
 const dir=installRoot(name);
 const root=fs.realpathSync(prefix);
 const files=JSON.parse(fs.readFileSync(path.join(dir,receipt(name)),'utf8'));
 checkBinary(name,dir,files);
 return [...files,receipt(name)].map(file=>{
  if(path.isAbsolute(file)||file.includes('\\')||file.split('/').some(part=>!part||part==='.'||part==='..'))throw Error('Invalid product path: '+file);
  const product=path.join(dir,file);
  const parent=path.dirname(product);
  if(fs.realpathSync(parent)!==path.join(root,path.relative(prefix,parent)))throw Error('Aliased product directory: '+file);
  fs.lstatSync(product);
  return path.relative(prefix,product).split(path.sep).join('/');
 });
}
// Multi-host input is explicit. Never apply one SDK override to all ten tools.
if(phase==='build'&&selected.length>1)for(const name of selected)if(!inputs[name])throw Error('Missing per-tool build inputs: '+name);
if(phase==='package'){
 if(!o.archive)throw Error('package requires --archive');
 const archive=path.resolve(o.archive);
 if(archive===prefix||archive.startsWith(prefix+path.sep))throw Error('archive must be outside installation');
 const members=selected.flatMap(archiveMembers);
 fs.mkdirSync(path.dirname(archive),{recursive:true});
 run(['tar','-czf',archive,'-C',prefix,'--no-recursion','--null','-T','-'],root,process.env,members.join('\0')+'\0');
 process.exit(0);
}
for(const name of selected){
 const row=input(name),source=path.join(root,'packages',name),build=path.join(buildRoot,name);
 const env={...process.env,...row.env};
 const forwarded=[...(row[phase]??[]),...extra];
 if(!Array.isArray(row[phase]??[])||forwarded.some(a=>typeof a!=='string'))throw Error('Expected argument array for '+name+'.'+phase);
 if(phase==='test'){
  const suite=o.suite??row.suite;
  if(!suite)throw Error('Select the actual consumer --suite for '+name);
  const script=path.resolve(source,suite);
  if(!script.startsWith(source+path.sep)||!script.endsWith('.mjs'))throw Error('Test suite must be a package .mjs entry');
  run([process.execPath,script,...forwarded],source,env);continue;
 }
 const argv=[process.execPath,path.join(source,'build/build.mjs')];
 let stage;
 if(phase==='install'){
  if(forwarded.some(arg=>/^--(?:install|prefix)(?:=|$)/.test(arg)))throw Error('Use the dispatcher --prefix');
  fs.mkdirSync(path.dirname(prefix),{recursive:true});
  stage=fs.mkdtempSync(path.join(path.dirname(prefix),'.install-'));
  process.once('exit',()=>fs.rmSync(stage,{recursive:true,force:true}));
 }
 if(name==='lsp'){
  argv.push('--phase',phase,...forwarded);option(argv,'--build',build);
  if(stage)argv.push('--install',stage);
 }else{
  argv.push(phase,...forwarded);option(argv,'--build-dir',build);
  if(stage)argv.push('--prefix',['cjpm','cjcov','hle'].includes(name)?path.join(stage,'bin'):stage);
 }
 run(argv,source,env);
 if(phase==='install'&&name==='cjpm'){
  fs.mkdirSync(path.join(stage,'config'),{recursive:true});
  fs.renameSync(path.join(stage,'bin/cangjie-repo.toml'),path.join(stage,'config/cangjie-repo.toml'));
 }
 if(stage)publish(name,stage);
}
