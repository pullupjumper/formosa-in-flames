local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Leg = require("src.modules.landingOps.leg")
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Breacher ZBD-05s and beach lane progress: seats marked aboard ships, obstacle breaching by the lane's boat or breacher,
---and land mine clearing.
---A seat sunk with its ship or a breacher killed is never replaced. A lane that loses every breacher before it opens is sealed.
local Breacher = {}

-- ============================================================================
-- Constants
-- ============================================================================

---@enum SBJ__BreacherPhaseType
local PHASE = {
  TO_SHORE = "toShore",
  TO_FRONT = "toFront",
}

local LANE_PHASES = constants.BEACH_LANE_PHASES

-- ============================================================================
-- Helpers
-- ============================================================================

---@param zoneState SBJ__ZoneState
---@param fn fun(beachLane: SBJ__BeachLaneEntry)
local function forEachBeachLane(zoneState, fn)
  for _, waterLane in ipairs(zoneState.lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      fn(beachLane)
    end
  end
end

---@param zone SBJ__OperationalZoneDescriptor
---@param frame SBJ__LaneFrame
---@param ships CMO__Unit[]
---@return {guid: string, lateral: number, capacity: integer}[]
local function findCarriers(zone, frame, ships)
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

---@param breachers {unit: CMO__Unit, entry: SBJ__BreacherState}[]
---@param phase SBJ__BreacherPhaseType
---@param point fun(entry: SBJ__BreacherState): CMO__Location
---@param arrivalNm number
---@return boolean # True if a breacher with this phase is at its point
local function hasArrived(breachers, phase, point, arrivalNm)
  for _, breacher in ipairs(breachers) do
    if breacher.entry.phase == phase then
      if Leg.isAt(breacher.unit, point(breacher.entry), arrivalNm) then
        return true
      end
    end
  end

  return false
end

---Run a lane timer that counts only while a breacher is on site. Leaving the site resets it
---@param beachLane SBJ__BeachLaneEntry
---@param key string Field of the lane holding the start time
---@param isOnSite boolean
---@param params {currentTime: number, durationSec: number}
---@return boolean # True once the timer has run for durationSec
local function runSiteTimer(beachLane, key, isOnSite, params)
  if not isOnSite then
    beachLane[key] = nil
    return false
  end

  beachLane[key] = beachLane[key] or params.currentTime
  return params.currentTime - beachLane[key] >= params.durationSec
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param breachers {unit: CMO__Unit, entry: SBJ__BreacherState}[]
---@param beachLane SBJ__BeachLaneEntry
local function sendToFront(amphibOps, breachers, beachLane)
  for _, breacher in ipairs(breachers) do
    local entry = breacher.entry
    if entry.phase == PHASE.TO_SHORE then
      local slotPoint = RoutePlanner.buildSlotPoint(beachLane, entry.slot, amphibOps.route)
      entry.phase = PHASE.TO_FRONT

      if DebugFlow.isLandingTeleport(amphibOps) then
        Leg.jump(breacher.unit, slotPoint)
      else
        Leg.move(breacher.unit, { beachLane.shorePoint, slotPoint })
      end
    end
  end
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param beachLane SBJ__BeachLaneEntry
---@param tick {currentTime: number, landedLaneIdSet: table<string, true>} landedLaneIdSet: beach lanes with a landed boat
---@return string|nil # Event to log for the lane, nil when nothing changed
local function updateLane(amphibOps, zoneState, beachLane, tick)
  local currentTime = tick.currentTime
  local breachers = findLaneBreachers(zoneState, beachLane.id)
  local arrivalNm = amphibOps.route.arrivalNm

  if #breachers == 0 and not RoutePlanner.findLanesAwaitingBreachers(zoneState)[beachLane.id] then
    beachLane.phase = LANE_PHASES.SEALED
    return "sealed"
  end

  if beachLane.phase == LANE_PHASES.BLOCKED then
    local handler = function()
      return beachLane.shorePoint
    end
    local isOnSite = tick.landedLaneIdSet[beachLane.id] or hasArrived(breachers, PHASE.TO_SHORE, handler, arrivalNm)
    local isFastForward = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING)
    local isExceeded = runSiteTimer(beachLane, "obstacleStartedAt", isOnSite, {
      currentTime = currentTime,
      durationSec = isFastForward and 0 or amphibOps.obstacle.clearSec
    })

    if isExceeded then
      ObstacleClearing.clearLane(zoneState, beachLane)
      sendToFront(amphibOps, breachers, beachLane)
      return "obstacle_cleared"
    end
  elseif beachLane.phase == LANE_PHASES.OBSTACLE_CLEARED then
    local handler = function(entry)
      return (RoutePlanner.buildSlotPoint(beachLane, entry.slot, amphibOps.route))
    end
    local isOnSite = hasArrived(breachers, PHASE.TO_FRONT, handler, arrivalNm)
    local isExceeded = runSiteTimer(beachLane, "mineClearStartedAt", isOnSite, {
      currentTime = currentTime,
      durationSec = amphibOps.landMine.clearSec
    })

    if isExceeded then
      beachLane.phase = LANE_PHASES.OPEN
      return "mines_cleared"
    end
  end

  return nil
end

-- ============================================================================
-- Public API
-- ============================================================================

---Mark breacher seats aboard the ships once, breachersPerLane per beach lane. Each seat goes to the ship
---nearest the lane by lateral position that still carries a ZBD-05. A lane left without a seat is sealed at once.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ships CMO__Unit[]
---@return boolean # True once seats are marked, false when the zone has no lanes
function Breacher.assignSeats(amphibOps, zone, zoneState, ships)
  if not zoneState.lanes then
    return false
  end

  local frame = LaneGeometry.buildFrame(zoneState.lanes)
  local carriers = findCarriers(zone, frame, ships)
  local perLane = amphibOps.landMine.breachersPerLane
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Mark breachers")
  local seated, wanted = 0, 0
  zoneState.breacherSeats = {}
  zoneState.breachers = {}

  forEachBeachLane(zoneState, function(beachLane)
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
      beachLane.phase = LANE_PHASES.SEALED

      report.add("WARN", { beachLane = beachLane.id, event = "sealed" })
    end
  end)

  if seated < wanted then
    report.add("WARN", { reason = "breachers_short", breachers = seated, wanted = wanted })
  end

  report.emit()

  return true
end

---Take the breacher seats marked aboard a ship. The ship releases them before any other ACV
---@param zoneState SBJ__ZoneState
---@param shipGuid string
---@return SBJ__BreacherSeat[]
function Breacher.takeSeats(zoneState, shipGuid)
  local seats = zoneState.breacherSeats[shipGuid] or {}
  zoneState.breacherSeats[shipGuid] = nil

  return seats
end

---Send a freshly spawned breacher to its lane and record it. A breacher whose lane is unknown stays where it is
---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param unit CMO__Unit
---@param seat SBJ__BreacherSeat
function Breacher.launch(amphibOps, zoneState, unit, seat)
  local course = RoutePlanner.reserveBreacherCourse(zoneState, seat, {
    guid = unit.guid,
    launchPos = { latitude = unit.latitude, longitude = unit.longitude },
    routeConfig = amphibOps.route,
  })
  if not course then
    return
  end

  local _, beachLane = RoutePlanner.findBeachLane(zoneState.lanes, seat.beachLaneId)
  zoneState.breachers[unit.guid] = {
    beachLaneId = seat.beachLaneId,
    slot = seat.slot,
    phase = beachLane and beachLane.phase == LANE_PHASES.BLOCKED and PHASE.TO_SHORE or PHASE.TO_FRONT,
  }

  if DebugFlow.isLandingTeleport(amphibOps) then
    Leg.jump(unit, course[#course])
  else
    Leg.move(unit, course)
  end
end

---Advance every beach lane that is not open yet: seal it when its breachers are gone, breach its obstacles
---while its landed boat or a breacher stays at S_lane, and clear its mines while a breacher waits at the minefield front
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param currentTime number
function Breacher.update(amphibOps, zone, zoneState, currentTime)
  if not zoneState.lanes then
    return
  end

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Breach lanes")
  local hasEvent = false
  local tick = { currentTime = currentTime, landedLaneIdSet = AssaultBoat.findLandedLaneIdSet(zoneState) }

  forEachBeachLane(zoneState, function(beachLane)
    if beachLane.phase == LANE_PHASES.BLOCKED or beachLane.phase == LANE_PHASES.OBSTACLE_CLEARED then
      local event = updateLane(amphibOps, zoneState, beachLane, tick)
      if event then
        hasEvent = true
        report.add(event == "sealed" and "WARN" or "OK", { beachLane = beachLane.id, event = event })
      end
    end
  end)

  if hasEvent then
    report.emit()
  end
end

return Breacher
