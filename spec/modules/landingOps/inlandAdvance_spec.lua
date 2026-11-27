---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps InlandAdvance Unit Tests
local InlandAdvance = require("src.modules.landingOps.inlandAdvance")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local Utils = require("src.utils.utils")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("InlandAdvance", function()
  autoRevert(before_each, after_each)

  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local AIRFIELD_AREA = { "AF-1", "AF-2" }
  local zone = {
    name = "Sishu",
    air = { transportHelicopter = { zone = {} } },
    landing = {},
  }

  ---@type table<string, table>
  local units
  ---@type table<string, number>
  local ranges

  ---@return SBJ__RouteConfig
  local function buildRouteConfig()
    return {
      deployLineNm = 12, launchLineNm = 3, assaultLineNm = 2,
      waterLaneSpacingM = 750, beachLaneOffsetsM = { -180, -60, 60, 180 }, shoreStandoffM = 100,
      columnSpacingM = 100, queueDepth = 5, queueSpacingM = 50, laneTieNm = 0.5, laneTieM = 100, arrivalNm = 0.1,
    }
  end

  local amphibOps = { route = buildRouteConfig() }

  ---Lane W1-B1 with BR-1, BR-2, ACV-3 and the hovercraft HC-4 parked in slots 1 to 4
  ---@param stage string
  ---@return SBJ__ZoneState
  local function buildZoneState(stage)
    local lanes = LaneGeometry.buildLanes({
      origin = ORIGIN, bearing = BEARING, count = 1,
      inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
      areaMarginM = 60, routeConfig = buildRouteConfig(),
    })
    lanes.waterLanes[1].beachLanes[1].phase = stage
    for _, guid in ipairs({ "BR-1", "BR-2", "ACV-3", "HC-4" }) do
      units[guid] = { guid = guid }
      ranges[guid] = 0
    end
    return ZoneStateFixture({
      lanes = lanes,
      parkingSlots = { ["W1-B1"] = { "BR-1", "BR-2", "ACV-3", "HC-4" } },
      acvWave = { guids = { zbd05 = { "BR-1", "BR-2" }, ztd05 = { "ACV-3" } }, pausedAt = {}, isFirstWaveFull = false },
    })
  end

  before_each(function()
    units, ranges = {}, {}
    stub(Logger, "log")
    stub(Logger, "error")
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return units[guid] end)
    stub(GameApi, "Tool_Range").invokes(function(guid) return ranges[guid] end)
    stub(GameApi, "ScenEdit_SetUnit")
  end)

  it("should move the parked column across the minefield in order, front vehicle deepest, and leave the hovercraft",
    function()
      local zoneState = buildZoneState(constants.BEACH_LANE_PHASES.OPEN)
      local lane = zoneState.lanes.waterLanes[1].beachLanes[1]

      InlandAdvance.update(amphibOps, zone, zoneState)

      assert.are.same({ false, false, false, "HC-4" }, zoneState.parkingSlots["W1-B1"])
      assert.are.same({ "BR-1", "BR-2", "ACV-3" }, zoneState.rallySlots["W1-B1"])
      assert.are.same({ lane.endPoint, lane.rallyPoint }, units["BR-1"].course)
      assert.are.same(RoutePlanner.buildRallySlotPoint(lane, 3, buildRouteConfig()), units["ACV-3"].course[2])
      assert.is_nil(units["HC-4"].course)
    end)

  it("should park the column inside the cleared minefield once the row past it is full", function()
    local zoneState = buildZoneState(constants.BEACH_LANE_PHASES.OPEN)
    local lane = zoneState.lanes.waterLanes[1].beachLanes[1]
    local rowPastMinefield = (1700 - 700) / buildRouteConfig().queueSpacingM + 1
    local rallyMap = {}
    for slot = 1, rowPastMinefield do
      rallyMap[slot] = "OLD-" .. slot
      units[rallyMap[slot]] = { guid = rallyMap[slot] }
    end
    zoneState.rallySlots["W1-B1"] = rallyMap

    InlandAdvance.update(amphibOps, zone, zoneState)

    assert.are.equal("BR-1", zoneState.rallySlots["W1-B1"][rowPastMinefield + 1])
    assert.are.equal("ACV-3", zoneState.rallySlots["W1-B1"][rowPastMinefield + 3])
    local depthM = LaneGeometry.projectPoint(LaneGeometry.buildFrame(zoneState.lanes), units["ACV-3"].course[2])
    assert(depthM > 400 and depthM < 700, "parked between E_lane and the minefield exit")
    assert.are.same({ lane.endPoint, units["ACV-3"].course[2] }, units["ACV-3"].course)
  end)

  it("should keep one spacing clear of E_lane when the whole lane is full", function()
    local zoneState = buildZoneState(constants.BEACH_LANE_PHASES.OPEN)
    local lane = zoneState.lanes.waterLanes[1].beachLanes[1]
    local routeConfig = buildRouteConfig()
    local count = RoutePlanner.countRallySlots(lane, routeConfig)

    local lastPoint = RoutePlanner.buildRallySlotPoint(lane, count, routeConfig)
    local frame = LaneGeometry.buildFrame(zoneState.lanes)

    assert.are.equal(26, count)
    assert.is_near(450, (LaneGeometry.projectPoint(frame, lastPoint)), 0.5)
  end)

  it("should leave an ACV still driving to its slot until it gets there", function()
    local zoneState = buildZoneState(constants.BEACH_LANE_PHASES.OPEN)
    ranges["ACV-3"] = 2

    InlandAdvance.update(amphibOps, zone, zoneState)
    assert.are.equal("ACV-3", zoneState.parkingSlots["W1-B1"][3])

    ranges["ACV-3"] = 0
    InlandAdvance.update(amphibOps, zone, zoneState)
    assert.are.equal("ACV-3", zoneState.rallySlots["W1-B1"][3])
  end)

  it("should keep the column in front of the minefield while the lane is not open", function()
    for _, stage in ipairs({ constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED, constants.BEACH_LANE_PHASES.SEALED }) do
      local zoneState = buildZoneState(stage)

      InlandAdvance.update(amphibOps, zone, zoneState)

      assert.are.same({ "BR-1", "BR-2", "ACV-3", "HC-4" }, zoneState.parkingSlots["W1-B1"])
      assert.is_nil(units["BR-1"].course)
    end
  end)

  describe("march to the airfield", function()
    local FRAME = { origin = ORIGIN, bearing = BEARING }
    local routeConfig = buildRouteConfig()
    local marchZone
    ---@type table<string, CMO__Location>
    local referencePoints

    before_each(function()
      referencePoints = {
        ["AF-1"] = LaneGeometry.buildPoint(FRAME, 6000, 1900),
        ["AF-2"] = LaneGeometry.buildPoint(FRAME, 6000, 2100),
        ["WP-A"] = LaneGeometry.buildPoint(FRAME, 3000, 0),
        ["WP-B"] = LaneGeometry.buildPoint(FRAME, 4500, 600),
      }
      stub(GameApi, "ScenEdit_GetReferencePoints").invokes(function(opts)
        local points = {}
        for _, name in ipairs(opts.area) do
          table.insert(points, referencePoints[name])
        end
        return points
      end)
      stub(GameApi, "ScenEdit_GetReferencePoint").invokes(function(opts) return referencePoints[opts.name] end)
      marchZone = {
        name = "Sishu",
        air = { transportHelicopter = { zone = AIRFIELD_AREA } },
        landing = { inlandRoute = { "WP-A", "WP-B" } },
      }
    end)

    ---@return SBJ__ZoneState
    local function buildMarchState()
      local zoneState = buildZoneState(constants.BEACH_LANE_PHASES.OPEN)
      zoneState.parkingSlots["W1-B1"] = { "HC-4" }
      zoneState.rallySlots["W1-B1"] = { "BR-1", "BR-2", "ACV-3" }
      return zoneState
    end

    it("should send a vehicle at its rally slot along the route to its objective slot", function()
      local zoneState = buildMarchState()

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      assert.are.same({ "BR-1", "BR-2", "ACV-3" }, zoneState.objectiveSlots["W1-B1"])
      assert.are.same({ false, false, false }, zoneState.rallySlots["W1-B1"])
      local course = units["BR-1"].course
      assert.are.equal(3, #course)
      assert.is_true(LaneGeometry.calculateDistanceM(course[1], referencePoints["WP-A"]) < 400)
      assert.is_true(LaneGeometry.calculateDistanceM(course[2], referencePoints["WP-B"]) < 400)
      local queueGap = LaneGeometry.calculateDistanceM(units["BR-1"].course[3], units["BR-2"].course[3])
      assert.is_near(routeConfig.queueSpacingM, queueGap, 0.5)
    end)

    it("should leave a vehicle that has not reached its rally slot", function()
      local zoneState = buildMarchState()
      ranges["ACV-3"] = 2

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      assert.are.same({ false, false, "ACV-3" }, zoneState.rallySlots["W1-B1"])
      assert.is_nil(units["ACV-3"].course)
    end)

    it("should not order a marched vehicle again", function()
      local zoneState = buildMarchState()
      InlandAdvance.update(amphibOps, marchZone, zoneState)
      units["BR-1"].course = nil

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      assert.is_nil(units["BR-1"].course)
      assert.are.same({ "BR-1", "BR-2", "ACV-3" }, zoneState.objectiveSlots["W1-B1"])
    end)

    it("should free the rally slot so the next parked vehicle crosses the minefield on the same tick", function()
      local zoneState = buildMarchState()
      zoneState.parkingSlots["W1-B1"] = { false, false, false, "ACV-5" }
      units["ACV-5"] = { guid = "ACV-5" }
      ranges["ACV-5"] = 0
      zoneState.acvWave.guids.ztd05 = { "ACV-3", "ACV-5" }

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      assert.are.equal("ACV-5", zoneState.rallySlots["W1-B1"][1])
    end)

    it("should keep the columns of two lanes side by side along a route that turns", function()
      local zoneState = buildMarchState()
      local lanes = zoneState.lanes.waterLanes[1].beachLanes
      lanes[4].phase = constants.BEACH_LANE_PHASES.OPEN
      zoneState.rallySlots["W1-B1"] = { "BR-1" }
      zoneState.rallySlots["W1-B4"] = { "BR-2" }

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      local left, right = units["BR-1"].course, units["BR-2"].course
      assert.are.equal(#left, #right)
      for i = 1, #left do
        assert.is_true(LaneGeometry.calculateDistanceM(left[i], right[i]) > 300)
      end
      local lastLegBearing = math.deg(Utils.atan2(
        (referencePoints["AF-1"].longitude - referencePoints["WP-B"].longitude) * math.cos(math.rad(25)),
        referencePoints["AF-1"].latitude - referencePoints["WP-B"].latitude))
      local lastLegFrame = { origin = ORIGIN, bearing = lastLegBearing }
      local _, leftLateral = LaneGeometry.projectPoint(lastLegFrame, left[#left])
      local _, rightLateral = LaneGeometry.projectPoint(lastLegFrame, right[#right])
      assert.is_true(leftLateral < rightLateral)
      assert.is_near(360, rightLateral - leftLateral, 20)
    end)

    it("should march straight to the airfield when the zone has no route", function()
      marchZone.landing.inlandRoute = nil
      local zoneState = buildMarchState()

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      assert.are.equal(1, #units["BR-1"].course)
    end)

    it("should leave the vehicles where they are when the airfield has no reference points", function()
      marchZone.air.transportHelicopter.zone = {}
      local zoneState = buildMarchState()

      InlandAdvance.update(amphibOps, marchZone, zoneState)

      assert.are.same({ "BR-1", "BR-2", "ACV-3" }, zoneState.rallySlots["W1-B1"])
      assert.is_nil(units["BR-1"].course)
    end)
  end)
end)
