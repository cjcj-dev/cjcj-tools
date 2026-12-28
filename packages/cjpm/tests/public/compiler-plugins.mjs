#!/usr/bin/env node
// Run with the plugin SDK active: node compiler-plugins.mjs <cjpm> <fresh-work-dir> <cjcj-root>
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const [cjpm, work, compiler] = process.argv.slice(2).map(p => path.resolve(p));
const app = path.join(work, 'app');
const samples = path.join(compiler, 'tests/plugins');
const read = file => fs.readFileSync(file, 'utf8');
const write = (file, contents) => fs.writeFileSync(file, contents);
const digest = file => createHash('sha256').update(fs.readFileSync(file)).digest('hex');
const source = name => read(path.join(samples, name + '.cj'));
const manifest = (name, type) => '[package]\nname = "' + name + '"\nversion = "1.0.0"\n' +
    'cjc-version = "1.2.0"\noutput-type = "' + type + '"\n';

function run(label, cwd, args, expected = 0) {
    const result = spawnSync(args[0], args.slice(1), { cwd, encoding: 'utf8', timeout: 120000 });
    const log = result.stdout + result.stderr;
    write(path.join(work, label + '.log'), log);
    assert.equal(result.status, expected, label + '\n' + log);
    return log;
}

fs.mkdirSync(work);
for (const name of ['app', 'metrics', 'compose']) {
    fs.mkdirSync(path.join(work, name, 'src'), { recursive: true });
}
const compose = path.join(work, 'compose');
write(compose + '/src/compose.cj', source('compose_wasi'));
write(compose + '/src/codec.cj', read(compiler + '/packages/frontend/src/PluginJson.cj')
    .replace('package cjcj::frontend', 'package compose_wasi'));
write(compose + '/cjpm.toml', manifest('compose_wasi', 'compiler-plugin') + 'plugin-id = "compose"\n');
run('wasm', compose, [cjpm, 'build', '--plugin-target=wasm', '-V']);
const wasm = compose + '/target/compose_wasi.wasm';
function verifyManifest(file, id, target) {
    assert.deepEqual(JSON.parse(read(file + '.plugin.json')),
        { id, target, version: '1.0.0', artifact: file, sha256: digest(file) });
}
verifyManifest(wasm, 'compose', 'wasm');

const metrics = work + '/metrics/src/metrics.cj';
// Adapt the sample's assertion to exercise a boolean option and an entry alias.
write(metrics, source('metrics').replace('"mode"', '"metrics"').replace('"count"', '"true"')
    .replace('metrics:mode=count', 'metrics:metrics=true'));
write(work + '/metrics/cjpm.toml', manifest('metrics', 'compiler-plugin') + 'plugin-id = "metrics"\n');
const main = app + '/src/main.cj';
const program = name => 'package app\n' + source(name);
write(main, program('valid'));
const toml = app + '/cjpm.toml';
write(toml, manifest('app', 'executable') + '[compiler-plugins]\n' +
    'counter = { path = "../metrics", options = { metrics = true }, apply-to = ["app"] }\n' +
    'compose = { artifact = "../compose/target/compose_wasi.wasm", options = { generate = true } }\n' +
    'disabled = { path = "../missing", enabled = false }\n');
const build = [cjpm, 'build', '-i', '-V', '--export-compile-commands', 'compile_commands.json'];
const argumentsOfApp = () => JSON.parse(read(app + '/compile_commands.json'))[0].arguments;
const first = run('first', app, build);
assert.match(first, /--output-type=dylib/);
assert.match(first, /\[metrics\] pre functions=/);
assert.match(first, /\[compose\] post/);
const args = argumentsOfApp();
const start = args.indexOf('--plugin');
const native = args[start + 5];
assert(native.startsWith(app + '/target/compiler-plugins/counter/native/'));
verifyManifest(native, 'metrics', 'native');
assert.deepEqual(args.slice(start, start + 8), ['--plugin', wasm, '--plugin-option', 'compose:generate=true',
    '--plugin', native, '--plugin-option', 'metrics:metrics=true']);
const binary = app + '/target/release/bin/main' + (process.platform === 'win32' ? '.exe' : '');
assert.equal(run('transformed', app, [binary]).trim(), '42');
assert.doesNotMatch(run('cached', app, build), /Compiling package/);
assert.deepEqual(argumentsOfApp(), args);
console.log('Generated helper printed 42. Both manifests, compile commands and cache hit verified.');

write(toml, read(toml).replace('generate = true', 'generate = true, base = "/a b=c"'));
assert.match(run('options', app, build), /\[compose\] pre/);
assert(argumentsOfApp().includes('compose:base=/a b=c'));
write(metrics, read(metrics).replace('"1.0"', '"1.1"'));
assert.match(run('source', app, build), /\[metrics\] pre/);
verifyManifest(native, 'metrics', 'native');
// Append a valid empty custom section, keeping the path and all compiler options unchanged.
fs.appendFileSync(wasm, Buffer.from([0, 2, 1, 120]));
assert.match(run('artifact', app, build), /\[compose\] pre/);
write(toml, read(toml).replace('counter = {', 'counter = { enabled = false,'));
assert.match(run('disabled', app, build), /\[compose\] pre/);
assert(!argumentsOfApp().includes(native));
console.log('Option, source, artifact and enabled changes each recompiled the consumer.');

write(main, program('invalid'));
for (const command of [build, [cjpm, 'check']]) {
    const error = run('invalid-' + command[1], app, command, 1);
    assert.match(error, /non-@Composable function calls @Composable title/);
    assert.match(error, /Annotate the caller with @Composable/);
}
console.log('Build and check reported the Compose semantic error and hint.');
