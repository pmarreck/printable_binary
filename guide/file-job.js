// Packaged as a module worker with the same codec as the Node library.
import PrintableBinary from '../printable_binary.js';

const utf8 = new TextEncoder();
const preview = 2 * 1024 * 1024;
const limit = 2 * 1024 * 1024 * 1024;
const chunk = 1024 * 1024;

// @big_o {"function":"convert","id":"browser_files","n":"input bytes","work":"bytes processed","model":"O(n)"}
export async function convert({map,side,format,toggle,keep,file,text}, progress, show=()=>{}) {
  const codec = new PrintableBinary({map});
  const start = performance.now();
  const elapsed = () => ((performance.now()-start)/1000).toFixed(2)+' s';
  if (file?.size > limit) throw Error('File exceeds 2 GiB');
  if (side==='decode') {
    const input=file ? new Uint8Array(await file.arrayBuffer()) : text;
    if(file && file.size<preview) show(new TextDecoder('utf-8',{ignoreBOM:true}).decode(input));
    progress(50);
    const {bytes,filename,meta,kind,summary}=codec.decodeText(input,{mode:format, strict:toggle, preserve:keep});
    const info={format:kind==='container'?'File container':'Raw · no embedded metadata'};
    if (kind==='container') {
      info.integrity='CRC-32 verified';
      for (const key of ['filename','modified_ms','created_ms','mode','owner','group','mime']) {
        if(meta[key]!=null) info[key]=key.endsWith('_ms') ? new Date(meta[key]).toLocaleString() : String(meta[key]);
      }
    }
    const errors=summary?.invalid_events ? ' Recovered '+summary.invalid_events+' invalid events ('+summary.invalid_bytes+' bytes).' : '';
    return {bytes,filename:String(filename),mime:meta.mime||'application/octet-stream',info,
      text:'',
      detail:'Decoded '+bytes.length+' bytes in '+elapsed()+' · '+filename+errors};
  }
  if (side!=='encode' || !file) throw Error('Select a file to encode.');
  const info={};
  let output;
  if(format==='text' && file.size>10*chunk) {
    const parts=[];
    for(let pos=0;pos<file.size;pos+=chunk){
      parts.push(codec.encode(new Uint8Array(await file.slice(pos,pos+chunk).arrayBuffer()),{preserve:keep}));
      progress(Math.floor(100*pos/file.size));
    }
    output=parts.join('');
  } else {
    const input=new Uint8Array(await file.arrayBuffer());
    progress(50);
    if(format==='container'){
      const value=codec.encodeToContainer(input,{filename:file.name,modified_ms:file.lastModified,mime:file.type||undefined},{preserve:keep});
      info['CRC-32']=value.crc32;
      output=JSON.stringify(value,null,2);
    } else {
      if (format==='textual' && !toggle && codec.hasLeadingTag(input)) {
        throw Error('Input starts with a reserved tag. Enable “Allow literal leading tags” to encode it.');
      }
      output=codec.encode(input,{textual:format!=='text',untagged:format==='payload',preserve:keep});
    }
  }
  const bytes=utf8.encode(output);
  const container=format==='container';
  const filename=container ? file.name+'.pbf.json' : /\.pbt$/i.test(file.name)?file.name:file.name+'.pbt';
  return {bytes,filename,mime:container?'application/json':'text/plain;charset=utf-8',
    text:bytes.length<preview?output:'',info,
    detail:file.size+' → '+bytes.length+' bytes in '+elapsed()+(bytes.length>=preview?' · Preview too large. Use Copy or Download.':'')};
}

if (typeof self!=='undefined') self.onmessage=async ({data})=>{
  try {
    const output=await convert(data,percent=>self.postMessage({kind:'progress',percent}),
      text=>self.postMessage({kind:'preview',text}));
    self.postMessage({kind:'done',...output},[output.bytes.buffer]);
  } catch (error) { self.postMessage({kind:'error',text:error.message}); }
};
