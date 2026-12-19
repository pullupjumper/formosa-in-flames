#!/bin/bash
# Check the landingOps log of the latest CMO run against the amphibious assault flow rules.
# Usage: landing-check.sh [--full] [log-file]
# With a log-file the run marker, the session-log --errors check and the --full debug check are skipped (fixtures, saved logs).
# --full checks a whole run played with config.red.amphibOps.debug.enabled = false (no fast-forward):
#       FAIL if debug.enabled = true in src/core/config.lua, a zone of config.red.amphibOps.zones that never reached
#       COMPLETED, a zone with barge or RORO ships in config but no "Admin offloading" report, an OBSTACLE_CLEARING stay shorter than obstacle.clearSec.
#       WARN a WAITING_ASSAULT stay longer than periodSec plus one tick (the tick is the shortest heartbeat gap).
# Phase order comes from constants.AMPHIBIOUS_PHASE_ORDER in src/core/constants.lua.
# Output: a rendered report (see render.awk); RAW=1 prints the line protocol it reads.
# Exit: 0 PASS, 1 FAIL, 2 no run marker, or a build whose log lacks scope=phase lines and heartbeat time=,
#       3 no landingOps data in the run (or no phase transition yet).
# Needs the build that logs "scope=phase" transitions and "time=" on the landingOpsProcess heartbeat.
# FAIL: a Lua script execution error, an [ERROR] row from a landingOps report or scope, a phase line whose from is not
#       the zone's previous to, or whose to is not exactly the next phase, an unknown phase name,
#       a one-shot report twice for a zone ("Transfer", "Start mine clearing", "Pair assault boats",
#       the heliWave schedule line, "Start obstacle clearing"), launched assault boats not equal to paired boats
#       once the zone is past BOAT_ASSAULT (or more launched than paired at any time), a beach lane cleared twice
#       in a zone or cleared without a paired boat, a hovercraft guid launched twice, an ACV or hovercraft launch
#       before the zone reached ASSAULT_LANDING, an ACV or hovercraft beachLane that the zone did not clear,
#       a fireSupportGate HOLD or RESUME logged twice, a RESUME before its HOLD,
#       an admin offloading report before the zone reached WAITING_ADMIN_OFFLOADING.
#       Breachers and the land minefield: "Mark breachers" twice for a zone, a seat (beachLane, slot) marked twice,
#       a breacher launched for a seat never marked, twice for one seat, or before ASSAULT_LANDING,
#       an obstacle_cleared on a lane with neither a launched assault boat nor a launched breacher,
#       a mines_cleared on a lane with no launched breacher, mines_cleared before the
#       lane's obstacles were cleared or twice, any lane event after the lane was sealed, an open lane sealed,
#       an ACV, breacher or hovercraft routed into a lane after it was sealed, a "Cross land minefield" or
#       "March to airfield" row for a lane not open.
#       "Start obstacle clearing" and "Clear obstacles" are pre-split markers no current build writes; the fixtures still use them.
# WARN: a zone whose first phase line does not start at the first phase (state carried in from a loaded save),
#       a RESUME without a HOLD in this run, a launch in a zone whose phase this run never saw, breachers_short,
#       a heartbeat elapsedSec above 1.0 (prints the max), a "March to airfield" no_airfield_reference_points row.
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
. "$scripts_dir/lib/render.sh"
echo "TITLE landing"
full=0
[ "$1" = "--full" ] && { full=1; shift; }
cfg="$scripts_dir/../../../../src/core/constants.lua"
config="$scripts_dir/../../../../src/core/config.lua"
order=$(awk '/^constants\.AMPHIBIOUS_PHASE_ORDER *=/ {on = 1; next} on && /^}/ {exit}
  on && match($0, /AMPHIBIOUS_PHASES\.[A-Z_]+\] *= *[0-9]+/) {
    s = substr($0, RSTART, RLENGTH); sub(/AMPHIBIOUS_PHASES\./, "", s); gsub(/[\] =]+/, " ", s); print s }' "$cfg")
[ -n "$order" ] || { echo "cannot read constants.AMPHIBIOUS_PHASE_ORDER from $cfg" >&2; exit 1; }

zoneNames=$(awk '/^config\.red\.amphibOps\.zones *=/ {on = 1; next} on && /^}/ {exit}
  on && prev ~ /^  \{ *$/ && match($0, /name *= *"[^"]+"/) { s = substr($0, RSTART, RLENGTH); sub(/name *= *"/, "", s); sub(/"$/, "", s); print s }
  { prev = $0 }' "$config" | tr '\n' ' ')
offloadZones=$(awk '/^config\.red\.amphibOps\.zones *=/ {on = 1; next} on && /^}/ {exit}
  on && prev ~ /^  \{ *$/ && match($0, /name *= *"[^"]+"/) { z = substr($0, RSTART, RLENGTH); sub(/name *= *"/, "", z); sub(/"$/, "", z) }
  on && z != "" && match($0, /(barge|roro) *= *[0-9]+/) { v = substr($0, RSTART, RLENGTH); sub(/.*= */, "", v); if (v + 0 > 0) has[z] = 1 }
  { prev = $0 }
  END { for (z in has) printf "%s ", z }' "$config")
clearSec=$(awk '/^config\.red\.amphibOps\.obstacle *=/ {on = 1} on && /clearSec *=/ {sub(/.*clearSec *= */, ""); sub(/,.*/, ""); print; exit}' "$config")
periodSec=$(grep -E '^config\.red\.amphibOps\.periodSec *=' "$config" | sed -E 's/.*= *//')
debugOn=$(awk '/^config\.red\.amphibOps\.debug *=/ {on = 1} on && /enabled *=/ {print ($0 ~ /true/) ? 1 : 0; exit}' "$config")
if [ $full -eq 1 ]; then
  [ -n "$zoneNames" ] && [ -n "$clearSec" ] && [ -n "$periodSec" ] || { echo "cannot read zones/obstacle.clearSec/periodSec from $config" >&2; exit 1; }
  clearSec=$(awk "BEGIN { print $clearSec }"); periodSec=$(awk "BEGIN { print $periodSec }")
fi

run=$(mktemp)
trap 'rm -f "$run"' EXIT
fail=0
if [ -n "$1" ]; then
  [ -r "$1" ] || { echo "cannot read $1" >&2; exit 1; }
  cp "$1" "$run"
else
  bash "$scripts_dir/latest-session.sh" > "$run" || exit $?
  if [ $full -eq 1 ] && [ "$debugOn" = 1 ]; then
    echo "FAIL --full needs config.red.amphibOps.debug.enabled = false; this build fast-forwards phases"
    fail=1
  fi
  errors=$(bash "$scripts_dir/latest-session.sh" --errors)
  echo "INFO $(echo "$errors" | head -1)"
  if ! echo "$errors" | grep -q "no Lua script execution error"; then
    echo "FAIL lua error:"; echo "$errors" | tail -n +2
    fail=1
  fi
fi

awk -v order="$order" -v full="$full" -v zoneNames="$zoneNames" -v offloadZones="$offloadZones" -v clearSec="$clearSec" -v periodSec="$periodSec" '
  function field(line, key,   m) {
    if (match(line, "[ \t]" key "=\"[^\"]*\"")) { m = substr(line, RSTART + length(key) + 3, RLENGTH - length(key) - 4); return m }
    if (match(line, "[ \t]" key "=[^ \r]+")) return substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 2)
    return ""
  }
  function fail(msg) { failures[++nf] = "FAIL " msg; bad = 1 }
  function warn(msg) { warnings[++nw] = "WARN " msg }
  function oneShot(kind, z) {
    if (++shots[kind SUBSEP z] == 2) fail(kind " twice in zone " z)
    seenZone[z] = 1
  }
  function secs(t,   s) { s = t; gsub(/[-:]/, " ", s); return mktime(s, 1) }
  function reached(z, name) { return (z in phase) && ord[phase[z]] >= ord[name] }
  function needPhase(z, name, what) {
    if (!(z in phase)) { warn(what " in zone " z ": phase never seen in this run"); return }
    if (!reached(z, name)) fail(what " in zone " z " while phase is " phase[z] ", before " name)
  }
  BEGIN {
    n = split(order, parts, " ")
    for (i = 1; i + 1 <= n; i += 2) { ord[parts[i]] = parts[i + 1] + 0; byOrd[parts[i + 1] + 0] = parts[i] }
    first = byOrd[1]
  }
  {
    sub(/\r$/, "")
    if ($0 ~ /^\[ERROR\]/) {
      ctx = ""
      if ($0 ~ /(Transfer|Lay minefield|Start mine clearing|Pair assault boats|Launch assault boats|Move to launch stations|Launch ACV|Launch hovercraft|Start obstacle clearing|Clear obstacles|Move to holding areas|Admin offloading|Offload vehicles|launchWave|Mark breachers|Launch breachers|Breach lanes|Cross land minefield|March to airfield|Build obstacle cells)/ ||
          $0 ~ /scope=(landingOps|phase|heliWave|fireSupportGate)/ || $0 ~ /reason=(contacts_missing|ships_missing)/) {
        fail("landingOps error: " $0)
      }
      next
    }
    if ($0 ~ /^\[LOG\] \[[A-Za-z]+\] \[(OK|WARN|HOLD|RESUME|SKIP)\]/) {
      ctx = ""
      line = $0
      sc = field(line, "scope")
      if (sc == "phase") {
        z = field(line, "zone"); f = field(line, "from"); t = field(line, "to")
        phaseLines++; data = 1; seenZone[z] = 1; lastTime = field(line, "time")
        if (!(f in ord) || !(t in ord)) { fail("phase line with unknown phase: " line); next }
        if (z in phase) {
          if (f != phase[z]) fail("zone " z ": phase line from=" f " but previous to=" phase[z])
        } else if (f != first) {
          warn("zone " z ": first phase line starts at " f " (state from a loaded save)")
        }
        if (ord[t] != ord[f] + 1) fail("zone " z ": " f " -> " t " is not one step forward")
        now = secs(lastTime)
        if ((z in enteredAt) && now >= 0) stay[z SUBSEP f] = now - enteredAt[z]
        enteredAt[z] = now
        phase[z] = t; hops[z]++
      } else if (sc == "landingOpsProcess") {
        data = 1; beats++
        if (field(line, "time") != "") {
          timed++; bt = secs(field(line, "time"))
          if (prevBeat != "" && bt > prevBeat && (tick == 0 || bt - prevBeat < tick)) tick = bt - prevBeat
          prevBeat = bt
        }
        e = field(line, "elapsedSec") + 0
        if (e > maxElapsed) maxElapsed = e
      } else if (sc == "heliWave" && field(line, "zone") != "") {
        data = 1; oneShot("heliWave schedule", field(line, "zone"))
      } else if (sc == "fireSupportGate") {
        data = 1
        if (line ~ /\[HOLD\]/) { if (++holds == 2) fail("fireSupportGate HOLD twice") ; lastGate = "HOLD" }
        else if (line ~ /\[RESUME\]/) {
          if (++resumes == 2) fail("fireSupportGate RESUME twice")
          if (holds == 0) warn("fireSupportGate RESUME without HOLD in this run (state from a loaded save)")
          lastGate = "RESUME"
        }
      }
      next
    }
    if ($0 ~ /^\[LOG\] \[[A-Za-z]+\] /) {
      ctx = ""
      line = $0
      zone = ""
      if (match(line, /[ \]]zone=[^ :|]+/)) { zone = substr(line, RSTART + 6, RLENGTH - 6) }
      if (line ~ /\] zone=[^ :]+: Transfer \|/)               { ctx = "transfer"; oneShot("Transfer", zone) }
      else if (line ~ /: Start mine clearing \|/)             { ctx = "mine"; oneShot("Start mine clearing", zone) }
      else if (line ~ /: Pair assault boats \|/)              { ctx = "pair"; oneShot("Pair assault boats", zone) }
      else if (line ~ /: Launch assault boats \|/)            { ctx = "boats"; seenZone[zone] = 1 }
      else if (line ~ /: Start obstacle clearing \|/)         { ctx = "obstStart"; oneShot("Start obstacle clearing", zone) }
      else if (line ~ /: Clear obstacles \|/)                 { ctx = "clear"; seenZone[zone] = 1 }
      else if (line ~ /: Launch ACV \|/)                      { ctx = "acv"; seenZone[zone] = 1 }
      else if (line ~ /: Launch hovercraft \|/)               { ctx = "hover"; seenZone[zone] = 1 }
      else if (line ~ /: Mark breachers \|/)                  { ctx = "mark"; oneShot("Mark breachers", zone) }
      else if (line ~ /: Launch breachers \|/)                { ctx = "brLaunch"; seenZone[zone] = 1; needPhase(zone, "ASSAULT_LANDING", "breacher launch") }
      else if (line ~ /: Breach lanes \|/)                    { ctx = "breach"; seenZone[zone] = 1 }
      else if (line ~ /: Cross land minefield \|/)            { ctx = "cross"; seenZone[zone] = 1 }
      else if (line ~ /: March to airfield \|/)              { ctx = "march"; seenZone[zone] = 1 }
      else if (line ~ /\] zone=[^ :]+: Admin offloading \|/)  { ctx = "admin"; needPhase(zone, "WAITING_ADMIN_OFFLOADING", "admin offloading report"); adminReports[zone]++ }
      else if (line ~ /: (Lay minefield|Move to launch stations|Move to holding areas|Build obstacle cells) \|/) { seenZone[zone] = 1 }
      if (ctx != "" || line ~ /: (Lay minefield|Move to launch stations|Move to holding areas|Build obstacle cells|launchWave) \|/) data = 1
      if (ctx == "acv" || ctx == "hover") {
        if (zone == "") fail("launch report without zone: " line)
        else needPhase(zone, "ASSAULT_LANDING", ctx == "acv" ? "ACV launch" : "hovercraft launch")
      }
      curZone = zone
      next
    }
    if ($0 !~ /^  \[/ || ctx == "") { if ($0 !~ /^  /) ctx = ""; next }
    tag = substr($0, 4, index($0, "]") - 4)
    if (tag == "WARN" && ctx == "march") {
      if (field($0, "event") == "no_airfield_reference_points") warn("zone " curZone ": March to airfield has no airfield reference points")
      next
    }
    if (tag == "WARN" && (ctx == "mark" || ctx == "breach")) {
      b = field($0, "beachLane"); lk = curZone SUBSEP b
      if (field($0, "reason") == "breachers_short") warn("zone " curZone ": breachers_short " field($0, "breachers") "/" field($0, "wanted"))
      if (field($0, "event") == "sealed") {
        if (lk in sealedLane) fail("zone " curZone ": beach lane " b " sealed twice")
        else if (lk in openLane) fail("zone " curZone ": beach lane " b " sealed after it opened")
        sealedLane[lk] = 1; sealedCount[curZone]++
      }
      next
    }
    if (tag != "OK") next
    if (ctx == "mark" || ctx == "brLaunch" || ctx == "breach" || ctx == "cross" || ctx == "march") {
      b = field($0, "beachLane"); lk = curZone SUBSEP b; sk = lk SUBSEP field($0, "slot")
      if (ctx == "mark") {
        if (++seat[sk] == 2) fail("zone " curZone ": breacher seat " b " slot " field($0, "slot") " marked twice")
        seats[curZone]++
      } else if (ctx == "brLaunch") {
        if (!(sk in seat)) fail("zone " curZone ": breacher " field($0, "guid") " launched for unmarked seat " b " slot " field($0, "slot"))
        else if (++seatLaunched[sk] == 2) fail("zone " curZone ": breacher seat " b " slot " field($0, "slot") " launched twice")
        if (lk in sealedLane) fail("zone " curZone ": breacher " field($0, "guid") " routed into sealed lane " b)
        breacherLane[lk] = 1; breachers[curZone]++
      } else if (ctx == "breach") {
        ev = field($0, "event")
        if (lk in sealedLane) fail("zone " curZone ": beach lane " b " " ev " after it was sealed")
        if (ev == "obstacle_cleared" && !(lk in breacherLane) && !(lk in boatLane)) fail("zone " curZone ": beach lane " b " obstacle_cleared with no launched assault boat or breacher")
        if (ev == "mines_cleared" && !(lk in breacherLane)) fail("zone " curZone ": beach lane " b " mines_cleared with no launched breacher")
        if (ev == "obstacle_cleared") {
          if (++clearedLane[lk] == 2) fail("zone " curZone ": beach lane " b " cleared twice")
          clearedAny[curZone] = 1; cleared[curZone]++
        } else if (ev == "mines_cleared") {
          if (!(lk in clearedLane)) fail("zone " curZone ": beach lane " b " mines_cleared before its obstacles were cleared")
          if (++openLane[lk] == 2) fail("zone " curZone ": beach lane " b " mines_cleared twice")
          opened[curZone]++
        } else fail("zone " curZone ": unknown breach event " ev)
      } else if (ctx == "march") {
        if (!(lk in openLane)) fail("zone " curZone ": vehicles marched to the airfield on beach lane " b " that is not open")
        marched[curZone] += field($0, "vehicles")
      } else {
        if (!(lk in openLane)) fail("zone " curZone ": vehicles crossed the minefield on beach lane " b " that is not open")
        crossed[curZone] += field($0, "vehicles")
      }
      next
    }
    if (ctx == "pair") { b = field($0, "beachLane"); if (b != "") { paired[curZone]++; pairedLane[curZone SUBSEP b] = 1 } }
    else if (ctx == "boats") { launched[curZone]++; boatLane[curZone SUBSEP field($0, "beachLane")] = 1 }
    else if (ctx == "clear") {
      b = field($0, "beachLane")
      if (b != "") {
        if (++clearedLane[curZone SUBSEP b] == 2) fail("zone " curZone ": beach lane " b " cleared twice")
        if (!((curZone SUBSEP b) in pairedLane)) fail("zone " curZone ": beach lane " b " cleared without a paired boat")
        clearedAny[curZone] = 1; cleared[curZone]++
      }
    }
    else if (ctx == "acv" || ctx == "hover") {
      g = (ctx == "acv") ? field($0, "guid") : field($0, "hovercraft")
      if (ctx == "hover") {
        if (g != "" && ++hoverGuid[g] == 2) fail("hovercraft " g " launched twice")
        hovers[curZone]++
      } else acvs[curZone]++
      b = field($0, "beachLane")
      if (b != "" && ((curZone SUBSEP b) in sealedLane)) fail((ctx == "acv" ? "ACV " : "hovercraft ") g " in zone " curZone " routed into sealed lane " b)
      if (b != "" && !((curZone SUBSEP b) in clearedLane)) {
        if (clearedAny[curZone]) fail((ctx == "acv" ? "ACV " : "hovercraft ") g " in zone " curZone " took beach lane " b " that was not cleared")
        else warn("zone " curZone ": " ctx " " g " took beach lane " b " but this run never saw it cleared")
      }
    }
  }
  END {
    if (!data) {
      print "NO DATA: no landingOps report in this run (is src/scripts/red/landingCheck.lua running, and did the run reach the amphibious start time?)"
      exit 3
    }
    if (phaseLines == 0 && timed == 0) {
      print "OLD BUILD: landingOps logs found, but no scope=phase line and no time= on the landingOpsProcess heartbeat; rebuild and play again"
      exit 2
    }
    if (phaseLines == 0) {
      print "NO DATA: heartbeat has time= but no phase transition yet (" beats " ticks); play on until a zone leaves MOVING"
      exit 3
    }
    for (z in seenZone) if (!(z in phase) && (z in shots || z in launched)) warn("zone " z ": reports without any phase line")
    for (z in paired) {
      if (launched[z] > paired[z]) fail("zone " z ": launched " launched[z] " assault boats but paired " paired[z])
      else if (launched[z] + 0 < paired[z] && (z in phase) && ord[phase[z]] > ord["BOAT_ASSAULT"]) fail("zone " z ": launched " launched[z] + 0 " assault boats but paired " paired[z] " (phase " phase[z] ")")
    }
    for (z in launched) if (!(z in paired)) fail("zone " z ": launched " launched[z] " assault boats with no Pair assault boats report")
    if (full) {
      nz = split(zoneNames, names, " ")
      for (i = 1; i <= nz; i++) {
        z = names[i]
        if (!(z in phase)) fail("--full: zone " z " has no phase line")
        else if (phase[z] != "COMPLETED") fail("--full: zone " z " ended at " phase[z] ", not COMPLETED")
        if ((" " offloadZones) ~ (" " z " ") && !adminReports[z]) fail("--full: zone " z " has no Admin offloading report")
        if ((z SUBSEP "OBSTACLE_CLEARING") in stay && stay[z SUBSEP "OBSTACLE_CLEARING"] < clearSec)
          fail("--full: zone " z " left OBSTACLE_CLEARING after " stay[z SUBSEP "OBSTACLE_CLEARING"] "s, before clearSec=" clearSec)
        limit = periodSec + (tick ? tick : 300)
        if ((z SUBSEP "WAITING_ASSAULT") in stay && stay[z SUBSEP "WAITING_ASSAULT"] > limit)
          warn("--full: zone " z " waited " stay[z SUBSEP "WAITING_ASSAULT"] "s in WAITING_ASSAULT, over periodSec+tick=" limit)
      }
    }
    if (maxElapsed > 1.0) warn(sprintf("heartbeat elapsedSec max %.4f > 1.0", maxElapsed))
    for (i = 1; i <= nf; i++) print failures[i]
    for (i = 1; i <= nw; i++) print warnings[i]
    for (z in phase) printf "ROW zones|zone=%s phase=%s hops=%d paired=%d launched=%d cleared=%d acv=%d hovercraft=%d seats=%d breachers=%d opened=%d sealed=%d crossed=%d marched=%d\n",
      z, phase[z], hops[z], paired[z] + 0, launched[z] + 0, cleared[z] + 0, acvs[z] + 0, hovers[z] + 0, seats[z] + 0, breachers[z] + 0, opened[z] + 0, sealedCount[z] + 0, crossed[z] + 0, marched[z] + 0
    printf "STAT run|phaseLines=%d heartbeats=%d maxElapsedSec=%.4f lastTime=\"%s\" gate=%s\n", phaseLines, beats, maxElapsed, lastTime, (lastGate == "" ? "none" : lastGate)
    exit bad
  }
' "$run"
rc=$?
[ $rc -ge 2 ] && exit $rc
[ $rc -ne 0 ] && fail=1

[ $fail -eq 0 ] && echo PASS || echo FAIL
exit $fail
