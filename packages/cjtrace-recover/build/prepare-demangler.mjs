#!/usr/bin/env zx
// The compiler owns the grammar. Compile its actual sources rather than a
// vendored fork. MangleBase holds what the demangler shares with the mangler.
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const [input, output] = process.argv.slice(process.argv.findIndex(arg => path.resolve(arg) === fileURLToPath(import.meta.url)) + 1);
if (!input || !output) throw Error('usage: prepare-demangler.mjs <packages/mangle/src> <output>');
await fs.mkdir(output, {recursive: true});
for (const name of ['CangjieDemangle', 'DeCompression', 'Demangler', 'DemangleUtils', 'MangleBase']) {
  await fs.copyFile(path.join(input, name + '.cj'), path.join(output, name + '.cj'));
}
