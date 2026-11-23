local constants = require("src.core.constants")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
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

---Clear the obstacle cells on a beach lane's line and let units drive in. A sealed lane stays sealed
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
function ObstacleClearing.clearLane(zoneState, beachLane)
  setLaneCells(zoneState.obstacle and zoneState.obstacle.cells or {}, beachLane, constants.OBSTACLE_CELL_STATES.CLEARED)
  if beachLane.phase == constants.BEACH_LANE_PHASES.BLOCKED then
    beachLane.phase = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED
  end
end

---Tile the zone's obstacle area into cells. Each beach lane clears its own cells later, see Breacher.update
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@return boolean # True once the cells are built, false when the zone has no lanes
function ObstacleClearing.buildCells(amphibOps, zone, zoneState)
  local lanes = zoneState.lanes
  if not lanes then
    return false
  end

  local polygon = GameUtils.findAreaLocations(constants.SIDES.BLUE, zone.landing.obstacleArea)
  local cells = LaneGeometry.buildObstacleCells(LaneGeometry.buildFrame(lanes), polygon, amphibOps.obstacle.cellSizeM)
  zoneState.obstacle = { cells = cells }

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Build obstacle cells")
  report.add("OK", { cells = #cells })
  report.emit()
  return true
end

---@param zoneState SBJ__ZoneState
---@return boolean # True if some beach lane got through its obstacles
function ObstacleClearing.hasClearedLane(zoneState)
  local lanePhases = constants.BEACH_LANE_PHASES
  for _, waterLane in ipairs(zoneState.lanes and zoneState.lanes.waterLanes or {}) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if beachLane.phase == lanePhases.OBSTACLE_CLEARED or beachLane.phase == lanePhases.OPEN then
        return true
      end
    end
  end
  return false
end

return ObstacleClearing
