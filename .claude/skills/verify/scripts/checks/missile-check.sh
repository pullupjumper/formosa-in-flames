#!/bin/bash
# Check the missileSystem log of the latest CMO run for stuck or looping units.
# Usage: missile-check.sh [side] [loop]   (side defaults to China; loop = repeat count that counts as a loop, default 4)
# Output: a rendered report (see render.awk); RAW=1 prints the line protocol it reads.
# Exit: 0 PASS, 1 FAIL, 2 no run marker (see latest-session.sh).
# FAIL: a Lua script execution error, a FAIL/ERROR row (logged under "[ERROR] side=X: <missile action>"), a unit that repeats one move action <loop> times,
#       or a step the flow table missile-flows.txt does not allow (the table documents the correct flows).
# OPEN rows (a reload or transload still running when the log ends) and WARN rows are printed but do not fail.
side=${1:-China}
loop=${2:-4}
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
. "$scripts_dir/lib/render.sh"
echo "TITLE missileSystem"
run=$(mktemp)
trap 'rm -f "$run"' EXIT
bash "$scripts_dir/latest-session.sh" > "$run" || exit $?

fail=0
errors=$(bash "$scripts_dir/latest-session.sh" --errors)
echo "INFO $(echo "$errors" | head -1)"
if ! echo "$errors" | grep -q "no Lua script execution error"; then
  echo "FAIL lua error:"; echo "$errors" | tail -n +2
  fail=1
fi

awk -v side="$side" -v loop="$loop" -v flows="$dir/missile-flows.txt" '
  function field(line, key,   m) {
    if (match(line, key "=\"[^\"]*\"")) { m = substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 3); return m }
    if (match(line, key "=[^ \r]+")) return substr(line, RSTART + length(key) + 1, RLENGTH - length(key) - 1)
    return ""
  }
  BEGIN {
    # LogFormat.report sends FAIL/ERROR rows to "[ERROR] side=X: <action>"; GNSS and SIGINT share that prefix
    errScopes = ": (Reload cycle|Position event|Initialize missile system|Add missile systems|Cleanup missile system)"
    while ((getline line < flows) > 0) {
      if (line ~ /^#/ || line !~ /:/) continue
      from = line; sub(/:.*/, "", from)
      rest = line; sub(/^[^:]*:/, "", rest)
      n = split(rest, to, " ")
      known[from] = 1
      for (i = 1; i <= n; i++) allowed[from SUBSEP to[i]] = 1
    }
  }
  index($0, "[LOG] [missileSystem] side=" side ":") == 1 { inBlock = 1; errBlock = 0; report++; next }
  index($0, "[ERROR] side=" side ": ") == 1 && $0 ~ errScopes { inBlock = 1; errBlock = 1; next }
  /^\[/ { inBlock = 0 }
  !inBlock || !/unit=/ { next }
  errBlock { errs[++ne] = $1 " " field($0, "unit") " " field($0, "action") " reason=" field($0, "reason"); next }
  {
    unit = field($0, "unit"); action = field($0, "action")
    tag = $1
    if (tag == "[ERROR]") { errs[++ne] = unit " " action " reason=" field($0, "reason") }
    if (tag == "[WARN]") { warns[action " reason=" field($0, "reason")]++ }
    if (!(unit in last)) order[++nu] = unit
    isStep = tag == "[OK]" || action ~ /^(missile_reload_cancelled|ammo_transload_cancelled)$/
    if (isStep) {
      prev = last[unit]
      if (prev != "" && (prev in known) && !((prev SUBSEP action) in allowed)) flowErr[++nf] = unit ": " prev " -> " action " (#" report ")"
      last[unit] = action
    }
    count[unit SUBSEP action]++
    if (action ~ /^(reload_started|missile_reload_finished|missile_reload_cancelled|transload_started|ammo_transload_finished|ammo_transload_cancelled)$/) cycle[action]++
  }
  END {
    bad = 0
    for (i = 1; i <= ne; i++) { print "FAIL error: " errs[i]; bad = 1 }
    for (i = 1; i <= nf; i++) { print "FAIL flow: " flowErr[i]; bad = 1 }
    for (k in count) {
      split(k, p, SUBSEP)
      if (p[2] ~ /^(move_|unload_from_hide_area)/ && count[k] >= loop) {
        print "FAIL loop: " p[1] " " p[2] " x" count[k]; bad = 1
      }
    }
    for (i = 1; i <= nu; i++) {
      u = order[i]
      if (last[u] == "reload_started" || last[u] == "transload_started") print "OPEN " u " last=" last[u] " (still running when the log ended?)"
    }
    for (w in warns) print "WARN " w " x" warns[w]
    printf "STAT reload|started=%d finished=%d cancelled=%d\n", cycle["reload_started"], cycle["missile_reload_finished"], cycle["missile_reload_cancelled"]
    printf "STAT transload|started=%d finished=%d cancelled=%d\n", cycle["transload_started"], cycle["ammo_transload_finished"], cycle["ammo_transload_cancelled"]
    printf "STAT units|count=%d\n", nu
    exit bad
  }
' "$run" || fail=1

destroyed=$(grep -c "action=supply_asset_destroyed" "$run")
echo "STAT supply|assetsDestroyed=$destroyed"
[ "$fail" = 0 ] && echo "PASS" || echo "FAIL"
exit "$fail"
