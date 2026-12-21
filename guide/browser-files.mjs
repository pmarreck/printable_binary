import assert from 'node:assert/strict';

// CDP drives the production Elm app, including its worker, real File objects,
// drag/drop and Blob download path. Only the browser's save dialog is replaced.
export async function checkConverter({url,width,disabled,js,tab,navigate,wait}) {
  const app=new URL('index.html#decode',url).href;
  await navigate('Page.navigate',{url:app});
  if (disabled) {
    assert.ok(await js('document.getElementById("fallback").textContent.includes("printable-binary -d")'));
    return;
  }
  await wait('document.querySelector("#decodePanel:not([hidden])")');
  await js(String.raw`
    const el=id=>document.getElementById(id);
    const change=(id,value)=>{
      const field=el(id);
      field.value=value;
      field.dispatchEvent(new Event('input',{bubbles:true}));
    };
    const pick=(id,data,drop=false)=>{
      const files=new DataTransfer();
      files.items.add(new File([Array.isArray(data)?Uint8Array.from(data):data],'fixture.bin'));
      if(drop) el(id).dispatchEvent(new DragEvent('drop',{bubbles:true,dataTransfer:files}));
      else {
        el(id).files=files.files;
        el(id).dispatchEvent(new Event('change',{bubbles:true}));
      }
    };
    const format=key=>document.querySelector('input[name=encfmt][value="'+key+'"]').click();
    HTMLAnchorElement.prototype.click=new Proxy(HTMLAnchorElement.prototype.click,{
      apply(target,link,args) {
        if (!link.download) return Reflect.apply(target,link,args);
        window.saved=fetch(link.href).then(r=>r.arrayBuffer()).then(b=>[link.download,...new Uint8Array(b)]);
      }
    });
  `);
  const fits='document.documentElement.scrollWidth===document.documentElement.clientWidth';
  assert.ok(await js(fits),'decode overflow at '+width);
  const encode=async()=>{
    await js('el("tabEncode").click()');
    await wait('!el("encodePanel").hidden && location.hash==="#encode"');
  };
  const decode=async()=>{
    await js('el("tabDecode").click()');
    await wait('!el("decodePanel").hidden && location.hash==="#decode"');
  };
  const download=async expected=>{
    await wait('!el("decDownloadBtn").disabled');
    await js('window.saved=null;el("decDownloadBtn").click()');
    await wait('window.saved');
    assert.deepEqual(await js('window.saved'),['decoded.bin',...expected]);
  };
  const invalid=async (side,message)=>{
    await wait('el("'+side+'Stats").textContent.includes("'+message+'") && el("'+side+'DownloadBtn").disabled');
    assert.equal(await js('window.saved=null;el("'+side+'DownloadBtn").click();window.saved'),null);
  };
  const bytes=s=>Array.from(new TextEncoder().encode(s));
  await js('change("decodeInput","Hi·¶")');
  await wait('!el("decodeBtn").disabled');
  await js('el("decodeBtn").click()');
  await download([72,105,0,10]);
  await encode();
  assert.ok(await js(fits),'encode overflow at '+width);
  if(width===1360){
    await tab('Emulation.setPageScaleFactor',{pageScaleFactor:2});
    assert.equal(await js('visualViewport.scale'),2);
    await tab('Emulation.resetPageScaleFactor');
  }
  await js('pick("fileInput","中 ¶\\n")');
  await wait('el("encOutput").value==="ťȋĥ␣ĺİ¶"');
  await js('format("textual")');
  await wait('el("encOutput").value==="\\uf000ρΤ1_中 \\uf000¶¶"');
  await decode();
  await js('pick("decodeFileInput",el("encOutput").value,true)');
  await wait('el("decodeInput").value===el("encOutput").value');
  await download(bytes('中 ¶\n'));
  await encode();
  await js('format("payload")');
  await wait('el("encOutput").value==="中 \\uf000¶¶"');
  await decode();
  await js('change("decodeMode","payload");pick("decodeFileInput","  中文  ")');
  await wait('el("decodeInput").value==="  中文  "');
  await download(bytes('  中文  '));
  await js('pick("decodeFileInput",[255,13,10])');
  await wait('el("decStats").textContent.includes("Recovered 1 invalid events (3 bytes)")');
  await download([255,13,10]);
  await js('el("strictDecode").click()');
  await invalid('dec','Invalid encoded input');
  assert.equal(await js('el("decodeInput").value'),'\ufffd\n','retain editable preview after failure');
  await js('change("decodeMode","auto");pick("decodeFileInput","\\uf000ρΒ_·¶")');
  await download([0,10]);
  await encode();
  await js('format("textual");pick("fileInput","\\uf000ρΤ1_")');
  await invalid('enc','leading tags');
  await js('el("rawInput").click()');
  await wait('el("encOutput").value==="\\uf000ρΤ1_\\uf000\\uf000ρΤ1_"');
  await js('format("payload");change("encodePreserve",\'"\');pick("fileInput",\'"ˮ\')');
  await wait('el("encOutput").value===\'"ˮ\'');
  await decode();
  await js('change("decodeMode","payload");change("decodePreserve",\'"\');pick("decodeFileInput",el("encOutput").value)');
  await wait('el("decodeInput").value===\'"ˮ\'');
  await download(bytes('"ˮ'));
  await js('change("decodePreserve","")');
  await invalid('dec','Invalid encoded input');
  await encode();
  await js('format("textual")');
  await invalid('enc','preserve');
  await js('format("text")');
  await wait('el("encOutput").value.startsWith(\'"\')');
  await js('el("encClearBtn").click()');
  await wait('el("encDownloadBtn").disabled && !el("encOutput").value');
  assert.equal(await js(`document.body.dispatchEvent(new DragEvent("drop",{bubbles:true,cancelable:true,dataTransfer:(()=>{
    const data=new DataTransfer(); data.items.add(new File(['x'],'off-target'));return data;
  })()}))`),false,'off-target drop must not navigate');
  if(width===1360){
    // Hold the completion at the worker boundary, cancel, then invoke the
    // late callback. A stale result must not restore the old download.
    await js(`
      const NativeWorker=window.Worker;
      window.Worker=class {
        postMessage(){window.late=this.onmessage}
        terminate(){window.terminated=true}
      };
      pick("fileInput","delayed");
    `);
    await wait('window.late && document.querySelector("#encStats button")');
    await js('document.querySelector("#encStats button").click()');
    await wait('window.terminated && el("encStats").textContent.includes("Canceled")');
    await js(`
      window.Worker=NativeWorker;
      window.late({data:{kind:'done',bytes:new Uint8Array([88]),text:'X',info:{},detail:'stale'}});
      new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve(true))))
    `);
    assert.ok(await js('el("encDownloadBtn").disabled && !el("encOutput").value'));
    await js('history.back()');
    await wait('location.hash==="#decode" && !el("decodePanel").hidden');
    await navigate('Page.reload');
    await wait('!document.getElementById("decodePanel").hidden');
    await js('window.Worker=undefined');
    await js('document.getElementById("decodeInput").focus()');
    await tab('Input.insertText',{text:'foo'});
    await wait('!document.getElementById("decodeBtn").disabled');
    await js('document.getElementById("decodeBtn").click()');
    await wait('document.getElementById("decStats").textContent.includes("Cannot start worker")');
  }
  console.log('PASS: Elm file controls, downloads and recovery',width);
}
