// node async-client.mjs EXE SDK WORK [bench|eof|exit]
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {pathToFileURL} from 'node:url';

const [exe, sdk, work, mode] = process.argv.slice(2);
const bench = mode === 'bench';
const root = path.resolve(work);
const lib = path.join(root, 'lib'), dir = path.join(root, 'consumer');
for (const folder of [dir, lib]) fs.mkdirSync(folder, {recursive: true});
const marker = path.join(root, 'entered'), gate = path.join(root, 'hold');
for (const file of [marker, gate]) fs.rmSync(file, {force: true});
const macro = path.join(root, 'macro.cj');
fs.writeFileSync(macro, `macro package macros
import std.ast.*
${bench ? '' : 'import std.fs.*'}
public macro Identity(tokens: Tokens): Tokens {
    ${bench ? '' : `if (exists("hold")) {
        File.writeTo("entered", "ready".toArray())
        while (exists("hold")) { sleep(Duration.millisecond * 10) }
    }`}
    tokens
}
`);
const build = spawnSync(path.join(sdk, 'bin/cjc'), ['--dy-std', '--compile-macro', macro, '--output-dir=' + lib],
  {cwd: root, encoding: 'utf8', timeout: 60000});
assert.equal(build.status, 0, build.stderr);
const source = (type, version) => `package consumer
import macros.*
public func use(): ${type} { answer() }
public func answer(): ${type} { ${type === 'Bool' ? 'true' : version} }
@Identity
public class Generated {}
// ${version}
`;
const rows = Array.from({length: 5}, (_, i) => {
  const file = path.join(dir, i + '.cj');
  fs.writeFileSync(file, i ? `package consumer\npublic func value${i}(): Int64 { ${i} }\n` : source('Int64', 1));
  return {directory: dir, file, arguments: ['cjc', '-p', dir, '--output-type=staticlib', '--import-path', lib]};
});
const compilationDatabase = path.join(root, 'compile_commands.json');
fs.writeFileSync(compilationDatabase, JSON.stringify(rows));
const uri = pathToFileURL(rows[0].file).href;
const child = spawn(exe, ['--sdk', sdk], {cwd: root, timeout: 180000});
const closed = new Promise(resolve => child.on('close', resolve));
let stderr = '', bytes = Buffer.alloc(0), version = 1, serial = 0;
const replies = new Map(), diagnostics = [];
child.stderr.on('data', chunk => stderr += chunk);
child.stdout.on('data', chunk => {
  bytes = Buffer.concat([bytes, chunk]);
  for (;;) {
    const split = bytes.indexOf('\r\n\r\n');
    if (split < 0) return;
    const header = /^Content-Length: (\d+)$/.exec(bytes.subarray(0, split).toString());
    assert(header);
    const end = split + 4 + Number(header[1]);
    if (bytes.length < end) return;
    const msg = JSON.parse(bytes.subarray(split + 4, end));
    bytes = bytes.subarray(end);
    if (msg.method === 'textDocument/publishDiagnostics') diagnostics.push(msg.params);
    else {
      const entry = replies.get(msg.id);
      replies.delete(msg.id);
      if (entry.raw) {
        entry.resolve(msg);
      } else {
        assert(!msg.error, JSON.stringify(msg));
        entry.resolve(msg.result);
      }
    }
  }
});
function send(method, params, id) {
  const body = JSON.stringify({jsonrpc: '2.0', method, params, id});
  child.stdin.write('Content-Length: ' + Buffer.byteLength(body) + '\r\n\r\n' + body);
}
async function within(promise, ms) {
  let timer;
  try {
    return await Promise.race([promise, new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error('LSP timeout ' + stderr)), ms);
    })]);
  } finally { clearTimeout(timer); }
}
function request(method, params = {}) {
  return new Promise(resolve => { replies.set(++serial, {resolve, raw: false}); send(method, params, serial); });
}
function requestRaw(method, params = {}) {
  return new Promise(resolve => { replies.set(++serial, {resolve, raw: true}); send(method, params, serial); });
}
function change(type) {
  send('textDocument/didChange', {textDocument: {uri, version: ++version}, contentChanges: [{text: source(type, version)}]});
}
async function until(test) {
  const start = performance.now();
  while (!test()) {
    assert(child.exitCode === null && performance.now() - start < 30000, stderr);
    await delay(5);
  }
}
async function ready() {
  await until(() => diagnostics.some(d => d.uri === uri && d.version === version));
  assert.deepEqual(diagnostics.at(-1).diagnostics, []);
}
const query = (method, type) => request('textDocument/' + method, {textDocument: {uri},
  position: {line: 2, character: source(type, 1).split('\n')[2].indexOf('answer') + 2}});
async function check(type, start) {
  const detail = 'answer: () -> ' + type;
  const hover = query('hover', type), completion = query('completion', type);
  assert.equal((await hover)?.contents.value, detail);
  const hoverMs = performance.now() - start;
  const result = await completion;
  assert(result.items.some(i => i.label === 'answer' && i.detail === detail));
  if (!bench) assert.equal(result.isIncomplete, type === 'Int64');
  return [hoverMs, performance.now() - start].map(n => Number(n.toFixed(2)));
}
try {
  const init = await request('initialize', {initializationOptions: {compilationDatabase}});
  // Benchmark mode also runs against servers predating document symbols.
  const gated = !bench && mode !== 'eof' && mode !== 'exit';
  if (gated) {
    assert(init.capabilities.documentSymbolProvider);
    fs.writeFileSync(gate, '');
  }
  send('textDocument/didOpen', {textDocument: {uri, version, text: source('Int64', 1)}});
  if (mode === 'eof' || mode === 'exit') {
    if (mode === 'exit') send('exit');
    child.stdin.end();
    assert.equal(await within(closed, 10000), 1);
    console.log('LSP_ASYNC_PASS', mode);
  } else {
    if (gated) {
      await until(() => fs.existsSync(marker));
      assert.equal(await within(query('hover', 'Int64'), 1000), null);
      assert.deepEqual(await within(query('completion', 'Int64'), 1000), {isIncomplete: true, items: []});
      fs.unlinkSync(gate);
      fs.unlinkSync(marker);
    }
    await ready();
    if (bench) {
      for (let i = 0; i < 5; i++) {
        const start = performance.now();
        for (let j = 0; j < 8; j++) change('Int64');
        const [hoverMs, completionMs] = await check('Int64', start);
        await ready();
        console.log(JSON.stringify({hoverMs, completionMs}));
      }
    } else {
      fs.writeFileSync(gate, '');
      change('Int64');
      await until(() => fs.existsSync(marker));
      // While the native call is still blocked, a later incomplete string
      // inside a macro must not break completion on an unchanged earlier line.
      const broken = source('Int64', ++version).replace('@Identity', '@Identity("unfinished');
      send('textDocument/didChange', {textDocument: {uri, version}, contentChanges: [{text: broken}]});
      await within(check('Int64', performance.now()), 1000);
      // Completion at document start (offset 0) on an empty buffer must not throw IndexOutOfBounds.
      send('textDocument/didChange', {textDocument: {uri, version: ++version}, contentChanges: [{text: ''}]});
      const startComp = await within(request('textDocument/completion', {
        textDocument: {uri}, position: {line: 0, character: 0}
      }), 1000);
      assert(Array.isArray(startComp.items));
      // Pending edit replacing the identifier at identical coordinates must not
      // return stale hover/definition for the old symbol.
      const renamedIdent = source('Int64', ++version).replace('answer()', 'otherF()');
      send('textDocument/didChange', {textDocument: {uri, version}, contentChanges: [{text: renamedIdent}]});
      assert.equal(await within(query('hover', 'Int64'), 1000), null);
      assert.equal(await within(query('definition', 'Int64'), 1000), null);
      // Pending edit introducing a different dot receiver must return empty incomplete completion.
      const dotEdit = source('Int64', ++version).replace('answer()', 'otherObj.');
      send('textDocument/didChange', {textDocument: {uri, version}, contentChanges: [{text: dotEdit}]});
      const dotPos = {line: 2, character: dotEdit.split('\n')[2].indexOf('otherObj.') + 'otherObj.'.length};
      assert.deepEqual(await within(request('textDocument/completion', {textDocument: {uri}, position: dotPos}), 1000),
        {isIncomplete: true, items: []});
      for (let i = 0; i < 32; i++) change('Bool');
      const start = performance.now();
      await within(check('Int64', start), 1000);
      assert.equal((await within(query('definition', 'Int64'), 1000)).range.start.line, 3);
      assert((await within(query('documentSymbol', 'Int64'), 1000)).some(s => s.name === 'answer'));
      assert(performance.now() - start < 1000);
      fs.unlinkSync(gate);
      await ready();
      assert.deepEqual(diagnostics.map(d => d.version), [1, version]);
      await check('Bool', performance.now());
      // Shutdown must be acknowledged even with a running macro and a newer
      // pending generation, and any deferred request must get -32800 RequestCancelled.
      fs.unlinkSync(marker);
      fs.writeFileSync(gate, '');
      change('Int64');
      await until(() => fs.existsSync(marker));
      const deferredRename = requestRaw('textDocument/prepareRename', {
        textDocument: {uri},
        position: {line: 2, character: source('Int64', 1).split('\n')[2].indexOf('answer') + 2}
      });
      change('Bool');
      const shutdownReply = await within(request('shutdown'), 1000);
      assert.equal(shutdownReply, null);
      const cancelReply = await within(deferredRename, 1000);
      assert.equal(cancelReply.error?.code, -32800, JSON.stringify(cancelReply));
    }
    if (bench) {
      assert.equal(await within(request('shutdown'), 1000), null);
    }
    send('exit');
    child.stdin.end();
    fs.rmSync(gate, {force: true});
    assert.equal(await within(closed, 10000), 0, stderr);
    const analyses = (stderr.match(/^LSP_ANALYSIS /gm) ?? []).length;
    if (!bench) {
      assert.equal(analyses, 4, stderr);
      assert.deepEqual(diagnostics.map(d => d.version), [1, version - 2]);
    }
    console.log({analyses});
  }
} finally {
  fs.rmSync(gate, {force: true});
  if (child.exitCode === null) child.kill();
  fs.writeFileSync(path.join(root, 'server.stderr'), stderr);
}
