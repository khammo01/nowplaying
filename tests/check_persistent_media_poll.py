"""Regression tests for the reusable OSA process, bounded failure and polling."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("media_script_broker", ROOT / "scripts/media_script_broker.py")
broker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(broker)
# A real local OSA process, no application targets or network interaction.
worker = broker.Worker()
try:
    for source, expected in [('return "first"', 'first'), ('return true', 'true'),
                             ('return "first"', 'first')]:
        result = worker.call(source, time.monotonic()+4)
        assert result == {"status":0,"result":expected}, result
    assert worker.starts == 1 and worker.calls == 3
    assert worker.call("this is not valid applescript xyz", time.monotonic()+4)["status"] == 1
    assert worker.call('return "still working"', time.monotonic()+4)["result"] == "still working"
    assert worker.starts == 1
finally:
    worker.stop()
# A stuck helper is killed/reaped; repeated probes cannot create a retry storm.
worker = broker.Worker([sys.executable, "-c", "import sys,time; sys.stdin.readline(); time.sleep(30)"])
try:
    assert worker.call("hang", time.monotonic()+0.25)["status"] == 124
    assert worker.proc is None
    assert worker.call("hang", time.monotonic()+1)["status"] == 75
    assert worker.starts == 1
finally:
    worker.stop()

source = (ROOT / "NowPlaying.sh").read_text()
functions = source[source.index("media_probe_due() {"):source.index("cecho()")]
with tempfile.TemporaryDirectory() as cache:
    prefix = '''
set -eu
MEDIA_ACTIVE_PROBE_INTERVAL=2
MEDIA_ALTERNATE_PROBE_INTERVAL=24
MEDIA_IDLE_PROBE_INTERVAL=15
force_media_discovery=false
previous_media_source=youtube
previous_media_status=YouTube
SECONDS=100
CACHE_ROOT="$1"
'''
    tests = '''
! media_probe_due youtube 99
media_probe_due youtube 98
! media_probe_due vlc 80
media_probe_due vlc 76
force_media_discovery=true
media_probe_due vlc 100
force_media_discovery=false
previous_media_status=Idle
! media_probe_due youtube 86
media_probe_due youtube 85
project_media_sample '{"playing":true,"currentTime":10,"duration":30,"playbackRate":1.5}' 96 youtube
project_media_sample '{"playing":true,"currentTime":28,"duration":30,"playbackRate":1.5}' 96 youtube
project_media_sample '{"playing":false,"currentTime":10,"duration":30}' 96 youtube
project_media_sample '{"playing":true,"position":10,"duration":30}' 96 music
project_media_sample '{"playing":true,"position":10,"duration":30}' 70 vlc
'''
    result = subprocess.check_output(["bash","-c",prefix+functions+tests,"test",cache],text=True)
    data = [json.loads(l) for l in result.splitlines()]
    assert [data[0]["currentTime"],data[1]["currentTime"],data[2]["currentTime"],data[3]["position"],data[4]["position"]] == [16,30,10,14,10], data
print("Persistent OSA reuse, timeout recovery and source-aware progress checks passed.")

# Browser inventory uses Apple's system Python while the collector may run
# Homebrew Python. Their monotonic epochs differ on some macOS releases.
with tempfile.TemporaryDirectory(prefix="np-clock-test.", dir="/tmp") as socket_dir:
    socket_path = str(Path(socket_dir) / "socket")
    server = subprocess.Popen([sys.executable, str(ROOT / "scripts/media_script_broker.py"),
                               "serve", socket_path], stdout=subprocess.DEVNULL,
                              stderr=subprocess.PIPE)
    try:
        deadline = time.monotonic() + 3
        while not Path(socket_path).exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        assert Path(socket_path).exists(), "local broker failed to start"
        for interpreter in (sys.executable, "/usr/bin/python3"):
            result = subprocess.run([interpreter, str(ROOT / "scripts/media_script_broker.py"),
                                     "call", socket_path, "3", "-e", 'return "cross-runtime"'],
                                    capture_output=True, text=True, timeout=5)
            assert result.returncode == 0 and result.stdout.strip() == "cross-runtime", result
    finally:
        server.terminate()
        server.wait(timeout=5)
print("Cross-interpreter broker deadline regression passed.")
