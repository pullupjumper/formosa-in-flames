# Sourced by the check scripts. Re-runs the calling script through render.awk so its
# line protocol (TITLE/INFO/FAIL/WARN/OPEN/STAT/ROW/PASS/FAIL) prints in one layout. RAW=1 prints the protocol.
if [ -z "$RAW" ] && [ -z "$RENDER_INNER" ]; then
  c=0; [ -t 1 ] && c=1
  render_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  RENDER_INNER=1 bash "$0" "$@" | awk -v color="$c" -f "$render_dir/render.awk"
  exit "${PIPESTATUS[0]}"
fi
