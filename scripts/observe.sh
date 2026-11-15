#!/bin/sh
# Field-test observer: prints one line every INTERVAL seconds, for DURATION seconds.
# A gap between two timestamps means the Mac slept. Read-only: changes no setting, writes nothing
# except its own output (stdout, or the file given as $3).
#
#   scripts/observe.sh DURATION [INTERVAL] [LOGFILE]
set -u
duration="${1:?usage: observe.sh DURATION [INTERVAL] [LOGFILE]}"
interval="${2:-5}"
log="${3:-/dev/stdout}"
sessions="$HOME/Library/Application Support/ClaudeDoesntSleep/sessions"

end=$(( $(date +%s) + duration ))
while [ "$(date +%s)" -lt "$end" ]; do
  lid=$(ioreg -r -k AppleClamshellState -d 1 | grep -o '"AppleClamshellState" = [A-Za-z]*' | awk '{print ($3 == "Yes") ? "closed" : "open"}')
  sd=$(ioreg -rc IOPMrootDomain -d 1 | grep -o '"SleepDisabled" = [A-Za-z]*' | awk '{print ($3 == "Yes") ? 1 : 0}')
  batt=$(pmset -g batt | awk -F"'" 'NR==1{src=$2} NR==2{split($0,a,"\t"); split(a[2],b,";"); pct=b[1]} END{print src " " pct}')
  app=$(pgrep -f 'MacOS/ClaudeDoesntSleep' | head -1)
  states=$(cat "$sessions"/*.json 2>/dev/null | grep -o '"state":"[a-z]*"' | cut -d'"' -f4 | tr '\n' ',' | sed 's/,$//')
  echo "$(date +%T) lid=$lid SleepDisabled=$sd power=$batt app=${app:-none} sessions=${states:-none}" >> "$log"
  sleep "$interval"
done
