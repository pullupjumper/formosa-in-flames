local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local Leg = require("src.modules.landingOps.leg")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Everything about the amphibious combat vehicles (ZBD-05, ZTD-05): ship cargo, spawning and lane courses.
---Limit each zone's living ACVs to the brigade size per type. Release the ACVs in waves.
---Record launched GUIDs at once, so ships that trigger in the same tick share the quota.
---Breacher ZBD-05s get seats marked aboard the ships and leave ahead of the wave. A seat sunk with its ship
---or a breacher killed is never replaced.
local AcvWave = {}

---@enum SBJ__BreacherPhaseType
AcvWave.BREACHER_PHASE = {
  TO_SHORE = "toShore",
  TO_FRONT = "toFront",
}

local BREACHER_PHASE = AcvWave.BREACHER_PHASE

local BREACHER_NAME_SUFFIX = "-BREACH"

---@type SBJ__ACVType
local ZBD05 = { name = "ZBD-05", dbid = constants.PLATFORMS.ZBD05, key = "zbd05" }
---@type SBJ__ACVType
local ZTD05 = { name = "ZTD-05", dbid = constants.PLATFORMS.ZTD05, key = "ztd05" }
---@type SBJ__ACVType
local BREACHER_TYPE = { name = ZBD05.name .. BREACHER_NAME_SUFFIX, dbid = ZBD05.dbid, key = ZBD05.key }

---Cargo is released in this order
---@type SBJ__ACVType[]
local ACV_TYPES = { ZBD05, ZTD05 }

AcvWave.ACV_TYPES = ACV_TYPES

---@type table<number, boolean>
local FERRY_OR_LST_DBIDS = {
  [constants.PLATFORMS.TYPE_071]    = true,
  [constants.PLATFORMS.TYPE_072III] = true,
  [constants.PLATFORMS.TYPE_072A]   = true,
  [constants.PLATFORMS.TYPE_073A]   = true,
}

---@param acv SBJ__ACVWaveState
---@param key string ACV type key (zbd05, ztd05)
---@return string[] # Launched GUIDs of the type, created empty on first use
local function getTypeGuids(acv, key)
  acv.guids[key] = acv.guids[key] or {}
  return acv.guids[key]
end

---Calculate the remaining quota per ACV type. A type pauses at zero and resumes on losses or timeout
---@param zoneState SBJ__ZoneState
---@param capacity table<string, integer> Alive cap per ACV type key
---@param waveConfig SBJ__ACVWaveConfig
---@param currentTime number
---@return table<string, integer> # Quota keyed by ACV type key
local function getQuota(zoneState, capacity, waveConfig, currentTime)
  local acv = zoneState.acvWave
  local quota = {}

  for key, typeCapacity in pairs(capacity) do
    local alive = #getTypeGuids(acv, key)
    local pausedAt = acv.pausedAt[key]
    local isHeld = false

    if pausedAt then
      local hasLosses = alive < typeCapacity * (1 - waveConfig.lossRatio)
      local hasTimedOut = currentTime - pausedAt >= waveConfig.holdSec
      isHeld = not hasLosses and not hasTimedOut

      if not isHeld then
        acv.pausedAt[key] = nil
      end
    end

    quota[key] = isHeld and 0 or math.max(math.floor(typeCapacity - alive), 0)
    if not isHeld and quota[key] == 0 then
      acv.pausedAt[key] = currentTime
    end
  end

  return quota
end

---@param zoneState SBJ__ZoneState
---@param key string ACV type key
---@param guid string
local function addACV(zoneState, key, guid)
  table.insert(getTypeGuids(zoneState.acvWave, key), guid)
end

---Send a regular ACV through the cleared lanes to a parking slot. It falls back to the zone destination
---when no lane has room.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param unit CMO__Unit
---@return SBJ__RoutePlanResult|nil # Lane plan, nil when the ACV went to the zone destination
local function routeACV(amphibOps, zone, zoneState, unit)
  local plan = RoutePlanner.reserveCourse(zoneState, {
    guid = unit.guid,
    launchPos = { latitude = unit.latitude, longitude = unit.longitude },
    routeConfig = amphibOps.route,
  })
  if not plan then
    Logger.warn(LogFormat.line("WARN", { zone = zone.name, unit = unit.guid, reason = "no_cleared_lane_slot" }))
    Leg.move(unit, zone.landing.acv.destination)

    return nil
  end

  Leg.move(unit, plan.course, { isTeleport = DebugFlow.isLandingTeleport(amphibOps) })

  return plan
end

---@param ship CMO__Unit
---@param totalNum number
---@param quota table<string, integer> Remaining quota per ACV type key
---@return SBJ__ACVAllocation[] # Allocation array
local function removeCargoByPriority(ship, totalNum, quota)
  local allocations = {}
  local remaining = totalNum

  for _, acvType in ipairs(ACV_TYPES) do
    if remaining <= 0 then
      break
    end

    local num = math.min(remaining, quota[acvType.key] or 0)
    local deleted = AmphibiousLogistics.removeCargo(ship, {
      type = constants.CARGO_TYPES.GROUND_UNIT,
      num = num,
      dbid = acvType.dbid
    })

    if deleted > 0 then
      table.insert(allocations, { acvType = acvType, count = deleted })
      remaining = remaining - deleted
    end
  end

  return allocations
end

---@param acvType SBJ__ACVType
---@param location CMO__Location
---@return CMO__Unit|nil unit The spawned ACV, nil when the spawn failed
---@return SBJ__LogResult|nil failure
local function spawnACV(acvType, location)
  local addedUnit = GameApi.ScenEdit_AddUnit({
    side = constants.SIDES.RED,
    type = "Vehicle",
    name = acvType.name,
    dbid = acvType.dbid,
    latitude = location.latitude,
    longitude = location.longitude,
  })
  if not addedUnit then
    return nil, { tag = "FAIL", fields = { unit = acvType.name, reason = "add_unit_failed" } }
  end

  local doctrine = GameApi.ScenEdit_SetDoctrine({ guid = addedUnit.guid }, { automatic_evasion = false })
  if not doctrine then
    return nil, { tag = "FAIL", fields = { unit = acvType.name, reason = "set_doctrine_failed" } }
  end

  addedUnit.throttle = constants.THROTTLES.FULL

  return addedUnit
end

---@param acvType SBJ__ACVType
---@param unit CMO__Unit
---@param beachLaneId string|nil
---@param slot integer|nil
---@return SBJ__LogResult
local function launchedResult(acvType, unit, beachLaneId, slot)
  return { tag = "OK", fields = { unit = acvType.name, guid = unit.guid, beachLane = beachLaneId, slot = slot } }
end

---@param ship CMO__Unit
---@return boolean # True if some ACV cargo is left aboard
local function hasCargo(ship)
  for _, acvType in ipairs(ACV_TYPES) do
    if AmphibiousLogistics.countCargo(ship, acvType.dbid) > 0 then
      return true
    end
  end

  return false
end

---@param ship CMO__Unit
---@param quota table<string, integer> Remaining quota per ACV type key
---@return boolean # True if the wave quota admits some type the ship carries
local function hasQuotaForCargo(ship, quota)
  for _, acvType in ipairs(ACV_TYPES) do
    if (quota[acvType.key] or 0) > 0 and AmphibiousLogistics.countCargo(ship, acvType.dbid) > 0 then
      return true
    end
  end

  return false
end

---@param zone SBJ__OperationalZoneDescriptor
---@param frame SBJ__LaneFrame
---@param ships CMO__Unit[]
---@return {guid: string, lateral: number, capacity: integer}[]
local function findBreacherCarriers(zone, frame, ships)
  local holdingAreas = zone.movement.holdingAreas
  local carriers = {}

  for _, ship in ipairs(ships) do
    if (ship:inArea(holdingAreas.deployLine) or ship:inArea(holdingAreas.mothership)) then
      local capacity = AmphibiousLogistics.countCargo(ship, constants.PLATFORMS.ZBD05)
      if capacity > 0 then
        local _, lateral = LaneGeometry.projectPoint(frame, ship)
        table.insert(carriers, { guid = ship.guid, lateral = lateral, capacity = capacity })
      end
    end
  end

  return carriers
end

---@param carriers {guid: string, lateral: number, capacity: integer}[]
---@param lateral number
---@return {guid: string, lateral: number, capacity: integer}|nil # Nearest carrier with a ZBD-05 left
local function selectNearestCarrier(carriers, lateral)
  local best

  for _, carrier in ipairs(carriers) do
    if carrier.capacity > 0 and (not best or math.abs(carrier.lateral - lateral) < math.abs(best.lateral - lateral)) then
      best = carrier
    end
  end

  return best
end

---@param zoneState SBJ__ZoneState
---@param beachLaneId string
---@return {unit: CMO__Unit, entry: SBJ__BreacherState}[] # Living breachers of the lane
local function findLaneBreachers(zoneState, beachLaneId)
  local found = {}

  for guid, entry in pairs(zoneState.breachers) do
    local unit = entry.beachLaneId == beachLaneId and TrackedUnits.findUnit(zoneState, guid)
    if unit then
      table.insert(found, { unit = unit, entry = entry })
    end
  end

  return found
end

---Send a freshly spawned breacher to its lane and record it
---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param unit CMO__Unit
---@param seat SBJ__BreacherSeat
local function launchBreacher(amphibOps, zoneState, unit, seat)
  local course = RoutePlanner.reserveBreacherCourse(zoneState, seat, {
    guid = unit.guid,
    launchPos = { latitude = unit.latitude, longitude = unit.longitude },
    routeConfig = amphibOps.route,
  })
  local _, beachLane = Lanes.getBeachLane(Lanes.getPlan(zoneState), seat.beachLaneId)
  zoneState.breachers[unit.guid] = {
    beachLaneId = seat.beachLaneId,
    slot = seat.slot,
    phase = beachLane.phase == constants.BEACH_LANE_PHASES.BLOCKED and BREACHER_PHASE.TO_SHORE or BREACHER_PHASE.TO_FRONT,
  }

  Leg.move(unit, course, { isTeleport = DebugFlow.isLandingTeleport(amphibOps) })
end

---Release the breacher seats marked aboard a ship, ahead of any other ACV and outside the wave quota.
---A seat with no ZBD-05 left aboard is lost
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ship CMO__Unit
local function releaseBreachers(amphibOps, zone, zoneState, ship)
  local seats = zoneState.breacherSeats[ship.guid] or {}
  zoneState.breacherSeats[ship.guid] = nil

  if #seats == 0 then
    return
  end

  local deleted = AmphibiousLogistics.removeCargo(ship, {
    type = constants.CARGO_TYPES.GROUND_UNIT,
    num = #seats,
    dbid = ZBD05.dbid
  })
  local locations = GameUtils.buildLocations({
    initialLocation = { latitude = ship.latitude, longitude = ship.longitude },
    num = deleted,
    bearing = zone.heading,
    distance = amphibOps.acvWave.spacingNm,
  })

  local report = LogFormat.report(
    constants.TAGS.AMPHIBIOUS_ASSAULT,
    "zone=" .. zone.name .. " ship=" .. (ship.name or ship.guid),
    "Launch breachers"
  )

  for i = 1, deleted do
    local seat = seats[i]
    local unit, failure = spawnACV(BREACHER_TYPE, locations[i])

    if unit then
      addACV(zoneState, BREACHER_TYPE.key, unit.guid)
      launchBreacher(amphibOps, zoneState, unit, seat)
      report.addAll({ launchedResult(BREACHER_TYPE, unit, seat.beachLaneId, seat.slot) })
    else
      report.addAll({ failure })
    end
  end

  if deleted < #seats then
    report.add("WARN", { reason = "breacher_cargo_short", seats = #seats, launched = deleted })
  end

  report.emit()
end

---Launch one batch of ACVs from a ship within the wave quota. Each ACV counts against the quota at once.
---A failed spawn stops the batch.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param batch {ship: CMO__Unit, quota: table<string, integer>} Ship to launch from and the remaining quota per ACV type key
local function launchBatch(amphibOps, zone, zoneState, batch)
  local ship, quota = batch.ship, batch.quota
  local batchSize = amphibOps.acvWave.launchBatchSize
  local locations = GameUtils.buildLocations({
    initialLocation = { latitude = ship.latitude, longitude = ship.longitude },
    num = batchSize,
    bearing = zone.heading,
    distance = amphibOps.acvWave.spacingNm,
  })
  local launchTypes = {}

  for _, allocation in ipairs(removeCargoByPriority(ship, batchSize, quota)) do
    for _ = 1, allocation.count do
      table.insert(launchTypes, allocation.acvType)
    end
  end

  local report = LogFormat.report(
    constants.TAGS.AMPHIBIOUS_ASSAULT,
    "zone=" .. zone.name .. " ship=" .. (ship.name or ship.guid),
    "Launch ACV"
  )

  for i, acvType in ipairs(launchTypes) do
    local unit, failure = spawnACV(acvType, locations[i])
    if not unit then
      report.addAll({ failure })
      break
    end

    addACV(zoneState, acvType.key, unit.guid)
    local plan = routeACV(amphibOps, zone, zoneState, unit)
    report.addAll({ launchedResult(acvType, unit, plan and plan.beachLaneId, plan and plan.slot) })
  end

  report.emit()
end

---Release the ship's breachers, then one batch of ACVs within the zone's wave quota.
---A batch waits while no lane takes it or the quota is spent.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param launch {ship: CMO__Unit, currentTime: number} Ship to release from and the tick time
---@return boolean isEmpty True if the ship held no ACV cargo before the batch
local function release(amphibOps, zone, zoneState, launch)
  local ship = launch.ship
  releaseBreachers(amphibOps, zone, zoneState, ship)

  local hasLane = RoutePlanner.hasEnterableLane(zoneState)
  local quota = getQuota(zoneState, zone.landing.acv.capacity, amphibOps.acvWave, launch.currentTime)

  if not hasCargo(ship) then
    return true
  end

  if hasLane and hasQuotaForCargo(ship, quota) then
    launchBatch(amphibOps, zone, zoneState, { ship = ship, quota = quota })
  end

  return false
end

---@param ship CMO__Unit
---@return boolean # True if ship is a ferry or LST
local function isFerryOrLST(ship)
  return FERRY_OR_LST_DBIDS[ship.dbid] == true or ship.name == constants.LANDING_SHIP_NAMES.FERRY
end

---@param zoneState SBJ__ZoneState
---@param ships CMO__Unit[]
---@return CMO__Unit[] # Ferries and LSTs sent to a launch station of the zone
local function findLaunchShips(zoneState, ships)
  local launchShips = {}

  for _, ship in ipairs(ships) do
    if zoneState.launchStations[ship.guid] and isFerryOrLST(ship) then
      table.insert(launchShips, ship)
    end
  end

  return launchShips
end

---@param zone SBJ__OperationalZoneDescriptor
---@param ship CMO__Unit
local function recallShip(zone, ship)
  local hosted = GameApi.ScenEdit_HostUnitToParent({
    HostedUnitNameOrID = ship.guid,
    SelectedBaseNameOrID = zone.movement.baseGUID
  })
  if hosted then
    Leg.recall(ship, zone.landing.lst.speed)
  end
end

---Mark breacher seats aboard the ships once, breachersPerLane per beach lane. Each seat goes to the ship
---nearest the lane by lateral position that still carries a ZBD-05. A lane left without a seat is sealed at once.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ships CMO__Unit[]
function AcvWave.assignBreacherSeats(amphibOps, zone, zoneState, ships)
  local lanes = Lanes.getPlan(zoneState)
  local frame = LaneGeometry.buildFrame(lanes)
  local carriers = findBreacherCarriers(zone, frame, ships)
  local perLane = amphibOps.landMine.breachersPerLane
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Mark breachers")
  local seated, wanted = 0, 0
  zoneState.breacherSeats = {}
  zoneState.breachers = {}

  Lanes.forEachBeachLane(lanes, function(beachLane)
    local _, lateral = LaneGeometry.projectPoint(frame, beachLane.endPoint)
    beachLane.breacherSlots = 0

    for slot = 1, perLane do
      local carrier = selectNearestCarrier(carriers, lateral)
      if not carrier then
        break
      end

      carrier.capacity = carrier.capacity - 1
      zoneState.breacherSeats[carrier.guid] = zoneState.breacherSeats[carrier.guid] or {}
      table.insert(zoneState.breacherSeats[carrier.guid], { beachLaneId = beachLane.id, slot = slot })
      beachLane.breacherSlots = slot
      report.add("OK", { beachLane = beachLane.id, slot = slot, ship = carrier.guid })
    end

    seated, wanted = seated + beachLane.breacherSlots, wanted + perLane

    if beachLane.breacherSlots == 0 then
      beachLane.phase = constants.BEACH_LANE_PHASES.SEALED

      report.add("WARN", { beachLane = beachLane.id, event = "sealed" })
    end
  end)

  if seated < wanted then
    report.add("WARN", { reason = "breachers_short", breachers = seated, wanted = wanted })
  end

  report.emit()
end

---@param zoneState SBJ__ZoneState
---@param beachLaneId string
---@return boolean # True if a breacher of the lane is still alive ashore
function AcvWave.hasLaneBreachers(zoneState, beachLaneId)
  return #findLaneBreachers(zoneState, beachLaneId) > 0
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param phase SBJ__BreacherPhaseType toShore: at S_lane; toFront: at its slot at the minefield front
---@return boolean # True if a breacher of the lane in this phase has reached its point
function AcvWave.isBreacherAt(amphibOps, zoneState, beachLane, phase)
  for _, breacher in ipairs(findLaneBreachers(zoneState, beachLane.id)) do
    local entry = breacher.entry
    if entry.phase == phase then
      local point = phase == BREACHER_PHASE.TO_SHORE and beachLane.shorePoint or
          RoutePlanner.buildSlotPoint(beachLane, entry.slot, amphibOps.route)
      if Leg.isAt(breacher.unit, point, amphibOps.route.arrivalNm) then
        return true
      end
    end
  end

  return false
end

---Send the lane's breachers waiting at S_lane on to their slots at the minefield front
---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
function AcvWave.sendBreachersToFront(amphibOps, zoneState, beachLane)
  for _, breacher in ipairs(findLaneBreachers(zoneState, beachLane.id)) do
    local entry = breacher.entry
    if entry.phase == BREACHER_PHASE.TO_SHORE then
      local slotPoint = RoutePlanner.buildSlotPoint(beachLane, entry.slot, amphibOps.route)
      entry.phase = BREACHER_PHASE.TO_FRONT

      Leg.move(breacher.unit, { beachLane.shorePoint, slotPoint }, {
        isTeleport = DebugFlow.isLandingTeleport(amphibOps),
      })
    end
  end
end

---Check if the first ACV wave is full. This lets hovercraft go.
---The wait starts at the first call. The result stays true after it becomes true.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param currentTime number
---@return boolean # True once the first wave filled every type or the wait timed out
function AcvWave.isFirstWaveFull(amphibOps, zone, zoneState, currentTime)
  local acv = zoneState.acvWave

  if acv.isFirstWaveFull then
    return true
  end

  acv.waitStartedAt = acv.waitStartedAt or currentTime
  if currentTime - acv.waitStartedAt >= amphibOps.acvWave.hovercraftWaitSec then
    acv.isFirstWaveFull = true
    return true
  end

  for key, capacity in pairs(zone.landing.acv.capacity) do
    if #getTypeGuids(acv, key) < capacity then
      return false
    end
  end

  acv.isFirstWaveFull = true

  return true
end

---@param zoneState SBJ__ZoneState
---@param ships CMO__Unit[]
---@return boolean # True if a ferry or LST sent to a launch station still holds ZBD/ZTD cargo
function AcvWave.hasUnreleasedACV(zoneState, ships)
  for _, ship in ipairs(findLaunchShips(zoneState, ships)) do
    if hasCargo(ship) then
      return true
    end
  end

  return false
end

---Release one batch from every ferry and LST that reached its launch station, and hold it there.
---A ship still sailing to its station keeps its ACVs. Arrival is read from the range alone, like the ROROs.
---A paused wave leaves the ship waiting at its station. An empty ship returns to base.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param params SBJ__ZoneTickParams
function AcvWave.update(amphibOps, zone, zoneState, params)
  local arrivalNm = amphibOps.acvWave.shipArrivalNm

  for _, ship in ipairs(findLaunchShips(zoneState, params.ships)) do
    local station = zoneState.launchStations[ship.guid]
    if Leg.isAt(ship, station, arrivalNm) then
      Leg.hold(ship)

      local isEmpty = release(amphibOps, zone, zoneState, { ship = ship, currentTime = params.currentTime })
      if isEmpty then
        recallShip(zone, ship)
      end
    elseif hasCargo(ship) then
      Leg.logMissedArrival(ship, station)
    end
  end
end

return AcvWave
