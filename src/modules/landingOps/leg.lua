local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")

---Own the one way landingOps moves a ship or boat along a course and later checks that it arrived.
---A unit that reaches its last waypoint at full speed often stops outside the arrival range, so every course gets a
---brake point: the unit slows down on the last part of the last leg and stops close to the final point.
local Leg = {}

---@param waypoint CMO__Waypoint
---@param desiredSpeed? number
---@return CMO__Waypoint
local function copyWaypoint(waypoint, desiredSpeed)
  local copy = {}

  for key, value in pairs(waypoint) do
    copy[key] = value
  end

  copy.desiredSpeed = desiredSpeed or copy.desiredSpeed

  return copy
end

---Build a copy of the course with the brake on its last leg. A waypoint's desiredSpeed holds from that waypoint on,
---so a last leg shorter than the brake distance slows down from the waypoint before the final point.
---@param unit CMO__Unit
---@param course CMO__Waypoint[]
---@param brake SBJ__BrakeConfig
---@return CMO__Waypoint[] course
---@return boolean isBrakeOnCourse True if a waypoint carries the brake speed; false when the unit must brake from where it is
local function buildBrakedCourse(unit, course, brake)
  local braked = {}

  for i = 1, #course - 1 do
    table.insert(braked, copyWaypoint(course[i]))
  end

  local brakeM = brake.distanceNm * constants.METERS_PER_NM
  local finalPoint = course[#course]
  local legStart = course[#course - 1] or unit

  local legM = LaneGeometry.calculateDistanceM(legStart, finalPoint)
  if legM > brakeM then
    table.insert(braked, copyWaypoint(LaneGeometry.interpolate(legStart, finalPoint, 1 - brakeM / legM), brake.speedKt))
  elseif #braked > 0 then
    braked[#braked].desiredSpeed = brake.speedKt
  end

  table.insert(braked, copyWaypoint(finalPoint))

  return braked, legM > brakeM or #course > 1
end

---Jump a unit to a point and clear its course. Its speed stays, so a transport that heads home later keeps moving
---@param unit CMO__Unit
---@param point CMO__Location
local function jump(unit, point)
  unit.course = nil
  GameApi.ScenEdit_SetUnit({ guid = unit.guid, latitude = point.latitude, longitude = point.longitude })
end

---Move a unit along a course. The caller's course is not changed. A teleport jumps the unit to the final point
---and stops it there with no course
---@param unit CMO__Unit
---@param course CMO__Waypoint[]
---@param opts? SBJ__LegMoveOpts
---@return CMO__Waypoint finalPoint Last waypoint of the given course, never the brake point
function Leg.move(unit, course, opts)
  opts = opts or {}
  local finalPoint = course[#course]
  unit.holdposition = false

  if opts.isTeleport then
    unit.manualSpeed = 0
    jump(unit, finalPoint)

    return finalPoint
  end

  if opts.speedKt then
    unit.manualSpeed = opts.speedKt
  end

  local brake = opts.brake
  if not brake then
    unit.course = course
    return finalPoint
  end

  local braked, isBrakeOnCourse = buildBrakedCourse(unit, course, brake)
  unit.course = braked

  if not isBrakeOnCourse then
    unit.manualSpeed = brake.speedKt
  end

  return finalPoint
end

---Finish the trip of a unit that is already on its way, such as a boat launched on an earlier tick: a unit still
---aboard its ship cannot be teleported, so Leg.move cannot jump it at launch. A teleport jumps it to the point and
---keeps its speed; otherwise nothing changes
---@param unit CMO__Unit
---@param point CMO__Location
---@param isTeleport boolean
function Leg.catchUp(unit, point, isTeleport)
  if isTeleport then
    jump(unit, point)
  end
end

---@param unit CMO__Unit
---@param finalPoint CMO__Location
---@param arrivalNm number
---@return boolean # True if the unit is within arrivalNm of the final point
function Leg.isAt(unit, finalPoint, arrivalNm)
  return GameUtils.isWithinNm(unit.guid, finalPoint, arrivalNm)
end

---Log a unit whose course ran out before it got within arrival range, with its range to the final point.
---Call it after Leg.isAt is false. The range is what the brake values are tuned against
---@param unit CMO__Unit
---@param finalPoint CMO__Location
function Leg.logMissedArrival(unit, finalPoint)
  if unit.course and #unit.course > 0 then
    return
  end

  local range = GameApi.Tool_Range(unit.guid, finalPoint)
  Logger.log(constants.TAGS.SHIP_MOVEMENT, LogFormat.line("WARN", {
    unit = unit.name or unit.guid,
    guid = unit.guid,
    reason = "course_ended_short",
    rangeNm = type(range) == "number" and string.format("%.2f", range) or tostring(range),
  }))
end

---Stop a unit where it is
---@param unit CMO__Unit
function Leg.hold(unit)
  unit.course = nil
  unit.manualSpeed = 0
  unit.holdposition = true
end

---@param unit CMO__Unit
---@param speedKt? number Manual speed for the trip home; the current speed stays when nil
function Leg.recall(unit, speedKt)
  unit.holdposition = false

  if speedKt then
    unit.manualSpeed = speedKt
  end

  unit:RTB(true)
end

return Leg
