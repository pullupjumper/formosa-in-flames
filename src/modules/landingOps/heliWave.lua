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
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

local HeliWave = {}

-- ============================================================================
-- Constants
-- ============================================================================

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

---Lateral direction of each wing, facing the shore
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

-- ============================================================================
-- Candidates
-- ============================================================================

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

-- ============================================================================
-- Routes
-- ============================================================================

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

---Build the inland part of a wing course: along the wing past the shore, then to the wing's landing point.
---Fixed-wing airlifters fly only this part, so it takes the same arguments as buildWingCourse
---@param flightCtx SBJ__AirWaveFlightContext
---@param _ CMO__Location Start position, unused
---@param wing SBJ__HeliWingType
---@return CMO__Waypoint[] course
local function buildInlandCourse(flightCtx, _, wing)
  local frame, center, flightPath = flightCtx.frame, flightCtx.center, flightCtx.flightPath
  local sign = WING_SIGN[wing]
  local centerAlong, centerLateral = LaneGeometry.projectPoint(frame, center)
  local wingLateral = sign * flightPath.wingOffsetM

  return {
    LaneGeometry.buildPoint(frame, flightPath.inlandEntryM, wingLateral),
    LaneGeometry.buildPoint(frame, centerAlong, centerLateral + sign * flightPath.landingSpreadM),
  }
end

---Build the course of one wing: sideways to the wing, then the inland part
---@param flightCtx SBJ__AirWaveFlightContext
---@param startPos CMO__Location
---@param wing SBJ__HeliWingType
---@return CMO__Waypoint[] course
local function buildWingCourse(flightCtx, startPos, wing)
  local startAlong = LaneGeometry.projectPoint(flightCtx.frame, startPos)
  local inland = buildInlandCourse(flightCtx, startPos, wing)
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
    frame = LaneGeometry.buildFrame(Lanes.getPlan(zoneState)),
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

---Calculate the flight time of a wave from its start along the longer wing
---@param flightCtx SBJ__AirWaveFlightContext|nil
---@param start CMO__Unit|nil First mothership or the airfield
---@param buildCourse SBJ__AirWaveCourseBuilder
---@param cruiseSpeedKt number
---@return number # Seconds. 0 when the route cannot be built
local function calculateFlightSec(flightCtx, start, buildCourse, cruiseSpeedKt)
  if not (flightCtx and start) then
    return 0
  end

  local startPos = { latitude = start.latitude, longitude = start.longitude }
  local longestM = 0

  for _, wing in pairs(WING) do
    longestM = math.max(longestM, calculateCourseLengthM(startPos, buildCourse(flightCtx, startPos, wing)))
  end

  return longestM / constants.METERS_PER_NM / cruiseSpeedKt * constants.SECONDS_PER_HOUR
end

-- ============================================================================
-- Wave Launch
-- ============================================================================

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
---@param courseOf fun(aircraft: CMO__Unit, wing: SBJ__HeliWingType): CMO__Waypoint[]
local function launchGroup(group, role, unitMap, courseOf)
  for i, aircraft in ipairs(group) do
    local wing = i % 2 == 1 and WING.LEFT or WING.RIGHT
    unitMap[aircraft.guid] = launchAircraft(aircraft, role, wing, courseOf(aircraft, wing))
  end
end

---Course from the aircraft's own position that climbs to the cruise altitude at its first waypoint
---@param flightCtx SBJ__AirWaveFlightContext
---@param buildCourse SBJ__AirWaveCourseBuilder
---@param cruiseAltitudeM number
---@return fun(aircraft: CMO__Unit, wing: SBJ__HeliWingType): CMO__Waypoint[]
local function buildClimbingCourseOf(flightCtx, buildCourse, cruiseAltitudeM)
  return function(aircraft, wing)
    local course = buildCourse(flightCtx, { latitude = aircraft.latitude, longitude = aircraft.longitude }, wing)
    course[1].desiredAltitude = cruiseAltitudeM

    return course
  end
end

---Launch the next wave from the ready aircraft, or log one HOLD while none is ready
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
  local courseOf = buildClimbingCourseOf(flightCtx, buildWingCourse, heliConfig.transport.cruiseAltitudeM)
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
    courseOf = buildClimbingCourseOf(flightCtx, buildInlandCourse, airliftConfig.cruiseAltitudeM),
    holdReason = "no_loaded_airlifter",
  })

  if not unitMap then
    return hold
  end

  return { tag = "OK", fields = { zone = zone.name, wave = airlift.waveIndex, aircraft = Utils.getCount(unitMap) } }
end

-- ============================================================================
-- Wave Progress
-- ============================================================================

---@param zoneState SBJ__ZoneState
---@param unitMap table<string, SBJ__WaveAircraftState>
---@return table<string, CMO__Unit> # Alive transports indexed by GUID
local function findFlyingTransports(zoneState, unitMap)
  local helis = {}
  for guid, entry in pairs(unitMap) do
    local heli = entry.phase ~= PHASE.RETURNING and TrackedUnits.findUnit(zoneState, guid)
    if heli then
      helis[guid] = heli
    end
  end
  return helis
end

---@param zoneState SBJ__ZoneState
---@param unitMap table<string, SBJ__WaveAircraftState>
---@return boolean # True if no transport of the wave is still in the air
local function isWaveDone(zoneState, unitMap)
  return next(findFlyingTransports(zoneState, unitMap)) == nil
end

---Update one attack helicopter on its way. Near its landing point it joins the CAS mission, which takes over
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

---@param zoneState SBJ__ZoneState
---@param unitMap table<string, SBJ__WaveAircraftState>
local function recallTransports(zoneState, unitMap)
  for guid, heli in pairs(findFlyingTransports(zoneState, unitMap)) do
    CargoRun.recallToBase(heli, unitMap[guid])
  end
end

---@param zoneState SBJ__ZoneState
---@param unitMap table<string, SBJ__WaveAircraftState>
---@param arrivalNm number
local function updateTransports(zoneState, unitMap, arrivalNm)
  for guid, entry in pairs(unitMap) do
    local heli = TrackedUnits.findUnit(zoneState, guid)
    if heli then
      CargoRun.step(heli, entry, entry.landingPoint, arrivalNm)
    end
  end
end

---@param zoneState SBJ__ZoneState
---@param attackHeliMap table<string, SBJ__WaveAircraftState>
---@param casAssignNm number
---@param missionName string
local function updateAttackHelis(zoneState, attackHeliMap, casAssignNm, missionName)
  for guid, entry in pairs(attackHeliMap) do
    local heli = entry.phase == PHASE.ENROUTE and TrackedUnits.findUnit(zoneState, guid)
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
  local isTimedOut = airWave.waveLaunchedAt ~= nil
      and tick.currentTime - airWave.waveLaunchedAt >= tick.heliConfig.waveTimeoutSec
  -- A transport stuck unloading is recalled too, so it cannot block the next wave
  if not isTimedOut or isWaveDone(zoneState, airWave.currentWave) then
    return nil
  end

  recallTransports(zoneState, airWave.currentWave)
  return { tag = "WARN", fields = { zone = zone.name, airWave = airWaveKey, wave = airWave.waveIndex, reason = "wave_timeout" } }
end

---Advance an air wave: update its transports and recall them if the wave timed out. Do nothing if the zone has no such air wave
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

  updateTransports(zoneState, airWave.currentWave, tick.heliConfig[airWaveKey].arrivalNm)
  return recallTimedOutWave(tick, zone, zoneState, airWaveKey)
end

---@param zoneState SBJ__ZoneState
---@param airWave SBJ__AirWaveState|nil
---@return boolean # False if the zone has no such air wave
local function canLaunchNextWave(zoneState, airWave)
  return airWave ~= nil and isWaveDone(zoneState, airWave.currentWave)
      and (airWave.waveIndex > 0 or GameUtils.isAfterStartTime(airWave.launchAt))
end

---@param tick SBJ__HeliWaveTick
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param heliWave SBJ__HeliWaveState
---@return SBJ__LogResult[]|nil # nil when the lanes or the landing zone are missing
local function launchNextWaves(tick, zone, zoneState, heliWave)
  local canLaunchHeli = canLaunchNextWave(zoneState, heliWave.transport)
  local canLaunchAirlift = canLaunchNextWave(zoneState, heliWave.airlift)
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

-- ============================================================================
-- Public API
-- ============================================================================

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
  local flightSec = calculateFlightSec(
    flightCtx,
    findMotherships(zone, tick.ships)[1],
    buildWingCourse,
    tick.heliConfig.transport.cruiseSpeedKt
  )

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
    local airliftFlightSec = calculateFlightSec(flightCtx, airfield, buildInlandCourse, airliftConfig.cruiseSpeedKt)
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

  updateAttackHelis(zoneState, heliWave.attackHelis, heliConfig.attack.casAssignNm, getCasMissionName(zone))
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
