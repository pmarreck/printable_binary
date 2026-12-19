import { validatePreserve } from './profile.js';

function printUsage() {
  const progname = process.argv[1]
    ? process.argv[1].split('/').slice(-1)[0]
    : 'printable-binary-node';

  const usage = `
PrintableBinary (JavaScript CLI) - Encode binary data as printable UTF-8 and decode it back

Usage: ${progname} [options] [file]

Options:
  -d, --decode          Decode mode (default is encode mode)
  -s, --spaces          Preserve and accept literal data spaces
  -t, --tabs            Preserve literal tabs on encode
  -n, --crlf            Preserve literal CR/LF on encode
  -w, --preserve-whitespace  Preserve all whitespace (spaces + tabs + CRLF)
  -P, --preserve=CHARS  Map printable ASCII to itself on encode and decode
                        (bytewise or --textual --untagged; use the same CHARS)
  -S, --strip-whitespace  Ignore transport whitespace without joining glyph fragments
  --strict             Report invalid decode input without emitting payload
  --ndjson-stderr       Emit JSON error events and a final summary on stderr
  -p, --passthrough     Pass input to stdout unchanged, send encoded data to stderr
  -f, --format NxM      Format output in groups (e.g. 75x1)
  -f=NXM, --format=NXM  Alternate syntax for specifying formatting
  --mappings            Show the byte-to-character mapping table
  --mappings-json       Output the mappings as JSON
  --mappings-csv        Output the mappings as CSV
  --no-double-encode-check   Skip detection of already-encoded input
  --about               Print version and execution platform
  -h, --help            Show this help

Encoding modes:
  --textual        Encode readable Unicode or decode one tagged textual v1 value
  --untagged       Omit the tag with --textual, including on decode
  --raw-input      Allow literal leading tags with --textual on encode
  --decode-auto    Decode either tag or legacy untagged bytewise input
  -X, --hexlike    Hexlike mode: passthrough ASCII stays as-is, all other bytes
                   shown as uppercase hex runs prefixed by \u039F\u03C7 (Greek Omicron+Chi,
                   NOT ASCII 0x \u2014 beware when copying hex for other purposes).
                   Use with -d to decode hexlike-encoded data back to binary.
  -C, --container  Container mode: encode a file to a self-verifying .pbf.json
                   (keeps filename, dates, perms + crc32). Use with -d to decode
                   a .pbf.json container back to the original file.

Range options (select byte range from input before processing):
  --range X-Y              Byte range, 0-indexed inclusive (e.g., --range 0-9)
  --start X                Start offset (negative = from end, like xxd -s)
  --end Y                  End offset (inclusive)
  X-Y (positional)         Shorthand for --range X-Y
  Hex offsets supported: --range 0x0A-0xFF
  Omitted bounds: --range -9 (first 10 bytes), --range 10- (byte 10 to EOF)

Use --strip-whitespace to ignore ASCII transport whitespace between complete glyphs. Unknown bytes are preserved and reported. Controls and syntax-sensitive bytes use visible glyphs; --spaces retains literal data spaces and warns about indentation.

If no file is specified, input is read from stdin.
Output is written to stdout.
`;
  process.stderr.write(usage);
}

function csvEscape(value) {
  return `"${value.replace(/"/g, '""')}"`;
}

export function outputMappings(entries, format) {
  if (format === 'json') {
    process.stdout.write(JSON.stringify(entries, null, 2) + '\n');
    return;
  }

  if (format === 'csv') {
    const lines = ['byte,hex,dec,ascii,mapping'];
    for (const entry of entries) {
      lines.push([
        entry.byte,
        entry.hex,
        entry.dec,
        csvEscape(entry.ascii),
        csvEscape(entry.mapping)
      ].join(','));
    }
    process.stdout.write(lines.join('\n') + '\n');
    return;
  }

  const header = `${'Byte'.padEnd(6)} ${'Dec'.padEnd(5)} ${'ASCII'.padEnd(12)} Mapping`;
  process.stdout.write(header + '\n');
  for (const entry of entries) {
    const line = `${entry.hex.padEnd(6)} ${String(entry.dec).padEnd(5)} ${entry.ascii.padEnd(12)} ${entry.mapping}`;
    process.stdout.write(line + '\n');
  }
}

function parseOffsetValue(s) {
  if (!/^(?:0[xX][0-9a-fA-F]+|-?\d+)$/.test(s)) throw new Error(`Invalid byte offset: ${s}`);
  const value = Number(s);
  if (!Number.isSafeInteger(value)) throw new Error(`Invalid byte offset: ${s}`);
  return value;
}

function parseRangeSpec(spec) {
  if (!spec || spec.length === 0) return null;
  // Find separator hyphen (not inside hex prefix)
  let sepIdx = -1;
  let i = 0;
  if (spec.length > 2 && spec[0] === '0' && (spec[1] === 'x' || spec[1] === 'X')) {
    i = 2;
    while (i < spec.length && /[0-9a-fA-F]/.test(spec[i])) i++;
  } else {
    while (i < spec.length && /[0-9]/.test(spec[i])) i++;
  }
  if (i < spec.length && spec[i] === '-') {
    sepIdx = i;
  } else if (spec[0] === '-') {
    sepIdx = 0;
  } else {
    return null;
  }

  let start = null;
  let end = null;
  if (sepIdx > 0) {
    start = parseOffsetValue(spec.slice(0, sepIdx));
  }
  const endStr = spec.slice(sepIdx + 1);
  if (endStr.length > 0) {
    end = parseOffsetValue(endStr);
  }
  return { start, end };
}

function isPositionalRange(s) {
  if (!s || s.length === 0 || s[0] === '-') return false;
  return /^(0x[0-9a-fA-F]+|\d+)-/.test(s);
}

export function parseArgs(argv, ndjsonStderr) {
  let decodeMode = false;
  let formatSpec = null;
  let filePath = null;
  let mappingsFormat = null;
  let passthrough = false;
  let spacesMode = false;
  let rangeStart = null;
  let rangeEnd = null;
  let noDoubleEncodeCheck = false;
  let stripWhitespace = false;
  let tabsMode = false;
  let crlfMode = false;
  let preserveChars = '';
  let textual = false, untagged = false, rawInput = false, decodeAuto = false;
  let hexlikeMode = false;
  let containerMode = false;
  let strict = false;

  const setMappingsFormat = (mode) => {
    if (mappingsFormat && mappingsFormat !== mode) {
      throw new Error('Only one mappings output option can be specified');
    }
    mappingsFormat = mode;
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];

    if (arg === '-h' || arg === '--help') {
      printUsage();
      process.exit(0);
    } else if (arg === '--about') {
      const os = { linux: 'linux', darwin: 'macos', win32: 'mswin' }[process.platform];
      const arch = { x64: 'amd64', arm64: 'arm64' }[process.arch];
      if (!os || !arch || (os === 'macos' && arch !== 'arm64')) {
        process.stderr.write('Unsupported execution platform\n');
        process.exit(1);
      }
      process.stdout.write(`printable-binary 1.0.0 (Node) Encode bytes as printable UTF-8; PF=${os}-${arch}\n`);
      process.exit(0);
    } else if (arg === '-d' || arg === '--decode') {
      decodeMode = true;
    } else if (arg === '--textual') {
      textual = true;
    } else if (arg === '--untagged') {
      untagged = true;
    } else if (arg === '--raw-input') {
      rawInput = true;
    } else if (arg === '--decode-auto') {
      decodeAuto = decodeMode = true;
    } else if (arg === '--strict') {
      strict = true;
    } else if (arg === '--ndjson-stderr') {
      // Pre-scanned so parse failures are JSON regardless of option order.
    } else if (arg === '-s' || arg === '--spaces') {
      spacesMode = true;
    } else if (arg === '-f' || arg === '--format') {
      // Bare -f: default grouping (8x10), like the other implementations. Do not
      // consume the next argument (it is the input file); use -f=NxM for a spec.
      formatSpec = '8x10';
    } else if (arg.startsWith('-f=')) {
      formatSpec = arg.slice(3);
    } else if (arg.startsWith('--format=')) {
      formatSpec = arg.slice(9);
    } else if (arg === '--mappings') {
      setMappingsFormat('table');
    } else if (arg === '--mappings-json') {
      setMappingsFormat('json');
    } else if (arg === '--mappings-csv') {
      setMappingsFormat('csv');
    } else if (arg === '-p' || arg === '--passthrough') {
      passthrough = true;
    } else if (arg === '-S' || arg === '--strip-whitespace') {
      stripWhitespace = true;
    } else if (arg === '-t' || arg === '--tabs') {
      tabsMode = true;
    } else if (arg === '-n' || arg === '--crlf') {
      crlfMode = true;
    } else if (arg === '-w' || arg === '--preserve-whitespace') {
      spacesMode = true;
      tabsMode = true;
      crlfMode = true;
    } else if (arg === '-P' || arg === '--preserve') {
      if (i + 1 >= argv.length) {
        throw new Error('--preserve requires a value');
      }
      preserveChars = validatePreserve(argv[++i]);
    } else if (arg.startsWith('--preserve=')) {
      preserveChars = validatePreserve(arg.slice(11));
    } else if (arg === '-X' || arg === '--hexlike') {
      hexlikeMode = true;
    } else if (arg === '-C' || arg === '--container') {
      containerMode = true;
    } else if (arg === '--no-double-encode-check') {
      noDoubleEncodeCheck = true;
    } else if (arg === '--range') {
      if (i + 1 >= argv.length) {
        throw new Error('--range requires an argument');
      }
      const parsed = parseRangeSpec(argv[++i]);
      if (!parsed) {
        throw new Error(`Invalid range specification: ${argv[i]}`);
      }
      if (parsed.start !== null) rangeStart = parsed.start;
      if (parsed.end !== null) rangeEnd = parsed.end;
    } else if (arg.startsWith('--range=')) {
      const parsed = parseRangeSpec(arg.slice(8));
      if (!parsed) {
        throw new Error(`Invalid range specification: ${arg.slice(8)}`);
      }
      if (parsed.start !== null) rangeStart = parsed.start;
      if (parsed.end !== null) rangeEnd = parsed.end;
    } else if (arg === '--start') {
      if (i + 1 >= argv.length) {
        throw new Error('--start requires an argument');
      }
      rangeStart = parseOffsetValue(argv[++i]);
    } else if (arg.startsWith('--start=')) {
      rangeStart = parseOffsetValue(arg.slice(8));
    } else if (arg === '--end') {
      if (i + 1 >= argv.length) {
        throw new Error('--end requires an argument');
      }
      rangeEnd = parseOffsetValue(argv[++i]);
    } else if (arg.startsWith('--end=')) {
      rangeEnd = parseOffsetValue(arg.slice(6));
    } else if (arg.startsWith('-') && !arg.startsWith('--') && arg.length > 2) {
      // Combined short flags like -stn
      const flags = arg.slice(1);
      for (let j = 0; j < flags.length; j++) {
        const ch = flags[j];
        switch (ch) {
          case 'P':
            if (j + 1 === flags.length && i + 1 === argv.length) throw new Error('-P requires a value');
            preserveChars = validatePreserve(flags.slice(j + 1) || argv[++i]);
            j = flags.length;
            break;
          case 's': spacesMode = true; break;
          case 't': tabsMode = true; break;
          case 'n': crlfMode = true; break;
          case 'w': spacesMode = true; tabsMode = true; crlfMode = true; break;
          case 'd': decodeMode = true; break;
          case 'p': passthrough = true; break;
          case 'S': stripWhitespace = true; break;
          case 'X': hexlikeMode = true; break;
          case 'C': containerMode = true; break;
          default:
            throw new Error(`Unknown option -${ch}`);
        }
      }
    } else if (arg.startsWith('-') && arg !== '-') {
      throw new Error(`Unknown option ${arg}`);
    } else if (isPositionalRange(arg)) {
      const parsed = parseRangeSpec(arg);
      if (parsed) {
        if (parsed.start !== null) rangeStart = parsed.start;
        if (parsed.end !== null) rangeEnd = parsed.end;
      } else if (!filePath) {
        filePath = arg;
      } else {
        throw new Error(`Unexpected argument ${arg}`);
      }
    } else if (!filePath) {
      filePath = arg;
    } else {
      throw new Error(`Unexpected argument ${arg}`);
    }
  }

  if ((untagged || rawInput) && !textual) throw new Error('--untagged/--raw-input requires --textual');
  if (rawInput && decodeMode) throw new Error('--raw-input requires encoding');
  validatePreserve(preserveChars, { textual, untagged, decodeAuto, stripWhitespace,
    container: containerMode, hexlike: hexlikeMode });
  if ((textual || decodeAuto) && ((textual && (decodeAuto || stripWhitespace)) || hexlikeMode ||
      containerMode || formatSpec !== null || passthrough || tabsMode || crlfMode)) {
    throw new Error('Incompatible textual/tag-aware options');
  }
  if (strict && !decodeMode) throw new Error('--strict requires --decode');
  if (formatSpec && (!/^[1-9]\d*x[1-9]\d*$/.test(formatSpec) ||
      !formatSpec.split('x').every(value => Number.isSafeInteger(Number(value))))) {
    throw new Error(`Invalid format specification: ${formatSpec}; dimensions must be positive integers`);
  }
  if ((strict || ndjsonStderr) && (hexlikeMode || containerMode)) {
    throw new Error('--strict/--ndjson-stderr are incompatible with --hexlike/--container');
  }
  if (ndjsonStderr && (mappingsFormat || (passthrough && !decodeMode))) {
    throw new Error('--ndjson-stderr cannot be combined with mappings or encode --passthrough');
  }
  return { decodeMode, formatSpec, filePath, mappingsFormat, passthrough, spacesMode, stripWhitespace, tabsMode, crlfMode, preserveChars, rangeStart, rangeEnd, noDoubleEncodeCheck, hexlikeMode, containerMode, strict, textual, untagged, rawInput, decodeAuto };
}
