local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Utils = require("src.utils.utils")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local Leg = require("src.modules.landingOps.leg")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Move the ACV column of each open beach lane across the land minefield. The column keeps its order:
---the vehicle at the front of the queue takes the deepest rally slot. Boats and hovercraft stay put.
---An ACV that reaches its rally slot drives on to the zone's airfield. Every lane marches on its own path,
---a copy of the zone's center path shifted sideways, so the columns run side by side.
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

---@param zone SBJ__OperationalZoneDescriptor
---@return CMO__Location[] waypoints Reference points of landing.inlandRoute in config order
local function buildRouteWaypoints(zone)
  local waypoints = {}

  for _, name in ipairs(zone.landing.inlandRoute or {}) do
    local point = GameApi.ScenEdit_GetReferencePoint({ side = constants.SIDES.RED, name = name })
    table.insert(waypoints, { latitude = Utils.toNumber(point.latitude), longitude = Utils.toNumber(point.longitude) })
  end

  return waypoints
end

---@param zone SBJ__OperationalZoneDescriptor
---@return CMO__Location|nil # Center of the zone's air-landing area; nil when the area has no reference points
local function findObjective(zone)
  local locations = GameUtils.findAreaLocations(constants.SIDES.RED, zone.air.transportHelicopter.zone)
  if #locations == 0 then
    return nil
  end

  local latitude, longitude = 0, 0
  for _, location in ipairs(locations) do
    latitude = latitude + Utils.toNumber(location.latitude)
    longitude = longitude + Utils.toNumber(location.longitude)
  end

  return { latitude = latitude / #locations, longitude = longitude / #locations }
end

---Build the zone's center path from the rally row to the airfield, shared by every beach lane.
---All beach lanes share one rally depth, so any lane's rally point gives the start.
---@param zone SBJ__OperationalZoneDescriptor
---@param frame SBJ__LaneFrame
---@param beachLane SBJ__BeachLaneEntry
---@return CMO__Location[]|nil # Nil when the airfield has no reference points
local function buildCenterPath(zone, frame, beachLane)
  local objective = findObjective(zone)
  if not objective then
    return nil
  end

  local rallyAlong = LaneGeometry.projectPoint(frame, beachLane.rallyPoint)
  local path = { LaneGeometry.buildPoint(frame, rallyAlong, 0), table.unpack(buildRouteWaypoints(zone)) }

  table.insert(path, objective)

  return path
end

---@param objectiveMap table<integer, string|false>|nil
---@return integer
local function findFreeObjectiveSlot(objectiveMap)
  objectiveMap = objectiveMap or {}

  for slot, holder in ipairs(objectiveMap) do
    if not holder then
      return slot
    end
  end

  return #objectiveMap + 1
end

---Send the ACVs that reached their rally slot on to the airfield. The vehicle takes an objective slot, which also
---frees its rally slot for the next vehicle in the column.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param marchCtx SBJ__InlandMarchContext
---@return integer # Vehicles sent to the airfield
local function marchLane(amphibOps, zoneState, beachLane, marchCtx)
  local routeConfig = amphibOps.route
  local _, lateralM = LaneGeometry.projectPoint(marchCtx.frame, beachLane.rallyPoint)
  local path
  local moved = 0

  for slot, holder in ipairs(zoneState.rallySlots[beachLane.id] or {}) do
    local unit = holder and marchCtx.acvSet[holder] and TrackedUnits.findUnit(zoneState, holder)
    if unit and Leg.isAt(unit, RoutePlanner.buildRallySlotPoint(beachLane, slot, routeConfig), routeConfig.arrivalNm) then
      if marchCtx.centerPath == nil then
        marchCtx.centerPath = buildCenterPath(marchCtx.zone, marchCtx.frame, beachLane) or false
      end

      if not marchCtx.centerPath then
        marchCtx.report.add("WARN", { event = "no_airfield_reference_points" })
        break
      end

      path = path or LaneGeometry.offsetPath(marchCtx.centerPath, lateralM)
      local objectiveSlot = findFreeObjectiveSlot(zoneState.objectiveSlots[beachLane.id])
      local course = { table.unpack(path, 2, #path - 1) }
      table.insert(course, RoutePlanner.buildObjectiveSlotPoint(path, objectiveSlot, routeConfig))
      Leg.move(unit, course, { isTeleport = DebugFlow.isLandingTeleport(amphibOps) })

      Lanes.removeSlotHolder(zoneState.rallySlots, unit.guid)
      Lanes.setSlotHolder(zoneState.objectiveSlots, beachLane.id, objectiveSlot, unit.guid)
      moved = moved + 1
    end
  end

  return moved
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
      Leg.move(unit, { beachLane.endPoint, rallyPoint }, { isTeleport = DebugFlow.isLandingTeleport(amphibOps) })

      Lanes.removeSlotHolder(zoneState.parkingSlots, unit.guid)
      Lanes.setSlotHolder(zoneState.rallySlots, beachLane.id, rallySlot, unit.guid)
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
  local acvSet = buildACVSet(zoneState)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Cross land minefield")
  local marchReport = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "March to airfield")
  local lanes = Lanes.getPlan(zoneState)
  local marchCtx = {
    zone = zone, frame = LaneGeometry.buildFrame(lanes), acvSet = acvSet, report = marchReport,
  }
  local hasMoved = false

  Lanes.forEachBeachLane(lanes, function(beachLane)
    if beachLane.phase == constants.BEACH_LANE_PHASES.OPEN then
      local marched = marchLane(amphibOps, zoneState, beachLane, marchCtx)
      if marched > 0 then
        marchReport.add("OK", { beachLane = beachLane.id, vehicles = marched })
      end

      local moved = advanceLane(amphibOps, zoneState, beachLane, acvSet)
      if moved > 0 then
        hasMoved = true

        report.add("OK", { beachLane = beachLane.id, vehicles = moved })
      end
    end
  end)

  if hasMoved then
    report.emit()
  end

  marchReport.emit()
end

return InlandAdvance
