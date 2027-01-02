import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {createFrontend} from './fixtures/cjcompat-frontend.mjs';
import {hostTarget, darwinToolTarget, loaderEnv, frontendArchives} from '../packages/build/native-host.mjs';

const root = path.resolve(import.meta.dirname, '..');
const preload = new URL('./fixtures/native-host.mjs', import.meta.url).href;
const hosts = [
  ['linux','x64','x86_64-unknown-linux-gnu','linux_x86_64_cjnative','LD_LIBRARY_PATH'],
  ['linux','arm64','aarch64-unknown-linux-gnu','linux_aarch64_cjnative','LD_LIBRARY_PATH'],
  ['darwin','arm64','aarch64-apple-darwin','darwin_aarch64_cjnative','DYLD_LIBRARY_PATH'],
  ['darwin','x64','x86_64-apple-darwin','darwin_x86_64_cjnative','DYLD_LIBRARY_PATH'],
  ['win32','x64','x86_64-w64-mingw32','windows_x86_64_cjnative',null],
];

function run(file, args, options, rc = 0) {
  const p = spawnSync(file, args, {cwd:root, encoding:'utf8', ...options});
  assert.ifError(p.error);
  assert.equal(p.status, rc, p.stdout+p.stderr);
  return p.stdout;
}

function fixture(t, platform, arch, success = '') {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'native host-'));
  t.after(() => fs.rmSync(work, {recursive:true, force:true}));
  const at = (...parts) => path.join(work, ...parts);
  const write = (name, bytes = 'fixture') => {
    const file = at(name);
    fs.mkdirSync(path.dirname(file), {recursive:true});
    fs.writeFileSync(file, bytes, {mode:0o755});
    return file;
  };
  const env = {...process.env, NODE_OPTIONS:'--import='+preload, FIXTURE_PLATFORM:platform, FIXTURE_ARCH:arch,
    FIXTURE_RECORD:at('capture'), FIXTURE_SUCCESS:success, MINGW_PATH:at('mingw'), CC:at('fixture-cc')};
  delete env.LD_LIBRARY_PATH;
  delete env.DYLD_LIBRARY_PATH;
  delete env.CMAKE_C_COMPILER_LAUNCHER;
  delete env.CJCJ_DARWIN_TOOL_TARGET;
  function tool(name, phase, args, rc) {
    run(process.execPath, ['build.mjs', phase, '--tool', name, '--build-root', at('build'),
      ...(phase === 'install'?['--prefix', at('prefix')]:[]), '--', ...args], {env}, rc);
  }
  const calls = () => fs.readFileSync(at('capture'),'utf8').trim().split('\n').map(line => JSON.parse(line));
  return {at, write, tool, calls, env};
}

for (const [platform, arch, hostTriple, tuple, key] of hosts) {
  test('host tuple, triple and loader '+platform+'/'+arch, () => {
    assert.deepEqual(hostTarget(platform, arch), {hostTriple, tuple});
    assert.deepEqual(loaderEnv(['/runtime','/tools'], platform), key?{[key]:'/runtime:/tools'}:{});
  });

  function cjfmt(t, cross) {
    const {at, write, tool, calls} = fixture(t, platform, arch);
    const packages = ['parse','option','ast','lex','utils','basic'];
    for (const pkg of packages) {
      write('frontend/'+pkg+'@cjcj.cjo');
      write('frontend/lib'+pkg+'.a');
    }
    tool('cjfmt','build',['--sdk',at('sdk'),'--cjpm-sdk',at('bootstrap'),
      '--frontend-cjo',at('frontend'),'--frontend-lib',at('frontend'), ...(cross?['--target',cross]:[])],73);
    const [call] = calls();
    assert.equal(call.file, at('bootstrap/tools/bin/cjpm'+(platform==='win32'?'.exe':'')));
    assert.equal(call.CANGJIE_HOME, at('sdk'));
    const manifest = fs.readFileSync(path.join(call.cwd,'cjpm.toml'),'utf8');
    assert.ok(manifest.includes('[target.'+(cross || hostTriple)+'.bin-dependencies.package-option]'), manifest);
    for (const pkg of packages) assert.ok(manifest.includes('"'+pkg+'" = '));
    if (cross) assert.deepEqual(call.args.slice(-2), ['--target',cross]);
    else assert.ok(!call.args.includes('--target'));
    const runtime = at('bootstrap/runtime/lib',tuple);
    if (key) assert.equal(call[key], [runtime,at('bootstrap/tools/lib')].join(':'));
    else assert.ok(call.PATH.split(path.delimiter).includes(runtime));
    for (const other of ['DYLD_LIBRARY_PATH','LD_LIBRARY_PATH'].filter(k=>k!==key)) assert.equal(call[other], undefined);
  }
  test('cjfmt manifest and child environment '+platform+'/'+arch, t => cjfmt(t));
  if (platform==='darwin' && arch==='arm64') {
    test('cjfmt explicit cross target keeps the Darwin host loader', t => cjfmt(t,'x86_64-w64-mingw32'));
  }
}

for (const [platform, arch, , tuple, key] of hosts.filter(h => h[1]==='x64')) {
  test('frontend archive order '+platform, () => {
    assert.deepEqual(frontendArchives(['a','b'],platform), platform==='darwin'
      ? ['-force_load','a','-force_load','b'] : ['--start-group','a','b','--end-group']);
  });
  test('cjcompat compiler arguments '+platform, t => {
    const {at, write, tool, calls} = fixture(t, platform, arch);
    const a = write('libs/ast@cjcj/libast.a'), b = write('libs/basic@cjcj/libbasic.a');
    write('libs/driver@cjcj/libdriver.a');
    write('libs/codegen@cjcj/libcodegen@cjcj.a');
    write('libs/extra@cjcj/libextra.a');
    const source = at('compiler');
    const ref = createFrontend(source, at('libs'));
    const support = write('libcjselfhost_support.a');
    write('config.o');
    const legacy = platform==='win32' ? ['--shim',at('unused.o'),'--llvm',at('unused.dll')] : [];
    tool('cjcompat','build',['--sdk',at('sdk'),'--compiler-source',source,'--frontend-ref',ref,
      '--compiler-libs',at('libs'),'--runtime-config',at('config.o'),...legacy],73);
    const [call] = calls();
    const links = call.args.flatMap((arg,i) => arg==='--link-option'?[call.args[i+1]]:[]);
    const archives = platform==='darwin'?['-force_load',a,'-force_load',b]:['--start-group',a,b,'--end-group'];
    assert.deepEqual(links,[...archives,at('config.o'),support]);
    if (key) assert.equal(call[key], [at('sdk/runtime/lib',tuple),at('sdk/tools/lib')].join(':'));
    else assert.ok(call.PATH.split(path.delimiter).includes(at('sdk/runtime/lib',tuple)));
  });
}

for (const name of ['lsp', 'cjlint']) {
  test(name+' Darwin build and install select the same runtime', t => {
    const {at, write, tool, calls} = fixture(t, 'darwin', 'arm64', 'cjpm');
    const tuple = 'darwin_aarch64_cjnative', triple = 'aarch64-apple-darwin';
    const config = write('config.o');
    write('sdk/runtime/lib/'+tuple+'/libcangjie-runtime.dylib','fixture runtime');
    write('sdk/bin/cjc');
    write('sdk/modules/fixture.cjo');
    const inputs = name==='lsp' ? ['--cjpm',at('sdk/tools/bin/cjpm'),'--server','stdio',
      '--frontend-packages',at('packages'),'--runtime-config',config,'--json-build',at('json')] :
      ['--analysis-sdk',at('sdk'),'--frontend-source',root,'--frontend-ref','1'.repeat(40),
       '--frontend-artifacts',at('packages'),'--frontend-runtime-object',config];
    tool(name,'build',['--sdk',at('sdk'),...inputs],0);
    const call = calls().at(-1);
    const manifest = fs.readFileSync(path.join(call.cwd,'cjpm.toml'),'utf8');
    assert.ok(manifest.includes('[target.'+triple+'.bin-dependencies]'));
    let links;
    if (name==='lsp') {
      const response = manifest.match(/--link-option=@(native-link-[a-f0-9]+\.rsp)/);
      assert.ok(response, manifest);
      links = fs.readFileSync(path.join(call.cwd,response[1]),'utf8').trim().split('\n').map(s=>JSON.parse(s));
      assert.ok(links.includes(path.join(at('json/lib',tuple),'libstdx.encoding.json.a')));
    } else {
      links = JSON.parse(manifest.match(/^link-option = (.+)$/m)[1]).split(' ');
      assert.ok(call.DYLD_LIBRARY_PATH.startsWith(at('sdk/runtime/lib',tuple)+':'));
    }
    for (const flag of ['-export_dynamic','-rpath','@executable_path/../lib']) assert.ok(links.includes(flag), flag);
    assert.doesNotMatch(links.join(' ') + manifest, /codegen@cjcj|libLLVM|llvmshim\.o|-l(?:std)?c\+\+/i);
    assert.ok(!links.some(arg=>arg.startsWith('--export-dynamic-symbol') || arg.includes('$ORIGIN')));
    tool(name,'install',[],0);
    assert.equal(fs.readFileSync(at('prefix/lib/libcangjie-runtime.dylib'),'utf8'),'fixture runtime');
    assert.deepEqual(fs.readdirSync(at('prefix/lib')), ['libcangjie-runtime.dylib']);
    if (name==='cjlint') {
      assert.equal(fs.readFileSync(at('prefix/runtime/lib',tuple,'libcangjie-runtime.dylib'),'utf8'),'fixture runtime');
      assert.equal(fs.readFileSync(at('prefix/modules/fixture.cjo'),'utf8'),'fixture');
      assert.ok(!fs.existsSync(at('prefix/third_party')));
    }
  });
}

test('cjlint install succeeds without third_party/flatbuffers in analysis SDK', t => {
  const {at, write, tool} = fixture(t, 'darwin', 'arm64', 'cjpm');
  const tuple = 'darwin_aarch64_cjnative';
  const config = write('config.o');
  write('sdk/runtime/lib/'+tuple+'/libcangjie-runtime.dylib','fixture runtime');
  write('sdk/bin/cjc');
  write('analysis/modules/'+tuple+'/std/std.core.cjo','fixture std core');
  tool('cjlint','build',['--sdk',at('sdk'),'--frontend-source',root,'--frontend-ref','1'.repeat(40),
    '--frontend-artifacts',at('packages'),'--frontend-runtime-object',config],0);
  assert.ok(!fs.existsSync(at('analysis/third_party/flatbuffers/modules/flatbuffers.cjo')));
  tool('cjlint','install',['--analysis-sdk',at('analysis')],0);
  assert.equal(fs.readFileSync(at('prefix/modules',tuple,'std/std.core.cjo'),'utf8'),'fixture std core');
  assert.ok(!fs.existsSync(at('prefix/third_party')));
  fs.mkdirSync(at('empty-analysis'), {recursive:true});
  tool('cjlint','install',['--analysis-sdk',at('empty-analysis')],1);
});

test('cjprof Linux arm64 passes the host runtime to both compilers', t => {
  const {at, tool, calls} = fixture(t, 'linux', 'arm64', 'cjc');
  tool('cjprof','build',['--sdk',at('sdk'),'--jni-home',at('jdk'),'--runtime-header',at('Cangjie.h')],73);
  const records = calls(), runtime = at('sdk/runtime/lib/linux_aarch64_cjnative');
  assert.deepEqual(records.map(row=>path.basename(row.file)), ['cjc','cjc','fixture-cc']);
  for (const row of records) assert.equal(row.LD_LIBRARY_PATH,[runtime,at('sdk/tools/lib')].join(':'));
  assert.ok(records[2].args.includes('-L'+runtime));
});

test('cjprof uses the C compiler launcher only to compile the JNI bootstrap', t => {
  const {at, tool, calls, env} = fixture(t, 'linux', 'arm64', 'cjc,fixture-launcher');
  env.CMAKE_C_COMPILER_LAUNCHER = at('fixture-launcher');
  tool('cjprof','build',['--sdk',at('sdk'),'--jni-home',at('jdk'),'--runtime-header',at('Cangjie.h')],73);

  const build = at('build/cjprof');
  const source = path.join(root,'packages/cjprof/native/jni-bootstrap.c');
  const object = path.join(build,'jni-bootstrap.o');
  const records = calls();
  assert.deepEqual(records.map(row => row.file), [
    at('sdk/bin/cjc'), at('sdk/bin/cjc'), at('fixture-launcher'), at('fixture-cc'),
  ]);
  const [, , compile, link] = records;
  assert.deepEqual(compile.args, [
    at('fixture-cc'), '-std=c11', '-D_GNU_SOURCE', '-fPIC', '-Wall', '-Wextra', '-Werror',
    '-I'+at('jdk/include'), '-I'+at('jdk/include/linux'), '-include', at('Cangjie.h'),
    '-c', source, '-o', object,
  ]);
  assert.deepEqual(link.args, [
    '-shared', object, '-L'+build, '-Wl,--no-as-needed', '-lcjprof-cangjie',
    '-L'+at('sdk/runtime/lib/linux_aarch64_cjnative'), '-lcangjie-runtime', '-ldl',
    '-Wl,-rpath,$ORIGIN', '-o', path.join(build,'libcjprof-jni.so'),
  ]);
});

test('cjtrace install consumes the normalized Windows SDK directory', t => {
  const {at, write, tool, env} = fixture(t,'win32','x64');
  write('sdk/runtime/lib/windows_x86_64_cjnative/selected.dll','selected runtime');
  write('build/cjtrace-recover/release/bin/cjtrace_recover.exe','fixture executable');
  env.CANGJIE_HOME = at('sdk');
  tool('cjtrace-recover','install',[],0);
  assert.equal(fs.readFileSync(at('prefix/bin/cjtrace-recover.exe'),'utf8'),'fixture executable');
  assert.equal(fs.readFileSync(at('prefix/bin/selected.dll'),'utf8'),'selected runtime');
});

test('cjtrace cross build runs host cjpm and installs the Windows product and runtime', t => {
  const {at, write, tool, calls, env} = fixture(t, 'linux', 'x64', 'cjpm');
  const triple = 'x86_64-w64-mingw32';
  env.CANGJIE_HOME = at('sdk');
  write('sdk/runtime/lib/windows_x86_64_cjnative/selected.dll', 'target runtime');
  write('sdk/runtime/lib/windows_x86_64_cjnative/selected.dll.a');
  write(`build/cjtrace-recover/${triple}/release/bin/main.exe`, 'target executable');
  tool('cjtrace-recover', 'build', ['--target', 'windows-x86_64', '--target-sysroot', at('sysroot')], 0);
  const [call] = calls();
  assert.equal(call.file, at('sdk/tools/bin/cjpm'));
  assert.equal(call.LD_LIBRARY_PATH, [at('sdk/runtime/lib/linux_x86_64_cjnative'), at('sdk/tools/lib')].join(':'));
  assert.deepEqual(call.args, ['build', '--target-dir', at('build/cjtrace-recover'), '--target', triple,
    '--override-compile-option', `--sysroot "${at('sysroot')}"`]);
  // The fixture also left a native bin/main; install must ignore it.
  tool('cjtrace-recover', 'install', [], 0);
  assert.equal(fs.readFileSync(at('prefix/bin/cjtrace-recover.exe'), 'utf8'), 'target executable');
  assert.equal(fs.readFileSync(at('prefix/bin/selected.dll'), 'utf8'), 'target runtime');
  assert.ok(!fs.existsSync(at('prefix/bin/selected.dll.a')));
});

test('cjtrace Darwin manifest sets SDK runtime rpath for both macOS architectures', () => {
  const manifest = fs.readFileSync(path.join(root, 'packages/cjtrace-recover/cjpm.toml'), 'utf8');
  for (const arch of ['x86_64', 'aarch64']) {
    const section = manifest.match(new RegExp(`\\[target\\.${arch}-apple-darwin\\]\\r?\\nlink-option = "([^"]+)"`));
    assert.ok(section, `missing link-option for ${arch}-apple-darwin`);
    assert.ok(section[1].includes(`-rpath @loader_path/../../runtime/lib/darwin_${arch}_cjnative`), section[1]);
  }
});

test('hle links only the stdx archives imported by its sources', t => {
  const cases = [
    ['linux', 'x64', {CJCJ_DARWIN_TOOL_TARGET: 'aarch64-apple-darwin'}, []],
    ['linux', 'x64', {}, ['--target', 'windows-x86_64']],
    ['win32', 'x64', {}, []],
  ];
  for (const [platform, arch, extraEnv, extraArgs] of cases) {
    const {at, tool, calls, env} = fixture(t, platform, arch, 'cjc');
    Object.assign(env, {CANGJIE_HOME: at('sdk'), CANGJIE_STDX_PATH: at('stdx'), ...extraEnv});
    tool('hle', 'build', ['-t', 'release', ...extraArgs], 0);
    const linkArgs = calls().at(-1).args;
    const stdxLibs = linkArgs.filter(arg => arg.startsWith('-lstdx.'));
    assert.deepEqual(stdxLibs, ['-lstdx.encoding.json', '-lstdx.serialization.serialization']);
  }
});

for (const name of ['cjpm','cjcov']) {
  test(`${name} installs and packages only the last successful target`, t => {
    const {tool, at, write, env} = fixture(t, 'linux', 'x64', 'cjc');
    Object.assign(env, {CANGJIE_HOME:at('sdk'), CANGJIE_STDX_PATH:at('stdx')});
    tool(name,'build',['-t','release'],0);
    if (name==='cjpm') tool(name,'build',['-t','release','--native-only'],0);
    tool(name,'install',[],0);
    write('prefix/bin/leftover');
    tool(name,'build',['-t','release','--target','windows-x86_64'],0);
    const old = at('prefix/bin',name);
    fs.renameSync(old,at('old'));
    tool(name,'install',[],0);
    assert.ok(fs.existsSync(old+'.exe'));
    assert.ok(!fs.existsSync(old));
    write('prefix/bin/'+name, 'old native executable');
    const archive = at('tools.tar.gz');
    const args = ['build.mjs','package','--tool',name,'--prefix',at('prefix'),'--archive',archive];
    run(process.execPath,args,{env});
    const members = run('tar',['-tzf',archive],{}).trim().split('\n').map(file=>file.replace(/^\.\//,''));
    assert.deepEqual(members.filter(file=>file.startsWith('bin/') && !file.endsWith('/')), ['bin/'+name+'.exe']);
    if (name==='cjpm') assert.ok(members.includes('config/cangjie-repo.toml'));
    fs.unlinkSync(old+'.exe');
    run(process.execPath,args,{env},1);
    tool(name,'install',['--target','native'],1);
    write(`build/${name}/dist/${name}.exe`, 'modified');
    tool(name,'install',[],1);
    tool(name,'build',['-t','release'],0);
    tool(name,'install',[],0);
    assert.ok(!fs.existsSync(old+'.exe'));
    write('prefix/bin/'+name+'.exe','old Windows executable');
    run(process.execPath,args,{env});
    const native = run('tar',['-tzf',archive],{}).trim().split('\n');
    assert.deepEqual(native.filter(file=>file.startsWith('bin/') && !file.endsWith('/')), ['bin/'+name]);
    env.FIXTURE_SUCCESS = '';
    tool(name,'build',['-t','release'],73);
    tool(name,'install',[],1);
  });
}

test('CJCJ_DARWIN_TOOL_TARGET accepts only macOS triples and no second target', () => {
  assert.equal(darwinToolTarget('native', undefined), null);
  assert.equal(darwinToolTarget('windows-x86_64', ''), null);
  assert.equal(darwinToolTarget('native', 'x86_64-apple-darwin'), 'x86_64-apple-darwin');
  assert.throws(() => darwinToolTarget('native', 'x86_64-w64-mingw32'), /Unsupported CJCJ_DARWIN_TOOL_TARGET/);
  assert.throws(() => darwinToolTarget('windows-x86_64', 'x86_64-apple-darwin'), /conflicts with --target windows-x86_64/);
});

for (const [platform, arch, , tuple, key] of hosts.filter(([p, a]) => p+a==='linuxx64' || p+a==='darwinarm64')) {
  const triple = 'x86_64-apple-darwin';
  const cross = t => {
    const f = fixture(t, platform, arch, 'cjc');
    Object.assign(f.env, {CJCJ_DARWIN_TOOL_TARGET:triple, CANGJIE_HOME:f.at('sdk'), CANGJIE_STDX_PATH:f.at('stdx')});
    return f;
  };
  const checkTarget = ({at, calls}) => {
    const records = calls();
    for (const {file, args} of records) {
      assert.equal(file, at('sdk/bin/cjc'));
      assert.deepEqual(args.filter(arg => arg.startsWith('--target')), ['--target='+triple]);
      assert.ok(!args.some(arg => /-z (?:noexecstack|relro|now)|ORIGIN|disable-new-dtags|^-lstdc\+\+$|^-lgcc_s$/.test(arg)), args.join(' '));
    }
    return records;
  };

  test(`cjcompat ${platform}/${arch} to Darwin x64 force-loads only frontend archives`, t => {
    const f = cross(t), {at, write, tool} = f;
    const a = write('libs/ast@cjcj/libast.a'), b = write('libs/basic@cjcj/libbasic.a');
    const ref = createFrontend(at('compiler'), at('libs'));
    write('libs/codegen@cjcj/libcodegen@cjcj.a');
    write('config.o');
    write('build/cjcompat/cjcompat');
    tool('cjcompat','build',['--sdk',at('sdk'),'--compiler-source',at('compiler'),'--frontend-ref',ref,'--compiler-libs',at('libs'),
      '--runtime-config',at('config.o')],0);
    const [call] = checkTarget(f);
    const links = call.args.flatMap((arg,i) => arg==='--link-option'?[call.args[i+1]]:[]);
    assert.deepEqual(links, ['-force_load',a,'-force_load',b,at('config.o')]);
    assert.equal(call[key], [at('sdk/runtime/lib',tuple),at('sdk/tools/lib')].join(':'));
  });

  for (const name of ['cjpm', 'cjcov']) test(`${name} ${platform}/${arch} to Darwin x64 links with Darwin options`, t => {
    const f = cross(t);
    f.tool(name,'build',['-t','release','--set-rpath','@loader_path/lib'],0);
    const records = checkTarget(f);
    assert.ok(records.length > 1);
    assert.ok(records.at(-1).args.includes('--link-options=-rpath @loader_path/lib'));
    assert.equal(fs.readFileSync(f.at(`build/${name}/dist/${name}`),'utf8'), 'target executable');
  });

  test(`hle ${platform}/${arch} to Darwin x64 installs the target runtime and dependencies`, t => {
    const f = cross(t), {at, write, tool} = f;
    tool('hle','build',['-t','release'],0);
    const linkArgs = checkTarget(f).at(-1).args;
    assert.ok(linkArgs.includes('--link-options=-rpath @executable_path/../lib'));
    assert.deepEqual(linkArgs.filter(arg => arg.startsWith('-lstdx.')),
      ['-lstdx.encoding.json', '-lstdx.serialization.serialization']);
    assert.equal(JSON.parse(fs.readFileSync(at('build/hle/product.json'),'utf8')).target, triple);

    write('sdk/runtime/lib/darwin_x86_64_cjnative/libcangjie-runtime.dylib', 'target runtime');
    const {dependencies} = JSON.parse(fs.readFileSync(path.join(root,'packages/hle/src/dtsparser/package.json'),'utf8'));
    for (const [module, version] of Object.entries(dependencies))
      write(`modules/${module}/package.json`, JSON.stringify({name:module, version:version.replace(/^npm:[^@]+@/,'')}));
    write('node');
    write('cjbind');
    const select = Object.fromEntries(['node','modules','cjbind'].map(name => [name, {source:'fixture', version:'1', path:name}]));
    const dependenciesFile = platform => write('dependencies.json', JSON.stringify({platform, ...select}));
    tool('hle','install',['--dependencies',dependenciesFile(tuple.replace('_cjnative',''))],1);
    tool('hle','install',['--dependencies',dependenciesFile('darwin_x86_64')],0);
    assert.equal(fs.readFileSync(at('prefix/bin/hle'),'utf8'), 'target executable');
    assert.equal(fs.readFileSync(at('prefix/lib/libcangjie-runtime.dylib'),'utf8'), 'target runtime');
  });

  for (const darwinTriple of platform === 'linux' ? ['aarch64-apple-darwin', 'x86_64-apple-darwin'] : ['x86_64-apple-darwin']) {
    test(`cjtrace-recover ${platform}/${arch} to ${darwinTriple} uses isolated --cjpm-sdk and installs Darwin binary`, t => {
      const {at, write, tool, calls, env} = fixture(t, platform, arch, 'cjpm');
      const darwinTuple = 'darwin_' + darwinTriple.replace(/-apple-darwin$/, '') + '_cjnative';
      env.CANGJIE_HOME = at('build-sdk');
      env[key] = [at('build-sdk/runtime/lib', tuple), at('build-sdk/third_party/llvm/lib')].join(':');
      env.CJCJ_DARWIN_TOOL_TARGET = darwinTriple;
      write(`build-sdk/runtime/lib/${darwinTuple}/libcangjie-runtime.dylib`, 'target darwin runtime');
      write(`build-sdk/runtime/lib/${darwinTuple}/libcangjie-runtime.a`, 'static archive');
      write(`build/cjtrace-recover/${darwinTriple}/release/bin/cjtrace_recover`, 'target darwin executable');
      tool('cjtrace-recover', 'build', ['-t', 'release', '--cjpm-sdk', at('cjpm-sdk')], 0);
      const [call] = calls();
      assert.equal(call.file, at('cjpm-sdk/tools/bin/cjpm'));
      assert.equal(call.CANGJIE_HOME, at('build-sdk'));
      assert.equal(call.PATH.split(path.delimiter)[0], at('build-sdk/bin'));
      assert.equal(call[key], [at('cjpm-sdk/runtime/lib', tuple), at('cjpm-sdk/tools/lib')].join(':'));
      assert.ok(!call[key].includes('build-sdk'));
      assert.ok(!call[key].includes('third_party/llvm'));
      for (const other of ['DYLD_LIBRARY_PATH', 'LD_LIBRARY_PATH'].filter(k => k !== key)) {
        assert.equal(call[other], undefined);
      }
      assert.deepEqual(call.args, ['build', '--target-dir', at('build/cjtrace-recover'), '--target', darwinTriple]);
      assert.equal(fs.readFileSync(at('build/cjtrace-recover/cjtrace-release.target'), 'utf8'), darwinTriple);
      // Verify install works even without repeating CJCJ_DARWIN_TOOL_TARGET, and ignores native release/bin/main.
      delete env.CJCJ_DARWIN_TOOL_TARGET;
      tool('cjtrace-recover', 'install', [], 0);
      assert.equal(fs.readFileSync(at('prefix/bin/cjtrace-recover'), 'utf8'), 'target darwin executable');
      assert.ok(!fs.existsSync(at('prefix/bin/cjtrace-recover.exe')));
      assert.equal(fs.readFileSync(at('prefix/lib/libcangjie-runtime.dylib'), 'utf8'), 'target darwin runtime');
      assert.ok(!fs.existsSync(at('prefix/lib/libcangjie-runtime.a')));
      // Verify install also works when CJCJ_DARWIN_TOOL_TARGET stays set in the environment.
      env.CJCJ_DARWIN_TOOL_TARGET = darwinTriple;
      tool('cjtrace-recover', 'install', [], 0);
      assert.equal(fs.readFileSync(at('prefix/bin/cjtrace-recover'), 'utf8'), 'target darwin executable');
      // Conflicting --target with CJCJ_DARWIN_TOOL_TARGET must fail closed.
      tool('cjtrace-recover', 'build', ['--target', 'windows-x86_64', '--cjpm-sdk', at('cjpm-sdk')], 1);
    });
  }
}
