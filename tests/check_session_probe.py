#!/usr/bin/env python3
"""No WindowServer is unknown, never physical display sleep."""
import json, os, pathlib, subprocess, tempfile
root=pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as tmp:
    d=pathlib.Path(tmp)
    legacy=d/"isolated"/"scripts"/"nca_plugins"/"session_state.sh"
    legacy.parent.mkdir(parents=True)
    legacy.write_text((root/"scripts/nca_plugins/session_state.sh").read_text())
    for name, body in {'ioreg':'#!/bin/sh\necho "HIDIdleTime = 2000000000"\n', 'osascript':'#!/bin/sh\nprintf "%s\\n" "$PROBE"\n'}.items():
        (d/name).write_text(body); (d/name).chmod(0o755)
    for probe, expected in [({'valid':False,'asleep':True,'lg_connected':False},(True,False,None)),({'valid':True,'asleep':False,'lg_connected':True},(True,False,True)),({'valid':True,'asleep':True,'lg_connected':True},(False,True,True)),({},(True,False,None))]:
        env=dict(os.environ, PATH=tmp+':'+os.environ['PATH'], PROBE=json.dumps(probe))
        actual=json.loads(subprocess.check_output(['bash',str(legacy)],env=env))
        assert (actual['active'],actual['display_asleep'],actual['lg_connected'])==expected, actual
print('PASS: valid awake/sleep and unavailable-display fail-active cases')

# Once installed, the persistent reader never falls back to repeated JXA
# when its snapshot is stale, absent, or invalid, and a genuine sleep remains
# a positive observation.
import time
with tempfile.TemporaryDirectory() as tmp:
    d = pathlib.Path(tmp)
    marker = d / "unexpected-osascript"
    fake = d / "osascript"
    fake.write_text('#!/bin/sh\ntouch "$MARKER"\nexit 1\n')
    fake.chmod(0o755)
    sample = d / "display.json"
    env = dict(os.environ, PATH=tmp+':'+os.environ['PATH'],
               NCA_DISPLAY_SAMPLE_FILE=str(sample), MARKER=str(marker))
    cmd = ['bash', str(root/'scripts/nca_plugins/session_state.sh')]
    for age, valid, expected in [(0, True, (True, True)), (7, True, (False, None)),
                                 (0, False, (False, None)), (None, True, (False, None))]:
        if age is None:
            sample.unlink()
        else:
            sample.write_text(json.dumps(dict(sampled_at=int(time.time())-age, valid=valid,
                                              asleep=True, lg_connected=True)))
        result=json.loads(subprocess.check_output(cmd,env=env))
        assert (result['display_asleep'], result['lg_connected'])==expected, result
        assert not marker.exists()
print("PASS: fresh persistent display readings and no GUI fallback on stale or absent samples")

with tempfile.TemporaryDirectory() as tmp:
    d = pathlib.Path(tmp)
    legacy = d/"scripts"/"nca_plugins"/"session_state.sh"
    legacy.parent.mkdir(parents=True)
    legacy.write_text((root/"scripts/nca_plugins/session_state.sh").read_text())
    (d/"cache").mkdir()
    fake = d/"osascript"
    fake.write_text('#!/bin/sh\necho called >> "$MARKER"\necho \'{"valid":true,"lg_connected":true,"asleep":false}\'\n')
    fake.chmod(0o755)
    marker = d/"calls"
    env = dict(os.environ, PATH=tmp+':'+os.environ['PATH'], MARKER=str(marker))
    for _ in range(3):
        assert json.loads(subprocess.check_output(['bash',str(legacy)],env=env))['lg_connected']
    assert marker.read_text().splitlines()==['called']
print('PASS: older hosts reuse the paced display fallback')
