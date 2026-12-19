#!/bin/bash
# Check the commsJamming log of the latest CMO run against the jamming rules.
# Usage: comms-check.sh
# Output: a rendered report (see render.awk); RAW=1 prints the line protocol it reads.
# Exit: 0 PASS, 1 FAIL, 2 no run marker or a build whose log lacks time=/guid=, 3 no commsJamming report in the run.
# Each "[commsJamming] ... Handle comms jamming" report is one tick. Ticks with nothing to report print nothing,
# so the tick number comes from time= divided by the shortest gap between reports.
# FAIL: a Lua script execution error, an [ERROR] commsJamming row, a result other than jammed/resisted/skipped,
#       attempts= not matching the rows, a jammer trying more than limit targets or not nearest first,
#       a target jammed twice in one tick, a target not skipped while its spell must still run
#       (within recoveryTime.min ticks of its jam), or a spell outliving recoveryTime.max + 1 ticks.
# WARN: a target skipped before any jam in this run (a spell carried in from a loaded save).
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
. "$scripts_dir/lib/render.sh"
echo "TITLE commsJamming"
cfg="$scripts_dir/../../../../src/core/config.lua"
limit=$(grep -E '^config\.red\.commsJamming\.limit *=' "$cfg" | grep -oE '[0-9]+' | head -1)
recovery=$(grep -E '^config\.red\.commsJamming\.recoveryTime *=' "$cfg" | grep -oE '[0-9]+' | tr '\n' ' ')
recMin=${recovery%% *}
recMax=$(echo "$recovery" | awk '{print $2}')
[ -n "$limit" ] && [ -n "$recMin" ] && [ -n "$recMax" ] || { echo "cannot read limit/recoveryTime from $cfg" >&2; exit 1; }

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

awk -v limit="$limit" -v recMin="$recMin" -v recMax="$recMax" '
  function field(line, key,   m) {
    if (match(line, "[ \t]" key "=\"[^\"]*\"")) { m = substr(line, RSTART + length(key) + 3, RLENGTH - length(key) - 4); return m }
    if (match(line, "[ \t]" key "=[^ \r]+")) return substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 2)
    return ""
  }
  function fail(msg) { print "FAIL " msg; bad = 1 }
  {
    sub(/\r$/, "")
    if (index($0, "[LOG] [commsJamming] commsJamming: Handle comms jamming") == 1) {
      nb++; inBlock = 1
      blockTime[nb] = field($0, "time"); blockAttempts[nb] = field($0, "attempts") + 0
      next
    }
    if (index($0, "[ERROR] commsJamming:") == 1) { inBlock = 0; fail("error report: " $0); next }
    if ($0 ~ /^\[/) { inBlock = 0; next }
    if (!inBlock || $0 !~ /result=/) next
    nr++
    rowBlock[nr] = nb; rowResult[nr] = field($0, "result"); rowGuid[nr] = field($0, "guid")
    rowTarget[nr] = field($0, "target"); rowJammer[nr] = field($0, "jammer"); rowDist[nr] = field($0, "distanceNm") + 0
    rowCount[nb]++
  }
  END {
    if (nb == 0) { print "NO DATA: no [commsJamming] report in this run"; exit 3 }
    if (blockTime[1] == "" || (nr > 0 && rowGuid[1] == "")) { print "log has no time=/guid= field: the build predates them; rebuild and play again"; exit 2 }

    period = 0
    for (b = 2; b <= nb; b++) {
      d = blockTime[b] - blockTime[b - 1]
      if (d > 0 && (period == 0 || d < period)) period = d
    }
    if (period == 0) period = 1
    for (b = 1; b <= nb; b++) {
      tick[b] = int((blockTime[b] - blockTime[1]) / period + 0.5)
      if (rowCount[b] + 0 != blockAttempts[b]) fail("tick " tick[b] ": attempts=" blockAttempts[b] " but " rowCount[b] + 0 " rows")
    }

    for (r = 1; r <= nr; r++) {
      b = rowBlock[r]; t = tick[b]; g = rowGuid[r]; res = rowResult[r]
      where = "tick " t " " rowTarget[r] " (" g ")"
      if (b != lastBlock) { delete jammedNow; delete perJammer; delete lastDist; lastBlock = b }
      key = rowJammer[r]
      if (++perJammer[key] > limit) fail("tick " t " jammer " key " tried more than limit=" limit)
      if ((key in lastDist) && rowDist[r] < lastDist[key]) fail("tick " t " jammer " key " not nearest first")
      lastDist[key] = rowDist[r]
      result[res]++

      since = (g in jamTick) ? t - jamTick[g] : -1
      if (res == "jammed") {
        if (g in jammedNow) fail(where ": jammed twice in one tick")
        else if (since >= 0 && since <= recMin) fail(where ": jammed again " since " ticks after its last jam (min " recMin + 1 ")")
        jamTick[g] = t; jammedNow[g] = 1; jams[g]++
      } else if (res == "resisted") {
        if (g in jammedNow) fail(where ": resisted after being jammed this tick")
        else if (since >= 0 && since <= recMin) fail(where ": resisted " since " ticks into a spell that lasts at least " recMin + 1)
      } else if (res == "skipped") {
        if (since < 0) { warn[g] = where; continue }
        if (since > recMax) fail(where ": still jammed " since " ticks after its jam (max " recMax ")")
        if (since + 1 > longest) longest = since + 1
      } else fail(where ": unknown result=" res)
    }

    for (g in warn) print "WARN skipped before any jam in this run: " warn[g]
    targets = 0; for (g in jams) targets++
    printf "STAT ticks|count=%d secondsPerTick=%d\n", tick[nb] + 1, period
    printf "STAT results|attempts=%d jammed=%d resisted=%d skipped=%d\n", nr, result["jammed"], result["resisted"], result["skipped"]
    printf "STAT spells|targetsJammed=%d longestSeenTicks=%d allowedTicks=%d-%d\n", targets, longest, recMin + 1, recMax + 1
    exit bad
  }
' "$run"
rc=$?
[ $rc -ge 2 ] && exit $rc
[ $rc -ne 0 ] && fail=1

rtb=$(grep -c "action=rtb" "$run")
echo "STAT aircraft|rtbByJamming=$rtb"
[ $fail -eq 0 ] && echo PASS || echo FAIL
exit $fail
