#!/bin/bash
# Check the SIGINT log of the latest CMO run against the collection rules.
# Usage: sigint-check.sh
# Needs config.logging [constants.TAGS.SIGINT] verbose = true in the build, or only the [ERROR] half is logged.
# Output: a rendered report (see render.awk); RAW=1 prints the line protocol it reads.
# Exit: 0 PASS, 1 FAIL, 2 no run marker, 3 no [sigint] report in the run (verbose off, or SIGINT never ran).
# One pass is "[LOG] [sigint] side=X: Collect SIGINT ..." plus, right after it, the "[ERROR] side=X: Collect SIGINT ..."
# block with the same totals; FAIL rows (unit_not_found) go to that error block.
# FAIL: a Lua script execution error, a sigint error row other than unit_not_found, an unknown result or SKIP reason,
#       units=/processed=/detections= not matching the rows, a unit listed twice in one pass,
#       a C2 node not always emitting (or a launcher claiming to), and autodetectable state breaks:
#       a hit while autodetectable that is not auto_enabled, a miss while autodetectable that is not decayed,
#       decayed while not autodetectable.
# WARN: unit_not_found rows (a launcher or C2 node the engine no longer has), and decayed/auto_enabled on a unit
#       seen for the first time in this run (state carried in from a loaded save).
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
. "$scripts_dir/lib/render.sh"
echo "TITLE sigint"
cfg="$scripts_dir/../../../../src/core/config.lua"
maxCount=$(grep -E '^config\.red\.sigint\.maxCount *=' "$cfg" | grep -oE '[0-9]+' | head -1)
[ -n "$maxCount" ] || { echo "cannot read config.red.sigint.maxCount from $cfg" >&2; exit 1; }
# C2 node names: blue ROCC/TAAOC descriptors in config.blue.iads, red facilities from addC2Facilities ("Suspected C2 Facility#...")
c2Pattern='^(ROCC|TAAOC)/|C2 Facility'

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

awk -v maxCount="$maxCount" -v c2Pattern="$c2Pattern" '
  function field(line, key,   m) {
    if (match(line, "[ \t]" key "=\"[^\"]*\"")) { m = substr(line, RSTART + length(key) + 3, RLENGTH - length(key) - 4); return m }
    if (match(line, "[ \t]" key "=[^ \r]+")) return substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 2)
    return ""
  }
  function fail(msg) { failures[++nf] = "FAIL " msg; bad = 1 }
  function closePass(   r) {
    if (!np) return
    if (rows[np] + 0 != units[np]) fail(passName[np] ": units=" units[np] " but " rows[np] + 0 " rows")
    if (proc[np] + 0 != processed[np]) fail(passName[np] ": processed=" processed[np] " but " proc[np] + 0 " processed rows")
    if (hits[np] + 0 != detections[np]) fail(passName[np] ": detections=" detections[np] " but " hits[np] + 0 " hit rows")
  }
  function header(line, side, totals) {
    np++; passSide[np] = side; passTotals[np] = totals
    passCount[side]++; passName[np] = side " pass " passCount[side]
    units[np] = field(line, "units") + 0; processed[np] = field(line, "processed") + 0; detections[np] = field(line, "detections") + 0
    delete seen
  }
  {
    sub(/\r$/, "")
    if (match($0, /^\[LOG\] \[sigint\] side=[^:]+: Collect SIGINT/)) {
      closePass(); side = substr($0, 21, index($0, ":") - 21); totals = substr($0, index($0, ": ") + 2)
      sub(/ \|.*/, "", totals); infoSeen++
      header($0, side, totals); inBlock = 1; lastWasInfo = 1; next
    }
    if (match($0, /^\[ERROR\] side=[^:]+: Collect SIGINT/)) {
      side = substr($0, 14, index($0, ":") - 14); totals = substr($0, index($0, ": ") + 2); sub(/ \|.*/, "", totals)
      errorSeen++
      if (!(lastWasInfo && passSide[np] == side && passTotals[np] == totals)) { closePass(); header($0, side, totals) }
      inBlock = 1; lastWasInfo = 0; next
    }
    if ($0 ~ /^\[/) { inBlock = 0; lastWasInfo = 0; next }
    if (!inBlock || $0 !~ /^  \[/) next
    tag = substr($0, 4, index($0, "]") - 4)
    u = field($0, "unit"); res = field($0, "result"); reason = field($0, "reason")
    rows[np]++
    key = passSide[np] "|" u
    if (u in seen) fail(passName[np] ": " u " listed twice")
    seen[u] = 1

    if (tag == "FAIL") {
      if (reason == "unit_not_found") { notFound[u]++; next }
      fail(passName[np] ": " $0); next
    }
    if (tag == "SKIP") {
      if (reason != "random_skip") fail(passName[np] ": " u " skipped for reason=" reason)
      skips++; next
    }
    proc[np]++
    isC2 = (u ~ c2Pattern)
    kindCount[isC2 ? "C2" : "mobile"]++
    if (res == "detected" || res == "auto_enabled") {
      hits[np]++; hitCount[isC2 ? "C2" : "mobile"]++
    } else if (res == "decayed" || res == "no_change") {
      if (isC2 && reason != "C2 (always emitting)") fail(passName[np] ": C2 node " u " not emitting, reason=" reason)
      if (!isC2 && reason == "C2 (always emitting)") fail(passName[np] ": " u " is not a C2 name but always emits")
    } else { fail(passName[np] ": " u " unknown result=" res); next }
    result[res]++

    where = passName[np] " " u
    st = (key in auto) ? auto[key] : "unknown"
    if (res == "auto_enabled") {
      if (st == "unknown") warn[key] = where ": auto_enabled on first sight"
      auto[key] = "on"
    } else if (res == "detected") {
      if (st == "on") fail(where ": hit while autodetectable logged detected, not auto_enabled")
      auto[key] = "off"
    } else if (res == "decayed") {
      if (st == "off") fail(where ": decayed while not autodetectable")
      if (st == "unknown") warn[key] = where ": decayed on first sight"
      auto[key] = "off"
    } else if (res == "no_change") {
      if (st == "on") fail(where ": missed while autodetectable but not decayed")
      if (st == "unknown") auto[key] = "off"
    }
  }
  END {
    closePass()
    if (infoSeen == 0) {
      print "NO DATA: no [LOG] [sigint] report in this run (error blocks: " errorSeen + 0 "); set [constants.TAGS.SIGINT] verbose = true, rebuild, play"
      exit 3
    }
    for (i = 1; i <= nf; i++) print failures[i]
    for (k in warn) print "WARN " warn[k]
    for (u in notFound) print "WARN unit_not_found " notFound[u] "x: " u
    printf "STAT passes|count=%d rows=%d skipped=%d maxCount=%d\n", np, proc_total(), skips, maxCount
    printf "STAT results|detected=%d auto_enabled=%d decayed=%d no_change=%d\n", result["detected"], result["auto_enabled"], result["decayed"], result["no_change"]
    printf "STAT hits|C2=%d/%d mobile=%d/%d\n", hitCount["C2"], kindCount["C2"], hitCount["mobile"], kindCount["mobile"]
    exit bad
  }
  function proc_total(   p, t) { for (p = 1; p <= np; p++) t += proc[p]; return t + 0 }
' "$run"
rc=$?
[ $rc -ge 2 ] && exit $rc
[ $rc -ne 0 ] && fail=1

[ $fail -eq 0 ] && echo PASS || echo FAIL
exit $fail
