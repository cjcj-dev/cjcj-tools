import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';

const [binary, work] = process.argv.slice(2);
fs.mkdirSync(work, {recursive:true});
const root = fs.mkdtempSync(path.join(work, 'format-'));
const file = name => path.join(root, name);
const read = name => fs.readFileSync(file(name), 'utf8');
const write = (name, value) => fs.writeFileSync(file(name), value);
let checks = 0;
function run(status, ...args) {
    const p = spawnSync(binary, args, {cwd:root, encoding:'utf8', timeout:15000});
    assert.equal(p.status, status, [args, p.stdout, p.stderr, p.error].join('\n'));
    checks++;
}
write('width.toml', 'linelimitLength = 48\n');
function layout(input, verify) {
    write('input.cj', input);
    run(0, '-f', 'input.cj', '-c', 'width.toml');
    const output = read('input.cj');
    verify(output);
    run(0, '-f', 'input.cj', '-c', 'width.toml');
    assert.equal(read('input.cj'), output);
}
for (const order of [['set(v){println(v)}','get(){return 1}'], ['get(){return 1}','set(v){println(v)}']]) {
    layout('class A{mut prop value:Int64{\n// first\n'+order[0]+'\n// second\n'+order[1]+'\n}}', text => {
        for (const [i, comment] of ['first','second'].entries()) {
            assert(text.includes('// '+comment+'\n        '+order[i].split('{')[0]+' {'), text);
        }
    });
}
layout('@When[os == "Linux"] let value=1234567890\n@When[os == "Linux"] let (first,second)=(1,2)', text => {
    assert.match(text, /\]\nlet value = 1234567890\n/);
    assert.match(text, /\]\nlet\s*\(first, second\) = \(1, 2\)/);
});
layout('main(){println("${let x=1;x+1} ${if(true){let y=3;y}else{2}}")}', text => {
    assert(text.includes('"${let x = 1; x + 1} ${if (true) { let y = 3; y } else { 2 }}"'), text);
});
layout('func f() {\n    let x = // explanation\n        1\n    let y=2\n    let z = /* block */\n        3\n    let w = /* inline */ 4\n}\n', text => {
    assert(text.includes('let x = // explanation\n        1\n'), text);
    assert(text.includes('    let y = 2\n'), text);
    assert(text.includes('let z = /* block */\n        3\n'), text);
    assert(text.includes('    let w = /* inline */ 4\n'), text);
});
layout('import std.collection.{ArrayList,HashMap,HashSet,LinkedList}\nfunc use(firstArgument:Int64,secondArgument:Int64){show(firstArgument,secondArgument,firstArgument);empty()}', text => {
    assert.match(text, /use\(firstArgument: Int64,\n +secondArgument/);
    assert.match(text, /show\(firstArgument, secondArgument,\n +firstArgument/);
    assert.match(text, /HashMap,\n +HashSet/);
    assert.match(text, /empty\(\)/);
    assert.doesNotMatch(text, /[({]\n\s*\n/);
});

const directive = '@Test\nfunc withDirective(): Unit { sleep(Duration.second) } // cjlint-ignore !G.TST.02\n';
layout(directive, text => assert.match(text, /sleep\(Duration.second\).*\/\/ cjlint-ignore !G\.TST\.02/));

write('width.toml', 'linelimitLength = 16\nindentWidth = 4\n');
layout('enum E { A | B | C | ... }', text => assert.match(text, /A \| B \| C\n    \| \.\.\./));
layout('func f(a:Int64,) {}', text => assert.match(text, /a: Int64,/));
write('width.toml', 'linelimitLength = 60\nallowMultiLineMethodChain = true\nmultipleLineMethodChainLevel = 2\n');
for (const name of ['Red', 'Red(Int64)']) {
    layout(`enum Color { Blue | @Deprecated["use Blue"] ${name} | Green }`, text => {
        assert(text.includes(`Blue | @Deprecated["use Blue"] ${name} | Green`), text);
    });
}
layout('func f(){a.f().g(/* c */ 1) { x => x }}', text => {
    assert(text.includes('        .g(/* c */ 1) {\n            x => x\n        }'), text);
});
layout('func f(){try { a.f() } catch (_: Exception) { a.f() }.g().h()}', text => {
    assert.equal(text.match(/a\.f\(\)/g)?.length, 2);
    assert(text.includes('        .g()\n        .h()'), text);
});
write('width.toml', 'linelimitLength = 16\nindentWidth = 4\n');
layout('main() {\n    f(x, abcdefgh)\n}\n', text => {
    assert.equal(text, 'main() {\n    f(x,\n        abcdefgh\n    )\n}\n');
});
const vertical = 'main() {\n    f(\n        x,\n        abcdefgh\n    )\n}\n';
layout(vertical, text => assert.equal(text, vertical));

const raw = 'main(){println(1)}';
write('in.cj', raw);
run(0, '-o', 'out.cj.backup', '-f', 'in.cj');
assert.match(read('out.cj.backup.cj'), /main\(\) \{/);
run(1, '-f', 'in.cj', '-o', 'missing/out');
run(1, '-f', 'in.cj', '-o', './in');
fs.linkSync(file('in.cj'), file('alias.cj'));
run(1, '-f', 'in.cj', '-o', 'alias');
assert.equal(read('in.cj'), raw);
fs.mkdirSync(file('tree/sub'), {recursive:true});
write('tree/sub/input.cj', raw);
if (process.platform !== 'win32') {
    fs.symlinkSync(file('in.cj'), file('tree/link.cj'));
    fs.symlinkSync(file('tree'), file('tree/sub/cycle'));
    assert.equal(spawnSync('mkfifo', [file('tree/pipe.cj')]).status, 0);
    fs.symlinkSync(file('tree'), file('alias-dir'));
    run(1, '-d', 'alias-dir');
    run(1, '-d', 'tree', '-o', 'alias-dir/out');
}
run(0, '-d', 'tree', '-o', 'out');
assert.deepEqual(fs.readdirSync(file('out')), ['sub']);
assert.match(read('out/sub/input.cj'), /main\(\) \{/);
fs.unlinkSync(file('out/sub/input.cj'));
fs.linkSync(file('in.cj'), file('out/sub/input.cj'));
run(1, '-d', 'tree', '-o', 'out');
if (process.platform !== 'win32') {
    fs.unlinkSync(file('out/sub/input.cj'));
    fs.symlinkSync(file('in.cj'), file('out/sub/input.cj'));
    run(1, '-d', 'tree', '-o', 'out');
}
fs.linkSync(file('in.cj'), file('tree/shared.cj'));
run(1, '-d', 'tree');
assert.equal(read('in.cj'), raw);
fs.unlinkSync(file('tree/shared.cj'));
write('tree/early.cj', raw);
fs.mkdirSync(file('tree/'+'d/'.repeat(129)), {recursive:true});
run(1, '-d', 'tree');
assert.equal(read('tree/early.cj'), raw);

// Large-file linear rendering check (regression from quadratic suffix copying).
const largeLines = [];
for (let i = 0; i < 1500; i++) {
    largeLines.push(`func f${i}(a: Int64, b: Int64): Int64 {`);
    largeLines.push(`    let x = a + b + ${i}`);
    largeLines.push(`    return x`);
    largeLines.push(`}`);
}
write('large.cj', largeLines.join('\n') + '\n');
const t0 = performance.now();
run(0, '-f', 'large.cj');
const elapsedMs = performance.now() - t0;
const formattedLarge = read('large.cj');
assert(formattedLarge.includes('func f1499(a: Int64, b: Int64): Int64 {'));
assert(elapsedMs < 10000, `Expected linear formatting on 6000-line file, took ${elapsedMs.toFixed(1)} ms`);
run(0, '-f', 'large.cj');
assert.equal(read('large.cj'), formattedLarge);
console.log('Layout and file handling checks passed', checks, `large6000=${elapsedMs.toFixed(1)}ms`);
