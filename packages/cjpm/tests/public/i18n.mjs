// Language selection of the cjpm command line.
// Usage: node i18n.mjs CJPM WORK_DIR   (cjc of the SDK must be on PATH)
import {spawnSync} from 'node:child_process'
import {chmodSync,existsSync,mkdirSync,readFileSync,rmSync,writeFileSync} from 'node:fs'
import path from 'node:path'

const [cjpm,workArg]=process.argv.slice(2)
if(!cjpm||!workArg) throw Error('usage: i18n.mjs CJPM WORK_DIR')
const work=path.resolve(workArg)
rmSync(work,{recursive:true,force:true})
mkdirSync(work,{recursive:true})

const base={...process.env}
for(const name of ['CJCJ_LANG','LC_ALL','LC_MESSAGES','LANG']) delete base[name]
const run=(args,env={},cwd=work)=>{
    const r=spawnSync(cjpm,args,{cwd,env:{...base,...env},encoding:'utf8'})
    return {rc:r.status,signal:r.signal,out:r.stdout??'',err:r.stderr??''}
}
let failed=0
const test=(name,body)=>{
    try{body();console.log(`PASS ${name}`)}
    catch(e){failed++;console.log(`FAIL ${name}: ${e.message}`)}
}
const check=(ok,what,r)=>{if(!ok) throw Error(`${what}; rc=${r.rc} signal=${r.signal} out=${JSON.stringify(r.out.slice(0,160))} err=${JSON.stringify(r.err.slice(0,160))}`)}
const han=/\p{Script=Han}/u
const zhHelp=r=>check(r.rc===0&&/用法：/.test(r.out)&&!/Usage:/.test(r.out),'expected Chinese help',r)
const enHelp=r=>check(r.rc===0&&/Usage:/.test(r.out)&&!han.test(r.out),'expected English help',r)
const subcommands=['init','check','update','tree','map','show','build','run','test','bench','clean','bundle','publish','install','uninstall']

test('LANG=zh_CN.UTF-8 selects Chinese help',()=>zhHelp(run(['--help'],{LANG:'zh_CN.UTF-8'})))
test('--lang=en overrides LANG=zh_CN.UTF-8',()=>enHelp(run(['--lang=en','--help'],{LANG:'zh_CN.UTF-8'})))
test('CJCJ_LANG=zh selects Chinese subcommand help',()=>zhHelp(run(['build','--help'],{CJCJ_LANG:'zh'})))
test('all subcommand help texts exist in both languages',()=>{
    for(const args of [[],...subcommands.map(x=>[x])]){
        zhHelp(run([...args,'--help'],{CJCJ_LANG:'zh'}))
        enHelp(run([...args,'--help'],{CJCJ_LANG:'en'}))
    }
})
test('both help languages list the same options',()=>{
    const options=s=>[...s.matchAll(/^ {2}(-.*?) {2,}/gm)].map(m=>m[1])
    for(const args of [[],...subcommands.map(x=>[x])]){
        const zh=run([...args,'--help'],{CJCJ_LANG:'zh'}),en=run([...args,'--help'],{CJCJ_LANG:'en'})
        check(options(en.out).includes('--lang <auto|zh|en>'),`--lang is missing in ${args}`,en)
        check(JSON.stringify(options(zh.out))===JSON.stringify(options(en.out)),`options differ in ${args}`,zh)
    }
})
test('precedence CJCJ_LANG > LC_ALL > LC_MESSAGES > LANG > en',()=>{
    enHelp(run(['--help']))
    zhHelp(run(['--help'],{CJCJ_LANG:'zh',LC_ALL:'C',LC_MESSAGES:'C',LANG:'C'}))
    enHelp(run(['--help'],{LC_ALL:'en_US.UTF-8',LC_MESSAGES:'zh_CN',LANG:'zh_CN'}))
    zhHelp(run(['--help'],{LC_MESSAGES:'zh_TW',LANG:'en_US'}))
    zhHelp(run(['--help'],{CJCJ_LANG:'',LANG:'zh_CN.UTF-8'}))
    enHelp(run(['--help'],{LANG:'POSIX'}))
    enHelp(run(['--help'],{LANG:'fr_FR.UTF-8'}))
})
test('--lang works before and after the subcommand',()=>{
    for(const spec of ['zh','zh-CN','zh_CN','ZH_cn','Chinese']){
        zhHelp(run([`--lang=${spec}`,'build','--help']))
        zhHelp(run(['build','--lang',spec,'--help']))
    }
    for(const spec of ['en','en-US','EN_us']) enHelp(run(['build','--help',`--lang=${spec}`],{LANG:'zh_CN'}))
    zhHelp(run(['--lang=auto','--help'],{LANG:'zh_CN'}))
    enHelp(run(['--lang','auto','--help']))
})
test('an invalid or missing --lang value fails cleanly',()=>{
    for(const args of [['--lang=invalid'],['--lang','invalid','build'],['build','--lang=invalid','--help'],['build','--lang']]){
        const en=run(args),zh=run(args,{CJCJ_LANG:'zh'})
        check(en.rc===1&&en.err.includes("'--lang'")&&/^Error: /.test(en.err)&&!/exception|\tat /i.test(en.err),`English error for ${args}`,en)
        check(zh.rc===1&&/^错误：选项 '--lang'/.test(zh.err),`Chinese error for ${args}`,zh)
    }
})
test('command line errors are localized',()=>{
    let r=run(['--lang=zh','frobnicate']);check(r.rc===1&&/错误：cjpm 不支持命令 'frobnicate'/.test(r.err),'unknown command',r)
    r=run(['build','--lang=zh','stray']);check(r.rc===1&&/错误：cjpm build 不支持命令 'stray'/.test(r.err)&&/错误：cjpm build 失败/.test(r.err),'unknown argument',r)
    const empty=path.join(work,'empty');mkdirSync(empty)
    r=run(['build','--lang=zh'],{},empty);check(r.rc===1&&/错误：文件 '.*cjpm\.toml' 不存在/.test(r.err),'missing cjpm.toml',r)
    r=run(['build'],{},empty);check(r.rc===1&&/Error: the file '.*cjpm\.toml' does not exist/.test(r.err),'missing cjpm.toml in English',r)
})

test('a malformed cjpm.toml is reported in the selected language',()=>{
    const bad=path.join(work,'malformed');mkdirSync(bad)
    writeFileSync(path.join(bad,'cjpm.toml'),'[package]\nname = "a"\nname = "b"\n')
    let r=run(['build','--lang=zh'],{},bad);check(r.rc===1&&/toml：第 3 行：键 'package.name' 重复定义。/.test(r.err),'Chinese diagnostic',r)
    r=run(['build'],{},bad);check(r.rc===1&&/toml: line 3: Key 'package.name' has already been defined./.test(r.err)&&!han.test(r.err),'English diagnostic',r)
})

// A cjc on PATH that records the language it was started with and then runs the real compiler.
const real=spawnSync('sh',['-c','command -v cjc'],{encoding:'utf8'}).stdout.trim()
const shim=path.join(work,'shim'),log=path.join(work,'cjc-lang.log')
mkdirSync(shim)
writeFileSync(path.join(shim,'cjc'),`#!/bin/sh\nprintf 'CJCJ_LANG=%s args=%s\\n' "\${CJCJ_LANG-unset}" "$*" >> '${log}'\nexec '${real}' "$@"\n`)
chmodSync(path.join(shim,'cjc'),0o755)
const project=name=>{
    const dir=path.join(work,name);mkdirSync(path.join(dir,'src'),{recursive:true})
    writeFileSync(path.join(dir,'cjpm.toml'),`[package]\ncjc-version = "0.0.1"\nname = "demo"\nversion = "1.0.0"\noutput-type = "executable"\nsrc-dir = ""\ntarget-dir = ""\ncompile-option = ""\nlink-option = ""\npackage-configuration = {}\n[dependencies]\n`)
    writeFileSync(path.join(dir,'src','main.cj'),'package demo\nimport std.env.*\nmain(): Int64 {\n    println("ARGS=" + String.join(getCommandLine()[1..], delimiter: ","))\n    return 0\n}\n')
    return dir
}
const languages=()=>[...new Set((existsSync(log)?readFileSync(log,'utf8'):'').split('\n').filter(l=>/ args=.*(-p |--package)/.test(l)).map(l=>l.split(' ')[0]))]
const compile=(name,args,env={})=>{
    rmSync(log,{force:true})
    const r=run(args,{PATH:`${shim}:${base.PATH}`,...env},project(name))
    return {...r,languages:languages()}
}
test('an explicit --lang is forwarded to cjc',()=>{
    let r=compile('forward-zh',['--lang=zh','build'])
    check(r.rc===0&&/cjpm build 成功/.test(r.out)&&r.languages.join()==='CJCJ_LANG=zh',`forwarded ${r.languages}`,r)
    r=compile('forward-en',['build','--lang','en'],{LANG:'zh_CN.UTF-8'})
    check(r.rc===0&&/cjpm build success/.test(r.out)&&r.languages.join()==='CJCJ_LANG=en',`forwarded ${r.languages}`,r)
})
test('without an explicit language the cjc environment is unchanged',()=>{
    for(const args of [['build'],['build','--lang=auto']]){
        const r=compile(`plain-${args.length}`,args,{LANG:'zh_CN.UTF-8'})
        check(r.rc===0&&/cjpm build 成功/.test(r.out)&&r.languages.join()==='CJCJ_LANG=unset',`forwarded ${r.languages}`,r)
    }
})
test('--lang after -- or in --run-args belongs to the program',()=>{
    let r=run(['run','--','--lang=zh'],{},project('run-tail'))
    check(r.rc===0&&/ARGS=--lang=zh/.test(r.out)&&/cjpm run finished/.test(r.out),'arguments after --',r)
    r=run(['run','--run-args','--lang=zh'],{},project('run-args'))
    // cjpm splits a --run-args value at '=' and spaces.
    check(r.rc===0&&/ARGS=--lang,zh/.test(r.out)&&/cjpm run finished/.test(r.out),'--run-args value',r)
})
if(failed){console.log(`${failed} test(s) failed`);process.exit(1)}
console.log('all tests passed')
