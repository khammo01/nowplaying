-- Send a command to the exact YouTube video selected by NowPlaying.
--
-- Usage:
--   osascript youtube_target_command.applescript captions
--   osascript youtube_target_command.applescript fullscreen
--   osascript youtube_target_command.applescript slower
--   osascript youtube_target_command.applescript faster
--   osascript youtube_target_command.applescript playpause
--   osascript youtube_target_command.applescript seek_relative 10

on split_pipe(theText)
	set oldDelimiters to AppleScript's text item delimiters
	set AppleScript's text item delimiters to "|"
	set theParts to text items of theText
	set AppleScript's text item delimiters to oldDelimiters
	return theParts
end split_pipe

on is_youtube_video(theURL)
	if theURL is missing value then return false
	set theURL to theURL as text
	return (theURL contains "youtube.com/watch") or (theURL contains "youtube.com/shorts/") or (theURL contains "youtu.be/")
end is_youtube_video

on inventory_path()
	return (POSIX path of (path to home folder)) & "NowPlaying/cache/browser-inventory.json"
end inventory_path

on collector_target_path()
	return "/tmp/nagmenu_nowplaying_tab_cache"
end collector_target_path

on read_cached_target()
	set inventoryFile to my inventory_path()
	-- The full scan normally updates every 8–30 s, but it can time out
	-- with many tabs. Never let an old scan override a live collector target.
	try
		do shell script "/usr/bin/jq -e '((now-(.updated_at // 0)) | . >= 0 and . <= 60)' " & quoted form of inventoryFile & " >/dev/null"
		try
			set cacheText to do shell script "/usr/bin/jq -r '(([.tabs[]? | select(.is_youtube_video == true and .media_metadata.playing == true)] | sort_by(.media_metadata.last_playback_at_ms // 0) | last) // ([.tabs[]? | select(.is_youtube_video == true and .media_metadata.paused == true)] | sort_by(.media_metadata.last_playback_at_ms // 0) | last) // .active // (if ((now-(.recent_active.last_confirmed_at//0)) <= 900) then .recent_active else null end)) as $t | if ($t.browser // \"\") != \"\" then [$t.browser,$t.window_index,$t.tab_index,$t.url] | join(\"|\") else empty end' " & quoted form of inventoryFile
			set cacheParts to my split_pipe(cacheText)
			if (count of cacheParts) ≥ 4 then return {item 1 of cacheParts, (item 2 of cacheParts as integer), (item 3 of cacheParts as integer), item 4 of cacheParts}
		end try
		-- A fresh inventory saying there is no target outranks the older file.
		return {}
	on error
	end try
	try
		set collectorFile to quoted form of my collector_target_path()
		set cacheText to do shell script "age=$(( $(/bin/date +%s) - $(/usr/bin/stat -f %m " & collectorFile & " 2>/dev/null || echo 0) )); [ \"$age\" -ge 0 ] && [ \"$age\" -le 60 ] && /bin/cat " & collectorFile
		set cacheParts to my split_pipe(cacheText)
		if (count of cacheParts) < 4 then return {}
		return {item 1 of cacheParts, (item 2 of cacheParts as integer), (item 3 of cacheParts as integer), item 4 of cacheParts}
	on error
		return {}
	end try
end read_cached_target

on resolve_safari_target(windowIndex, tabIndex, expectedURL)
	tell application "Safari"
		try
			set candidateWindow to window windowIndex
			set candidateTab to tab tabIndex of candidateWindow
			if URL of candidateTab is expectedURL and my is_youtube_video(URL of candidateTab) then return {candidateWindow, candidateTab}
		end try
		-- Tab indexes are volatile. The URL is the stable identity.
		repeat with candidateWindow in windows
			repeat with candidateTab in tabs of candidateWindow
				try
					if URL of candidateTab is expectedURL and my is_youtube_video(URL of candidateTab) then return {candidateWindow, candidateTab}
				end try
			end repeat
		end repeat
	end tell
	return {}
end resolve_safari_target

on resolve_chrome_target(windowIndex, tabIndex, expectedURL)
	tell application "Google Chrome"
		try
			set candidateWindow to window windowIndex
			set candidateTab to tab tabIndex of candidateWindow
			if URL of candidateTab is expectedURL and my is_youtube_video(URL of candidateTab) then return {candidateWindow, candidateTab}
		end try
		repeat with candidateWindow in windows
			repeat with candidateTab in tabs of candidateWindow
				try
					if URL of candidateTab is expectedURL and my is_youtube_video(URL of candidateTab) then return {candidateWindow, candidateTab}
				end try
			end repeat
		end repeat
	end tell
	return {}
end resolve_chrome_target

on resolve_cached_target(targetParts)
	if (count of targetParts) < 4 then return {}
	set browserName to item 1 of targetParts
	set windowIndex to item 2 of targetParts
	set tabIndex to item 3 of targetParts
	set expectedURL to item 4 of targetParts
	if expectedURL is "" then return {}
	if browserName is "Safari" and application "Safari" is running then
		set resolvedTarget to my resolve_safari_target(windowIndex, tabIndex, expectedURL)
	else if browserName is "Google Chrome" and application "Google Chrome" is running then
		set resolvedTarget to my resolve_chrome_target(windowIndex, tabIndex, expectedURL)
	else
		return {}
	end if
	if (count of resolvedTarget) < 2 then return {}
	return {browserName, item 1 of resolvedTarget, item 2 of resolvedTarget}
end resolve_cached_target

on fullscreen_probe_js()
	return "(() => {const media=Array.from(document.querySelectorAll('video'));const p=document.getElementById('movie_player');return media.length>0&&!!(document.fullscreenElement||document.webkitFullscreenElement||document.webkitIsFullScreen||media.some(v=>v.webkitDisplayingFullscreen||v.webkitPresentationMode==='fullscreen')||(p&&p.classList.contains('ytp-fullscreen')));})()"
end fullscreen_probe_js

on resolve_fullscreen_target()
	-- Native Safari fullscreen does not reliably follow AppleScript's front
	-- window ordering after pause. Inspect the presentation itself first.
	set fullscreenProbe to my fullscreen_probe_js()
	if application "Safari" is running then
		tell application "Safari"
			repeat with candidateWindow in windows
				repeat with candidateTab in tabs of candidateWindow
					try
						if my is_youtube_video(URL of candidateTab) and (do JavaScript fullscreenProbe in candidateTab) then return {"Safari", candidateWindow, candidateTab}
					end try
				end repeat
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with candidateWindow in windows
				repeat with candidateTab in tabs of candidateWindow
					try
						if my is_youtube_video(URL of candidateTab) and (execute candidateTab javascript fullscreenProbe) then return {"Google Chrome", candidateWindow, candidateTab}
					end try
				end repeat
			end repeat
		end tell
	end if
	return {}
end resolve_fullscreen_target

on resolve_playing_fallback()
	set playingProbe to "(() => [...document.querySelectorAll('video')].some(v=>!v.paused&&!v.ended&&v.readyState>=2))()"
	if application "Safari" is running then
		tell application "Safari"
			repeat with candidateWindow in windows
				repeat with candidateTab in tabs of candidateWindow
					try
						if my is_youtube_video(URL of candidateTab) and (do JavaScript playingProbe in candidateTab) then return {"Safari", candidateWindow, candidateTab}
					end try
				end repeat
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with candidateWindow in windows
				repeat with candidateTab in tabs of candidateWindow
					try
						if my is_youtube_video(URL of candidateTab) and (execute candidateTab javascript playingProbe) then return {"Google Chrome", candidateWindow, candidateTab}
					end try
				end repeat
			end repeat
		end tell
	end if
	return {}
end resolve_playing_fallback

on select_target(targetParts)
	set browserName to item 1 of targetParts
	set targetWindow to item 2 of targetParts
	set targetTab to item 3 of targetParts
	if browserName is "Safari" then
		tell application "Safari"
			set current tab of targetWindow to targetTab
			set index of targetWindow to 1
			activate
		end tell
	else
		tell application "Google Chrome"
			set active tab index of targetWindow to index of targetTab
			set index of targetWindow to 1
			activate
		end tell
	end if
end select_target

on javascript_on_target(targetParts, javascriptText)
	set browserName to item 1 of targetParts
	set targetTab to item 3 of targetParts
	if browserName is "Safari" then
		tell application "Safari" to return do JavaScript javascriptText in targetTab
	else
		tell application "Google Chrome" to return execute targetTab javascript javascriptText
	end if
end javascript_on_target

on run argv
	if (count of argv) < 1 then error "Missing YouTube command"
	set commandName to item 1 of argv
	set systemToggle to commandName is "system_playpause"
	if systemToggle then set commandName to "playpause"
	set cachedOnly to false
	if (count of argv) ≥ 2 and item 2 of argv is "cached_only" then set cachedOnly to true
	set targetParts to {}
	if not cachedOnly then set targetParts to my resolve_fullscreen_target()
	if (count of targetParts) < 3 then
		set cachedParts to my read_cached_target()
		if (count of cachedParts) >= 4 then
			if my is_youtube_video(item 4 of cachedParts) then
				set targetParts to my resolve_cached_target(cachedParts)
				if (count of targetParts) < 3 then return "ERROR|The selected YouTube tab is no longer open"
			end if
		else if not systemToggle and not cachedOnly then
			set targetParts to my resolve_playing_fallback()
		end if
	end if
	if (count of targetParts) < 3 then return "NO_TARGET|No current YouTube video found"
	if commandName is "target" then
		return (item 1 of targetParts) & "|" & my javascript_on_target(targetParts, "location.href")
	end if

	if commandName is "seek_relative" then
		if (count of argv) < 2 then error "Missing seek distance"
		set seekDistance to (item 2 of argv) as real
		set seekJS to "(() => { const v=document.querySelector('video'); if(!v) return 'no-video'; const next=Math.max(0,Math.min(Number.isFinite(v.duration)?v.duration:Infinity,v.currentTime+(" & seekDistance & "))); v.currentTime=next; return String(next); })()"
		return my javascript_on_target(targetParts, seekJS)
	end if

	-- Change speed on the resolved video element itself. YouTube's keyboard
	-- shortcuts are focus-sensitive in fullscreen, while playbackRate is not.
	if commandName is "slower" or commandName is "faster" then
		if commandName is "slower" then
			set speedDelta to -0.25
		else
			set speedDelta to 0.25
		end if
		set speedJS to "(() => { const v=document.querySelector('video'); if(!v) return 'no-video'; const next=Math.max(0.25,Math.min(2,Math.round((v.playbackRate+(" & speedDelta & "))*4)/4)); v.defaultPlaybackRate=next; v.playbackRate=next; v.dispatchEvent(new Event('ratechange')); return String(next); })()"
		return my javascript_on_target(targetParts, speedJS)
	end if

	-- Click YouTube's own captions control on the resolved tab. Activating the
	-- browser and typing "c" first exits the macOS fullscreen space while the
	-- video itself remains fullscreen, so the shortcut reaches the wrong view.
	-- This preserves fullscreen and still uses YouTube's native caption track.
	if commandName is "captions" then
		set captionsJS to "(() => { const button=document.querySelector('.ytp-subtitles-button'); if(!button) return 'no-caption-button'; button.click(); const player=document.getElementById('movie_player'); if(player && typeof player.isSubtitlesOn==='function') return player.isSubtitlesOn() ? 'captions:on' : 'captions:off'; return button.getAttribute('aria-pressed')==='true' ? 'captions:on' : 'captions:off'; })()"
		return my javascript_on_target(targetParts, captionsJS)
	end if

	-- Toggle the resolved video's player directly. This avoids depending on
	-- macOS MediaRemote, which Safari may drop while a YouTube tab continues
	-- playing, and avoids changing the frontmost app just to send the "k" key.
	if commandName is "playpause" then
		set playPauseJS to "(() => { const videos=[...document.querySelectorAll('video')];const visible=v=>{const r=v.getBoundingClientRect();return r.width>0&&r.height>0&&r.bottom>0&&r.right>0&&r.top<innerHeight&&r.left<innerWidth;};const fs=document.fullscreenElement||document.webkitFullscreenElement;const v=videos.find(v=>v.webkitDisplayingFullscreen||v.webkitPresentationMode==='fullscreen'||(fs&&(fs===v||fs.contains?.(v))))||(location.pathname.startsWith('/shorts/')?videos.find(visible):null)||videos.find(v=>!v.paused&&!v.ended&&v.readyState>=2)||videos.find(visible)||videos.find(v=>v.readyState>=2)||videos[0]; const p=location.pathname.startsWith('/shorts/')?null:document.getElementById('movie_player');try { if(!v)return 'no-video';if(typeof window!=='undefined')window.__nagmenuToggleCheck={v,url:location.href};if(!v.paused&&!v.ended){v.pause();if(p&&typeof p.pauseVideo==='function')p.pauseVideo();return 'paused';}if(v.ended)v.currentTime=0;if(typeof window!=='undefined')window.__nagmenuManualPlay?.allow(v);if(p&&typeof p.playVideo==='function'){p.playVideo();}else{const r=v.play();if(r&&typeof r.catch==='function')r.catch(()=>{});}return 'playing'; }catch(e){return 'error:'+String(e);} })()"
		set toggleResult to my javascript_on_target(targetParts, playPauseJS)
		-- The page API can accept a Play request without actually starting it.
		-- Verify only the exact video just toggled; never toggle again blindly.
		if toggleResult is "playing" or toggleResult is "paused" then
			delay 0.35
			set verifyJS to "(() => {const t=window.__nagmenuToggleCheck;if(!t||t.url!==location.href||!t.v.isConnected)return 'changed';return t.v.paused?'paused':'playing';})()"
			set observedState to my javascript_on_target(targetParts, verifyJS)
			if toggleResult is "playing" and observedState is "paused" then
				set retryJS to "(() => {const t=window.__nagmenuToggleCheck;if(!t||t.url!==location.href||!t.v.isConnected||!t.v.paused)return 'skip';window.__nagmenuManualPlay?.allow(t.v);try{const r=t.v.play();r?.catch?.(()=>{});return 'requested';}catch(e){return 'error:'+String(e);}})()"
				my javascript_on_target(targetParts, retryJS)
				delay 0.35
				set observedState to my javascript_on_target(targetParts, verifyJS)
			end if
			if observedState is not toggleResult then return "ERROR|Requested " & toggleResult & " but observed " & observedState
		end if
		return toggleResult
	end if

	-- Exit fullscreen directly inside the tab. A System Events "f" keystroke
	-- can first move macOS back to the browser's normal Space while Safari
	-- leaves the video playing in its fullscreen Space. Safari still requires a
	-- user-like keystroke to *enter* fullscreen, so that path falls through to
	-- the focused-key handling below.
	if commandName is "fullscreen" then
		set fullscreenProbeJS to my fullscreen_probe_js()
		set isFullscreen to my javascript_on_target(targetParts, fullscreenProbeJS)
		if isFullscreen then
			set exitFullscreenJS to "(() => { const v=document.querySelector('video'),b=document.querySelector('.ytp-fullscreen-button'); try { if(document.fullscreenElement&&document.exitFullscreen){document.exitFullscreen();return 'fullscreen:off';} if(document.webkitFullscreenElement&&document.webkitExitFullscreen){document.webkitExitFullscreen();return 'fullscreen:off';} if(v&&v.webkitDisplayingFullscreen&&v.webkitExitFullscreen){v.webkitExitFullscreen();return 'fullscreen:off';} if(b){b.click();return 'fullscreen:off';} } catch(e){return 'fullscreen:error';} return 'fullscreen:not-active'; })()"
			return my javascript_on_target(targetParts, exitFullscreenJS)
		end if
	end if

	set previousApp to ""
	try
		tell application "System Events" to set previousApp to name of first application process whose frontmost is true
	end try
	my select_target(targetParts)
	delay 0.08

	if commandName is "fullscreen" then
		tell application "System Events" to keystroke "f"
	else
		error "Unknown YouTube command: " & commandName
	end if

	delay 0.08
	-- Keep a newly-entered fullscreen video visible. For the other commands,
	-- give focus back to the dashboard/app that issued the command.
	if commandName is not "fullscreen" and previousApp is not "" and previousApp is not "Safari" and previousApp is not "Google Chrome" then
		try
			tell application "System Events" to set frontmost of process previousApp to true
		end try
	end if
	return "YouTube " & commandName & " sent"
end run
