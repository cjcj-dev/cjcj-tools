// node package-client.mjs EXE SDK WORK [bench|macro|freshness|partial|workspace|project|storm|close]
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

const [exe, sdk, work, mode = 'all'] = process.argv.slice(2);
const uri = file => pathToFileURL(file).href;
const bench = mode === 'bench';
const enabled = name => mode === name || mode === 'all';

async function* frames(stream) {
  let data = Buffer.alloc(0);
  for await (const chunk of stream) {
    data = Buffer.concat([data, chunk]);
    for (;;) {
      const n = data.indexOf('\r\n\r\n');
      if (n < 0) break;
      const header = /^Content-Length: (\d+)$/.exec(data.subarray(0, n).toString());
      assert(header, 'unframed compiler output');
      const end = n + 4 + Number(header[1]);
      if (data.length < end) break;
      yield JSON.parse(data.subarray(n + 4, end));
      data = data.subarray(end);
    }
  }
}

async function session(label, root, database, exercise, options = {}) {
  const env = {...process.env, ...options};
  for (const key of ['CANGJIE_HOME', 'CANGJIE_PATH', 'LD_LIBRARY_PATH']) delete env[key];
  // The storm session runs 54 analyses and 200 queries in one process.
  const timeout = label === 'storm' ? 420000 : 120000;
  const child = spawn(exe, ['--sdk', sdk], {cwd: root, env, timeout});
  let stderr = '', serial = 0;
  child.stderr.on('data', chunk => stderr += chunk);
  const closed = new Promise(resolve => child.on('close', resolve));
  const stream = frames(child.stdout);
  function send(method, params, id) {
    const body = JSON.stringify({jsonrpc: '2.0', method, params, id});
    child.stdin.write('Content-Length: ' + Buffer.byteLength(body) + '\r\n\r\n' + body);
  }
  async function take(predicate) {
    for (;;) {
      const {value, done} = await stream.next();
      assert(!done, stderr);
      if (predicate(value)) return value;
    }
  }
  async function request(method, params) {
    const id = ++serial;
    send(method, params, id);
    const reply = await take(value => value.id === id);
    assert.equal(reply.error, undefined, JSON.stringify(reply));
    return reply.result;
  }
  async function edit(file, text, version) {
    const textDocument = {uri: uri(file), version};
    if (version === 1) send('textDocument/didOpen', {textDocument: {...textDocument, languageId: 'cangjie', text}});
    else send('textDocument/didChange', {textDocument, contentChanges: Array.isArray(text) ? text : [{text}]});
    const result = await take(value => value.method === 'textDocument/publishDiagnostics' &&
      value.params.uri === textDocument.uri && value.params.version === version);
    return result.params.diagnostics.filter(item => item.severity === 1);
  }
  const query = (method, file, line, character) => request('textDocument/' + method, {
    textDocument: {uri: uri(file)}, position: {line, character}, context: {includeDeclaration: true}
  });
  try {
    await request('initialize', {rootUri: uri(root), initializationOptions: {compilationDatabase: database}});
    send('initialized', {});
    await exercise(edit, query, send, take);
    await request('shutdown', {});
    send('exit', {});
    child.stdin.end();
    assert.equal(await closed, 0, stderr);
  } finally {
    if (child.exitCode === null) child.kill();
    fs.writeFileSync(path.join(root, label + '.stderr'), stderr);
  }
  return stderr.split('\n').filter(line => line.startsWith('LSP_ANALYSIS '));
}

const declaration = 'public func answer(): Int64 { 42 }';
const use = 'public func use(): Int64 { answer() }';
const at = use.indexOf('answer') + 2;

function buildMacro(root, lib, body = 'tokens') {
  const source = path.join(root, 'macro.cj');
  fs.writeFileSync(source, 'macro package macros\nimport std.ast.*\npublic macro Identity(tokens: Tokens): Tokens { ' + body + ' }\n');
  const result = spawnSync(path.join(sdk, 'bin/cjc'), ['--dy-std', '--compile-macro', source, '--output-dir=' + lib],
    {cwd: root, encoding: 'utf8', timeout: 60000});
  assert.equal(result.status, 0, result.stderr);
}

async function workspace(macro, project) {
  const label = macro ? 'macro' : project ? 'project' : 'workspace';
  const root = path.resolve(work, label);
  const rows = [], files = [], sources = [];
  const lib = path.join(root, 'lib');
  fs.mkdirSync(lib, {recursive: true});
  if (macro) buildMacro(root, lib);
  for (const name of macro ? ['consumer'] : ['alpha', 'beta']) {
    const dir = path.join(root, name);
    fs.mkdirSync(dir, {recursive: true});
    const args = ['cjc', '-p', dir, '--output-type=staticlib', ...(macro ? ['--import-path', lib] : [])];
    for (let i = 0; i < 5; i++) {
      const file = path.join(dir, i + '.cj');
      const body = i === 0 ? use : i === 1 ? declaration : 'public func value' + i + '(): Int64 { ' + i + ' }';
      const source = 'package ' + name + '\n' + (macro && i === 0 ? 'import macros.*\n' + body +
        '\n@Identity\npublic class Generated {}\n' : body + '\n');
      fs.writeFileSync(file, source);
      rows.push({directory: dir, file, arguments: args});
      if (i === 0) { files.push(file); sources.push(source); }
    }
  }
  const db = path.join(root, 'compile_commands.json');
  fs.writeFileSync(db, JSON.stringify(rows));
  const timings = [];
  const log = await session(label, root, project ? db : undefined, async (edit, query) => {
    for (const [i, file] of files.entries()) assert.deepEqual(await edit(file, sources[i], 1), []);
    const file = files.at(-1), source = sources.at(-1), line = macro ? 2 : 1;
    if (!bench && !macro) {
      // A second open buffer with identical disk bytes needs a new view
      // and versioned diagnostics, without a second compiler.
      const peer = path.join(path.dirname(file), '1.cj');
      assert.deepEqual(await edit(peer, fs.readFileSync(peer, 'utf8'), 1), []);
      assert.equal((await query('definition', file, line, at))?.uri, uri(peer));
      const references = await query('references', peer, 1, declaration.indexOf('answer'));
      assert.deepEqual(references.map(item => item.uri).sort(), [uri(file), uri(peer)].sort());
    }
    let text;
    for (let version = 2; version <= 6; version++) {
      text = source.replace('answer()', 'answer() + ' + version);
      const start = performance.now();
      assert.deepEqual(await edit(file, text, version), []);
      const hover = await query('hover', file, line, at);
      timings.push(Number((performance.now() - start).toFixed(2)));
      assert.equal(hover?.contents.value, 'answer: () -> Int64');
    }
    assert.deepEqual(await edit(file, text, 7), []);
    if (macro && !bench) {
      const library = fs.readdirSync(lib).find(name => name.startsWith('lib-macro_'));
      assert(library);
      // A timestamp-only change must keep the cached analysis.
      const later = new Date(Date.now() + 5000);
      fs.utimesSync(path.join(lib, library), later, later);
      assert.deepEqual(await edit(file, text, 8), []);
      const broken = text.replace('@Identity', '@Identity(');
      assert((await edit(file, broken, 9)).length > 0);
      assert.equal((await query('hover', file, line, at))?.contents.value, 'answer: () -> Int64');
      assert((await query('completion', file, line, at)).items.some(item => item.label === 'answer'));
      assert((await edit(file, text.replace('@Identity', '@UnknownMacro'), 10)).length > 0);
      assert.deepEqual(await edit(file, source, 11), []);
    }
  });
  console.log(JSON.stringify({label, timings, analyses: log.length}));
  if (!bench) {
    assert.equal(log.length, macro ? 9 : 7, log.join('\n'));
    if (!macro) assert.equal(log.filter(line => line.includes(files[0])).length, 1);
  }
}

if (bench || enabled('workspace')) await workspace(false, false);
if (enabled('project')) await workspace(false, true);
if (bench || enabled('macro')) await workspace(true, true);
if (enabled('freshness')) {
  const root = path.resolve(work, 'freshness'), lib = path.join(root, 'lib');
  const dir = path.join(root, 'consumer'), peer = path.join(root, 'peer');
  for (const folder of [dir, peer, lib]) fs.mkdirSync(folder, {recursive: true});
  const compile = name => buildMacro(root, lib, `quote(public class ${name} {})`);
  compile('First');
  const library = path.join(lib, fs.readdirSync(lib).find(name => name.startsWith('lib-macro_')));
  const before = fs.readFileSync(library);
  const cjo = path.join(lib, 'macros.cjo'), stamp = 1700000000;
  fs.utimesSync(library, stamp, stamp);
  function compileHelper(name) {
    const input = path.join(root, 'helper.cj');
    fs.writeFileSync(input, 'package helper\npublic func ' + name + '(): Unit {}\n');
    const result = spawnSync(path.join(sdk, 'bin/cjc'), [input, '--output-type=staticlib', '--output-dir=' + lib],
      {cwd: root, encoding: 'utf8', timeout: 60000});
    assert.equal(result.status, 0, result.stderr);
    const output = path.join(lib, 'helper.cjo');
    fs.utimesSync(output, stamp, stamp);
    return fs.readFileSync(output);
  }
  const previous = compileHelper('older');
  const file = path.join(dir, 'main.cj'), other = path.join(peer, 'peer.cj');
  const source = 'package consumer\nimport macros.*\nimport helper.*\n@Identity\npublic class Input {}\n' +
    'func use(): First { newer(); First() }\n';
  fs.writeFileSync(file, source);
  fs.writeFileSync(other, 'package peer\nfunc run(): Unit {}\n');
  const db = path.join(root, 'compile_commands.json');
  const nonCanonicalLib = path.join('..', 'lib');
  fs.writeFileSync(db, JSON.stringify([file, other].map(f => ({
    file: f, directory: path.dirname(f), arguments: ['cjc', '-p', path.dirname(f), '--output-type=staticlib',
      ...(f === file ? ['--import-path', nonCanonicalLib] : [])]
  }))));
  const log = await session('freshness', root, db, async (edit, query, send, take) => {
    assert.match(JSON.stringify(await edit(file, source, 1)), /newer/);
    const updated = compileHelper('newer');
    assert.equal(updated.length, previous.length);
    assert(!updated.equals(previous));
    assert.deepEqual(await edit(file, source, 2), []);
    // Keep the imported interface identical. Only the macro implementation changes.
    fs.renameSync(cjo, cjo + '.saved');
    fs.renameSync(library, path.join(root, 'original'));
    compile('Other');
    fs.renameSync(cjo + '.saved', cjo);
    fs.utimesSync(library, stamp, stamp);
    assert.equal(fs.statSync(library).size, before.length);
    assert(!fs.readFileSync(library).equals(before));
    send('textDocument/didOpen', {textDocument: {uri: uri(other), version: 1, languageId: 'cangjie',
      text: fs.readFileSync(other, 'utf8')}});
    const next = await take(value => value.method === 'textDocument/publishDiagnostics' &&
      value.params.uri === uri(file));
    assert.match(JSON.stringify(next.params.diagnostics), /First/);
  });
  assert.equal(log.filter(line => line.includes(file)).length, 3);
}
if (enabled('partial')) {
  const root = path.resolve(work, 'partial');
  fs.mkdirSync(root, {recursive: true});
  const file = path.join(root, 'example.cj');
  const source = ['package example', declaration, use, ''].join('\n');
  fs.writeFileSync(file, source);
  await session('partial', root, undefined, async (edit, query) => {
    const broken = source + 'func broken(): Bool { 42 }\n';
    assert((await edit(file, broken, 1)).length > 0);
    assert.equal((await query('hover', file, 2, at))?.contents.value, 'answer: () -> Int64');
    assert.equal((await query('definition', file, 2, at))?.range.start.line, 1);
    assert.equal((await query('references', file, 2, at)).length, 2);
    assert.equal((await query('documentHighlight', file, 2, at)).length, 2);
    assert((await query('completion', file, 2, at)).items.some(item => item.label === 'answer'));
    assert.deepEqual(await edit(file, source, 2), []);
    assert((await edit(file, source + 'func incomplete(', 3)).length > 0);
    assert.equal((await query('hover', file, 2, at))?.contents.value, 'answer: () -> Int64');
    assert((await query('completion', file, 2, at)).items.some(item => item.label === 'answer'));
    assert.equal(await query('hover', file, 3, 6), null);
    assert((await edit(file, source + 'let unfinished = "open', 4)).length > 0);
    assert((await query('completion', file, 2, at)).items.some(item => item.label === 'answer'));
    assert.deepEqual(await edit(file, source, 5), []);
    assert.deepEqual(await edit(file, source.replaceAll('answer', 'result'), 6), []);
    assert((await edit(file, source + 'func incomplete(', 7)).length > 0);
    const changed = await query('hover', file, 2, at);
    assert(!changed || changed.contents.value.startsWith('answer:'), 'never reuse a renamed token');
  });
}

function cacheStats(root, label) {
  return fs.readFileSync(path.join(root, label + '.stderr'), 'utf8').split('\n')
    .filter(line => line.startsWith('LSP_CACHE '))
    .map(line => Object.fromEntries(line.split(' ').slice(1).map(pair => pair.split('='))));
}

if (enabled('storm')) {
  const root = path.resolve(work, 'storm'), lib = path.join(root, 'lib'), dir = path.join(root, 'consumer');
  for (const folder of [lib, dir]) fs.mkdirSync(folder, {recursive: true});
  buildMacro(root, lib);
  const calls = i => Array.from({length: 12}, (_, j) => '@Identity\npublic class Generated' + i + 'N' + j + ' {}\n').join('');
  const caller = use.replace('answer()', '/* 😀 */ answer()');
  const cursor = caller.indexOf('answer') + 2;
  const prefix = ('package consumer\nimport macros.*\n' + caller + '\n' + calls(0)).replaceAll('\n', '\r\n');
  const tail = name => '@Identity\npublic class ' + name + ' {}';
  const line = prefix.split('\n').length - 1;
  const rows = Array.from({length: 5}, (_, i) => {
    const file = path.join(dir, i + '.cj');
    const text = i ? 'package consumer\nimport macros.*\n' + (i === 1 ? declaration + '\n' : '') + calls(i)
      : prefix + tail('DiskOnly');
    fs.writeFileSync(file, text);
    return {directory: dir, file, arguments: ['cjc', '-p', dir, '--output-type=staticlib', '--import-path', lib]};
  });
  const db = path.join(root, 'compile_commands.json'), file = rows[0].file;
  fs.writeFileSync(db, JSON.stringify(rows));
  await session('storm', root, db, async (edit, query, send, take) => {
    let previous = tail('Overlay');
    assert.deepEqual(await edit(file, prefix + previous, 1), []);
    for (let i = 1; i <= 50; i++) {
      const stage = i % 5;
      const name = 'Typing' + i;
      const text = tail(name).replace('@Identity', stage === 2 ? '@Identity(' :
        stage === 3 ? '@Identity[invalid]' : '@Identity');
      const range = {start: {line, character: 0}, end: {line: line + 1, character: previous.split('\n')[1].length}};
      const errors = await edit(file, [{range, text}], i + 1);
      previous = text;
      assert.equal(errors.length > 0, stage === 2 || stage === 3, JSON.stringify(errors));
      const hover = await query('hover', file, 2, cursor);
      assert.equal(hover?.contents.value, 'answer: () -> Int64');
      assert.deepEqual(hover.range.start, {line: 2, character: cursor - 2});
      const completion = await query('completion', file, 2, cursor);
      const answer = completion.items.find(item => item.label === 'answer');
      assert.equal(answer?.detail, 'answer: () -> Int64');
      assert.deepEqual(answer.textEdit.range, hover.range);
      assert.equal((await query('definition', file, 2, cursor))?.uri, uri(rows[1].file));
      const symbols = await query('documentSymbol', file, 2, cursor);
      assert(symbols.some(item => item.name === 'use'));
      if (!errors.length) assert(symbols.some(item => item.name === name));
    }
    // A failure before binding must not resurrect a declaration that
    // changed in a different file, even when the use site is identical.
    const peer = rows[1].file, disk = fs.readFileSync(peer, 'utf8');
    fs.writeFileSync(peer, disk.replace('answer', 'renamed'));
    assert((await edit(file, prefix + previous.replace('@Identity', '@Identity[invalid]'), 52)).length);
    assert.equal(await query('definition', file, 2, cursor), null);
    assert.equal(await query('hover', file, 2, cursor), null);
    assert(!(await query('completion', file, 2, cursor)).items.some(item => item.label === 'answer'));
    fs.writeFileSync(peer, disk);
    assert.deepEqual(await edit(file, prefix + previous, 53), []);

    // The same path remains selected after close, but its broken disk bytes
    // must not inherit the successful overlay as a recovery snapshot.
    fs.writeFileSync(file, prefix + tail('DiskOnly').replace('@Identity', '@Identity('));
    send('textDocument/didClose', {textDocument: {uri: uri(file)}});
    const clear = await take(x => x.method === 'textDocument/publishDiagnostics' && x.params.uri === uri(file));
    assert.equal(clear.params.version, 53);
    assert.deepEqual(clear.params.diagnostics, []);
    assert(!(await query('documentSymbol', file, 2, cursor)).some(item => item.name === 'Typing50'));
  }, {CANGJIE_LSP_TRACE_CACHE: '1', CJCJ_MACRO_PURE: 'macros.Identity'});
  const stats = cacheStats(root, 'storm');
  assert.equal(stats.length, 54);
  for (const [i, state] of stats.slice(0, -1).entries()) {
    assert.equal(state.packages, '1');
    assert.equal(state.good, '1');
    assert.equal(state.views, '5');
    assert.equal(state.reusedGraph, String(i !== 0));
    const broken = i === 51 || (i <= 50 && [2, 3].includes(i % 5));
    assert.equal(state.recovery, broken ? '5' : '0');
    assert(Number(state.entries) <= 61 + i);
  }
  // The frontend needs high-resolution library stamps for cache eligibility.
  if (['linux', 'darwin'].includes(process.platform) && ['x64', 'arm64'].includes(process.arch)) {
    assert(Number(stats[50].hits) >= 60 * 30);
  }
  for (const key of ['opened', 'good', 'recovery', 'entries']) assert.equal(stats.at(-1)[key], '0', key);
  console.log('LSP_MACRO_STORM_PASS', stats[50]);
}

if (enabled('close')) {
  const root = path.resolve(work, 'close');
  fs.mkdirSync(root, {recursive: true});
  const file = path.join(root, 'overlay.cj'), peer = path.join(root, 'other', 'use.cj');
  const source = 'package example\n' + declaration + '\n';
  await session('close', root, undefined, async (edit, query, send, take) => {
    assert.deepEqual(await edit(peer, source, 1), []);
    assert.deepEqual(await edit(file, source, 1), []);
    assert((await edit(file, source + 'func incomplete(', 2)).length);
    assert((await query('documentSymbol', file, 1, 12)).some(item => item.name === 'answer'));
    send('textDocument/didClose', {textDocument: {uri: uri(file)}});
    send('textDocument/didChange', {textDocument: {uri: uri(peer), version: 2}, contentChanges: [{text: source}]});
    const clear = await take(x => x.method === 'textDocument/publishDiagnostics' && x.params.uri === uri(file));
    assert.equal(clear.params.version, 2);
    assert.deepEqual(clear.params.diagnostics, []);
    assert.deepEqual(await query('documentSymbol', file, 1, 12), []);
    send('textDocument/didClose', {textDocument: {uri: uri(peer)}});
    assert.deepEqual(await query('documentSymbol', peer, 1, 12), []);
    assert.deepEqual(await edit(file, source.replace('answer', 'reopened'), 1), []);
    assert.deepEqual((await query('documentSymbol', file, 1, 12)).map(item => item.name), ['reopened']);
  }, {CANGJIE_LSP_TRACE_CACHE: '1'});
  const empty = cacheStats(root, 'close').at(-2);
  for (const key of ['opened', 'packages', 'good', 'views', 'recovery', 'entries']) assert.equal(empty[key], '0', key);
  console.log('LSP_CLOSE_PASS');
}
