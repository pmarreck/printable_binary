import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {runInNewContext} from 'node:vm';
const read = file => readFileSync(file, 'utf8');
const md = read('README.md');
assert.ok(md.includes('Hi·ˮ⧷Ż¶'));
const page = read('README.html');
const converter=read('index.html');
assert.ok(converter.includes('<script id="elm">') && converter.includes('Elm.Files.init'));
assert.ok(converter.includes('id="frontmatter"') && converter.includes('id="fallback"'));
assert.ok(converter===read(process.argv[4].replace(/README\.html$/, 'index.html')), 'index.html is stale: rebuild .#guide');
const generated = read(process.argv[4]);
assert.ok(generated.includes('Hi·ˮ⧷Ż¶') && generated.includes('id="frontmatter"'));
assert.ok(page.includes('Elm.Lab.init') && page.includes('id="elm"'));
for (const html of [page, converter]) {
  assert.ok(html.includes('https://usgraphics.com/products/berkeley-mono'));
}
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
for (const value of ['a:b!','9:☃?']) {
  const input=Buffer.from(value), args=['-P',':'];
  const actual=cli(args,input);
  assert.equal(actual.status,0);
  assert.deepEqual(Buffer.from(actual.stdout),native(args,input));
}
assert.notEqual(cli(['--not-a-real-option'],fixture).status,0);
console.log('PASS: guide WASI host, CLI oracle, strict failures and profiles');

// Exercise the pinned paint pass with deterministic focus events. The browser
// suite separately samples the canvas and checks the glyph at the edit point.
const adapter=read(process.argv[4].replace(/README\.html$/, 'ghostty.mjs')).replace(/^export /gm,'');
assert.ok(page.includes(adapter));
const host=new EventTarget(), win=new EventTarget(), doc=new EventTarget(), reduced=new EventTarget();
let focused=true, active=true, now=0, alpha;
host.contains=()=>focused;
doc.hasFocus=()=>active;
doc.createElement=()=>({getContext:()=>({resetTransform(){},clearRect(){},setTransform(){}})});
const cursorPass=runInNewContext(adapter+'\ncursorPass',{window:win,document:doc,matchMedia:()=>reduced});
const renderer={
  render(){},renderCursor(){},getMetrics(){},renderCellText(){},setCursorBlink(flag){assert.equal(flag,false)},
  metrics:{width:9,height:18},devicePixelRatio:1,isInSelection:()=>false,
  currentBuffer:{getLine:()=>[{codepoint:32},{codepoint:32}]},
  ctx:{save(){},restore(){},drawImage(){alpha=this.globalAlpha}}
};
const controller=new AbortController();
const release=cursorPass({renderer,options:{}},host,true,()=>now,controller.signal);
function paint(time,x=0){
  now=time;
  alpha=0;
  renderer.renderCursor(x,0);
  return alpha;
}
assert.deepEqual([0,250,500,750,1000].map(t=>paint(t)),[1,.5,0,.5,1]);
for (const [target,off,on,change] of [
  [host,'focusout','focusin',value=>{focused=value}],
  [win,'blur','focus',value=>{active=value}],
  [doc,'visibilitychange','visibilitychange',value=>{doc.hidden=!value}],
  [reduced,'change','change',value=>{reduced.matches=!value}]
]){
  assert.equal(paint(now+500),0);
  change(false);
  target.dispatchEvent(new Event(off));
  assert.equal(paint(now),1);
  change(true);
  target.dispatchEvent(new Event(on));
  assert.equal(paint(now),1);
}
assert.equal(paint(now+500),0);
assert.equal(paint(now,1),1);
controller.abort();
release();
console.log('PASS: shipped cursor pass, movement, visibility, focus and reduced motion');
