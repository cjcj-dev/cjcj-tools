// Usage: node diagnostic-utf8.mjs <cangjie_lsp> <sdk> <new-work-dir>
// Diagnostics on non-ASCII characters keep their own message and range, and header names are case-insensitive.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {pathToFileURL} from 'node:url';

const [tool, sdk, work] = process.argv.slice(2).map(arg => path.resolve(arg));
assert(!fs.existsSync(work), 'use a new work directory');
fs.mkdirSync(path.join(work, 'src'), {recursive: true});
fs.writeFileSync(path.join(work, 'cjpm.toml'),
  '[package]\nname = "utf"\nversion = "1.0.0"\ncjc-version = "1.0.0"\noutput-type = "executable"\n');
const file = path.join(work, 'src/main.cj');
const uri = pathToFileURL(file).href;
const line = 'main() { let é = x😀 }';
const text = `package utf\n${line}\n`;
fs.writeFileSync(file, text);

const server = spawn(tool, ['--sdk', sdk, '--lang', 'en'], {cwd: work, stdio: ['pipe', 'pipe', 'ignore']});
const waiting = [];
let buffer = Buffer.alloc(0);
server.stdout.on('data', chunk => {
  buffer = Buffer.concat([buffer, chunk]);
  for (;;) {
    const end = buffer.indexOf('\r\n\r\n');
    if (end < 0) return;
    const size = Number(/content-length: *(\d+)/i.exec(buffer.subarray(0, end).toString())[1]);
    if (buffer.length < end + 4 + size) return;
    const message = JSON.parse(buffer.subarray(end + 4, end + 4 + size));
    buffer = buffer.subarray(end + 4 + size);
    const index = waiting.findIndex(entry => entry.match(message));
    if (index >= 0) waiting.splice(index, 1)[0].resolve(message);
  }
});
const receive = match => new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error('no reply')), 60000);
  waiting.push({match, resolve: message => { clearTimeout(timer); resolve(message); }});
});
const send = (body, header = 'Content-Length') => {
  const data = JSON.stringify({jsonrpc: '2.0', ...body});
  server.stdin.write(`${header}: ${Buffer.byteLength(data)}\r\n\r\n${data}`);
};
try {
  const initialized = receive(message => message.id === 1);
  send({id: 1, method: 'initialize', params: {processId: null, rootUri: pathToFileURL(work).href, capabilities: {}}},
    'content-length');
  assert((await initialized).result.capabilities);
  send({method: 'initialized', params: {}});
  const published = receive(message => message.method === 'textDocument/publishDiagnostics');
  send({method: 'textDocument/didOpen', params: {textDocument: {uri, languageId: 'Cangjie', version: 1, text}}});
  const {diagnostics} = (await published).params;
  const start = line.indexOf('😀');
  assert(diagnostics.length > 0);
  assert(diagnostics.every(item => !/Byte offset/.test(item.message)), JSON.stringify(diagnostics));
  assert(diagnostics.some(({range}) => range.start.line === 1 && range.start.character === start &&
    range.end.line === 1 && range.end.character >= start + 2), JSON.stringify(diagnostics));
  console.log('PASS diagnostic-utf8');
} finally {
  server.kill();
}
