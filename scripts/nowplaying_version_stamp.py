"""Record the last NowPlaying source change, independently of process starts."""
from hashlib import sha256
import json
from pathlib import Path
import os
import sys
import time

root = Path(sys.argv[1])
state = Path(sys.argv[2])
names = (
    "NowPlaying.sh", "safari_youtube_nowplaying.applescript", "VLC_nowplaying.applescript",
    "browser_inventory.applescript", "refresh_browser_cache.sh", "update_browser_cache.py",
    "media_remote_fast_path.sh", "media_volume_read.py", "scripts/media_source_present.py",
    "scripts/nagbot_computer_agent.sh", "scripts/nca_plugins/session_state.sh",
    "scripts/session_display_sampler.swift", "scripts/nowplaying_version_stamp.py",
    "scripts/media_script_worker.js", "scripts/media_script_broker.py",
)
manifest = {}
for name in names:
    path = root / name
    if path.is_file():
        manifest[name] = (sha256(path.read_bytes()).hexdigest(), int(path.stat().st_mtime))
try:
    previous = json.loads(state.read_text())
    if not isinstance(previous, dict) or not isinstance(previous.get("files"), dict):
        previous = {}
except (OSError, ValueError):
    previous = {}
files = {name: entry[0] for name, entry in manifest.items()}
now = int(time.time())
if previous.get("files") == files and isinstance(previous.get("changed_at"), int):
    print(previous["changed_at"])
    sys.exit(0)
old = previous.get("files", {})
new_mtimes = [entry[1] for name, entry in manifest.items() if old.get(name) != entry[0]]
if old.keys() - files.keys():
    new_mtimes.append(now)
changed = min(now, max(new_mtimes, default=now))
if isinstance(previous.get("changed_at"), int) and changed < previous["changed_at"]:
    changed = now  # Restoring older source is still a version change today.
temporary = state.with_suffix(f".{os.getpid()}.tmp")
temporary.write_text(json.dumps({"files": files, "changed_at": changed}) + "\n")
os.replace(temporary, state)
print(changed)
