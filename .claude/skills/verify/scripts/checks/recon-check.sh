#!/bin/bash
# Check the strikePlanner recon and targetTracking log of the latest CMO run against the lifecycle rules.
# Usage: recon-check.sh [--full] [log-file]
# With a log-file the run marker, the session-log --errors check and the --full debug check are skipped (fixtures, saved logs).
# --full checks a run played with config.red.recon.debug.enabled = false (no transit/endTime shortcuts):
#       FAIL if debug.enabled = true in src/core/config.lua, or any UAV completes or updates tracking before its endTime.
# Needs config.logging [constants.TAGS.RECON] verbose = true in the build, or only [ERROR] lines are logged.
# Output: a rendered report (see render.awk); RAW=1 prints the line protocol it reads.
# Exit: 0 PASS, 1 FAIL, 2 no run marker or a build whose reconQueue header lacks time=,
#       3 no [recon] data in the run.
# FAIL: a Lua script execution error, a reconQueue total= mismatch, an unknown entryType/tag/action/reason,
#       a launch_failed or launchWZ8 abort_launch or targetTracking error (uav_not_in_recon_queue),
#       speed_not_configured or tracking_failed without missionStatus=completed,
#       a passive (satellite/SIGINT) entry completing twice or before endTime, or still waiting at/after endTime,
#       a UAV launched while already active or after destruction, a carrier handing off twice or from a settled/destroyed state,
#       a carrier still processed in reconQueue after WZ-8 handoff, a destroyed or settled UAV still flying/completing,
#       complete_mission while actively tracking a target, update_tracking for a different target than assigned,
#       assign_tracking to a target already tracked by an active UAV, to a UAV already tracking another target,
#       or to a destroyed/handed-off UAV, no_available_uav logged for a target already actively tracked,
#       destroyed result/reason/tag mismatch or wrong side of endTime,
#       dynamicOperationScheduling firing more times in a tick than entries settled for the first time with success,
#       frontlineRedirect activating twice.
# WARN: destroyed_before_end_time (combat attrition), tracking_target_lost (contact lost; mission still completes),
#       a UAV or carrier or update_tracking seen without a prior launch/assign in this run (state carried in from a loaded save).
dir=$(cd "$(dirname "$0")" && pwd)
scripts_dir=$(cd "$dir/.." && pwd)
. "$scripts_dir/lib/render.sh"
echo "TITLE recon"
full=0
[ "$1" = "--full" ] && { full=1; shift; }
config="$scripts_dir/../../../../src/core/config.lua"
debugOn=$(awk '/^config\.red\.recon\.debug *=/ {on = 1} on && /enabled *=/ {print ($0 ~ /true/) ? 1 : 0; exit}' "$config")

run=$(mktemp)
trap 'rm -f "$run"' EXIT
fail=0
if [ -n "$1" ]; then
  [ -r "$1" ] || { echo "cannot read $1" >&2; exit 1; }
  cp "$1" "$run"
else
  bash "$scripts_dir/latest-session.sh" > "$run" || exit $?
  if [ $full -eq 1 ] && [ "$debugOn" = 1 ]; then
    echo "FAIL --full needs config.red.recon.debug.enabled = false; this build skips transit and endTime"
    fail=1
  fi
  errors=$(bash "$scripts_dir/latest-session.sh" --errors)
  echo "INFO $(echo "$errors" | head -1)"
  if ! echo "$errors" | grep -q "no Lua script execution error"; then
    echo "FAIL lua error:"; echo "$errors" | tail -n +2
    fail=1
  fi
fi

awk -v full="$full" '
  function field(line, key,   m) {
    if (match(line, "[ \t]" key "=\"[^\"]*\"")) { m = substr(line, RSTART + length(key) + 3, RLENGTH - length(key) - 4); return m }
    if (match(line, "[ \t]" key "=[^ \r]+")) return substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 2)
    return ""
  }
  function fail(msg) { failures[++nf] = "FAIL " msg; bad = 1 }
  function warn(msg) { warnings[++nw] = "WARN " msg }
  function secs(t,   s) { if (t == "") return -1; s = t; gsub(/[-:]/, " ", s); return mktime(s, 1) }
  function closeBlock() {
    if (blockKind == "") return
    if (blockRows != blockTotal) fail("tick " ticks " (" blockKind "): total=" blockTotal " but " blockRows " rows")
    blockKind = ""
  }
  function newEntry(g, u, et) {
    nu++
    uavGuid[nu] = g
    uavUnit[nu] = (u != "" ? u : g)
    uavState[nu] = "AIRBORNE"
    uavEndTime[nu] = et
    uavHandoff[nu] = "no"
    uavHasScheduled[nu] = 0
    uavTarget[nu] = ""
    uavAssigned[nu] = 0
    uavUpdates[nu] = 0
    uavLost[nu] = 0
    guidToId[g] = nu
    return nu
  }
  function releaseTarget(id,   t) {
    t = uavTarget[id]
    if (t != "" && targetOwner[t] == id) delete targetOwner[t]
    uavTarget[id] = ""
  }
  function ensureActiveEntry(g, u, what,   id) {
    if (g == "") { fail("tick " ticks ": " what " row missing guid="); return 0 }
    if (g in handedOff) { fail("tick " ticks ": carrier " g " still processed (" what ") after WZ-8 handoff"); return 0 }
    if (!(g in guidToId)) {
      warn(what " for UAV " (u != "" ? u : g) " (" g ") never seen launching in this run (state from a loaded save)")
      return newEntry(g, u, "")
    }
    id = guidToId[g]
    if (u != "") uavUnit[id] = u
    if (uavState[id] == "DESTROYED") { fail("tick " ticks ": destroyed UAV " uavUnit[id] " (" g ") logged " what); return 0 }
    if (uavState[id] == "SETTLED") { fail("tick " ticks ": settled UAV " uavUnit[id] " (" g ") logged " what " without assign_tracking"); return 0 }
    return id
  }
  {
    sub(/\r$/, "")

    if ($0 ~ /^\[LOG\] \[recon\] reconQueue: Process queue/) {
      closeBlock()
      data = 1; infoSeen++; blockKind = "info"; blockRows = 0
      blockTotal = field($0, "total") + 0
      t = field($0, "time")
      if (t != "") {
        timed++; tickTime = t
        if (firstTime == "") firstTime = t
        lastTime = t
      }
      ticks++; tickNewlySettled = 0; tickScheduleCalls = 0
      lastQueueInfoTime = t; lastWasQueueInfo = 1
      next
    }
    if ($0 ~ /^\[ERROR\] reconQueue: Process queue/) {
      closeBlock()
      data = 1; errorSeen++; blockKind = "error"; blockRows = 0
      blockTotal = field($0, "total") + 0
      t = field($0, "time")
      if (t != "") {
        timed++; tickTime = t
        if (firstTime == "") firstTime = t
        lastTime = t
      }
      if (!(lastWasQueueInfo && t == lastQueueInfoTime)) {
        ticks++; tickNewlySettled = 0; tickScheduleCalls = 0
      }
      lastWasQueueInfo = 0
      next
    }

    if ($0 ~ /^\[/) {
      closeBlock()
      lastWasQueueInfo = 0

      if ($0 ~ /^\[LOG\] \[dynamicOperations\] dynamicOperationScheduling: Schedule dynamic operations/) {
        if (ticks > 0) {
          tickScheduleCalls++
          if (tickScheduleCalls > tickNewlySettled) {
            fail("tick " ticks ": dynamicOperationScheduling fired " tickScheduleCalls "x but only " tickNewlySettled " recon entries newly settled (endTime=" field($0, "endTime") ")")
          }
        }
        next
      }

      if ($0 ~ /^\[LOG\] \[recon\] \[OK\].*scope=launchWZ8/) {
        data = 1; infoSeen++
        g = field($0, "guid"); cg = field($0, "carrierGuid"); u = field($0, "unit"); act = field($0, "action")
        if (act != "launch_wz8") { fail("launchWZ8 OK line has unexpected action=" act ": " $0); next }
        if (g == "" || cg == "") { fail("launchWZ8 OK line missing guid or carrierGuid: " $0); next }
        if (cg in handedOff) { fail("carrier " cg " handed off to WZ-8 twice"); next }
        if (g in guidToId) { fail("WZ-8 " g " launched twice"); next }
        if (cg in guidToId) {
          id = guidToId[cg]
          if (uavState[id] == "SETTLED" || uavState[id] == "DESTROYED") {
            fail("launchWZ8 handoff from " uavState[id] " carrier " cg)
            next
          }
          uavGuid[id] = g
          uavUnit[id] = (u != "" ? u : "WZ-8")
          uavHandoff[id] = "yes"
          guidToId[g] = id
        } else {
          warn("launchWZ8 handoff from carrier " cg " never seen launching in this run (state from a loaded save)")
          id = newEntry(g, (u != "" ? u : "WZ-8"), "")
          uavHandoff[id] = "yes"
        }
        handedOff[cg] = 1
        wz8Handoffs++
        next
      }

      if ($0 ~ /^\[ERROR\] \[FAIL\].*module=recon.*scope=launchWZ8/) {
        data = 1; errorSeen++
        fail("launchWZ8 error: " $0)
        next
      }

      if ($0 ~ /^\[LOG\] \[recon\] \[OK\].*scope=targetTracking/) {
        data = 1; infoSeen++
        g = field($0, "guid"); u = field($0, "unit"); tgt = field($0, "target"); act = field($0, "action")
        if (act != "assign_tracking") { fail("targetTracking OK line has unexpected action=" act ": " $0); next }
        if (g == "" || tgt == "") { fail("assign_tracking missing guid or target: " $0); next }
        if (g in handedOff) { fail("assign_tracking to carrier " g " already handed off to WZ-8"); next }
        if (tgt in targetOwner) {
          oid = targetOwner[tgt]
          fail("target " tgt " assigned to " (u != "" ? u : g) " (" g ") while already tracked by " uavUnit[oid] " (" uavGuid[oid] ")")
          next
        }
        if (g in guidToId) {
          id = guidToId[g]
          if (uavState[id] == "DESTROYED") { fail("assign_tracking to destroyed UAV " uavUnit[id] " (" g ")"); next }
          if (uavState[id] == "TRACKING" && uavTarget[id] != "") {
            fail("UAV " uavUnit[id] " (" g ") already tracking " uavTarget[id] ", reassigned to " tgt)
            next
          }
          if (u != "") uavUnit[id] = u
        } else {
          warn("assign_tracking to UAV " (u != "" ? u : g) " (" g ") never seen launching in this run (state from a loaded save)")
          id = newEntry(g, u, "")
        }
        uavState[id] = "TRACKING"
        uavTarget[id] = tgt
        uavAssigned[id]++
        targetOwner[tgt] = id
        trackingAssigned++
        next
      }

      if ($0 ~ /^\[LOG\] \[recon\] \[SKIP\].*scope=targetTracking/) {
        data = 1; infoSeen++
        tgt = field($0, "target"); reason = field($0, "reason")
        if (reason != "no_available_uav") { fail("targetTracking SKIP has unknown reason=" reason ": " $0); next }
        if (tgt in targetOwner) {
          oid = targetOwner[tgt]
          fail("no_available_uav logged for target " tgt " already tracked by " uavUnit[oid] " (" uavGuid[oid] ")")
          next
        }
        trackingSkipped++
        next
      }

      if ($0 ~ /^\[ERROR\] \[FAIL\].*module=recon.*scope=targetTracking/) {
        data = 1; errorSeen++
        fail("targetTracking error: " $0)
        next
      }

      if ($0 ~ /^\[LOG\] \[recon\] \[RESUME\].*scope=frontlineRedirect/) {
        data = 1; infoSeen++
        if (++frontlineRedirectCount == 2) fail("frontlineRedirect activated twice")
        next
      }

      if ($0 ~ /^\[ERROR\].*module=recon/) {
        data = 1; errorSeen++
        fail("recon error: " $0)
        next
      }

      next
    }

    if (blockKind == "" || $0 !~ /^  \[/) next
    blockRows++
    tag = substr($0, 4, index($0, "]") - 4)
    et = field($0, "entryType")
    if (et != "UAV" && et != "satellite" && et != "SIGINT") {
      fail("tick " ticks ": unknown entryType=" et ": " $0)
      next
    }

    nowSec = secs(tickTime)

    if (et == "satellite" || et == "SIGINT") {
      endT = field($0, "endTime"); pk = et SUBSEP endT; endSec = secs(endT)
      st = field($0, "state"); act = field($0, "action")
      if (tag == "SKIP" && st == "waiting_end_time") {
        if (pk in passiveDone) fail("tick " ticks ": " et " (" endT ") still waiting after completion")
        else if (nowSec >= 0 && endSec >= 0 && nowSec >= endSec) fail("tick " ticks ": " et " (" endT ") still waiting at/after endTime (" tickTime ")")
      } else if (tag == "OK" && act == "complete_mission") {
        if (++passiveDone[pk] == 2) fail("tick " ticks ": " et " (" endT ") completed twice")
        if (nowSec >= 0 && endSec >= 0 && nowSec < endSec) fail("tick " ticks ": " et " (" endT ") completed before endTime (" tickTime ")")
        passiveCompleted++
        tickNewlySettled++
      } else {
        fail("tick " ticks ": unexpected passive row: " $0)
      }
      next
    }

    # UAV rows
    st = field($0, "state"); act = field($0, "action"); res = field($0, "result"); reason = field($0, "reason")
    g = field($0, "guid"); u = field($0, "unit"); tgt = field($0, "target"); endT = field($0, "endTime")

    if (tag == "SKIP" && reason == "takeoff_time_not_reached") {
      waitingTakeoff++
      next
    }
    if (tag == "FAIL" && reason == "launch_failed") {
      fail("tick " ticks ": UAV launch_failed at base " field($0, "base"))
      next
    }
    if (tag == "OK" && act == "launch") {
      if (g == "") { fail("tick " ticks ": launch row missing guid=: " $0); next }
      if (g in guidToId) {
        prevId = guidToId[g]
        if (uavState[prevId] == "DESTROYED") { fail("tick " ticks ": destroyed UAV " g " launched again"); next }
        if (uavState[prevId] == "AIRBORNE" || uavState[prevId] == "TRACKING") {
          fail("tick " ticks ": UAV " g " launched while still " uavState[prevId])
          next
        }
      }
      delete handedOff[g]
      newEntry(g, u, endT)
      uavLaunched++
      next
    }
    if (tag == "SKIP" && st == "in_flight") {
      ensureActiveEntry(g, u, "in_flight")
      next
    }
    if (tag == "SKIP" && st == "waiting_end_time") {
      id = ensureActiveEntry(g, u, "waiting_end_time")
      if (id == 0) next
      if (endT != "" && uavEndTime[id] == "") uavEndTime[id] = endT
      endSec = secs(endT)
      if (nowSec >= 0 && endSec >= 0 && nowSec >= endSec) {
        fail("tick " ticks ": UAV " uavUnit[id] " (" g ") still waiting_end_time at/after endTime=" endT " (now=" tickTime ")")
      }
      next
    }
    if (tag == "OK" && act == "complete_mission") {
      id = ensureActiveEntry(g, u, "complete_mission")
      if (id == 0) next
      if (uavState[id] == "TRACKING" && uavTarget[id] != "") {
        fail("tick " ticks ": UAV " uavUnit[id] " (" g ") logged complete_mission while tracking " uavTarget[id])
        next
      }
      if (full && uavEndTime[id] != "" && nowSec >= 0) {
        endSec = secs(uavEndTime[id])
        if (endSec >= 0 && nowSec < endSec) {
          fail("--full: UAV " uavUnit[id] " (" g ") completed at " tickTime ", before endTime=" uavEndTime[id])
        }
      }
      uavState[id] = "SETTLED"
      uavCompleted++
      if (!uavHasScheduled[id]) { uavHasScheduled[id] = 1; tickNewlySettled++ }
      next
    }
    if (tag == "OK" && act == "update_tracking") {
      id = ensureActiveEntry(g, u, "update_tracking")
      if (id == 0) next
      if (tgt == "") { fail("tick " ticks ": update_tracking missing target=: " $0); next }
      if (uavState[id] != "TRACKING" || uavTarget[id] == "") {
        warn("tick " ticks ": update_tracking on " uavUnit[id] " (" g ") without assign_tracking in this run (state from a loaded save)")
        uavState[id] = "TRACKING"
        uavTarget[id] = tgt
        targetOwner[tgt] = id
      } else if (uavTarget[id] != tgt) {
        fail("tick " ticks ": UAV " uavUnit[id] " (" g ") updated target " tgt " but was assigned " uavTarget[id])
        next
      }
      if (full && uavEndTime[id] != "" && nowSec >= 0) {
        endSec = secs(uavEndTime[id])
        if (endSec >= 0 && nowSec < endSec) {
          fail("--full: UAV " uavUnit[id] " (" g ") update_tracking at " tickTime ", before endTime=" uavEndTime[id])
        }
      }
      uavUpdates[id]++
      trackingUpdates++
      next
    }
    if (tag == "FAIL" && st == "tracking_failed") {
      id = ensureActiveEntry(g, u, "tracking_failed")
      if (id == 0) next
      ms = field($0, "missionStatus")
      if (ms != "completed") fail("tick " ticks ": tracking_failed without missionStatus=completed: " $0)
      if (reason == "speed_not_configured") {
        fail("tick " ticks ": UAV " uavUnit[id] " (" g ") tracking failed: speed_not_configured")
      } else if (reason == "tracking_target_lost") {
        if (uavState[id] == "TRACKING" && uavTarget[id] != "" && tgt != "" && uavTarget[id] != tgt) {
          fail("tick " ticks ": UAV " uavUnit[id] " (" g ") tracking_target_lost for " tgt " but was assigned " uavTarget[id])
        } else if (uavState[id] != "TRACKING") {
          warn("tick " ticks ": tracking_target_lost on " uavUnit[id] " (" g ") without assign_tracking in this run")
        }
        warn("tick " ticks ": UAV " uavUnit[id] " (" g ") lost tracking target " tgt " (mission completed)")
        uavLost[id]++
        trackingLost++
      } else {
        fail("tick " ticks ": tracking_failed unknown reason=" reason ": " $0)
      }
      releaseTarget(id)
      uavState[id] = "SETTLED"
      if (!uavHasScheduled[id]) { uavHasScheduled[id] = 1; tickNewlySettled++ }
      next
    }
    if (st == "destroyed") {
      id = ensureActiveEntry(g, u, "destroyed")
      if (id == 0) next
      endSec = secs(uavEndTime[id])
      if (tag == "OK" && res == "success" && reason == "end_time_reached") {
        if (nowSec >= 0 && endSec >= 0 && nowSec < endSec) {
          fail("tick " ticks ": destroyed UAV " uavUnit[id] " (" g ") marked end_time_reached at " tickTime ", before endTime=" uavEndTime[id])
        }
        destroyedOk++
        if (!uavHasScheduled[id]) { uavHasScheduled[id] = 1; tickNewlySettled++ }
      } else if (tag == "FAIL" && res == "failed" && reason == "destroyed_before_end_time") {
        if (nowSec >= 0 && endSec >= 0 && nowSec >= endSec) {
          fail("tick " ticks ": destroyed UAV " uavUnit[id] " (" g ") marked destroyed_before_end_time at " tickTime ", at/after endTime=" uavEndTime[id])
        }
        warn("tick " ticks ": UAV " uavUnit[id] " (" g ") destroyed before endTime")
        destroyedFail++
      } else {
        fail("tick " ticks ": invalid destroyed row: " $0)
      }
      releaseTarget(id)
      uavState[id] = "DESTROYED"
      next
    }

    fail("tick " ticks ": unexpected UAV row: " $0)
  }
  END {
    closeBlock()
    if (!data) {
      print "NO DATA: no [recon] report in this run (is config.logging [constants.TAGS.RECON] verbose = true, and did scheduledStrikePlanner.lua run?)"
      exit 3
    }
    if (infoSeen == 0) {
      print "NO DATA: no [LOG] [recon] report in this run (error lines: " errorSeen + 0 "); set [constants.TAGS.RECON] verbose = true, rebuild, play"
      exit 3
    }
    if (ticks > 0 && timed == 0) {
      print "OLD BUILD: reconQueue logs found, but no time= on the header; rebuild and play again"
      exit 2
    }
    for (i = 1; i <= nf; i++) print failures[i]
    for (i = 1; i <= nw; i++) print warnings[i]
    for (i = 1; i <= nu; i++) {
      if (uavState[i] == "AIRBORNE") print "OPEN " uavUnit[i] " (" uavGuid[i] ") state=AIRBORNE (still flying when the log ended?)"
      else if (uavState[i] == "TRACKING") print "OPEN " uavUnit[i] " (" uavGuid[i] ") state=TRACKING target=" uavTarget[i] " (still shadowing when the log ended?)"
    }
    for (i = 1; i <= nu; i++) {
      printf "ROW uavs|guid=%s unit=\"%s\" state=%s handoff=%s assigned=%d updates=%d lost=%d target=%s\n",
        uavGuid[i], uavUnit[i], uavState[i], uavHandoff[i], uavAssigned[i], uavUpdates[i], uavLost[i], (uavTarget[i] == "" ? "-" : uavTarget[i])
    }
    printf "STAT queue|ticks=%d passiveCompleted=%d uavLaunched=%d wz8Handoffs=%d uavCompleted=%d destroyedOk=%d destroyedFail=%d waitingTakeoff=%d\n",
      ticks, passiveCompleted + 0, uavLaunched + 0, wz8Handoffs + 0, uavCompleted + 0, destroyedOk + 0, destroyedFail + 0, waitingTakeoff + 0
    printf "STAT tracking|assigned=%d updates=%d targetLost=%d skippedNoUav=%d\n",
      trackingAssigned + 0, trackingUpdates + 0, trackingLost + 0, trackingSkipped + 0
    printf "STAT run|firstTime=\"%s\" lastTime=\"%s\" frontlineRedirect=%s\n",
      (firstTime == "" ? "-" : firstTime), (lastTime == "" ? "-" : lastTime), (frontlineRedirectCount > 0 ? "yes" : "no")
    exit bad
  }
' "$run"
rc=$?
[ $rc -ge 2 ] && exit $rc
[ $rc -ne 0 ] && fail=1

[ $fail -eq 0 ] && echo PASS || echo FAIL
exit $fail
