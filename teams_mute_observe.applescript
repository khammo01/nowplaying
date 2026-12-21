-- Read only the established Teams meeting-controls branch, never calendar/chat contents.
on run
 try
  tell application "System Events"
   if not (exists process "MSTeams") then return "unknown|no_app"
   tell process "MSTeams"
    with timeout of 2 seconds
     repeat with w in windows
      set windowName to name of w as text
      if windowName does not start with "Calendar |" then
       try
        set p1 to UI element 1 of w
        set p2 to UI element 1 of p1
        set p3 to UI element 2 of p2
        set p4 to UI element 2 of p3
        set p5 to UI element 2 of p4
        set p6 to UI element 1 of p5
        set p7 to UI element 1 of p6
        set p8 to UI element 1 of p7
        set p9 to UI element 2 of p8
        set p10 to UI element 1 of p9
        set p11 to UI element 1 of p10
        set p12 to UI element 1 of p11
        set meetingRoot to UI element 1 of p12
        set controls to entire contents of UI element 3 of meetingRoot
        set hasLeave to false
        set hasMute to false
        set hasUnmute to false
        repeat with c in controls
         if role of c is "AXButton" and enabled of c then
          set labelText to name of c as text
          if labelText is "Leave" or labelText is "Hang up" then set hasLeave to true
          if labelText is "Mute mic" then set hasMute to true
          if labelText is "Unmute mic" then set hasUnmute to true
         end if
        end repeat
        if hasLeave and hasMute and not hasUnmute then return "unmuted|observed"
        if hasLeave and hasUnmute and not hasMute then return "muted|observed"
       on error
        -- A changed/missing branch is not evidence of mic state.
       end try
      end if
     end repeat
    end timeout
   end tell
  end tell
  return "unknown|no_call_or_controls_unavailable"
 on error
  return "unknown|observation_error"
 end try
end run
