"""Run the real shell entry point in an isolated tree; no HA or live agent access."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/nagbot_computer_agent.sh"


class HeartbeatTests(unittest.TestCase):
    def run_agent(self, samples, failures=0):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts/nca_plugins").mkdir(parents=True)
            (root / "bin").mkdir()
            shutil.copy(SCRIPT, root / "scripts/agent.sh")
            (root / "config.local.sh").write_text(
                "HA_BASE_URL=http://invalid.test\nBEARER_TOKEN=test\nSOURCE_DEVICE=test\n")
            (root / "clock").write_text("1000")
            (root / "samples").write_text(json.dumps(samples))
            def executable(path, body):
                path.write_text(body)
                path.chmod(0o755)
            executable(root / "bin/date", """#!/bin/sh
if [ "$1" = "+%s" ]; then cat "$TEST_ROOT/clock"; else echo timestamp; fi
""")
            executable(root / "bin/sleep", """#!/bin/sh
n=$(cat "$TEST_ROOT/clock"); echo $((n+1)) > "$TEST_ROOT/clock"
if [ "$((n+1))" -ge "$TEST_END" ]; then kill -TERM "$PPID"; fi
""")
            executable(root / "scripts/nca_plugins/session_state.sh", """#!/usr/bin/env python3
import os,json,pathlib
p=pathlib.Path(os.environ['TEST_ROOT'])
i=int((p/'clock').read_text())-1000
s=json.loads((p/'samples').read_text())
if i>=len(s):
 os.kill(os.getppid(),15)
else: print(json.dumps(s[i]))
""")
            executable(root / "bin/curl", """#!/usr/bin/env python3
import os,json,pathlib,sys
p=pathlib.Path(os.environ['TEST_ROOT'])
assert '-fsS' in sys.argv
log=p/'calls'
old=log.read_text().splitlines() if log.exists() else []
with log.open('a') as f:
 f.write(json.dumps({'time':int((p/'clock').read_text()),'payload':json.loads(sys.argv[sys.argv.index('-d')+1])})+'\\n')
sys.exit(22 if len(old)<int(os.environ['FAILURES']) else 0)
""")
            env = dict(os.environ, HOME=str(root), TEST_ROOT=str(root),
                       PATH=str(root / "bin") + ":" + os.environ["PATH"],
                       FAILURES=str(failures), TEST_END=str(1000+len(samples)), NCA_MANAGED_AQUA="1",
                       NCA_HEARTBEAT_SEC="30", NCA_IDLE_THRESHOLD_SEC="300",
                       NOWPLAYING_CONFIG=str(root / "config.local.sh"))
            subprocess.run(["bash", str(root / "scripts/agent.sh")], env=env,
                           timeout=180, check=True, capture_output=True)
            return [json.loads(line) for line in (root / "calls").read_text().splitlines()]

    def test_idle_telemetry_only_on_heartbeat(self):
        calls = self.run_agent([dict(idle_seconds=i) for i in range(62)])
        self.assertEqual([c["time"] for c in calls], [1000, 1030, 1060])
        self.assertEqual(calls[1]["payload"]["idle_seconds"], 30)
        self.assertEqual(calls[1]["payload"]["detector_plugins"]["session_state"]["idle_seconds"], 30)

    def test_meaningful_edges(self):
        samples = [
            dict(idle_seconds=298, lg_connected=True),
            dict(idle_seconds=299, lg_connected=True),
            dict(idle_seconds=300, lg_connected=True),
            dict(idle_seconds=0, lg_connected=True),
            dict(idle_seconds=1, locked=True, lg_connected=True),
            dict(idle_seconds=2, display_asleep=True, lg_connected=True),
            dict(idle_seconds=3, lg_connected=False),
            dict(idle_seconds=4, lg_connected=None),
        ]
        self.assertEqual([c["time"] for c in self.run_agent(samples)],
                         [1000,1002,1003,1004,1005,1006,1007])

    def test_failed_delivery_backoff_and_latest_sample(self):
        calls = self.run_agent([dict(idle_seconds=i, locked=i>=10) for i in range(95)], 6)
        self.assertEqual([c["time"] for c in calls],
                         [1000,1001,1003,1007,1015,1031,1061,1091])
        self.assertTrue(calls[6]["payload"]["locked"])
        self.assertEqual(calls[6]["payload"]["idle_seconds"], 61)


if __name__ == "__main__":
    unittest.main()
