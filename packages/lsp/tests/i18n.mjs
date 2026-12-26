import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawn} from 'node:child_process';
import {pathToFileURL} from 'node:url';

const [exe, sdk] = process.argv.slice(2);
assert(exe && sdk, 'usage: i18n.mjs <server> <sdk>');

const loaderPath = [
  path.join(sdk, 'runtime/lib/linux_x86_64_cjnative'),
  path.join(sdk, 'third_party/llvm/lib'),
  path.join(sdk, 'tools/lib'),
].join(':');
const cjk = /[\u3400-\u9fff]/;
const encode = value => {
  const body = Buffer.from(JSON.stringify(value));
  return Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]);
};
const request = (id, method, params = {}) => ({jsonrpc: '2.0', id, method, params});
const note = (method, params = {}) => ({jsonrpc: '2.0', method, params});
const position = (text, needle) => {
  const at = text.indexOf(needle);
  assert(at >= 0, `missing ${needle}`);
  const lines = text.slice(0, at).split('\n');
  return {line: lines.length - 1, character: lines.at(-1).length};
};

async function runCase({name, locale, cliLang, langEnv, expectChinese}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), `cangjie-lsp-i18n-${name}-`));
  const goodPath = path.join(root, 'good', 'hover.cj');
  const badPath = path.join(root, 'bad', 'diagnostic.cj');
  fs.mkdirSync(path.dirname(goodPath), {recursive: true});
  fs.mkdirSync(path.dirname(badPath), {recursive: true});
  const good = 'package i18n_hover\n\n@RuntimeFn\npublic func runtimeLeaf(x: Int64): Int64 { x }\n';
  const bad = 'package i18n_bad\n\npublic func broken(): Int64 { return missing }\n';
  fs.writeFileSync(goodPath, good);
  fs.writeFileSync(badPath, bad);
  const env = {
    ...process.env,
    LD_LIBRARY_PATH: loaderPath,
    CJCJ_LANG: '', LC_ALL: '', LC_MESSAGES: '', LANG: langEnv ?? 'en_US.UTF-8',
  };
  const args = ['--sdk', sdk];
  if (cliLang) args.push('--lang', cliLang);
  const child = spawn(exe, args, {env, stdio: ['pipe', 'pipe', 'pipe']});
  let buffer = Buffer.alloc(0);
  let stderr = '';
  let ended = false;
  const queue = [];
  const waiters = [];
  child.stderr.on('data', chunk => { stderr += chunk.toString(); });
  child.stdout.on('data', chunk => {
    buffer = Buffer.concat([buffer, chunk]);
    while (true) {
      const split = buffer.indexOf('\r\n\r\n');
      if (split < 0) return;
      const match = /^Content-Length: (\d+)$/m.exec(buffer.subarray(0, split).toString());
      assert(match, `unframed server output: ${buffer.subarray(0, split).toString()}`);
      const length = Number(match[1]);
      if (buffer.length < split + 4 + length) return;
      queue.push(JSON.parse(buffer.subarray(split + 4, split + 4 + length)));
      buffer = buffer.subarray(split + 4 + length);
      for (const wake of waiters.splice(0)) wake();
    }
  });
  child.on('close', () => { ended = true; for (const wake of waiters.splice(0)) wake(); });
  const send = value => child.stdin.write(encode(value));
  const take = async predicate => {
    const deadline = Date.now() + 45000;
    while (Date.now() < deadline) {
      const index = queue.findIndex(predicate);
      if (index >= 0) return queue.splice(index, 1)[0];
      if (ended) throw new Error(`server ended: ${stderr}`);
      await Promise.race([
        new Promise(resolve => waiters.push(resolve)),
        new Promise(resolve => setTimeout(resolve, 20)),
      ]);
    }
    throw new Error(`timeout: ${stderr}; queue=${JSON.stringify(queue)}`);
  };
  const finish = async () => {
    send(request('shutdown', 'shutdown'));
    assert.equal((await take(value => value.id === 'shutdown')).result, null);
    send(note('exit'));
    child.stdin.end();
    await new Promise(resolve => child.once('close', resolve));
  };
  try {
    send(request('init', 'initialize', {locale, capabilities: {}}));
    assert((await take(value => value.id === 'init')).result);
    send(note('initialized'));

    send(note('textDocument/didOpen', {
      textDocument: {uri: pathToFileURL(goodPath).href, languageId: 'cangjie', version: 1, text: good},
    }));
    const goodDiagnostics = await take(value => value.method === 'textDocument/publishDiagnostics' &&
      value.params.uri === pathToFileURL(goodPath).href);
    assert.deepEqual(goodDiagnostics.params.diagnostics, []);
    send(request('hover', 'textDocument/hover', {
      textDocument: {uri: pathToFileURL(goodPath).href}, position: position(good, 'RuntimeFn'),
    }));
    const hover = await take(value => value.id === 'hover');
    assert.equal(hover.error, undefined, JSON.stringify(hover));
    const hoverText = hover.result.contents.value;
    if (expectChinese) {
      assert(cjk.test(hoverText), `${name} hover is not Chinese: ${hoverText}`);
      assert(!hoverText.startsWith('中文：'), hoverText);
    } else {
      assert(!cjk.test(hoverText), `${name} hover is not English: ${hoverText}`);
      assert.match(hoverText, /runtime function/i);
    }

    send(note('textDocument/didOpen', {
      textDocument: {uri: pathToFileURL(badPath).href, languageId: 'cangjie', version: 1, text: bad},
    }));
    const diagnostic = await take(value => value.method === 'textDocument/publishDiagnostics' &&
      value.params.uri === pathToFileURL(badPath).href);
    const message = diagnostic.params.diagnostics.find(item => item.severity === 1)?.message ?? '';
    assert(message, `${name} did not publish an error diagnostic`);
    if (expectChinese) {
      assert(cjk.test(message), `${name} diagnostic is not Chinese: ${message}`);
      assert(!message.startsWith('中文：'), message);
      assert(!/type mismatch|expected|invalid type/i.test(message), message);
    } else {
      assert(!cjk.test(message), `${name} diagnostic is not English: ${message}`);
      assert.match(message, /type|cannot|expected|return|undeclared|unknown/i);
    }
    await finish();
  } catch (error) {
    if (!ended) child.kill('SIGTERM');
    throw new Error(`${name}: ${error.message}\nstderr=${stderr}`);
  }
}

await runCase({name: 'zh-params', locale: 'zh-cn', expectChinese: true});
await runCase({name: 'en-params', locale: 'en-us', expectChinese: false});
await runCase({name: 'zh-env', locale: undefined, langEnv: 'zh_CN.UTF-8', expectChinese: true});
await runCase({name: 'cli-en-overrides-env', locale: undefined, langEnv: 'zh_CN.UTF-8', cliLang: 'en', expectChinese: false});
console.log('LSP_I18N_PASS');
