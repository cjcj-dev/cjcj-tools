import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {spawn,spawnSync} from 'node:child_process';
import {pathToFileURL,fileURLToPath} from 'node:url';
const [exe,sdk,directory,project,mode='basic']=process.argv.slice(2);
fs.mkdirSync(directory,{recursive:true});
const cases=[];
const encode=value=>{const body=typeof value==='string'?value:JSON.stringify(value);return Buffer.concat([Buffer.from(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n`),Buffer.from(body)]);};
async function client(label,body,expected,selectedSdk=sdk){
 const env={...process.env};for(const key of ['LD_LIBRARY_PATH','LD_PRELOAD','LD_AUDIT','CANGJIE_HOME','CANGJIE_PATH']){delete env[key];}
 const started=new Date().toISOString(),p=spawn(exe,['--sdk',selectedSdk],{env,stdio:['pipe','pipe','pipe']});let data=Buffer.alloc(0),stderr='',ended=false;const transcript=[];const queue=[],waiters=[];
 const closed=new Promise(resolve=>{p.on('error',error=>resolve({error:String(error)}));p.on('close',(rc,signal)=>{ended=true;resolve({rc,signal})});});
 p.stderr.on('data',b=>stderr+=b);p.stdout.on('data',chunk=>{transcript.push({direction:'receive-bytes',base64:chunk.toString('base64')});data=Buffer.concat([data,chunk]);for(;;){const boundary=data.indexOf('\r\n\r\n');if(boundary<0)break;const header=data.subarray(0,boundary).toString();const match=/^Content-Length: (\d+)$/m.exec(header);assert(match,'stdout is framed JSON-RPC, no compiler chatter');const size=Number(match[1]);if(data.length<boundary+4+size)break;const value=JSON.parse(data.subarray(boundary+4,boundary+4+size));data=data.subarray(boundary+4+size);transcript.push({direction:"receive",value});queue.push(value);for(const wake of waiters.splice(0))wake();}});
 async function take(predicate){const deadline=Date.now()+180000;while(Date.now()<deadline){let index=queue.findIndex(predicate);if(index>=0)return queue.splice(index,1)[0];if(ended)throw Error('server ended before response '+stderr);await Promise.race([new Promise(resolve=>waiters.push(resolve)),new Promise(resolve=>setTimeout(resolve,20))]);}throw Error('response timeout '+JSON.stringify(queue)+' '+stderr);}
 const api={send:value=>{transcript.push({direction:"send",value});p.stdin.write(encode(value));},raw:bytes=>{transcript.push({direction:"send-bytes",base64:bytes.toString("base64")});p.stdin.write(bytes);},take,drain:()=>queue.splice(0),end:()=>p.stdin.end()};
 const timeout=setTimeout(()=>p.kill('SIGTERM'),210000);let failure;
 try{await body(api);const result=await closed;assert.equal(result.rc,expected,label);assert.equal(result.signal,null);cases.push({label,argv:[exe,'--sdk',selectedSdk],started,ended:new Date().toISOString(),...result,stderr,pass:true});}
 catch(e){failure=e;if(!ended)p.kill('SIGTERM');const result=await closed;cases.push({label,started,ended:new Date().toISOString(),...result,stderr,pass:false,error:e.stack});}
 finally{clearTimeout(timeout);fs.writeFileSync(directory+'/'+label+'-transcript.json',JSON.stringify(transcript,null,2));fs.writeFileSync(directory+'/client-results.json',JSON.stringify(cases,null,2));}
 if(failure)throw failure;
}

const request=(id,method,params={})=>({jsonrpc:'2.0',id,method,params}),note=(method,params={})=>({jsonrpc:'2.0',method,params});
const uri=p=>pathToFileURL(p).href;
// URI spellings may differ in percent-encoding of reserved path characters.
// Match the actual file identity, while still rejecting a different document.
const sameUri=(a,b)=>fileURLToPath(a)===fileURLToPath(b);
const position=(text,needle,n=0)=>{let i=-1;for(let k=0;k<=n;k++){i=text.indexOf(needle,i+1);assert(i>=0,needle);}const lines=text.slice(0,i).split('\n');return {line:lines.length-1,character:lines.at(-1).length};};

function buildProject(label){
 const recipe=JSON.parse(fs.readFileSync(path.join(project,'../project-build-recipe.json'),'utf8'));
 const started=new Date().toISOString(),r=spawnSync(recipe.argv[0],recipe.argv.slice(1),{cwd:project,env:recipe.env,encoding:'utf8',timeout:180000});
 fs.writeFileSync(directory+'/'+label+'.json',JSON.stringify({...recipe,started,ended:new Date().toISOString(),rc:r.status,signal:r.signal,error:r.error?.message??null},null,2));fs.writeFileSync(directory+'/'+label+'.stdout',r.stdout??'');fs.writeFileSync(directory+'/'+label+'.stderr',r.stderr??'');assert.equal(r.status,0,label+' '+r.stderr);
 const exe=project+'/target/release/bin/completion_app';assert(recipe.targetEnv,'explicit qualified target runtime environment');const env=recipe.targetEnv;
 const loader=spawnSync('ldd',[exe],{env,encoding:'utf8'});fs.writeFileSync(directory+'/'+label+'-loader.json',JSON.stringify({argv:['ldd',exe],env,rc:loader.status,stdout:loader.stdout,stderr:loader.stderr},null,2));assert.equal(loader.status,0);assert(!loader.stdout.includes('not found'));assert(!loader.stdout.includes('/input/H/'));
 const run=spawnSync(exe,[],{cwd:project,env,encoding:'utf8',timeout:30000});fs.writeFileSync(directory+'/'+label+'-run.json',JSON.stringify({argv:[exe],cwd:project,env,rc:run.status,signal:run.signal,error:run.error?.message??null,stdout:run.stdout,stderr:run.stderr},null,2));assert.equal(run.status,0,label+' actual program '+run.error+' '+run.stderr);
}

let serial=0;
async function finish(c){c.send(request('stop','shutdown'));assert.equal((await c.take(x=>x.id==='stop')).result,null);c.send(note('exit'));c.end();}
async function init(c,opts={}){c.send(request('init','initialize',opts));const r=await c.take(x=>x.id==='init');assert.deepEqual(r.result.capabilities.completionProvider.triggerCharacters,['.']);c.send(note('initialized'));}
async function open(c,p,text,version=1){c.send(note('textDocument/didOpen',{textDocument:{uri:uri(p),languageId:'cangjie',version,text}}));return (await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(p))&&x.params.version===version)).params.diagnostics;}
async function change(c,p,text,version){c.send(note('textDocument/didChange',{textDocument:{uri:uri(p),version},contentChanges:[{text}]}));return (await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(p))&&x.params.version===version)).params.diagnostics;}
function marked(input){const index=input.indexOf('|');assert(index>=0);const text=input.slice(0,index)+input.slice(index+1),lines=text.slice(0,index).split('\n');return {text,point:{line:lines.length-1,character:lines.at(-1).length}};}
async function complete(c,p,point){const id='q'+(++serial);c.send(request(id,'textDocument/completion',{textDocument:{uri:uri(p)},position:point}));return await c.take(x=>x.id===id);}
function offset(text,p){const lines=text.split('\n');return lines.slice(0,p.line).reduce((n,s)=>n+s.length+1,0)+p.character;}
function apply(text,item){const edit=item.textEdit;return text.slice(0,offset(text,edit.range.start))+edit.newText+text.slice(offset(text,edit.range.end));}
const prefix='package completion_user\n';
const generic=prefix+'class Box<T> {\n public let value: T\n private let secret: Int64 = 9\n public init(item: T) { value = item }\n}\n';
const fixtures=[
 {label:'constraint-positive',input:prefix+'interface Allowed {}\nclass Value <: Allowed { public init() {} }\nclass Box<T> { public let value: T; public init(item: T) { value = item } }\nextend<T> Box<T> where T <: Allowed { public func gate(): Int64 { 42 } }\nfunc use(box: Box<Value>): Int64 { box.ga|te() }\n',name:'gate',typeIncludes:'Int64'},
 {label:'constraint-negative',input:prefix+'interface Allowed {}\nclass Box<T> { public let value: T; public init(item: T) { value = item } }\nextend<T> Box<T> where T <: Allowed { public func gate(): Int64 { 42 } }\nfunc use(box: Box<Int64>): Int64 { box.ga| }\n',empty:true},
 {label:'protected-same-package',input:prefix+'open class Base { public let value: Int64 = 42; protected let secret: Int64 = 7; public init() {} }\nfunc use(item: Base): Int64 { item.se| }\n',name:'secret',type:'secret: Int64'},
 {label:'wrong-instance',input:prefix+'class Holder { public let value: Int64 = 42; public static let answer: Int64 = 42; public init() {} }\nfunc use(): Int64 { Holder.va| }\n',empty:true},

 {label:'type-context',input:generic+'func use(): Unit { let item: Bo|x<Int64> = Box<Int64>(42) }\n',name:'Box',typeIncludes:'Box'},
 {label:'generic-bool',input:generic+'func use(box: Box<Bool>): Bool { return box.va| }\n',name:'value',type:'value: Bool'},
 {label:'inherited',input:prefix+'open class Base { public let value: Int64 = 42; public init() {} }\nclass Child <: Base { public init() { super() } }\nfunc use(child: Child): Int64 { child.va| }\n',name:'value',type:'value: Int64'},
 {label:'static',input:prefix+'class Holder { public init() {}; public static func answer(): Int64 { 42 } }\nfunc use(): Int64 { Holder.ans|wer() }\n',name:'answer',typeIncludes:'Int64'},
 {label:'overload',input:prefix+'func answer(x: Int64): Int64 { x }\nfunc answer(x: Bool): Bool { x }\nfunc use(): Int64 { ans|wer(42) }\n',name:'answer',typeIncludes:'Int64'},
 {label:'extension',input:generic+'extend<T> Box<T> { public func read(): T { value } }\nfunc use(box: Box<Int64>): Int64 { box.re|ad() }\n',name:'read',typeIncludes:'Int64'},
 {label:'empty-token',input:prefix+'func use(): Int64 { let answer = 42; return | }\n',name:'answer',type:'answer: Int64'},

 {label:'local',input:prefix+'main(): Int64 { let answer: Int64 = 42; return an| }\n',name:'answer',type:'answer: Int64',absent:['noSuchName']},
 {label:'wasm-call',input:prefix+'func wasm(n: Int64): Int64 { n }\nfunc use(output: Int64): Int64 { wasm(ou|tput) }\n',name:'output',type:'output: Int64',absent:['out']},
 {label:'shadow',input:prefix+'func use(): Unit { let shadow: Int64 = 1; if (true) { let shadow: Bool = true; let value = sh| } }\n',name:'shadow',type:'shadow: Bool'},
 {label:'member',input:generic+'func use(box: Box<Int64>): Int64 { return box.va| }\n',name:'value',type:'value: Int64',absent:['secret']},
 {label:'member-all',input:generic+'func use(box: Box<Int64>): Int64 { return box.| }\n',name:'value',type:'value: Int64',absent:['secret']},
 {label:'private-filter',input:generic+'func use(box: Box<Int64>): Int64 { return box.se| }\n',empty:true},
 {label:'later-filter',input:prefix+'func use(): Unit { let valid = 7; let output = lat|; let later = 9 }\n',empty:true},
 {label:'utf16',input:prefix+'func use(parameter: Int64): Int64 { /* 😀 */ return para|meter }\n',name:'parameter',type:'parameter: Int64'},
 {label:'unrelated-error',input:prefix+'func use(): Int64 { let answer = 42; let broken: Bool = 1; return an| }\n',error:true},
 {label:'comment',input:prefix+'func use(): Int64 { /* ans|wer */ return 42 }\n',error:true},
 {label:'string',input:prefix+'func use(): Unit { let text = "ans|wer" }\n',error:true},
 {label:'empty-match',input:prefix+'func use(): Int64 { let answer = 42; return zzz| }\n',empty:true},
];
for(const test of fixtures.filter(test=>mode==='basic'||mode.split(',').includes(test.label))){
 await client(test.label,async c=>{
  const p=path.join(directory,test.label+'.cj'),input=marked(test.input);fs.writeFileSync(p,input.text);
  await init(c);await open(c,p,input.text);const result=await complete(c,p,input.point);
  if(test.error){assert.equal(result.error?.code,-32602,'COMPLETION_ERROR_SNAPSHOT_TARGET '+test.label);}
  else {
   assert.equal(result.error,undefined,'COMPLETION_SEMANTIC_TARGET '+test.label+' '+JSON.stringify(result));
   assert.equal(result.result.isIncomplete,false);const items=result.result.items;
   if(test.empty)assert.deepEqual(items,[],'COMPLETION_FILTER_TARGET '+test.label);
   else{
    const item=items.find(x=>x.label===test.name);assert(item,'COMPLETION_BINDING_TARGET '+test.label+' '+JSON.stringify(items));
    if(test.type)assert.equal(item.detail,test.type,'COMPLETION_TYPE_TARGET '+test.label); if(test.typeIncludes)assert(item.detail.includes(test.typeIncludes),'COMPLETION_RESOLVED_TYPE_TARGET '+test.label+' '+item.detail);
    for(const name of test.absent??[])assert(!items.some(x=>x.label===name),'COMPLETION_VISIBILITY_TARGET '+name);
    const edited=apply(input.text,item);fs.writeFileSync(p+'.applied',edited);
    const diagnostics=await change(c,p,edited,2);assert.deepEqual(diagnostics,[],'COMPLETION_APPLIED_SEMA_TARGET '+test.label);
   }
  }
  await finish(c);
 },0);
}

if(mode==='project')await client('completion-project',async c=>{
 const db=project+'/compile_commands.json',helper=project+'/helper/src/lib.cj';
 let version=1;
 const initial=fs.readFileSync(helper,'utf8');
 await init(c,{initializationOptions:{compilationDatabase:db}});assert.deepEqual(await open(c,helper,initial,version),[]);
 const samples=[
  {label:'imported',code:'package completion_helper\nimport completion_leaf.*\npublic func forwarded(): Int64 { ans|wer() }\n',name:'answer'},
  {label:'alias',code:'package completion_helper\nimport completion_leaf.answer as importedAnswer\npublic func forwarded(): Int64 { importedAn|swer() }\n',name:'importedAnswer'},
  {label:'qualified',code:'package completion_helper\nimport completion_leaf\npublic func forwarded(): Int64 { completion_leaf.ans|wer() }\n',name:'answer'},
 ];
 for(const sample of samples){
  const input=marked(sample.code.replaceAll('\\n','\n'));await change(c,helper,input.text,++version);
  const result=await complete(c,helper,input.point);assert.equal(result.error,undefined,'COMPLETION_PROJECT_TARGET '+sample.label+' '+JSON.stringify(result));
  const item=result.result.items.find(x=>x.label===sample.name);assert(item,'COMPLETION_IMPORT_BINDING '+sample.label);assert(item.detail.includes('Int64'));
  const applied=apply(input.text,item);assert.deepEqual(await change(c,helper,applied,++version),[],'COMPLETION_IMPORT_APPLY '+sample.label);fs.writeFileSync(helper,applied);buildProject('completion-'+sample.label);
 }
 const module=project+'/target/release/completion_leaf/completion_leaf.cjo';const hidden=module+'.completion-missing';assert(fs.existsSync(module));assert(!fs.existsSync(hidden));fs.renameSync(module,hidden);
 try{
  c.drain();c.send(note('workspace/didChangeConfiguration',{settings:{compilationDatabase:db}}));const d=(await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(helper)))).params.diagnostics;assert(d.some(x=>x.severity===1));
  const text=fs.readFileSync(helper,'utf8');const result=await complete(c,helper,position(text,'answer()'));assert(result.error,'COMPLETION_MISSING_CJO_REJECT');assert.equal(result.result,undefined);
 }finally{fs.renameSync(hidden,module);}
 c.drain();c.send(note('workspace/didChangeConfiguration',{settings:{compilationDatabase:db}}));assert.deepEqual((await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(helper)))).params.diagnostics,[]);
 const text=fs.readFileSync(helper,'utf8');assert.equal((await complete(c,helper,position(text,'answer()'))).error,undefined,'COMPLETION_RESTORED_CJO');
 await finish(c);
},0);

if(mode==='accessibility')await client('completion-accessibility',async c=>{
 const db=project+'/compile_commands.json',leaf=project+'/leaf/src/lib.cj',helper=project+'/helper/src/lib.cj';
 fs.writeFileSync(directory+'/prior-leaf.cj',fs.readFileSync(leaf));fs.writeFileSync(directory+'/prior-helper.cj',fs.readFileSync(helper));
 const guard='\npublic open class Guard { public let value: Int64 = 42; protected let secret: Int64 = 7; private let privateValue: Int64 = 9; let packageValue: Int64 = 8; public init() {} }\n';
 const prepared=fs.readFileSync(leaf,'utf8').includes(guard);if(!prepared)fs.appendFileSync(leaf,guard);
 const base='package completion_helper\nimport completion_leaf.*\npublic func forwarded(): Int64 { 42 }\n';if(prepared){assert.equal(fs.readFileSync(helper,'utf8'),base);fs.writeFileSync(directory+'/reused-input.json',JSON.stringify({leaf,helper,reason:'unchanged normal CJO/build/loader/run from accessibility-v1; only diagnostic severity assertion corrected'}));}else{fs.writeFileSync(helper,base);buildProject('accessibility-input');}
 await init(c,{initializationOptions:{compilationDatabase:db}});let version=1;assert.deepEqual((await open(c,helper,base,version)).filter(x=>x.severity===1),[]);
 for(const name of ['secret','privateValue','packageValue']){
  const completeText=base+'func inspect(item: Guard): Int64 { item.'+name+' }\n';
  const rejected=await change(c,helper,completeText,++version);assert(rejected.some(x=>x.severity===1),'ACTUAL_SEMA_ACCESS_REJECTION '+name);fs.writeFileSync(directory+'/'+name+'-actual-diagnostics.json',JSON.stringify(rejected,null,2));
  const input=marked(base+'func inspect(item: Guard): Int64 { item.'+name.slice(0,2)+'| }\n');await change(c,helper,input.text,++version);
  const result=await complete(c,helper,input.point);assert.equal(result.error,undefined,'COMPLETION_ACCESS_CONTEXT '+JSON.stringify(result));assert.deepEqual(result.result.items,[],'COMPLETION_ACCESS_FILTER '+name);
 }
 const input=marked(base+'func inspect(item: Guard): Int64 { item.va| }\n');await change(c,helper,input.text,++version);const normal=await complete(c,helper,input.point);assert.equal(normal.error,undefined);const item=normal.result.items.find(x=>x.label==='value');assert.equal(item?.detail,'value: Int64');assert.deepEqual(await change(c,helper,apply(input.text,item),++version),[]);
 await finish(c);
},0);

if(mode==='import-statement')await client('completion-import-statement',async c=>{
 const db=project+'/compile_commands.json',helper=project+'/helper/src/lib.cj';let version=1;
 const input=marked('package completion_helper\nimport completion_leaf.ans|wer\npublic func forwarded(): Int64 { answer() }\n');
 await init(c,{initializationOptions:{compilationDatabase:db}});await open(c,helper,input.text,version);
 const result=await complete(c,helper,input.point);assert.equal(result.error,undefined,'COMPLETION_IMPORT_STATEMENT '+JSON.stringify(result));
 const item=result.result.items.find(x=>x.label==='answer');assert(item);assert(item.detail.includes('Int64'));
 const applied=apply(input.text,item);assert.deepEqual(await change(c,helper,applied,++version),[]);fs.writeFileSync(helper,applied);buildProject('import-statement-applied');
 await finish(c);
},0);

if(mode==='definition-control')await client('completion-definition-control',async c=>{
 const p=directory+'/definition.cj',text='package definition_control\nfunc use(answer: Int64): Int64 { answer }\n';fs.writeFileSync(p,text);
 await init(c);assert.deepEqual(await open(c,p,text),[]);
 c.send(request('definition','textDocument/definition',{textDocument:{uri:uri(p)},position:position(text,'answer',1)}));
 const found=(await c.take(x=>x.id==='definition')).result;assert(sameUri(found.uri,uri(p)));assert.deepEqual(found.range.start,position(text,'answer'));await finish(c);
},0);
if(mode==='lifecycle')await client('completion-lifecycle',async c=>{
 const db=project+'/compile_commands.json',helper=project+'/helper/src/lib.cj',disk=fs.readFileSync(helper,'utf8');
 const buffer='package completion_helper\npublic func forwarded(): Int64 { /* 😀 */ let answer: Bool = true; if (answer) { 42 } else { 0 } }\n';
 await init(c,{initializationOptions:{compilationDatabase:db}});assert.deepEqual(await open(c,helper,buffer,1),[]);
 const at=position(buffer,'answer',1);at.character+=2;
 const checkBool=async()=>{const r=await complete(c,helper,at);assert.equal(r.error,undefined);const item=r.result.items.find(x=>x.label==='answer');assert.equal(item?.detail,'answer: Bool');return item;};
 const item=await checkBool();assert.deepEqual(await change(c,helper,apply(buffer,item),2),[]);
 c.send(note('textDocument/didChange',{textDocument:{uri:uri(helper),version:1},contentChanges:[{text:disk}]}));await checkBool();
 const invalid=position(buffer,'😀');invalid.character++;assert.equal((await complete(c,helper,invalid)).error?.code,-32602,'COMPLETION_INVALID_UTF16');
 const broken=buffer.replace('Bool = true','Bool = 42');assert((await change(c,helper,broken,3)).some(x=>x.severity===1));assert.equal((await complete(c,helper,at)).error?.code,-32602,'COMPLETION_NO_STALE_ERROR_RESULT');
 assert.deepEqual(await change(c,helper,buffer,4),[]);await checkBool();
 c.send(note('textDocument/didClose',{textDocument:{uri:uri(helper)}}));await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(helper))&&x.params.version===4);
 const diskPoint=position(disk,'answer()');diskPoint.character+=2;const r=await complete(c,helper,diskPoint);assert.equal(r.error,undefined,'COMPLETION_CLOSE_DISK');const restored=r.result.items.find(x=>x.label==='answer');assert(restored?.detail.includes('Int64'));assert(!restored.detail.includes('Bool'));
 assert.deepEqual(await open(c,helper,buffer,5),[]);await checkBool();
 c.send(note('textDocument/didClose',{textDocument:{uri:uri(helper)}}));await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(helper))&&x.params.version===5);
 const changedDisk='package completion_helper\npublic func forwarded(): Int64 { let diskValue: Int64 = 42; diskValue }\n';
 fs.writeFileSync(directory+'/refreshed-disk.cj',changedDisk);fs.writeFileSync(helper,changedDisk);
 try{
  c.send(note('workspace/didChangeWatchedFiles',{changes:[{uri:uri(helper),type:2}]}));
  const point=position(changedDisk,'diskValue',1);point.character+=4;
  const r=await complete(c,helper,point);assert.equal(r.error,undefined,'COMPLETION_DISK_REFRESH');assert.equal(r.result.items.find(x=>x.label==='diskValue')?.detail,'diskValue: Int64');
 }finally{fs.writeFileSync(helper,disk);c.send(note('workspace/didChangeWatchedFiles',{changes:[{uri:uri(helper),type:2}]}));}
 const unknown=await complete(c,project+'/not-selected.cj',{line:0,character:0});assert.equal(unknown.error?.code,-32602,'COMPLETION_UNKNOWN_DOCUMENT_REJECT');
 await finish(c);
},0);

if(mode==='removed-source')for(const order of ['never-existed','watcher-first','edit-first'])await client(order,async c=>{
 const fixture=path.join(directory,order);fs.mkdirSync(fixture,{recursive:true});
 const main=path.join(fixture,'main.cj'), sibling=path.join(fixture,'peer.cj'), db=path.join(fixture,'db.json');
 const text='package example\nfunc use(): Int64 { peer() }\n', peer='package example\nfunc peer(): Int64 { 1 }\n';
 fs.writeFileSync(main,text);if(order!=='never-existed')fs.writeFileSync(sibling,peer);
 const arguments_=['cjc','--output-type=staticlib',main,sibling];
 fs.writeFileSync(db,JSON.stringify([main,sibling].map(file=>({directory:fixture,file,arguments:arguments_}))));
 if(order==='never-existed'){
   await init(c,{initializationOptions:{compilationDatabase:db}});
   const diagnostics=await open(c,main,text);
   assert(diagnostics.some(d=>d.message==='Missing compilation database source: '+sibling),JSON.stringify(diagnostics));
   await finish(c);return;
 }
 await init(c,{initializationOptions:{compilationDatabase:db}});
 assert.deepEqual(await open(c,main,text),[]);
 let version=1;
 async function watched(type) {
   c.drain();c.send(note('workspace/didChangeWatchedFiles',{changes:[{uri:uri(sibling),type}]}));
   return (await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(main)))).params.diagnostics;
 }
 fs.unlinkSync(sibling);
 if(order==='edit-first'){
   const diagnostics=await change(c,main,text,++version);
   assert(diagnostics.some(d=>d.message==='Missing compilation database source: '+sibling),JSON.stringify(diagnostics));
 }
 const missing=await watched(3);assert(missing.some(d=>d.severity===1 && d.message.includes("undeclared identifier 'peer'")),'ordinary missing symbol diagnostic');
 assert.deepEqual(await open(c,sibling,peer),[],'open overlay wins over deletion');
 assert.deepEqual(await change(c,main,text,++version),[]);
 fs.writeFileSync(sibling,peer);assert.deepEqual(await watched(1),[]);
 await finish(c);
},0);

if(mode==='subpackage')for(const graph of [true,false])await client('subpackage-'+graph,async c=>{
 const root=path.join(directory,graph?'project':'workspace'),child=path.join(root,'child');
 fs.mkdirSync(child,{recursive:true});
 const main=path.join(root,'main.cj'),nested=path.join(child,'sub.cj'),db=path.join(root,'compile_commands.json');
 const text='package sample\ninternal import std.fs.File\nimport std.collection.*\nimport std.sync.Mutex\nfunc use(): Int64 { ArrayList<Int64>().size }\n';
 const sub='package sample.child\npublic func keep(): Int64 { 1 }\n';
 fs.writeFileSync(main,text);fs.writeFileSync(nested,sub);
 fs.writeFileSync(db,JSON.stringify([main,nested].map(file=>({directory:path.dirname(file),file,arguments:['cjc','--output-type=staticlib',file]}))));
 await init(c,graph?{initializationOptions:{compilationDatabase:db}}:{workspaceFolders:[{uri:uri(root),name:'sample'}]});
 function check(ds,unused){
   assert.equal(ds.some(d=>d.message.includes("unused import 'std.fs.File'")),unused,JSON.stringify(ds));
   assert(ds.some(d=>d.message.includes("unused import 'std.sync.Mutex'")),JSON.stringify(ds));
   assert(!ds.some(d=>d.severity===1 || d.message.includes('std.collection')),JSON.stringify(ds));
 }
 check(await open(c,main,text),false);
 async function watched(type){
   c.drain();c.send(note('workspace/didChangeWatchedFiles',{changes:[{uri:uri(child),type}]}));
   return (await c.take(x=>x.method==='textDocument/publishDiagnostics'&&sameUri(x.params.uri,uri(main)))).params.diagnostics;
 }
 fs.rmSync(child,{recursive:true});check(await watched(3),true);
 fs.mkdirSync(child);fs.writeFileSync(nested,sub);check(await watched(1),false);
 await finish(c);
},0);

if(mode==='mixed-package-import')await client('mixed-package-import',async c=>{
 const root=path.join(directory,'project'),child=path.join(root,'child');
 fs.mkdirSync(child,{recursive:true});
 const main=path.join(root,'main.cj'),peer=path.join(root,'peer.cj'),nested=path.join(child,'child.cj');
 const db=path.join(root,'compile_commands.json'),module='currentOrg::sample';
 const body='package '+module+'\nmain(): Int64 { 42 }\n';
 fs.writeFileSync(main,body);
 fs.writeFileSync(peer,'package oldOrg::sample\nfunc peer(): Int64 { 1 }\n');
 fs.writeFileSync(nested,'public package '+module+'.child\npublic let answer: Int64 = 42\n');
 const args=['cjc','--module-name',module,'--output-type=staticlib'];
 fs.writeFileSync(db,JSON.stringify([
  ...[main,peer].map(file=>({directory:root,file,arguments:[...args,main,peer]})),
  {directory:child,file:nested,arguments:[...args,nested]}
 ]));
 await init(c,{initializationOptions:{compilationDatabase:db}});
 const initial=await open(c,main,body);
 assert(initial.some(d=>d.severity===1),'mixed package declarations have a compiler error');
 let version=1;
 for(const [query,expected] of [['cur|',[module]],[module+'.ch|',['child']],['old|',[]]]){
  const input=marked('package '+module+'\nimport '+query+'\nmain(): Int64 { 42 }\n');
  await change(c,main,input.text,++version);
  const reply=await complete(c,main,input.point);
  assert.equal(reply.error,undefined,JSON.stringify(reply));
  assert.deepEqual(reply.result.items.map(item=>item.label),expected);
 }
 fs.writeFileSync(peer,'package '+module+'\nfunc peer(): Int64 { 1 }\n');
 const control=marked('package '+module+'\nmain(): Int64 { let answer = 42; ans|wer }\n');
 assert.deepEqual(await change(c,main,control.text,++version),[]);
 const reply=await complete(c,main,control.point);
 assert(reply.result.items.some(item=>item.detail==='answer: Int64'),'normal semantic completion');
 await finish(c);
},0);

if(mode==='interpolation')await client('interpolation',async c=>{
 await init(c);
 const p=path.join(directory,'expression.cj');let version=0;
 for(const [expression,allowed,isStatic] of [['this.va|lue',true,false],['"${this.va|lue}"',true,false],
    ['"${this.|}"',true,false],['"${this.self().va|lue}"',true,false],['"${"${this.va|lue}"}"',true,false],['"this.va|lue"',false,false],
    ['"${this.va|lue}"',false,true]]){
   const input=marked('package example\nclass Box { public let value = "ok"\nfunc self(): Box { this }\n'+(isStatic?'static ':'')+'func read(): String { '+expression+' } }\n');
   if(!version)await open(c,p,input.text,++version);else await change(c,p,input.text,++version);
   const result=await complete(c,p,input.point);
   const item=result.result?.items?.find(i=>i.label==='value');
   assert.equal(Boolean(item),allowed,expression+' '+JSON.stringify(result));
   if(item)assert.equal(apply(input.text,item),input.text.replace('this.}', 'this.value}'));
 }
 await finish(c);
},0);

if(mode==='local-signature')await client('local-signature',async c=>{
 const p=path.join(directory,'api.cj'),db=path.join(directory,'compile_commands.json');
 const input=marked('package example\nclass Box { public func ordinary(): Int64 { 1 }\n public func view(this @ local?): Int64 { 2 } }\nfunc use(box: Box): Int64 { box.ord|inary() }\n');
 fs.writeFileSync(p,input.text);
 fs.writeFileSync(db,JSON.stringify([{directory,file:p,arguments:['cjc','--experimental','--enable-local-mode','--output-type=staticlib',p]}]));
 await init(c,{initializationOptions:{compilationDatabase:db}});
 assert.deepEqual(await open(c,p,input.text),[]);
 const result=await complete(c,p,input.point);
 const item=result.result?.items.find(i=>i.label==='ordinary'); assert(item,JSON.stringify(result));
 assert.equal(apply(input.text,item),input.text);
 const local=marked(input.text.replace('box.ordinary()', 'box.vi|ew()')); assert.deepEqual(await change(c,p,local.text,2),[]);
 const localResult=await complete(c,p,local.point);assert(localResult.result?.items.some(i=>i.label==='view'),JSON.stringify(localResult));
 await finish(c);
},0);

if (mode === 'local-api-import') {
 const libraryRoot = path.join(directory, 'imports');
 const libraryPackage = path.join(libraryRoot, 'completion_api');
 const librarySource = path.join(libraryPackage, 'api.cj');
 fs.mkdirSync(libraryPackage, {recursive: true});
 fs.writeFileSync(librarySource, `package completion_api
public class CompletionApiBox {
 public init() {}
 public func viewPlain(): Int64 { 1 }
 public func viewLocal(this @ local?): Int64 { 2 }
}
`);
 const compiler = path.join(sdk, 'bin', process.platform === 'win32' ? 'cjc.exe' : 'cjc');
 const built = spawnSync(compiler, ['--experimental', '--enable-local-mode', '--output-type=staticlib',
  '--output-dir', libraryPackage, librarySource], {encoding: 'utf8', timeout: 180000});
 assert.equal(built.status, 0, built.error?.message ?? built.stderr);
 assert(fs.existsSync(path.join(libraryPackage, 'completion_api.cjo')));

 await client('local-api-import', async c => {
  const file = path.join(directory, 'main.cj');
  const database = path.join(directory, 'compile_commands.json');
  const input = marked('package example\nimport completion_api.*\nfunc use(box: CompletionApiBox): Int64 { box.vi|ewPlain() }\n');
  fs.writeFileSync(file, input.text);
  function selectMode(enabled) {
   const flags = enabled ? ['--experimental', '--enable-local-mode'] : [];
   const args = ['cjc', ...flags, '--import-path', libraryRoot, '--output-type=staticlib', file];
   fs.writeFileSync(database, JSON.stringify([{directory, file, arguments: args}]));
  }
  selectMode(false);
  await init(c, {initializationOptions: {compilationDatabase: database}});
  assert.deepEqual(await open(c, file, input.text), []);
  for (const enabled of [false, true, false]) {
   selectMode(enabled);
   const reply = await complete(c, file, input.point);
   assert.equal(reply.error, undefined, JSON.stringify(reply));
   const items = reply.result.items;
   assert(items.some(item => item.label === 'viewPlain'));
   assert.equal(items.some(item => item.label === 'viewLocal'), enabled, JSON.stringify(items));
  }
  await finish(c);
 }, 0);
}

if (mode === 'unused-import-edit') await client('unused-import-edit', async c => {
 const file = path.join(directory, 'standalone.cj');
 const unused = 'package sample\nimport std.fs.File\nfunc use(): Int64 { 1 }\n';
 const used = unused.replace('use(): Int64 { 1 }', 'use(input: File): File { input }');
 fs.writeFileSync(file, unused);
 await init(c);
 const checkUnused = diagnostics => {
  assert.equal(diagnostics.length, 1, JSON.stringify(diagnostics));
  assert.match(diagnostics[0].message, /unused import 'std.fs.File'/);
  assert.equal(diagnostics[0].range.start.line, 1);
 };
 checkUnused(await open(c, file, unused));
 checkUnused(await change(c, file, unused.replace('{ 1 }', '{ 2 }'), 2));
 assert.deepEqual(await change(c, file, used, 3), []);
 checkUnused(await change(c, file, unused, 4));
 await finish(c);
}, 0);
if (mode === 'upstream') {
 const header = prefix + 'class Box { public let value = true }\nfunc run(){\nlet box = Box()\n';
 const imports = 'import std.unittest.testmacro.Expect\nimport std.unittest.expectEqual\n';
 for (const [name, expression, replacement, crlf] of [
   ['open-eof', '"${box.va|', 'va'],
   ['dot-eof', '"${box.|', ''],
   ['open-quote', '"${box.va|"\n}', 'va'],
   ['dot-quote', '"${box.|"\n}', ''],
   ['open-utf16', '"😀 ${box.v|"', 'v'],
   ['open-crlf', '"${box.va|"\n}', 'va', true],
   ['open-middle', '"${box.v|al"', 'val'],
   ['closed-middle', '"${box.v|alue}"\n}', 'value'],
   ['closed-dot', '"${box.|}"\n}', ''],
   ['nested', '"${"${box.v|alue}"}"\n}', 'value'],
   ['second-part', '"${box.value} ${box.va|', 'va'],
   ['unmatched', '"${box.z|', null],
   ['literal', '"box.va|"\n}', null],
   ['literal-eof', '"box.va|', null],
   ['comment', 'true // box.va|\n}', null],
   ['expression-tail', '"${box.va| + 1"', null],
   ['macro-dot', '@Expect(box.|)\n}', ''],
   ['macro-prefix', '@Expect(box.va|)\n}', 'va'],
   ['macro-middle', '@Expect(box.v|alue)\n}', 'value'],
 ]) await client('member-'+name, async c => {
   await init(c);
   const p = path.join(directory, name+'.cj');
   const code = expression.startsWith('@') ? header.replace(prefix, prefix+imports)+expression : header+'let x = '+expression;
   const input = marked(crlf ? code.replaceAll('\n','\r\n') : code);
   await open(c,p,input.text);
   const result = await complete(c,p,input.point);
   const item = result.result?.items?.find(i => i.label === 'value');
   assert.equal(Boolean(item), replacement !== null, name+' '+JSON.stringify(result));
   if (item) {
     const first = input.text.lastIndexOf('box.', offset(input.text,input.point))+4;
     assert.equal(apply(input.text,item), input.text.slice(0,first)+'value'+input.text.slice(first+replacement.length));
   }
   await finish(c);
 },0);

 for (const [label, expression, allowed] of [
   ['local-eof','"${bo|',true],
   ['local-quote','"${bo|"\n}',true],
   ['local-utf16','"😀 ${ bo|"\n}',true],
   ['escaped','"\\${bo|',false],
 ]) await client(label,async c=>{
   await init(c);
   const p = path.join(directory,label+'.cj');
   const input = marked(header+'let msg = '+expression);
   await open(c,p,input.text);
   const result = await complete(c,p,input.point);
   const item = result.result?.items?.find(i=>i.label==='box');
   assert.equal(Boolean(item),allowed,label+' '+JSON.stringify(result));
   if (item) assert.equal(apply(input.text,item),input.text.slice(0,offset(input.text,input.point))+'x'+input.text.slice(offset(input.text,input.point)));
   await finish(c);
 },0);

 // A declaration macro can stop expansion while the user is typing a member.
 const lib = path.join(directory,'lib'), dir = path.join(directory,'view');
 fs.mkdirSync(lib,{recursive:true}); fs.mkdirSync(dir,{recursive:true});
 const macros = path.join(directory,'macros.cj');
 fs.writeFileSync(macros, 'macro package completion_macros\nimport std.ast.*\n'+
   'public macro Linked(_: Tokens): Tokens { quote(public prop vm: Model { get() { Model() } }) }\n'+
   'public macro Panel(input: Tokens): Tokens {\nlet view = (parseDecl(input) as ClassDecl).getOrThrow()\n'+
   'var members = Tokens()\nfor (member in view.body.decls) { members = members + quote($member) }\n'+
   'return quote(public class View { $members })\n}\n');
 const built = spawnSync(path.join(sdk,'bin/cjc'),['--dy-std','--compile-macro',macros,'--output-dir='+lib],{cwd:directory,encoding:'utf8'});
 assert.equal(built.status,0,built.stderr);
 const p = path.join(dir,'view.cj'), db = path.join(directory,'compile_commands.json');
 fs.writeFileSync(db, JSON.stringify([{directory:dir,file:p,arguments:['cjc','-p',dir,'--output-type=staticlib','--import-path',lib]}]));
 for (const [label, member] of [['empty','|'],['prefix','de|'],['resolved','de|tail']]) {
   await client('generated-'+label, async c => {
     const input = marked('package view\nimport completion_macros.*\npublic class Model { public let detail: Int64 = 1 }\n'+
       '@Panel\npublic class View {\n@Linked\npublic var vm: Model = Model()\n'+
       'public func inspect(): Int64 {\nthis.vm.'+member+'\n}\n}\n');
     fs.writeFileSync(p,input.text);
     await init(c,{initializationOptions:{compilationDatabase:db}});
     const diagnostics = await open(c,p,input.text);
     assert.equal(diagnostics.some(d=>d.severity===1),label!=='resolved');
     const result = await complete(c,p,input.point);
     const item = result.result?.items.find(i=>i.label==='detail');
     assert(item,JSON.stringify(result));
     assert.equal(apply(input.text,item),input.text.replace(/this\.vm\.\w*/, 'this.vm.detail'));
     await finish(c);
   },0);
 }
}
console.log('COMPLETION_STDIO_PASS '+cases.length);
