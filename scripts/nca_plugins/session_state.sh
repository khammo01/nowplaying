#!/usr/bin/env bash

# Report whether this Mac's interactive desktop is usable. This intentionally
# does not treat a running terminal, a background poller, or ordinary HID idle
# time as proof of use. It mirrors the useful Companion signals: session lock
# and display sleep. Failures stay active so a probe error cannot power down a
# monitor unexpectedly.

set -u

locked="false"
display_asleep="false"
idle_seconds=0
lg_connected=null

if command -v ioreg >/dev/null 2>&1; then
    root_state=$(ioreg -n Root -d1 2>/dev/null || true)
    if [[ "$root_state" =~ \"CGSSessionScreenIsLocked\"[[:space:]]*=[[:space:]]*Yes ]]; then
        locked="true"
    fi

    idle_ns=$(ioreg -c IOHIDSystem -r -d 1 2>/dev/null |
        awk -F'= ' '/HIDIdleTime/{gsub(/ /,"",$2); print $2; exit}')
    if [[ "${idle_ns:-}" =~ ^[0-9]+$ ]]; then
        idle_seconds=$(( idle_ns / 1000000000 ))
    fi
fi

sampler_cache="${NCA_DISPLAY_SAMPLE_FILE:-$(dirname "$0")/../../cache/session-display-sample.json}"
sampler_bin="$(dirname "$sampler_cache")/session-display-sampler"
display_probe=""
if [[ -x "$sampler_bin" || -n "${NCA_DISPLAY_SAMPLE_FILE:-}" ]]; then
    # A missing or stale native sample is unknown. Never fall back to a
    # once-per-second GUI client on a host that has the sampler installed.
    now=$(date +%s)
    display_probe=$(jq -c --argjson now "$now" '
        select((.sampled_at|type)=="number" and .sampled_at <= $now and $now-.sampled_at <= 4)
    ' "$sampler_cache" 2>/dev/null || true)
elif command -v osascript >/dev/null 2>&1; then
    # Macs without Swift tooling still must not create a GUI client each second.
    fallback_cache="${sampler_cache%.json}-fallback.json"
    now=$(date +%s)
    display_probe=$(jq -c --argjson now "$now" '
        select((.sampled_at|type)=="number" and .sampled_at <= $now and $now-.sampled_at < 5)
    ' "$fallback_cache" 2>/dev/null || true)
    if [[ -z "$display_probe" ]]; then
        display_probe=$(perl -e 'alarm 3; exec {$ARGV[0]} @ARGV or die $!;' osascript -l JavaScript \
            -e 'ObjC.import("AppKit"); ObjC.import("CoreGraphics"); var names=ObjC.unwrap($.NSScreen.screens).map(s=>ObjC.unwrap(s.localizedName)); var main=$.CGMainDisplayID(); JSON.stringify({valid:main!==0 && names.length>0,asleep:!!$.CGDisplayIsAsleep(main),lg_connected:names.some(n=>String(n).toUpperCase().includes("LG TV"))})' \
            2>/dev/null || true)
        # Store an invalid result too to avoid retrying every second on failure.
        display_probe=$(jq -c --argjson now "$now" 'if type=="object" then . + {sampled_at:$now} else {sampled_at:$now,valid:false} end' \
            <<< "${display_probe:-null}" 2>/dev/null || true)
        [[ -n "$display_probe" ]] || display_probe="{\"sampled_at\":$now,\"valid\":false}"
        if [[ -d "$(dirname "$fallback_cache")" ]]; then
            tmp="$fallback_cache.$$"
            if printf '%s\n' "$display_probe" > "$tmp"; then mv -f "$tmp" "$fallback_cache"; fi
        fi
    fi
fi
# No accessible WindowServer/display is unknown, not asleep/disconnected.
if jq -e '.valid == true and (.asleep|type)=="boolean" and (.lg_connected|type)=="boolean"' >/dev/null 2>&1 <<<"$display_probe"; then
    display_asleep=$(jq -r '.asleep' <<<"$display_probe")
    lg_connected=$(jq -r '.lg_connected' <<<"$display_probe")
fi

# On the Work Mac, the background agent may have no WindowServer screen
# list. Registry evidence is positive-only: a failed or empty probe cannot
# say a KVM has selected a different computer. Never infer screen sleep here.
if [[ "$lg_connected" == "null" ]] && [[ "${NCA_REGISTRY_DISPLAY_FALLBACK:-false}" == "true" ]]; then
    if /usr/sbin/ioreg -r -c IOPortTransportStateDisplayPort -d 1 -l -w 0 2>/dev/null |
        awk '/"ProductName"[[:space:]]*=[[:space:]]*"LG TV SSCR2"[[:space:]]*$/ { found=1 } END { exit !found }'; then
        lg_connected=true
    fi
fi
active="true"
reason="active"
if [[ "$locked" == "true" ]]; then
    active="false"; reason="locked"
elif [[ "$display_asleep" == "true" ]]; then
    active="false"; reason="display asleep"
fi

jq -nc \
    --argjson lg_connected "$lg_connected" \
    --argjson active "$active" \
    --argjson locked "$locked" \
    --argjson display_asleep "$display_asleep" \
    --argjson idle_seconds "$idle_seconds" \
    --arg reason "$reason" \
    '{lg_connected:$lg_connected,active:$active,locked:$locked,display_asleep:$display_asleep,idle_seconds:$idle_seconds,reason:$reason}'
