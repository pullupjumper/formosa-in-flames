---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps ObstacleClearing Unit Tests
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("ObstacleClearing", function()
  autoRevert(before_each, after_each)

  local logStub

  before_each(function()
    logStub = stub(Logger, "log")
    stub(Logger, "error")
  end)

  local BLOCKED = constants.BEACH_LANE_STAGES.BLOCKED
  local CLEARED = constants.BEACH_LANE_STAGES.OBSTACLE_CLEARED
  local CENTER = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local frame = { origin = CENTER, bearing = BEARING }
  local CONFIG = { obstacle = { cellSizeM = 50, clearSec = 600 } }
  local zone = { name = "Penghu", landing = { obstacleArea = { "RP-O1", "RP-O2", "RP-O3", "RP-O4" } } }

  ---@return SBJ__ZoneState
  local function buildZoneState()
    local routeConfig = {
      deployLineNm = 12, launchLineNm = 3, assaultLineNm = 2,
      waterLaneSpacingM = 750, beachLaneOffsetsM = { -180, -60, 60, 180 }, shoreStandoffM = 100,
    }
    local params = {
      origin = CENTER, bearing = BEARING, count = 1, inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700, areaMarginM = 60,
      routeConfig = routeConfig,
    }
    local boats = {
      ["BOAT-ALIVE"] = { beachLaneId = "W1-B1", status = "arrived" },
      ["BOAT-DEAD"] = { beachLaneId = "W1-B2", status = "arrived" },
    }
    local zoneState = { lanes = LaneGeometry.buildLanes(params), boats = boats }
    return zoneState
  end

  before_each(function()
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
      return guid == "BOAT-ALIVE" and { guid = guid } or nil
    end)
    stub(GameApi, "ScenEdit_GetReferencePoints").returns({
      LaneGeometry.buildPoint(frame, 0, -500),
      LaneGeometry.buildPoint(frame, 0, 500),
      LaneGeometry.buildPoint(frame, 300, 500),
      LaneGeometry.buildPoint(frame, 300, -500),
    })
  end)

  ---@param cells SBJ__ObstacleCellEntry[]
  ---@param state string
  ---@return integer
  local function countState(cells, state)
    local count = 0
    for _, cell in ipairs(cells) do
      if cell.state == state then count = count + 1 end
    end
    return count
  end

  it("should tile the obstacle area and mark the living boat's lane as clearing", function()
    local zoneState = buildZoneState()

    ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000)

    assert.are.equal(1000, zoneState.obstacleStartedAt)
    assert.are.equal(120, #zoneState.obstacle.cells) -- 6 x 20 cells
    assert.are.equal(6, countState(zoneState.obstacle.cells, constants.OBSTACLE_CELL_STATES.CLEARING))
  end)

  it("should not clear before clearSec has passed", function()
    local zoneState = buildZoneState()
    ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000)

    assert.is_false(ObstacleClearing.updateObstacleClearing(CONFIG, zone, zoneState, 1500))
    assert.are.equal(BLOCKED, zoneState.lanes.waterLanes[1].beachLanes[1].stage)
  end)

  it("should clear cells and open only lanes whose boat is alive after clearSec", function()
    local zoneState = buildZoneState()
    ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000)

    local done = ObstacleClearing.updateObstacleClearing(CONFIG, zone, zoneState, 1600)
    local beachLanes = zoneState.lanes.waterLanes[1].beachLanes

    assert.is_true(done)
    assert.are.equal(CLEARED, beachLanes[1].stage)
    assert.are.equal(BLOCKED, beachLanes[2].stage)
    assert.are.equal(BLOCKED, beachLanes[3].stage)
    assert.are.equal(6, countState(zoneState.obstacle.cells, constants.OBSTACLE_CELL_STATES.CLEARED))
    local route = { beachLanes[1].shorePoint, beachLanes[1].endPoint }
    assert.is_true(LaneGeometry.isRouteClear(route, zoneState.obstacle.cells))
  end)

  it("should name the zone in the clearing report", function()
    local zoneState = buildZoneState()
    ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000)
    logStub:clear()

    ObstacleClearing.updateObstacleClearing(CONFIG, zone, zoneState, 1600)

    local text = logStub.calls[1].vals[2]
    assert.truthy(text:find("zone=Penghu: Clear obstacles", 1, true))
    assert.truthy(text:find("beachLane=W1-B1", 1, true))
  end)

  it("should report that clearing started and tag the cells in front of a landed boat with its beach lane", function()
    local zoneState = buildZoneState()

    local isStarted = ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000)

    assert.is_true(isStarted)
    local tagged = 0
    for _, cell in ipairs(zoneState.obstacle.cells) do
      if cell.state == constants.OBSTACLE_CELL_STATES.CLEARING then
        assert.are.equal("W1-B1", cell.beachLaneId)
        tagged = tagged + 1
      else
        assert.is_nil(cell.beachLaneId)
      end
    end
    assert.are.equal(6, tagged)
  end)

  it("should not start and should change nothing when the zone has no lanes", function()
    local zoneState = { boats = {} }

    assert.is_false(ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000))
    assert.is_nil(zoneState.obstacle)
    assert.is_nil(zoneState.obstacleStartedAt)
  end)

  it("should clear at once in fast-forward without waiting for clearSec", function()
    local zoneState = buildZoneState()
    ObstacleClearing.startObstacleClearing(CONFIG, zone, zoneState, 1000)
    local config = { obstacle = CONFIG.obstacle, debug = { enabled = true } }

    assert.is_true(ObstacleClearing.updateObstacleClearing(config, zone, zoneState, 1000))
    assert.are.equal(CLEARED, zoneState.lanes.waterLanes[1].beachLanes[1].stage)
  end)
end)
