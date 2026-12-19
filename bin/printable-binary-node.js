#!/usr/bin/env node

/**
 * PrintableBinary Node.js CLI
 * Provides a command-line interface that mirrors the Lua/C tools
 * Supports encode/decode and optional formatting.
 */

import { parseArgs, outputMappings } from '../js/cli_options.js';
import fs from 'fs';
import { performance } from 'node:perf_hooks';

const ndjsonStderr = process.argv.slice(2).includes('--ndjson-stderr');
// The Nix packaging graph toggles this exact constant for Debug products.
const debugBuild = false;
const warnings = [];
let PrintableBinary;
// Stream failures are handled through writeTo's callback, without a second
// uncaught EventEmitter error printing a stack trace into structured stderr.
process.stdout.on('error', () => {});
process.stderr.on('error', () => {});

function warning(message) {
  if (ndjsonStderr) warnings.push(message);
  else process.stderr.write(`Warning: ${message}\n`);
}

function diagnosticWrite(text) {
  return writeTo(process.stderr, text);
}

async function reportEvent(event) {
  const { bytes, ...fields } = event;
  await diagnosticWrite(ndjsonStderr
    ? JSON.stringify(fields).slice(0, -1) + ',"hex":"'
    : `Error: invalid encoded input input_offset=${event.input_offset} output_offset=${event.output_offset} input_length=${event.input_length} output_length=${event.output_length} hex=`);
  // Borrow each fixed-size slice. Never retain a hex string for the whole span.
  for (let offset = 0; offset < bytes.length; offset += 256) {
    const length = Math.min(256, bytes.length - offset);
    await diagnosticWrite(Buffer.from(bytes.buffer, bytes.byteOffset + offset, length).toString('hex'));
  }
  await diagnosticWrite(ndjsonStderr ? '"}\n' : '\n');
}

async function readInput(filePath) {
  if (filePath && filePath !== '-') {
    return fs.promises.readFile(filePath);
  }

  // Read from stdin
  const chunks = [];
  for await (const chunk of process.stdin) {
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function muteStats() {
  return process.env.PRINTABLE_BINARY_MUTE_STATS === '1';
}

function stats(msg) {
  if (!ndjsonStderr && !muteStats()) {
    process.stderr.write(msg + '\n');
  }
}

function writeTo(stream, data) {
  return new Promise((resolve, reject) => {
    try {
      stream.write(data, (err) => err ? reject(err) : resolve());
    } catch (err) {
      reject(err);
    }
  });
}

function reportInputThroughput(inputBytesRead, startedAt) {
  const elapsedSeconds = Math.max((performance.now() - startedAt) / 1000, 0.0005);
  const megabytes = inputBytesRead / 1_000_000;
  stats(`Input throughput: ${megabytes.toFixed(2)} MB read in ${elapsedSeconds.toFixed(3)} s (${(megabytes / elapsedSeconds).toFixed(2)} MB/s)`);
}

async function main() {
  try {
    if (debugBuild && !ndjsonStderr) await diagnosticWrite('\x1b[33mDEBUG BUILD!\x1b[0m\n');
    if (ndjsonStderr && process.argv.slice(2).some(arg => ['-h', '--help', '--about'].includes(arg))) {
      throw new Error('--ndjson-stderr cannot be combined with --help/--about');
    }
    const { decodeMode, formatSpec, filePath, mappingsFormat, passthrough, spacesMode, stripWhitespace, tabsMode, crlfMode, preserveChars, rangeStart, rangeEnd, noDoubleEncodeCheck, hexlikeMode, containerMode, strict, textual, untagged, rawInput, decodeAuto } = parseArgs(process.argv.slice(2), ndjsonStderr);
    ({ default: PrintableBinary } = await import('../js/printable_binary.js'));
    const pb = new PrintableBinary();
    if (mappingsFormat) {
      const entries = pb.getMappings();
      outputMappings(entries, mappingsFormat);
      return;
    }

    const throughputStartedAt = performance.now();
    let input = await readInput(filePath);
    const inputBytesRead = input.length;
    let inputOffset = 0;
    let outputBytes = 0;
    let summary = { invalid_events: 0, invalid_bytes: 0 };

    // Apply byte range if specified
    if (rangeStart !== null || rangeEnd !== null) {
      const inputLen = input.length;
      let start = rangeStart !== null ? rangeStart : 0;
      let end = rangeEnd !== null ? rangeEnd : inputLen - 1;

      // Handle negative start (from end)
      if (start < 0) {
        start = inputLen + start;
        if (start < 0) start = 0;
      }

      if (start >= inputLen) {
        warning(`start offset ${start} exceeds input size ${inputLen}`);
        input = Buffer.alloc(0);
      } else if (start > end) {
        warning('start offset exceeds end offset, empty range');
        input = Buffer.alloc(0);
      } else {
        if (end >= inputLen) {
          warning(`end offset ${end} exceeds input size ${inputLen}, clamping to ${inputLen - 1}`);
          end = inputLen - 1;
        }
        input = input.subarray(start, end + 1);
        inputOffset = start;
      }
    }

    if (containerMode) {
      // Only --spaces is honored in container mode; --tabs/--crlf/-w/--preserve
      // would put raw tab/CR/LF (or arbitrary chars) into the JSON value, breaking
      // single-line-JSON validity and the tab/CR/LF-stripping transport-resistance.
      if (tabsMode || crlfMode || preserveChars) {
        process.stderr.write('Error: --tabs/--crlf/-w/--preserve are not supported with --container (only --spaces is honored; other whitespace stays encoded)\n');
        process.exit(1);
      }
      if (decodeMode) {
        const res = pb.decodeText(input.toString('utf8'));
        stats(`Decoded ${res.kind} container${res.filename && res.filename !== 'decoded.bin' ? ' (' + res.filename + ')' : ''}: ${res.bytes.length} bytes`);
        await writeTo(process.stdout, Buffer.from(res.bytes));
      } else {
        const meta = {};
          if (filePath && filePath !== '-') {
          meta.filename = filePath.split(/[\\/]/).pop();
          try {
            const st = fs.statSync(filePath);
            meta.modified_ms = Math.round(st.mtimeMs);
            if (st.birthtimeMs && st.birthtimeMs > 0) meta.created_ms = Math.round(st.birthtimeMs);
            meta.mode = '0' + (st.mode & 0o777).toString(8);
          } catch (_e) { /* metadata is best-effort */ }
        }
        const container = pb.encodeToContainer(new Uint8Array(input), meta, { spaces: spacesMode });
        stats(`Encoded ${input.length} bytes -> .pbf.json container (crc32 ${container.crc32})`);
        await writeTo(process.stdout, JSON.stringify(container, null, 2) + '\n');
      }
      reportInputThroughput(inputBytesRead, throughputStartedAt);
      return;
    }


    if (decodeMode) {
      if (passthrough) {
        warning('--passthrough ignored in decode mode');
      }
      stats(`Decoding mode: Input size is ${input.length} bytes`);

      if (hexlikeMode) {
        const inputStr = input.toString('utf8');
        // Hexlike decode
        const { data: decoded, foundHex } = pb.hexlikeDecode(inputStr, {
          spaces: spacesMode
        });

        // Warn if no Οχ sequences found
        if (!foundHex) {
          process.stderr.write('Warning: no hexlike (\u039F\u03C7) sequences found in input\n');
        }

        // Warn if PB-style encoding detected
        const deInfo = pb.detectDoubleEncode(inputStr);
        if (deInfo.detected) {
          process.stderr.write('Warning: input appears to contain standard printable-binary encoding\n');
        }

        stats(`Decoded result size: ${decoded.length} bytes`);
        await writeTo(process.stdout, Buffer.from(decoded));
      } else {
        // Warn if hexlike encoding detected in regular PB decode
        if (!textual && !decodeAuto && input.includes(Buffer.from('Οχ')) && PrintableBinary.detectHexlike(input.toString('utf8'))) {
          warning('input appears to contain hexlike (\u039F\u03C7) encoding; use --hexlike -d to decode');
        }
        if (spacesMode && /[\r\n] {2,}/.test(input.toString('latin1'))) {
          warning('spaces after newline are treated as data in --spaces mode');
        }

        if (stripWhitespace) {
          stats('Decoded with whitespace stripping');
        }
        const result = await pb.decodeReportAsync(input, {
          spaces: spacesMode,
          stripWhitespace: stripWhitespace,
          inputOffset, textual, untagged, decodeAuto, preserve: preserveChars,
        }, reportEvent);
        const decoded = result.bytes;
        summary = result.summary;
        stats(`Decoded result size: ${decoded.length} bytes`);
        if (!(strict && summary.invalid_events)) {
          await writeTo(process.stdout, decoded);
          outputBytes = decoded.length;
        }
      }
    } else {
      // Check for double-encoding
      if (!textual && !noDoubleEncodeCheck) {
        const deInfo = pb.detectDoubleEncode(input.toString('utf8'));
        if (deInfo.detected) {
          warning(`Input appears to already be printable-binary encoded (${(deInfo.confidence * 100).toFixed(1)}% detection). Use --no-double-encode-check to suppress this warning.`);
        }
      }

      if (hexlikeMode) {
        const encoded = pb.hexlikeEncode(input, { spaces: spacesMode });
        stats(`Encoded ${input.length} bytes of input to ${Buffer.byteLength(encoded, 'utf8')} bytes`);
        if (passthrough) {
          await writeTo(process.stdout, input);
          await writeTo(process.stderr, encoded);
        } else {
          await writeTo(process.stdout, encoded);
        }
      } else {
        const options = { spaces: spacesMode, tabs: tabsMode, crlf: crlfMode, textual, untagged, guard: !rawInput };
        if (preserveChars) {
          options.preserve = preserveChars;
        }
        if (formatSpec) {
          options.format = formatSpec;
        }
        const encoded = pb.encode(input, options);
        outputBytes = Buffer.byteLength(encoded, 'utf8');
        stats(`Encoded ${input.length} bytes of input to ${Buffer.byteLength(encoded, 'utf8')} bytes`);
        if (passthrough) {
          await writeTo(process.stdout, input);
          await writeTo(process.stderr, encoded);
        } else {
          await writeTo(process.stdout, encoded);
        }
      }
    }
    reportInputThroughput(inputBytesRead, throughputStartedAt);
    if (ndjsonStderr) {
      const elapsed_seconds = Math.max((performance.now() - throughputStartedAt) / 1000, 0.0005);
      await writeTo(process.stderr, JSON.stringify({ type: 'summary', ...summary,
        input_bytes: inputBytesRead, output_bytes: outputBytes, complete: true,
        elapsed_seconds, input_mbps: inputBytesRead / 1_000_000 / elapsed_seconds, warnings }) + '\n');
    } else if (summary.invalid_events) {
      process.stderr.write(`Invalid input: ${summary.invalid_events} events, ${summary.invalid_bytes} bytes\n`);
    }
    process.exitCode = Math.min(summary.invalid_events, 255);
  } catch (err) {
    process.exitCode = 1;
    try {
      if (ndjsonStderr) {
        await diagnosticWrite(JSON.stringify({ type: 'error', fatal: true, message: err.message }) + '\n');
        await diagnosticWrite(JSON.stringify({ type: 'summary', complete: false, invalid_events: null,
          invalid_bytes: null, input_bytes: null, output_bytes: null, warnings }) + '\n');
      } else process.stderr.write(`Error: ${err.message}\n`);
    } catch (_) { /* Broken diagnostic streams cannot report their own failure. */ }
  }
}

main();
