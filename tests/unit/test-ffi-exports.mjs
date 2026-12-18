// Exercise each installed archive and header in a consumer without core sources.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';

const argv = process.argv.slice(2);
const native = argv.includes('--native');
const files = argv.filter(value => value !== '--native');
assert.equal(files.length, 2);
const [archive, include] = files;
const prefix = native ? 'c' : 'ffi';
const header = readFileSync(include + '/printable_binary.h', 'utf8').replace(/\/\*[^]*?\*\//g, '');
const consumer = 'tests/unit/test-ffi-textual.c';
const names = source => [...new Set([...source.matchAll(/\b(pb_\w+)\s*\(/g)]
    .map(match => match[1]).filter(name => native || name !== 'pb_init'))].sort();
const expected = names(header);
assert(expected.includes('pb_decode_v1_report'));
assert.deepEqual(names(readFileSync(consumer, 'utf8')), expected);
const symbols = execFileSync('nm', ['-g', archive], { encoding: 'utf8' });
const actual = [...symbols.matchAll(/\sT\s+_?(pb_\w+)$/gm)].map(match => match[1]).sort();
assert.deepEqual(actual, expected);
const args = ['-I' + include, '-Wall', '-Werror', consumer, archive];
if (native) args.unshift('-DPB_NATIVE_C');
execFileSync('clang', [...args, '-o', prefix + '-acceptance']);
execFileSync('./' + prefix + '-acceptance');
// Rename a symbol only in the consumer declaration/call. This must fail at link time.
const negative = spawnSync('clang', ['-Dpb_decode_v1_report=pb_missing_report', ...args, '-o', prefix + '-negative'],
    { encoding: 'utf8' });
assert.equal(negative.status, 1);
assert.match(negative.stderr, /undefined (reference|symbol|symbols)/i);
assert.match(negative.stderr, /pb_missing_report/);
console.log('PASS: packaged %s ABI, complete export inventory and missing-export control', native ? 'C' : 'Zig');
