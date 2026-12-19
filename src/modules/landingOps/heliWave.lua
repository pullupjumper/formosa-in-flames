local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local Utils = require("src.utils.utils")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local CargoRun = require("src.modules.landingOps.cargoRun")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local Leg = require("src.modules.landingOps.leg")

local HeliWave = {}

---@enum SBJ__HeliRoleType
local ROLE = {
  TRANSPORT = "transport",
  ATTACK    = "attack",
  AIRLIFT   = "airlift",
}

---@enum SBJ__HeliWingType
local WING = {
  LEFT  = "left",
  RIGHT = "right",
}

---@type table<SBJ__HeliWingType, integer>
local WING_SIGN = {
  [WING.LEFT]  = -1,
  [WING.RIGHT] = 1,
}

---@enum SBJ__HeliPhaseType
local PHASE = {
  ENROUTE   = CargoRun.PHASE.ENROUTE,
  UNLOADING = CargoRun.PHASE.UNLOADING,
  CAS       = "cas",
  RETURNING = CargoRun.PHASE.RETURNING,
}

---@param zone SBJ__OperationalZoneDescriptor
---@param ships CMO__Unit[]
---@return CMO__Unit[]
local function findMotherships(zone, ships)
  local motherships = {}

  for _, ship in ipairs(ships) do
    if constants.MOTHERSHIP_DBID_SET[ship.dbid] and ship:inArea(zone.movement.holdingAreas.mothership) then
      table.insert(motherships, ship)
    end
  end

  return motherships
end

---@param zone SBJ__OperationalZoneDescriptor
---@param motherships CMO__Unit[]
---@return CMO__Unit[] transportHelis
---@return CMO__Unit[] attackHelis
local function findReadyHelis(zone, motherships)
  local transportHelis, attackHelis = {}, {}
  local air = zone.air
  local transportDBID, attackDBID = air.transportHelicopter.dbid, air.attackHelicopter.dbid

  for _, ship in ipairs(motherships) do
    for _, heli in ipairs(CargoRun.findReady(ship, constants.PLATFORM_TYPES.AIRCRAFT, transportDBID)) do
      table.insert(transportHelis, heli)
    end

    local embarked = ship.embarkedUnits and ship.embarkedUnits[constants.PLATFORM_TYPES.AIRCRAFT] or {}
    for _, guid in ipairs(embarked) do
      local heli = GameApi.ScenEdit_GetUnit(guid)
      if heli and heli.readytime_v == 0 and heli.dbid == attackDBID then
        table.insert(attackHelis, heli)
      end
    end
  end

  return transportHelis, attackHelis
end

---@param transportAircraft SBJ__TransportAircraftDescriptor
---@return CMO__Unit[]
local function findReadyAirlifters(transportAircraft)
  local airfield = GameApi.ScenEdit_GetUnit(transportAircraft.guid)
  if not airfield then
    return {}
  end
  return CargoRun.findReady(airfield, constants.PLATFORM_TYPES.AIRCRAFT, transportAircraft.dbid)
end

---@param zone SBJ__OperationalZoneDescriptor
---@return string
local function getCasMissionName(zone)
  return "CAS/HELI/" .. string.upper(zone.name)
end

---@generic T
---@param items T[]
---@param count integer
---@return T[]
local function selectRandom(items, count)
  local pool = {}
  for i, item in ipairs(items) do
    pool[i] = item
  end

  local picks = {}
  while #picks < count and #pool > 0 do
    table.insert(picks, table.remove(pool, math.random(#pool)))
  end
  return picks
end

---@param zone SBJ__OperationalZoneDescriptor
---@return CMO__Location|nil # nil when the zone points cannot be resolved
local function findLandingCenter(zone)
  local points = GameUtils.findAreaLocations(constants.SIDES.RED, zone.air.transportHelicopter.zone)
  if #points == 0 then
    return nil
  end

  local latSum, lonSum = 0, 0
  for _, point in ipairs(points) do
    latSum = latSum + Utils.toNumber(point.latitude)
    lonSum = lonSum + Utils.toNumber(point.longitude)
  end
  return { latitude = latSum / #points, longitude = lonSum / #points }
end

---@param flightCtx SBJ__AirWaveFlightContext
---@param wing SBJ__HeliWingType
---@return CMO__Waypoint[] course
local function buildInlandCourse(flightCtx, wing)
  local frame, center, flightPath = flightCtx.frame, flightCtx.center, flightCtx.flightPath
  local sign = WING_SIGN[wing]
  local centerAlong, centerLateral = LaneGeometry.projectPoint(frame, center)
  local wingLateral = sign * flightPath.wingOffsetM

  return {
    LaneGeometry.buildPoint(frame, flightPath.inlandEntryM, wingLateral),
    LaneGeometry.buildPoint(frame, centerAlong, centerLateral + sign * flightPath.landingSpreadM),
  }
end

---@param flightCtx SBJ__AirWaveFlightContext
---@param startPos CMO__Location
---@param wing SBJ__HeliWingType
---@return CMO__Waypoint[] course
local function buildWingCourse(flightCtx, startPos, wing)
  local startAlong = LaneGeometry.projectPoint(flightCtx.frame, startPos)
  local inland = buildInlandCourse(flightCtx, wing)
  local wingLateral = WING_SIGN[wing] * flightCtx.flightPath.wingOffsetM

  return {
    LaneGeometry.buildPoint(flightCtx.frame, startAlong, wingLateral),
    inland[1],
    inland[2],
  }
end

---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param heliConfig SBJ__HeliWaveConfig
---@return SBJ__AirWaveFlightContext|nil # nil when the landing zone is missing
local function buildFlightContext(zone, zoneState, heliConfig)
  local center = findLandingCenter(zone)
  if not center then
    return nil
  end

  return {
    frame = Lanes.getPlan(zoneState),
    center = center,
    heliConfig = heliConfig,
    flightPath = heliConfig.flightPath,
  }
end

---@param startPos CMO__Location
---@param course CMO__Location[]
---@return number # Meters
local function calculateCourseLengthM(startPos, course)
  local length, previous = 0, startPos
  for _, point in ipairs(course) do
    length = length + LaneGeometry.calculateDistanceM(previous, point)
    previous = point
  end
  return length
end

---@param startPos CMO__Location
---@param buildCourseForWing fun(wing: SBJ__HeliWingType): CMO__Waypoint[]
---@param cruiseSpeedKt number
---@return number # Seconds
local function calculateFlightSec(startPos, buildCourseForWing, cruiseSpeedKt)
  local longestM = 0

  for _, wing in pairs(WING) do
    longestM = math.max(longestM, calculateCourseLengthM(startPos, buildCourseForWing(wing)))
  end

  return longestM / constants.METERS_PER_NM / cruiseSpeedKt * constants.SECONDS_PER_HOUR
end

---@param aircraft CMO__Unit
---@param role SBJ__HeliRoleType
---@param wing SBJ__HeliWingType
---@param course CMO__Waypoint[]
---@return SBJ__WaveAircraftState
local function launchAircraft(aircraft, role, wing, course)
  aircraft:Launch(true)
  Leg.move(aircraft, course)
  aircraft.throttle = constants.THROTTLES.MILITARY
  GameApi.ScenEdit_SetDoctrine({ side = constants.SIDES.RED, guid = aircraft.guid }, { automatic_evasion = false })

  return { role = role, wing = wing, phase = PHASE.ENROUTE, landingPoint = course[#course] }
end

---@param group CMO__Unit[]
---@param role SBJ__HeliRoleType
---@param unitMap table<string, SBJ__WaveAircraftState> Wave units, filled in
---@param courseOf fun(wing: SBJ__HeliWingType, aircraft: CMO__Unit): CMO__Waypoint[]
local function launchGroup(group, role, unitMap, courseOf)
  for i, aircraft in ipairs(group) do
    local wing = i % 2 == 1 and WING.LEFT or WING.RIGHT
    unitMap[aircraft.guid] = launchAircraft(aircraft, role, wing, courseOf(wing, aircraft))
  end
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param airWave SBJ__AirWaveState
---@param wave SBJ__AirWaveLaunch
---@return table<string, SBJ__WaveAircraftState>|nil unitMap Launched wave, nil when no aircraft is ready
---@return SBJ__LogResult|nil hold HOLD result the first time no aircraft is ready
local function launchWave(tick, zone, airWave, wave)
  if #wave.aircraft == 0 then
    if airWave.isWaitingLogged then
      return nil, nil
    end

    airWave.isWaitingLogged = true

    return nil, { tag = "HOLD", fields = { zone = zone.name, reason = wave.holdReason } }
  end

  local unitMap = {}
  launchGroup(selectRandom(wave.aircraft, wave.size), wave.role, unitMap, wave.courseOf)

  airWave.currentWave = unitMap
  airWave.waveIndex = airWave.waveIndex + 1
  airWave.waveLaunchedAt = tick.currentTime
  airWave.isWaitingLogged = false

  return unitMap, nil
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param heliWave SBJ__HeliWaveState
---@param flightCtx SBJ__AirWaveFlightContext
---@return SBJ__LogResult|nil # nil when there is nothing new to report
local function launchHeliWave(tick, zone, heliWave, flightCtx)
  local heliConfig = flightCtx.heliConfig
  local transportHelis, attackHelis = findReadyHelis(zone, findMotherships(zone, tick.ships))

  local function courseOf(wing, aircraft)
    local startPos = { latitude = aircraft.latitude, longitude = aircraft.longitude }
    local course = buildWingCourse(flightCtx, startPos, wing)
    course[1].desiredAltitude = heliConfig.transport.cruiseAltitudeM

    return course
  end

  local unitMap, hold = launchWave(tick, zone, heliWave.transport, {
    aircraft = transportHelis,
    size = heliConfig.transport.waveSize,
    role = ROLE.TRANSPORT,
    courseOf = courseOf,
    holdReason = "no_loaded_transport",
  })

  if not unitMap then
    return hold
  end

  local launchedBefore = Utils.getCount(heliWave.attackHelis)
  local attackHeliNeed = math.max(0, heliConfig.attack.count - launchedBefore)
  launchGroup(selectRandom(attackHelis, attackHeliNeed), ROLE.ATTACK, heliWave.attackHelis, courseOf)

  return {
    tag = "OK",
    fields = {
      zone = zone.name,
      wave = heliWave.transport.waveIndex,
      transports = Utils.getCount(unitMap),
      attackHelis = Utils.getCount(heliWave.attackHelis) - launchedBefore,
    },
  }
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param airlift SBJ__AirWaveState
---@param flightCtx SBJ__AirWaveFlightContext
---@return SBJ__LogResult|nil # nil when there is nothing new to report
local function launchAirliftWave(tick, zone, airlift, flightCtx)
  local airliftConfig = flightCtx.heliConfig.airlift
  local unitMap, hold = launchWave(tick, zone, airlift, {
    aircraft = findReadyAirlifters(zone.air.transportAircraft),
    size = airliftConfig.batchSize,
    role = ROLE.AIRLIFT,
    courseOf = function(wing)
      local course = buildInlandCourse(flightCtx, wing)
      course[1].desiredAltitude = airliftConfig.cruiseAltitudeM

      return course
    end,
    holdReason = "no_loaded_airlifter",
  })

  if not unitMap then
    return hold
  end

  return { tag = "OK", fields = { zone = zone.name, wave = airlift.waveIndex, aircraft = Utils.getCount(unitMap) } }
end

---@param unitMap table<string, SBJ__WaveAircraftState>
---@return table<string, CMO__Unit> # Alive transports indexed by GUID
local function findFlyingTransports(unitMap)
  local helis = {}
  for guid, entry in pairs(unitMap) do
    local heli = entry.phase ~= PHASE.RETURNING and GameApi.ScenEdit_GetUnit(guid)
    if heli then
      helis[guid] = heli
    end
  end

  return helis
end

---@param unitMap table<string, SBJ__WaveAircraftState>
---@return boolean # True if no transport of the wave is still in the air
local function isWaveDone(unitMap)
  return next(findFlyingTransports(unitMap)) == nil
end

---@param heli CMO__Unit
---@param entry SBJ__WaveAircraftState
---@param casAssignNm number
---@param missionName string
local function updateAttackHeli(heli, entry, casAssignNm, missionName)
  if entry.phase == PHASE.ENROUTE and GameUtils.isWithinNm(heli.guid, entry.landingPoint, casAssignNm) then
    heli.course = nil
    GameApi.ScenEdit_AssignUnitToMission(heli.guid, missionName)
    entry.phase = PHASE.CAS
  end
end

---@param unitMap table<string, SBJ__WaveAircraftState>
local function recallTransports(unitMap)
  for guid, heli in pairs(findFlyingTransports(unitMap)) do
    CargoRun.recallToBase(heli, unitMap[guid])
  end
end

---@param unitMap table<string, SBJ__WaveAircraftState>
---@param arrivalNm number
local function updateTransports(unitMap, arrivalNm)
  for guid, entry in pairs(unitMap) do
    local heli = GameApi.ScenEdit_GetUnit(guid)
    if heli then
      CargoRun.step(heli, entry, entry.landingPoint, arrivalNm)
    end
  end
end

---@param attackHeliMap table<string, SBJ__WaveAircraftState>
---@param casAssignNm number
---@param missionName string
local function updateAttackHelis(attackHeliMap, casAssignNm, missionName)
  for guid, entry in pairs(attackHeliMap) do
    local heli = entry.phase == PHASE.ENROUTE and GameApi.ScenEdit_GetUnit(guid)
    if heli then
      updateAttackHeli(heli, entry, casAssignNm, missionName)
    end
  end
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param airWaveKey SBJ__AirWaveKey
---@return SBJ__LogResult|nil # nil when nothing timed out
local function recallTimedOutWave(tick, zone, zoneState, airWaveKey)
  local airWave = zoneState.heliWave[airWaveKey]
  local isTimedOut = airWave.waveLaunchedAt ~= nil and
      tick.currentTime - airWave.waveLaunchedAt >= tick.heliConfig.waveTimeoutSec

  if not isTimedOut or isWaveDone(airWave.currentWave) then
    return nil
  end

  recallTransports(airWave.currentWave)

  return { tag = "WARN", fields = { zone = zone.name, airWave = airWaveKey, wave = airWave.waveIndex, reason = "wave_timeout" } }
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param airWaveKey SBJ__AirWaveKey
---@return SBJ__LogResult|nil # nil when nothing timed out
local function advanceAirWave(tick, zone, zoneState, airWaveKey)
  local airWave = zoneState.heliWave[airWaveKey]
  if not airWave then
    return nil
  end

  updateTransports(airWave.currentWave, tick.heliConfig[airWaveKey].arrivalNm)

  return recallTimedOutWave(tick, zone, zoneState, airWaveKey)
end

---@param airWave SBJ__AirWaveState|nil
---@return boolean # False if the zone has no such air wave
local function canLaunchNextWave(airWave)
  return airWave ~= nil and isWaveDone(airWave.currentWave)
      and (airWave.waveIndex > 0 or GameUtils.isAfterStartTime(airWave.launchAt))
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param heliWave SBJ__HeliWaveState
---@return SBJ__LogResult[]|nil # nil when the lanes or the landing zone are missing
local function launchNextWaves(tick, zone, zoneState, heliWave)
  local canLaunchHeli = canLaunchNextWave(heliWave.transport)
  local canLaunchAirlift = canLaunchNextWave(heliWave.airlift)

  if not (canLaunchHeli or canLaunchAirlift) then
    return {}
  end

  local flightCtx = buildFlightContext(zone, zoneState, tick.heliConfig)
  if not flightCtx then
    return nil
  end

  local results = {}
  if canLaunchHeli then
    results[#results + 1] = launchHeliWave(tick, zone, heliWave, flightCtx)
  end

  if canLaunchAirlift then
    results[#results + 1] = launchAirliftWave(tick, zone, heliWave.airlift, flightCtx)
  end
  return results
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param params SBJ__ZoneTickParams
---@return SBJ__HeliWaveTick
local function buildTick(amphibOps, params)
  return { heliConfig = amphibOps.heliWave, ships = params.ships, currentTime = params.currentTime }
end

---Schedule the first wave when the boat assault begins, and create the zone's CAS mission.
---The wave launches early enough to reach the landing points when the boats reach the shore.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param params SBJ__ZoneTickParams
function HeliWave.schedule(amphibOps, zone, zoneState, params)
  local tick, currentTime = buildTick(amphibOps, params), params.currentTime
  local flightCtx = buildFlightContext(zone, zoneState, tick.heliConfig)
  local boatArrivalAt = AssaultBoat.estimateShoreArrival(amphibOps, zone, zoneState, currentTime)
  local flightSec = 0
  local mothership = findMotherships(zone, tick.ships)[1]

  if flightCtx and mothership then
    local ctx = flightCtx
    local startPos = { latitude = mothership.latitude, longitude = mothership.longitude }
    flightSec = calculateFlightSec(startPos, function(wing)
      return buildWingCourse(ctx, startPos, wing)
    end, tick.heliConfig.transport.cruiseSpeedKt)
  end

  zoneState.heliWave = {
    transport = {
      waveIndex = 0,
      launchAt = math.max(currentTime, boatArrivalAt - flightSec),
      currentWave = {},
    },
    attackHelis = {},
  }

  if zone.air.transportAircraft then
    local airliftConfig = tick.heliConfig.airlift
    local airfield = GameApi.ScenEdit_GetUnit(zone.air.transportAircraft.guid)
    local airliftFlightSec = 0

    if flightCtx and airfield then
      local ctx = flightCtx
      local startPos = { latitude = airfield.latitude, longitude = airfield.longitude }
      airliftFlightSec = calculateFlightSec(startPos, function(wing)
        return buildInlandCourse(ctx, wing)
      end, airliftConfig.cruiseSpeedKt)
    end

    zoneState.heliWave.airlift = {
      waveIndex = 0,
      launchAt = math.max(currentTime, boatArrivalAt + airliftConfig.delaySec - airliftFlightSec),
      currentWave = {},
    }
  end

  GameApi.ScenEdit_AddMission(
    constants.SIDES.RED,
    getCasMissionName(zone),
    "patrol",
    { type = "land", zone = zone.air.attackHelicopter.zone }
  )

  Logger.log(constants.TAGS.AMPHIBIOUS_ASSAULT, LogFormat.line("OK", {
    scope = "heliWave",
    zone = zone.name,
    boatArrivalIn = math.floor(boatArrivalAt - currentTime + 0.5),
    flightSec = math.floor(flightSec + 0.5),
    launchIn = math.floor(zoneState.heliWave.transport.launchAt - currentTime + 0.5),
  }))
end

---Run the helicopter waves of a zone for one tick. Do nothing before the wave plan exists
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param params SBJ__ZoneTickParams
function HeliWave.update(amphibOps, zone, zoneState, params)
  local heliWave = zoneState.heliWave
  if not heliWave then
    return
  end

  local tick = buildTick(amphibOps, params)
  local heliConfig = tick.heliConfig
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "heliWave", "launchWave")

  updateAttackHelis(heliWave.attackHelis, heliConfig.attack.casAssignNm, getCasMissionName(zone))
  report.addAll({ advanceAirWave(tick, zone, zoneState, "transport") })
  report.addAll({ advanceAirWave(tick, zone, zoneState, "airlift") })

  local launchResults = launchNextWaves(tick, zone, zoneState, heliWave)
  if not launchResults then
    report.emit()
    Logger.error(LogFormat.line("ERROR", { scope = "heliWave", zone = zone.name, reason = "landing_geometry_missing" }))

    return
  end

  report.addAll(launchResults)
  report.emit()
end

return HeliWave
