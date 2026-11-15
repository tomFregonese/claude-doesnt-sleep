#!/bin/sh
# Claude Doesn't Sleep: records what this Claude Code session is doing, for the menu bar app.
#
# Usage (from hooks.json): activity.sh busy|idle|wait|end   with the hook JSON on stdin.
#   busy  a turn is in progress (UserPromptSubmit, PreToolUse, PostToolUse)
#   idle  the turn ended (Stop): the idle window starts
#   wait  Claude asks the user something (Notification): idle, but only if it was busy,
#         so the "waiting for input" reminder does not restart the window
#   end   the session ended (SessionEnd): forget it
#
# Writes only ~/Library/Application Support/ClaudeDoesntSleep/{hook-heartbeat,sessions/<id>.json}.
# Never blocks or fails Claude Code: every path exits 0.

event="$1"
base="$HOME/Library/Application Support/ClaudeDoesntSleep"
dir="$base/sessions"

sid=$(/usr/bin/plutil -extract session_id raw -o - - 2>/dev/null)
case "$sid" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac   # also blocks path tricks

/bin/mkdir -p "$dir" 2>/dev/null || exit 0
/usr/bin/touch "$base/hook-heartbeat" 2>/dev/null
file="$dir/$sid.json"

case "$event" in
  end)  /bin/rm -f "$file"; exit 0 ;;
  busy) state=busy ;;
  idle) state=idle ;;
  wait) /usr/bin/grep -q '"state":"busy"' "$file" 2>/dev/null || exit 0; state=idle ;;
  *)    exit 0 ;;
esac

# The claude process: the first ancestor named "claude" (the app checks it is still alive).
p=$PPID; pid=""; i=0
while [ "$i" -lt 8 ] && [ -n "$p" ] && [ "$p" -gt 1 ]; do
  name=$(/bin/ps -o comm= -p "$p" 2>/dev/null)
  if [ "${name##*/}" = claude ]; then pid=$p; break; fi
  p=$(/bin/ps -o ppid= -p "$p" 2>/dev/null | /usr/bin/tr -d ' ')
  i=$((i + 1))
done
[ -n "$pid" ] || exit 0

tmp="$dir/.$sid.$$"
printf '{"state":"%s","ts":%s,"pid":%s}\n' "$state" "$(/bin/date +%s)" "$pid" > "$tmp" 2>/dev/null \
  && /bin/mv -f "$tmp" "$file" 2>/dev/null
exit 0
