// One disposable worker per request. Opaque handles keep File and binary
// downloads out of Elm strings, especially for non-UTF-8 input.
function connect(app, map) {
  const workers = new Map();
  const files = new Map();
  const outputs = new Map();
  const events = new AbortController();
  const {signal} = events;
  // Dropping a file outside either picker must not navigate away.
  for (const event of ['dragover','drop']) {
    document.addEventListener(event,e=>{
      if (e.dataTransfer.types.includes('Files')) e.preventDefault();
    },{signal});
  }
  let token = 0;
  const emit = message => {
    if (!signal.aborted) app.ports.receive.send(message);
  };
  customElements.define('pb-file', class extends HTMLElement {
    constructor() {
      super();
      this.addEventListener('dragover', e => e.preventDefault());
      this.addEventListener('dragenter', () => this.toggleAttribute('dragging',true));
      this.addEventListener('dragleave', () => this.removeAttribute('dragging'));
      this.addEventListener('drop', e => {
        this.removeAttribute('dragging');
        e.preventDefault();
        this.pick(e.dataTransfer.files[0]);
      });
      this.addEventListener('change', e => {
        this.pick(e.target.files[0]);
        e.target.value = '';
      });
    }
    pick(file) {
      if (!file) return;
      files.set(this.getAttribute('side'), {token: ++token, file});
      this.dispatchEvent(new CustomEvent('picked', {detail:{token,name:file.name,size:file.size}}));
    }
  });
  const route = () => emit({kind:'route', text:location.hash});
  window.addEventListener('hashchange', route, {signal});

  function stop(id) {
    const active = workers.get(id);
    if (active) {
      workers.delete(id);
      clearTimeout(active.timer);
      active.worker.terminate();
    }
    outputs.delete(id);
  }

  async function save(id, action) {
    const notice = text => emit({kind:'notice', id, text});
    try {
      const {bytes,filename,mime} = outputs.get(id);
      if (action === 'copy') {
        await navigator.clipboard.writeText(new TextDecoder('utf-8',{ignoreBOM:true}).decode(bytes));
        notice('Copied.');
      } else {
        const link = document.createElement('a');
        link.href = URL.createObjectURL(new Blob([bytes], {type:mime}));
        link.download = filename;
        link.click();
        setTimeout(() => URL.revokeObjectURL(link.href), 1000);
      }
    } catch (error) { notice(action+' failed: '+error.message); }
  }

  function request(data) {
    const {id,kind,side} = data;
    const fail = text => {
      stop(id);
      emit({kind:'error',id,text});
    };
    try {
      switch (kind) {
        case 'cancel': case 'discard': return stop(id);
        case 'clear': return files.delete(side);
        case 'copy': case 'download': return save(id,kind);
        case 'lab':
          data.module = document.getElementById('module').textContent;
          break;
        case 'file':
          if (data.token !== undefined) {
            const source = files.get(side);
            if (source?.token !== data.token) throw Error('Select the file again.');
            data.file = source.file;
          } else files.delete(side);
          data.map = map;
          break;
        default: throw Error('Unknown worker request');
      }
      const source = document.getElementById('job').textContent;
      // Chromium rejects blob module workers from file: pages. Keep the
      // script self-contained; user input only travels through postMessage.
      const worker = new Worker('data:text/javascript;charset=utf-8,'+encodeURIComponent(source),{type:'module'});
      const timer = setTimeout(() => fail('Worker time limit exceeded. Try a smaller input.'),kind==='lab'?10000:300000);
      workers.set(id,{worker,timer});
      worker.onerror = event => fail(event.message || 'Worker unavailable. Try the local CLI.');
      worker.onmessageerror = () => fail('Unreadable worker response.');
      worker.onmessage = ({data:reply}) => {
        if (workers.get(id)?.worker !== worker) return;
        if (reply?.kind==='progress') return emit({kind:'progress',id,percent:reply.percent});
        if (reply?.kind==='preview') return emit({kind:'preview',id,text:reply.text});
        stop(id);
        if (reply?.kind==='error') return fail(reply.text);
        if (reply?.kind!=='done' || !(reply.bytes instanceof Uint8Array)) return fail('Invalid worker result.');
        if (kind==='file') outputs.set(id,reply);
        emit({kind:'done',id,size:reply.bytes.length,text:reply.text,detail:reply.detail,
          info:reply.info,code:kind==='lab'?reply.code:0,recovered:kind==='lab'?reply.recovered:''});
      };
      worker.postMessage(data);
    } catch (error) { fail('Cannot start worker: '+error.message); }
  }
  app.ports.send.subscribe(request);
  window.addEventListener('pagehide', e => {
    if (e.persisted) return;
    events.abort();
    app.ports.send.unsubscribe(request);
    for (const id of workers.keys()) stop(id);
    outputs.clear();
    files.clear();
  },{signal});
  return emit;
}
