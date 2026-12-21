-- Fast YouTube window controls for NagBot/BTT.
-- Modes: home, open, play, surprise. Returns OK|detail or ERROR|detail.

on run argv
	set actionName to "play"
	if (count of argv) > 0 then set actionName to item 1 of argv
	if actionName is "pause_all" then return my pause_all_youtube()
	if actionName is "home" then return my open_youtube_home()
	if actionName is "open" then return my open_youtube()
	if actionName is "surprise" then return my surprise_me()
	if actionName is "play_id" and (count of argv) > 1 then return my play_video_id(item 2 of argv)
	if actionName is "snapshot_id" and (count of argv) > 1 then return my snapshot_video_id(item 2 of argv)
	if actionName is "close_id" and (count of argv) > 1 then return my close_video_id(item 2 of argv)
	if actionName is "play_selected_id" and (count of argv) > 1 then
		set resumeSeconds to 0
		if (count of argv) > 2 then
			try
				set resumeSeconds to (item 3 of argv) as integer
			end try
		end if
		return my play_selected_video_id(item 2 of argv, resumeSeconds)
	end if
	if actionName is "pause_all" then return my pause_all_youtube()
	if actionName is "play_target" and (count of argv) > 4 then
		return my play_inventory_target(item 2 of argv, item 3 of argv as integer, item 4 of argv as integer, item 5 of argv)
	end if
	if actionName is "play" then return my play_youtube()
	return "ERROR|Unknown YouTube action: " & actionName
end run

on is_youtube_video(theURL)
	if theURL is missing value then return false
	set u to theURL as text
	return u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtu.be/"
end is_youtube_video

on is_youtube_page(theURL)
	if theURL is missing value then return false
	set u to theURL as text
	return u contains "youtube.com" or u contains "youtu.be"
end is_youtube_page

on is_youtube_home(theURL)
	if theURL is missing value then return false
	set u to theURL as text
	return u is "https://www.youtube.com/" or u starts with "https://www.youtube.com/?"
end is_youtube_home

on split_pipe(theText)
	set oldDelimiters to AppleScript's text item delimiters
	set AppleScript's text item delimiters to "|"
	set pieces to text items of theText
	set AppleScript's text item delimiters to oldDelimiters
	return pieces
end split_pipe

on inventory_path()
	return (POSIX path of (path to home folder)) & "NowPlaying/cache/browser-inventory.json"
end inventory_path

on cached_target()
	-- Prefer the atomic inventory maintained by the NowPlaying observer. It is
	-- richer than the compatibility file and updated without blocking commands.
	try
		set cacheText to do shell script "/usr/bin/jq -r 'if (.active.browser // \"\") != \"\" then [.active.browser,.active.window_index,.active.tab_index,.active.url] | join(\"|\") else empty end' " & quoted form of my inventory_path()
		set p to my split_pipe(cacheText)
		if (count of p) ≥ 4 then return {item 1 of p, item 2 of p as integer, item 3 of p as integer, item 4 of p}
	on error
	end try
	-- Compatibility during startup and on older installations.
	try
		set cacheText to do shell script "cat /tmp/nagmenu_nowplaying_tab_cache"
		set p to my split_pipe(cacheText)
		if (count of p) ≥ 4 then return {item 1 of p, item 2 of p as integer, item 3 of p as integer, item 4 of p}
	on error
	end try
	return {}
end cached_target

on pause_competing_media()
	try
		do shell script "test -f " & quoted form of ((POSIX path of (path to home folder)) & "Library/LaunchAgents/com.nagbot.display-wake-pause.plist")
		return my pause_competing_media_mini()
	on error
	end try
	-- Starting a selected YouTube video is an intentional source switch. The
	-- inventory observer records tabs that were playing at its last sample, but
	-- Safari can resume a selected tab after a long idle before that state is
	-- visible in the cache. Pause every browser window's live selected YouTube
	-- tab first, then cover any other playing tabs recorded by the inventory.
	-- This remains fast because JavaScript runs on at most one live tab per
	-- window instead of every tab in a large browser session.
	set pauseJS to "(() => {let count=0;const player=document.getElementById('movie_player');try{if(player&&typeof player.getPlayerState==='function'&&player.getPlayerState()===1&&typeof player.pauseVideo==='function'){player.pauseVideo();count++;}}catch(e){}for(const media of document.querySelectorAll('video,audio')){try{if(!media.paused&&!media.ended){media.pause();count++;}if(media.webkitDisplayingFullscreen&&typeof media.webkitExitFullscreen==='function')media.webkitExitFullscreen();}catch(e){}}try{if(document.fullscreenElement&&document.exitFullscreen)document.exitFullscreen().catch(()=>{});else if(document.webkitFullscreenElement&&document.webkitExitFullscreen)document.webkitExitFullscreen();}catch(e){}return String(count);})()"
	if application "Safari" is running then
		tell application "Safari"
			repeat with candidateWindow in windows
				try
					set candidateTab to current tab of candidateWindow
					if my is_youtube_video(URL of candidateTab) then do JavaScript pauseJS in candidateTab
				on error
				end try
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with candidateWindow in windows
				try
					set candidateTab to active tab of candidateWindow
					if my is_youtube_video(URL of candidateTab) then execute candidateTab javascript pauseJS
				on error
				end try
			end repeat
		end tell
	end if
	set playingTargets to ""
	try
		set query to "/usr/bin/jq -r '.tabs[] | select((.media_metadata.playing // false)==true) | [.browser,(.window_index|tostring),(.tab_index|tostring),.url] | join(\"|\")' " & quoted form of my inventory_path()
		set playingTargets to do shell script query
	on error
	end try
	if playingTargets is not "" then
		repeat with targetLine in paragraphs of playingTargets
			try
				set fields to my split_pipe(targetLine as text)
				if (count of fields) ≥ 4 then
					set browserName to item 1 of fields
					set windowIndex to item 2 of fields as integer
					set tabIndex to item 3 of fields as integer
					set expectedURL to item 4 of fields
					if browserName is "Safari" and application "Safari" is running then
						tell application "Safari"
							set candidateTab to tab tabIndex of window windowIndex
							if (URL of candidateTab as text) is expectedURL then do JavaScript pauseJS in candidateTab
						end tell
					else if browserName is "Google Chrome" and application "Google Chrome" is running then
						tell application "Google Chrome"
							set candidateTab to tab tabIndex of window windowIndex
							if (URL of candidateTab as text) is expectedURL then execute candidateTab javascript pauseJS
						end tell
					end if
				end if
			on error
				-- A moved/closed source tab is already no longer competing.
			end try
		end repeat
	end if
	try
		tell application "Music" to if player state is playing then pause
	end try
	if application "VLC" is running then
		-- Resolve VLC's dictionary only after this check. A static tell block
		-- can launch VLC while this whole file is being compiled for any action.
		try
			run script "tell application \"VLC\"\nif playing then pause\nend tell"
		end try
	end if
end pause_competing_media

on pause_competing_media_mini()
	-- Starting a selected YouTube video is an intentional source switch. Pause
	-- every currently playing browser media element first, including media on
	-- non-YouTube sites, so a cached/queued launch cannot create two audio
	-- streams. Pause YouTube through its player API as well as the HTML media
	-- element because Safari's native fullscreen presentation can otherwise
	-- survive a tab switch. Leave fullscreen before activating the destination.
	-- The chosen target is played again immediately afterward.
	set pauseJS to "(() => {let count=0;const player=document.getElementById('movie_player');try{if(player&&typeof player.getPlayerState==='function'&&player.getPlayerState()===1&&typeof player.pauseVideo==='function'){player.pauseVideo();count++;}}catch(e){}for(const media of document.querySelectorAll('video,audio')){try{if(!media.paused&&!media.ended){media.pause();count++;}if(media.webkitDisplayingFullscreen&&typeof media.webkitExitFullscreen==='function')media.webkitExitFullscreen();}catch(e){}}try{if(document.fullscreenElement&&document.exitFullscreen)document.exitFullscreen().catch(()=>{});else if(document.webkitFullscreenElement&&document.webkitExitFullscreen)document.webkitExitFullscreen();}catch(e){}return String(count);})()"
	if application "Safari" is running then
		tell application "Safari"
			repeat with candidateWindow in windows
				repeat with candidateTab in tabs of candidateWindow
					try
						set tabURL to URL of candidateTab as text
						if tabURL does not contain "homeassistant" and tabURL does not contain ":8123" then do JavaScript pauseJS in candidateTab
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
						set tabURL to URL of candidateTab as text
						if tabURL does not contain "homeassistant" and tabURL does not contain ":8123" then execute candidateTab javascript pauseJS
					end try
				end repeat
			end repeat
		end tell
	end if
	try
		tell application "Music" to if player state is playing then pause
	end try
	if application "VLC" is running then
		-- Resolve VLC's dictionary only after this check. A static tell block
		-- can launch VLC while this whole file is being compiled for any action.
		try
			run script "tell application \"VLC\"\nif playing then pause\nend tell"
		end try
	end if
end pause_competing_media_mini

on await_target_playback(browserName, targetTab)
	-- A resolved AppleEvent only means the JavaScript ran. Require the actual
	-- video clock to advance, and preserve a rejected play promise as an error.
	set probeJS to "(() => {const r=window.__nagmenuRequestedPlayback;const v=document.querySelector('video.html5-main-video')||document.querySelector('video');if(!r||!v)return 'WAIT';if(v!==r.video||v.currentTime<r.initialTime){r.video=v;r.initialTime=v.currentTime;return 'WAIT';}if(!v.paused&&!v.ended&&v.readyState>=2&&v.currentTime>r.initialTime+0.03)return 'OK|'+document.title;if(r.error)return 'ERROR|YouTube playback was blocked: '+r.error;return 'WAIT';})()"
	repeat 60 times
		delay 0.1
		try
			if browserName is "Safari" then
				tell application "Safari" to set playbackResult to do JavaScript probeJS in targetTab
			else
				tell application "Google Chrome" to set playbackResult to execute targetTab javascript probeJS
			end if
			if playbackResult starts with "OK|" or playbackResult starts with "ERROR|" then return playbackResult
		on error errorText
			return "ERROR|" & errorText
		end try
	end repeat
	return "ERROR|YouTube accepted Play but the video did not start"
end await_target_playback

on play_inventory_target(browserName, windowIndex, tabIndex, videoID)
	if (length of videoID) is not 11 then return "ERROR|Invalid YouTube video ID"
	if browserName is "Chrome" then set browserName to "Google Chrome"
	try
		if browserName is "Safari" and application "Safari" is running then
			tell application "Safari"
				set liveURL to URL of tab tabIndex of window windowIndex as text
			end tell
			if my url_video_id(liveURL) is videoID then return my play_target(browserName, windowIndex, tabIndex, liveURL)
		else if browserName is "Google Chrome" and application "Google Chrome" is running then
			tell application "Google Chrome"
				set liveURL to URL of tab tabIndex of window windowIndex as text
			end tell
			if my url_video_id(liveURL) is videoID then return my play_target(browserName, windowIndex, tabIndex, liveURL)
		end if
	on error
	end try
	-- Window and tab indexes can move between detection and a controller tap.
	-- Preserve the user's selection by relocating the same stable video ID.
	return my play_video_id(videoID)
end play_inventory_target

on play_target(browserName, windowIndex, tabIndex, expectedURL)
	set playJS to "(() => {const v=document.querySelector('video.html5-main-video')||document.querySelector('video');if(!v)return 'ERROR|Video is not ready';if(v.ended||(Number.isFinite(v.duration)&&v.duration>0&&v.currentTime>=v.duration-0.5))v.currentTime=0;if(typeof window!=='undefined')window.__nagmenuManualPlay?.allow(v);const r=window.__nagmenuRequestedPlayback={video:v,initialTime:v.currentTime,error:''};const p=document.getElementById('movie_player');try{if(p&&typeof p.playVideo==='function')p.playVideo();}catch(e){}try{const result=v.play();if(result&&result.catch)result.catch(e=>{r.error=e.message||String(e);});}catch(e){r.error=e.message||String(e);}return 'WAIT';})()"
	set playJS to my manual_play_guard() & ";" & linefeed & playJS
	try
		-- Pause the source while its fullscreen/tab context is still intact. Doing
		-- this after selecting the destination can leave the old Safari fullscreen
		-- player running behind the newly selected video.
		my pause_competing_media()
		if browserName is "Safari" then
			tell application "Safari"
				set w to window windowIndex
				set t to tab tabIndex of w
				if expectedURL is not "" and URL of t is not expectedURL then
					repeat with candidateWindow in windows
						repeat with candidateTab in tabs of candidateWindow
							if URL of candidateTab is expectedURL then set {w, t} to {candidateWindow, candidateTab}
						end repeat
					end repeat
				end if
				if expectedURL is not "" and URL of t is not expectedURL then return "ERROR|The saved YouTube tab moved"
				if not my is_youtube_video(URL of t) then return "ERROR|The saved YouTube tab is gone"
				set current tab of w to t
				set index of w to 1
				activate
				set dispatchResult to do JavaScript playJS in t
			end tell
			if dispatchResult starts with "ERROR|" then return dispatchResult
			return my await_target_playback(browserName, t)
		else if browserName is "Google Chrome" then
			tell application "Google Chrome"
				set w to window windowIndex
				set t to tab tabIndex of w
				if expectedURL is not "" and URL of t is not expectedURL then
					repeat with candidateWindow in windows
						repeat with candidateTab in tabs of candidateWindow
							if URL of candidateTab is expectedURL then set {w, t} to {candidateWindow, candidateTab}
						end repeat
					end repeat
				end if
				if expectedURL is not "" and URL of t is not expectedURL then return "ERROR|The saved YouTube tab moved"
				if not my is_youtube_video(URL of t) then return "ERROR|The saved YouTube tab is gone"
				set active tab index of w to index of t
				set index of w to 1
				activate
				set dispatchResult to execute t javascript playJS
			end tell
			if dispatchResult starts with "ERROR|" then return dispatchResult
			return my await_target_playback(browserName, t)
		end if
	on error errorText
		return "ERROR|" & errorText
	end try
	return "ERROR|No supported browser"
end play_target

on play_youtube()
	-- The NowPlaying cache is the cheapest and most accurate last-played target.
	set cached to my cached_target()
	if (count of cached) is 4 then
		set cachedResult to my play_target(item 1 of cached, item 2 of cached, item 3 of cached, item 4 of cached)
		if cachedResult starts with "OK|" then return cachedResult
	end if

	-- Fall back to the most recently active YouTube tab. If no tab has playback
	-- history, select the first tab in the window containing the largest queue.
	set probeJS to "(() => {const v=document.querySelector('video');const last=window.__nagmenuPlayback;const rank=v?(!v.paused&&!v.ended?3:(v.currentTime>0||v.ended?2:1)):1;return rank+'|'+(last&&last.url===location.href?Number(last.at)||0:0);})()"
	set bestBrowser to ""
	set bestWindow to 0
	set bestTab to 0
	set bestRank to 0
	set bestTime to 0
	set queueBrowser to ""
	set queueWindow to 0
	set queueTab to 0
	set queueCount to 0

	if application "Safari" is running then
		tell application "Safari"
			repeat with wi from 1 to count of windows
				set thisCount to 0
				set firstTab to 0
				repeat with ti from 1 to count of tabs of window wi
					try
						set t to tab ti of window wi
						if my is_youtube_video(URL of t) then
							set thisCount to thisCount + 1
							if firstTab is 0 then set firstTab to ti
							set fields to my split_pipe(do JavaScript probeJS in t)
							set r to item 1 of fields as integer
							set stamp to item 2 of fields as real
							if r > bestRank or (r = bestRank and stamp > bestTime) then
								set {bestBrowser, bestWindow, bestTab, bestRank, bestTime} to {"Safari", wi, ti, r, stamp}
							end if
						end if
					end try
				end repeat
				if thisCount > queueCount then set {queueBrowser, queueWindow, queueTab, queueCount} to {"Safari", wi, firstTab, thisCount}
			end repeat
		end tell
	end if

	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with wi from 1 to count of windows
				set thisCount to 0
				set firstTab to 0
				repeat with ti from 1 to count of tabs of window wi
					try
						set t to tab ti of window wi
						if my is_youtube_video(URL of t) then
							set thisCount to thisCount + 1
							if firstTab is 0 then set firstTab to ti
							set fields to my split_pipe(execute t javascript probeJS)
							set r to item 1 of fields as integer
							set stamp to item 2 of fields as real
							if r > bestRank or (r = bestRank and stamp > bestTime) then
								set {bestBrowser, bestWindow, bestTab, bestRank, bestTime} to {"Google Chrome", wi, ti, r, stamp}
							end if
						end if
					end try
				end repeat
				if thisCount > queueCount then set {queueBrowser, queueWindow, queueTab, queueCount} to {"Google Chrome", wi, firstTab, thisCount}
			end repeat
		end tell
	end if

	if bestRank > 1 then return my play_target(bestBrowser, bestWindow, bestTab, "")
	if queueCount > 0 then return my play_target(queueBrowser, queueWindow, queueTab, "")
	return "ERROR|No YouTube video tabs are open"
end play_youtube

on play_video_id(videoID)
	if (length of videoID) is not 11 then return "ERROR|Invalid YouTube video ID"
	set cachedResult to ""
	try
		set query to "/usr/bin/jq -r --arg id " & quoted form of videoID & " '.tabs[] | select(.is_youtube_video==true and (.url | contains($id))) | [.browser,.window_index,.tab_index,.url] | join(\"|\")' " & quoted form of my inventory_path() & " | /usr/bin/head -n 1"
		set cacheText to do shell script query
		set p to my split_pipe(cacheText)
		if (count of p) ≥ 4 and my url_video_id(item 4 of p) is videoID then
			set cachedResult to my play_target(item 1 of p, item 2 of p as integer, item 3 of p as integer, item 4 of p)
			if cachedResult starts with "OK|" then return cachedResult
		end if
	on error
	end try

	-- Window and tab indices are only hints. Safari can renumber them whenever a
	-- tab or window closes, while the queue still contains a perfectly valid
	-- video ID. Recover against the live browser before rejecting the press.
	if application "Safari" is running then
		tell application "Safari"
			repeat with wi from 1 to count of windows
				repeat with ti from 1 to count of tabs of window wi
					try
						set liveURL to URL of tab ti of window wi as text
						if my url_video_id(liveURL) is videoID then return my play_target("Safari", wi, ti, liveURL)
					end try
				end repeat
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with wi from 1 to count of windows
				repeat with ti from 1 to count of tabs of window wi
					try
						set liveURL to URL of tab ti of window wi as text
						if my url_video_id(liveURL) is videoID then return my play_target("Google Chrome", wi, ti, liveURL)
					end try
				end repeat
			end repeat
		end tell
	end if
	if cachedResult starts with "ERROR|" then return cachedResult
	return "ERROR|That queued video is no longer open"
end play_video_id

on play_selected_video_id(videoID, resumeSeconds)
	-- A queue can belong to the other Mac. Resume locally if present; otherwise
	-- open the deliberately selected video on this playback destination.
	if (length of videoID) is not 11 then return "ERROR|Invalid YouTube video ID"
	repeat with c in characters of videoID
		if "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-" does not contain (c as text) then return "ERROR|Invalid YouTube video ID"
	end repeat
	set existingResult to my play_video_id(videoID)
	if existingResult is not "ERROR|That queued video is no longer open" then return existingResult
	try
		my pause_competing_media()
		tell application "Safari"
			set targetDocument to make new document with properties {URL:"https://www.youtube.com/watch?v=" & videoID & "&autoplay=1&t=" & (resumeSeconds as text)}
			set targetWindow to front window
			set targetTab to current tab of targetWindow
			set current tab of targetWindow to targetTab
			set index of targetWindow to 1
			activate
		end tell
		-- A successful dispatch is not proof that playback started. Wait for the
		-- new page's video element to report actual playback before returning OK.
		repeat 80 times
			delay 0.25
			try
				tell application "Safari" to set playResult to do JavaScript (my manual_play_guard() & ";" & "(() => {const v=document.querySelector('video');if(!v||v.readyState<2)return 'WAIT';let r=window.__nagmenuOpenedPlayback;if(!r||r.video!==v)r=window.__nagmenuOpenedPlayback={video:v,initialTime:v.currentTime,error:''};if(r.error)return 'ERROR|YouTube playback was blocked: '+r.error;if(v.paused){if(typeof window!=='undefined')window.__nagmenuManualPlay?.allow(v);const p=v.play();if(p&&p.catch)p.catch(e=>r.error=e.message||String(e));return 'WAIT';}return !v.ended&&v.currentTime>r.initialTime+0.03?'OK|'+document.title:'WAIT';})()") in targetTab
				if playResult starts with "ERROR|" then return playResult
				if playResult starts with "OK|" then
					tell application "Safari"
						set current tab of targetWindow to targetTab
						set index of targetWindow to 1
						activate
					end tell
					return playResult
				end if
			end try
		end repeat
		return "ERROR|The selected YouTube video opened but playback did not start"
	on error errorText
		return "ERROR|" & errorText
	end try
end play_selected_video_id

on open_youtube()
	set bestBrowser to ""
	set bestWindow to 0
	set bestTab to 0
	set bestCount to 0
	if application "Safari" is running then
		tell application "Safari"
			repeat with wi from 1 to count of windows
				set c to 0
				set firstTab to 0
				repeat with ti from 1 to count of tabs of window wi
					if my is_youtube_page(URL of tab ti of window wi) then
						set c to c + 1
						if firstTab is 0 then set firstTab to ti
					end if
				end repeat
				if c > bestCount then set {bestBrowser, bestWindow, bestTab, bestCount} to {"Safari", wi, firstTab, c}
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with wi from 1 to count of windows
				set c to 0
				set firstTab to 0
				repeat with ti from 1 to count of tabs of window wi
					if my is_youtube_page(URL of tab ti of window wi) then
						set c to c + 1
						if firstTab is 0 then set firstTab to ti
					end if
				end repeat
				if c > bestCount then set {bestBrowser, bestWindow, bestTab, bestCount} to {"Google Chrome", wi, firstTab, c}
			end repeat
		end tell
	end if
	if bestCount > 0 then
		if bestBrowser is "Safari" then
			tell application "Safari"
				set current tab of window bestWindow to tab bestTab of window bestWindow
				set index of window bestWindow to 1
				activate
			end tell
		else
			tell application "Google Chrome"
				set active tab index of window bestWindow to bestTab
				set index of window bestWindow to 1
				activate
			end tell
		end if
		return "OK|Opened the largest YouTube window"
	end if
	tell application "Safari"
		make new document with properties {URL:"https://www.youtube.com/"}
		activate
	end tell
	return "OK|Opened YouTube"
end open_youtube

on open_youtube_home()
	if application "Safari" is running then
		tell application "Safari"
			repeat with wi from 1 to count of windows
				repeat with ti from 1 to count of tabs of window wi
					if my is_youtube_home(URL of tab ti of window wi) then
						set current tab of window wi to tab ti of window wi
						set index of window wi to 1
						activate
						return "OK|Opened YouTube Home"
					end if
				end repeat
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with wi from 1 to count of windows
				repeat with ti from 1 to count of tabs of window wi
					if my is_youtube_home(URL of tab ti of window wi) then
						set active tab index of window wi to ti
						set index of window wi to 1
						activate
						return "OK|Opened YouTube Home"
					end if
				end repeat
			end repeat
		end tell
	end if
	tell application "Safari"
		make new document with properties {URL:"https://www.youtube.com/"}
		activate
	end tell
	return "OK|Opened YouTube Home"
end open_youtube_home

on surprise_me()
	set targetWindow to 0
	set targetTab to 0
	if application "Safari" is running then
		tell application "Safari"
			repeat with wi from 1 to count of windows
				repeat with ti from 1 to count of tabs of window wi
					if my is_youtube_home(URL of tab ti of window wi) then
						set {targetWindow, targetTab} to {wi, ti}
						exit repeat
					end if
				end repeat
				if targetWindow > 0 then exit repeat
			end repeat
			if targetWindow is 0 then
				make new document with properties {URL:"https://www.youtube.com/"}
				set {targetWindow, targetTab} to {1, 1}
			end if
			set w to window targetWindow
			set t to tab targetTab of w
			set current tab of w to t
			set index of w to 1
			activate
			set recommendationJS to "(() => {const selectors=['a.ytLockupViewModelContentImage[href*=\"/watch\"]','ytd-rich-item-renderer:not([is-ad]) a[href*=\"/watch\"]','ytd-rich-item-renderer a[href*=\"/watch\"]','a[href*=\"/watch\"]'];for(const s of selectors){const a=[...document.querySelectorAll(s)].find(x=>x.href&&!x.closest('ytd-ad-slot-renderer,ytm-promoted-sparkles-web-renderer')&&!x.href.includes('/watch?list='));if(a)return a.href;}return '';})()"
			repeat 24 times
				try
					set destination to do JavaScript recommendationJS in t
					if destination is not "" then
						set URL of t to destination
						my pause_competing_media()
						repeat 24 times
							delay 0.25
							set playResult to do JavaScript (my manual_play_guard() & ";" & "(() => {const v=document.querySelector('video');if(!v)return '';if(typeof window!=='undefined')window.__nagmenuManualPlay?.allow(v);v.play().catch(()=>{});return 'OK|'+(document.title||'YouTube surprise');})()") in t
							if playResult starts with "OK|" then return playResult
						end repeat
						return "ERROR|The surprise video did not become ready"
					end if
				end try
				delay 0.25
			end repeat
		end tell
	end if
	return "ERROR|No YouTube recommendation was available"
end surprise_me


on url_video_id(theURL)
	try
		set u to theURL as text
		if u starts with "https://www.youtube.com/watch?" or u starts with "https://youtube.com/watch?" or u starts with "https://m.youtube.com/watch?" then
			set oldD to AppleScript's text item delimiters
			set AppleScript's text item delimiters to "?"
			set q to text item 2 of u
			set AppleScript's text item delimiters to "&"
			set parts to text items of q
			set AppleScript's text item delimiters to oldD
			repeat with partValue in parts
				if (partValue as text) starts with "v=" then return text 3 thru -1 of (partValue as text)
			end repeat
		else if u starts with "https://www.youtube.com/shorts/" or u starts with "https://youtube.com/shorts/" or u starts with "https://youtu.be/" then
			set oldD to AppleScript's text item delimiters
			set AppleScript's text item delimiters to "/"
			set tailValue to last text item of u
			set AppleScript's text item delimiters to "?"
			set resultValue to first text item of tailValue
			set AppleScript's text item delimiters to oldD
			return resultValue
		end if
	end try
	return ""
end url_video_id

on close_video_id(videoID)
	if (length of videoID) is not 11 then return "ERROR|Invalid YouTube video ID"
	repeat with c in characters of videoID
		if "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-" does not contain (c as text) then return "ERROR|Invalid YouTube video ID"
	end repeat
	-- Never use Next, activate a browser, or play another tab as part of close.
	-- If the target is selected, leave a neutral blank tab selected first so
	-- YouTube cannot resume a neighbouring media tab when this one closes.
	if application "Safari" is running then
		tell application "Safari"
			repeat with w in windows
				set tabURLs to URL of every tab of w
				repeat with ti from (count of tabURLs) to 1 by -1
					if my url_video_id(item ti of tabURLs) is videoID then
						set t to tab ti of w
						try
							do JavaScript "document.querySelectorAll('video,audio').forEach(v=>v.pause())" in t
						end try
						if index of current tab of w is ti then
							set neutralTab to make new tab at end of tabs of w with properties {URL:"about:blank"}
							set current tab of w to neutralTab
						end if
						close t
						return "OK|Closed the selected video"
					end if
				end repeat
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with w in windows
				set tabURLs to URL of every tab of w
				repeat with ti from (count of tabURLs) to 1 by -1
					if my url_video_id(item ti of tabURLs) is videoID then
						set t to tab ti of w
						try
							execute t javascript "document.querySelectorAll('video,audio').forEach(v=>v.pause())"
						end try
						if active tab index of w is ti then
							make new tab at end of tabs of w with properties {URL:"about:blank"}
							set active tab index of w to count of tabs of w
						end if
						close t
						return "OK|Closed the selected video"
					end if
				end repeat
			end repeat
		end tell
	end if
	return "OK|That video tab was already closed"
end close_video_id


on snapshot_video_id(videoID)
	if (length of videoID) is not 11 then return "{}"
	set snapshotJS to "(() => {const p=document.getElementById('movie_player');const d=p?.getVideoData?.()||{};const r=window.ytInitialPlayerResponse?.videoDetails||{};const v=document.querySelector('video.html5-main-video')||document.querySelector('video');const fmt=n=>{n=Math.max(0,Math.floor(Number(n)||0));return n>=3600?Math.floor(n/3600)+':'+String(Math.floor(n%3600/60)).padStart(2,'0')+':'+String(n%60).padStart(2,'0'):Math.floor(n/60)+':'+String(n%60).padStart(2,'0')};const ad=p?.classList.contains('ad-showing');const id=new URL(location.href).searchParams.get('v')||location.pathname.split('/shorts/')[1]?.split('/')[0]||d.video_id;return JSON.stringify({video_id:id,url:location.href,track:d.title||r.title||document.title.replace(/ - YouTube$/,''),artist:d.author||r.author||'',duration:fmt(r.lengthSeconds||v?.duration),current_position:fmt(ad?0:v?.currentTime),thumbnail_url:'https://i.ytimg.com/vi/'+id+'/mqdefault.jpg',media_source:'youtube',media_status:'youtube',provisional:false,youtube_playing:!!v&&!v.paused&&!v.ended});})()"
	if application "Safari" is running then
		tell application "Safari"
			repeat with w in windows
				repeat with t in tabs of w
					if my url_video_id(URL of t) is videoID then return do JavaScript snapshotJS in t
				end repeat
			end repeat
		end tell
	end if
	if application "Google Chrome" is running then
		tell application "Google Chrome"
			repeat with w in windows
				repeat with t in tabs of w
					if my url_video_id(URL of t) is videoID then return execute t javascript snapshotJS
				end repeat
			end repeat
		end tell
	end if
	return "{}"
end snapshot_video_id

on manual_play_guard()
 return read POSIX file ((POSIX path of (path to home folder)) & "NowPlaying/scripts/youtube_manual_play_guard.js") as «class utf8»
end manual_play_guard

-- Explicit pause-only route. Never let an unknown transport mode fall through to Play.
on pause_all_youtube()
 set pauseJS to "(() => {if(!/(^|\\.)youtube\\.com$/.test(location.hostname))return 0;let n=0;for(const v of document.querySelectorAll('video,audio')){if(!v.paused&&!v.ended){v.pause();n++;}}return n;})()"
set guardUntil to "0"
try
 set guardUntil to do shell script "/bin/cat " & quoted form of ((POSIX path of (path to home folder)) & "NowPlaying/cache/youtube-hdmi-guard-until") & " 2>/dev/null | /usr/bin/grep -Ex '[0-9]{13}'"
end try
if guardUntil is not "0" then set pauseJS to "window.__nagmenuHDMIUntil=" & guardUntil & ";" & my manual_play_guard() & ";" & pauseJS
 set pausedCount to 0
 if application "Safari" is running then
  tell application "Safari"
   repeat with w in windows
    repeat with t in tabs of w
     if my is_youtube_page(URL of t) then
      try
       set pausedCount to pausedCount + (do JavaScript pauseJS in t)
      end try
     end if
    end repeat
   end repeat
  end tell
 end if
 if application "Google Chrome" is running then
  tell application "Google Chrome"
   repeat with w in windows
    repeat with t in tabs of w
     if my is_youtube_page(URL of t) then
      try
       set pausedCount to pausedCount + (execute t javascript pauseJS)
      end try
     end if
    end repeat
   end repeat
  end tell
 end if
 return "OK|Paused " & (pausedCount as integer) & " YouTube players"
end pause_all_youtube
