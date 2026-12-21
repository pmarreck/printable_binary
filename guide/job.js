// Each invocation receives only argv and three memory pipes.
self.onmessage = ({data:{module,bytes,args,decode}}) => {
  try {
    const program = new WebAssembly.Module(Uint8Array.from(atob(module), c=>c.charCodeAt(0)));
    const text = bytes => new TextDecoder('utf-8',{ignoreBOM:true}).decode(bytes);
    const hex = bytes => Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join(' ');
    const run = (argv,input) => runCli(program,['printable-binary',...argv],input);
    const source = Uint8Array.from(bytes);
    const first = run(args,source);
    const info = {stderr:text(first.stderr)};
    let recovered = hex(first.stdout);
    let code = first.status;
    if (decode && !code) {
      const second = run(decode,first.stdout);
      info['decode stderr'] = text(second.stderr);
      code = second.status;
      recovered = hex(second.stdout);
      if (!code && (source.length !== second.stdout.length || !source.every((b,i)=>second.stdout[i]===b))) {
        throw Error('Byte mismatch on strict decode.');
      }
    }
    self.postMessage({kind:'done',code,bytes:first.stdout,text:text(first.stdout),recovered,info,
      detail:code ? 'CLI exited with status '+code : decode ? bytes.length+' bytes verified' : 'CLI exited with status 0'});
  } catch (e) { self.postMessage({kind:'error',text:e.message}); }
};
