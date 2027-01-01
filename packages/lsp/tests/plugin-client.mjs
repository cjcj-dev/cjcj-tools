// Run via build.mjs test --tool lsp --suite tests/plugin-client.mjs -- EXE SDK WORK CJPM CJCJ_DIR
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

const [exe, sdk, work, cjpm, compiler = process.env.CJCJ_DIR] = process.argv.slice(2).map(arg => path.resolve(arg));
assert(exe && sdk && work && cjpm && compiler, 'expected EXE SDK WORK CJPM CJCJ_DIR');
const samples = path.resolve(compiler, 'tests/plugins');
const source = name => fs.readFileSync(path.join(samples, 'v2', name + '.cj'), 'utf8');
const uri = file => pathToFileURL(file).href;
const point = (line, character) => ({line, character});
const range = (line, first, last = first) => ({start: point(line, first), end: point(line, last)});
fs.mkdirSync(work, {recursive: true});

function build(root, suffix) {
  function run(label, command, ...args) {
    const result = spawnSync(command, args, {cwd: root, encoding: 'utf8', timeout: 180000});
    fs.writeFileSync(path.join(root, label + '.log'), result.stdout + result.stderr);
    assert.ifError(result.error);
    assert.equal(result.status, 0, label + '\n' + result.stdout + result.stderr);
    return result.stdout;
  }
  const plugin = 'compose_v2.' + suffix;
  const input = path.join(root, 'compose_v2.cj');
  // Report the same diagnostic and fix twice through the real plugin channel.
  const sample = fs.readFileSync(path.join(samples, 'compose_v2.cj'), 'utf8');
  const repeated = sample.replace(/ctx\.report\(Diagnostic\([\s\S]*?\)\)\)\n/, 'for (_ in 0..2) { $& }\n');
  assert.notEqual(repeated, sample);
  fs.writeFileSync(input, repeated);
  run('compile', path.join(sdk, 'bin/cjc'), input,
    suffix === 'wasm' ? '--target=wasm32-wasi' : '--output-type=dylib', '-o', plugin);
  for (const [name, deps] of [['compose_rt', []], ['ui_lib', ['compose_rt']], ['app', ['ui_lib', 'compose_rt']]]) {
    const dir = path.join(root, name);
    fs.mkdirSync(path.join(dir, 'src'), {recursive: true});
    fs.writeFileSync(path.join(dir, 'src', name + '.cj'), source(name));
    fs.writeFileSync(path.join(dir, 'cjpm.toml'), [
      '[package]', 'name = "' + name + '"', 'version = "1.0.0"', 'cjc-version = "1.2.0"',
      'output-type = "' + (name === 'app' ? 'executable' : 'static') + '"',
      // Imported declarations need absolute source paths in the CJO for related locations.
      'compile-option = "-g"', '[dependencies]',
      ...deps.map(dep => dep + ' = { path = "../' + dep + '" }'), ''
    ].join('\n'));
  }
  fs.writeFileSync(path.join(root, 'cjpm.toml'), '[workspace]\nmembers = ["app", "ui_lib"]\n' +
    '[compiler-plugins]\n"cangjie.compose" = { artifact = "./' + plugin +
    '", options = { changed = 8 }, apply-to = ["app", "ui_lib"] }\n');
  const database = path.join(root, 'compile_commands.json');
  run('cjpm', cjpm, 'build', '-V', '--export-compile-commands', database);
  assert.match(run('app', path.join(root, 'target/release/bin/app')), /^true\n[\s\S]*Button\(OK\)/);
  return database;
}

async function* frames(stream) {
  let buffer = Buffer.alloc(0);
  for await (const chunk of stream) {
    buffer = Buffer.concat([buffer, chunk]);
    for (;;) {
      const split = buffer.indexOf('\r\n\r\n');
      if (split < 0) break;
      const header = /^Content-Length: (\d+)$/.exec(buffer.subarray(0, split).toString());
      assert(header, 'unframed compiler output on stdout');
      const end = split + 4 + Number(header[1]);
      if (buffer.length < end) break;
      yield JSON.parse(buffer.subarray(split + 4, end));
      buffer = buffer.subarray(end);
    }
  }
  assert.equal(buffer.length, 0);
}

async function exercise(root, database, suffix) {
  const app = path.join(root, 'app/src/app.cj'), lib = path.join(root, 'ui_lib/src/ui_lib.cj');
  const rows = JSON.parse(fs.readFileSync(database, 'utf8'));
  const alternate = path.join(root, 'relative.json');
  const image = path.join(root, 'compose_v2.' + suffix);
  const stamp = 1700000000;
  fs.utimesSync(image, stamp, stamp);
  for (const file of [app, lib]) {
    const row = rows.find(row => row.file === file);
    const args = row.arguments, i = args.indexOf('--plugin');
    const plugin = path.join(root, 'compose_v2.' + suffix);
    assert.deepEqual(args.slice(i, i + 4), ['--plugin', plugin, '--plugin-option', 'cangjie.compose:changed=8']);
    const relative = path.relative(row.directory, plugin);
    if (file === app) args.splice(i, 4, '--plugin=' + relative, '--plugin-option=cangjie.compose:changed=8');
    else args[i + 1] = relative;
  }
  fs.writeFileSync(alternate, JSON.stringify(rows));
  const env = {...process.env};
  for (const key of ['LD_LIBRARY_PATH', 'CANGJIE_HOME', 'CANGJIE_PATH']) delete env[key];
  const child = spawn(exe, ['--sdk', sdk], {cwd: path.dirname(root), env, timeout: 240000});
  const closed = new Promise(resolve => child.on('close', resolve));
  const messages = frames(child.stdout);
  let stderr = '', serial = 0;
  child.stderr.on('data', data => stderr += data);
  const transcript = [];
  function send(method, params = {}, id) {
    const value = {jsonrpc: '2.0', method, params, id};
    transcript.push({send: value});
    const body = Buffer.from(JSON.stringify(value));
    child.stdin.write(Buffer.concat([Buffer.from('Content-Length: ' + body.length + '\r\n\r\n'), body]));
  }
  async function receive(match) {
    for (;;) {
      const {value, done} = await messages.next();
      assert(!done, 'server stopped\n' + stderr);
      transcript.push({receive: value});
      assert.equal(value.error, undefined, JSON.stringify(value));
      if (match(value)) return value;
    }
  }
  async function request(method, params) {
    const id = ++serial;
    send(method, params, id);
    return (await receive(value => value.id === id)).result;
  }
  const diagnostics = async (file, version) => (await receive(value =>
    value.method === 'textDocument/publishDiagnostics' && value.params.uri === uri(file) &&
    value.params.version === version)).params.diagnostics;
  const open = (file, text) => send('textDocument/didOpen',
    {textDocument: {uri: uri(file), languageId: 'cangjie', text, version: 1}});
  const actions = (range, only = ['quickfix']) => request('textDocument/codeAction',
    {textDocument: {uri: uri(app)}, range, context: {diagnostics: [], only}});
  try {
    const init = await request('initialize', {rootUri: uri(root), initializationOptions: {compilationDatabase: database}});
    assert(init.capabilities.codeActionProvider);
    send('initialized');
    // Export from a successful build, then introduce the error only in the editor.
    open(app, source('app').replace('@Composable\n', ''));
    const diagnostic = {
      source: 'cangjie.compose', severity: 1, code: 'COMPOSE001', range: range(5, 22, 34),
      message: 'Only composable functions can call Button',
      // The declaration starts at @Composable and ends after the function body.
      relatedInformation: [{location: {uri: uri(lib), range: {start: point(7, 0), end: point(8, 71)}}, message: 'Declared here'}]
    };
    assert.deepEqual(await diagnostics(app, 1), [diagnostic]);
    assert.deepEqual(await actions(range(5, 0, 22)), []);
    assert.deepEqual(await actions(range(5, 34)), []);
    assert.deepEqual(await actions(diagnostic.range, ['refactor']), []);
    const edit = {range: range(5, 0), newText: '@Composable\n'};
    const fixes = await actions(range(5, 25));
    assert.deepEqual(fixes, [{title: 'Annotate the caller with @Composable', kind: 'quickfix',
      diagnostics: [diagnostic], edit: {changes: {[uri(app)]: [edit]}}}]);
    // Replace a live plugin with a rebuild of identical size and timestamp.
    // No source, database, or compiler options change during the refresh.
    const before = fs.readFileSync(image);
    const revised = path.join(root, 'compose_v2.cj');
    fs.writeFileSync(revised, fs.readFileSync(revised, 'utf8')
      .replace('COMPOSE001', 'COMPOSE002'));
    fs.renameSync(image, image + '.old');
    const built = spawnSync(path.join(sdk, 'bin/cjc'), [revised,
      suffix === 'wasm' ? '--target=wasm32-wasi' : '--output-type=dylib', '-o', image],
      {cwd: root, encoding: 'utf8', timeout: 180000});
    assert.equal(built.status, 0, built.stderr);
    fs.utimesSync(image, stamp, stamp);
    assert.equal(fs.statSync(image).size, before.length);
    assert(!fs.readFileSync(image).equals(before));
    send('workspace/didChangeWatchedFiles', {changes: [{uri: uri(image), type: 2}]});
    const refreshed = await diagnostics(app, 1);
    await actions(diagnostic.range);
    const analyses = stderr.split('\n').filter(line => line.startsWith('LSP_ANALYSIS ') && line.includes('file=' + app + ' '));
    assert.equal(analyses.length, 2, stderr);
    // The runtime keeps native images loaded for the lifetime of the process.
    // Both plugins must invalidate the document. WASM also reloads its code.
    if (suffix === 'wasm') assert.deepEqual(refreshed, [{...diagnostic, code: 'COMPOSE002'}]);

    send('textDocument/didChange', {textDocument: {uri: uri(app), version: 2},
      contentChanges: fixes[0].edit.changes[uri(app)].map(({range, newText}) => ({range, text: newText}))});
    assert.deepEqual(await diagnostics(app, 2), []);
    assert.deepEqual(await actions(diagnostic.range), []);
    const detail = '__isStable: () -> Bool';
    const hover = await request('textDocument/hover', {textDocument: {uri: uri(app)}, position: point(12, 20)});
    assert.equal(hover.contents.value, detail);
    assert.deepEqual(hover.range, range(12, 20, 30));
    const imported = await request('textDocument/completion', {textDocument: {uri: uri(app)}, position: point(12, 20)});
    assert(imported.items.some(item => item.label === '__isStable' && item.detail === detail));

    // A bad typed option must reach the plugin, including through joined flags.
    const invalid = path.join(root, 'invalid.json');
    fs.writeFileSync(invalid, JSON.stringify(rows).replace('--plugin-option=cangjie.compose:changed=8',
      '--plugin-option=cangjie.compose:changed=invalid'));
    send('workspace/didChangeConfiguration', {settings: {compilationDatabase: invalid}});
    assert.match(JSON.stringify(await diagnostics(app, 2)), /expected INT for cangjie.compose:changed/);
    send('workspace/didChangeConfiguration', {settings: {compilationDatabase: alternate}});
    assert.deepEqual(await diagnostics(app, 2), []);

    // Probe a bare dot in the producing package so a prebuilt CJO alone cannot pass.
    const prefix = 'func check(): Unit { let theme = Theme(); let stable = theme.';
    open(lib, source('ui_lib') + '\n' + prefix + ' }\n');
    await diagnostics(lib, 1);
    const at = point(10, prefix.length);
    const result = await request('textDocument/completion', {textDocument: {uri: uri(lib)}, position: at});
    const item = result.items.find(item => item.label === '__isStable');
    assert.equal(item?.detail, detail);
    assert.deepEqual(item.textEdit, {range: {start: at, end: at}, newText: '__isStable'});
    send('textDocument/didChange', {textDocument: {uri: uri(lib), version: 2},
      contentChanges: [{range: item.textEdit.range, text: item.textEdit.newText + '()'}]});
    assert.deepEqual((await diagnostics(lib, 2)).filter(d => d.severity === 1), []);
    const local = await request('textDocument/hover', {textDocument: {uri: uri(lib)}, position: at});
    assert.equal(local.contents.value, detail);
    assert.equal(await request('shutdown'), null);
    send('exit');
    child.stdin.end();
    assert.equal(await closed, 0, stderr);
    console.log('LSP_PLUGIN_PASS', suffix, diagnostic.code, fixes[0].title, local.contents.value);
  } finally {
    if (child.exitCode === null) child.kill();
    fs.writeFileSync(path.join(root, 'transcript.json'), JSON.stringify(transcript, null, 2));
    fs.writeFileSync(path.join(root, 'server.stderr'), stderr);
  }
}

for (const suffix of ['so', 'wasm']) {
  const root = fs.mkdtempSync(path.join(path.resolve(work), suffix + '-'));
  await exercise(root, build(root, suffix), suffix);
}
