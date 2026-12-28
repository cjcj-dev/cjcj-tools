// node package-client.mjs EXE SDK WORK [bench|macro|partial|workspace|project]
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

async function session(label, root, database, exercise) {
  const env = {...process.env};
  for (const key of ['CANGJIE_HOME', 'CANGJIE_PATH', 'LD_LIBRARY_PATH']) delete env[key];
  const child = spawn(exe, ['--sdk', sdk], {cwd: root, env, timeout: 120000});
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
    else send('textDocument/didChange', {textDocument, contentChanges: [{text}]});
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
    await exercise(edit, query);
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

async function workspace(macro, project) {
  const label = macro ? 'macro' : project ? 'project' : 'workspace';
  const root = path.resolve(work, label);
  const rows = [], files = [], sources = [];
  const lib = path.join(root, 'lib');
  fs.mkdirSync(lib, {recursive: true});
  if (macro) {
    const source = path.join(root, 'macro.cj');
    fs.writeFileSync(source, 'macro package macros\nimport std.ast.*\npublic macro Identity(tokens: Tokens): Tokens { tokens }\n');
    const result = spawnSync(path.join(sdk, 'bin/cjc'), ['--dy-std', '--compile-macro', source, '--output-dir=' + lib],
      {cwd: root, encoding: 'utf8', timeout: 60000});
    assert.equal(result.status, 0, result.stderr);
  }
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
    assert.equal(log.length, macro ? 10 : 7, log.join('\n'));
    if (!macro) assert.equal(log.filter(line => line.includes(files[0])).length, 1);
  }
}

if (bench || enabled('workspace')) await workspace(false, false);
if (enabled('project')) await workspace(false, true);
if (bench || enabled('macro')) await workspace(true, true);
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
