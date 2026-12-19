import { encodeTextual, bounds, recoverUnit, textualTag, bytewiseTag, hasLeadingTag } from './textual.js';
import { validatePreserve } from './profile.js';

/**
 * PrintableBinary JavaScript Implementation
 * Encodes arbitrary binary data into human-readable UTF-8 strings and decodes them back
 *
 * This is a browser and Deno compatible implementation of the PrintableBinary algorithm.
 * It can be used as an ES module or included directly in HTML.
 */

const isNodeEnv = typeof process !== 'undefined' && !!process.versions?.node;
const isDenoEnv = typeof Deno !== 'undefined' && typeof Deno.readTextFileSync === 'function';

// A TextEncoder is stateless; share one instead of allocating per character.
const sharedTextEncoder = new TextEncoder();

// TextEncoder otherwise replaces lone UTF-16 surrogates with U+FFFD, losing data.
function encodeUtf8String(text) {
  for (let i = 0; i < text.length; i++) {
    const unit = text.charCodeAt(i);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      const next = text.charCodeAt(++i);
      if (!(next >= 0xdc00 && next <= 0xdfff)) throw new Error('Unpaired UTF-16 surrogate in input');
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      throw new Error('Unpaired UTF-16 surrogate in input');
    }
  }
  return sharedTextEncoder.encode(text);
}

const CONTROL_NAMES = [
  'NUL','SOH','STX','ETX','EOT','ENQ','ACK','BEL',
  'BS','TAB','LF','VT','FF','CR','SO','SI',
  'DLE','DC1','DC2','DC3','DC4','NAK','SYN','ETB',
  'CAN','EM','SUB','ESC','FS','GS','RS','US'
];

function asciiName(byte) {
  if (byte <= 0x1F) {
    return CONTROL_NAMES[byte];
  }
  if (byte === 0x20) {
    return 'SPACE';
  }
  if (byte === 0x7F) {
    return 'DEL';
  }
  if (byte >= 0x21 && byte <= 0x7E) {
    const ch = String.fromCharCode(byte);
    const sanitized = ch === '\\' || ch === "'" ? '\\' + ch : ch;
    return `'${sanitized}'`;
  }
  return `0x${byte.toString(16).toUpperCase().padStart(2, '0')}`;
}

function parseCharacterMap(text) {
  if (typeof text !== 'string') {
    throw new Error('Character map must be provided as text');
  }
  // Filter blank and full-line `#` comments; glyph = first whitespace-delimited
  // token (so `<glyph> # comment` trailing comments are ignored). `#` is never
  // a glyph (byte 0x23 -> music sharp), so this is unambiguous.
  const glyphs = [];
  for (let line of text.split('\n')) {
    if (line.endsWith('\r')) line = line.slice(0, -1);
    if (line.length === 0 || line.startsWith('##')) continue; // `##` = comment
    glyphs.push(line.split(/[ \t]/)[0]);
  }
  if (glyphs.length !== 256) {
    throw new Error(`Character map requires 256 glyph lines, found ${glyphs.length}`);
  }
  return glyphs;
}

function warnSpacesAfterNewline(str) {
  if (/[\n\r] {2,}/.test(str)) {
    console.warn('Warning: spaces after newline are treated as data in --spaces mode');
  }
}

let defaultCharacterMap = null;
if (isNodeEnv) {
  const { readFileSync } = await import('node:fs');
  const { fileURLToPath } = await import('node:url');
  const { dirname, join } = await import('node:path');

  const moduleDir = dirname(fileURLToPath(import.meta.url));
  const candidates = [];
  if (process.env.PRINTABLE_BINARY_MAP) {
    candidates.push(process.env.PRINTABLE_BINARY_MAP);
  }
  candidates.push(join(moduleDir, 'character_map.txt'));
  candidates.push(join(moduleDir, '..', 'character_map.txt'));
  candidates.push(join(moduleDir, '..', 'bin', 'character_map.txt'));
  candidates.push(join(moduleDir, '..', 'docs', 'character_map.txt'));
  candidates.push(join(process.cwd(), 'character_map.txt'));

  let lastError;
  for (const candidate of candidates) {
    try {
      const text = readFileSync(candidate, 'utf8');
      defaultCharacterMap = parseCharacterMap(text);
      break;
    } catch (err) {
      lastError = err;
    }
  }

  if (!defaultCharacterMap) {
    throw new Error(`PrintableBinary: Unable to load character_map.txt. Set PRINTABLE_BINARY_MAP or place the map alongside printable_binary.js. Last error: ${lastError?.message ?? 'none'}`);
  }
} else if (isDenoEnv) {
  const moduleDir = new URL('./', import.meta.url);
  const candidates = [];
  if (Deno.env?.get('PRINTABLE_BINARY_MAP')) {
    candidates.push(Deno.env.get('PRINTABLE_BINARY_MAP'));
  }
  candidates.push(new URL('character_map.txt', moduleDir).pathname);
  candidates.push(new URL('../character_map.txt', moduleDir).pathname);
  candidates.push(new URL('../bin/character_map.txt', moduleDir).pathname);
  candidates.push(new URL('../docs/character_map.txt', moduleDir).pathname);
  candidates.push(`${Deno.cwd()}/character_map.txt`);

  let lastError;
  for (const candidate of candidates) {
    try {
      const text = Deno.readTextFileSync(candidate);
      defaultCharacterMap = parseCharacterMap(text);
      break;
    } catch (err) {
      lastError = err;
    }
  }

  if (!defaultCharacterMap) {
    throw new Error(`PrintableBinary: Unable to load character_map.txt. Set PRINTABLE_BINARY_MAP or place the map alongside printable_binary.js. Last error: ${lastError?.message ?? 'none'}`);
  }
}

export class Codec {
  static textualTag = textualTag;
  static bytewiseTag = bytewiseTag;
  hasLeadingTag(input) { return hasLeadingTag(input); }
  constructor(options = {}) {
    this.encodeMap = new Map(); // number (0-255) -> string (UTF-8 character)
    this.decodeMap = new Map(); // string (UTF-8 character) -> number (0-255)

    const mapLines = options.map || defaultCharacterMap;
    if (!mapLines) {
      throw new Error('PrintableBinary: character map not provided. Supply { map: [...] } when constructing in non-Node environments.');
    }

    this.buildMaps(mapLines);
  }

  static parseMap(text) {
    return parseCharacterMap(text);
  }

  // Construct a private snapshot so concurrent decodes cannot mutate the
  // base codec or each other's tables. Rebuild both directions together.
  // @big_o {"function":"Codec._active","id":"js_preserve_map","n":"profile code units","work":"profile entries and fixed-size map rebuild","model":"O(n)"}
  _active(options) {
    const preserve = validatePreserve(options.preserve, options);
    if (!preserve) return this;
    const map = Array.from(this.encodeMap.values());
    for (const ch of preserve) map[ch.charCodeAt(0)] = ch;
    return new Codec({ map });
  }

  buildMaps(mapLines) {
    if (!Array.isArray(mapLines) || mapLines.length < 256) {
      throw new Error('PrintableBinary: character map must be an array of 256 entries');
    }

    this.decodeTrie = { children: new Map() };
    for (let i = 0; i < 256; i++) {
      const char = mapLines[i];
      if (typeof char !== 'string' || char.length === 0) {
        throw new Error(`PrintableBinary: invalid character mapping at index ${i}`);
      }
      this.encodeMap.set(i, char);
      this.decodeMap.set(char, i);
      let node = this.decodeTrie;
      for (const byte of encodeUtf8String(char)) {
        if (!node.children.has(byte)) node.children.set(byte, { children: new Map() });
        node = node.children.get(byte);
      }
      node.value = i;
    }
  }

  /**
   * Encode binary data (Uint8Array or ArrayBuffer) to printable UTF-8 string
   * @param {Uint8Array|ArrayBuffer} binaryData - The binary data to encode
   * @param {Object} options - Optional encoding options
   * @param {boolean} options.spaces - Preserve literal spaces (don't encode to ␣)
   * @param {boolean} options.tabs - Preserve literal tabs (don't encode to ⇥)
   * @param {boolean} options.crlf - Preserve literal CR/LF (don't encode to ⏎/↧)
   * @param {string} options.preserve - Printable ASCII literals in a shared untagged profile
   * @param {string} options.format - Format specification (e.g., "8x10" for 8 chars per group, 10 groups per line)
   * @returns {string} The encoded printable string
   */
  encode(binaryData, options = {}) {
    // Convert ArrayBuffer to Uint8Array if needed
    if (binaryData instanceof ArrayBuffer) {
      binaryData = new Uint8Array(binaryData);
    }

    if (!(binaryData instanceof Uint8Array)) {
      throw new Error("Input must be a Uint8Array or ArrayBuffer");
    }

    const active = this._active(options);
    if (options.textual) return encodeTextual(active, binaryData, options);

    // Optimization: Build string in chunks to avoid massive array join
    // Join operations on million-element arrays are slow
    const CHUNK_SIZE = 65536; // 64KB chunks - balance between memory and performance
    const chunks = [];
    let currentChunk = [];

    const spacesMode = options.spaces === true;
    const tabsMode = options.tabs === true;
    const crlfMode = options.crlf === true;

    for (let i = 0; i < binaryData.length; i++) {
      const byte = binaryData[i];
      let encoded;

      // Check preservation modes
      if (spacesMode && byte === 0x20) {
        encoded = ' ';
      } else if (tabsMode && byte === 0x09) {
        encoded = '\t';
      } else if (crlfMode && (byte === 0x0A || byte === 0x0D)) {
        encoded = String.fromCharCode(byte);
      } else {
        encoded = active.encodeMap.get(byte);
      }

      if (encoded !== undefined) {
        currentChunk.push(encoded);

        // Periodically join the chunk and reset
        if (currentChunk.length >= CHUNK_SIZE) {
          chunks.push(currentChunk.join(''));
          currentChunk = [];
        }
      }
    }

    // Don't forget the last chunk
    if (currentChunk.length > 0) {
      chunks.push(currentChunk.join(''));
    }

    let output = chunks.join('');

    // Apply formatting if requested
    if (options.format) {
      output = this.formatOutput(output, options.format, options);
    }

    return output;
  }

  getMappings() {
    const entries = [];
    for (let i = 0; i < 256; i++) {
      const mapping = this.encodeMap.get(i) ?? '';
      entries.push({
        byte: i,
        hex: `0x${i.toString(16).toUpperCase().padStart(2, '0')}`,
        dec: i,
        ascii: asciiName(i),
        mapping
      });
    }
    return entries;
  }

  /**
   * Format encoded output with grouping and line breaks
   * @param {string} encoded - The encoded string
   * @param {string} formatSpec - Format specification like "8x10" (8 chars per group, 10 groups per line)
   * @returns {string} Formatted output
   */
  formatOutput(encoded, formatSpec, options = {}) {
    // Parse format specification (e.g., "8x10" or "75x1")
    const match = formatSpec.match(/^(\d+)x(\d+)$/);
    if (!match) {
      throw new Error(`Invalid format specification: ${formatSpec}. Expected format like "8x10"`);
    }

    const charsPerGroup = parseInt(match[1], 10);
    const groupsPerLine = parseInt(match[2], 10);
    const glyphs = Array.from(encoded);
    const groupSeparator = options.spaces || options.preserve?.includes(' ') ? '\t' : ' ';

    if (groupsPerLine === 1) {
      const result = [];
      for (let index = 0; index < glyphs.length; index += charsPerGroup) {
        result.push(glyphs.slice(index, index + charsPerGroup).join(''));
      }
      return result.join('\n');
    }

    const result = [];
    let charCount = 0;
    let groupCount = 0;

    for (let i = 0; i < glyphs.length; i++) {
      result.push(glyphs[i]);
      charCount++;

      // Check if we've completed a group
      if (charCount === charsPerGroup) {
        groupCount++;
        charCount = 0;

        if (i < glyphs.length - 1) {
          if (groupCount === groupsPerLine) {
            result.push('\n');
            groupCount = 0;
          } else {
            result.push(groupSeparator);
          }
        } else if (groupCount === groupsPerLine) {
          groupCount = 0;
        }
      }
    }

    return result.join('');
  }

  /**
   * Decode printable wire bytes (or a well-formed UTF-16 string) to binary data.
   * Unknown bytes are preserved individually, so later mapped glyphs can resume.
   * @param {string|Uint8Array|ArrayBuffer} input - The encoded input to decode
   * @param {Object} options - Optional decoding options
   * @param {boolean} options.spaces - Treat literal spaces as data (decode them to space bytes)
   * @param {boolean} options.stripWhitespace - Ignore transport whitespace without joining glyph fragments
   * @param {boolean} options.warnOnIndent - Warn if spaces appear after newlines in spaces mode
   * @returns {Uint8Array} The decoded binary data
   */
  decodeStrict(input, options = {}) {
    return this.decodeReport(input, options, event => {
      throw new Error('Invalid encoded input at byte ' + event.input_offset);
    }).bytes;
  }

  decode(input, options = {}) {
    return this.decodeReport(input, options).bytes;
  }

  /**
   * Return bytes and {invalid_events, invalid_bytes}; emit borrowed invalid spans.
   * The synchronous callback may throw, which aborts decoding immediately. No
   * event list or hex strings are retained. inputOffset is an original-wire base.
   */
  decodeReport(input, options = {}, onError = () => {}) {
    if (typeof onError !== 'function') throw new Error('Diagnostic callback must be a function');
    const scan = this._decodeEvents(input, options);
    try {
      for (;;) {
        const step = scan.next();
        if (step.done) return step.value;
        onError(step.value);
      }
    } finally { scan.return(); }
  }

  /**
   * Await each diagnostic sink before resuming the same bytewise scan. At most
   * one borrowed event and one sink promise are live; rejection aborts the scan.
   */
  async decodeReportAsync(input, options = {}, onError = () => {}) {
    if (typeof onError !== 'function') throw new Error('Diagnostic callback must be a function');
    const scan = this._decodeEvents(input, options);
    try {
      for (;;) {
        const step = scan.next();
        if (step.done) return step.value;
        await onError(step.value);
      }
    } finally { scan.return(); }
  }

  // One scanner serves synchronous libraries and backpressure-aware adapters.
  // It yields only closed invalid spans, then returns the bytes and summary.
  *_decodeEvents(input, options) {
    const active = this._active(options);
    if (typeof input === 'string') {
      if (options.spaces && options.warnOnIndent) warnSpacesAfterNewline(input);
      input = encodeUtf8String(input);
    } else if (input instanceof ArrayBuffer) {
      input = new Uint8Array(input);
    }
    if (!(input instanceof Uint8Array)) throw new Error('Input must be a string, Uint8Array or ArrayBuffer');
    const base = options.inputOffset ?? 0;
    if (!Number.isSafeInteger(base) || base < 0 || !Number.isSafeInteger(base + input.length)) {
      throw new Error('Input offset must be a nonnegative safe integer');
    }
    const { textual, start, end } = bounds(input, options);
    input = input.subarray(0, end);
    const output = new Uint8Array(input.length);
    const summary = { invalid_events: 0, invalid_bytes: 0 };
    let position = start, outputLength = 0, invalidStart = -1, invalidOutput = 0;
    const close = () => {
      if (invalidStart < 0) return null;
      const length = position - invalidStart;
      const event = { type: 'error', input_offset: base + invalidStart, output_offset: invalidOutput,
        input_length: length, output_length: outputLength - invalidOutput,
        bytes: input.subarray(invalidStart, position) };
      summary.invalid_events++;
      summary.invalid_bytes += length;
      invalidStart = -1;
      return event;
    };
    while (textual && position < input.length) {
      const { bytes, consumed, valid } = recoverUnit(active, input, position);
      if (valid) {
        const event = close();
        if (event) yield event;
      } else if (invalidStart < 0) {
        invalidStart = position;
        invalidOutput = outputLength;
      }
      output.set(bytes, outputLength);
      outputLength += bytes.length;
      position += consumed;
    }
    while (position < input.length) {
      const byte = input[position];
      const ignored = options.stripWhitespace === true &&
        (byte === 32 || byte === 9 || byte === 13 || byte === 10) && !(options.spaces && byte === 32);
      let value, length = 0;
      if (options.spaces && byte === 32) { value = 32; length = 1; }
      else if (!ignored) {
        let node = active.decodeTrie;
        for (let next = position; next < input.length; next++) {
          node = node.children.get(input[next]);
          if (!node) break;
          if (node.value !== undefined) { value = node.value; length = next - position + 1; }
        }
      }
      if (ignored || length) {
        const event = close();
        if (event) yield event;
        if (ignored) position++;
        else { output[outputLength++] = value; position += length; }
      } else {
        if (invalidStart < 0) { invalidStart = position; invalidOutput = outputLength; }
        output[outputLength++] = byte;
        position++;
      }
    }
    const event = close();
    if (event) yield event;
    return { bytes: output.subarray(0, outputLength), summary };
  }
}

export { encodeUtf8String, sharedTextEncoder };
