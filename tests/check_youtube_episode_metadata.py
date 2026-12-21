"""Verify the official watch-page show labels, using macOS JavaScript."""
import json
from pathlib import Path
import re
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'safari_youtube_nowplaying.applescript').read_text()
start = source.index('" const showMeta=')
stop = source.index('" const subscriber_count=pageMetadataMatchesCurrent', start)
chunks = re.findall(r'^\s*("(?:\\.|[^"\\])*")\s*&', source[start:stop], re.MULTILINE)
code = '\n'.join(json.loads(chunk) for chunk in chunks)
fixture = r"""
function fixtureCase(labels, channel='YouTube Movies and TV', match=true, path='/watch') {
  const doc={querySelectorAll:()=>labels.map(innerText=>({innerText}))};
  return new Function('isYoutube','channel','pageMetadataMatchesCurrent','location','document',
    code+'\nreturn JSON.stringify(showMeta)')(true,channel,match,{pathname:path},doc);
}
const checks = [
  [fixtureCase(['Corner Gas S1 E3']), '{"name":"Corner Gas","code":"S1E3"}'],
  [fixtureCase(['Corner Gas Season 1, Episode 3']), '{"name":"Corner Gas","code":"S1E3"}'],
  [fixtureCase(['Corner Gas S1 E3','Corner Gas S1 E3']), '{"name":"Corner Gas","code":"S1E3"}'],
  [fixtureCase(['Corner Gas S1 E3','Other Show S2 E4']), 'null'],
  [fixtureCase(['Corner Gas S1 E3'], 'YouTube Movies and TV', false), 'null'],
  [fixtureCase(['Corner Gas S1 E3'], 'Normal channel'), 'null'],
  [fixtureCase(['Corner Gas S1 E3'], 'YouTube Movies and TV', true, '/shorts/a'), 'null'],
  [fixtureCase(['Corner Gas']), 'null'],
];
checks.forEach(([got,want], i) => { if(got!==want) throw Error(i+': '+got+' expected '+want); });
console.log('Passed 8 official show episode metadata checks.');
"""
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / 'test.js'
    script.write_text('const code=' + json.dumps(code) + ';\n' + fixture)
    subprocess.run(['/usr/bin/osascript', '-l', 'JavaScript', str(script)], check=True)
