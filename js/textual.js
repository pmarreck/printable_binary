// Textual v1 is a byte codec. Never decode the complete input as a JS
// string: malformed source bytes, BOMs and diagnostic offsets must survive.
const marker = '\uf000';
const encoder = new TextEncoder();
const utf = encoder.encode(marker + 'ρΤ'), raw = encoder.encode(marker + 'ρΒ');
const utfEnd = encoder.encode(marker + '/ρΤ'), rawEnd = encoder.encode(marker + '/ρΒ');
export const textualTag = marker + 'ρΤ1_', bytewiseTag = marker + 'ρΒ1_';

function matches(input, start, expected) {
  return expected.every((byte, i) => input[start + i] === byte);
}

export function bounds(input, options) {
  let start = 0, end = input.length;
  if (!options.decodeAuto && !options.textual) return { textual: false, start, end };
  if (options.untagged) return { textual: true, start, end };
  const textual = matches(input, 0, utf);
  if (!textual && !matches(input, 0, raw)) {
    if (options.textual) throw new Error('MissingTag');
    return { textual: false, start, end };
  }
  const first = input[utf.length], second = input[utf.length + 1];
  if (first === 95) start = utf.length + 1;
  else if (first === 49 && second === 95) start = utf.length + 2;
  else if (first >= 48 && first <= 57 && (first !== 49 || second >= 48 && second <= 57)) {
    throw new Error('UnsupportedVersion');
  } else throw new Error('MalformedTag');
  if (options.textual && !textual) throw new Error('MismatchedTag');
  if (matches(input, end - utfEnd.length, textual ? rawEnd : utfEnd)) throw new Error('MismatchedTag');
  if (matches(input, end - utfEnd.length, textual ? utfEnd : rawEnd)) end -= utfEnd.length;
  return { textual, start, end };
}

// Frozen Unicode 16 Cc/Cf/White_Space minus SPACE, ZWNJ and ZWJ.
const sensitive = new Set();
for (const [start, end = start] of [
  [0,31], [127,160], [0xad], [0x600,0x605], [0x61c], [0x6dd], [0x70f],
  [0x890,0x891], [0x8e2], [0x1680], [0x180e], [0x2000,0x200b],
  [0x200e,0x200f], [0x2028,0x202f], [0x205f,0x2064], [0x2066,0x206f],
  [0x3000], [0xfeff], [0xfff9,0xfffb], [0x110bd], [0x110cd],
  [0x13430,0x1343f], [0x1bca0,0x1bca3], [0x1d173,0x1d17a],
  [0xe0001], [0xe0020,0xe007f]
]) for (let c = start; c <= end; ++c) sensitive.add(c);

function width(b) {
  if (b >= 0xc2 && b <= 0xdf) return 2;
  if (b >= 0xe0 && b <= 0xef) return 3;
  if (b >= 0xf0 && b <= 0xf4) return 4;
  return 1;
}

function scalar(input, pos) {
  const b = input[pos];
  if (b < 128) return b;
  const n = width(b);
  if (n === 1 || pos + n > input.length) return -1;
  let cp = b & (0x7f >> n);
  for (let i = 1; i < n; i++) {
    const next = input[pos + i];
    if ((next & 0xc0) !== 0x80) return -1;
    cp = (cp << 6) | (next & 63);
  }
  if ((n === 3 && cp < 0x800) || (n === 4 && cp < 0x10000) ||
      (cp >= 0xd800 && cp <= 0xdfff) || cp > 0x10ffff) return -1;
  return cp;
}

function reserved(codec, text) {
  const mapped = codec.decodeMap.get(text);
  return mapped !== undefined && mapped !== 32;
}

function unit(codec, input, pos, cp) {
  if (cp < 128) return cp === 32 ? ' ' : codec.encodeMap.get(input[pos]);
  if (sensitive.has(cp)) {
    const end = pos + width(input[pos]);
    let text = '';
    for (let i = pos; i < end; i++) text += codec.encodeMap.get(input[i]);
    return text;
  }
  const text = String.fromCodePoint(cp);
  return text === marker || reserved(codec, text) ? marker + text : text;
}

export function hasLeadingTag(input) {
  return matches(input, 0, utf) || matches(input, 0, raw);
}

export function encodeTextual(codec, input, options) {
  if (options.guard && !options.untagged && hasLeadingTag(input)) {
    throw new Error('Input starts with a reserved tag; use --raw-input to encode literal bytes');
  }
  const chunks = [options.untagged ? '' : textualTag];
  const parts = [];
  for (let pos = 0; pos < input.length;) {
    const cp = scalar(input, pos);
    parts.push(unit(codec, input, pos, cp));
    pos += cp < 128 ? 1 : width(input[pos]);
    if (parts.length === 65536) { chunks.push(parts.join('')); parts.length = 0; }
  }
  chunks.push(parts.join(''));
  return chunks.join('');
}

function token(codec, input, pos) {
  const cp = scalar(input, pos);
  if (cp < 0) return { bytes: input.subarray(pos, pos + 1), consumed: 1 };
  const text = String.fromCodePoint(cp), consumed = width(input[pos]);
  if (text === marker && pos + consumed < input.length) {
    const start = pos + consumed;
    const next = scalar(input, start);
    if (next === 0xf000 || (next >= 128 && reserved(codec, String.fromCodePoint(next)))) {
      const end = start + width(input[start]);
      return { bytes: input.subarray(start, end), consumed: end - pos };
    }
  }
  const bytes = reserved(codec, text) ? Uint8Array.of(codec.decodeMap.get(text))
    : input.subarray(pos, pos + consumed);
  return { bytes, consumed };
}

// Up to four mapped tokens may reconstruct a single source scalar. If the
// lookahead is invalid, consume only the first token, leaving the rest intact.
export function recoverUnit(codec, input, pos) {
  let { bytes, consumed } = token(codec, input, pos);
  const wanted = width(bytes[0]);
  if (bytes.length === 1 && wanted > 1) {
    const combined = new Uint8Array(wanted);
    combined[0] = bytes[0];
    let count = consumed, size = 1;
    while (size < wanted && pos + count < input.length) {
      const next = token(codec, input, pos + count);
      if (next.bytes.length !== 1 || (next.bytes[0] & 0xc0) !== 0x80) break;
      combined[size++] = next.bytes[0];
      count += next.consumed;
    }
    if (size === wanted && scalar(combined, 0) >= 0) {
      bytes = combined;
      consumed = count;
    }
  }
  const expected = encoder.encode(unit(codec, bytes, 0, scalar(bytes, 0)));
  return { bytes, consumed, valid: expected.length === consumed && matches(input, pos, expected) };
}
