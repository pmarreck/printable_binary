# PrintableBinary in the browser and Node

Serve this repository's root with a static web server. Keep `index.html`,
`character_map.txt`, the top-level `printable_binary.js` entry point and the
`js/` module directory together under the same URL prefix. The browser fetches
the mapping once. File conversion takes place locally.

## Choosing a format

- **Bytewise** is the default: one glyph per source byte, no tag.
- **Textual v1** preserves ordinary Unicode, including CJK and spaces. Controls,
  syntax-sensitive punctuation, reserved glyphs and malformed bytes have
  reversible spellings. The tagged encoder rejects leading tag-shaped input
  unless you select “Allow literal leading tags”.
- **Untagged textual v1** uses the same payload without the header. Select it
  explicitly when decoding. An untagged value cannot reliably identify its mode.
- **Container** adds file metadata and CRC-32 checks to bytewise output.

Auto decoding recognizes either v1 mode tag, a container, or untagged bytewise
input. A malformed reserved header is an error. Recovery reports the number of
invalid events and bytes. Strict decoding prevents downloading recovered output.
File uploads preserve exact wire bytes, even if the preview contains replacement
characters. Editing the preview switches to its UTF-8 text instead.

The browser buffers entire results; available memory and engine string limits
apply. Only large bytewise inputs are read in slices. A textual character may
span multiple slices, so textual conversion operates on the entire input.

## JavaScript API

```js
import PrintableBinary from './printable_binary.js';

// In a browser, supply the shared map explicitly.
const response = await fetch('./character_map.txt');
if (!response.ok) throw new Error('Cannot load the character map');
const pb = new PrintableBinary({ map: PrintableBinary.parseMap(await response.text()) });

const source = new TextEncoder().encode('中文 ¶\n');
const tagged = pb.encode(source, { textual: true });
const decoded = pb.decodeStrict(tagged, { decodeAuto: true }); // Uint8Array
const payload = pb.encode(source, { textual: true, untagged: true });
const restored = pb.decodeStrict(payload, { textual: true, untagged: true });
```

Node can use `new PrintableBinary()` with the bundled map. Keep arbitrary bytes
in a `Uint8Array` or `ArrayBuffer`. For a JavaScript string, `encodeString`
checks for unpaired UTF-16 surrogates before encoding. The library treats
leading tags as literal source input unless passed `guard: true` with tagged
textual encoding. `PrintableBinary.textualTag` and `PrintableBinary.bytewiseTag`
are the canonical opener strings.

`decodeStrict` throws instead of returning partial data. `decodeReport` accepts
the same codec options and an optional third argument, a callback receiving
a borrowed byte span and zero-based input/output byte offsets and lengths.
It returns `{ bytes, summary }`. `decodeReportAsync` awaits each callback.
The convenience `decode` recovers without returning diagnostics. These methods
default to bytewise, whereas `decodeText` is the page's auto-routing operation
with optional `{ mode: 'auto' | 'bytewise' | 'textual' | 'payload', strict: true }`.

See [codec contracts](docs/CODEC_MODES.md) for the canonical language and
framing rules. The complete `./test` entry point runs the JS library and CLI
checks as well as the page controller with simulated DOM and file adapters.
These checks do not qualify rendering, clipboard access or browser-specific
memory limits.
