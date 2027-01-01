// Runs the real postinstall script in a temporary directory. https.get is replaced, so no request leaves the machine.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

const script = path.resolve(import.meta.dirname, '../src/dtsparser/download-binary.js');
const preload = `
const fs = require('node:fs'), https = require('node:https'), {PassThrough} = require('node:stream');
Object.defineProperty(process, 'platform', {value: 'linux'});
const replies = JSON.parse(process.env.FIXTURE_REPLIES);
https.get = (url, options, callback) => {
  fs.appendFileSync(process.env.FIXTURE_REQUESTS, url + '\\n');
  const reply = replies[url] ?? {status: 404};
  const response = Object.assign(new PassThrough(), {statusCode: reply.status, headers: {location: reply.location}});
  response.end(reply.body);
  process.nextTick(callback, response);
  return response;
};`;
const github = 'https://github.com/cjbind/cjbind/releases/download/v9.9.9/cjbind-linux';
const assets = 'https://release-assets.githubusercontent.com/cjbind-linux';
const binary = 'custom cjbind';
const custom = {
  releaseTag: 'v9.9.9',
  binaryUrls: {linux: github},
  binarySha256: {linux: createHash('sha256').update(binary).digest('hex')},
  allowedDownloadHosts: ['github.com', 'release-assets.githubusercontent.com'],
  unsupportedMessage: null,
};

function download(t, {config, replies = {}}) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'download-binary-'));
  t.after(() => fs.rmSync(work, {recursive: true, force: true}));
  const at = name => path.join(work, name);
  fs.mkdirSync(at('dtsparser'));
  fs.copyFileSync(script, at('dtsparser/download-binary.js'));
  fs.writeFileSync(at('preload.cjs'), preload);
  fs.writeFileSync(at('requests'), '');
  if (config !== undefined) fs.writeFileSync(at('dtsparser/cjbind.json'), typeof config === 'string' ? config : JSON.stringify(config));
  const env = {...process.env, FIXTURE_REPLIES: JSON.stringify(replies), FIXTURE_REQUESTS: at('requests')};
  delete env.HTTP_PROXY;
  delete env.HTTPS_PROXY;
  const p = spawnSync(process.execPath, ['--require', at('preload.cjs'), at('dtsparser/download-binary.js')], {env, encoding: 'utf8'});
  assert.ifError(p.error);
  return {...p, modules: at('dtsparser/node_modules'), cjbind: at('dtsparser/node_modules/.bin/cjbind'),
    requests: fs.readFileSync(at('requests'), 'utf8').split('\n').filter(Boolean)};
}

test('without cjbind.json the built-in release, hosts and checksum apply', t => {
  const url = 'https://gitcode.com/Cangjie-TPC/cjbind/releases/download/v0.4.0/cjbind-linux-x64-static';
  const cdn = 'https://file-cdn.gitcode.com/cjbind-linux-x64-static';
  const p = download(t, {replies: {[url]: {status: 302, location: cdn}, [cdn]: {status: 200, body: 'not the release'}}});
  assert.match(p.stdout, /download v0\.4\.0 binary \(linux\)/);
  assert.deepEqual(p.requests, [url, cdn]);
  assert.match(p.stderr, /sha256 mismatch \(expected ff31f0e6dcda80af1f92a78977cb28bd429ad56314fe2a6f8d904766e2c1a0f7,/);
  assert.equal(p.status, 1);
  assert.ok(!fs.existsSync(p.cjbind));
});

test('cjbind.json selects the release, URL, checksum and hosts', t => {
  const p = download(t, {config: custom, replies: {[github]: {status: 302, location: assets}, [assets]: {status: 200, body: binary}}});
  assert.equal(p.status, 0, p.stderr);
  assert.match(p.stdout, /download v9\.9\.9 binary \(linux\)/);
  assert.deepEqual(p.requests, [github, assets]);
  assert.equal(fs.readFileSync(p.cjbind, 'utf8'), binary);
  if (process.platform !== 'win32') assert.equal(fs.statSync(p.cjbind).mode & 0o777, 0o755);
});

test('cjbind.json hosts replace the built-in hosts', t => {
  const p = download(t, {config: custom, replies: {[github]: {status: 302, location: 'https://gitcode.com/cjbind'}}});
  assert.equal(p.status, 1);
  assert.match(p.stderr, /disallowed redirect URL https:\/\/gitcode\.com\/cjbind/);
  assert.deepEqual(p.requests, [github]);
});

test('unsupportedMessage warns and succeeds without downloading', t => {
  const unsupportedMessage = 'No Intel Mac cjbind release.';
  for (const config of [{unsupportedMessage}, {...custom, unsupportedMessage}]) {
    const p = download(t, {config});
    assert.equal(p.status, 0, p.stderr);
    assert.equal(p.stderr, unsupportedMessage + '\n');
    assert.equal(p.stdout, '');
    assert.deepEqual(p.requests, []);
    assert.ok(!fs.existsSync(p.modules));
  }
});

test('an invalid cjbind.json fails instead of using the built-in release', t => {
  const {binarySha256, ...incomplete} = custom;
  for (const [config, message] of [['{', /SyntaxError/], [incomplete, /missing binarySha256/],
    [{...custom, allowedDownloadHosts: 'github.com'}, /allowedDownloadHosts must be an array/]]) {
    const p = download(t, {config});
    assert.notEqual(p.status, 0);
    assert.match(p.stderr, message);
    assert.deepEqual(p.requests, []);
  }
});
