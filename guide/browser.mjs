// Optional release check. Use a clean Chromium profile and public fixtures only.
import assert from 'node:assert/strict';
import {checkConverter} from './browser-files.mjs';
import {spawn} from 'node:child_process';
import {mkdtempSync,writeFileSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';

const url=process.argv[2]?.includes(':') ? process.argv[2] : pathToFileURL('README.html').href;
const {verifyRenderer}=await import('../result-guide/renderer-check.mjs');
const pulse=readFileSync(new URL('../result-guide/frames.mjs',import.meta.url),'utf8').replace('export ','');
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
    if(msg.method==='Runtime.exceptionThrown') errors.push(msg.params.exceptionDetails.exception?.description);
    if(msg.method==='Runtime.consoleAPICalled' && msg.params.type==='error') errors.push(msg.params.args.map(a=>a.value??a.description));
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
const errors=[];
try {
  for (const [width,disabled] of [[1360,false],[320,false],[375,false],[3440,false],[360,true]]) {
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
    const wait=async expr=>{
      try {
        await js('new Promise((ok,no)=>{const t=setTimeout(()=>no(Error(document.body.innerText.slice(0,1400))),20000);function check(){if('+expr+'){clearTimeout(t);ok(true)}else requestAnimationFrame(check)}check()})');
      } catch (error) {
        throw Error('Waiting for '+expr+' at '+width+': '+error.message+' '+JSON.stringify(errors));
      }
    };
    await tab('Runtime.enable');
    await tab('Page.enable');
    if(width<600) await tab('Emulation.setTouchEmulationEnabled',{enabled:true});
    await tab('Emulation.setDeviceMetricsOverride',{width,height:width===3440?1440:860,deviceScaleFactor:1,mobile:width<600});
    await tab('Emulation.setScriptExecutionDisabled',{value:disabled});
    await navigate('Page.navigate',{url});
    assert.ok(await js('document.readyState==="complete" && !!document.querySelector("#lab")'));
    assert.ok(await js('document.documentElement.scrollWidth===document.documentElement.clientWidth'));
    assert.ok(await js('document.querySelector(".console").innerText.includes("Hi·ˮ⧷Ż¶")'));
    if(disabled) {
      assert.ok(await js('!document.querySelector("#live") && !!document.getElementById("fallback")'));
      console.log('Static narrow fallback passed');
      await checkConverter({url,width,disabled,js,tab,navigate,wait});
      await send('Target.closeTarget',{targetId});
      continue;
    }
    await js(`
      const byId=id=>document.getElementById(id),hex=byId("hex"),wire=byId("wire");
      const change=(id,value)=>{
        const field=byId(id);
        field.value=value;
        field.dispatchEvent(new Event('input',{bubbles:true}));
      };
      const runHex=value=>{change('hex',value);byId('run').click()};
    `);
    const ready='byId("status").textContent.includes("verified")';
    await wait(ready+' && byId("tty").querySelector("canvas")');
    const summary='document.querySelector("details:last-of-type summary")';
    assert.equal(await js('getComputedStyle('+summary+').cursor'),'pointer');
    assert.equal(await js('getComputedStyle('+summary+', "::marker").cursor'),'pointer');
    assert.equal(await js('wire.value'),'Hi·ˮ⧷Ż¶');
    assert.ok(await js('[...document.querySelectorAll(".cell")].every(c=>c.scrollWidth<=c.clientWidth)'),'byte labels fit');
    assert.ok(await js('document.documentElement.scrollWidth===document.documentElement.clientWidth'));
    console.log(width,await js('[document.activeElement.tagName,document.activeElement.closest("#tty")!==null,window.scrollY,byId("decoded").textContent]'));
    if(width<600) assert.equal(await js('document.activeElement.tagName'),'BODY');
    else assert.ok(await js('document.activeElement===byId("tty") && !window.scrollY'));
    // Observe actual painted frames, not just the terminal's configuration.
    await js(`
      const tty=byId("tty"), canvas=tty.querySelector("canvas");
      const painted=(line,offset)=>{
        if (JSON.parse(tty.dataset.frame).line!==line) return false;
        const {width,height}=tty.term.renderer.getMetrics();
        const x=(6+offset)%tty.term.cols,y=3+Math.floor((6+offset)/tty.term.cols);
        const data=canvas.getContext("2d").getImageData(x*width,y*height,width,height).data;
        let pixels=0;
        for(let i=0;i<data.length;i+=4) if(data[i]===207 && data[i+1]===249 && data[i+2]===129) pixels++;
        return pixels>width*height/3;
      };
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
    const colors=await js(`(async()=>{
      ${pulse}
      let time=0;
      performance.now=()=>time;
      try {
        return await checkPulse(tty.term,tty,x=>time=x);
      } finally {
        delete performance.now;
        tty.paint();
        hex.focus({preventScroll:true});
      }
    })()`);
    assert.equal(colors.length,5);
    console.log('Painted cursor',colors);
    await wait('hasBlock()');
    if(width===1360){
      await verifyRenderer(js);
      const [x,y,start]=await js(`(()=>{
        Object.defineProperty(navigator,'clipboard',{value:{writeText:async text=>{window.copied=text}}});
        canvas.scrollIntoView();
        const rect=canvas.getBoundingClientRect();
        return [rect.left+3,rect.top+7,scrollY];
      })()`);
      assert.ok(start>0);
      for(const type of ['mousePressed','mouseMoved','mouseReleased']){
        await tab('Input.dispatchMouseEvent',{type,x:type==='mousePressed'?x:x+55,y,button:'left',buttons:type==='mouseReleased'?0:1,clickCount:1});
        assert.equal(await js('scrollY'),start,'selection scrolled on '+type);
      }
      assert.match(await js('window.copied'),/^in   4/);
    }
    if(process.argv.includes('--capture')){
      const shot=async (name,clip)=>writeFileSync(name,Buffer.from((await tab('Page.captureScreenshot',{clip,captureBeyondViewport:true})).data,'base64'));
      await shot('result-view-'+width+'.png',{x:0,y:0,width,height:width<600?1900:1200,scale:1});
      if(width===1200){
        await shot('guide/preview.png',{x:0,y:0,width,height:630,scale:1});
        await shot('guide/icon.png',await js('(()=>{let {x,y,width,height}=byId("logo").getBoundingClientRect();return {x,y,width,height,scale:6}})()'));
      }
    }
    await js('byId("cjk").click()');await wait(ready+' && hex.value.startsWith("e4") && wire.value.includes("中文")');
    assert.ok(await js('wire.value.startsWith("\\uf000ρΤ1_中文")'));
    await js('byId("url").click()');await wait(ready+' && wire.value.includes("https://")');
    assert.ok(await js('wire.value.includes("https://")'));
    await js('runHex("0g")');
    await wait('!wire.value && byId("feedback").textContent.includes("hex")');
    await js('runHex("00".repeat(257))');
    await wait('byId("feedback").textContent.includes("256")');
    await js('change("hex","41");byId("help").click()');
    await wait('!!byId("argv") && byId("size").textContent.includes("exit 0")');
    await js('change("argv",JSON.stringify(["--not-a-real-option"]));runHex("3a 00 41")');
    await wait('byId("size").textContent.match(/exit [1-9]/) && !!byId("diagnostics").textContent');
    await js('change("argv",JSON.stringify(["-P",":"]));byId("run").click()');
    await wait('wire.value===":·A" && byId("size").textContent.includes("exit 0")');
    await js('runHex("39 3a e2 98 83 3f")');
    await wait('byId("size").textContent.includes("exit 0") && wire.value.startsWith("9:")');
    if(width===1360){
      await js('const guest=byId("module").textContent;byId("module").textContent="";runHex("62")');
      await wait('!wire.value && byId("status").textContent==="Stopped"');
      await js('byId("cjk").click()');
      await wait('hex.value.startsWith("e4") && !wire.value && byId("status").textContent==="Stopped"');
      await js('byId("module").textContent=guest;byId("run").click()');
      await wait(ready+' && wire.value.includes("中文")');
    }
    await js('byId("cjk").click();byId("reset").click()');await wait(ready+' && hex.value.startsWith("48")');
    assert.equal(await js('wire.value'),'Hi·ˮ⧷Ż¶');
    const key=async value=>{
      const named={Enter:13,ArrowLeft:37,ArrowRight:39,ArrowUp:38,ArrowDown:40,Home:36,End:35,Backspace:8,Delete:46};
      const code=named[value]?value:value===' '?'Space':/\d/.test(value)?'Digit'+value:'Key'+value.toUpperCase();
      const props={key:value,code,windowsVirtualKeyCode:named[value]||value.toUpperCase().charCodeAt(0)};
      await tab('Input.dispatchKeyEvent',{type:'keyDown',...props,text:value==='Enter'?'\r':named[value]?'':value});
      await tab('Input.dispatchKeyEvent',{type:'keyUp',...props});
    };
    const type=async s=>{for(const c of s) await key(c)};
    const painted=(line,offset)=>wait('painted('+JSON.stringify(line)+','+offset+')');
    await js('tty.focus({preventScroll:true})');
    await type('41 00 ff');await key('Enter');
    await wait(ready+' && byId("decoded").textContent==="41 00 ff"');
    await type('82 2');await key('ArrowLeft');
    await painted('82 2',3);
    await key('8');await painted('82 82',4);
    await key('Enter');
    await wait(ready+' && byId("decoded").textContent==="82 82"');
    const inserted=await js('wire.value');
    await type('82 82');await key('Enter');
    await wait(ready+' && byId("decoded").textContent==="82 82" && !JSON.parse(tty.dataset.frame).line');
    assert.equal(await js('wire.value'),inserted);
    await type('abff');await key('ArrowLeft');
    await key('Backspace');await key('Delete');
    await painted('ab',2);
    await key('Home');await key('ArrowLeft');await painted('ab',0);
    await key('ArrowRight');await key('ArrowUp');await painted('82 82',5);
    await key('ArrowDown');await painted('ab',1);
    await key('End');await key('ArrowRight');await painted('ab',2);
    await js(String.raw`
      const paste=new DataTransfer();
      paste.setData('text/plain',' 01 23 45 67 89 ab cd ef 00\n');
      tty.dispatchEvent(new ClipboardEvent('paste',{clipboardData:paste,bubbles:true,cancelable:true}));
    `);
    const line='ab 01 23 45 67 89 ab cd ef 00';
    await painted(line,line.length);
    assert.equal(await js('hex.value'),'82 82','paste must not submit');
    await key('ArrowLeft');
    await js('tty.style.width=(tty.term.renderer.getMetrics().width*19)+"px"');
    await wait('tty.term.cols===19');
    await painted(line,line.length-1);
    await js('hex.focus({preventScroll:true});tty.style.width="";tty.focus({preventScroll:true})');
    await wait('tty.term.cols===Math.min(256,Math.floor(tty.clientWidth/tty.term.renderer.getMetrics().width))');
    await painted(line,line.length-1);
    await key('Enter');
    await wait(ready+' && byId("decoded").textContent==='+JSON.stringify(line));
    await js(summary+'.focus()');
    await tab('Input.dispatchKeyEvent',{type:'keyDown',key:'Enter',code:'Enter',windowsVirtualKeyCode:13,text:'\r'});
    await tab('Input.dispatchKeyEvent',{type:'keyUp',key:'Enter',code:'Enter',windowsVirtualKeyCode:13});
    await wait(summary+'.parentElement.open');
    if(width===375){
      const point=await js('(()=>{const s='+summary+';s.scrollIntoView();const rect=s.getBoundingClientRect();return {x:rect.left+20,y:rect.top+15}})()');
      await tab('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[point]});
      await tab('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
      await wait('!'+summary+'.parentElement.open');
    }
    await js('document.querySelector("a[href=\\"#modes\\"]").click()');
    await wait('location.hash==="#modes"');
    await navigate('Page.reload');
    assert.ok(await js('location.hash==="#modes" && !!document.querySelector("#modes") && document.readyState==="complete"'));
    await js('history.back()');await wait('!location.hash');
    await js('history.forward()');await wait('location.hash==="#modes"');
    await checkConverter({url,width,disabled,js,tab,navigate,wait});
    await send('Target.closeTarget',{targetId});
    console.log('PASS',width);
  }
  assert.deepEqual(errors,[]);
} finally { await send('Browser.close'); }
