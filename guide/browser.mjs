// Optional release check. Use a clean Chromium profile and public fixtures only.
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {mkdtempSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';

const url=process.argv[2] || pathToFileURL('README.html').href;
const profile=mkdtempSync(join(tmpdir(),'pb-browser-'));
const browser=spawn('chromium',['--headless','--no-first-run','--disable-gpu',
  '--disable-background-networking','--disable-sync','--remote-debugging-pipe',
  '--user-data-dir='+profile,'about:blank'],{stdio:['ignore','ignore','ignore','pipe','pipe']});
const pending=new Map();
const pages=new Map();
let serial=0,buffer='';
browser.stdio[4].setEncoding('utf8').on('data',chunk=>{
  buffer+=chunk;
  while(buffer.includes('\0')){
    const boundary=buffer.indexOf('\0');
    const msg=JSON.parse(buffer.slice(0,boundary));
    buffer=buffer.slice(boundary+1);
    if(msg.method==='Runtime.exceptionThrown') console.error(msg.params.exceptionDetails.exception?.description);
    if(msg.method==='Page.loadEventFired') pages.get(msg.sessionId)?.();
    pending.get(msg.id)?.(msg);
    pending.delete(msg.id);
  }
});
function send(method,params={},sessionId) {
  return new Promise((resolve,reject)=>{
    const id=++serial;
    const timer=setTimeout(()=>reject(Error('No response: '+method)),45000);
    pending.set(id,msg=>{
      clearTimeout(timer);
      if(msg.error) reject(Error(msg.error.message));
      else resolve(msg.result);
    });
    browser.stdio[3].write(JSON.stringify({method,params,id,sessionId})+'\0');
  });
}
try {
  for (const [width,disabled] of [[1200,false],[375,false],[360,true]]) {
    const {targetId}=await send('Target.createTarget',{url:'about:blank'});
    const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true});
    const tab=(m,p)=>send(m,p,sessionId);
    const navigate=async (method,params)=>{
      const event=new Promise((resolve,reject)=>{
        const timer=setTimeout(()=>reject(Error('No page load: '+method)),45000);
        pages.set(sessionId,()=>{clearTimeout(timer);pages.delete(sessionId);resolve();});
      });
      await Promise.all([tab(method,params),event]);
    };
    const js=async expression=>{
      const r=await tab('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});
      if(r.exceptionDetails) throw Error(r.exceptionDetails.exception.description);
      return r.result.value;
    };
    const wait=expr=>js('new Promise((ok,no)=>{const t=setTimeout(()=>no(Error(document.body.innerText.slice(0,900))),20000);function check(){if('+expr+'){clearTimeout(t);ok(true)}else requestAnimationFrame(check)}check()})');
    await tab('Runtime.enable');
    await tab('Page.enable');
    await tab('Emulation.setDeviceMetricsOverride',{width,height:950,deviceScaleFactor:1,mobile:width<600});
    await tab('Emulation.setScriptExecutionDisabled',{value:disabled});
    await navigate('Page.navigate',{url});
    assert.ok(await js('document.readyState==="complete" && !!document.querySelector("#lab")'));
    assert.ok(await js('document.documentElement.scrollWidth===document.documentElement.clientWidth'));
    assert.ok(await js('document.querySelector(".console").innerText.includes("Hi·ˮ⧷Ż¶")'));
    if(disabled) {
      assert.ok(await js('document.querySelector("#live").hidden'));
      console.log('Static narrow fallback passed');
      continue;
    }
    const ready='byId("status").textContent.includes("verified")';
    await wait(ready+' && byId("tty").querySelector("canvas")');
    assert.equal(await js('wire.value'),'Hi·ˮ⧷Ż¶');
    assert.ok(await js('document.documentElement.scrollWidth===document.documentElement.clientWidth'));
    console.log(width,await js('[document.activeElement.tagName,document.activeElement.closest("#tty")!==null,window.scrollY,byId("decoded").textContent]'));
    if(width<600) assert.equal(await js('document.activeElement.tagName'),'BODY');
    else assert.ok(await js('document.activeElement===byId("tty") && !window.scrollY'));
    // Observe actual painted frames, not just the terminal's configuration.
    await js(`
      const tty=byId("tty"), canvas=tty.querySelector("canvas");
      const hasBlock=()=>{
        const data=canvas.getContext("2d").getImageData(0,0,canvas.width,canvas.height).data;
        let pixels=0;
        for(let i=0;i<data.length;i+=4) {
          if(data[i]===207 && data[i+1]===249 && data[i+2]===129) pixels++;
        }
        return pixels>48;
      };
      tty.focus({preventScroll:true});
    `);
    const transparent='rgba(0, 0, 0, 0)';
    assert.equal(await js('getComputedStyle(tty).caretColor'),transparent);
    assert.notEqual(await js('getComputedStyle(hex).caretColor'),transparent);
    await wait('hasBlock()');
    await wait('!hasBlock()');
    await wait('hasBlock()');
    await js('tty.querySelector("textarea").focus({preventScroll:true})');
    assert.equal(await js('getComputedStyle(document.activeElement).caretColor'),transparent);
    await wait('!hasBlock()');
    await js('hex.focus({preventScroll:true})');
    await wait('hasBlock()');
    if(process.argv.includes('--capture')){
      const shot=async (name,clip)=>writeFileSync(name,Buffer.from((await tab('Page.captureScreenshot',{clip,captureBeyondViewport:true})).data,'base64'));
      await shot('result-view-'+width+'.png',{x:0,y:0,width,height:width<600?1900:1200,scale:1});
      if(width===1200){
        await shot('guide/preview.png',{x:0,y:0,width,height:630,scale:1});
        await shot('guide/icon.png',await js('(()=>{let {x,y,width,height}=byId("logo").getBoundingClientRect();return {x,y,width,height,scale:6}})()'));
      }
    }
    await js('byId("cjk").click()');await wait(ready);
    assert.ok(await js('wire.value.startsWith("\\uf000ρΤ1_中文")'));
    await js('byId("url").click()');await wait(ready);
    assert.ok(await js('wire.value.includes("https://")'));
    await js('hex.value="0g";run()');
    assert.ok(await js('!wire.value && byId("feedback").textContent.includes("hex")'));
    await js('hex.value="00".repeat(257);run()');
    assert.ok(await js('byId("feedback").textContent.includes("256")'));
    await js('byId("cjk").click();byId("reset").click()');await wait(ready);
    assert.equal(await js('wire.value'),'Hi·ˮ⧷Ż¶');
    await js('byId("tty").focus()');
    for(const key of '41 00 ff\r') {
      const code=key==='\r'?'Enter':key===' '?'Space':key==='f'?'KeyF':'Digit'+key;
      await tab('Input.dispatchKeyEvent',{type:'keyDown',key:key==='\r'?'Enter':key,code,text:key});
    }
    await wait(ready+' && byId("decoded").textContent==="41 00 ff"');
    await js('document.querySelector("a[href=\\"#modes\\"]").click()');
    await wait('location.hash==="#modes"');
    await navigate('Page.reload');
    assert.ok(await js('location.hash==="#modes" && !!document.querySelector("#modes") && document.readyState==="complete"'));
    await js('history.back()');await wait('!location.hash');
    await js('history.forward()');await wait('location.hash==="#modes"');
    await send('Target.closeTarget',{targetId});
    console.log('PASS',width);
  }
} finally { await send('Browser.close'); }
