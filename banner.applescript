-- 맥 통화 배너(NotificationCenter)와 전화 앱의 버튼을 설명(description)으로 찾아 누른다. 「__list__」면 보이는 버튼 설명만 늘어놓는다
on run {which}
  set seen to {}
  repeat with pname in {"NotificationCenter", "Phone"}
    set r to my scan(contents of pname, which)
    if class of r is text then return r
    set seen to seen & r
  end repeat
  if which is "__list__" then
    set AppleScript's text item delimiters to ", "
    return seen as string
  end if
  return "no " & which
end run

on scan(pname, which)
  set found to {}
  tell application "System Events"
    if not (exists process pname) then return found
    tell process pname
      repeat with w in windows
        -- entire contents 를 변수에 먼저 받아야 한다 — 반복문에 바로 쓰면 아무것도 안 잡혔다
        set es to entire contents of w
        repeat with e in es
          try
            if (role of e as string) is "AXButton" then
              set d to description of e as string
              if which is "__list__" then
                set end of found to pname & ":" & d
              else if d is which then
                perform action "AXPress" of e
                return "pressed " & which
              end if
            end if
          end try
        end repeat
      end repeat
    end tell
  end tell
  return found
end scan
