local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local DebugFlow = require("src.modules.landingOps.debugFlow")

---Park one barge and two RORO queues on three adjacent open beach lanes of each water lane, then unload the ROROs
---onto the beach through the barge bridge. Every tick is idempotent: all progress lives in zoneState.adminOffloading.
local AdminOffloading = {}

-- ============================================================================
-- Constants
-- ============================================================================

local SHIP_NAMES = {
  BARGE = "Barge",
  RORO = "RORO",
}

---@type table<number, string>
local CARGO_TYPE_MAP = {
  [2] = "Ground unit",
}

local DEFAULT_CARGO_TYPE = "Facility"
local WINDOW_SIZE = 3
-- Lateral gaps below this are rounding noise, so two windows this close count as a tie
local TIE_TOLERANCE_M = 1

-- ============================================================================
-- Geometry
-- ============================================================================

---Select the window of three adjacent open beach lanes whose middle lane is closest to the water lane center.
---A tie goes to the lower index.
---@param frame SBJ__LaneFrame
---@param waterLane SBJ__WaterLaneEntry
---@return SBJ__BeachLaneEntry[]|nil # Left, middle and right lane; nil when no window is all open
local function selectWindow(frame, waterLane)
  local beachLanes = waterLane.beachLanes
  local _, centerLateral = LaneGeometry.projectPoint(frame, waterLane.launchPoint)
  local best, bestGap

  for first = 1, #beachLanes - WINDOW_SIZE + 1 do
    local isOpen = true
    for i = first, first + WINDOW_SIZE - 1 do
      isOpen = isOpen and beachLanes[i].stage == constants.BEACH_LANE_STAGES.OPEN
    end

    if isOpen then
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
  return { beachLanes[best], beachLanes[best + 1], beachLanes[best + 2] }
end

---@param frame SBJ__LaneFrame
---@param beachLane SBJ__BeachLaneEntry
---@param offshoreM number Meters seaward of the lane center
---@return CMO__Location
local function buildParkPoint(frame, beachLane, offshoreM)
  local _, lateral = LaneGeometry.projectPoint(frame, beachLane.shorePoint)
  return LaneGeometry.buildPoint(frame, -offshoreM, lateral)
end

---@param offloadCtx SBJ__AdminOffloadContext
---@param beachLane SBJ__BeachLaneEntry
---@param slot integer Queue slot, 1 = front
---@return CMO__Location
local function buildBerthPoint(offloadCtx, beachLane, slot)
  local adminConfig = offloadCtx.adminConfig
  return buildParkPoint(offloadCtx.frame, beachLane,
    adminConfig.bargeStandoffM + (slot - 1) * adminConfig.roroQueueSpacingM)
end

---Rally point past the ACV rally row, one queue spacing further inland for each vehicle already sent
---@param offloadCtx SBJ__AdminOffloadContext
---@param beachLane SBJ__BeachLaneEntry
---@param sentCount integer Admin vehicles sent to the lane, this one included
---@return CMO__Location
local function buildAdminRallyPoint(offloadCtx, beachLane, sentCount)
  local rallyAlongM, lateral = LaneGeometry.projectPoint(offloadCtx.frame, beachLane.rallyPoint)
  return LaneGeometry.buildPoint(offloadCtx.frame,
    rallyAlongM + sentCount * offloadCtx.routeConfig.queueSpacingM, lateral)
end

---@param waterLane SBJ__WaterLaneEntry
---@param beachLane SBJ__BeachLaneEntry
---@param parkPoint CMO__Location
---@return CMO__Location[]
local function buildShipCourse(waterLane, beachLane, parkPoint)
  return { waterLane.deployPoint, waterLane.launchPoint, waterLane.assaultPoint, beachLane.assaultPoint, parkPoint }
end

-- ============================================================================
-- Unit Helpers
-- ============================================================================

---@param ship CMO__Unit
local function holdInPlace(ship)
  ship.course = nil
  ship.manualSpeed = 0
  ship.holdposition = true
end

---@param guid string
---@return boolean # True if the unit is missing or destroyed
local function isLost(guid)
  local unit = GameApi.ScenEdit_GetUnit(guid)
  return not unit or unit.IsDestroyed == true
end

---@param ship CMO__Unit
---@return table[] # Cargo items aboard
local function findCargo(ship)
  return ship.cargo and ship.cargo[1] and ship.cargo[1].cargo or {}
end

---@param ship CMO__Unit
---@param maxCount integer
---@return SBJ__CargoItem[]
local function findCargoItems(ship, maxCount)
  local cargoItems = {}

  for _, item in ipairs(findCargo(ship)) do
    if #cargoItems == maxCount then
      break
    end
    table.insert(cargoItems, { guid = item.guid, dbid = item.dbid, name = item.name, type = item.Type })
  end

  return cargoItems
end

---@param ship CMO__Unit
---@param offloadCtx SBJ__AdminOffloadContext
---@param course CMO__Location[]
local function setShipCourse(ship, offloadCtx, course)
  ship.holdposition = false
  ship.course = course
  ship.manualSpeed = offloadCtx.zone.landing.lst.speed
end

---Replace only the last waypoint of a sailing ship. A parked ship has no course left, so it gets a new one.
---@param ship CMO__Unit
---@param offloadCtx SBJ__AdminOffloadContext
---@param point CMO__Location
local function moveFinalWaypoint(ship, offloadCtx, point)
  local course = ship.course
  if course and #course > 0 then
    course[#course] = point
    ship.course = course
    ship.manualSpeed = offloadCtx.zone.landing.lst.speed
    return
  end

  setShipCourse(ship, offloadCtx, { point })
end

---@param ship CMO__Unit
---@param point CMO__Location
---@param arrivalNm number
---@return boolean # True if the ship is within arrivalNm of the point
local function isNear(ship, point, arrivalNm)
  local range = GameApi.Tool_Range(ship.guid, point)
  return range ~= nil and range < arrivalNm
end

-- ============================================================================
-- Group Lookup
-- ============================================================================

---@param state SBJ__AdminOffloadState
---@param guid string
---@return boolean # True if a group holds the barge or a berth queues the RORO
local function isAssigned(state, guid)
  for _, group in ipairs(state.groups) do
    if group.bargeGuid == guid then
      return true
    end
    for _, berth in ipairs(group.berths) do
      for _, queued in ipairs(berth.queue) do
        if queued == guid then
          return true
        end
      end
    end
  end
  return false
end

---@param state SBJ__AdminOffloadState
---@return SBJ__RoroBerth|nil berth Shortest queue; ties go to the first group, then the left berth
---@return SBJ__OffloadGroup|nil group
local function findShortestBerth(state)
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

---@param state SBJ__AdminOffloadState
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

---@param offloadCtx SBJ__AdminOffloadContext
---@return SBJ__WaterLaneEntry|nil waterLane First water lane without a group that has an all-open window
---@return SBJ__BeachLaneEntry[]|nil window
local function findFreeWindow(offloadCtx)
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
---@param offloadCtx SBJ__AdminOffloadContext
---@param beachLaneId string
---@return SBJ__WaterLaneEntry
---@return SBJ__BeachLaneEntry
local function getLane(offloadCtx, beachLaneId)
  local waterLane, beachLane = RoutePlanner.findBeachLane(offloadCtx.zoneState.lanes, beachLaneId)
  ---@cast waterLane SBJ__WaterLaneEntry
  ---@cast beachLane SBJ__BeachLaneEntry
  return waterLane, beachLane
end

---Look up a group ship. The halt check at the start of the tick already proved every group ship exists
---@param guid string
---@return CMO__Unit
local function getUnit(guid)
  local unit = GameApi.ScenEdit_GetUnit(guid)
  ---@cast unit CMO__Unit
  return unit
end

---@param offloadCtx SBJ__AdminOffloadContext
---@param name string SHIP_NAMES value
---@param ships CMO__SideUnit[]
---@return CMO__Unit[] # Ships of this name on the deploy line that no group holds yet
local function findUnassignedShips(offloadCtx, name, ships)
  local deployLine = offloadCtx.zone.movement.holdingAreas.deployLine
  local found = {}

  for _, sideUnit in ipairs(ships) do
    local unit = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if unit and unit.name == name and unit.type == constants.UNIT_TYPES.SHIP and
        unit:inArea(deployLine) and not isAssigned(offloadCtx.state, unit.guid) then
      table.insert(found, unit)
    end
  end

  return found
end

-- ============================================================================
-- Safety
-- ============================================================================

---@param group SBJ__OffloadGroup
---@return string[] # GUIDs of the barge and every queued RORO
local function findGroupShipGuids(group)
  local guids = { group.bargeGuid }
  for _, berth in ipairs(group.berths) do
    for _, guid in ipairs(berth.queue) do
      table.insert(guids, guid)
    end
  end
  return guids
end

---@param state SBJ__AdminOffloadState
---@return string|nil # GUID of the first lost group ship or bridge
local function findLostGuid(state)
  for _, group in ipairs(state.groups) do
    for _, guid in ipairs(findGroupShipGuids(group)) do
      if isLost(guid) then
        return guid
      end
    end
    if group.bridgeGuid and isLost(group.bridgeGuid) then
      return group.bridgeGuid
    end
  end
  return nil
end

---@param offloadCtx SBJ__AdminOffloadContext
---@param lostGuid string
local function abort(offloadCtx, lostGuid)
  offloadCtx.state.halted = true

  for _, group in ipairs(offloadCtx.state.groups) do
    for _, guid in ipairs(findGroupShipGuids(group)) do
      local ship = GameApi.ScenEdit_GetUnit(guid)
      if ship and not ship.IsDestroyed then
        holdInPlace(ship)
      end
    end
  end

  offloadCtx.report.add("WARN", { event = "halted", lost = lostGuid })
end

-- ============================================================================
-- Group Steps
-- ============================================================================

---@param offloadCtx SBJ__AdminOffloadContext
---@param ships CMO__SideUnit[]
local function assignBarges(offloadCtx, ships)
  for _, barge in ipairs(findUnassignedShips(offloadCtx, SHIP_NAMES.BARGE, ships)) do
    local waterLane, window = findFreeWindow(offloadCtx)
    if not waterLane or not window then
      return
    end

    table.insert(offloadCtx.state.groups, {
      waterLaneId = waterLane.id,
      bargeLaneId = window[2].id,
      bargeGuid = barge.guid,
      berths = {
        { beachLaneId = window[1].id, queue = {} },
        { beachLaneId = window[3].id, queue = {} },
      },
      rallyCounts = { 0, 0, 0 },
    })

    local course = buildShipCourse(waterLane, window[2],
      buildParkPoint(offloadCtx.frame, window[2], offloadCtx.adminConfig.bargeStandoffM))
    setShipCourse(barge, offloadCtx, course)

    if offloadCtx.isFastForward then
      holdInPlace(barge)
      DebugFlow.teleport(barge.guid, course[#course])
    end

    offloadCtx.report.add("OK",
      { ship = barge.guid, event = "barge_assigned", waterLane = waterLane.id, beachLane = window[2].id })
  end
end

---@param offloadCtx SBJ__AdminOffloadContext
---@param ships CMO__SideUnit[]
local function assignROROs(offloadCtx, ships)
  for _, roro in ipairs(findUnassignedShips(offloadCtx, SHIP_NAMES.RORO, ships)) do
    local berth, group = findShortestBerth(offloadCtx.state)
    if not berth or not group then
      return
    end

    if #findCargo(roro) > 0 then
      local waterLane, beachLane = getLane(offloadCtx, berth.beachLaneId)
      table.insert(berth.queue, roro.guid)

      local course = buildShipCourse(waterLane, beachLane, buildBerthPoint(offloadCtx, beachLane, #berth.queue))
      setShipCourse(roro, offloadCtx, course)

      if offloadCtx.isFastForward then
        holdInPlace(roro)
        DebugFlow.teleport(roro.guid, course[#course])
      end

      offloadCtx.report.add("OK", {
        ship = roro.guid, event = "roro_queued", group = group.bargeGuid, beachLane = beachLane.id, slot = #berth.queue,
      })
    end
  end
end

---@param offloadCtx SBJ__AdminOffloadContext
---@param group SBJ__OffloadGroup
local function stepBarge(offloadCtx, group)
  local barge = getUnit(group.bargeGuid)
  local _, bargeLane = getLane(offloadCtx, group.bargeLaneId)
  local adminConfig = offloadCtx.adminConfig

  if not group.bargeParked then
    if not isNear(barge, buildParkPoint(offloadCtx.frame, bargeLane, adminConfig.bargeStandoffM), adminConfig.shipArrivalNm) then
      return
    end
    holdInPlace(barge)
    group.bargeParked = true
  end

  if group.bridgeGuid then
    return
  end

  local bridgePoint = buildParkPoint(offloadCtx.frame, bargeLane, adminConfig.bridgeStandoffM)
  local bridge = GameApi.ScenEdit_AddUnit({
    side = constants.SIDES.RED,
    type = constants.UNIT_TYPES.FACILITY,
    latitude = bridgePoint.latitude,
    longitude = bridgePoint.longitude,
    dbid = constants.PLATFORMS.BRIDGE,
    unitname = "bridge",
  })

  if not bridge then
    offloadCtx.report.add("FAIL", { ship = group.bargeGuid, reason = "add_bridge_failed" })
    return
  end

  group.bridgeGuid = bridge.guid
  offloadCtx.report.add("OK", { ship = group.bargeGuid, event = "bridge_built", bridge = bridge.guid })
end

---Hold each queued RORO that reached its slot. The front one also stamps the berth as parked.
---Arrival is read from the range alone: a fast-forwarded RORO is already held when it lands on its slot.
---@param offloadCtx SBJ__AdminOffloadContext
---@param berth SBJ__RoroBerth
local function holdArrivedROROs(offloadCtx, berth)
  local _, beachLane = getLane(offloadCtx, berth.beachLaneId)

  for slot, guid in ipairs(berth.queue) do
    local roro = GameApi.ScenEdit_GetUnit(guid)
    if roro and isNear(roro, buildBerthPoint(offloadCtx, beachLane, slot), offloadCtx.adminConfig.shipArrivalNm) then
      holdInPlace(roro)
      if slot == 1 then
        berth.parkedAt = berth.parkedAt or offloadCtx.currentTime
      end
    end
  end
end

---Send the empty front RORO home and move every RORO behind it up one slot
---@param offloadCtx SBJ__AdminOffloadContext
---@param berth SBJ__RoroBerth
local function recallFrontRORO(offloadCtx, berth)
  local _, beachLane = getLane(offloadCtx, berth.beachLaneId)
  local emptyGuid = table.remove(berth.queue, 1)
  local roro = getUnit(emptyGuid)
  roro.holdposition = false
  roro.manualSpeed = offloadCtx.zone.landing.lst.speed
  roro:RTB(true)
  berth.parkedAt = nil
  offloadCtx.report.add("OK", { ship = emptyGuid, event = "roro_recalled", beachLane = berth.beachLaneId })

  for slot, guid in ipairs(berth.queue) do
    moveFinalWaypoint(getUnit(guid), offloadCtx, buildBerthPoint(offloadCtx, beachLane, slot))
  end
end

---@param group SBJ__OffloadGroup
---@return string[] # Beach lane ids in rally order: left berth lane, barge lane, right berth lane
local function findGroupLaneIds(group)
  return { group.berths[1].beachLaneId, group.bargeLaneId, group.berths[2].beachLaneId }
end

---Offload the next vehicles of one RORO. Vehicles of both berths spawn past the land minefield on the barge lane,
---because the bridge spans the obstacle belt, then drive to rally rows spread round-robin over the group lanes.
---@param offloadCtx SBJ__AdminOffloadContext
---@param roro CMO__Unit
---@param group SBJ__OffloadGroup
local function offloadBatch(offloadCtx, roro, group)
  local laneIds = findGroupLaneIds(group)
  local _, bargeLane = getLane(offloadCtx, group.bargeLaneId)

  for _, item in ipairs(findCargoItems(roro, offloadCtx.adminConfig.roroBatchSize)) do
    local sentTotal = group.rallyCounts[1] + group.rallyCounts[2] + group.rallyCounts[3]
    local laneIndex = sentTotal % #laneIds + 1
    local _, rallyLane = getLane(offloadCtx, laneIds[laneIndex])
    local unitType = CARGO_TYPE_MAP[item.type] or DEFAULT_CARGO_TYPE
    local vehicle = GameApi.ScenEdit_AddUnit({
      side = constants.SIDES.RED,
      type = unitType,
      latitude = bargeLane.exitPoint.latitude,
      longitude = bargeLane.exitPoint.longitude,
      dbid = item.dbid,
      unitname = item.name,
    })

    if not vehicle then
      offloadCtx.report.add("FAIL", { unit = item.name, dbid = item.dbid, ship = roro.guid, reason = "add_unit_failed" })
      return
    end

    roro:deleteUnitCargo(item.guid)
    group.rallyCounts[laneIndex] = group.rallyCounts[laneIndex] + 1
    vehicle.course = { rallyLane.exitPoint, buildAdminRallyPoint(offloadCtx, rallyLane, group.rallyCounts[laneIndex]) }
    offloadCtx.report.add("OK",
      { unit = item.name, type = unitType, ship = roro.guid, beachLane = rallyLane.id, sent = sentTotal + 1 })
  end
end

---@param berth SBJ__RoroBerth
---@return boolean # True if the front RORO is parked and still carries cargo
local function isReadyToOffload(berth)
  return berth.parkedAt ~= nil and #findCargo(getUnit(berth.queue[1])) > 0
end

---@param group SBJ__OffloadGroup
---@return integer|nil # Berth whose front RORO has waited longest; a tie goes to berth 1; nil when none is ready
local function selectBerth(group)
  local best
  for i, berth in ipairs(group.berths) do
    if isReadyToOffload(berth) and (not best or berth.parkedAt < group.berths[best].parkedAt) then
      best = i
    end
  end
  return best
end

---The barge deck passes one vehicle width, so one RORO offloads at a time and keeps the deck until its cargo is empty.
---@param offloadCtx SBJ__AdminOffloadContext
---@param group SBJ__OffloadGroup
local function stepGroupBerths(offloadCtx, group)
  for _, berth in ipairs(group.berths) do
    holdArrivedROROs(offloadCtx, berth)
  end

  for i, berth in ipairs(group.berths) do
    if berth.queue[1] and #findCargo(getUnit(berth.queue[1])) == 0 then
      recallFrontRORO(offloadCtx, berth)
      if group.activeBerth == i then
        group.activeBerth = nil
      end
    end
  end

  if not (group.bargeParked and group.bridgeGuid) then
    return
  end

  group.activeBerth = group.activeBerth or selectBerth(group)
  if group.activeBerth then
    offloadBatch(offloadCtx, getUnit(group.berths[group.activeBerth].queue[1]), group)
  end
end

-- ============================================================================
-- Public API
-- ============================================================================

---Run one tick of administrative offloading in a zone, in this order: halt check, barge groups, RORO queues,
---then for each group the barge parking and bridge, the berth recall and shift, and the offload from the one active berth.
---Any lost group ship or bridge halts the zone for good and holds every remaining group ship in place.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param params SBJ__AdminOffloadUpdateParams
---@return boolean # True once the zone is halted, so the caller completes the phase
function AdminOffloading.update(amphibOps, zone, zoneState, params)
  if not zoneState.lanes then
    return false
  end

  ---@type SBJ__AdminOffloadState
  local state = zoneState.adminOffloading or { groups = {} }
  zoneState.adminOffloading = state
  if state.halted then
    return true
  end

  ---@type SBJ__AdminOffloadContext
  local offloadCtx = {
    adminConfig = amphibOps.adminOffloading,
    routeConfig = amphibOps.route,
    zone = zone,
    zoneState = zoneState,
    state = state,
    currentTime = params.currentTime,
    isFastForward = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING),
    frame = LaneGeometry.buildFrame(zoneState.lanes),
    report = LogFormat.report(constants.TAGS.ADMIN_OFFLOADING, "zone=" .. zone.name, "Admin offloading"),
  }

  local lostGuid = findLostGuid(state)
  if lostGuid then
    abort(offloadCtx, lostGuid)
    offloadCtx.report.emit()
    return true
  end

  assignBarges(offloadCtx, params.ships)
  assignROROs(offloadCtx, params.ships)

  for _, group in ipairs(state.groups) do
    stepBarge(offloadCtx, group)
    stepGroupBerths(offloadCtx, group)
  end

  offloadCtx.report.emit()
  return false
end

return AdminOffloading
