#!/usr/bin/env python3
"""Verify that provisional browser records cannot fake media state."""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "media_remote_fast_path.sh"


def run_fast_path(
    info: dict, *, volume_percent: str | None = "50"
) -> tuple[subprocess.CompletedProcess[str], Path]:
    temporary = tempfile.TemporaryDirectory()
    root = Path(temporary.name)
    payload = root / "payload.json"
    env = os.environ.copy()
    env.update(
        {
            "NOWPLAYING_ROOT": str(root),
            "NOWPLAYING_DISABLE_SIGNAL": "true",
            "NOWPLAYING_PAYLOAD_FILE": str(payload),
            "HA_API_URL": "http://127.0.0.1/unused",
            "SOURCE_DEVICE": "Test Mac",
            "BTT_NOWPLAYING_INFO_JSON": json.dumps(info),
        }
    )
    if volume_percent is not None:
        env["NOWPLAYING_VOLUME_PERCENT"] = volume_percent
    else:
        env.pop("NOWPLAYING_VOLUME_PERCENT", None)
        (root / "cache").mkdir()
        (root / "cache" / "soundsource-volume-percent").write_text("63")
        (root / "media_volume_read.py").write_text("from pathlib import Path\nprint((Path(__file__).parent / 'cache/soundsource-volume-percent').read_text())\n")
    result = subprocess.run(
        ["/bin/zsh", str(SCRIPT)],
        env=env,
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    # Keep the temporary directory alive until callers finish reading payload.
    result._temporary_directory = temporary  # type: ignore[attr-defined]
    return result, payload


browser_paused, browser_paused_payload = run_fast_path(
    {
        "isPlaying": False,
        "title": "Never-started foreground tab",
        "appName": "Safari",
        "bundleIdentifier": "com.apple.Safari",
        "duration": 600,
    }
)
assert browser_paused.returncode == 0, browser_paused.stderr
assert not browser_paused_payload.exists(), (
    "A browser pause is ambiguous until the full tab scan completes"
)

browser_playing, browser_playing_payload = run_fast_path(
    {
        "isPlaying": True,
        "title": "Actually playing tab",
        "appName": "Safari",
        "bundleIdentifier": "com.apple.Safari",
        "duration": 600,
    }
)
assert browser_playing.returncode == 0, browser_playing.stderr
assert not browser_playing_payload.exists(), (
    "Browser playing records must wait for the authoritative tab scanner"
)

editor_playing, editor_playing_payload = run_fast_path(
    {
        "isPlaying": True,
        "title": "nagbot_sleep_alarm.yaml — config — code-server",
        "appName": "Google Chrome",
        "bundleIdentifier": "com.google.Chrome.app.editor",
        "parentBundleIdentifier": "com.google.Chrome",
        "duration": 0,
    }
)
assert editor_playing.returncode == 0, editor_playing.stderr
assert not editor_playing_payload.exists(), (
    "A Chrome editor/PWA title must never become provisional media"
)

music_paused, music_paused_payload = run_fast_path(
    {
        "isPlaying": False,
        "title": "Paused song",
        "appName": "Music",
        "bundleIdentifier": "com.apple.Music",
        "duration": 240,
    }
)
assert music_paused.returncode == 0, music_paused.stderr
assert json.loads(music_paused_payload.read_text())["media_status"] == "Paused"

music_playing, music_playing_payload = run_fast_path(
    {
        "isPlaying": True,
        "title": "Playing song",
        "artist": "Test artist",
        "appName": "Music",
        "bundleIdentifier": "com.apple.Music",
        "duration": 240,
    }
)
assert music_playing.returncode == 0, music_playing.stderr
assert json.loads(music_playing_payload.read_text())["media_source"] == "music"

vlc_playing, vlc_playing_payload = run_fast_path(
    {
        "isPlaying": True,
        "title": "Playing video",
        "appName": "VLC",
        "bundleIdentifier": "org.videolan.vlc",
        "duration": 90,
    }
)
assert vlc_playing.returncode == 0, vlc_playing.stderr
vlc_payload = json.loads(vlc_playing_payload.read_text())
assert vlc_payload["media_source"] == "vlc"
assert vlc_payload["video_playing"] is True

quicklook_playing, quicklook_playing_payload = run_fast_path(
    {
        "isPlaying": True,
        "title": "Previewed clip",
        "appName": "Quick Look",
        "bundleIdentifier": "com.apple.quicklook.QuickLookUIService",
        "duration": 30,
    }
)
assert quicklook_playing.returncode == 0, quicklook_playing.stderr
assert json.loads(quicklook_playing_payload.read_text())["media_source"] == "quicklook"

cached_volume, cached_volume_payload = run_fast_path(
    {
        "isPlaying": True,
        "title": "Playing song",
        "appName": "Music",
        "bundleIdentifier": "com.apple.Music",
        "duration": 240,
    },
    volume_percent=None,
)
assert cached_volume.returncode == 0, cached_volume.stderr
assert json.loads(cached_volume_payload.read_text())["volume_percent"] == 63

print("Passed 8 MediaRemote browser/native/cache fixture checks.")
