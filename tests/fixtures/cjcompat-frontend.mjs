import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

// Only the files inspected before cjcompat invokes the compiler are needed.
export function createFrontend(source, libs) {
  function write(file, contents = '') {
    fs.mkdirSync(path.dirname(file), {recursive: true});
    fs.writeFileSync(file, contents);
  }
  write(path.join(source, 'schema/CjoFormat.fbs'), 'struct CjoVersion { major:uint; }\n');
  write(path.join(source, 'packages/ast/src/DeclNodes.cj'), 'class FuncBody { var hasSerializedBody = false }\n');
  for (const name of ['ast', 'basic', 'frontend', 'mangle', 'modules', 'sema', 'utils']) {
    write(path.join(libs, name + '@cjcj', name + '@cjcj.cjo'));
  }
  const git = (...args) => execFileSync('git', args, {cwd: source, encoding: 'utf8'}).trim();
  git('init', '-q', '-b', 'fixture');
  git('add', 'schema', 'packages');
  git('-c', 'user.name=fixture', '-c', 'user.email=fixture@localhost', 'commit', '-qm', 'frontend fixture');
  return git('rev-parse', 'HEAD');
}
