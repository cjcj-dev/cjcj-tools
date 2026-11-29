import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';

const [bin, work] = process.argv.slice(2);
const src = path.join(work, 'src');
fs.mkdirSync(src, {recursive:true});
const api = path.join(src,'api.cj');
fs.writeFileSync(api, `package sample
public class Box {
    public func ordinary(): Int64 { 1 }
    public func receiver(this @ local?): Int64 { 2 }
    public func bodyOnly(): Int64 {
        func inner(arg: Box @ local?): Unit {}
        return 3
    }
}
public func overload(arg: Int64): Unit {}
public func overload(arg: Box @ local?): Unit {}
public func localArg(arg: Box @ local?): Unit {}
public type Callback = (Box @ local?) -> Unit
`);
const output = path.join(work,'api.cj.d');
function run(args) {
  const result = spawnSync(bin, args, {encoding:'utf8'});
  console.log(JSON.stringify({args,rc:result.status,stdout:result.stdout,stderr:result.stderr}));
  return result.status;
}
assert.equal(run(['-i',api,'-o',output]),1,'default frontend rejects local syntax');
for (const [input, args, target] of [[api,[],output],[src,['-p'],path.join(work,'sample.cj.d')]]) {
  assert.equal(run(['--enable-local-mode','-i',input,'-o',args.length ? work : output,...args]),0);
  const emitted = fs.readFileSync(target,'utf8');
  assert.match(emitted,/func ordinary/);
  assert.match(emitted,/func bodyOnly/);
  assert.match(emitted,/func overload\(arg: Int64\)/);
  assert.equal((emitted.match(/func overload/g)||[]).length,1);
  assert.doesNotMatch(emitted,/Callback/);
  assert.doesNotMatch(emitted,/func (receiver|localArg)/,'local signatures must be omitted');
}

const help=spawnSync(bin,['-h'],{encoding:'utf8'});
assert.equal(help.status,0);
assert.match(help.stdout,/--enable-local-mode.*omit local-only signatures/);
