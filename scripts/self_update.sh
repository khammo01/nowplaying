#!/usr/bin/env bash
# Fetch, validate, and fast-forward this checkout when its upstream is newer.
# Exit 10 means the caller should restart itself to load the updated shell code.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    exit 12
fi

if [[ -n "$(git status --porcelain)" ]]; then
    echo "NowPlaying update deferred: local source changes are present." >&2
    exit 11
fi

upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)
if [[ -z "$upstream" ]]; then
    echo "NowPlaying update deferred: the current branch has no upstream." >&2
    exit 12
fi

remote=${upstream%%/*}
if ! GIT_TERMINAL_PROMPT=0 git \
    -c http.lowSpeedLimit=1 \
    -c http.lowSpeedTime=15 \
    fetch --quiet "$remote"; then
    echo "NowPlaying update check could not reach $remote; continuing with the current version." >&2
    exit 12
fi

head_commit=$(git rev-parse HEAD)
upstream_commit=$(git rev-parse "$upstream")
[[ "$head_commit" != "$upstream_commit" ]] || exit 0

if ! git merge-base --is-ancestor HEAD "$upstream"; then
    echo "NowPlaying update deferred: local and upstream history have diverged." >&2
    exit 12
fi

candidate=$(mktemp -d "${TMPDIR:-/tmp}/nowplaying-update.XXXXXX")
cleanup() { rm -rf "$candidate"; }
trap cleanup EXIT

if ! git archive "$upstream" | tar -x -C "$candidate"; then
    echo "NowPlaying update deferred: could not prepare the upstream candidate." >&2
    exit 12
fi

if ! (cd "$candidate" && ./scripts/check.sh); then
    echo "NowPlaying update deferred: upstream failed validation on this Mac." >&2
    exit 12
fi

if ! git merge --ff-only --no-overwrite-ignore --quiet "$upstream"; then
    echo "NowPlaying update deferred: fast-forward failed." >&2
    exit 12
fi

# Reload only this host's existing activity agent when the new reader or
# activity code is needed. With no Swift compiler the paced fallback works.
if [[ -x "$ROOT/scripts/install_session_display_sampler.sh" ]]; then
    reload=()
    if [[ ! -x "$ROOT/cache/session-display-sampler" ]] ||
       ! git diff --quiet "$head_commit" HEAD -- scripts/session_display_sampler.swift scripts/nagbot_computer_agent.sh; then
        reload=(--reload-agent)
    fi
    "$ROOT/scripts/install_session_display_sampler.sh" ${reload[@]+"${reload[@]}"} || true
fi

# BTT preferences may sync between Macs, but script paths and action UUIDs are
# local. Rebuild the fast-path actions from this Mac's own BTT database after
# every successful source update.
if ! /usr/bin/python3 "$ROOT/scripts/install_btt_fast_paths.py"; then
    echo "NowPlaying updated, but local BetterTouchTool actions could not be refreshed." >&2
fi

echo "NowPlaying updated to $(git rev-parse --short HEAD); restarting."
exit 10
