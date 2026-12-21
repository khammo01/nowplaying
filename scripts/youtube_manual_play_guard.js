/* YouTube-only temporary HDMI manual-play gate. No polling, input logging, or other-site hooks.
 * Reinjected idempotently by NowPlaying's existing browser probes.
 * A fresh page can autoplay before its first probe; this is not a document-start extension.
 */
(() => {
  'use strict';
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return 'not-youtube';
  const until=Number(window.__nagmenuHDMIUntil)||0;
  const now=Date.now();
  if (window.__nagmenuManualPlay?.version===2) return 'legacy-refresh-required';
  if (window.__nagmenuManualPlay?.version===3) {
    window.__nagmenuManualPlay.arm(until);
    return 'installed';
  }
  if (!(until>now && until-now<=20000)) return 'inactive';
  let deadline=until;
  const guarded=()=>Date.now()<deadline;
  const nativePlay = HTMLMediaElement.prototype.play;
  const nativePause = HTMLMediaElement.prototype.pause;
  const grants = new WeakMap(), active = new WeakMap();
  let blocked = 0;
  const key = () => location.pathname + location.search;
  const videos = () => [...document.querySelectorAll('video')];
  const visible = v => { const r=v.getBoundingClientRect(); return r.width>0&&r.height>0&&r.bottom>0&&r.right>0&&r.top<innerHeight&&r.left<innerWidth; };
  const targetVideo = () => videos().find(visible) || videos()[0];
  const grant = v => { if (v instanceof HTMLMediaElement) grants.set(v,{key:key(),until:Date.now()+1200}); };
  const allowed = v => {
    const g=grants.get(v);
    if(g && g.key===key() && g.until>=Date.now()) { grants.delete(v); active.set(v,key()); return true; }
    return !v.paused && !v.ended && active.get(v)===key();
  };
  const stop = v => { active.delete(v); grants.delete(v); nativePause.call(v); };
  const wrapper = function(...args) {
    if(!guarded() || this.tagName!=='VIDEO') return nativePlay.apply(this,args);
    if(allowed(this)) return nativePlay.apply(this,args);
    blocked++; nativePause.call(this);
    // YouTube frequently ignores rejected play promises. Resolve without playing.
    return Promise.resolve();
  };
  HTMLMediaElement.prototype.play = wrapper;
  // Revoke synchronously: page pause();play() in the same task is not consent.
  HTMLMediaElement.prototype.pause = function(...args) {
    if(this.tagName==='VIDEO') { active.delete(this); grants.delete(this); }
    return nativePause.apply(this,args);
  };
  // Capture also catches native/autoplay starts which bypass the JS method.
  document.addEventListener('play', e => {
    const v=e.target;
    if(!guarded() || v?.tagName!=='VIDEO') return;
    if(active.get(v)===key() || allowed(v)) return;
    blocked++; stop(v);
  },true);
  // A queued old pause event must not revoke a later deliberate Play.
  document.addEventListener('pause', e => { if(e.target?.tagName==='VIDEO' && e.target.paused) active.delete(e.target); },true);
  document.addEventListener('ended', e => { if(guarded() && e.target?.tagName==='VIDEO') stop(e.target); },true);
  const intentional = e => {
    if(!guarded() || !e.isTrusted) return;
    const el=e.target;
    if(el?.closest?.('input,textarea,[contenteditable="true"],[role="textbox"]')) return;
    if(e.type==='keydown') {
      if(e.repeat || e.ctrlKey || e.altKey || e.metaKey || ![' ','k','K'].includes(e.key)) return;
    } else if(!el?.closest?.('video,.ytp-play-button,.ytp-large-play-button,yt-play-button-view-model button')) return;
    const v=el?.tagName==='VIDEO'?el:targetVideo();
    if(v && (v.paused || v.ended)) grant(v);
  };
  document.addEventListener('pointerdown',intentional,true);
  document.addEventListener('click',intentional,true);
  document.addEventListener('keydown',intentional,true);
  // SPA next-video navigation must not inherit permission from the old item.
  document.addEventListener('yt-navigate-start',()=>{if(guarded())videos().forEach(stop);},true);
  window.__nagmenuManualPlay={version:3,allow:grant,arm:t=>{const n=Date.now();if(t>n&&t-n<=20000)deadline=Math.max(deadline,t);},status:()=>({blocked,version:3,guarded:guarded()})};
  return 'installed';
})()
