local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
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

local STATUS = {
  TO_SHORE = "toShore",
  TO_FRONT = "toFront",
}

local STAGES = constants.BEACH_LANE_STAGES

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
---@param ships CMO__SideUnit[]
---@return {guid: string, lateral: number, capacity: integer}[]
local function findCarriers(zone, frame, ships)
  local holdingAreas = zone.movement.holdingAreas
  local carriers = {}

  for _, u in ipairs(ships) do
    local ship = GameApi.ScenEdit_GetUnit(u.guid)
    if ship and (ship:inArea(holdingAreas.deployLine) or ship:inArea(holdingAreas.mothership)) then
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
---@return {guid: string, entry: SBJ__BreacherState}[] # Living breachers of the lane
local function findLaneBreachers(zoneState, beachLaneId)
  local found = {}
  for guid, entry in pairs(zoneState.breachers or {}) do
    if entry.beachLaneId == beachLaneId and TrackedUnits.findUnit(zoneState, guid) then
      table.insert(found, { guid = guid, entry = entry })
    end
  end
  return found
end

---@param breachers {guid: string, entry: SBJ__BreacherState}[]
---@param status string
---@param point fun(entry: SBJ__BreacherState): CMO__Location
---@param arrivalNm number
---@return boolean # True if a breacher with this status is at its point
local function hasArrived(breachers, status, point, arrivalNm)
  for _, breacher in ipairs(breachers) do
    if breacher.entry.status == status then
      if GameUtils.isWithinNm(breacher.guid, point(breacher.entry), arrivalNm) then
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
---@param breachers {guid: string, entry: SBJ__BreacherState}[]
---@param beachLane SBJ__BeachLaneEntry
local function sendToFront(amphibOps, breachers, beachLane)
  for _, breacher in ipairs(breachers) do
    local entry = breacher.entry
    if entry.status == STATUS.TO_SHORE then
      local slotPoint = RoutePlanner.buildSlotPoint(beachLane, entry.slot, amphibOps.route)
      entry.status = STATUS.TO_FRONT
      if DebugFlow.isLandingTeleport(amphibOps) then
        DebugFlow.teleport(breacher.guid, slotPoint)
      else
        local unit = GameApi.ScenEdit_GetUnit(breacher.guid)
        if unit then
          unit.course = { beachLane.shorePoint, slotPoint }
        end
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
    beachLane.stage = STAGES.SEALED
    return "sealed"
  end

  if beachLane.stage == STAGES.BLOCKED then
    local isOnSite = tick.landedLaneIdSet[beachLane.id] or
        hasArrived(breachers, STATUS.TO_SHORE, function() return beachLane.shorePoint end, arrivalNm)
    local isFastForward = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING)
    if runSiteTimer(beachLane, "obstacleStartedAt", isOnSite,
          { currentTime = currentTime, durationSec = isFastForward and 0 or amphibOps.obstacle.clearSec }) then
      ObstacleClearing.clearLane(zoneState, beachLane)
      sendToFront(amphibOps, breachers, beachLane)
      return "obstacle_cleared"
    end
  elseif beachLane.stage == STAGES.OBSTACLE_CLEARED then
    local isOnSite = hasArrived(breachers, STATUS.TO_FRONT, function(entry)
      return (RoutePlanner.buildSlotPoint(beachLane, entry.slot, amphibOps.route))
    end, arrivalNm)
    if runSiteTimer(beachLane, "mineClearStartedAt", isOnSite,
          { currentTime = currentTime, durationSec = amphibOps.landMine.clearSec }) then
      beachLane.stage = STAGES.OPEN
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
---@param ships CMO__SideUnit[]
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
      if not carrier then break end
      carrier.capacity = carrier.capacity - 1
      zoneState.breacherSeats[carrier.guid] = zoneState.breacherSeats[carrier.guid] or {}
      table.insert(zoneState.breacherSeats[carrier.guid], { beachLaneId = beachLane.id, slot = slot })
      beachLane.breacherSlots = slot
      report.add("OK", { beachLane = beachLane.id, slot = slot, ship = carrier.guid })
    end

    seated, wanted = seated + beachLane.breacherSlots, wanted + perLane
    if beachLane.breacherSlots == 0 then
      beachLane.stage = STAGES.SEALED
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
  local seats = zoneState.breacherSeats and zoneState.breacherSeats[shipGuid] or {}
  if zoneState.breacherSeats then
    zoneState.breacherSeats[shipGuid] = nil
  end
  return seats
end

---Route a freshly spawned breacher to its lane and record it
---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
---@param unit CMO__Unit
---@param seat SBJ__BreacherSeat
---@return CMO__Location[]|nil # Course to set, nil when the unit was teleported or the lane is unknown
function Breacher.launch(amphibOps, zoneState, unit, seat)
  local course = RoutePlanner.reserveBreacherCourse(zoneState, seat, {
    guid = unit.guid,
    launchPos = { latitude = unit.latitude, longitude = unit.longitude },
    routeConfig = amphibOps.route,
  })
  if not course then
    return nil
  end

  local _, beachLane = RoutePlanner.findBeachLane(zoneState.lanes, seat.beachLaneId)
  zoneState.breachers = zoneState.breachers or {}
  zoneState.breachers[unit.guid] = {
    beachLaneId = seat.beachLaneId,
    slot = seat.slot,
    status = beachLane and beachLane.stage == STAGES.BLOCKED and STATUS.TO_SHORE or STATUS.TO_FRONT,
  }

  if DebugFlow.isLandingTeleport(amphibOps) then
    DebugFlow.teleport(unit.guid, course[#course])
    return nil
  end
  return course
end

---Advance every beach lane that is not open yet: seal it when its breachers are gone, breach its obstacles
---while its landed boat or a breacher stays at S_lane, and clear its mines while a breacher waits at the minefield front
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param currentTime number
function Breacher.update(amphibOps, zone, zoneState, currentTime)
  if not zoneState.lanes or not zoneState.breachers then
    return
  end

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Breach lanes")
  local hasEvent = false
  local tick = { currentTime = currentTime, landedLaneIdSet = AssaultBoat.findLandedLaneIdSet(zoneState) }

  forEachBeachLane(zoneState, function(beachLane)
    if beachLane.stage == STAGES.BLOCKED or beachLane.stage == STAGES.OBSTACLE_CLEARED then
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
