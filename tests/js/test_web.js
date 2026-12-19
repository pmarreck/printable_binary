// Exercise the actual page controller with its DOM, files and scheduler
// injected. This checks data flow and controls, not browser rendering.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const page = readFileSync(new URL('../../index.html', import.meta.url), 'utf8');
const [, script] = page.match(/<script type="module">([\s\S]+?)<\/script>/);
const [, entry] = script.match(/import PrintableBinary from '([^']+)';/);
const root = new URL('../../', import.meta.url);
const { default: PrintableBinary } = await import(new URL(entry, root));
const fakeElement = () => ({
  style: {}, classList: { add() {}, remove() {}, toggle() {} },
  addEventListener(name, callback) { this[name] = callback; },
  value: '', checked: false,
});
const elements = Object.fromEntries(Array.from(page.matchAll(/\bid="([^"]+)"/g), m => [m[1], fakeElement()]));
const formats = Object.fromEntries(Array.from(page.matchAll(/name="encfmt" value="([^"]+)"/g),
  m => [m[1], { ...fakeElement(), value: m[1] }]));
let format = formats.text;
const document = {
  getElementById(id) { assert(id in elements); return elements[id]; },
  querySelectorAll(selector) { assert.equal(selector, 'input[name="encfmt"]'); return Object.values(formats); },
  querySelector(selector) { assert.equal(selector, 'input[name="encfmt"]:checked'); return format; },
  addEventListener() {},
};
const errors = [];
await runInNewContext(script.replace(/import PrintableBinary from '[^']+';/, ''), {
  document, PrintableBinary, TextEncoder, TextDecoder, Uint8Array, performance: { now() { return 0; } },
  console: { error(error) { errors.push(error.message); } }, setTimeout() {},
  fetch: async path => ({ ok: true, text: async () => readFileSync(new URL(path, root), 'utf8') }),
});
const file = data => ({ name: 'test', size: data.length, arrayBuffer: async () => data.buffer });
const bytes = s => new TextEncoder().encode(s);
const select = async name => { format = formats[name]; await format.change(); };
const choose = (control, data) => control.change({target:{files:[file(data)]}});
const tag = '\uf000ρΤ1_';
const { fileInput, decodeFileInput, encOutput, decodeMode, strictDecode, decDownloadBtn } = elements;
decodeMode.value = 'auto';
await choose(fileInput, bytes('中 ¶\n'));
assert.equal(encOutput.value, 'ťȋĥ␣ĺİ¶');
await select('textual');
assert.equal(encOutput.value, tag + '中 ¶¶');
await choose(decodeFileInput, bytes(encOutput.value));
assert.deepEqual(decDownloadBtn.payload.bytes, bytes('中 ¶\n'));
await select('payload');
assert.equal(encOutput.value, '中 ¶¶');
decodeMode.value = 'payload';
await choose(decodeFileInput, bytes('  中文  '));
assert.deepEqual(decDownloadBtn.payload.bytes, bytes('  中文  '));
await choose(decodeFileInput, Uint8Array.of(255, 13, 10));
assert.deepEqual(decDownloadBtn.payload.bytes, Uint8Array.of(255, 13, 10));
assert.match(elements.decStats.textContent, /Recovered 1 invalid events \(3 bytes\)/);
strictDecode.checked = true;
strictDecode.change();
assert(decDownloadBtn.disabled && !decDownloadBtn.payload);
assert.match(errors.pop(), /Invalid encoded input/);
decodeMode.value = 'auto';
await choose(decodeFileInput, bytes('\uf000ρΒ_·¶'));
assert.deepEqual(decDownloadBtn.payload.bytes, Uint8Array.of(0, 10));
await select('textual');
await choose(fileInput, bytes(tag));
assert(elements.encDownloadBtn.disabled && !elements.encDownloadBtn.payload);
assert.match(errors.pop(), /leading tags/);
elements.rawInput.checked = true;
await elements.rawInput.change();
assert.equal(encOutput.value, tag + '\uf000' + tag);
await select('payload');
const { encodePreserve, decodePreserve } = elements;
encodePreserve.value = '"';
await choose(fileInput, bytes('"ˮ'));
assert.equal(encOutput.value, '"ˮ');
decodeMode.value = 'payload';
decodePreserve.value = '"';
await choose(decodeFileInput, bytes(encOutput.value));
assert.deepEqual(decDownloadBtn.payload.bytes, bytes('"ˮ'));
decodePreserve.value = '';
decodePreserve.input();
assert(decDownloadBtn.disabled && !decDownloadBtn.payload);
assert.match(errors.pop(), /Invalid encoded input/);
await select('textual');
assert(elements.encDownloadBtn.disabled && !elements.encDownloadBtn.payload);
assert.match(errors.pop(), /preserve/);
await select('text');
assert.equal(encOutput.value[0], '"');
assert.deepEqual(errors, []);
console.log('PASS: web controls, tag guard, original file bytes and strict download suppression');
