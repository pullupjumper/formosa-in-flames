local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Move the ACV column of each open beach lane across the land minefield. The column keeps its order:
---the vehicle at the front of the queue takes the deepest rally slot. Boats and hovercraft stay put.
local InlandAdvance = {}

---@param zoneState SBJ__ZoneState
---@return table<string, true>
local function buildACVSet(zoneState)
  local set = {}
  for _, guids in pairs(zoneState.acvGuids or {}) do
    for _, guid in ipairs(guids) do
      set[guid] = true
    end
  end
  return set
end

---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param rallyMap table<integer, string|false>
---@param routeConfig SBJ__RouteConfig
---@return integer|nil
local function findFreeRallySlot(zoneState, beachLane, rallyMap, routeConfig)
  for slot = 1, RoutePlanner.countRallySlots(beachLane, routeConfig) do
    local holder = rallyMap[slot]
    if not holder or TrackedUnits.removeMissing(zoneState, holder) then
      return slot
    end
  end
  return nil
end

---@param zoneState SBJ__ZoneState
---@param guid string
---@param slotPoint CMO__Location
---@param routeConfig SBJ__RouteConfig
---@return boolean # True if the unit exists and has reached its parking slot
local function isParked(zoneState, guid, slotPoint, routeConfig)
  local range = TrackedUnits.findUnit(zoneState, guid) and GameApi.Tool_Range(guid, slotPoint)
  return range ~= nil and range ~= false and range < routeConfig.arrivalNm
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param acvSet table<string, true>
---@return integer # Vehicles sent across
local function advanceLane(amphibOps, zoneState, beachLane, acvSet)
  local routeConfig = amphibOps.route
  local slotMap = zoneState.laneSlots[beachLane.id] or {}
  zoneState.rallySlots = zoneState.rallySlots or {}
  local rallyMap = zoneState.rallySlots[beachLane.id] or {}
  zoneState.rallySlots[beachLane.id] = rallyMap
  local moved = 0

  for slot, holder in ipairs(slotMap) do
    local slotPoint = RoutePlanner.buildSlotPoint(beachLane, slot, routeConfig)
    if holder and acvSet[holder] and isParked(zoneState, holder, slotPoint, routeConfig) then
      local rallySlot = findFreeRallySlot(zoneState, beachLane, rallyMap, routeConfig)
      if not rallySlot then
        break
      end

      local rallyPoint = RoutePlanner.buildRallySlotPoint(beachLane, rallySlot, routeConfig)
      if DebugFlow.isLandingTeleport(amphibOps) then
        DebugFlow.teleport(holder, rallyPoint)
      else
        GameApi.ScenEdit_GetUnit(holder).course = { beachLane.endPoint, beachLane.exitPoint, rallyPoint }
      end
      slotMap[slot] = false
      RoutePlanner.setSlotHolder(rallyMap, rallySlot, holder)
      moved = moved + 1
    end
  end

  return moved
end

---Send the parked ACVs of every open beach lane across the minefield to the rally slots past it.
---An ACV still driving to its parking slot follows once it gets there
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
function InlandAdvance.update(amphibOps, zone, zoneState)
  if not zoneState.lanes or not zoneState.laneSlots then
    return
  end

  local acvSet = buildACVSet(zoneState)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Cross land minefield")
  local hasMoved = false

  for _, waterLane in ipairs(zoneState.lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if beachLane.stage == constants.BEACH_LANE_STAGES.OPEN then
        local moved = advanceLane(amphibOps, zoneState, beachLane, acvSet)
        if moved > 0 then
          hasMoved = true
          report.add("OK", { beachLane = beachLane.id, vehicles = moved })
        end
      end
    end
  end

  if hasMoved then
    report.emit()
  end
end

return InlandAdvance
