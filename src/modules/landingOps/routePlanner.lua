local constants = require("src.core.constants")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Build courses through the swept lanes for assault boats, ACVs and hovercraft.
---The reserve* functions own the zone's lane load (queue counters and parking slots); the rest is pure.
local RoutePlanner = {}

-- ============================================================================
-- Constants
-- ============================================================================

local SAME_POINT_M = 1

-- ============================================================================
-- Lane Selection
-- ============================================================================

---@param waterLanes SBJ__WaterLaneEntry[]
---@param loadMap table<string, integer> Units already routed per water lane id
---@param tieM number
---@param measure fun(waterLane: SBJ__WaterLaneEntry): number
---@return SBJ__WaterLaneEntry[]
local function sortByMeasure(waterLanes, loadMap, tieM, measure)
  local entries = {}
  local nearest = math.huge
  for _, waterLane in ipairs(waterLanes) do
    local distance = measure(waterLane)
    nearest = math.min(nearest, distance)
    table.insert(entries, { waterLane = waterLane, distance = distance, load = loadMap[waterLane.id] or 0 })
  end

  local tieLimit = nearest + tieM
  table.sort(entries, function(a, b)
    local aTied, bTied = a.distance <= tieLimit, b.distance <= tieLimit
    if aTied ~= bTied then return aTied end
    if aTied and a.load ~= b.load then return a.load < b.load end
    return a.distance < b.distance
  end)

  local sorted = {}
  for _, entry in ipairs(entries) do
    table.insert(sorted, entry.waterLane)
  end
  return sorted
end

---Sort water lanes by distance from the launch position. The lanes within the tie band of the
---nearest lane come first, least-loaded first
---@param launchPos CMO__Location
---@param waterLanes SBJ__WaterLaneEntry[]
---@param loadMap table<string, integer> Units already routed per water lane id
---@param laneTieNm number
---@return SBJ__WaterLaneEntry[]
function RoutePlanner.sortWaterLanes(launchPos, waterLanes, loadMap, laneTieNm)
  return sortByMeasure(waterLanes, loadMap, laneTieNm * constants.METERS_PER_NM, function(waterLane)
    return LaneGeometry.calculateDistanceM(launchPos, waterLane.launchPoint)
  end)
end

---Sort water lanes by sideways distance from the launch position. A unit released beside the
---lane field then takes an adjacent lane and never crosses the gap of another ship
---@param waterLanes SBJ__WaterLaneEntry[]
---@param params SBJ__SideApproachParams
---@return SBJ__WaterLaneEntry[]
function RoutePlanner.sortWaterLanesByLateral(waterLanes, params)
  local frame = LaneGeometry.buildFrame(params.lanes)
  local _, launchLateral = LaneGeometry.projectPoint(frame, params.launchPos)
  return sortByMeasure(waterLanes, params.waterLaneLoads, params.routeConfig.laneTieM, function(waterLane)
    local _, lateral = LaneGeometry.projectPoint(frame, waterLane.launchPoint)
    return math.abs(lateral - launchLateral)
  end)
end

---@param launchPos CMO__Location
---@param waterLanes SBJ__WaterLaneEntry[]
---@param loadMap table<string, integer>
---@param laneTieNm number
---@return SBJ__WaterLaneEntry|nil
function RoutePlanner.selectWaterLane(launchPos, waterLanes, loadMap, laneTieNm)
  return RoutePlanner.sortWaterLanes(launchPos, waterLanes, loadMap, laneTieNm)[1]
end

---@param lanes SBJ__LanePlanState
---@param beachLaneId string
---@return SBJ__WaterLaneEntry|nil waterLane
---@return SBJ__BeachLaneEntry|nil beachLane
function RoutePlanner.findBeachLane(lanes, beachLaneId)
  for _, waterLane in ipairs(lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if beachLane.id == beachLaneId then
        return waterLane, beachLane
      end
    end
  end
  return nil, nil
end

-- ============================================================================
-- Queueing
-- ============================================================================

---Update the queue counter of a water lane and return its previous value
---Each call moves the counter, so units released together get staggered entry points.
---@param waterLane SBJ__WaterLaneEntry
---@param waterLaneLoads table<string, integer>
---@return integer # Queue index of the unit, counted from 0
local function updateQueueIndex(waterLane, waterLaneLoads)
  local k = waterLaneLoads[waterLane.id] or 0
  waterLaneLoads[waterLane.id] = k + 1
  return k
end

---@param k integer
---@param routeConfig SBJ__RouteConfig
---@return number
local function calculateBackoffM(k, routeConfig)
  return (k % routeConfig.queueDepth) * routeConfig.columnSpacingM
end

---Build the approach for units released far offshore: entry on the launch→deploy stretch, then L_i and A_i
---@param waterLane SBJ__WaterLaneEntry
---@param k integer
---@param routeConfig SBJ__RouteConfig
---@return CMO__Location[]
local function buildDeployApproach(waterLane, k, routeConfig)
  local laneLengthM = LaneGeometry.calculateDistanceM(waterLane.launchPoint, waterLane.deployPoint)
  local t = laneLengthM > 0 and math.min(calculateBackoffM(k, routeConfig) / laneLengthM, 1) or 0
  local entryPoint = LaneGeometry.interpolate(waterLane.launchPoint, waterLane.deployPoint, t)
  return { entryPoint, waterLane.launchPoint, waterLane.assaultPoint }
end

---Build the approach for units released beside the lane: enter the lane abeam of the launch position,
---then use only the lane points still ahead (toward shore). Only the queue stagger sends the unit
---back out to sea, and the entry never goes seaward of the deploy line.
---@param waterLane SBJ__WaterLaneEntry
---@param k integer
---@param params SBJ__SideApproachParams
---@return CMO__Location[]
local function buildSideApproach(waterLane, k, params)
  local frame = LaneGeometry.buildFrame(params.lanes)
  local launchAlong, laneLateral = LaneGeometry.projectPoint(frame, waterLane.launchPoint)
  local deployAlong = LaneGeometry.projectPoint(frame, waterLane.deployPoint)
  local assaultAlong = LaneGeometry.projectPoint(frame, waterLane.assaultPoint)
  local shipAlong = LaneGeometry.projectPoint(frame, params.launchPos)

  local entryAlong = shipAlong - calculateBackoffM(k, params.routeConfig)
  entryAlong = math.max(deployAlong, math.min(entryAlong, assaultAlong))

  local approach = { LaneGeometry.buildPoint(frame, entryAlong, laneLateral) }
  if launchAlong > entryAlong + SAME_POINT_M then
    table.insert(approach, waterLane.launchPoint)
  end
  if assaultAlong > entryAlong + SAME_POINT_M then
    table.insert(approach, waterLane.assaultPoint)
  end
  return approach
end

---@param head CMO__Location Slot 1
---@param tail CMO__Location Far end of the row
---@param routeConfig SBJ__RouteConfig
---@return integer
local function countRowSlots(head, tail, routeConfig)
  return math.floor(LaneGeometry.calculateDistanceM(head, tail) / routeConfig.queueSpacingM) + 1
end

---@param head CMO__Location Slot 1
---@param tail CMO__Location Far end of the row
---@param slot integer
---@param routeConfig SBJ__RouteConfig
---@return CMO__Location pos
---@return number backoffM Distance from slot 1
local function buildRowSlotPoint(head, tail, slot, routeConfig)
  local lengthM = LaneGeometry.calculateDistanceM(head, tail)
  local backoffM = (slot - 1) * routeConfig.queueSpacingM
  local t = lengthM > 0 and backoffM / lengthM or 0
  return LaneGeometry.interpolate(head, tail, t), backoffM
end

---@param beachLane SBJ__BeachLaneEntry
---@param routeConfig SBJ__RouteConfig
---@return integer
local function countSlots(beachLane, routeConfig)
  return countRowSlots(beachLane.endPoint, beachLane.assaultPoint, routeConfig)
end

---Build the position of a parking slot in front of the land minefield: slot 1 at E_lane,
---each next slot queueSpacingM further back toward A_lane
---@param beachLane SBJ__BeachLaneEntry
---@param slot integer
---@param routeConfig SBJ__RouteConfig
---@return CMO__Location pos
---@return number backoffM Distance from E_lane
function RoutePlanner.buildSlotPoint(beachLane, slot, routeConfig)
  return buildRowSlotPoint(beachLane.endPoint, beachLane.assaultPoint, slot, routeConfig)
end

---Build the position of a parking slot past the land minefield: slot 1 at the rally point (deepest),
---each next slot queueSpacingM further back. An open lane holds vehicles along its whole length,
---so once the row past the minefield is full the slots go on back through the cleared minefield toward E_lane
---@param beachLane SBJ__BeachLaneEntry
---@param slot integer
---@param routeConfig SBJ__RouteConfig
---@return CMO__Location
function RoutePlanner.buildRallySlotPoint(beachLane, slot, routeConfig)
  return (buildRowSlotPoint(beachLane.rallyPoint, beachLane.endPoint, slot, routeConfig))
end

---Count the rally slots from the rally point back to one spacing short of E_lane, which stays the breachers' slot
---@param beachLane SBJ__BeachLaneEntry
---@param routeConfig SBJ__RouteConfig
---@return integer
function RoutePlanner.countRallySlots(beachLane, routeConfig)
  return countRowSlots(beachLane.rallyPoint, beachLane.endPoint, routeConfig) - 1
end

---Write a slot holder. Fill the gap below with false: a sparse table saves as a JSON object,
---and its integer keys load back as strings
---@param slotMap table<integer, string|false>
---@param slot integer
---@param guid string
function RoutePlanner.setSlotHolder(slotMap, slot, guid)
  for i = #slotMap + 1, slot - 1 do
    slotMap[i] = false
  end
  slotMap[slot] = guid
end

---Find the first free parking slot in a beach lane. The front slots belong to the lane's breachers.
---A slot is free when it is empty, held by this unit, or held by a unit that no longer exists.
---@param beachLane SBJ__BeachLaneEntry
---@param slotMap table<integer, string|false>|nil
---@param params SBJ__BuildRouteParams
---@return integer|nil
function RoutePlanner.findFreeSlot(beachLane, slotMap, params)
  slotMap = slotMap or {}
  for slot = (beachLane.breacherSlots or 0) + 1, countSlots(beachLane, params.routeConfig) do
    local holder = slotMap[slot]
    if not holder or holder == params.guid or params.removeMissing(holder) then
      return slot
    end
  end
  return nil
end

---Assign the parking slot that lies on S_lane to an assault boat.
---The boat stays at S_lane after it lands, so the slot nearest to it is not free for other units.
---@param beachLaneId string
---@param params SBJ__AssignShoreSlotParams
---@return boolean # True if the slot was assigned, false when the beach lane id is unknown
function RoutePlanner.assignShoreSlot(beachLaneId, params)
  local _, beachLane = RoutePlanner.findBeachLane(params.lanes, beachLaneId)
  if not beachLane then
    return false
  end

  local shoreToEndM = LaneGeometry.calculateDistanceM(beachLane.endPoint, beachLane.shorePoint)
  local slot = math.min(
    math.floor(shoreToEndM / params.routeConfig.queueSpacingM + 0.5) + 1,
    countSlots(beachLane, params.routeConfig))
  local slotMap = params.parkingSlots[beachLaneId] or {}
  RoutePlanner.setSlotHolder(slotMap, slot, params.guid)
  params.parkingSlots[beachLaneId] = slotMap
  return true
end

-- ============================================================================
-- Course Building
-- ============================================================================

---Build the course to a parking slot: [approach..., A_lane, (S_lane), slot]
---@param approach CMO__Location[]
---@param beachLane SBJ__BeachLaneEntry
---@param slot {point: CMO__Location, backoffM: number}
---@return CMO__Location[]
local function buildSlotCourse(approach, beachLane, slot)
  local course = { table.unpack(approach) }
  table.insert(course, beachLane.assaultPoint)
  if slot.backoffM < LaneGeometry.calculateDistanceM(beachLane.endPoint, beachLane.shorePoint) then
    table.insert(course, beachLane.shorePoint)
  end
  table.insert(course, slot.point)
  return course
end

---@param beachLane SBJ__BeachLaneEntry
---@param lanesAwaitingBreachers table<string, true>|nil
---@return boolean # True if units may drive into the lane: its obstacles are cleared, it is not sealed,
---and none of its breachers is still aboard a ship, so the breachers lead the column
local function isEnterable(beachLane, lanesAwaitingBreachers)
  return (beachLane.phase == constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED
        or beachLane.phase == constants.BEACH_LANE_PHASES.OPEN)
      and not (lanesAwaitingBreachers and lanesAwaitingBreachers[beachLane.id])
end

---Build the cleared beach lanes of a water lane, rotated so that each new unit starts at the next lane
---@param waterLane SBJ__WaterLaneEntry
---@param k integer
---@param lanesAwaitingBreachers table<string, true>|nil
---@return SBJ__BeachLaneEntry[]
local function buildRotatedClearedBeachLanes(waterLane, k, lanesAwaitingBreachers)
  local cleared = {}
  for _, beachLane in ipairs(waterLane.beachLanes) do
    if isEnterable(beachLane, lanesAwaitingBreachers) then
      table.insert(cleared, beachLane)
    end
  end

  local rotated = {}
  for i = 1, #cleared do
    table.insert(rotated, cleared[(k + i - 1) % #cleared + 1])
  end
  return rotated
end

---@param waterLane SBJ__WaterLaneEntry
---@param lanesAwaitingBreachers table<string, true>|nil
---@return boolean # True if the water lane has at least one enterable beach lane
local function hasClearedBeachLane(waterLane, lanesAwaitingBreachers)
  for _, beachLane in ipairs(waterLane.beachLanes) do
    if isEnterable(beachLane, lanesAwaitingBreachers) then
      return true
    end
  end
  return false
end

---@param waterLane SBJ__WaterLaneEntry
---@param params SBJ__BuildRouteParams
---@param opts SBJ__BuildRouteOpts|nil
---@return SBJ__RoutePlanResult|nil
local function buildInWaterLane(waterLane, params, opts)
  local k = updateQueueIndex(waterLane, params.waterLaneLoads)
  local isFromDeployLine = opts and opts.isFromDeployLine
  local approach
  if isFromDeployLine then
    approach = buildDeployApproach(waterLane, k, params.routeConfig)
  else
    approach = buildSideApproach(waterLane, k, params)
  end

  for _, beachLane in ipairs(buildRotatedClearedBeachLanes(waterLane, k, params.lanesAwaitingBreachers)) do
    local slotMap = params.parkingSlots[beachLane.id] or {}
    local slot = RoutePlanner.findFreeSlot(beachLane, slotMap, params)

    if slot then
      local slotPoint, backoffM = RoutePlanner.buildSlotPoint(beachLane, slot, params.routeConfig)
      local course = buildSlotCourse(approach, beachLane, { point = slotPoint, backoffM = backoffM })
      if isFromDeployLine then
        table.insert(course, 1, waterLane.deployPoint)
      end

      if LaneGeometry.isRouteClear(course, params.cells) then
        slotMap[slot] = params.guid
        params.parkingSlots[beachLane.id] = slotMap
        return { course = course, waterLaneId = waterLane.id, beachLaneId = beachLane.id, slot = slot }
      end
    end
  end

  return nil
end

---Build a course through the cleared lanes to a parking slot and reserve that slot.
---Try the water lanes nearest first. Full or blocked lanes fall through to the next lane.
---@param params SBJ__BuildRouteParams
---@param opts? SBJ__BuildRouteOpts
---@return SBJ__RoutePlanResult|nil # nil when no cleared lane has a free slot
function RoutePlanner.buildRoute(params, opts)
  local candidates = {}
  for _, waterLane in ipairs(params.lanes.waterLanes) do
    if hasClearedBeachLane(waterLane, params.lanesAwaitingBreachers) then
      table.insert(candidates, waterLane)
    end
  end

  local sorted
  if opts and opts.isFromDeployLine then
    sorted = RoutePlanner.sortWaterLanes(
      params.launchPos, candidates, params.waterLaneLoads, params.routeConfig.laneTieNm)
  else
    sorted = RoutePlanner.sortWaterLanesByLateral(candidates, params)
  end

  for _, waterLane in ipairs(sorted) do
    local plan = buildInWaterLane(waterLane, params, opts)
    if plan then
      return plan
    end
  end

  return nil
end

---Build the course for an assault boat to its paired beach lane: [entry, (L_i), (A_i), A_lane, S_lane].
---Ignore the obstacle state. The boat is the unit that goes ashore to clear it.
---@param beachLaneId string
---@param params SBJ__SideApproachParams launchPos is where the boat is released
---@return CMO__Location[]|nil # nil when the beach lane id is unknown
function RoutePlanner.buildBoatRoute(beachLaneId, params)
  local waterLane, beachLane = RoutePlanner.findBeachLane(params.lanes, beachLaneId)
  if not waterLane or not beachLane then
    return nil
  end

  local k = updateQueueIndex(waterLane, params.waterLaneLoads)
  local course = buildSideApproach(waterLane, k, params)
  table.insert(course, beachLane.assaultPoint)
  table.insert(course, beachLane.shorePoint)
  return course
end

-- ============================================================================
-- Zone Reservations
-- ============================================================================

---Find the beach lanes whose breacher seats are still aboard a ship that exists.
---A sunk ship takes its seats with it, so its lanes stop waiting
---@param zoneState SBJ__ZoneState
---@return table<string, true> # Beach lane ids
function RoutePlanner.findLanesAwaitingBreachers(zoneState)
  local lanes = {}
  for shipGuid, seats in pairs(zoneState.breacherSeats) do
    if #seats > 0 and TrackedUnits.findUnit(zoneState, shipGuid) then
      for _, seat in ipairs(seats) do
        lanes[seat.beachLaneId] = true
      end
    end
  end
  return lanes
end

---@param zoneState SBJ__ZoneState
---@return boolean # True if some beach lane takes units other than its breachers now
function RoutePlanner.hasEnterableLane(zoneState)
  if not zoneState.lanes then
    return false
  end
  local lanesAwaitingBreachers = RoutePlanner.findLanesAwaitingBreachers(zoneState)
  for _, waterLane in ipairs(zoneState.lanes.waterLanes) do
    if hasClearedBeachLane(waterLane, lanesAwaitingBreachers) then
      return true
    end
  end
  return false
end

---Build a course through the zone's cleared lanes to a parking slot and reserve that slot for the unit.
---A slot held by a unit that no longer exists is freed and reused.
---@param zoneState SBJ__ZoneState
---@param request SBJ__CourseRequest
---@param opts? SBJ__BuildRouteOpts
---@return SBJ__RoutePlanResult|nil # nil when the zone has no lanes yet or no cleared lane has a free slot
function RoutePlanner.reserveCourse(zoneState, request, opts)
  if not zoneState.lanes then
    return nil
  end

  return RoutePlanner.buildRoute({
    lanes = zoneState.lanes,
    launchPos = request.launchPos,
    guid = request.guid,
    routeConfig = request.routeConfig,
    waterLaneLoads = zoneState.waterLaneLoads,
    parkingSlots = zoneState.parkingSlots,
    cells = zoneState.obstacle and zoneState.obstacle.cells,
    lanesAwaitingBreachers = RoutePlanner.findLanesAwaitingBreachers(zoneState),
    removeMissing = function(guid) return TrackedUnits.removeMissing(zoneState, guid) end,
  }, opts)
end

---Build a breacher's course to its own beach lane and hold its front slot. The breacher stops at S_lane
---to breach the obstacles while the lane is blocked; otherwise it drives on to its slot at the minefield front.
---@param zoneState SBJ__ZoneState
---@param seat SBJ__BreacherSeat
---@param request SBJ__CourseRequest launchPos is where the breacher is released
---@return CMO__Location[]|nil # nil when the zone has no lanes yet or the beach lane id is unknown
function RoutePlanner.reserveBreacherCourse(zoneState, seat, request)
  if not zoneState.lanes then
    return nil
  end

  local _, beachLane = RoutePlanner.findBeachLane(zoneState.lanes, seat.beachLaneId)
  local course = beachLane and RoutePlanner.buildBoatRoute(seat.beachLaneId, {
    lanes = zoneState.lanes,
    launchPos = request.launchPos,
    routeConfig = request.routeConfig,
    waterLaneLoads = zoneState.waterLaneLoads,
  })
  if not beachLane or not course then
    return nil
  end

  if beachLane.phase ~= constants.BEACH_LANE_PHASES.BLOCKED then
    table.insert(course, (RoutePlanner.buildSlotPoint(beachLane, seat.slot, request.routeConfig)))
  end
  local slotMap = zoneState.parkingSlots[seat.beachLaneId] or {}
  RoutePlanner.setSlotHolder(slotMap, seat.slot, request.guid)
  zoneState.parkingSlots[seat.beachLaneId] = slotMap
  return course
end

---Build an assault boat's course to its paired beach lane and reserve the parking slot on S_lane,
---where the boat stays after it lands
---@param zoneState SBJ__ZoneState
---@param beachLaneId string
---@param request SBJ__CourseRequest launchPos is where the boat is released
---@return CMO__Location[]|nil # nil when the zone has no lanes yet or the beach lane id is unknown
function RoutePlanner.reserveBoatCourse(zoneState, beachLaneId, request)
  if not zoneState.lanes then
    return nil
  end

  local course = RoutePlanner.buildBoatRoute(beachLaneId, {
    lanes = zoneState.lanes,
    launchPos = request.launchPos,
    routeConfig = request.routeConfig,
    waterLaneLoads = zoneState.waterLaneLoads,
  })
  if course then
    RoutePlanner.assignShoreSlot(beachLaneId, {
      lanes = zoneState.lanes,
      routeConfig = request.routeConfig,
      parkingSlots = zoneState.parkingSlots,
      guid = request.guid,
    })
  end
  return course
end

return RoutePlanner
