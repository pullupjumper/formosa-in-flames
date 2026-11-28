local constants = require("src.core.constants")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local AcvWave = require("src.modules.landingOps.acvWave")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local RoutePlanner = require("src.modules.landingOps.routePlanner")

---Take each beach lane from blocked to open: breach its obstacle cells while its landed boat or a breacher stays
---at S_lane, then clear the land mines while a breacher waits at the minefield front.
---A lane that loses every breacher before it opens is sealed.
local ObstacleClearing = {}

local LANE_PHASES = constants.BEACH_LANE_PHASES
local BREACHER_PHASE = AcvWave.BREACHER_PHASE

---@param cells SBJ__ObstacleCellEntry[]
---@param beachLane SBJ__BeachLaneEntry
---@param state string constants.OBSTACLE_CELL_STATES value
---@return integer # Number of cells set
local function setLaneCells(cells, beachLane, state)
  local count = 0
  for _, cell in ipairs(cells) do
    if LaneGeometry.isSegmentTouchingCell(beachLane.assaultPoint, beachLane.endPoint, cell) then
      cell.state = state
      cell.beachLaneId = beachLane.id
      count = count + 1
    end
  end
  return count
end

---Run a lane timer that counts only while someone is on site. Leaving the site resets it
---@param beachLane SBJ__BeachLaneEntry
---@param key string Field of the lane holding the start time
---@param isOnSite boolean
---@param params {currentTime: number, durationSec: number}
---@return boolean # True once the timer has run for durationSec
local function runSiteTimer(beachLane, key, isOnSite, params)
  if not isOnSite then
    beachLane[key] = nil
    return false
  end

  beachLane[key] = beachLane[key] or params.currentTime

  return params.currentTime - beachLane[key] >= params.durationSec
end

---Seconds to breach an area: one pass of clearSec per breachPassDepthM of depth, at least one pass
---@param amphibOps SBJ__AmphibOpsConfig
---@param clearSec number
---@param depthM number|nil
---@return number
local function calculateBreachSec(amphibOps, clearSec, depthM)
  local passes = math.ceil((depthM or 0) / amphibOps.breachPassDepthM - 1e-6)

  return math.max(1, passes) * clearSec
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param tick {currentTime: number, landedLaneIdSet: table<string, true>} landedLaneIdSet: beach lanes with a landed boat
---@return string|nil # Event to log for the lane, nil when nothing changed
local function updateLane(amphibOps, zoneState, beachLane, tick)
  if not AcvWave.hasLaneBreachers(zoneState, beachLane.id) and
      not RoutePlanner.findLanesAwaitingBreachers(zoneState)[beachLane.id] then
    beachLane.phase = LANE_PHASES.SEALED

    return "sealed"
  end

  if beachLane.phase == LANE_PHASES.BLOCKED then
    local isOnSite = tick.landedLaneIdSet[beachLane.id] or
        AcvWave.isBreacherAt(amphibOps, zoneState, beachLane, BREACHER_PHASE.TO_SHORE)
    local isFastForward = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING)
    local isExceeded = runSiteTimer(beachLane, "obstacleStartedAt", isOnSite, {
      currentTime = tick.currentTime,
      durationSec = isFastForward and 0 or calculateBreachSec(
        amphibOps,
        amphibOps.obstacle.clearSec,
        zoneState.obstacle and zoneState.obstacle.depthM)
    })

    if isExceeded then
      ObstacleClearing.clearLane(zoneState, beachLane)
      AcvWave.sendBreachersToFront(amphibOps, zoneState, beachLane)

      return "obstacle_cleared"
    end
  elseif beachLane.phase == LANE_PHASES.OBSTACLE_CLEARED then
    local isOnSite = AcvWave.isBreacherAt(amphibOps, zoneState, beachLane, BREACHER_PHASE.TO_FRONT)
    local isExceeded = runSiteTimer(beachLane, "mineClearStartedAt", isOnSite, {
      currentTime = tick.currentTime,
      durationSec = calculateBreachSec(amphibOps, amphibOps.landMine.clearSec, zoneState.landMinefieldDepthM)
    })

    if isExceeded then
      beachLane.phase = LANE_PHASES.OPEN

      return "mines_cleared"
    end
  end

  return nil
end

---Clear the obstacle cells on a beach lane's line and let units drive in. A sealed lane stays sealed
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
function ObstacleClearing.clearLane(zoneState, beachLane)
  setLaneCells(zoneState.obstacle and zoneState.obstacle.cells or {}, beachLane, constants.OBSTACLE_CELL_STATES.CLEARED)

  if beachLane.phase == LANE_PHASES.BLOCKED then
    beachLane.phase = LANE_PHASES.OBSTACLE_CLEARED
  end
end

---Tile the zone's obstacle area into cells. Each beach lane clears its own cells later, see ObstacleClearing.update
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
function ObstacleClearing.buildCells(amphibOps, zone, zoneState)
  local lanes = Lanes.getPlan(zoneState)
  local polygon = GameUtils.findAreaLocations(constants.SIDES.BLUE, zone.landing.obstacleArea)
  local frame = LaneGeometry.buildFrame(lanes)
  local cells = LaneGeometry.buildObstacleCells(frame, polygon, amphibOps.obstacle.cellSizeM)
  zoneState.obstacle = { cells = cells, depthM = LaneGeometry.calculateCrossingM(frame, polygon) }

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Build obstacle cells")
  report.add("OK", { cells = #cells, depthM = math.floor(zoneState.obstacle.depthM) })
  report.emit()
end

---@param zoneState SBJ__ZoneState
---@return boolean # True if some beach lane got through its obstacles
function ObstacleClearing.hasClearedLane(zoneState)
  return Lanes.hasBeachLane(Lanes.getPlan(zoneState), Lanes.isPastObstacles)
end

---Advance every beach lane that is not open yet: seal it when its breachers are gone, breach its obstacles
---while its landed boat or a breacher stays at S_lane, and clear its mines while a breacher waits at the minefield front
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param currentTime number
function ObstacleClearing.update(amphibOps, zone, zoneState, currentTime)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Breach lanes")
  local hasEvent = false
  local tick = { currentTime = currentTime, landedLaneIdSet = AssaultBoat.findLandedLaneIdSet(zoneState) }

  Lanes.forEachBeachLane(Lanes.getPlan(zoneState), function(beachLane)
    if beachLane.phase == LANE_PHASES.BLOCKED or beachLane.phase == LANE_PHASES.OBSTACLE_CLEARED then
      local event = updateLane(amphibOps, zoneState, beachLane, tick)
      if event then
        hasEvent = true

        report.add(event == "sealed" and "WARN" or "OK", { beachLane = beachLane.id, event = event })
      end
    end
  end)

  if hasEvent then
    report.emit()
  end
end

return ObstacleClearing
