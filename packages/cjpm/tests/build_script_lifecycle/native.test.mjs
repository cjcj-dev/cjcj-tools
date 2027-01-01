import assert from 'node:assert/strict';
import { readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { command, project, put, read, script } from './support.mjs';

function tiny(t) {
  const p = project(t);
  for (const file of ['cjpm.toml', 'build.cj', 'tiny.c', 'src/main.cj']) {
    p.write(file, read(fileURLToPath(new URL('./tiny/' + file, import.meta.url))));
  }
  return p;
}

test('compile C, archive in OUT_DIR, link and call foreign func, then rebuild on C edit', t => {
  const p = tiny(t);
  p.build();
  const target = join(p.dir, 'target');
  const archives = readdirSync(target, { recursive: true }).filter(file => file.endsWith('/libtiny.a'));
  assert.equal(archives.length, 1, archives.join(', '));
  const ar = p.env.AR || 'ar';
  assert.match(command(p.dir, p.env, ar, ['t', join(target, archives[0])]).stdout, /^tiny\.o$/m);
  p.run('42');
  p.write('tiny.c', read(join(p.dir, 'tiny.c')).replace('n + 7', 'n + 108'));
  p.build();
  p.run('143');
  // Change just the Cangjie source. Relinking still needs the cached -L and -l.
  p.write('src/main.cj', read(join(p.dir, 'src/main.cj')).replace('answer(35)', 'answer(100)'));
  p.build();
  p.run('208');
});

for (const [kind, directive] of [
  ['', 'cjpm:link-lib=tiny'],
  ['dependency=', 'cjpm::rustc-link-lib=static=tiny'],
  ['all=', 'cjpm::link-lib=tiny'],
]) {
  test(`link-search=${kind}<path> and ${directive}`, t => {
    const p = tiny(t);
    p.write('build.cj', read(join(p.dir, 'build.cj'))
      .replace('link-search=native=', 'link-search=' + kind)
      .replace('cjpm::link-lib=static=tiny', directive));
    p.build();
    p.run('42');
  });
}

test('link-lib=dylib resolves a real shared library', t => {
  const p = tiny(t);
  const mac = process.platform === 'darwin';
  const lib = mac ? 'libtiny.dylib' : 'libtiny.so';
  const key = mac ? 'DYLD_LIBRARY_PATH' : 'LD_LIBRARY_PATH';
  command(p.dir, p.env, p.env.CC || 'cc',
    [mac ? '-dynamiclib' : '-shared', '-fPIC', 'tiny.c', '-o', join(p.root, lib)]);
  p.env[key] = [p.root, p.env[key]].filter(Boolean).join(':');
  p.env.LC_NATIVE = p.root;
  p.write('build.cj', script(`
    println("cjpm::link-search=native=" + getVariable("LC_NATIVE").getOrThrow())
    println("cjpm::link-lib=dylib=tiny")`));
  p.build();
  p.run('42');
});

if (process.platform === 'darwin') {
  test('framework search and library directives resolve a private framework', t => {
    const p = tiny(t);
    const binary = join(p.root, 'Tiny.framework/Tiny');
    put(binary, '');
    command(p.dir, p.env, p.env.CC || 'cc', ['-dynamiclib', 'tiny.c', '-o', binary]);
    p.env.LC_NATIVE = p.root;
    p.write('build.cj', script(`
      println("cjpm::link-search=framework=" + getVariable("LC_NATIVE").getOrThrow())
      println("cjpm::link-lib=framework=Tiny")`));
    p.build();
    p.run('42');
  });
}
