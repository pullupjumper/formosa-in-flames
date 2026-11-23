local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local Breacher = require("src.modules.landingOps.breacher")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Everything about the amphibious combat vehicles (ZBD-05, ZTD-05): ship cargo, spawning and lane courses.
---Limit each zone's living ACVs to the brigade size per type. Release the ACVs in waves.
---Record launched GUIDs at once, so ships that trigger in the same tick share the quota.
local AcvWave = {}

local BREACHER_NAME_SUFFIX = "-BREACH"

---@type {name: string, dbid: number, key: string}[]
local ACV_TYPES = {
  { name = "ZBD-05", dbid = constants.PLATFORMS.ZBD05, key = "zbd05" },
  { name = "ZTD-05", dbid = constants.PLATFORMS.ZTD05, key = "ztd05" },
}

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

---@param zoneState SBJ__ZoneState
---@param guids string[]
---@return integer
local function removeMissingACVs(zoneState, guids)
  local alive = 0
  for i = #guids, 1, -1 do
    if not TrackedUnits.removeMissing(zoneState, guids[i]) then
      alive = alive + 1
    end
  end
  return alive
end

---Calculate the remaining quota for one ACV type. The quota pauses at zero and resumes on losses or timeout
---@param zoneState SBJ__ZoneState
---@param key string ACV type key (zbd05, ztd05)
---@param config SBJ__ACVZoneWaveConfig
---@param currentTime number
---@return integer
local function calculateTypeQuota(zoneState, key, config, currentTime)
  local capacity = config.capacity[key] or 0
  local acv = zoneState.acvWave
  local alive = removeMissingACVs(zoneState, getTypeGuids(acv, key))
  local pausedAt = acv.pausedAt[key]

  if pausedAt then
    local hasLosses = alive < capacity * (1 - config.lossRatio)
    local hasTimedOut = currentTime - pausedAt >= config.holdSec
    if not hasLosses and not hasTimedOut then
      return 0
    end
    acv.pausedAt[key] = nil
  end

  local quota = math.max(math.floor(capacity - alive), 0)
  if quota == 0 then
    acv.pausedAt[key] = currentTime
  end
  return quota
end

---@param waveConfig SBJ__ACVWaveConfig
---@param zone SBJ__OperationalZoneDescriptor
---@return SBJ__ACVZoneWaveConfig
local function buildZoneWaveConfig(waveConfig, zone)
  return {
    capacity = zone.landing.acv.capacity,
    lossRatio = waveConfig.lossRatio,
    holdSec = waveConfig.holdSec,
    hovercraftWaitSec = waveConfig.hovercraftWaitSec,
  }
end

---@param zoneState SBJ__ZoneState
---@param config SBJ__ACVZoneWaveConfig
---@param currentTime number
---@return table<string, integer> # Quota keyed by ACV type key
local function getQuota(zoneState, config, currentTime)
  local quota = {}
  for key in pairs(config.capacity) do
    quota[key] = calculateTypeQuota(zoneState, key, config, currentTime)
  end
  return quota
end

---@param zoneState SBJ__ZoneState
---@param key string ACV type key
---@param guid string
local function addACV(zoneState, key, guid)
  table.insert(getTypeGuids(zoneState.acvWave, key), guid)
end

---Build the per-ACV course callback. It plans a course through the cleared lanes to a parking slot
---and counts the ACV against the wave quota. It falls back to the zone destination when no lane has room.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@return fun(unit: CMO__Unit, acvKey: string): CMO__Location[]|nil, SBJ__RoutePlanResult|nil
local function buildACVRouter(amphibOps, zone, zoneState)
  return function(unit, acvKey)
    addACV(zoneState, acvKey, unit.guid)

    local plan = RoutePlanner.reserveCourse(zoneState, {
      guid = unit.guid,
      launchPos = { latitude = unit.latitude, longitude = unit.longitude },
      routeConfig = amphibOps.route,
    })

    if not plan then
      Logger.warn(LogFormat.line("WARN", { zone = zone.name, unit = unit.guid, reason = "no_cleared_lane_slot" }))
      return zone.landing.acv.destination
    end

    if DebugFlow.isLandingTeleport(amphibOps) then
      DebugFlow.teleport(unit.guid, plan.course[#plan.course])
      return nil, plan
    end

    return plan.course, plan
  end
end

---@param ship CMO__Unit
---@param totalNum number
---@param quota table<string, integer> Remaining quota per ACV type key
---@return SBJ__ACVAllocation[] # Allocation array
local function removeCargoByPriority(ship, totalNum, quota)
  local allocations = {}
  local remaining = totalNum

  for _, acvType in ipairs(ACV_TYPES) do
    if remaining <= 0 then break end
    local num = math.min(remaining, quota[acvType.key] or 0)
    local deleted = AmphibiousLogistics.removeCargo(ship,
      { type = constants.CARGO_TYPES.GROUND_UNIT, num = num, dbid = acvType.dbid })
    if deleted > 0 then
      table.insert(allocations, { acvType = acvType, count = deleted })
      remaining = remaining - deleted
    end
  end

  return allocations
end

---@param acvType SBJ__ACVType
---@param location CMO__Location
---@param routeACV fun(unit: CMO__Unit, acvKey: string): CMO__Waypoint[]|nil, {beachLaneId: string, slot: integer}|nil
---@return SBJ__LogResult # Deferred log result describing the outcome
local function createSingleACV(acvType, location, routeACV)
  local addedUnit = GameApi.ScenEdit_AddUnit({
    side = constants.SIDES.RED,
    type = "Vehicle",
    name = acvType.name,
    dbid = acvType.dbid,
    latitude = location.latitude,
    longitude = location.longitude,
  })

  if not addedUnit then
    return { tag = "FAIL", fields = { unit = acvType.name, reason = "add_unit_failed" } }
  end

  local doctrine = GameApi.ScenEdit_SetDoctrine({ guid = addedUnit.guid }, { automatic_evasion = false })

  if not doctrine then
    return { tag = "FAIL", fields = { unit = acvType.name, reason = "set_doctrine_failed" } }
  end

  addedUnit.throttle = constants.THROTTLES.FULL
  local course, plan = routeACV(addedUnit, acvType.key)
  if course then
    addedUnit.course = course
  end

  return {
    tag = "OK",
    fields = {
      unit = acvType.name,
      guid = addedUnit.guid,
      beachLane = plan and plan.beachLaneId,
      slot = plan and plan.slot,
    }
  }
end

---@param allocations SBJ__ACVAllocation[]
---@param locations CMO__Location[]
---@param routeACV fun(unit: CMO__Unit, acvKey: string): CMO__Location[]|nil, SBJ__RoutePlanResult|nil
---@return integer|nil count ACVs launched, nil when a spawn failed
---@return SBJ__LogResult[] results Deferred log results in emission order
local function createAllocatedACVs(allocations, locations, routeACV)
  local results = {}
  local index = 0

  for _, allocation in ipairs(allocations) do
    for _ = 1, allocation.count do
      index = index + 1
      local result = createSingleACV(allocation.acvType, locations[index], routeACV)
      table.insert(results, result)

      if result.tag == "FAIL" then
        return nil, results
      end
    end
  end

  return index, results
end

---@param params SBJ__ACVDeploymentParams
---@return SBJ__LaunchACVResult
local function spawnACVs(params)
  local ship = params.ship

  local isLoaded, hasQuotaForCargo = false, false
  for _, acvType in ipairs(ACV_TYPES) do
    if AmphibiousLogistics.countCargo(ship, acvType.dbid) > 0 then
      isLoaded = true
      hasQuotaForCargo = hasQuotaForCargo or (params.quota[acvType.key] or 0) > 0
    end
  end

  if not isLoaded then
    return { count = 0, isEmpty = true, isPaused = false }
  end
  if not hasQuotaForCargo or not params.hasEnterableLane then
    return { count = 0, isEmpty = false, isPaused = true }
  end

  local acvLocations = GameUtils.buildLocations({
    initialLocation = { latitude = ship.latitude, longitude = ship.longitude },
    num = params.num,
    bearing = params.bearing,
    distance = params.distance
  })

  local allocations = removeCargoByPriority(ship, params.num, params.quota)
  local count, results = createAllocatedACVs(allocations, acvLocations, params.routeACV)

  local report = LogFormat.report(
    constants.TAGS.AMPHIBIOUS_ASSAULT,
    "zone=" .. params.zoneName .. " ship=" .. (ship.name or ship.guid),
    "Launch ACV")
  report.addAll(results)
  report.emit()

  return { count = count, isEmpty = false, isPaused = false }
end

---Release the breacher seats marked aboard a ship, ahead of any other ACV and outside the wave quota.
---A seat with no ZBD-05 left aboard is lost
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ship CMO__Unit
local function releaseBreachers(amphibOps, zone, zoneState, ship)
  local seats = Breacher.takeSeats(zoneState, ship.guid)
  if #seats == 0 then
    return
  end

  local zbd05 = ACV_TYPES[1]
  local breacherType = { name = zbd05.name .. BREACHER_NAME_SUFFIX, dbid = zbd05.dbid, key = zbd05.key }
  local deleted = AmphibiousLogistics.removeCargo(ship,
    { type = constants.CARGO_TYPES.GROUND_UNIT, num = #seats, dbid = zbd05.dbid })
  local locations = GameUtils.buildLocations({
    initialLocation = { latitude = ship.latitude, longitude = ship.longitude },
    num = deleted,
    bearing = zone.heading,
    distance = amphibOps.acvWave.spacingNm,
  })

  local report = LogFormat.report(
    constants.TAGS.AMPHIBIOUS_ASSAULT,
    "zone=" .. zone.name .. " ship=" .. (ship.name or ship.guid),
    "Launch breachers")
  for i = 1, deleted do
    local seat = seats[i]
    report.addAll({ createSingleACV(breacherType, locations[i], function(unit, acvKey)
      addACV(zoneState, acvKey, unit.guid)
      return Breacher.launch(amphibOps, zoneState, unit, seat), { beachLaneId = seat.beachLaneId, slot = seat.slot }
    end) })
  end
  if deleted < #seats then
    report.add("WARN", { reason = "breacher_cargo_short", seats = #seats, launched = deleted })
  end
  report.emit()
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

---Release the ship's breachers, then one batch of ACVs within the zone's wave quota.
---Each ACV gets a course through the cleared lanes and counts against the quota at once.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param launch {ship: CMO__Unit, currentTime: number} Ship to release from and the tick time
---@return SBJ__LaunchACVResult|nil # nil when the ship is missing or destroyed
local function release(amphibOps, zone, zoneState, launch)
  local ship = launch.ship
  if not ship or ship.IsDestroyed then return end

  releaseBreachers(amphibOps, zone, zoneState, ship)
  return spawnACVs({
    hasEnterableLane = RoutePlanner.hasEnterableLane(zoneState),
    zoneName = zone.name,
    ship = ship,
    num = amphibOps.acvWave.launchBatchSize,
    bearing = zone.heading,
    distance = amphibOps.acvWave.spacingNm,
    quota = getQuota(
      zoneState,
      buildZoneWaveConfig(amphibOps.acvWave, zone),
      launch.currentTime
    ),
    routeACV = buildACVRouter(amphibOps, zone, zoneState),
  })
end

---@param ship CMO__Unit
---@return boolean # True if ship is a ferry or LST
local function isFerryOrLST(ship)
  return FERRY_OR_LST_DBIDS[ship.dbid] == true or ship.name == constants.LANDING_SHIP_NAMES.FERRY
end

---@param zoneState SBJ__ZoneState
---@param ships CMO__SideUnit[]
---@return CMO__Unit[] # Ferries and LSTs sent to a launch station of the zone
local function findLaunchShips(zoneState, ships)
  local launchShips = {}
  for _, u in ipairs(ships) do
    local ship = zoneState.launchStations[u.guid] and GameApi.ScenEdit_GetUnit(u.guid)
    if ship and isFerryOrLST(ship) then
      table.insert(launchShips, ship)
    end
  end
  return launchShips
end

---@param ship CMO__Unit
local function holdInPlace(ship)
  ship.course = nil
  ship.manualSpeed = 0
  ship.holdposition = true
end

---@param zone SBJ__OperationalZoneDescriptor
---@param ship CMO__Unit
local function returnToBase(zone, ship)
  local hosted = GameApi.ScenEdit_HostUnitToParent({
    HostedUnitNameOrID = ship.guid,
    SelectedBaseNameOrID = zone.movement.baseGUID
  })

  if hosted then
    ship.holdposition = false
    ship:RTB(true)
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
  local config = buildZoneWaveConfig(amphibOps.acvWave, zone)
  local acv = zoneState.acvWave
  if acv.isFirstWaveFull then
    return true
  end

  acv.waitStartedAt = acv.waitStartedAt or currentTime
  if currentTime - acv.waitStartedAt >= config.hovercraftWaitSec then
    acv.isFirstWaveFull = true
    return true
  end

  for key, capacity in pairs(config.capacity) do
    if removeMissingACVs(zoneState, getTypeGuids(acv, key)) < capacity then
      return false
    end
  end

  acv.isFirstWaveFull = true
  return true
end

---@param zoneState SBJ__ZoneState
---@param ships CMO__SideUnit[]
---@return boolean # True if a ferry or LST sent to a launch station still holds ZBD/ZTD cargo
function AcvWave.hasUnreleasedACV(zoneState, ships)
  for _, ship in ipairs(findLaunchShips(zoneState, ships)) do
    if hasCargo(ship) then return true end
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
    if GameUtils.isWithinNm(ship.guid, zoneState.launchStations[ship.guid], arrivalNm) then
      holdInPlace(ship)
      local result = release(amphibOps, zone, zoneState, { ship = ship, currentTime = params.currentTime })

      if result and result.isEmpty then
        returnToBase(zone, ship)
      end
    end
  end
end

return AcvWave
