import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {spawn} from 'node:child_process';
import {pathToFileURL} from 'node:url';

const [exe, sdk, directory] = process.argv.slice(2);
assert(exe && sdk && directory, 'usage: v008-alignment.mjs <server> <sdk> <output-dir>');
fs.mkdirSync(directory, {recursive: true});

const project = fs.readFileSync(new URL('../server/src/Project.cj', import.meta.url), 'utf8');
for (const option of [
  'ID.TARGET', 'ID.TARGET_CPU', 'ID.TARGET_FEATURES', 'ID.FREESTANDING', 'ID.RUNTIME_ABI',
  'ID.WASM_ASYNC', 'ID.WASM_JSPI', 'ID.WASM_STACK_SWITCHING',
  'ID.WASM_WIDE_ARITHMETIC', 'ID.WASM_FP16', 'ID.WASM_WIT', 'ID.WASM_WORLD',
  'ID.WASM_ADAPTER', 'ID.CONDITIONAL_COMPILATION_CONFIG', '--lang']) {
  assert(project.includes(option), `Project retains ${option}`);
}

const sourcePath = path.join(directory, 'asm_v008.cj');
const uri = pathToFileURL(sourcePath).href;
const source = `package lsp_v008

@RuntimeFn
@NoHeapAlloc
@NoStackGrow
public func runtimeLeaf(x: Int64): Int64 { x }

@When[os == "JS"]
@JS[module: "./host.mjs"]
foreign func importedFromJs(x: Int64): Int64

@When[os == "JS"]
@JSExport
public func exportedToJs(x: Int64): Int64 { x }

@C[align: 16]
struct Aligned { var value: Int64 = 0 }

public func asmUse(value: Int64): Int64 {
    unsafe {
        asm("mov {input}, {input}", input = in(reg) value, options(nomem, nostack))
    }
    return value
}

globalAsm("call {target}", target = sym runtimeLeaf)
`;
fs.writeFileSync(sourcePath, source);

const encode = value => {
  const body = Buffer.from(JSON.stringify(value));
  return Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]);
};
const position = (text, needle, from = 0) => {
  const at = text.indexOf(needle, from);
  assert(at >= 0, `missing ${needle}`);
  const lines = text.slice(0, at).split('\n');
  return {line: lines.length - 1, character: lines.at(-1).length};
};

const child = spawn(exe, ['--sdk', sdk], {stdio: ['pipe', 'pipe', 'pipe']});
let buffer = Buffer.alloc(0);
let stderr = '';
const queue = [];
const waiters = [];
child.stderr.on('data', chunk => { stderr += chunk.toString(); });
child.stdout.on('data', chunk => {
  buffer = Buffer.concat([buffer, chunk]);
  while (true) {
    const split = buffer.indexOf('\r\n\r\n');
    if (split < 0) return;
    const header = buffer.subarray(0, split).toString();
    const match = /^Content-Length: (\d+)$/m.exec(header);
    assert(match, `unframed server output: ${header}`);
    const length = Number(match[1]);
    if (buffer.length < split + 4 + length) return;
    const value = JSON.parse(buffer.subarray(split + 4, split + 4 + length));
    buffer = buffer.subarray(split + 4 + length);
    queue.push(value);
    for (const wake of waiters.splice(0)) wake();
  }
});
const send = value => child.stdin.write(encode(value));
const take = async predicate => {
  const deadline = Date.now() + 45000;
  while (Date.now() < deadline) {
    const index = queue.findIndex(predicate);
    if (index >= 0) return queue.splice(index, 1)[0];
    await Promise.race([
      new Promise(resolve => waiters.push(resolve)),
      new Promise(resolve => setTimeout(resolve, 20)),
    ]);
  }
  throw new Error(`timeout; stderr=${stderr}; queue=${JSON.stringify(queue)}`);
};
const request = (id, method, params) => send({jsonrpc: '2.0', id, method, params});
const note = (method, params) => send({jsonrpc: '2.0', method, params});

request(1, 'initialize', {capabilities: {workspace: {workspaceEdit: {documentChanges: true}}}});
assert((await take(value => value.id === 1)).result);
note('initialized', {});
note('textDocument/didOpen', {textDocument: {uri, languageId: 'cangjie', version: 1, text: source}});
const diagnostics = await take(value => value.method === 'textDocument/publishDiagnostics');
assert.deepEqual(diagnostics.params.diagnostics, [], JSON.stringify(diagnostics));

const operand = position(source, 'value, options');
request(2, 'textDocument/definition', {textDocument: {uri}, position: operand});
const definition = await take(value => value.id === 2);
assert.equal(definition.result.range.start.line,
  position(source, 'value: Int64', source.indexOf('public func asmUse')).line);

request(3, 'textDocument/hover', {textDocument: {uri}, position: operand});
const hover = await take(value => value.id === 3);
assert.match(hover.result.contents.value, /Int64/);

request(4, 'textDocument/references', {textDocument: {uri}, position: operand, context: {includeDeclaration: true}});
const references = await take(value => value.id === 4);
assert(references.result.length >= 3, JSON.stringify(references));

request(5, 'textDocument/rename', {textDocument: {uri}, position: operand, newName: 'renamed'});
const renamed = await take(value => value.id === 5);
assert.equal(renamed.error, undefined, JSON.stringify(renamed));
assert(renamed.result.documentChanges[0].edits.length >= 3);

const localPath = path.join(directory, 'local_v008.cj');
const localUri = pathToFileURL(localPath).href;
const localSource = 'package lsp_v008\nfunc localMode(value: Int64 @local!): Int64 { value }\n';
fs.writeFileSync(localPath, localSource);
note('textDocument/didOpen', {textDocument: {uri: localUri, languageId: 'cangjie', version: 1, text: localSource}});
const localDiagnostics = await take(value => value.method === 'textDocument/publishDiagnostics' && value.params.uri === localUri);
assert(localDiagnostics.params.diagnostics.every(item => item.message === 'local mode is disabled'),
  JSON.stringify(localDiagnostics));

const completionText = '@Runt';
const completionPath = path.join(directory, 'completion_v008.cj');
const completionUri = pathToFileURL(completionPath).href;
fs.writeFileSync(completionPath, `package lsp_v008\n${completionText}\n`);
note('textDocument/didOpen', {textDocument: {uri: completionUri, languageId: 'cangjie', version: 1, text: `package lsp_v008\n${completionText}\n`}});
await take(value => value.method === 'textDocument/publishDiagnostics' && value.params.uri === completionUri);
request(6, 'textDocument/completion', {textDocument: {uri: completionUri}, position: {line: 1, character: completionText.length}});
const completion = await take(value => value.id === 6);
assert(completion.result.items.some(item => item.label === 'RuntimeFn'), JSON.stringify(completion));

const syntaxCompletions = [
  ['func completionAsm(): Unit { unsafe { as', 'asm'],
  ['globalA', 'globalAsm'],
  ['func completionAsm(): Unit { unsafe { asm("nop", options(no', 'nomem'],
  ['globalAsm(".text", options(att', 'att_syntax'],
  ['@When[wasm32_wasip', 'wasm32_wasip2'],
  ['@When[wasm32_wasip', 'wasm32_wasip3'],
];
for (const [index, [line, expected]] of syntaxCompletions.entries()) {
  const version = index + 2;
  const textDocument = {uri: completionUri, version};
  note('textDocument/didChange', {textDocument, contentChanges: [{text: `package lsp_v008\n${line}`}]});
  await take(value => value.method === 'textDocument/publishDiagnostics' &&
    value.params.uri === completionUri && value.params.version === version);
  const id = index + 8;
  request(id, 'textDocument/completion', {textDocument: {uri: completionUri}, position: {line: 1, character: line.length}});
  const result = await take(value => value.id === id);
  const item = result.result.items.find(item => item.label === expected);
  assert.equal(item?.textEdit.newText, expected, JSON.stringify(result));
}

request(7, 'shutdown', null);
await take(value => value.id === 7);
note('exit', {});
await new Promise((resolve, reject) => {
  child.once('error', reject);
  child.once('close', code => code === 0 ? resolve() : reject(new Error(`server rc=${code}; stderr=${stderr}`)));
});
console.log('LSP_V008_ALIGNMENT_PASS');
