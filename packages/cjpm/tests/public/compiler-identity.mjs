#!/usr/bin/env node
// node compiler-identity.mjs <cjpm> <fresh-work-dir>; the real cjc comes from PATH.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [cjpm, work] = process.argv.slice(2).map(file => path.resolve(file));
assert(!fs.existsSync(work), 'use a fresh work directory');
const real = spawnSync('which', ['cjc'], {encoding:'utf8'}).stdout.trim();
const project = work+'/project', log = work+'/calls';
const write = (file, value, mode) => {
  fs.mkdirSync(path.dirname(file), {recursive:true});
  fs.writeFileSync(file, value, {mode});
};
write(project+'/cjpm.toml', '[package]\nname = "app"\nversion = "1.0.0"\ncjc-version = "1.0.0"\noutput-type = "executable"\n');
write(project+'/src/main.cj', 'package app\nimport app.lib.*\nmain(): Int64 { value() - 41 }\n');
write(project+'/src/lib/lib.cj', 'package app.lib\npublic func value(): Int64 { 41 }\n');
write(project+'/src/lib/lib_test.cj', 'package app.lib\nimport std.unittest.*\nimport std.unittest.testmacro.*\n@Test\nfunc check(): Unit { @Expect(value(), 41) }\n');
// Log every compilation, but not the version query or the --output-type=obj probe.
const wrapper = `#!/bin/sh
if [ "$1" = -v ]; then '${real}' -v | sed "s/Compiler: [^ ]*/Compiler: \${FAKE_VERSION:-0.0.3}/"; exit; fi
[ $# -gt 1 ] && echo "$*" >> '${log}'
exec '${real}' "$@"
`;
for (const name of ['a','b']) write(work+'/'+name+'/cjc', wrapper, 0o755);

let step = 0;
function run(compiler, version, ...args) {
  fs.rmSync(log, {force:true});
  const p = spawnSync(cjpm, args, {cwd:project, encoding:'utf8',
    env:{...process.env, PATH:work+'/'+compiler+path.delimiter+process.env.PATH, FAKE_VERSION:version}});
  write(work+'/'+(++step)+'.log', p.stdout+p.stderr);
  assert.equal(p.status, 0, args.join(' ')+'\n'+p.stdout+p.stderr);
  return fs.existsSync(log) ? fs.readFileSync(log,'utf8').trim().split('\n') : [];
}
// Dependency scans are cached by source, so a compiler switch need not repeat them.
const compiles = calls => calls.filter(line => !line.includes('--scan-dependency')).sort();
const results = [];
let failed = 0;
function check(label, count, rebuild) {
  const pass = rebuild ? count > 0 : count === 0;
  if (!pass) failed++;
  results.push((pass ? 'ok   ' : 'FAIL ')+label+': '+count+' compiler calls, expected '+(rebuild ? 'a rebuild' : '0'));
}
const touch = compiler => fs.utimesSync(work+'/'+compiler+'/cjc', new Date(), new Date(Date.now()+5000));
for (const args of [['build','-i'], ['test','-i','--no-run'], ['test','--no-run']]) {
  const label = args.join(' '), incremental = args.includes('-i');
  fs.rmSync(project+'/target', {recursive:true, force:true});
  const full = run('a','0.0.3',...args);
  check(label+' first', full.length, true);
  // Without -i, cjpm test always recompiles its test binaries, so compare production calls.
  const production = calls => incremental ? calls
    : calls.filter(line => !line.includes('--test-only') && !line.includes('testrunner.cj'));
  const again = (name, compiler, version, rebuild) => {
    const calls = run(compiler, version, ...args);
    check(label+' '+name, (rebuild ? compiles(production(calls)) : production(calls)).length, rebuild);
    if (rebuild && compiles(calls).join('\n') !== compiles(full).join('\n')) { failed++; results.push('FAIL '+label+' '+name+': not every compile and link was repeated'); }
  };
  again('unchanged','a','0.0.3',false);
  again('other path','b','0.0.3',true);
  again('other path unchanged','b','0.0.3',false);
  again('other version','b','9.9.9',true);
  again('other version unchanged','b','9.9.9',false);
  touch('b');
  again('replaced binary','b','9.9.9',true);
  again('replaced binary unchanged','b','9.9.9',false);
}
console.log(results.join('\n'));
if (failed) { console.log('COMPILER_IDENTITY_FAIL '+failed); process.exit(1); }
console.log('COMPILER_IDENTITY_PASS');
