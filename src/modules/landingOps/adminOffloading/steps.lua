local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local AdminQueries = require("src.modules.landingOps.adminOffloading.queries")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local Leg = require("src.modules.landingOps.leg")

local AdminSteps = {}

---@type table<number, string>
local CARGO_TYPE_MAP = {
  [constants.CARGO_TYPES.GROUND_UNIT] = "Ground unit",
}

local DEFAULT_CARGO_TYPE = constants.UNIT_TYPES.FACILITY

---@param offloadCtx SBJ__AdminOffloadingContext
---@param ship CMO__Unit
---@param course CMO__Location[]
local function moveShip(offloadCtx, ship, course)
  offloadCtx.state.finalPoints[ship.guid] = Leg.move(ship, course, {
    speedKt = offloadCtx.zone.landing.lst.speed,
    brake = offloadCtx.brake,
    isTeleport = offloadCtx.isFastForward,
  })
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param roro CMO__Unit
---@param berth SBJ__RoroBerth
---@param slot integer Queue slot, 1 = front
local function moveToBerth(offloadCtx, roro, berth, slot)
  local waterLane, beachLane = Lanes.getBeachLane(offloadCtx.lanes, berth.beachLaneId)
  local berthPoint = AdminQueries.buildBerthPoint(offloadCtx, beachLane, slot)
  local fullCourse = AdminQueries.buildShipCourse(waterLane, beachLane, berthPoint)
  local roroAlongM = LaneGeometry.projectPoint(offloadCtx.lanes, roro)
  local course = {}

  for i = 1, #fullCourse - 1 do
    if LaneGeometry.projectPoint(offloadCtx.lanes, fullCourse[i]) > roroAlongM then
      table.insert(course, fullCourse[i])
    end
  end

  table.insert(course, fullCourse[#fullCourse])

  moveShip(offloadCtx, roro, course)
end

---@param window SBJ__BeachLaneWindow
---@param waterLane SBJ__WaterLaneEntry
---@param bargeGuid string
---@return SBJ__OffloadGroup
local function buildGroup(waterLane, window, bargeGuid)
  return {
    waterLaneId = waterLane.id,
    bargeLaneId = window.barge.id,
    bargeGuid = bargeGuid,
    phase = constants.OFFLOAD_GROUP_PHASES.SAILING,
    berths = {
      { beachLaneId = window.left.id, queue = {} },
      { beachLaneId = window.right.id, queue = {} },
    },
    rallyLanes = {
      { beachLaneId = window.left.id, sentCount = 0 },
      { beachLaneId = window.barge.id, sentCount = 0 },
      { beachLaneId = window.right.id, sentCount = 0 },
    },
  }
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param berth SBJ__RoroBerth
---@return CMO__Unit # Front RORO of a non-empty queue
local function getFrontRORO(offloadCtx, berth)
  return offloadCtx.unitMap[berth.queue[1]]
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param berth SBJ__RoroBerth
local function holdArrivedQueue(offloadCtx, berth)
  for slot, guid in ipairs(berth.queue) do
    local roro = offloadCtx.unitMap[guid]
    local berthPoint = offloadCtx.state.finalPoints[guid]

    if GameUtils.isWithinNm(roro.guid, berthPoint, offloadCtx.adminConfig.shipArrivalNm) then
      Leg.hold(roro)

      if slot == 1 then
        berth.parkedAt = berth.parkedAt or offloadCtx.currentTime
      end
    else
      Leg.logMissedArrival(roro, berthPoint)
    end
  end
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param berth SBJ__RoroBerth
local function recallFrontRORO(offloadCtx, berth)
  local emptyGuid = table.remove(berth.queue, 1)
  Leg.recall(offloadCtx.unitMap[emptyGuid], offloadCtx.zone.landing.lst.speed)
  berth.parkedAt = nil
  offloadCtx.state.finalPoints[emptyGuid] = nil

  offloadCtx.report.add("OK", { ship = emptyGuid, event = "roro_recalled", beachLane = berth.beachLaneId })

  for slot, guid in ipairs(berth.queue) do
    moveToBerth(offloadCtx, offloadCtx.unitMap[guid], berth, slot)
  end
end

---@param ship CMO__Unit
---@param maxCount integer
---@return SBJ__CargoItem[]
local function selectCargoItems(ship, maxCount)
  local cargo = AmphibiousLogistics.getCargo(ship)
  local cargoItems = {}

  for i = 1, math.min(maxCount, #cargo) do
    local item = cargo[i]
    table.insert(cargoItems, { guid = item.guid, dbid = item.dbid, name = item.name, type = item.Type })
  end

  return cargoItems
end

---@param group SBJ__OffloadGroup
---@return integer # Vehicles sent to the rally rows of all group lanes
local function countSentVehicles(group)
  local total = 0

  for _, rallyLane in ipairs(group.rallyLanes) do
    total = total + rallyLane.sentCount
  end

  return total
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param roro CMO__Unit
---@param group SBJ__OffloadGroup
---@param item SBJ__CargoItem
---@return boolean # True if the vehicle was spawned
local function offloadItem(offloadCtx, roro, group, item)
  local sentTotal = countSentVehicles(group)
  local rallyLane = group.rallyLanes[sentTotal % #group.rallyLanes + 1]
  local _, bargeLane = Lanes.getBeachLane(offloadCtx.lanes, group.bargeLaneId)
  local _, rallyBeachLane = Lanes.getBeachLane(offloadCtx.lanes, rallyLane.beachLaneId)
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
    offloadCtx.report.add("FAIL", {
      unit = item.name,
      dbid = item.dbid,
      ship = roro.guid,
      reason = "add_unit_failed",
    })

    return false
  end

  roro:deleteUnitCargo(item.guid)
  rallyLane.sentCount = rallyLane.sentCount + 1
  local rallyPoint = AdminQueries.buildAdminRallyPoint(offloadCtx, rallyBeachLane, rallyLane.sentCount)
  Leg.move(vehicle, { rallyBeachLane.exitPoint, rallyPoint })

  offloadCtx.report.add("OK", {
    unit = item.name,
    type = unitType,
    ship = roro.guid,
    beachLane = rallyLane.beachLaneId,
    sent = sentTotal + 1,
  })

  return true
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param berth SBJ__RoroBerth
---@return boolean # True if the front RORO is parked and still carries cargo
local function isReadyToOffload(offloadCtx, berth)
  return berth.parkedAt ~= nil and #AmphibiousLogistics.getCargo(getFrontRORO(offloadCtx, berth)) > 0
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param group SBJ__OffloadGroup
---@return integer|nil # Index of the berth whose front RORO waited longest; a tie goes to berth 1; nil if none ready
local function selectBerthIndex(offloadCtx, group)
  local best

  for i, berth in ipairs(group.berths) do
    if isReadyToOffload(offloadCtx, berth) and (not best or berth.parkedAt < group.berths[best].parkedAt) then
      best = i
    end
  end

  return best
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param ships CMO__Unit[]
function AdminSteps.assignBarges(offloadCtx, ships)
  for _, barge in ipairs(AdminQueries.findUnassignedShips(offloadCtx, constants.LANDING_SHIP_NAMES.BARGE, ships)) do
    local waterLane, window = AdminQueries.findFreeWindow(offloadCtx)
    if not waterLane or not window then
      return
    end

    table.insert(offloadCtx.state.groups, buildGroup(waterLane, window, barge.guid))
    offloadCtx.unitMap[barge.guid] = barge

    local parkPoint = AdminQueries.buildParkPoint(offloadCtx.lanes, window.barge, offloadCtx.adminConfig.bargeStandoffM)
    moveShip(offloadCtx, barge, AdminQueries.buildShipCourse(waterLane, window.barge, parkPoint))

    offloadCtx.report.add("OK", {
      ship = barge.guid,
      event = "barge_assigned",
      waterLane = waterLane.id,
      beachLane = window.barge.id,
    })
  end
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param group SBJ__OffloadGroup
function AdminSteps.holdBarge(offloadCtx, group)
  if group.phase ~= constants.OFFLOAD_GROUP_PHASES.SAILING then
    return
  end

  local barge = offloadCtx.unitMap[group.bargeGuid]
  local parkPoint = offloadCtx.state.finalPoints[barge.guid]

  if not GameUtils.isWithinNm(barge.guid, parkPoint, offloadCtx.adminConfig.shipArrivalNm) then
    Leg.logMissedArrival(barge, parkPoint)
    return
  end

  Leg.hold(barge)
  group.phase = constants.OFFLOAD_GROUP_PHASES.PARKED
end

---Create the bridge once the barge is parked, seaward of the barge lane's shore. A failed create retries next tick.
---@param offloadCtx SBJ__AdminOffloadingContext
---@param group SBJ__OffloadGroup
function AdminSteps.createBridge(offloadCtx, group)
  if group.phase ~= constants.OFFLOAD_GROUP_PHASES.PARKED then
    return
  end

  local _, bargeLane = Lanes.getBeachLane(offloadCtx.lanes, group.bargeLaneId)
  local bridgePoint = AdminQueries.buildParkPoint(offloadCtx.lanes, bargeLane, offloadCtx.adminConfig.bridgeStandoffM)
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
  group.phase = constants.OFFLOAD_GROUP_PHASES.BRIDGED

  offloadCtx.report.add("OK", { ship = group.bargeGuid, event = "bridge_built", bridge = bridge.guid })
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param ships CMO__Unit[]
function AdminSteps.assignROROs(offloadCtx, ships)
  for _, roro in ipairs(AdminQueries.findUnassignedShips(offloadCtx, constants.LANDING_SHIP_NAMES.RORO, ships)) do
    local berth, group = AdminQueries.findShortestBerth(offloadCtx.state)
    if not berth or not group then
      return
    end

    if #AmphibiousLogistics.getCargo(roro) > 0 then
      table.insert(berth.queue, roro.guid)
      offloadCtx.unitMap[roro.guid] = roro

      local waterLane, beachLane = Lanes.getBeachLane(offloadCtx.lanes, berth.beachLaneId)
      local berthPoint = AdminQueries.buildBerthPoint(offloadCtx, beachLane, #berth.queue)
      moveShip(offloadCtx, roro, AdminQueries.buildShipCourse(waterLane, beachLane, berthPoint))

      offloadCtx.report.add("OK", {
        ship = roro.guid,
        event = "roro_queued",
        group = group.bargeGuid,
        beachLane = beachLane.id,
        slot = #berth.queue,
      })
    end
  end
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param group SBJ__OffloadGroup
function AdminSteps.holdArrivedROROs(offloadCtx, group)
  for _, berth in ipairs(group.berths) do
    holdArrivedQueue(offloadCtx, berth)
  end
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param group SBJ__OffloadGroup
function AdminSteps.recallEmptyROROs(offloadCtx, group)
  for i, berth in ipairs(group.berths) do
    if #berth.queue > 0 and #AmphibiousLogistics.getCargo(getFrontRORO(offloadCtx, berth)) == 0 then
      recallFrontRORO(offloadCtx, berth)

      if group.activeBerth == i then
        group.activeBerth = nil
      end
    end
  end
end

---Offload the next vehicles of the front RORO on the active berth.
---The barge deck passes one vehicle width, so one RORO offloads at a time and keeps the deck until its cargo is empty.
---Vehicles of both berths spawn past the land minefield on the barge lane, because the bridge spans the obstacle belt,
---then drive to rally rows spread round-robin over the group lanes.
---@param offloadCtx SBJ__AdminOffloadingContext
---@param group SBJ__OffloadGroup
function AdminSteps.offloadFromActiveBerth(offloadCtx, group)
  if group.phase ~= constants.OFFLOAD_GROUP_PHASES.BRIDGED then
    return
  end

  group.activeBerth = group.activeBerth or selectBerthIndex(offloadCtx, group)
  if not group.activeBerth then
    return
  end

  local roro = getFrontRORO(offloadCtx, group.berths[group.activeBerth])

  for _, item in ipairs(selectCargoItems(roro, offloadCtx.adminConfig.roroBatchSize)) do
    if not offloadItem(offloadCtx, roro, group, item) then
      return
    end
  end
end

return AdminSteps
