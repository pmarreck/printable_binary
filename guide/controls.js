// UI helpers: one cancellable job and a line prompt, no command interpreter.
function jobs(source,done) {
  let active, timer;
  const stop = () => {
    clearTimeout(timer);
    active?.terminate();
    active=null;
  };
  return {stop, start(data) {
    stop();
    const url=URL.createObjectURL(new Blob([source],{type:'text/javascript'}));
    try { active=new Worker(url); } finally { URL.revokeObjectURL(url); }
    const worker=active;
    const finish = result => {
      if (worker !== active) return;
      stop();
      done(result);
    };
    worker.onmessage=e=>finish(e.data);
    worker.onerror=()=>finish({error:'Worker unavailable. Use the CLI example above.'});
    timer=setTimeout(()=>finish({error:'Stopped after 10 seconds. Try fewer bytes.'}),10000);
    worker.postMessage(data);
  }};
}

async function mountPrompt(element,onLine) {
  await GhosttyWeb.init();
  // open() normally focuses twice, including on touch devices.
  class Prompt extends GhosttyWeb.Terminal {
    focus() {
      if (matchMedia('(min-width: 900px)').matches && !matchMedia('(pointer: coarse)').matches &&
          document.activeElement===document.body && !location.hash) {
        element.focus({preventScroll:true});
      }
    }
  }
  const term=new Prompt({
    cols:40,rows:5,fontSize:15,scrollback:0,
    fontFamily:'"Berkeley Mono",monospace',
    theme:{background:'#193549',foreground:'#ffffff',yellow:'#ffc600',cursor:'#cff981'}
  });
  element.parentElement.hidden=false;
  term.open(element);
  // Ghostty can focus either its editable host or its keyboard input.
  const syncCursor=()=>{
    term.options.cursorBlink=document.hasFocus() && element.matches(':focus-within');
  };
  element.addEventListener('focusin',syncCursor);
  element.addEventListener('focusout',syncCursor);
  window.addEventListener('focus',syncCursor);
  window.addEventListener('blur',syncCursor);
  syncCursor();
  const fit=()=>term.resize(Math.max(18,Math.floor(element.clientWidth/10)),5);
  fit();
  new ResizeObserver(fit).observe(element);
  let line='';
  const show = answer => {
    line='';
    term.write('\x1bc'+answer+'\r\n\x1b[33mhex > \x1b[0m');
  };
  term.onData(data=>{
    if (data.includes('\x1b')) return;
    for(const c of data.slice(0,80)) {
      if(c==='\r'||c==='\n') {
        const value=line; line='';
        if(value.trim()) onLine(value);
        return;
      }
      if(c==='\x7f'||c==='\b') {
        if(line) { line=line.slice(0,-1); term.write('\b \b'); }
      } else if(c>=' ' && c<='~' && line.length<term.cols-8) {
        line+=c;term.write(c);
      }
    }
  });
  return show;
}
