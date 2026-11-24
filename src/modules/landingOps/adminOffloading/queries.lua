local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local RoutePlanner = require("src.modules.landingOps.routePlanner")

local AdminQueries = {}

-- ============================================================================
-- Constants
-- ============================================================================

-- Lateral gaps below this are rounding noise, so two windows this close count as a tie
local TIE_TOLERANCE_M = 1

-- ============================================================================
-- Helpers
-- ============================================================================

---@param beachLanes SBJ__BeachLaneEntry[]
---@param first integer Index of the left lane
---@return boolean # True if the three lanes from `first` are all open
local function isWindowOpen(beachLanes, first)
  for i = first, first + 2 do
    if beachLanes[i].phase ~= constants.BEACH_LANE_PHASES.OPEN then
      return false
    end
  end

  return true
end

---Select the window of three adjacent open beach lanes whose middle lane is closest to the water lane center.
---A tie goes to the lower index.
---@param frame SBJ__LaneFrame
---@param waterLane SBJ__WaterLaneEntry
---@return SBJ__BeachLaneWindow|nil # nil when no window is all open
local function selectWindow(frame, waterLane)
  local beachLanes = waterLane.beachLanes
  local _, centerLateral = LaneGeometry.projectPoint(frame, waterLane.launchPoint)
  local best, bestGap

  for first = 1, #beachLanes - 2 do
    if isWindowOpen(beachLanes, first) then
      local _, lateral = LaneGeometry.projectPoint(frame, beachLanes[first + 1].shorePoint)
      local gap = math.abs(lateral - centerLateral)

      if not best or gap < bestGap - TIE_TOLERANCE_M then
        best, bestGap = first, gap
      end
    end
  end

  if not best then
    return nil
  end

  return { left = beachLanes[best], barge = beachLanes[best + 1], right = beachLanes[best + 2] }
end

---@param state SBJ__AdminOffloadingState
---@param guid string
---@return boolean # True if a group holds the barge or a berth queues the RORO
local function isAssigned(state, guid)
  for _, group in ipairs(state.groups) do
    for _, groupGuid in ipairs(AdminQueries.findGroupShipGuids(group)) do
      if groupGuid == guid then
        return true
      end
    end
  end

  return false
end

---@param state SBJ__AdminOffloadingState
---@param waterLaneId string
---@return boolean
local function hasGroup(state, waterLaneId)
  for _, group in ipairs(state.groups) do
    if group.waterLaneId == waterLaneId then
      return true
    end
  end

  return false
end

-- ============================================================================
-- Public API: Geometry
-- ============================================================================

---@param frame SBJ__LaneFrame
---@param beachLane SBJ__BeachLaneEntry
---@param offshoreM number Meters seaward of the lane center
---@return CMO__Location
function AdminQueries.buildParkPoint(frame, beachLane, offshoreM)
  local _, lateral = LaneGeometry.projectPoint(frame, beachLane.shorePoint)
  return LaneGeometry.buildPoint(frame, -offshoreM, lateral)
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param beachLane SBJ__BeachLaneEntry
---@param slot integer Queue slot, 1 = front
---@return CMO__Location
function AdminQueries.buildBerthPoint(offloadCtx, beachLane, slot)
  local adminConfig = offloadCtx.adminConfig

  return AdminQueries.buildParkPoint(
    offloadCtx.frame,
    beachLane,
    adminConfig.bargeStandoffM + (slot - 1) * adminConfig.roroQueueSpacingM
  )
end

---Rally point past the ACV rally row, one queue spacing further inland for each vehicle already sent
---@param offloadCtx SBJ__AdminOffloadingContext
---@param beachLane SBJ__BeachLaneEntry
---@param sentCount integer Admin vehicles sent to the lane, this one included
---@return CMO__Location
function AdminQueries.buildAdminRallyPoint(offloadCtx, beachLane, sentCount)
  local rallyAlongM, lateral = LaneGeometry.projectPoint(offloadCtx.frame, beachLane.rallyPoint)

  return LaneGeometry.buildPoint(
    offloadCtx.frame,
    rallyAlongM + sentCount * offloadCtx.routeConfig.queueSpacingM,
    lateral
  )
end

---@param waterLane SBJ__WaterLaneEntry
---@param beachLane SBJ__BeachLaneEntry
---@param parkPoint CMO__Location
---@return CMO__Location[]
function AdminQueries.buildShipCourse(waterLane, beachLane, parkPoint)
  return { waterLane.deployPoint, waterLane.launchPoint, waterLane.assaultPoint, beachLane.assaultPoint, parkPoint }
end

-- ============================================================================
-- Public API: Lookup
-- ============================================================================

---@param unit CMO__Unit
---@return boolean # True if the ship still carries cargo
function AdminQueries.hasCargo(unit)
  return #AmphibiousLogistics.getCargo(unit) > 0
end

---@param group SBJ__OffloadGroup
---@return string[] # GUIDs of the barge and every queued RORO
function AdminQueries.findGroupShipGuids(group)
  local guids = { group.bargeGuid }

  for _, berth in ipairs(group.berths) do
    for _, guid in ipairs(berth.queue) do
      table.insert(guids, guid)
    end
  end

  return guids
end

---@param state SBJ__AdminOffloadingState
---@return SBJ__RoroBerth|nil berth Shortest queue; ties go to the first group, then the left berth
---@return SBJ__OffloadGroup|nil group
function AdminQueries.findShortestBerth(state)
  local bestBerth, bestGroup

  for _, group in ipairs(state.groups) do
    for _, berth in ipairs(group.berths) do
      if not bestBerth or #berth.queue < #bestBerth.queue then
        bestBerth, bestGroup = berth, group
      end
    end
  end

  return bestBerth, bestGroup
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@return SBJ__WaterLaneEntry|nil waterLane First water lane without a group that has an all-open window
---@return SBJ__BeachLaneWindow|nil window
function AdminQueries.findFreeWindow(offloadCtx)
  for _, waterLane in ipairs(offloadCtx.zoneState.lanes.waterLanes) do
    if not hasGroup(offloadCtx.state, waterLane.id) then
      local window = selectWindow(offloadCtx.frame, waterLane)
      if window then
        return waterLane, window
      end
    end
  end

  return nil, nil
end

---Look up a lane of this zone's own plan, so the id always exists
---@param offloadCtx SBJ__AdminOffloadingContext
---@param beachLaneId string
---@return SBJ__WaterLaneEntry waterLane
---@return SBJ__BeachLaneEntry beachLane
function AdminQueries.getLane(offloadCtx, beachLaneId)
  local waterLane, beachLane = RoutePlanner.findBeachLane(offloadCtx.zoneState.lanes, beachLaneId)
  ---@cast waterLane SBJ__WaterLaneEntry
  ---@cast beachLane SBJ__BeachLaneEntry
  return waterLane, beachLane
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param name string constants.LANDING_SHIP_NAMES value
---@param ships CMO__SideUnit[]
---@return CMO__Unit[] # Ships of this name on the deploy line that no group holds yet
function AdminQueries.findUnassignedShips(offloadCtx, name, ships)
  local deployLine = offloadCtx.zone.movement.holdingAreas.deployLine
  local found = {}

  for _, sideUnit in ipairs(ships) do
    local unit = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if unit and unit.name == name and unit.type == constants.UNIT_TYPES.SHIP then
      if unit:inArea(deployLine) and not isAssigned(offloadCtx.state, unit.guid) then
        table.insert(found, unit)
      end
    end
  end

  return found
end

return AdminQueries
