#!/usr/bin/env zx
// Root build.mjs adapter. `cjpm build` with ../cjpm.toml does the whole build;
// this selects the target and lays out an installation.
import {spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {executable, hostTarget, windows} from '../../build/native-host.mjs';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const args = process.argv.slice(process.argv.findIndex(arg => path.resolve(arg) === fileURLToPath(import.meta.url)) + 1);
const {positionals, values: v} = parseArgs({args, allowPositionals: true, options: {
  'build-type': {type: 'string', short: 't', default: 'release'},
  'build-dir': {type: 'string', default: path.join(root, 'target')},
  target: {type: 'string'}, 'target-sysroot': {type: 'string'},
  prefix: {type: 'string'}, help: {type: 'boolean', short: 'h'},
}});
if (v.help) {
  console.log('build.mjs build|install|clean [--build-dir DIR] [-t debug|release] [--prefix DIR]\n' +
    '  [--target native|windows-x86_64] [--target-sysroot DIR]\n' +
    'Inputs: CANGJIE_HOME, CANGJIE_FRONTEND_PATH, CANGJIE_FRONTEND_SHIM_PATH; cjpm must be on PATH');
  process.exit(0);
}
if (positionals.length !== 1) throw Error('expected one build command (see --help)');
if (!['debug', 'release'].includes(v['build-type'])) throw Error('invalid build type');
const build = path.resolve(v['build-dir']);
// The SDK driver runs install separately without repeating the build flags.
const targetFile = path.join(build, `cjtrace-${v['build-type']}.target`);
const target = v.target ?? (positionals[0] !== 'build' && fs.existsSync(targetFile)
  ? fs.readFileSync(targetFile, 'utf8') : 'native');
if (!['native', 'windows-x86_64'].includes(target)) throw Error('unsupported target: ' + target);
const cross = target === 'windows-x86_64' && !windows;
if (v['target-sysroot'] && !cross) throw Error('--target-sysroot requires a Windows cross build');
const {hostTriple: triple, tuple} = cross ? hostTarget('win32', 'x64') : hostTarget();
const output = path.join(build, cross ? triple : '', v['build-type']);
const suffix = windows || cross ? '.exe' : '';
switch (positionals[0]) {
  case 'build': {
    const argv = ['build', '--target-dir', build, ...(v['build-type'] === 'debug' ? ['-g'] : [])];
    if (cross) argv.push('--target', triple);
    if (v['target-sysroot']) argv.push('--override-compile-option', `--sysroot "${path.resolve(v['target-sysroot'])}"`);
    const p = spawnSync(executable('cjpm'), argv, {cwd: root, stdio: 'inherit'});
    if (p.error) throw p.error;
    if (p.status !== 0) process.exit(p.status ?? 1);
    fs.writeFileSync(targetFile, target);
    break;
  }
  case 'install': {
    if (!v.prefix) throw Error('install requires --prefix');
    const sdk = process.env.CANGJIE_HOME;
    if (!sdk) throw Error('CANGJIE_HOME is required');
    const bin = path.join(output, 'bin');
    const built = ['cjtrace_recover', 'main'].map(name => path.join(bin, name + suffix)).find(file => fs.existsSync(file));
    if (!built) throw Error('not built: ' + bin);
    const copy = (from, to) => {
      fs.mkdirSync(path.dirname(to), {recursive: true});
      fs.copyFileSync(from, to);
    };
    const prefix = path.resolve(v.prefix), libraries = path.join(prefix, windows || cross ? 'bin' : 'lib');
    copy(built, path.join(prefix, 'bin', 'cjtrace-recover' + suffix));
    const runtime = path.join(sdk, 'runtime/lib', tuple);
    for (const name of fs.readdirSync(runtime)) {
      if (/\.(so(\.\d+)*|dylib|dll)$/i.test(name)) copy(path.join(runtime, name), path.join(libraries, name));
    }
    for (const name of ['LICENSE', 'COPYRIGHT']) copy(path.join(root, 'doc', name), path.join(prefix, 'share/cjtrace-recover', name));
    break;
  }
  case 'clean':
    if (build === root || build === path.parse(build).root) throw Error('refusing to remove ' + build);
    fs.rmSync(output, {recursive: true, force: true});
    if (fs.existsSync(targetFile) && fs.readFileSync(targetFile, 'utf8') === target) fs.rmSync(targetFile);
    break;
  default: throw Error('expected build, install or clean (see --help)');
}
