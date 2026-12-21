const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const src = fs.readFileSync(__dirname+'/../safari_youtube_nowplaying.applescript','utf8');
const section=src.slice(src.indexOf(' const showMeta='),src.indexOf(' const subscriber_count=pageMetadataMatchesCurrent'));
const code=section.split('\n').map((line,i)=>(i===0?'"'+line:line.trim()).match(/^("(?:\\.|[^"\\])*")\s*&/)).filter(Boolean).map(m=>JSON.parse(m[1])).join('\n');
function run(labels,{channel='YouTube Movies and TV',match=true,path='/watch'}={}) {
  return vm.runInNewContext(code+'\nJSON.stringify(showMeta)',{
    isYoutube:true,channel,pageMetadataMatchesCurrent:match,location:{pathname:path},
    document:{querySelectorAll(s){
      assert.match(s,/^ytd-watch-metadata a\[href\^="\/show\/"\]/);
      return labels.map(innerText=>({innerText}));
    }}
  });
}
assert.equal(run(['Corner Gas S1 E3']),'{"name":"Corner Gas","code":"S1E3"}');
assert.equal(run(['Corner Gas Season 1, Episode 3']),'{"name":"Corner Gas","code":"S1E3"}');
assert.equal(run(['Corner Gas S1 E3','Corner Gas S1 E3']),'{"name":"Corner Gas","code":"S1E3"}');
assert.equal(run(['Corner Gas S1 E3','Other Show S2 E4']),'null');
assert.equal(run(['Corner Gas S1 E3'],{match:false}),'null');
assert.equal(run(['Corner Gas S1 E3'],{channel:'Some normal channel'}),'null');
assert.equal(run(['Corner Gas S1 E3'],{path:'/shorts/a'}),'null');
assert.equal(run(['Corner Gas']),'null');
console.log('Passed 8 official show episode metadata checks.');
