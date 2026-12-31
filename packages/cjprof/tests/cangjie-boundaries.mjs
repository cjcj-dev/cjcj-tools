#!/usr/bin/env zx
// Real installed Java/CLI/HTTP consumers; fixture bytes contain declared sizes,
// not allocations proportional to those sizes. No copied parser/size algorithm.
import fs from 'node:fs';import path from 'node:path';import net from 'node:net';import {fileURLToPath} from 'node:url';import {spawn,spawnSync} from 'node:child_process';import {setTimeout as delay} from 'node:timers/promises';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..'),[prefix,jdk,work]=process.argv.slice(2).map(x=>path.resolve(x));fs.mkdirSync(work,{recursive:true});
const sdk=JSON.parse(fs.readFileSync(prefix+'/build-facts.json')).sdk,env={...process.env,CANGJIE_HOME:sdk,LD_LIBRARY_PATH:prefix+'/lib:'+sdk+'/runtime/lib/linux_x86_64_cjnative:'+sdk+'/tools/lib'},commands=[],checks=[];
function check(name,pass){checks.push({name,executed:true,pass:!!pass});fs.writeFileSync(work+'/assertions.json',JSON.stringify(checks,null,2));console.log((pass?'PASS ':'FAIL ')+name);}
function run(name,argv,extra={}){const p=spawnSync(argv[0],argv.slice(1),{env:{...env,...extra},encoding:'utf8',timeout:90000,maxBuffer:8*1024*1024});commands.push({name,argv,rc:p.status,signal:p.signal,error:p.error?.message,...extra});fs.writeFileSync(work+'/commands.json',JSON.stringify(commands,null,2));fs.writeFileSync(work+'/'+name+'.stdout',p.stdout??'');fs.writeFileSync(work+'/'+name+'.stderr',p.stderr??'');console.log(name+' rc='+p.status+'\n'+(p.stdout??'').split('\n').slice(-10).join('\n'));return p;}
const be=(x,n)=>{const b=Buffer.alloc(n);let v=BigInt(x);for(let i=n-1;i>=0;i--){b[i]=Number(v&255n);v>>=8n;}return b;},cat=(...xs)=>Buffer.concat(xs);
for(const [name,sizes,classes,chain]of [['low',[0x7ffffff8],[1]],['signed',[0x80000000],[1]],['near',[0xfffffff8],[1]],['saturated',[0x80000000,0x80000000],[1,2]],['group',[0x80000000,0x80000000],[1,1]],['chain',[0x80000000,0x80000000],[1,1],true],['base',[0x80000000],[1]]]){
 const records=[],heap=[],unique=[...new Set(classes)];
 if(name==='base'){
  const lines=[0,0x7fffffff,0x80000000,0xffffffff];
  const record=(tag,body)=>records.push(cat(be(tag,1),be(body.length,8),body));
  lines.forEach((line,i)=>record(4,cat(be(i+1,4),be(1,4),be(1,4),be(line,4))));
  record(5,cat(be(1,4),be(1,4),be(lines.length,4),...lines.map((_,i)=>be(i+1,4))));
  record(10,cat(be(1,4),be(1,8),be(1,4),be(1,8)));
 }
 for(const cls of unique){const str=cat(be(cls,4),Buffer.from('Boundary'+cls));records.push(cat(be(1,1),be(str.length,4),str),cat(be(2,1),be(cls,4),be(cls,4),be(sizes[classes.indexOf(cls)],4)));heap.push(cat(be(0x20,1),be(cls,4),be(cls,4),be(sizes[classes.indexOf(cls)],4)));}
 for(let i=0;i<sizes.length;i++){const id=0x1000+i*0x1000;if(!chain||i===0)heap.push(cat(be(1,1),be(id,8)));heap.push(cat(be(0x21,1),be(id,8),be(classes[i],4),be(chain&&i===0?1:0,4),...(chain&&i===0?[be(0x2000,8)]:[])));}
 const body=cat(...heap),bytes=cat(Buffer.from('CANGJIE PROFILE 1.0.2\0'),be(8,4),be(0,8),...records,be(12,1),be(body.length,8),body);fs.writeFileSync(work+'/'+name+'.data',bytes);check(name+' small declaration fixture',bytes.length<512);
}
const compiler=run('javac',[jdk+'/bin/javac','-cp',prefix+'/share/java/cjprof.jar','-d',work,root+'/tests/CangjieJniBoundaries.java']);if(compiler.status!==0)throw Error('Java preparation failed');
const java=run('java',[jdk+'/bin/java','-Xmx512m','-Xcheck:jni','-Djava.library.path='+prefix+'/lib','-cp',work+':'+prefix+'/share/java/cjprof.jar','CangjieJniBoundaries',work],{LD_PRELOAD:jdk+'/lib/libjsig.so'});check('Java public uint32 model and percentages',java.status===0);check('Java reached saturation target',java.stdout?.includes('saturated constructor saturated total'));check('Java JNI contract diagnostics absent',!/WARNING in native method|FATAL ERROR in native method|handler modified/.test((java.stdout??'')+(java.stderr??'')));
const cli=run('cli',[prefix+'/bin/cjprof','heap','-i',work+'/chain.data','--json']);check('CLI raw UInt64 heap total control',cli.status===0&&JSON.parse(cli.stdout).objects.reduce((sum,n)=>sum+n.shallowSize,0)===0x100000000);check('CLI raw UInt64 retained control',JSON.parse(cli.stdout).objects.find(n=>n.id===0x1000)?.retainedSize===0x100000000);
const reserve=net.createServer();await new Promise(r=>reserve.listen(0,'127.0.0.1',r));const port=reserve.address().port;await new Promise(r=>reserve.close(r));
const argv=[prefix+'/bin/cjprof','heap','-i',work+'/chain.data','--dump-report='+port],child=spawn(argv[0],argv.slice(1),{env,stdio:['ignore','pipe','pipe']});let output='';child.stdout.on('data',b=>output+=b);child.stderr.on('data',b=>output+=b);const done=new Promise(r=>child.on('close',(rc,signal)=>{commands.push({name:'HTTP',argv,rc,signal,pid:child.pid});r();}));
try{const end=Date.now()+8000;while(!output.includes('Access URL:')&&child.exitCode===null&&Date.now()<end)await delay(25);if(!output.includes('Access URL:'))throw Error('HTTP consumer not reached: '+output);
 let text='';await new Promise((resolve,reject)=>{const s=net.createConnection(port,'127.0.0.1');s.setTimeout(5000,()=>s.destroy(Error('timeout')));s.on('connect',()=>s.write('GET /api/fragment/summary HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n'));s.on('data',b=>text+=b);s.on('close',resolve);s.on('error',reject);});fs.writeFileSync(work+'/http.response',text);const data=JSON.parse(text.split('\r\n\r\n')[1]);check('HTTP raw UInt64 total control',data.instance_object_total===0x100000000);
}finally{child.kill('SIGTERM');await done;fs.writeFileSync(work+'/http.log',output);fs.writeFileSync(work+'/commands.json',JSON.stringify(commands,null,2));}
console.log('boundaries '+checks.length+' assertions; failed='+checks.filter(x=>!x.pass).length);process.exitCode=checks.some(x=>!x.pass)?1:0;
