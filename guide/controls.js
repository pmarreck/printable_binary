// Elm owns the editable line. The pinned renderer owns Ghostty, including
// input focus, selection, sizing, disposal and the one cursor pass.
function registerPrompt(emit) {
  customElements.define('pb-prompt',class extends HTMLElement {
    static observedAttributes=['data-frame'];

    async connectedCallback() {
      try {
        await GhosttyWeb.init();
        if (!this.isConnected) return;
        const term=this.term=new GhosttyWeb.Terminal({
          cols:40,rows:10,fontSize:15,scrollback:0,cursorBlink:false,
          fontFamily:ghosttyFont,
          theme:{background:'#193549',foreground:'#ffffff',yellow:'#ffc600',cursor:'#cff981',cursorAccent:'#193549'}
        });
        this.renderer=openGhostty(term,this,{
          rows:10,label:'Hex prompt',autoFocus:true,
          onData:text=>emit({kind:'key',text:text.slice(0,1024)}),
          onPaste:text=>emit({kind:'paste',text:text.slice(0,1024)}),
          onFit:columns=>emit({kind:'resize',columns}),
          now:()=>performance.now()
        });
        this.paint();
      } catch(error) {
        emit({kind:'terminalError',text:'Terminal unavailable. Use the hex field. '+error.message});
      }
    }

    attributeChangedCallback() {
      if (this.renderer) this.paint();
    }

    paint() {
      const {line,source,preview,status,cursor}=JSON.parse(this.dataset.frame);
      const width=Math.max(1,this.term.cols-6);
      const short=Array.from(preview).slice(0,Math.floor(width/2)).join('');
      this.renderer.paint({
        output:['in   '+source.slice(0,width),'out  '+short,'     '+status.slice(0,width)],
        prefix:'hex > ', text:line, cursor
      });
    }

    disconnectedCallback() {
      this.renderer?.dispose();
      this.renderer=null;
    }
  });
}
