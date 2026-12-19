#!/bin/bash
# Per-unit missileSystem timeline of the latest CMO run: every action a unit logged, in log order.
# Usage: missile-timeline.sh [side]   (side defaults to China; e.g. Taiwan)
# Each line: #<n> is the n-th missileSystem report of that side, then position=<FP|HA|RL|ATP> for an
# arrival or "tick" for the reload cycle, then the action and its fields.
side=${1:-China}
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
run=$(mktemp)
trap 'rm -f "$run"' EXIT
bash "$scripts_dir/latest-session.sh" > "$run" || exit $?

awk -v side="$side" '
  index($0, "[LOG] [missileSystem] side=" side ":") == 1 {
    h = $0; sub(/.*: /, "", h); sub(/ \|.*/, "", h); sub(/\r/, "", h); n++; next
  }
  /^\[/ { h = "" }
  h != "" && /unit=/ {
    u = $0; sub(/.*unit="/, "", u); sub(/".*/, "", u)
    a = $0; sub(/.*action=/, "", a); sub(/\r/, "", a)
    kind = h; if (kind ~ /position=/) { sub(/.*position=/, "position=", kind) } else { kind = "tick" }
    print u "\t#" n " " kind " " a
  }
' "$run" | sort -s -t$'\t' -k1,1 | awk -F'\t' '{ if ($1 != p) { print "\n" $1; p = $1 } print "   " $2 }'
