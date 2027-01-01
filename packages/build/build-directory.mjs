import fs from 'node:fs';
import path from 'node:path';

function contains(parent, child) {
  const rel = path.relative(parent, child);
  return rel !== '..' && !rel.startsWith('..'+path.sep) && !path.isAbsolute(rel);
}

// Only claim empty directories. Bind the marker to one tool and checkout.
export function prepareBuildDirectory(source, build, {clean, inputs = []} = {}) {
  const repo = path.resolve(source, '../..');
  const marker = path.join(build, '.cjcj-tool-build');
  const owner = JSON.stringify({source});
  function reject(reason) {
    throw Error(`Unsafe build directory ${build}: ${reason}`);
  }
  if (contains(build, repo) || (contains(repo, build) &&
      !contains(path.join(repo,'target'), build) && !contains(path.join(source,'target'), build))) {
    reject('overlaps source tree');
  }
  for (const input of inputs) {
    const dir = fs.existsSync(input) ? fs.realpathSync(input) : path.resolve(input);
    if (contains(dir,build) || contains(build,dir)) reject(`overlaps input: ${dir}`);
  }
  for (let dir = build; dir !== path.dirname(dir); dir = path.dirname(dir)) {
    const stat = fs.lstatSync(dir, {throwIfNoEntry:false});
    if (stat && !stat.isDirectory()) reject(`not a real directory: ${dir}`);
  }
  if (clean && !fs.existsSync(build)) return;
  fs.mkdirSync(build, {recursive:true});
  if (fs.readdirSync(build).length === 0) {
    if (!clean) fs.writeFileSync(marker, owner, {flag:'wx'});
  } else {
    if (!fs.lstatSync(marker, {throwIfNoEntry:false})?.isFile() || fs.readFileSync(marker,'utf8') !== owner) {
      reject('missing or invalid ownership marker');
    }
    // A link inside an otherwise owned mirror could redirect a copy or prune.
    for (const entry of fs.readdirSync(build, {recursive:true, withFileTypes:true})) {
      if (entry.isSymbolicLink()) reject(`symbolic link: ${entry.name}`);
    }
  }
  if (clean) {
    for (const name of clean) fs.rmSync(path.join(build,name), {recursive:true,force:true});
    fs.rmSync(marker, {force:true});
    if (!fs.readdirSync(build).length) fs.rmdirSync(build);
  }
}
