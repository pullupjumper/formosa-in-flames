---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps RoutePlanner Unit Tests
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local GameApi = require("src.utils.gameApi")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("RoutePlanner", function()
  autoRevert(before_each, after_each)

  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local frame = { origin = ORIGIN, bearing = BEARING }

  ---@return SBJ__RouteConfig
  local function buildRouteConfig()
    return {
      deployLineNm = 12,
      launchLineNm = 3,
      assaultLineNm = 2,
      waterLaneSpacingM = 750,
      beachLaneOffsetsM = { -180, -60, 60, 180 },
      shoreStandoffM = 100,
      columnSpacingM = 100,
      queueDepth = 5,
      queueSpacingM = 50,
      laneTieNm = 0.5,
      laneTieM = 100,
      arrivalNm = 0.1,
    }
  end

  ---@param count integer
  ---@return SBJ__LanePlanState
  local function buildLanes(count)
    return LaneGeometry.buildLanes({
      origin = ORIGIN,
      bearing = BEARING,
      count = count,
      inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
      areaMarginM = 60,
      routeConfig = buildRouteConfig(),
    })
  end

  ---@param lanes SBJ__LanePlanState
  local function clearAll(lanes)
    for _, waterLane in ipairs(lanes.waterLanes) do
      for _, beachLane in ipairs(waterLane.beachLanes) do
        beachLane.phase = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED
      end
    end
  end

  ---@param lanes SBJ__LanePlanState
  ---@param overrides? table
  ---@return SBJ__BuildRouteParams
  local function buildParams(lanes, overrides)
    local params = {
      lanes = lanes,
      launchPos = LaneGeometry.buildPoint(frame, -4 * 1852, -1125),
      guid = "ACV-1",
      routeConfig = buildRouteConfig(),
      waterLaneLoads = {},
      parkingSlots = {},
      cells = {},
    }
    if overrides then
      for k, v in pairs(overrides) do params[k] = v end
    end
    return params
  end

  ---Reserve a course for a unit through a zone state holding the given route params
  ---@param params SBJ__BuildRouteParams
  ---@param opts? SBJ__BuildRouteOpts
  ---@return SBJ__RoutePlanResult|nil
  local function reserveRoute(params, opts)
    local zoneState = ZoneStateFixture({
      lanes = params.lanes,
      waterLaneLoads = params.waterLaneLoads,
      parkingSlots = params.parkingSlots,
      obstacle = { cells = params.cells },
    })

    return RoutePlanner.reserveCourse(zoneState, {
      launchPos = params.launchPos,
      guid = params.guid,
      routeConfig = params.routeConfig,
    }, opts)
  end

  ---Reserve an assault boat's course and shore slot through a zone state holding the given params
  ---@param beachLaneId string
  ---@param params table lanes, launchPos, routeConfig and optional waterLaneLoads, parkingSlots, guid
  ---@return CMO__Location[]
  local function reserveBoatRoute(beachLaneId, params)
    local zoneState = ZoneStateFixture({
      lanes = params.lanes,
      waterLaneLoads = params.waterLaneLoads or {},
      parkingSlots = params.parkingSlots or {},
    })

    return RoutePlanner.reserveBoatCourse(zoneState, beachLaneId, {
      launchPos = params.launchPos,
      guid = params.guid or "BOAT-1",
      routeConfig = params.routeConfig,
    })
  end

  ---@param pos CMO__Location
  ---@param loadMap table<string, integer>
  ---@param laneTieNm number
  ---@return string # Id of the water lane a unit released at the deploy line takes
  local function chooseWaterLane(pos, loadMap, laneTieNm)
    local lanes = buildLanes(4)
    clearAll(lanes)
    local routeConfig = buildRouteConfig()
    routeConfig.laneTieNm = laneTieNm
    local params = buildParams(lanes, { launchPos = pos, waterLaneLoads = loadMap, routeConfig = routeConfig })

    return reserveRoute(params, { isFromDeployLine = true }).waterLaneId
  end

  describe("water lane choice from the deploy line", function()
    it("should choose the nearest water lane", function()
      local pos = LaneGeometry.buildPoint(frame, -3 * 1852, 300)

      assert.are.equal("W3", chooseWaterLane(pos, {}, 0.1))
    end)

    it("should choose the less-loaded lane when distances are within the tie band", function()
      local pos = LaneGeometry.buildPoint(frame, -3 * 1852, 0)

      assert.are.equal("W2", chooseWaterLane(pos, { W3 = 2, W2 = 0 }, 0.5))
    end)

    it("should ignore load when the other lane is outside the tie band", function()
      local pos = LaneGeometry.buildPoint(frame, -3 * 1852, 375)

      assert.are.equal("W3", chooseWaterLane(pos, { W3 = 9 }, 0.1))
    end)
  end)

  describe("buildRoute", function()
    -- Course runs entry, L_i, A_i, A_lane, S_lane, slot
    it("should build the full course and reserve slot 1 at E_lane", function()
      local lanes = buildLanes(4)
      clearAll(lanes)
      local params = buildParams(lanes)

      local plan = reserveRoute(params)
      local waterLane, beachLane = Lanes.getBeachLane(lanes, plan.beachLaneId)

      assert.are.equal("W1", plan.waterLaneId)
      assert.are.equal(1, plan.slot)
      assert.are.equal(6, #plan.course)
      assert.are.same(waterLane.launchPoint, plan.course[2])
      assert.are.same(waterLane.assaultPoint, plan.course[3])
      assert.are.same(beachLane.assaultPoint, plan.course[4])
      assert.are.same(beachLane.shorePoint, plan.course[5])
      assert.are.same(beachLane.endPoint, plan.course[6])
      assert.are.equal("ACV-1", params.parkingSlots[plan.beachLaneId][1])
    end)

    it("should stagger entry points seaward for units sent together", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local params = buildParams(lanes, { launchPos = LaneGeometry.buildPoint(frame, -3 * 1852, 0) })

      local first = reserveRoute(params)
      params.guid = "ACV-2"
      local second = reserveRoute(params)

      assert.is_near(-3 * 1852, (LaneGeometry.projectPoint(frame, first.course[1])), 0.5)
      assert.is_near(-3 * 1852 - 100, (LaneGeometry.projectPoint(frame, second.course[1])), 0.5)
      assert.are.equal(2, params.waterLaneLoads.W1)
    end)

    it("should fill slots back from E_lane along the lane center line", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local beachLane = lanes.waterLanes[1].beachLanes[1]
      local params = buildParams(lanes, { launchPos = LaneGeometry.buildPoint(frame, -3 * 1852, 0) })
      params.parkingSlots[beachLane.id] = { "OTHER-1" }
      params.waterLaneLoads.W1 = 4 -- next rotation starts at beach lane 1

      local plan = reserveRoute(params)
      local along, lateral = LaneGeometry.projectPoint(frame, plan.course[#plan.course])

      assert.are.equal(beachLane.id, plan.beachLaneId)
      assert.are.equal(2, plan.slot)
      assert.is_near(350, along, 0.5)
      assert.is_near(-180, lateral, 0.5)
    end)

    it("should leave no gap below a slot behind unclaimed breacher slots, so the table saves as a JSON array", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      for _, beachLane in ipairs(lanes.waterLanes[1].beachLanes) do
        beachLane.breacherSlots = 2
      end
      local params = buildParams(lanes, { launchPos = LaneGeometry.buildPoint(frame, -4 * 1852, 0) })

      local plan = reserveRoute(params)
      local slots = params.parkingSlots[plan.beachLaneId]

      assert.are.equal(3, plan.slot)
      assert.are.same({ false, false, "ACV-1" }, slots)
      assert.are.equal(3, #slots)
    end)

    it("should skip S_lane when the slot is seaward of it", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local beachLane = lanes.waterLanes[1].beachLanes[1]
      local slots = {}
      for i = 1, 11 do slots[i] = "HOLD-" .. i end -- slots 1-11 cover 400 m .. -100 m
      local params = buildParams(lanes)
      params.parkingSlots[beachLane.id] = slots
      params.waterLaneLoads.W1 = 4

      local plan = reserveRoute(params)

      assert.are.equal(12, plan.slot)
      assert.are.equal(5, #plan.course)
      assert.are.same(beachLane.assaultPoint, plan.course[4])
    end)

    it("should enter the lane abeam of the launch position without backtracking", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local launchPos = LaneGeometry.buildPoint(frame, -2.5 * 1852, -900)

      local plan = reserveRoute(buildParams(lanes, { launchPos = launchPos }))
      local alongs = {}
      for i, point in ipairs(plan.course) do
        alongs[i] = LaneGeometry.projectPoint(frame, point)
      end

      assert.are.same(lanes.waterLanes[1].assaultPoint, plan.course[2])
      assert.is_true(math.abs(alongs[1] - (-2.5 * 1852)) < 1)
      for i = 2, #alongs do
        assert.is_true(alongs[i] >= alongs[i - 1] - 1)
      end
    end)

    it("should clamp the entry to the deploy line", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local launchPos = LaneGeometry.buildPoint(frame, -20 * 1852, 0)

      local plan = reserveRoute(buildParams(lanes, { launchPos = launchPos }))
      local entryAlong = LaneGeometry.projectPoint(frame, plan.course[1])

      assert.is_true(math.abs(entryAlong - (-12 * 1852)) < 1)
    end)

    it("should pick the water lane nearest sideways, whatever the along distance", function()
      local lanes = buildLanes(4)
      clearAll(lanes)
      local launchPos = LaneGeometry.buildPoint(frame, -2 * 1852, 300)

      local plan = reserveRoute(buildParams(lanes, { launchPos = launchPos }))

      assert.are.equal("W3", plan.waterLaneId)
    end)

    it("should only route into cleared beach lanes", function()
      local lanes = buildLanes(4)
      lanes.waterLanes[3].beachLanes[2].phase = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED
      local params = buildParams(lanes)

      local plan = reserveRoute(params)

      assert.are.equal("W3-B2", plan.beachLaneId)
    end)

    it("should return nil when no beach lane is cleared", function()
      assert.is_nil(reserveRoute(buildParams(buildLanes(4))))
    end)

    it("should reject a course that touches intact obstacle cells", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local polygon = {
        LaneGeometry.buildPoint(frame, 0, -1000),
        LaneGeometry.buildPoint(frame, 0, 1000),
        LaneGeometry.buildPoint(frame, 200, 1000),
        LaneGeometry.buildPoint(frame, 200, -1000),
      }
      local cells = LaneGeometry.buildObstacleCells(frame, polygon, 50)

      assert.is_nil(reserveRoute(buildParams(lanes, { cells = cells })))

      for _, cell in ipairs(cells) do cell.state = constants.OBSTACLE_CELL_STATES.CLEARED end
      assert.is_not_nil(reserveRoute(buildParams(lanes, { cells = cells })))
    end)

    it("should prepend the deploy point when isFromDeployLine is set", function()
      local lanes = buildLanes(1)
      clearAll(lanes)

      local plan = reserveRoute(buildParams(lanes), { isFromDeployLine = true })

      assert.are.same(lanes.waterLanes[1].deployPoint, plan.course[1])
      assert.are.equal(7, #plan.course)
    end)
  end)

  describe("assignShoreSlot", function()
    ---@param slots table<integer, string|false>
    ---@param guid string
    ---@return integer|nil
    local function findSlotOf(slots, guid)
      for index, holder in ipairs(slots) do
        if holder == guid then return index end
      end
      return nil
    end

    ---@param lanes table
    ---@param params table Output of buildParams
    ---@return table
    local function buildAssignParams(lanes, params)
      return {
        lanes = lanes,
        launchPos = params.launchPos,
        routeConfig = params.routeConfig,
        parkingSlots = params.parkingSlots,
        guid = "BOAT-1",
      }
    end

    it("should hold the slot on S_lane so the next unit parks behind the boat", function()
      local lanes = buildLanes(1)
      clearAll(lanes)
      local params = buildParams(lanes)
      local assignParams = buildAssignParams(lanes, params)
      local beachLane = lanes.waterLanes[1].beachLanes[1]

      reserveBoatRoute(beachLane.id, assignParams)

      local slot = findSlotOf(params.parkingSlots[beachLane.id], "BOAT-1")
      assert.is_true(slot > 1)
      local plan = reserveRoute(params)
      assert.are_not.equal(slot, plan.slot)
    end)

    it("should leave no gap below the slot, so the table saves as a JSON array", function()
      local lanes = buildLanes(1)
      local params = buildParams(lanes)
      local beachLane = lanes.waterLanes[1].beachLanes[1]

      reserveBoatRoute(beachLane.id, buildAssignParams(lanes, params))

      local slots = params.parkingSlots[beachLane.id]
      local slot = findSlotOf(slots, "BOAT-1")
      assert.is_true(slot > 1)
      for i = 1, slot do
        assert.is_not_nil(slots[i])
      end
      assert.are.equal(slot, #slots)
    end)

  end)

  describe("buildBoatRoute", function()
    local boatPos = LaneGeometry.buildPoint(frame, -3.5 * 1852, -375)

    -- Boat course ends at S_lane regardless of clearance
    it("should end at S_lane of the paired beach lane", function()
      local lanes = buildLanes(4)
      local waterLaneLoads = {}

      local course = reserveBoatRoute("W2-B3", {
        lanes = lanes, launchPos = boatPos, waterLaneLoads = waterLaneLoads, routeConfig = buildRouteConfig(),
      })
      local waterLane, beachLane = Lanes.getBeachLane(lanes, "W2-B3")

      assert.are.equal(5, #course)
      assert.are.same(waterLane.launchPoint, course[2])
      assert.are.same(beachLane.shorePoint, course[5])
      assert.are.equal(1, waterLaneLoads.W2)
    end)

    it("should skip lane points already behind the launch position", function()
      local lanes = buildLanes(4)
      local pos = LaneGeometry.buildPoint(frame, -2.5 * 1852, -375)

      local course = reserveBoatRoute("W2-B3", {
        lanes = lanes, launchPos = pos, waterLaneLoads = {}, routeConfig = buildRouteConfig(),
      })
      local waterLane, beachLane = Lanes.getBeachLane(lanes, "W2-B3")

      assert.are.equal(4, #course)
      assert.are.same(waterLane.assaultPoint, course[2])
      assert.are.same(beachLane.shorePoint, course[4])
    end)

  end)

  describe("reserveCourse", function()
    ---@param guid string
    ---@return SBJ__CourseRequest
    local function buildRequest(guid)
      return { guid = guid, launchPos = LaneGeometry.buildPoint(frame, -4 * 1852, -1125), routeConfig = buildRouteConfig() }
    end

    it("should reserve the slot in the zone's lane state", function()
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })
      clearAll(zoneState.lanes)

      local plan = RoutePlanner.reserveCourse(zoneState, buildRequest("ACV-1"))

      assert.are.equal("ACV-1", zoneState.parkingSlots[plan.beachLaneId][plan.slot])
      assert.are.equal(1, zoneState.waterLaneLoads.W1)
    end)

    it("should not route new ACVs into a sealed lane", function()
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })
      local beachLanes = zoneState.lanes.waterLanes[1].beachLanes
      beachLanes[1].phase = constants.BEACH_LANE_PHASES.SEALED
      beachLanes[2].phase = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED

      local plan = RoutePlanner.reserveCourse(zoneState, buildRequest("ACV-1"))

      assert.are.equal("W1-B2", plan.beachLaneId)
    end)

  end)

  describe("lanes awaiting breachers", function()
    ---@return SBJ__ZoneState
    ---@return string[] beachLaneIds
    local function buildZoneState()
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })
      clearAll(zoneState.lanes)
      local ids = {}
      for _, beachLane in ipairs(zoneState.lanes.waterLanes[1].beachLanes) do
        table.insert(ids, beachLane.id)
      end
      return zoneState, ids
    end

    ---@param zoneState SBJ__ZoneState
    ---@param laneIds string[]
    local function seatAboard(zoneState, laneIds)
      zoneState.breacherSeats = { ["SHIP-1"] = {} }
      for _, id in ipairs(laneIds) do
        table.insert(zoneState.breacherSeats["SHIP-1"], { beachLaneId = id, slot = 1 })
      end
    end

    local function request()
      return { guid = "ACV-1", launchPos = LaneGeometry.buildPoint(frame, -4 * 1852, -1125), routeConfig = buildRouteConfig() }
    end

    it("should route other units only into a lane whose breachers have left the ships", function()
      local zoneState, ids = buildZoneState()
      seatAboard(zoneState, { ids[1], ids[2], ids[3] })
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return { guid = guid } end)

      local plan = RoutePlanner.reserveCourse(zoneState, request())

      assert.are.equal(ids[4], plan.beachLaneId)
    end)

    it("should have no enterable lane while every lane still waits for its breachers", function()
      local zoneState, ids = buildZoneState()
      seatAboard(zoneState, ids)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return { guid = guid } end)

      assert.is_false(RoutePlanner.hasEnterableLane(zoneState))
      assert.is_nil(RoutePlanner.reserveCourse(zoneState, request()))
    end)

    it("should open the lanes once the breachers leave the ship", function()
      local zoneState, ids = buildZoneState()
      seatAboard(zoneState, ids)
      zoneState.breacherSeats["SHIP-1"] = nil

      assert.is_true(RoutePlanner.hasEnterableLane(zoneState))
    end)

    it("should stop waiting for breachers aboard a sunk ship", function()
      local zoneState, ids = buildZoneState()
      seatAboard(zoneState, ids)
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      assert.is_true(RoutePlanner.hasEnterableLane(zoneState))
    end)
  end)

  describe("reserveBoatCourse", function()
    local request = {
      guid = "BOAT-1", launchPos = LaneGeometry.buildPoint(frame, -3.5 * 1852, -375), routeConfig = buildRouteConfig(),
    }

    it("should return the course and hold the slot on S_lane", function()
      local zoneState = ZoneStateFixture({ lanes = buildLanes(4) })

      local course = RoutePlanner.reserveBoatCourse(zoneState, "W2-B3", request)

      local _, beachLane = Lanes.getBeachLane(zoneState.lanes, "W2-B3")
      assert.are.same(beachLane.shorePoint, course[#course])
      assert.are.equal("BOAT-1", zoneState.parkingSlots["W2-B3"][#zoneState.parkingSlots["W2-B3"]])
    end)

  end)

  describe("lane selection tie band", function()
    it("should treat a slightly farther lane as tied and take the less-loaded one, counting a lane with no record as unloaded", function()
      -- W3 is 275 m sideways, W2 is 475 m: 200 m apart, inside a 0.5 nm (926 m) band
      local pos = LaneGeometry.buildPoint(frame, -3 * 1852, 100)

      assert.are.equal("W2", chooseWaterLane(pos, { W3 = 1 }, 0.5))
    end)
  end)

  describe("parking slots", function()
    local function fillSlots(count)
      local slotMap = {}
      for i = 1, count do slotMap[i] = "OTHER-" .. i end
      return slotMap
    end

    ---@param lanes SBJ__LanePlanState
    ---@param count integer
    ---@return SBJ__RoutePlanResult|nil
    local function reserveWithEveryLaneFilled(lanes, count)
      clearAll(lanes)
      local params = buildParams(lanes)
      Lanes.forEachBeachLane(lanes, function(beachLane)
        params.parkingSlots[beachLane.id] = fillSlots(count)
      end)

      return reserveRoute(params)
    end

    -- A beach lane runs from A_lane 3704 m seaward to E_lane 400 m inland: 4104 m, one slot per 50 m plus one
    it("should offer the last of the 83 slots and then report the lane full", function()
      assert.are.equal(83, reserveWithEveryLaneFilled(buildLanes(1), 82).slot)
      assert.is_nil(reserveWithEveryLaneFilled(buildLanes(1), 83))
    end)

    -- S_lane lies 500 m seaward of E_lane: slot 11, so the ten slots E_lane side of it stay empty
    it("should hold the slot 500 m from E_lane for a boat on S_lane and leave the slots below it empty", function()
      local lanes = buildLanes(1)
      local params = buildParams(lanes)
      local beachLane = lanes.waterLanes[1].beachLanes[1]

      reserveBoatRoute(beachLane.id, {
        lanes = lanes,
        launchPos = params.launchPos,
        routeConfig = params.routeConfig,
        parkingSlots = params.parkingSlots,
        guid = "BOAT-1",
      })

      local slots = params.parkingSlots[beachLane.id]
      assert.are.equal(11, #slots)
      assert.are.equal("BOAT-1", slots[11])
      for i = 1, 10 do
        assert.is_false(slots[i])
      end
    end)
  end)

  describe("side approach points", function()
    local function buildBoatParams(lanes, along)
      return {
        lanes = lanes,
        launchPos = LaneGeometry.buildPoint(frame, along, 0),
        routeConfig = buildRouteConfig(),
        waterLaneLoads = {},
      }
    end

    it("should not repeat the launch point when the boat is released on the launch line", function()
      local lanes = buildLanes(1)

      local course = reserveBoatRoute("W1-B2", buildBoatParams(lanes, -3 * 1852))

      -- entry on the launch line, assault point, beach assault point, shore point
      assert.are.equal(4, #course)
      assert.are.same(lanes.waterLanes[1].assaultPoint, course[2])
    end)

    it("should not repeat the assault point when the boat is released on the assault line", function()
      local lanes = buildLanes(1)

      local course = reserveBoatRoute("W1-B2", buildBoatParams(lanes, -2 * 1852))

      -- entry on the assault line, beach assault point, shore point
      assert.are.equal(3, #course)
    end)
  end)
end)
