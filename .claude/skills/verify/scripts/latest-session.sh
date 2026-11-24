#!/bin/bash
# Print only the newest CMO run from LuaHistory (files are per day; many runs append to one file).
# A run starts at the last "[LOG] [init] YYYY-MM-DD HH:MM:SS" line (src/core/init.lua).
# Usage: latest-session.sh            -> header + the whole latest run
#        latest-session.sh <ERE>      -> only matching lines of the latest run (count on stderr)
#        latest-session.sh --errors   -> newest session log: Lua script execution errors
# Builds made before that init line existed have no marker: the script says so and exits 2.
[ -d "$CMO_DIR/Logs" ] || { echo "CMO_DIR unset or has no Logs/; ask the user" >&2; exit 1; }
cd "$CMO_DIR/Logs" || exit 1
if [ "$1" = "--errors" ]; then
  f=$(ls -1 2???-??-??_??.??.??.txt 2>/dev/null | sort | tail -1)
  echo "session log: $f"
  grep -n "Lua script execution error" "$f" || echo "no Lua script execution error"
  exit 0
fi
marker='^\[LOG\] \[init\] [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}'$'\r''?$'
f=""
for c in $(ls -1 LuaHistory_*.txt | sort -r); do
  grep -qE "$marker" "$c" && { f=$c; break; }
done
[ -n "$f" ] || { echo "no run marker in any LuaHistory (build predates the init time line); rebuild and play again" >&2; exit 2; }
start=$(grep -nE "$marker" "$f" | tail -1)
n=${start%%:*}
echo "file: $f  run started: ${start#*\] \[init\] }  (line $n)" >&2
if [ -n "$1" ]; then
  tail -n +"$n" "$f" | grep -E "$1" | tee /tmp/latest-session.$$ ; echo "matches: $(wc -l </tmp/latest-session.$$)" >&2; rm -f /tmp/latest-session.$$
else
  tail -n +"$n" "$f"
fi
