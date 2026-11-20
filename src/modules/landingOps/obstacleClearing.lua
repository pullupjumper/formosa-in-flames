local constants = require("src.core.constants")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")

local ObstacleClearing = {}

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

---@param zoneState SBJ__ZoneState
---@param fn fun(beachLane: SBJ__BeachLaneEntry)
local function forEachLandedLane(zoneState, fn)
  local laneIdSet = AssaultBoat.findLandedLaneIdSet(zoneState)
  for _, waterLane in ipairs(zoneState.lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if laneIdSet[beachLane.id] then
        fn(beachLane)
      end
    end
  end
end

---Clear the obstacle cells on a beach lane's line and let units drive in. A sealed lane stays sealed
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
function ObstacleClearing.clearLane(zoneState, beachLane)
  setLaneCells(zoneState.obstacle and zoneState.obstacle.cells or {}, beachLane, constants.OBSTACLE_CELL_STATES.CLEARED)
  if beachLane.stage == constants.BEACH_LANE_STAGES.BLOCKED then
    beachLane.stage = constants.BEACH_LANE_STAGES.OBSTACLE_CLEARED
  end
end

---Start obstacle clearing in a zone. Tile the obstacle area into cells and set the cells in front of landed boats to clearing.
---Then start the clearing timer.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param currentTime number
---@return boolean # True once clearing started, false when the zone has no lanes
function ObstacleClearing.startObstacleClearing(amphibOps, zone, zoneState, currentTime)
  local lanes = zoneState.lanes

  if not lanes then
    return false
  end

  local frame = LaneGeometry.buildFrame(lanes)
  local polygon = GameUtils.findAreaLocations(constants.SIDES.BLUE, zone.landing.obstacleArea)
  local cells = LaneGeometry.buildObstacleCells(frame, polygon, amphibOps.obstacle.cellSizeM)

  zoneState.obstacle = { cells = cells }
  zoneState.obstacleStartedAt = currentTime

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Start obstacle clearing")
  report.add("OK", { cells = #cells })
  forEachLandedLane(zoneState, function(beachLane)
    report.add("OK", {
      beachLane = beachLane.id,
      cells = setLaneCells(cells, beachLane, constants.OBSTACLE_CELL_STATES.CLEARING),
    })
  end)
  report.emit()

  return true
end

---Update obstacle clearing in a zone. After clearSec, clear each lane whose boat is alive
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param currentTime number
---@return boolean # True once clearing has finished
function ObstacleClearing.updateObstacleClearing(amphibOps, zone, zoneState, currentTime)
  local elapsed = currentTime - (zoneState.obstacleStartedAt or currentTime)
  local isFastForward = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING)
  if not isFastForward and elapsed < amphibOps.obstacle.clearSec then
    return false
  end

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Clear obstacles")

  forEachLandedLane(zoneState, function(beachLane)
    ObstacleClearing.clearLane(zoneState, beachLane)
    report.add("OK", { beachLane = beachLane.id })
  end)
  report.emit()

  return true
end

return ObstacleClearing
