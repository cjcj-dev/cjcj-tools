// Run with the SDK environment loaded: node tests/public/pre-build.mjs
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

const source = fileURLToPath(new URL('../../build.cj', import.meta.url));
for (const target of ['x86_64-unknown-linux-gnu', 'x86_64-w64-mingw32']) {
    test(`pre-build propagates the child status for ${target}`, t => {
        const cwd = fs.mkdtempSync(path.join(os.tmpdir(), 'cjpm-hook-'));
        t.after(() => fs.rmSync(cwd, {recursive: true, force: true}));
        const build = path.join(cwd, 'build');
        fs.mkdirSync(build);
        const hook = path.join(cwd, process.platform === 'win32' ? 'hook.exe' : 'hook');
        execFileSync('cjc', [source, '--cfg=target=' + target, '-o', hook], {cwd});
        const cross = target === 'x86_64-w64-mingw32' && process.platform !== 'win32';
        const args = ['build', '-t', 'release', ...(cross ? ['--target', 'windows-x86_64'] : []), '--native-only'];
        for (const [script, body] of [
            ['build.py', 'import os, sys\nprint(" ".join(sys.argv[1:]))\nsys.exit(int(os.environ["BUILD_STATUS"]))\n'],
            ['build.mjs', 'console.log(process.argv.slice(2).join(" "));\nprocess.exit(Number(process.env.BUILD_STATUS));\n']
        ]) {
            fs.writeFileSync(path.join(build, script), body);
            for (const status of [7, 0]) {
                const result = spawnSync(hook, ['pre-build'], {
                    cwd, encoding: 'utf8', env: {...process.env, BUILD_STATUS: String(status)}
                });
                assert.ifError(result.error);
                assert.equal(result.status, status, script + ': ' + result.stdout + result.stderr);
                assert.ok(result.stdout.includes(args.join(' ')), result.stdout);
            }
            fs.unlinkSync(path.join(build, script));
        }
    });
}
