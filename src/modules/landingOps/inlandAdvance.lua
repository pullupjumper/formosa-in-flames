local constants = require("src.core.constants")
local LogFormat = require("src.utils.logFormat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneSlots = require("src.modules.landingOps.laneSlots")
local Leg = require("src.modules.landingOps.leg")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Move the ACV column of each open beach lane across the land minefield. The column keeps its order:
---the vehicle at the front of the queue takes the deepest rally slot. Boats and hovercraft stay put.
local InlandAdvance = {}

---@param zoneState SBJ__ZoneState
---@return table<string, true>
local function buildACVSet(zoneState)
  local set = {}
  for _, guids in pairs(zoneState.acvWave.guids) do
    for _, guid in ipairs(guids) do
      set[guid] = true
    end
  end
  return set
end

---@param beachLane SBJ__BeachLaneEntry
---@param rallyMap table<integer, string|false>|nil
---@param routeConfig SBJ__RouteConfig
---@return integer|nil
local function findFreeRallySlot(beachLane, rallyMap, routeConfig)
  for slot = 1, RoutePlanner.countRallySlots(beachLane, routeConfig) do
    if not (rallyMap and rallyMap[slot]) then
      return slot
    end
  end
  return nil
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param acvSet table<string, true>
---@return integer # Vehicles sent across
local function advanceLane(amphibOps, zoneState, beachLane, acvSet)
  local routeConfig = amphibOps.route
  local slotMap = zoneState.parkingSlots[beachLane.id] or {}
  local moved = 0

  for slot, holder in ipairs(slotMap) do
    local slotPoint = RoutePlanner.buildSlotPoint(beachLane, slot, routeConfig)

    local unit = holder and acvSet[holder] and TrackedUnits.findUnit(zoneState, holder)
    if unit and Leg.isAt(unit, slotPoint, routeConfig.arrivalNm) then
      local rallySlot = findFreeRallySlot(beachLane, zoneState.rallySlots[beachLane.id], routeConfig)
      if not rallySlot then
        break
      end

      local rallyPoint = RoutePlanner.buildRallySlotPoint(beachLane, rallySlot, routeConfig)
      if DebugFlow.isLandingTeleport(amphibOps) then
        Leg.jump(unit, rallyPoint)
      else
        Leg.move(unit, { beachLane.endPoint, rallyPoint })
      end

      LaneSlots.removeHolder(zoneState.parkingSlots, unit.guid)
      LaneSlots.setHolder(zoneState.rallySlots, beachLane.id, rallySlot, unit.guid)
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
  if not zoneState.lanes then
    return
  end

  local acvSet = buildACVSet(zoneState)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Cross land minefield")
  local hasMoved = false

  for _, waterLane in ipairs(zoneState.lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if beachLane.phase == constants.BEACH_LANE_PHASES.OPEN then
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
