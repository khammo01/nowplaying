const fs=require('fs'), vm=require('vm'), assert=require('assert');
const code=fs.readFileSync(__dirname+'/../scripts/youtube_manual_play_guard.js','utf8');
let count=0;
function setup(host='www.youtube.com',path='/watch',queued=false,initialPlaying=false,arm=true) {
 let now=10000; const listeners={},win=arm?{__nagmenuHDMIUntil:30000}:{},queue=[];
 class Media {
  constructor(){this.tagName='VIDEO';this.paused=true;this.ended=false;this.nativeCalls=0;}
  play(){this.nativeCalls++;this.paused=false; emit('play',{target:this});return Promise.resolve();}
  pause(){const was=!this.paused;this.paused=true;if(was)emit('pause',{target:this});}
  getBoundingClientRect(){return {width:100,height:100,bottom:100,right:100,top:0,left:0};}
  closest(s){return s.startsWith('video')?this:null;}
 }
 const video=new Media();video.paused=!initialPlaying;
 function emit(type,e){const send=()=>{for(const f of listeners[type]||[])f({...e,type});};if(queued && ['play','pause','ended'].includes(type))queue.push(send);else send();}
 function flush(){while(queue.length)queue.shift()();}
 const loc={hostname:host,pathname:path,search:'?v=first'};
 const doc={querySelectorAll:()=>[video],addEventListener:(k,f)=>(listeners[k]??=[]).push(f)};
 const ctx={window:win,location:loc,document:doc,HTMLMediaElement:Media,innerHeight:1000,innerWidth:1000,Date:{now:()=>now},Promise};
 vm.runInNewContext(code,ctx);
 return {video,win,emit,loc,ctx,Media,flush,advance:delta=>now+=delta};
}
function test(name,f){f();count++;console.log('PASS '+name);}
for(const path of ['/watch','/shorts/first']) {
 test(path+' blocks scripted autoplay',()=>{const {video}=setup(undefined,path);video.play();assert(video.paused);assert.equal(video.nativeCalls,0);});
 test(path+' manual video click plays and subsequent auto resume blocked',()=>{const {video,emit}=setup(undefined,path);emit('pointerdown',{isTrusted:true,target:video});video.play();assert(!video.paused);video.pause();video.play();assert(video.paused);});
 test(path+' synthetic click cannot allow',()=>{const {video,emit}=setup(undefined,path);emit('click',{isTrusted:false,target:video});video.play();assert(video.paused);});
 test(path+' keyboard deliberate play',()=>{const {video,emit}=setup(undefined,path);emit('keydown',{isTrusted:true,key:'k',target:video});video.play();assert(!video.paused);});
 test(path+' unrelated typing cannot allow',()=>{const {video,emit}=setup(undefined,path);emit('keydown',{isTrusted:true,key:' ',target:{closest:()=>true}});video.play();assert(video.paused);});
 test(path+' dashboard allows only selected media',()=>{const {video,win,Media}=setup(undefined,path);const other=new Media();win.__nagmenuManualPlay.allow(video);other.play();assert(other.paused);video.play();assert(!video.paused);});
 test(path+' navigation revokes previous item',()=>{const {video,win,emit,loc}=setup(undefined,path);win.__nagmenuManualPlay.allow(video);video.play();emit('yt-navigate-start',{});loc.search='?v=second';video.play();assert(video.paused);});
 test(path+' native event resume blocked',()=>{const {video,emit}=setup(undefined,path);video.paused=false;emit('play',{target:video});assert(video.paused);});
 test(path+' idempotent injection preserves manual playback',()=>{const {video,win,ctx}=setup(undefined,path);win.__nagmenuManualPlay.allow(video);video.play();vm.runInNewContext(code,ctx);assert(!video.paused);});
 test(path+' ended item cannot repeat',()=>{const {video,win,emit}=setup(undefined,path);win.__nagmenuManualPlay.allow(video);video.play();video.ended=true;emit('ended',{target:video});video.ended=false;video.play();assert(video.paused);});
}
test('queued old pause does not undo deliberate Play',()=>{const {video,win,flush}=setup(undefined,'/watch',true,false);win.__nagmenuManualPlay.allow(video);video.play();flush();assert(!video.paused);});
test('synchronous pause/play cannot reuse consent',()=>{const {video,win,flush}=setup(undefined,'/watch',true);win.__nagmenuManualPlay.allow(video);video.play();flush();video.pause();video.play();flush();assert(video.paused);});
test('non YouTube untouched',()=>{const {video,win}=setup('netflix.com');video.play();assert(!video.paused);assert(!win.__nagmenuManualPlay);});
test('stable or missing HDMI marker does not intercept native playback',()=>{const {video,win}=setup(undefined,'/watch',false,false,false);video.play();assert(!video.paused);assert(!win.__nagmenuManualPlay);});
test('expires at 20s without resuming manually paused media',()=>{const {video,ctx,advance}=setup();video.play();assert(video.paused);advance(20000);assert(video.paused);vm.runInNewContext(code,ctx);video.play();assert(!video.paused);});
console.log(count+' cases passed');
