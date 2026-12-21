"""Exercise real loop filename enrichment with no VLC launch or network calls."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'NowPlaying.sh').read_text()
start = source.index('enrich_vlc_episode_json() {')
function = source[start:source.index('\n}\n', start) + 3]
titles = ['Pilot', 'Light Bulb', 'Wishlist', 'New Tech', 'Student Transfer',
          'Gifted Program', 'Art Teacher', 'Work Family', 'Step Class',
          'Open House', 'Desking', 'Ava vs. Superintendent', 'Zoo Balloon']
cases = [
    ({'filename_guess': f'Abbott Elementary (2021) - S01E{i:02d} - {title} (1080p HMAX WEB-DL x265 Silence).mkv',
      'raw_name': title}, 'Abbott Elementary', title, f'Season 1 · Episode {i}')
    for i, title in enumerate(titles, 1)
]
cases += [
    ({'raw_name':'Other.Show.S02E03.An.Episode.1080p.WEB-DL.mkv'}, 'Other Show', 'An Episode', 'Season 2 · Episode 3'),
    ({'raw_name':'Other Show - S02E03 - An Episode'}, 'Other Show', 'An Episode', 'Season 2 · Episode 3'),
    ({'filename_guess':'', 'raw_name':'Other Show - S02E03 - An Episode.mkv'}, 'Other Show', 'An Episode', 'Season 2 · Episode 3'),
    ({'raw_name':'Other Show - S02E03 - A "quote" and back\\slash.mkv'}, 'Other Show', 'A "quote" and back\\slash', 'Season 2 · Episode 3'),
    ({'raw_name':'Other Show - S02E03 - A\nmultiline title.mkv'}, 'Other Show', 'A multiline title', 'Season 2 · Episode 3'),
    ({'raw_name':'Other Show - S02E03 - A Title (Part One).mkv'}, 'Other Show', 'A Title (Part One)', 'Season 2 · Episode 3'),
]
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / 'test.sh'
    script.write_text('set -u\nCACHE_ROOT="$1"\ncurl() { return 1; }\n' + function + '\nenrich_vlc_episode_json "$2"\n')
    def run(data):
        result = subprocess.run(['bash',str(script),tmp,json.dumps(data)],capture_output=True,text=True,check=True)
        assert not result.stderr, result.stderr
        return json.loads(result.stdout)
    for data, show, title, album in cases:
        data.update(playing='true', duration='1500', position='125', description='Line one\nLine two "quoted" \\ path')
        result = run(data)
        assert (result['channel'],result['title'],result['album']) == (show,title,album), result
        assert result['description'] == data['description'], result
        assert result['position'] == '125', result
    for name in ['A Movie (2021).mkv','2026-11-12.mkv','123456.mjpeg','Show S01E01E02.mkv']:
        data = {'raw_name':name,'title':'original','description':'Unchanged'}
        assert run(data) == data, name
print(f'Passed {len(cases)+4} real VLC filename-enrichment/JSON regression cases (network mocked).')
