# NowPlaying

macOS media detection for Music, Safari, Google Chrome, and VLC. Publishes playback state and artwork to Home Assistant and displays status in a terminal.

## Setup

Requires macOS, Bash, `jq`, Python 3, and the macOS `osascript`/`osacompile` tools. Install VLC if you want its sensor. AppleScript compilation may require VLC to be installed. Safari must allow JavaScript from Apple Events; Chrome users must enable **View → Developer → Allow JavaScript from Apple Events**. Grant the launching terminal the Automation permissions requested for browsers, media apps, and System Events.

1. Clone [khammo01/nowplaying](https://github.com/khammo01/nowplaying) to `~/NowPlaying` on a new computer (`git clone https://github.com/khammo01/nowplaying.git ~/NowPlaying`). For an existing installation, follow [migration instructions](docs/MIGRATION.md) first.
2. Copy `config.example.sh` to `config.local.sh`, run `chmod 600 config.local.sh`, and fill in this computer's Home Assistant settings. Use the appropriate audio entity for each Mac. If both Macs share an entity/webhook, they can overwrite one another's state.
3. Set `SSH_KEY` to a local key authorized to copy artwork to the configured Home Assistant server. The default is `ssh/id_ecdsa_ha` beneath the checkout. Keys must be provisioned separately; they never sync through Git.
4. Run `./scripts/check.sh`, then `./NowPlaying.sh`.

If BetterTouchTool's web server is bound to a specific interface, set the
machine-local `BTT_BASE_URL` in `config.local.sh`. Otherwise NowPlaying finds
BTT through localhost or an active local interface. Private LAN addresses do
not belong in tracked scripts.

`NOWPLAYING_CONFIG=/absolute/path/to/config.local.sh ./NowPlaying.sh` selects an alternate local configuration. `OMDB_API_KEY` is optional; VLC falls back to filename metadata without it.

## Files

- `NowPlaying.sh`: polling, Music sensor, state normalization, artwork, Home Assistant output, terminal display.
- `scripts/nagbot_computer_agent.sh`: independent one-second computer activity service. It runs detector plugins, publishes `nagbot_computer_agent_state`, and keeps media metadata separate from computer-use state.
- `scripts/nca_plugins/session_state.sh`: session detector for lock state, display sleep, and HID idle time. NowPlaying reads the agent cache and suspends expensive media polling while the Mac is locked or its display is asleep.
- `scripts/install_btt_fast_paths.py`: BTT media controls plus a native Now Playing
  state-change trigger. BTT watches `BTTNowPlayingInfoSequoia`; the trigger filters
  duplicate and metadata-only callbacks, then signals the running poller to refresh
  immediately when `isPlaying` changes. The adaptive polling interval remains as a
  fallback for missed events.
- `safari_youtube_nowplaying.applescript`: cached fast-path and full-tab discovery across Safari and Chrome, iframe-aware media detection, YouTube/Shorts metadata, AI summary, views, publish date, subscriber count, and generic-site metadata. Current canonical video IDs protect against stale YouTube SPA metadata. Browser playback is restricted to dedicated media hosts; shopping, news, and other unlisted sites are ignored regardless of video length, embedded players, or Media Session state. Both discovery and metadata paths enforce the same policy.
- `open_youtube_window.applescript`: brings forward the Safari window containing the most YouTube tabs and selects its first YouTube tab. If none are open, it opens the YouTube home page.
- `next_youtube_video.applescript`: closes the playing YouTube tab, or the most recently observed paused/ended video, then selects the next queued YouTube tab. Never sends fullscreen unless that destination starts playing. See [shortcut setup](docs/NEXT_YOUTUBE.md).
- `VLC_nowplaying.applescript`: VLC metadata and optional OMDb lookup; reads the exported `OMDB_API_KEY`.
- `default_music.jpg`: fallback artwork used by the shell.
- `scripts/check.sh`: syntax, AppleScript compilation, browser playback regression checks, and isolated shell orchestration tests with mocked network calls.
- `scripts/update.sh`: refuses uncommitted changes, pulls using `--ff-only`, and validates the result. It never auto-merges or discards local changes.
- `scripts/self_update.sh`: checks the tracked upstream branch, validates an update in a temporary checkout on the current Mac, then fast-forwards. `NowPlaying.sh` runs it at startup and hourly while playback is idle, and restarts itself after a successful update. Local changes, divergent history, failed validation, and network failures leave the running version untouched. Set `NOWPLAYING_AUTO_UPDATE_ENABLED=false` locally to disable it or change `NOWPLAYING_AUTO_UPDATE_INTERVAL` from the 3600-second default.

Home Assistant receives one versioned JSON document per meaningful media update. Payloads include a schema version, event ID, source-device name, and send timestamp so Home Assistant can keep one canonical metadata sensor without reconstructing media state from many helpers. Webhook delivery uses bounded connection/response timeouts and limited retries; a slow Home Assistant instance cannot stall the polling loop indefinitely.

Each payload also includes up to six queued YouTube tabs with titles, channel names, durations, and video IDs. The currently playing video is omitted. Home Assistant can retain a queue for each Mac, select the awake computer (preferring the Mac mini when both are awake), and route a selected queue item back to that same computer.

The single-instance lock is `cache/nowplaying.lock/lock.json`. It records the owning PID, UTC start time, script path, and hostname; older `cache/nowplaying.lock/pid` locks are read during migration and replaced on the next clean start.

The runner executes readable `.applescript` source through a single reusable
AppleScript host (`scripts/media_script_worker.js`, launched with the system
osascript binary) and a collector-owned local socket broker. Dynamic scripts
are compiled on first use and reused; the broker serializes requests, kills
and reaps a wedged host at its deadline, and pauses before recreating it.
A transport/startup failure retains the previous bounded one-shot route;
`NOWPLAYING_PERSISTENT_OSA=false` in local configuration disables the worker
for troubleshooting. No extra GUI clients are needed on the normal path.
The socket lives in a private temporary directory and is removed with the
collector; no network listener is opened. Edit and commit the readable
sources, not compiled `.scpt` files. No compiler installation is needed.

The collector draws and publishes approximately every three seconds during active playback.
The active player is freshly sampled on each active cycle (two-second minimum), so seeks
ought to reach HA within five seconds on responsive applications. Alternate players are paced to
24 seconds, and idle discovery to 15 seconds. BTT play/pause and identity
changes, user refresh and computer reactivation bypass the delay. Cached
playback position is projected from its last real sample, bounded by duration
and freshness; paused samples do not advance. Browser media is still verified
by the browser scanner, not inferred from a MediaRemote hint. Browser
inventory shares the persistent host and checks a pending browser resume
target more frequently; an unavailable scan is not read as a closed tab.
The activity service emits on real state transitions and its 30-second
heartbeat, not every change in integer idle age. HTTP failures are retried
with capped exponential backoff.

Browser commands use `cache/browser-inventory.json`, a lightweight inventory
that `NowPlaying.sh` refreshes in the background. It stores media-tab URLs,
titles, stable window IDs, tab indexes, and the last confirmed playback target.
Loaded YouTube tabs also contribute their channel and duration for controller
queue cards; the controllers do not fetch or decode queue artwork.
Commands validate the cached URL before acting and fall back to a bounded live
scan if a tab moved or closed. The cache is replaced atomically, refreshes about
every 8 seconds during active media and every 30 seconds while idle, and is also
refreshed asynchronously after a controller command changes browser state.

## Sync changes

For pushing, authenticate Git on each Mac separately (for example, install GitHub CLI and run `gh auth login`). Browser sign-in alone does not authenticate command-line Git.

Before editing, run `./scripts/update.sh`. After making changes:

```sh
./scripts/check.sh
git diff
git add NowPlaying.sh safari_youtube_nowplaying.applescript VLC_nowplaying.applescript
# Stage any other intended source/docs/test changes explicitly.
git commit -m "Describe the change"
git push
```

On the other Mac, run `./scripts/update.sh`, then stop and restart the existing `NowPlaying.sh` process in its terminal. Source changes to AppleScripts are read on subsequent polls; shell and config changes require a restart. Keep one polling process per Mac. YouTube descriptions and summaries are emitted only when their page metadata belongs to the current video, so cached metadata from a previous Safari page cannot be published as the current description.

When both computers have commits, do not force-push or reset away either copy. Fetch, compare, and merge on a branch, resolve source conflicts, run checks, then push. The update helper intentionally stops if a fast-forward is impossible.

## Private local files

The root `.gitignore` uses an allowlist. Local settings, SSH keys, certificates, credentials, state JSON, caches, logs, compiled scripts, and `local-archive/` are excluded. New top-level source files must be added to the allowlist deliberately. Review `git diff --cached` before committing; never use `git add -f` on private files.

See [cleanup notes](docs/CLEANUP.md) for the migration archive and remaining implementation limitations.

## License

NowPlaying is released under the [MIT License](LICENSE).

## Browser media allowlist

Allowed services: YouTube (including Music), Netflix, Hulu, Disney+, Max/HBO Max,
Prime Video, Apple TV, Peacock, Paramount+, Twitch, Vimeo, Dailymotion,
Crunchyroll, Tubi, Pluto TV, Spotify, Apple Music, Amazon Music, SoundCloud,
Pandora, Tidal, Deezer, Bandcamp, and Plex Web (`app.plex.tv`). Exact hosts and
their subdomains match; lookalike suffixes do not. Amazon shopping pages are
excluded; use `primevideo.com` or `music.amazon.com` for Amazon media.
Intentional playback on any other site is also ignored. To add a service,
update `mediaHosts` in both JavaScript paths and the playback regression cases.
Native Music and VLC detection is unchanged.

## ESPHome media remotes

The working reference firmware for the rectangular touch controller and the round rotary controller is published under [`controllers/`](controllers/README.md). It includes the Home Assistant queue/conflict package, hardware-specific ESPHome profiles, required local components, and font setup. Both profiles consume the same NowPlaying metadata and command contract.

The [`custom_components/nowplaying`](custom_components/nowplaying/README.md) Home Assistant integration presents that same state as a native `media_player` and groups the queue, active Mac, connection, conflict, source, and refresh entities as one device.

## Low-churn display and media probes

The activity LaunchAgent uses one persistent native display reader instead of
creating a new AppleScript process every second. The normal manual/automatic
updaters build the reader locally and reload the existing activity LaunchAgent
when needed. For a manual pull, run
`./scripts/install_session_display_sampler.sh --reload-agent`, then restart
NowPlaying in its existing terminal. On a Mac without Swift command-line
tools, the old display query is paced to at most once every five seconds.
A stale native sample is unknown, never evidence of a sleeping display.

The collector coalesces refresh requests, bounds media probes, backs off when
idle, and uses recent BTT event metadata before querying BTT again. Playback
controls and display sleep/wake behavior are unchanged.

## Duplicate-process hardening (2026-11-11)

The authoritative single-instance guard is now a kernel `flock` on
`.nowplaying-instance.lock`, held on FD 9 for the poller's lifetime and across
exec-based restarts. Never delete this lock file while running. The JSON owner
record remains for BTT refresh signals and diagnostics, not as the sole mutex.
An empty/missing JSON record can no longer let a concurrent launch steal ownership.
Cache cleanup only expires artwork/metadata caches, never process locks or live
computer-agent state. Long-lived computer-agent launches explicitly close FD 9.

Artwork scratch files live in a private per-process temporary directory, including
Music's AppleScript output. This prevents mixed bytes between pollers/testing
copies. Per-device HA artwork URLs and source selection are unchanged. Duplicate
loops previously had independent in-memory binge counters and artwork selection;
last-writer-wins publishing could therefore alternate counts and images.

The local `~/Applications/NowPlaying.command` wrapper also rejects an existing
window owner rather than overwriting its PID and waiting to restart later. The
LaunchAgent and BTT can continue using their existing entry points. No HA restart
is needed. `tests/check_instance_race.py` checks 16 concurrent launches, missing
owner metadata, and recovery after exit; the normal suite also tests the existing
legacy lock and mocked media/HA behavior. Preserve existing media routing, audio
activity, Movie Night and HUD contracts when updating this code.

Regression checks must not launch media apps. VLC AppleScript compilation is
skipped when VLC is closed (dictionary resolution itself can launch the app).
Runtime polling already checks `pgrep -x VLC` before invoking its AppleScript,
which also checks that VLC is running. A skipped compile is reported explicitly.

YouTube controls likewise keep VLC commands in a dynamically compiled string
behind their running check; a static VLC tell block would resolve its dictionary
and potentially launch the app even for unrelated controller actions.

## VLC episode filenames (2026-11-12)

The loop recognizes `Show (year) - S01E02 - Episode title (1080p ...).mkv`,
including the Abbott Elementary Season 1 files, plus dotted release names.
The real filename takes priority over embedded VLC names (which may contain
only the episode title). Technical release suffixes are removed while readable
title punctuation is retained. Parsed show, season, episode and title remain
available when TVMaze fails; TVMaze can still enrich them with official titles,
artwork and synopsis. No playback controls or source arbitration changed.

`tests/check_vlc_episode.py` exercises all 13 Abbott filename patterns, existing
dotted names, absent filename fallback, title punctuation, multiline/escaped JSON,
and non-episode rejection with network calls mocked. Run it through
`scripts/check.sh`. Shell changes need a single-poller restart; do not open a
second Terminal collector or overwrite the window owner's lock.

## YouTube Shorts transport (2026-11-16)

Shorts keeps hidden/preloaded videos before the visible player in the DOM. The
browser inventory and exact play/pause command now select the visible Shorts
video first (hidden preloads may falsely report playing), rather than blindly
selecting the first `video` element. Other pages prefer actively playing media.
The Shorts transport does not call the unrelated legacy `movie_player` API.
This avoids marking a playing Short idle and resuming a paused background tab
on the next controller press. Tests cover hidden placeholders, paused/playing
Shorts, background playback and regular watch pages. Source scripts are read
on the next command/poll; no poller restart is required. This does not claim to
prevent macOS or YouTube reacting independently to USB-C output changes.

## Dock-transition pause (2026-11-16)

The failed selective and native paired-event guards have been removed. Browser
snapshot probes timed out; the native listener never received display callbacks.
Neither issued a pause. The current Mac mini implementation instead
uses BTT Screen/Display Did Connect (792) and Did Disconnect (793). Both feed
`scripts/dock_display_pause.py`. It checks the actual LG display UUID against a
seeded presence cache, ignoring other display changes. BTT import stores its
name field as a regex, so the verified event filter is `.*`; LG scoping happens
in the handler, not against unreliable empty disconnect names.

On an LG presence change the handler explicitly pauses system-current media and
all YouTube videos/audio in running Safari/Chrome, independently. Short attempts
at 0/1/3 seconds catch delayed autoplay, with a four-second burst deadline and
single-flight lock. A subsequent NowPlaying play/next cancels remaining attempts.
A deliberate direct Safari click-play inside that short interval may be paused;
wait until it settles. Per-tab browser errors are suppressed by the existing
helper, so dispatch/exit status alone does not prove every tab stopped.

No new watcher daemon is required. Trigger UUIDs are
`BDF49907-2B01-4BCB-BBBD-C7659C42F55A` and
`8FFE6EDD-24FE-4EB7-8A6C-E8AAE0031678`; disable only these to roll back.
Logs: `~/Library/Logs/NagBot/dock-display-pause.log`.

### Work Mac portability (2026-11-16)

Shared source is reconciled across both Macs; `config.local.sh`, credentials, caches and machine identity stay local. The LG pause helper keeps the Mini's verified displayplacer/nowplaying-cli route. On a Mac without those tools it uses the built-in display inventory (verified LG vendor/product/serial) and the existing **Pause Media** Shortcut, whose actions must be explicit local-device Pause, never toggle. No extra audio polling service is installed.

For the Work Mac, install display events with `python3 scripts/install_btt_dock_pause.py --preset Global-Universal --host "$(hostname -s)" --python /usr/bin/python3`. The host guard prevents these synced rules from running on the Mini. Existing Mini Personal Mac rules are preserved. Seed the helper once before enabling events. Do not reinstall over existing display rules blindly.

The ordinary dashboard's system-media toggle uses BTT's documented Play/Pause action only if nowplaying-cli is absent; this fallback is never used by the dock pause rule. Git auto-update intentionally remains blocked while local source changes are uncommitted. Equal runtime source hashes, not equal Git HEAD or enabled BTT cloud sync alone, establish the current matched version.

### Resume source lifetime (November 17, 2026)
`media_source_present` reports fresh browser target closure or VLC exit/unload,
independently of playback state. Failed/stale inspection is unknown, not closed.
Source identity survives collector restart without extending HA's 15-minute
resume window. New NagBot announcements select NagBot while not playing.

### Local activity detector and login sessions

The separate `nagbot_computer_agent.sh` background process is started by
NowPlaying and posts local session evidence to HA. A missing WindowServer/main
display (`CGMainDisplayID() == 0` or no NSScreen entries), including a detached
helper left in an old login session, is **unknown**, never evidence of sleep or
physical monitor disconnection. The session plugin fails active with null LG
attachment in that case. Restart only this helper in the current interactive
login session to restore display metadata; do not restart media apps or blank
the display as a test. Regression: `python3 tests/check_session_probe.py`.

Work Mac YouTube autoplay guard: 20 seconds only after a verified LG topology change. No guard after expiry or missing event, and no automatic resume by the guard. Refresh any tabs still holding the older persistent hook.

Work Mac desk monitor telemetry reads the physical LG by its local BetterDisplay UUID and sends only to input_number.work_mac_monitor_brightness. The 60-second Work BTT action is host-guarded; no connection or read error changes HA or the screen. Mini telemetry remains independent.

### Shared release, local display profiles

Both Macs use the same source revision. The Mini's installed Aqua screen-wake
bridge selects its named-event display path; other hosts keep the verified
display-inventory path. Existing BetterTouchTool presets and machine settings
are not interchangeable. The CLI's update age tracks a source-content change,
not a restart, a Git fetch, or a touch of an unchanged file.
