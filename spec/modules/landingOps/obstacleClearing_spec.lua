---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps ObstacleClearing Unit Tests
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")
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

  local BLOCKED = constants.BEACH_LANE_PHASES.BLOCKED
  local CLEARED = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED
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
      ["BOAT-ALIVE"] = { beachLaneId = "W1-B1", phase = "arrived" },
      ["BOAT-DEAD"] = { beachLaneId = "W1-B2", phase = "arrived" },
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

    ObstacleClearing.buildCells(CONFIG, zone, zoneState)

    assert.are.equal(120, #zoneState.obstacle.cells) -- 6 x 20 cells
    assert.are.equal(120, countState(zoneState.obstacle.cells, constants.OBSTACLE_CELL_STATES.INTACT))
    assert.truthy(logStub.calls[1].vals[2]:find("zone=Penghu: Build obstacle cells", 1, true))
  end)

  it("should measure the obstacle area's depth along the lanes", function()
    local zoneState = buildZoneState()

    ObstacleClearing.buildCells(CONFIG, zone, zoneState)

    assert.is_true(math.abs(zoneState.obstacle.depthM - 300) < 1)
  end)

  it("should clear only the cleared lane's cells and let a route through it", function()
    local zoneState = buildZoneState()
    ObstacleClearing.buildCells(CONFIG, zone, zoneState)
    local beachLanes = zoneState.lanes.waterLanes[1].beachLanes

    ObstacleClearing.clearLane(zoneState, beachLanes[1])

    assert.are.equal(CLEARED, beachLanes[1].phase)
    assert.are.equal(BLOCKED, beachLanes[2].phase)
    assert.are.equal(6, countState(zoneState.obstacle.cells, constants.OBSTACLE_CELL_STATES.CLEARED))
    assert.is_true(LaneGeometry.isRouteClear({ beachLanes[1].shorePoint, beachLanes[1].endPoint }, zoneState.obstacle.cells))
    assert.is_false(LaneGeometry.isRouteClear({ beachLanes[2].shorePoint, beachLanes[2].endPoint }, zoneState.obstacle.cells))
  end)

  it("should keep a sealed lane sealed when its cells are cleared", function()
    local zoneState = buildZoneState()
    local beachLane = zoneState.lanes.waterLanes[1].beachLanes[1]
    beachLane.phase = constants.BEACH_LANE_PHASES.SEALED

    ObstacleClearing.clearLane(zoneState, beachLane)

    assert.are.equal(constants.BEACH_LANE_PHASES.SEALED, beachLane.phase)
  end)

  it("should report a cleared lane only once some lane is through its obstacles", function()
    local zoneState = buildZoneState()
    local beachLanes = zoneState.lanes.waterLanes[1].beachLanes
    beachLanes[2].phase = constants.BEACH_LANE_PHASES.SEALED

    assert.is_false(ObstacleClearing.hasClearedLane(zoneState))

    beachLanes[3].phase = constants.BEACH_LANE_PHASES.OPEN

    assert.is_true(ObstacleClearing.hasClearedLane(zoneState))
  end)
end)

describe("ObstacleClearing.update", function()
  autoRevert(before_each, after_each)

  local LANE_PHASES = constants.BEACH_LANE_PHASES
  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local frame = { origin = ORIGIN, bearing = BEARING }
  local zone = { name = "Sishu", movement = { holdingAreas = { deployLine = { "RP-LST" }, mothership = { "RP-ANC" } } } }

  local logStub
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

  ---@return table
  local function buildConfig()
    return {
      route = buildRouteConfig(),
      breachPassDepthM = 100,
      obstacle = { cellSizeM = 50, clearSec = 600 },
      landMine = { breachersPerLane = 2, clearSec = 900 },
    }
  end

  ---@return SBJ__ZoneState
  local function buildZoneState()
    return ZoneStateFixture({
      lanes = LaneGeometry.buildLanes({
        origin = ORIGIN, bearing = BEARING, count = 1,
        inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
        areaMarginM = 60, routeConfig = buildRouteConfig(),
      }),
      obstacle = { cells = {} },
    })
  end

  ---@param zoneState SBJ__ZoneState
  ---@param index integer
  ---@return SBJ__BeachLaneEntry
  local function beachLane(zoneState, index)
    return zoneState.lanes.waterLanes[1].beachLanes[index]
  end

  ---@param guid string
  ---@param lateral number
  ---@param zbd integer ZBD-05 cargo aboard
  ---@return table
  local function addShip(guid, lateral, zbd)
    local pos = LaneGeometry.buildPoint(frame, -20000, lateral)
    local cargo = {}
    for i = 1, zbd do table.insert(cargo, { guid = guid .. "-ZBD-" .. i, dbid = constants.PLATFORMS.ZBD05 }) end
    units[guid] = {
      guid = guid, latitude = pos.latitude, longitude = pos.longitude,
      cargo = { [1] = { cargo = cargo } },
      inArea = function() return true end,
    }
    return units[guid]
  end

  ---@param guid string
  ---@return table
  local function addVehicle(guid)
    local pos = LaneGeometry.buildPoint(frame, -3000, 0)
    units[guid] = { guid = guid, latitude = pos.latitude, longitude = pos.longitude }
    return units[guid]
  end

  ---@param text string
  ---@return boolean
  local function hasLog(text)
    for _, call in ipairs(logStub.calls) do
      if type(call.vals[2]) == "string" and call.vals[2]:find(text, 1, true) then
        return true
      end
    end
    return false
  end

  before_each(function()
    units, ranges = {}, {}
    logStub = stub(Logger, "log")
    stub(Logger, "error")
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return units[guid] end)
    stub(GameApi, "Tool_Range").invokes(function(guid) return ranges[guid] or 5 end)
    stub(GameApi, "ScenEdit_SetUnit")
  end)

  describe("update", function()
    ---@param stage string
    ---@param status string
    ---@return SBJ__ZoneState
    local function buildLaneWithBreachers(stage, status)
      local zoneState = buildZoneState()
      for i = 1, 4 do beachLane(zoneState, i).phase = LANE_PHASES.SEALED end
      beachLane(zoneState, 1).phase = stage
      zoneState.breacherSeats = {}
      zoneState.breachers = {
        ["BR-1"] = { beachLaneId = "W1-B1", slot = 1, phase = status },
        ["BR-2"] = { beachLaneId = "W1-B1", slot = 2, phase = status },
      }
      addVehicle("BR-1")
      addVehicle("BR-2")
      return zoneState
    end

    it("should breach a blocked lane after a breacher waits clearSec at S_lane, then send the breachers to the front",
      function()
        local config = buildConfig()
        local zoneState = buildLaneWithBreachers(LANE_PHASES.BLOCKED, "toShore")
        ranges["BR-1"] = 0

        ObstacleClearing.update(config, zone, zoneState, 1000)
        ObstacleClearing.update(config, zone, zoneState, 1599)
        assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)

        ObstacleClearing.update(config, zone, zoneState, 1600)

        local lane = beachLane(zoneState, 1)
        assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, lane.phase)
        assert.are.equal("toFront", zoneState.breachers["BR-2"].phase)
        assert.are.same({ lane.shorePoint, lane.endPoint }, units["BR-1"].course)
      end)

    it("should take one obstacle pass per breachPassDepthM of depth", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.BLOCKED, "toShore")
      zoneState.obstacle.depthM = 250
      ranges["BR-1"] = 0

      ObstacleClearing.update(config, zone, zoneState, 1000)
      ObstacleClearing.update(config, zone, zoneState, 2799)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)

      ObstacleClearing.update(config, zone, zoneState, 2800)

      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)
    end)

    ---Lanes 1 and 2 blocked with their breachers still aboard; boat 1 is ashore and boat 2 is stuck at sea
    ---@return SBJ__ZoneState
    local function buildLanesWithBoats()
      local zoneState = buildZoneState()
      for i = 3, 4 do beachLane(zoneState, i).phase = LANE_PHASES.SEALED end
      addShip("LST-1", 0, 4)
      zoneState.breacherSeats = { ["LST-1"] = { { beachLaneId = "W1-B1", slot = 1 }, { beachLaneId = "W1-B2", slot = 1 } } }
      zoneState.breachers = {}
      zoneState.assaultBoats = {
        ["BOAT-1"] = { beachLaneId = "W1-B1", phase = "arrived" },
        ["BOAT-2"] = { beachLaneId = "W1-B2", phase = "launched" },
      }
      addVehicle("BOAT-1")
      addVehicle("BOAT-2")
      return zoneState
    end

    it("should breach the lane of a landed boat after clearSec while another lane's boat is still at sea", function()
      local config = buildConfig()
      local zoneState = buildLanesWithBoats()

      ObstacleClearing.update(config, zone, zoneState, 1000)
      ObstacleClearing.update(config, zone, zoneState, 1599)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)

      ObstacleClearing.update(config, zone, zoneState, 1600)

      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 2).phase)
      assert.is_true(hasLog("event=obstacle_cleared"))
    end)

    it("should stop the obstacle timer when the landed boat is destroyed", function()
      local config = buildConfig()
      local zoneState = buildLanesWithBoats()
      ObstacleClearing.update(config, zone, zoneState, 1000)
      units["BOAT-1"] = nil

      ObstacleClearing.update(config, zone, zoneState, 1600)

      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)
    end)

    it("should breach a landed boat's lane at once in fast-forward", function()
      local config = buildConfig()
      config.debug = { enabled = true, startPhase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING }
      local zoneState = buildLanesWithBoats()

      ObstacleClearing.update(config, zone, zoneState, 1000)

      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 2).phase)
    end)

    it("should restart the obstacle timer when no breacher is left at S_lane", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.BLOCKED, "toShore")
      ranges["BR-1"] = 0
      ObstacleClearing.update(config, zone, zoneState, 1000)
      ranges["BR-1"] = 5
      ObstacleClearing.update(config, zone, zoneState, 1300)
      ranges["BR-1"] = 0
      ObstacleClearing.update(config, zone, zoneState, 1400)

      ObstacleClearing.update(config, zone, zoneState, 1700)

      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)
    end)

    it("should open the lane after a breacher waits landMine.clearSec at the minefield front", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      ranges["BR-2"] = 0

      ObstacleClearing.update(config, zone, zoneState, 1000)
      ObstacleClearing.update(config, zone, zoneState, 1899)
      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)

      ObstacleClearing.update(config, zone, zoneState, 1900)

      assert.are.equal(LANE_PHASES.OPEN, beachLane(zoneState, 1).phase)
      assert.is_true(hasLog("event=mines_cleared"))
    end)

    it("should clear a land minefield exactly breachPassDepthM deep in one pass and a deeper one in two", function()
      local config = buildConfig()
      local oneDeep = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      oneDeep.landMinefieldDepthM = 100
      ranges["BR-2"] = 0
      ObstacleClearing.update(config, zone, oneDeep, 1000)
      ObstacleClearing.update(config, zone, oneDeep, 1900)
      assert.are.equal(LANE_PHASES.OPEN, beachLane(oneDeep, 1).phase)

      local twoDeep = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      twoDeep.landMinefieldDepthM = 150
      ObstacleClearing.update(config, zone, twoDeep, 1000)
      ObstacleClearing.update(config, zone, twoDeep, 2799)
      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(twoDeep, 1).phase)

      ObstacleClearing.update(config, zone, twoDeep, 2800)

      assert.are.equal(LANE_PHASES.OPEN, beachLane(twoDeep, 1).phase)
    end)

    it("should seal the lane for good when both breachers are killed while clearing mines", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      ranges["BR-1"] = 0
      ObstacleClearing.update(config, zone, zoneState, 1000)

      TrackedUnits.remove(zoneState, "BR-1")
      units["BR-2"] = nil
      ObstacleClearing.update(config, zone, zoneState, 1500)
      ObstacleClearing.update(config, zone, zoneState, 5000)

      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 1).phase)
      assert.is_true(hasLog("event=sealed"))
    end)

    it("should seal a lane whose breacher seats sank with their ship", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      zoneState.breachers = {}
      zoneState.breacherSeats = { ["LST-1"] = { { beachLaneId = "W1-B1", slot = 1 } } }
      addShip("LST-1", 0, 1)

      ObstacleClearing.update(config, zone, zoneState, 1000)
      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)

      TrackedUnits.remove(zoneState, "LST-1")
      ObstacleClearing.update(config, zone, zoneState, 1100)

      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 1).phase)
    end)
  end)
end)
