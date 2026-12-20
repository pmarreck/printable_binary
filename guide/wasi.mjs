// Synchronous adapter for the bundled standalone Emscripten CLI. One guest
// per command. Only argv and three pipes exist; no ambient files or env.
// @big_o {"function":"runCli","id":"guide_stdio","n":"input and output bytes","work":"pipe bytes copied","model":"O(n)"}
export function runCli(module, argv, stdin) {
  const args = argv.map(s => new TextEncoder().encode(s + '\0'));
  const pipes = [stdin, new Uint8Array(32768), new Uint8Array(8192)];
  const pos = [0,0,0];
  const exit = {};
  let status = 0;
  const view = () => new DataView(guest.exports.memory.buffer);
  function transfer(fd, vec, count, size) {
    const mem = view(), bytes = new Uint8Array(mem.buffer);
    const pipe = pipes[fd], start = pos[fd];
    for (let i=0; i<count; ++i, vec+=8) {
      const at = mem.getUint32(vec,true), length = mem.getUint32(vec+4,true);
      const n = Math.min(length,pipe.length-pos[fd]);
      if (fd === 0) bytes.set(pipe.subarray(pos[fd],pos[fd]+n),at);
      else {
        if (n !== length) throw Error('Output limit exceeded');
        pipe.set(bytes.subarray(at,at+n),pos[fd]);
      }
      pos[fd] += n;
      if (n !== length) break;
    }
    mem.setUint32(size,pos[fd]-start,true);
    return 0;
  }
  const guest = new WebAssembly.Instance(module,{wasi_snapshot_preview1:{
    args_sizes_get(count,size) {
      view().setUint32(count,args.length,true);
      view().setUint32(size,args.reduce((n,a)=>n+a.length,0),true);
      return 0;
    },
    args_get(ptr,at) {
      const mem = view();
      for (const arg of args) {
        mem.setUint32(ptr,at,true);
        new Uint8Array(mem.buffer).set(arg,at);
        ptr+=4; at+=arg.length;
      }
      return 0;
    },
    environ_sizes_get(count,size) {
      view().setUint32(count,0,true); view().setUint32(size,0,true); return 0;
    },
    environ_get:()=>0,
    fd_read:(fd,...args)=>fd===0 ? transfer(fd,...args) : 8,
    fd_write:(fd,...args)=>fd===1 || fd===2 ? transfer(fd,...args) : 8,
    fd_close:fd=>fd<3 ? 0 : 8,
    fd_seek:()=>70, // ESPIPE
    fd_fdstat_get(fd,at) {
      if (fd>2) return 8;
      const mem = view();
      new Uint8Array(mem.buffer,at,24).fill(0);
      mem.setUint8(at,6); // stream, not a terminal
      mem.setBigUint64(at+8,fd===0 ? 2n : 64n,true);
      return 0;
    },
    clock_time_get(id,precision,at) {
      view().setBigUint64(at,BigInt(Math.floor(performance.now()*1e6)),true);
      return 0;
    },
    proc_exit(code) { status = code; throw exit; }
  }});
  try { guest.exports._start(); } catch(e) { if (e !== exit) throw e; }
  return {status,stdout:pipes[1].slice(0,pos[1]),stderr:pipes[2].slice(0,pos[2])};
}
