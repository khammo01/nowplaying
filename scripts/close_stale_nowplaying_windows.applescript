-- Close only idle, dedicated previous NowPlaying windows. Never activate Terminal.
on should_close_window(tabCount, isBusy, tabTTY, currentTTY, tabTitle, windowTitle)
	if currentTTY is "" or currentTTY does not start with "/dev/" then return false
	if tabCount is not 1 or isBusy then return false
	if tabTTY is currentTTY then return false
	return tabTitle starts with "NagBot NowPlaying" or windowTitle contains "NowPlaying.command"
end should_close_window

on run argv
	if (count of argv) is not 1 then return "skipped: no current Terminal identity"
	set currentTTY to item 1 of argv
	if application "Terminal" is not running then return "skipped: Terminal not running"
	set closedCount to 0
	tell application "Terminal"
		repeat with w in (get windows)
			try
				set t to selected tab of w
				if my should_close_window(count of tabs of w, busy of t, tty of t, currentTTY, custom title of t, name of w) then
					close w saving no
					set closedCount to closedCount + 1
				end if
			end try
		end repeat
	end tell
	return "closed idle NowPlaying windows: " & closedCount
end run
