// Run against each installed command (including wrappers), never PATH.
import assert from 'node:assert/strict';
import { closeSync, mkdtempSync, openSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createCodec } from '../benchmark/textual_size/codec.mjs';

const [binary, alias] = process.argv.slice(2);
const read = path => readFileSync(new URL('../../' + path, import.meta.url), 'utf8');
if (binary === '--inventory') {
	const [, , pf, ...selected] = process.argv.slice(2);
	const required = read('build-support/implementations').trim().split('\n')
		.map(row => row.split('|')).filter(row => row[1] === pf).map(row => row[0]).sort();
	const verify = rows => assert.deepEqual([...rows].sort(), required, 'missing or duplicate parity target');
	assert(required.length && new Set(required).size === required.length);
	verify(selected);
	verify(readdirSync(alias));
	for (const omitted of required) {
		assert.throws(() => verify(selected.filter(name => name !== omitted)), /missing or duplicate/);
	}
	assert.throws(() => verify([...selected, selected[0]]), /missing or duplicate/);
	process.exit(0);
}
const glyphs = read('character_map.txt').split('\n').filter(line => line.trim() && !line.startsWith('##'))
	.map(line => line.trim().split(/\s/)[0]);
const oracle = createCodec(glyphs, { spaces: true, preserveJoiners: true });
const raw = createCodec(glyphs);
const M = '\uF000', T = M + 'ρΤ', B = M + 'ρΒ';
const source = Buffer.concat([Buffer.from('中文 日本語 한국어 café 👩‍🚀\u200c\u200b\u0085\u2028\n\\" ' + M + glyphs.join('')),
	Buffer.from(Array.from({length: 256}, (_, i) => i)), Buffer.from([0xc0,0x80,0xed,0xa0,0x80,0xf4,0x90,0x80,0x80,0xe4,0xb8])]);
const payload = oracle.encode(source).payload;
const run = (args, input, expected, status = 0, exe = binary) => {
	const result = spawnSync(exe, args, {input, env: {...process.env, PRINTABLE_BINARY_MUTE_STATS:'0'}});
	assert.ifError(result.error);
	const why = exe + ' ' + args.join(' ') + ': ' + result.stderr.toString().slice(0, 400);
	assert.equal(result.status, status, why);
	assert.deepEqual(result.stdout, Buffer.from(expected), why);
	return result.stderr.toString();
};
// All printable ASCII, including shell punctuation, passed as a single argv.
const printable = String.fromCharCode(...Array.from({length:95}, (_, i) => 32 + i));
const textMode = ['--textual','--untagged'];
for (const mode of [[], textMode]) {
	const flags = [...mode, '-P', printable];
	run([...flags,'-d','--strict'], printable, printable);
	run(flags, printable, printable);
	const selected = ':/\\';
	run([...mode,'--preserve',selected], selected + '!', selected + 'ǃ');
	run([...mode,'-d','--strict','--preserve='+selected],selected+'ǃ',selected+'!');
	run([...mode,'-d','--strict','-P',':'], '!', '', 1);
}
const allBytes = Buffer.from(Array.from({length:256},(_,i)=>i));
const profile = glyphs.map((g,i)=>i>=32 && i<=126 ? String.fromCharCode(i) : g);
assert.equal(new Set(profile).size,256);
// Every subset is safe if no selected ASCII code can be owned by another byte.
for (const [b,g] of glyphs.entries()) {
	assert.equal([...g].length,1);
	if (g.codePointAt(0) < 128) assert.equal(g.charCodeAt(0),b);
}
const released = glyphs.slice(32,127).filter(g => g.codePointAt(0) > 127).join('');
run([...textMode,'-P',printable],released, released);
run([...textMode,'-P',printable,'-d','--strict'],released,released);
run(['-P',':','-P','!'],':!', '꞉!');
run(['-P',printable],allBytes,profile.join(''));
run(['-P',printable,'-d','--strict'],profile.join(''),allBytes);
run(['-P',':','-d','--strict'],'꞉','',1);
run(['-P',':','-d'],'꞉','꞉',1);
const custom = [...textMode,'-P','::'];
run(custom,':꞉'+M+ '中',':꞉'+M+M+'中');
run([...custom,'-d','--strict'],':꞉'+M+M+'中',':꞉'+M+'中');
run([...custom,'-d','--strict'],M+'꞉','',1);
// An option parser can exit before spawnSync writes to its stdin pipe (EPIPE).
// Preload the same nonempty input in the product's private scratch directory.
const probe = join(mkdtempSync(join(tmpdir(), 'pb-argv-')), 'input');
writeFileSync(probe, 'A');
function withProbe(args) {
	const fd = openSync(probe, 'r');
	try {
		const result = spawnSync(binary, args, {stdio: [fd, 'pipe', 'pipe']});
		assert.ifError(result.error);
		return result;
	} finally {
		closeSync(fd);
	}
}
const accepted = withProbe([]);
assert.equal(accepted.status, 0);
assert.deepEqual(accepted.stdout, Buffer.from('A'));
for (const args of [['-P','\x1f'],['-d','-P','\x7f'],['-P','Aé'],['-P','\n','-P','A'],
	['--textual','-P',':'],['--decode-auto','-P',':'],['-d','-S','-P',' '],['-X','-P',':']]) {
	const rejected = withProbe(args);
	assert.ok(rejected.status > 0 && !rejected.stdout.length && rejected.stderr.length, binary+' '+JSON.stringify(args));
}
run(['--textual'], source, T + '1_' + payload);
run(['--decode-auto','--strict'], T + '1_' + payload, source);
run(['--textual','--untagged'], source, payload);
run(['-d','--strict','--textual','--untagged'], payload, source);
run(['--textual','-d'], T + '_¶' + M + '/ρΤ', '\n');
run(['--decode-auto'], B + '_·¶' + M + '/ρΒ', [0,10]);
run(['--decode-auto'], B + '1_' + raw.bytewise(source), source);
run(['--decode-auto'], 'A¶', 'A\n');
run(['--textual'], '中', T + '1_中', 0, alias);
// The general CLI contract applies to transports and shared-backend wrappers too.
run(['--start','2','--end','3'], 'abcd', 'cd');
run(['--format=2x2'], 'ABCDE', 'AB CD\nE');
run(['-X'], 'A !B', 'A Οχ2021 B');
run(['-dX'], 'A Οχ2021 B', 'A !B');
run(['-stn','-P','!'], ' \t\n!', ' \t\n!');
assert.match(run(['--passthrough'], 'A!', 'A!'), /Aǃ/);
const mapping = spawnSync(binary, ['--mappings-json'], {input:''});
assert.equal(mapping.status,0);
assert.deepEqual(JSON.parse(mapping.stdout).map(row => [row.byte,row.mapping]),glyphs.map((g,i)=>[i,g]));
const envelope = spawnSync(binary, ['-C'], {input:source});
assert.equal(envelope.status,0,envelope.stderr.toString());
const parsed = JSON.parse(envelope.stdout);
assert.equal(parsed.format,'printable-binary-file');
assert.equal(parsed.data,raw.bytewise(source));
run(['-d','-C'],envelope.stdout,source);
for (const prefix of [T + '1_', B + '_']) {
	assert.match(run(['--textual'], prefix, '', 1), /raw-input/);
	run(['--textual','--raw-input'], prefix, T + '1_' + M + prefix);
	run(['--textual','--untagged'], prefix, M + prefix);
}
for (const wire of [T, B + '01_', T + '2_', T + '1_A' + M + '/ρΒ']) {
	const fatal = run(['--decode-auto','--ndjson-stderr'], wire, '', 1).trim().split('\n').map(JSON.parse);
	assert.equal(fatal[0].fatal, true);
	assert.equal(fatal.at(-1).complete, false);
}
const redundant = raw.bytewise(Buffer.from('中'));
for (const strict of [false,true]) {
	const diagnostic = run(['--decode-auto','--ndjson-stderr',...(strict ? ['--strict'] : [])],
		T + '1_¶' + redundant, strict ? '' : '\n中', 1).trim().split('\n').map(JSON.parse);
	assert.deepEqual(diagnostic[0], {type:'error',input_offset:11,output_offset:1,
		input_length:Buffer.byteLength(redundant),output_length:3,hex:Buffer.from(redundant).toString('hex')});
	assert.equal(diagnostic.length, 2);
	assert.equal(diagnostic[1].invalid_events, 1);
	assert.equal(diagnostic[1].output_bytes, strict ? 0 : 4);
}

// xorshift32; preserve an exact cross-language mutation transcript without
// checking in a large binary fixture or depending on one CLI as a runtime oracle.
let seed = 399;
function next() {
	seed ^= seed << 13;
	seed ^= seed >>> 17;
	seed ^= seed << 5;
	return seed >>> 0;
}
const random = Buffer.from(Array.from({length:12000}, () => next() & 255));
const damaged = Buffer.from(T + '1_' + oracle.encode(random).payload);
run(['--textual'],random,damaged);
run(['--decode-auto','--strict'],damaged,random);
for (let i = 0; i < 1000; i++) damaged[10 + next() % (damaged.length - 10)] ^= next() & 255;
const recovery = spawnSync(binary,['--decode-auto','--ndjson-stderr'],{input:damaged});
assert.equal(recovery.status,255);
const events = recovery.stderr.toString().trim().split('\n').map(JSON.parse);
assert.equal(events.pop().invalid_events,742);
assert.equal(events.length,742);
const digest = createHash('sha256').update(recovery.stdout).update(JSON.stringify(events,
	['input_offset','input_length','output_offset','output_length','hex'])).digest('hex');
assert.equal(digest,'3daafc88fc0419cc572fb7a71ecce3eea19380f04f54d006ee0d8785e63cd847');
