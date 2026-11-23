---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps ObstacleClearing Unit Tests
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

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
    local zoneState = ZoneStateFixture({ lanes = LaneGeometry.buildLanes(params), assaultBoats = boats })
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

  it("should tile the obstacle area with every cell intact", function()
    local zoneState = buildZoneState()

    assert.is_true(ObstacleClearing.buildCells(CONFIG, zone, zoneState))

    assert.are.equal(120, #zoneState.obstacle.cells) -- 6 x 20 cells
    assert.are.equal(120, countState(zoneState.obstacle.cells, constants.OBSTACLE_CELL_STATES.INTACT))
    assert.truthy(logStub.calls[1].vals[2]:find("zone=Penghu: Build obstacle cells", 1, true))
  end)

  it("should build nothing when the zone has no lanes", function()
    local zoneState = ZoneStateFixture({ assaultBoats = {} })

    assert.is_false(ObstacleClearing.buildCells(CONFIG, zone, zoneState))
    assert.is_nil(zoneState.obstacle)
  end)

  it("should clear only the cleared lane's cells and let a route through it", function()
    local zoneState = buildZoneState()
    ObstacleClearing.buildCells(CONFIG, zone, zoneState)
    local beachLanes = zoneState.lanes.waterLanes[1].beachLanes

    ObstacleClearing.clearLane(zoneState, beachLanes[1])

    assert.are.equal(CLEARED, beachLanes[1].stage)
    assert.are.equal(BLOCKED, beachLanes[2].stage)
    assert.are.equal(6, countState(zoneState.obstacle.cells, constants.OBSTACLE_CELL_STATES.CLEARED))
    assert.is_true(LaneGeometry.isRouteClear({ beachLanes[1].shorePoint, beachLanes[1].endPoint }, zoneState.obstacle.cells))
    assert.is_false(LaneGeometry.isRouteClear({ beachLanes[2].shorePoint, beachLanes[2].endPoint }, zoneState.obstacle.cells))
  end)

  it("should keep a sealed lane sealed when its cells are cleared", function()
    local zoneState = buildZoneState()
    local beachLane = zoneState.lanes.waterLanes[1].beachLanes[1]
    beachLane.stage = constants.BEACH_LANE_STAGES.SEALED

    ObstacleClearing.clearLane(zoneState, beachLane)

    assert.are.equal(constants.BEACH_LANE_STAGES.SEALED, beachLane.stage)
  end)

  it("should report a cleared lane only once some lane is through its obstacles", function()
    local zoneState = buildZoneState()
    local beachLanes = zoneState.lanes.waterLanes[1].beachLanes
    beachLanes[2].stage = constants.BEACH_LANE_STAGES.SEALED

    assert.is_false(ObstacleClearing.hasClearedLane(zoneState))

    beachLanes[3].stage = constants.BEACH_LANE_STAGES.OPEN

    assert.is_true(ObstacleClearing.hasClearedLane(zoneState))
  end)
end)
