import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

// Run on a POSIX host with the SDK environment set.
// node packages/cjpm/tests/public/compiler-launcher.mjs /path/to/cjpm /path/to/cjc
const [cjpmArg, cjcArg] = process.argv.slice(2);
assert(cjpmArg && cjcArg, 'provide cjpm and cjc executable paths');
const cjpm = path.resolve(cjpmArg);
const cjc = path.resolve(cjcArg);
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cjpm-launcher-'));
const directCompiler = path.join(root, 'cjc');
const launcher = path.join(root, 'C:\\Program Files\\sccache', 'sccache.exe');

try {
    fs.writeFileSync(directCompiler, `#!/usr/bin/env python3
import json, os, sys
with open(os.environ['CJC_TRACE'], 'a') as trace:
    trace.write(json.dumps({
        'kind': 'compiler', 'args': sys.argv[1:],
        'launched': os.environ.get('CJC_LAUNCHED') == '1',
    }) + '\\n')
os.execv(os.environ['REAL_CJC'], [os.environ['REAL_CJC'], *sys.argv[1:]])
`, { mode: 0o755 });
    fs.mkdirSync(path.dirname(launcher));
    fs.writeFileSync(launcher, `#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open(os.environ['CJC_TRACE'], 'a') as trace:
    trace.write(json.dumps({'kind': 'launcher', 'args': args}) + '\\n')
if args[0] == '--label':
    assert args[1] == 'two words', repr(args)
    args = args[2:]
os.environ['CJC_LAUNCHED'] = '1'
os.execv(args[0], args)
`, { mode: 0o755 });

    const env = {
        ...process.env, PATH: root + path.delimiter + process.env.PATH,
        REAL_CJC: cjc, CJPM_CONFIG: path.join(root, 'config'),
    };
    for (const key of ['CJPM_CJC_WRAPPER', 'CANGJIE_COMPILER_LAUNCHER', 'CJC_LAUNCHED']) {
        delete env[key];
    }
    const cases = [
        ['unset', {}, []],
        ['empty_semicolons', { CANGJIE_COMPILER_LAUNCHER: ';;;' }, []],
        ['wrapper', {
            CANGJIE_COMPILER_LAUNCHER: path.join(root, 'missing launcher'),
            CJPM_CJC_WRAPPER: ';' + launcher + ';;--label;two words;',
        }, ['--label', 'two words']],
        ['fallback', { CANGJIE_COMPILER_LAUNCHER: '  ' + launcher + ';  ', CJPM_CJC_WRAPPER: ' ;\t; ' }, []],
    ];

    for (const [name, settings, prefix] of cases) {
        const project = path.join(root, name);
        fs.mkdirSync(path.join(project, 'src'), { recursive: true });
        fs.writeFileSync(path.join(project, 'cjpm.toml'), `
[package]
name = "launcher_test"
version = "1.0.0"
cjc-version = "1.0.0"
output-type = "static"
`);
        fs.writeFileSync(path.join(project, 'src', 'value.cj'), 'package launcher_test\npublic func value(): Int64 { 42 }\n');
        const script = path.join(project, 'build.cj');
        fs.writeFileSync(script, 'main(): Int64 { 0 }\n');
        const trace = path.join(project, 'trace.jsonl');
        const database = path.join(project, 'compile_commands.json');
        function run(args) {
            const result = spawnSync(cjpm, args, {
                cwd: project, env: { ...env, ...settings, CJC_TRACE: trace }, encoding: 'utf8', timeout: 60000,
            });
            assert.equal(result.status, 0, `${name} ${args[0]}\n${result.error ?? ''}\n${result.stdout}\n${result.stderr}`);
        }

        run(['build', '-i', '-j', '4', '--export-compile-commands', database]);
        if (name === 'wrapper') {
            fs.writeFileSync(path.join(project, 'src', 'value_test.cj'), `
package launcher_test
import std.unittest.*
import std.unittest.testmacro.*
@Test
func checkValue(): Unit {
    @Expect(value(), 42)
}
`);
            run(['test', '-j', '4', '--no-run']);
        }

        const rows = fs.readFileSync(trace, 'utf8').trim().split('\n').map(JSON.parse);
        const compilerRows = rows.filter(row => row.kind === 'compiler');
        const version = compilerRows.filter(({ args }) => args.includes('-v') || args.includes('--version'));
        const scans = compilerRows.filter(({ args }) => args.includes('--scan-dependency'));
        const compiles = compilerRows.filter(row => !version.includes(row) && !scans.includes(row));
        assert(version.length > 0 && scans.length > 0, `${name}: expected version and dependency probes`);
        assert([...version, ...scans].every(row => !row.launched), `${name}: wrapped a compiler probe`);
        assert(compiles.some(({ args }) => args.includes(script)), `${name}: expected build script compilation`);
        assert(compiles.some(({ args }) => args.includes('-p')), `${name}: expected package compilation`);
        const expectLaunched = name !== 'unset' && name !== 'empty_semicolons';
        assert(compiles.every(row => row.launched === expectLaunched), `${name}: wrong compile launcher`);
        if (name === 'wrapper') {
            assert(compiles.some(({ args }) => args.includes('--test-only')), 'expected test package compilation');
            assert(compiles.some(({ args }) => args.some(arg => arg.endsWith('/testrunner.cj'))),
                'expected test runner compilation');
        }
        const launched = rows.filter(row => row.kind === 'launcher').map(row => row.args);
        const expectedLaunched = expectLaunched ? compiles.map(row => [...prefix, directCompiler, ...row.args]) : [];
        const sortByJson = arr => [...arr].map(x => JSON.stringify(x)).sort();
        assert.deepEqual(sortByJson(launched), sortByJson(expectedLaunched), `${name}: launcher argv`);

        const commands = JSON.parse(fs.readFileSync(database, 'utf8'));
        assert(commands.length > 0, `${name}: missing compile database entries`);
        for (const { arguments: argv } of commands) {
            assert.equal(argv[0], directCompiler);
            assert(!argv.includes(launcher) && !argv.includes('--label'), `${name}: launcher in database`);
        }
    }
    console.log('Compiler launcher, direct probes, and compilation database checks passed');
} finally {
    fs.rmSync(root, { recursive: true, force: true });
}
