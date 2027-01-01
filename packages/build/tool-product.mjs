import fs from 'node:fs';
import path from 'node:path';
import {createHash} from 'node:crypto';

function digest(file) {
  return createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

// Install may run without the build flags, or after another target used dist.
export function toolProduct(dist, tool, resources = []) {
  const record = path.join(dist, 'product.json');
  const files = binary => [binary, ...resources];
  return {
    invalidate() { fs.rmSync(record, {force:true}); },
    publish(target, profile, binary) {
      const hashes = Object.fromEntries(files(binary).map(name => [name, digest(path.join(dist,name))]));
      fs.writeFileSync(record, JSON.stringify({target, profile, binary, hashes}));
    },
    read(requested) {
      const {target, binary, hashes} = JSON.parse(fs.readFileSync(record,'utf8'));
      if ((requested && requested !== target) || ![tool, tool+'.exe'].includes(binary)) {
        throw Error(`Unexpected ${tool} product for ${target}`);
      }
      for (const name of files(binary)) {
        if (digest(path.join(dist,name)) !== hashes[name]) throw Error(`Changed build product: ${name}`);
      }
      return files(binary);
    }
  };
}
