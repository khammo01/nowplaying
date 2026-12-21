on run argv
	if (count argv) is not 2 then error "Missing exact native media target"
	set playerKind to item 1 of argv
	set wanted to item 2 of argv
	if wanted is "" then error "Missing native media identity"
	if playerKind is "vlc" then
		if application id "org.videolan.vlc" is not running then error "VLC was closed"
		tell application id "org.videolan.vlc"
			set actualPath to (path of current item) as text
			if actualPath is not wanted then error "VLC media changed"
			if not playing then play
		end tell
	else if playerKind is "quicktime" then
		if application id "com.apple.QuickTimePlayerX" is not running then error "QuickTime was closed"
		tell application id "com.apple.QuickTimePlayerX"
			set matches to every document whose name is wanted
			if (count matches) is not 1 then error "QuickTime document changed or is ambiguous"
			play item 1 of matches
		end tell
	else
		error "Unsupported native media player"
	end if
end run
