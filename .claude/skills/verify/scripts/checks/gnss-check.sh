#!/bin/bash
# Check the gnssJamming log of the latest CMO run against the deploy and jamming rules.
# Usage: gnss-check.sh
# Needs config.logging [constants.TAGS.GNSS_JAMMING] verbose = true in the build, or only the [ERROR] half is logged.
# Output: a rendered report (see render.awk); RAW=1 prints the line protocol it reads.
# Exit: 0 PASS, 1 FAIL, 2 no run marker or a build older than GnssJamming.replaceJammers, 3 no gnssJamming line in the run.
# A deploy (config "addGnssJammers" action or control panel) is a "Remove GNSS jammers" report for the jammers that
# had a zone, then an "Add GNSS jammers created=N" report; FAIL rows of either go to an "[ERROR] side=X: ..." block.
# A weapon entering a jamming zone logs one "[gnssJamming] [TAG] side=X weapon=... result=R" line.
# FAIL: a Lua script execution error, a no_weapon/no_course error, a jammer add that failed, created= not matching
#       the OK rows, a jammer added twice in one deploy, a removed jammer not re-added by the same deploy,
#       a jam result other than jammed/resisted/not_guided, or a tag that does not match the result
#       (jammed is OK, resisted and not_guided are SKIP).
# WARN: jam lines for a side that deployed no jammer in this run (jammers carried in from a loaded save),
#       and a weapon jammed more than once (it crossed overlapping zones).
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
. "$scripts_dir/lib/render.sh"
echo "TITLE gnssJamming"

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

awk '
  function field(line, key,   m) {
    if (match(line, "[ \t]" key "=\"[^\"]*\"")) { m = substr(line, RSTART + length(key) + 3, RLENGTH - length(key) - 4); return m }
    if (match(line, "[ \t]" key "=[^ \r]+")) return substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 2)
    return ""
  }
  function fail(msg) { print "FAIL " msg; bad = 1 }
  function sideOf(line) { s = substr(line, index(line, "side=") + 5); return substr(s, 1, index(s, ":") - 1) }
  function closeAdd() {
    if (!inAdd) return
    if (addOk != addCreated) fail(addName ": created=" addCreated " but " addOk " OK rows")
    for (j in pendingRemove) fail(addName ": " j " was removed but not re-added")
    delete pendingRemove
    inAdd = 0
  }
  {
    sub(/\r$/, "")
    if ($0 ~ /^\[LOG\] \[gnssJamming\] .*result=created/) { stale = 1; next }

    if ($0 ~ /^\[LOG\] \[gnssJamming\] side=[^:]+: Remove GNSS jammers/) {
      closeAdd(); block = "remove"; blockSide = sideOf($0); next
    }
    if ($0 ~ /^\[LOG\] \[gnssJamming\] side=[^:]+: Add GNSS jammers/) {
      closeAdd(); block = "add"; blockSide = sideOf($0)
      deploys[blockSide]++; deployCount++
      addName = blockSide " deploy " deploys[blockSide]
      inAdd = 1; addOk = 0; addCreated = field($0, "created") + 0
      delete addedNow
      next
    }
    if ($0 ~ /^\[ERROR\] side=[^:]+: (Add|Remove) GNSS jammers/) {
      if ($0 ~ /: Add / && !inAdd) {
        closeAdd(); blockSide = sideOf($0); deploys[blockSide]++; deployCount++
        addName = blockSide " deploy " deploys[blockSide]
        inAdd = 1; addOk = 0; addCreated = field($0, "created") + 0
        delete addedNow
      }
      block = "error"; next
    }
    if (block != "" && $0 ~ /^  \[/) {
      j = field($0, "jammer")
      if (block == "error") { fail(addName ": " $0); next }
      if (block == "remove") { pendingRemove[j] = 1; removed++; next }
      if (j in addedNow) fail(addName ": " j " added twice")
      addedNow[j] = 1; addOk++; created++; delete pendingRemove[j]
      next
    }
    if ($0 ~ /^\[/) block = ""

    if ($0 ~ /^\[ERROR\] \[(FAIL|ERROR)\] module=gnssJamming/) { closeAdd(); fail("jam error: " $0); seen = 1; next }

    if (match($0, /^\[LOG\] \[gnssJamming\] \[[A-Z]+\]/)) {
      closeAdd(); seen = 1
      tag = $0; sub(/^\[LOG\] \[gnssJamming\] \[/, "", tag); sub(/\].*/, "", tag)
      res = field($0, "result")
      if (res == "removed") { destroyed++; next }
      side = field($0, "side"); weapon = field($0, "weapon")
      want = (res == "jammed") ? "OK" : (res == "resisted" || res == "not_guided") ? "SKIP" : ""
      if (want == "") fail("unknown result=" res ": " $0)
      else if (tag != want) fail("result=" res " tagged [" tag "], want [" want "]: " $0)
      if (weapon == "") fail("jam line without weapon=: " $0)
      count[res]++; jamSides[side] = 1
      if (res == "jammed" && ++jamsOf[weapon] == 2) warnTwice[weapon] = 1
      next
    }
  }
  END {
    closeAdd()
    if (stale) { print "log has result=created rows: the build predates GnssJamming.replaceJammers; rebuild and play again"; exit 2 }
    if (!seen && deployCount == 0) { print "NO DATA: no [gnssJamming] line in this run (verbose off, or no jammer deployed and no weapon entered a zone)"; exit 3 }
    for (s in jamSides) if (!(s in deploys)) print "WARN side " s " checked weapons but deployed no jammer in this run (from a loaded save)"
    for (w in warnTwice) print "WARN jammed more than once: " w " (" jamsOf[w] " times)"
    guided = count["jammed"] + count["resisted"]
    rate = guided ? sprintf("%d%%", 100 * count["jammed"] / guided) : "n/a"
    printf "STAT deploys|count=%d jammersCreated=%d jammersRemoved=%d zonesRemovedByDestruction=%d\n", deployCount, created, removed, destroyed
    printf "STAT weapons|jammed=%d resisted=%d not_guided=%d jamRateOfGuided=%s\n", count["jammed"], count["resisted"], count["not_guided"], rate
    exit bad
  }
' "$run"
rc=$?
[ $rc -ge 2 ] && exit $rc
[ $rc -ne 0 ] && fail=1

[ $fail -eq 0 ] && echo PASS || echo FAIL
exit $fail
