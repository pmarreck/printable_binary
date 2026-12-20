import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {runInNewContext} from 'node:vm';
const read = file => readFileSync(file, 'utf8');
const md = read('README.md');
assert.ok(md.includes('Hi·ˮ⧷Ż¶'));
const page = read('README.html');
const generated = read(process.argv[4]);
assert.ok(generated.includes('Hi·ˮ⧷Ż¶') && generated.includes('id="frontmatter"'));
assert.ok(page === generated, 'README.html is stale: rebuild .#guide');
const fixture = Buffer.from('486900225cff0a', 'hex');
const expected = 'Hi·ˮ⧷Ż¶';
assert.ok(md.split('## Overview')[0].includes(expected), 'README opens with reproducible wire bytes');
const {runCli} = await import('./wasi.mjs');
const wasm = new WebAssembly.Module(readFileSync(process.argv[2]));
const cli = (args, input) => runCli(wasm, ['printable-binary', ...args], input);
const native = (args, input) => {
  const r = spawnSync(process.argv[3],args,{input,env:{...process.env,PRINTABLE_BINARY_MUTE_STATS:'1'}});
  assert.ifError(r.error);
  assert.equal(r.status,0,r.stderr.toString());
  assert.equal(r.stderr.toString(),'');
  return r.stdout;
};
const known = cli([], fixture);
assert.equal(known.status, 0);
assert.equal(Buffer.from(known.stdout).toString(), expected);
assert.equal(native([],fixture).toString(), expected);
for (const args of [[], ['--textual'], ['--textual','--untagged','-P',':/\\'], ['-P','"']]) {
  const input = Buffer.concat([fixture, Buffer.from('中:꞉\\'), Buffer.from(Array.from({length:256},(_,i)=>i))]);
  const coded = cli(args,input);
  assert.equal(coded.status,0);
  assert.deepEqual(Buffer.from(coded.stdout),native(args,input));
  const decoded = cli(['-d','--strict',...args],coded.stdout);
  assert.equal(decoded.status,0);
  assert.deepEqual(Buffer.from(decoded.stdout),input);
}
assert.notEqual(cli(['-d','--strict'],Uint8Array.of(255)).status,0);
assert.notEqual(cli(['-d','--strict','-P',':'],Buffer.from('꞉')).status,0);
assert.notEqual(cli(['--textual','-P',':'],fixture).status,0);
assert.equal(cli([],new Uint8Array()).stdout.length,0);
console.log('PASS: guide WASI host, CLI oracle, strict failures and profiles');

// Exercise the shipped prompt with focus changes, without a browser or real timers.
const host=new EventTarget(), win=new EventTarget();
let focused=true, active=true, options;
host.parentElement={};
host.matches=selector=>selector===':focus-within' && focused;
const mount=runInNewContext(read('guide/controls.js')+'\nmountPrompt', {
  window:win, document:{hasFocus:()=>active},
  ResizeObserver:class {observe(){}},
  GhosttyWeb:{init:async()=>{},Terminal:class {
    constructor(config){ options=this.options=config; }
    open(){} resize(){} onData(){}
  }}
});
await mount(host,()=>{});
assert.equal(options.cursorBlink,true,'focused prompt should blink after open');
focused=false;
host.dispatchEvent(new Event('focusout'));
assert.equal(options.cursorBlink,false);
focused=true;
host.dispatchEvent(new Event('focusin'));
assert.equal(options.cursorBlink,true);
active=false;
win.dispatchEvent(new Event('blur'));
assert.equal(options.cursorBlink,false);
active=true;
win.dispatchEvent(new Event('focus'));
assert.equal(options.cursorBlink,true);
console.log('PASS: terminal cursor follows prompt and window focus');
