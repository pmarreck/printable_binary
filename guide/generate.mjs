// Render the checked-in Pages artifact from the Markdown opening and CLI package.
import {readFileSync} from 'node:fs';
const [markdown,license,wasm] = process.argv.slice(2);
const read = path => readFileSync(path,'utf8');
const source = name => read(new URL(name,import.meta.url));
const escape = text => text.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;');
const md = read(markdown).split('## Overview')[0];
const glyphs=read(process.argv[5]).split('\n').filter(line=>line.trim()&&!line.startsWith('##')).map(line=>line.trim().split(/\s/)[0]);
if (new Set(glyphs).size!==256 || glyphs.length!==256) throw Error('Invalid glyph map');
const lead = md.split('\n\n').find(s=>s.startsWith('Read binary'));
const consoleBlock = md.split(/\x60{3}console\n/)[1].split(/\n\x60{3}/)[0];
const evidence = md.split('\n\n').find(s=>s.includes('](docs/experiments/'));
const repo = 'https://github.com/pmarreck/printable_binary';
const url = 'https://pmarreck.github.io/printable_binary/';
const metadata = {schema:1,kind:'guide',title:'PrintableBinary',sources:['README.md','character_map.txt'],runtime:'WebAssembly'};
const parts = {
  LEAD:escape(lead), CONSOLE:escape(consoleBlock),
  EVIDENCE:escape(evidence).replace(/\[([^\]]+)\]\((docs\/experiments\/[\w.-]+)\)/,
    '<a href="'+repo+'/blob/yolo/$2">$1</a>'),
  BASE:url, REPO:repo, META:JSON.stringify(metadata).replaceAll('<','\\u003c'),
  LICENSE:escape([read(license),read('package/LICENSE'),source('ghostty-LICENSE')].join('\n')),
  CSS:source('style.css'), GHOSTTY:read('package/dist/ghostty-web.umd.cjs'),
  WASM:readFileSync(wasm).toString('base64'),
  JOB:source('wasi.mjs').replace('export function runCli','function runCli')+source('job.js'),
  MAP:JSON.stringify(glyphs).replaceAll('<','\\u003c'),
  APP:source('controls.js')+source('demo.js')
};
for (const key of ['GHOSTTY','JOB','APP']) {
  if (/<\/script/i.test(parts[key])) throw Error('Unsafe inline script '+key);
}
const html=source('page.html').replace(/@@(\w+)@@/g,(_,k)=>{
  if (!parts[k]) throw Error('Missing guide slot '+k);
  return parts[k];
});
if (/\/nix\/store\/|\/home\/|\/Users\//.test(html)) throw Error('Nonportable path');
process.stdout.write(html);
