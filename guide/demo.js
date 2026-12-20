const byId=id=>document.getElementById(id);
const hex=byId('hex'), keep=byId('keep'), mode=byId('mode'), wire=byId('wire');
const table=JSON.parse(byId('map').textContent);
const fmt=b=>b.toString(16).padStart(2,'0');
const asHex=bytes=>Array.from(bytes,fmt).join(' ');
const bytesOf=text=>new TextEncoder().encode(text);
const hexInput=hex.defaultValue;
const quote=s=>"'"+s.replaceAll("'","'\\''")+"'";
let promptOutput='', print=()=>{};
function terminal(s) { promptOutput=s; print(s); }
function clearResult() {
  byId('size').textContent=byId('commands').textContent=byId('decoded').textContent=wire.value='';
}
function status(label,error='') {
  byId('status').textContent=label;
  byId('feedback').textContent=error;
  if(error) terminal('Check input in the editor.');
}
function render({error,output,args,decode,wire:encoded}) {
  if(error) { status('Stopped',error); return; }
  const cmd=a=>'printable-binary'+a.map((s,i)=>' '+(a[i-1]==='-P'?quote(s):s)).join('');
  const prefix="printf '%s' "+quote(asHex(output))+" | xxd -r -p";
  byId('commands').textContent=prefix+' | '+cmd(args)+' | '+cmd(decode)+' | od -An -tx1';
  wire.value=new TextDecoder().decode(encoded);
  byId('size').textContent=encoded.length+' bytes';
  byId('decoded').textContent=asHex(output)||'(empty)';
  const preview=s=>[...s].length>32?[...s].slice(0,31).join('')+'…':s;
  terminal('in   '+preview(asHex(output))+'\r\nout  '+preview(wire.value)+'\r\nOK   '+output.length+' bytes restored');
  status(output.length+' bytes verified');
}
// @big_o {"function":"draw","id":"byte_strip","n":"source bytes","work":"tiles","model":"O(n)"}
function draw(bytes) {
  const cells=byId('cells');
  cells.replaceChildren();
  for(const b of bytes) {
    const cell=document.createElement('div');
    cell.className='cell';
    const ascii=String.fromCharCode(b);
    const glyph=keep.value.includes(ascii) ? ascii : table[b];
    const control=b<32||b===127;
    cell.dataset.kind=control?'control':b>127?'high':'ascii';
    const label=({0:'NUL',10:'LF',13:'CR',9:'TAB',32:'space',34:'quote',92:'backslash',127:'DEL'})[b]
      || (control?'control':b>127?'high':'ASCII');
    for (const [tag,value] of [['span',fmt(b)],['strong',glyph],['i',label]]) {
      const chunk=document.createElement(tag);
      chunk.textContent=value;
      cell.append(chunk);
    }
    cells.append(cell);
  }
  cells.scrollLeft=0;
}
const jobsApi=jobs(byId('job').textContent,render);
function invalidate(){
  jobsApi.stop(); clearResult(); byId('cells').replaceChildren();
  status('Ready to run');terminal('Ready for hex');
}
function run() {
  invalidate();
  const text=hex.value.trim();
  if(text.length>1024 || !/^(?:[0-9a-f]{2}\s*)*$/i.test(text))
    return status('Check hex','Enter complete hex pairs, for example 41 00 ff.');
  const list=text.replace(/\s/g,'').match(/../g)??[];
  if(list.length>256) return status('Too long','Use at most 256 bytes.');
  if(/[^ -~]/.test(keep.value)) return status('Check profile','Use printable ASCII only.');
  const bytes=Uint8Array.from(list,pair=>parseInt(pair,16));
  draw(bytes);
  status('Running…');
  try { jobsApi.start({module:byId('module').textContent,bytes,mode:mode.value,keep:keep.value}); }
  catch { status('Static example','Workers unavailable. Use the CLI example above.'); }
}
function setMode(){
  keep.disabled=mode.value==='tag';
  if(keep.disabled) keep.value='';
}
function sample(value,selection='bytes',profile=''){
  hex.value=value;mode.value=selection;keep.value=profile;setMode();run();
}
if(typeof Worker==='function' && typeof WebAssembly==='object'){
  byId('editor').onsubmit=e=>{e.preventDefault();run();};
  byId('editor').onreset=e=>{e.preventDefault();sample(hexInput);};
  hex.oninput=keep.oninput=invalidate;
  mode.onchange=()=>{setMode();run();};
  byId('binary').onclick=()=>sample(hexInput);
  byId('cjk').onclick=()=>sample(asHex(bytesOf('中文 日本語 한글\n')),'tag');
  byId('url').onclick=()=>sample(asHex(bytesOf('C:\\log https://pb.test/')),'text',':/\\');
  byId('live').hidden=false;
  byId('fallback').hidden=true;
  run();
  mountPrompt(byId('tty'),value=>{hex.value=value;run();})
    .then(show=>{print=show;show(promptOutput);})
    .catch(()=>{byId('shell').hidden=true;});
}
