
// Only allow the three lab modes. These streams exist for a single message.
self.onmessage = ({data:{module,bytes,mode,keep}}) => {
  try {
    const program = new WebAssembly.Module(Uint8Array.from(atob(module), c=>c.charCodeAt(0)));
    const args = mode==='bytes' ? [] : mode==='tag' ? ['--textual'] : ['--textual','--untagged'];
    if (keep) args.push('-P',keep);
    const decode = mode==='tag' ? ['--decode-auto','--strict'] : ['-d','--strict',...args];
    const run = (args,input) => {
      const result = runCli(program,['printable-binary',...args],input);
      if (result.status) throw Error(new TextDecoder().decode(result.stderr).split('\n')[0] || 'CLI rejected the input');
      return result.stdout;
    };
    const wire = run(args,bytes);
    const output = run(decode,wire);
    if (output.length !== bytes.length || !bytes.every((b,i)=>output[i]===b)) throw Error('Byte mismatch on strict decode');
    self.postMessage({wire,output,args,decode});
  } catch(e) { self.postMessage({error:e.message}); }
};
