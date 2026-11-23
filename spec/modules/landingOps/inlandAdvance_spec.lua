---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps InlandAdvance Unit Tests
local InlandAdvance = require("src.modules.landingOps.inlandAdvance")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("InlandAdvance", function()
  autoRevert(before_each, after_each)

  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local zone = { name = "Sishu" }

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
end)
