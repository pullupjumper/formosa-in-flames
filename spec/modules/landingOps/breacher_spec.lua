---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps Breacher Unit Tests
local Breacher = require("src.modules.landingOps.breacher")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("Breacher", function()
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

  describe("assignSeats", function()
    it("should seat each lane's breachers aboard the ship nearest the lane", function()
      local zoneState = buildZoneState()
      local ships = { addShip("LST-L", -300, 4), addShip("LST-R", 300, 4) }

      assert.is_true(Breacher.assignSeats(buildConfig(), zone, zoneState, ships))

      assert.are.same({
        { beachLaneId = "W1-B1", slot = 1 }, { beachLaneId = "W1-B1", slot = 2 },
        { beachLaneId = "W1-B2", slot = 1 }, { beachLaneId = "W1-B2", slot = 2 },
      }, zoneState.breacherSeats["LST-L"])
      assert.are.equal(4, #zoneState.breacherSeats["LST-R"])
      assert.are.equal(2, beachLane(zoneState, 4).breacherSlots)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 4).phase)
    end)

    it("should seal lanes left without a seat when the ships carry too few ZBD-05s, and warn", function()
      local zoneState = buildZoneState()

      Breacher.assignSeats(buildConfig(), zone, zoneState, { addShip("LST-L", -300, 3) })

      assert.are.equal(2, beachLane(zoneState, 1).breacherSlots)
      assert.are.equal(1, beachLane(zoneState, 2).breacherSlots)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 2).phase)
      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 3).phase)
      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 4).phase)
      assert.is_true(hasLog("breachers_short"))
      assert.is_true(hasLog("beachLane=W1-B3 event=sealed"))
    end)

    it("should not mark seats when the zone has no lanes", function()
      assert.is_false(Breacher.assignSeats(buildConfig(), zone, {}, {}))
    end)
  end)

  describe("launch", function()
    it("should stop a breacher at S_lane when its lane is still blocked", function()
      local zoneState = buildZoneState()
      local unit = addVehicle("BR-1")

      Breacher.launch(buildConfig(), zoneState, unit, { beachLaneId = "W1-B1", slot = 1 })

      local course = unit.course

      assert.are.same(beachLane(zoneState, 1).shorePoint, course[#course])
      assert.are.equal("toShore", zoneState.breachers["BR-1"].phase)
      assert.are.equal("BR-1", zoneState.parkingSlots["W1-B1"][1])
    end)

    it("should drive a breacher to its front slot when the lane's obstacles are cleared", function()
      local zoneState = buildZoneState()
      beachLane(zoneState, 1).phase = LANE_PHASES.OBSTACLE_CLEARED
      local unit = addVehicle("BR-2")

      Breacher.launch(buildConfig(), zoneState, unit, { beachLaneId = "W1-B1", slot = 2 })

      local course = unit.course

      local slotPoint = RoutePlanner.buildSlotPoint(beachLane(zoneState, 1), 2, buildRouteConfig())
      assert.are.same(slotPoint, course[#course])
      assert.are.equal("toFront", zoneState.breachers["BR-2"].phase)
      assert.are.same({ false, "BR-2" }, zoneState.parkingSlots["W1-B1"])
    end)
  end)

  describe("parking slots", function()
    it("should keep the breachers' front slots out of reach of other ACVs", function()
      local zoneState = buildZoneState()
      for i = 1, 4 do beachLane(zoneState, i).phase = LANE_PHASES.OBSTACLE_CLEARED end
      beachLane(zoneState, 1).breacherSlots = 2

      local plan = RoutePlanner.reserveCourse(zoneState, {
        guid = "ACV-1", launchPos = ORIGIN, routeConfig = buildRouteConfig(),
      })

      assert.are.equal("W1-B1", plan.beachLaneId)
      assert.are.equal(3, plan.slot)
    end)

    it("should not route new ACVs into a sealed lane", function()
      local zoneState = buildZoneState()
      beachLane(zoneState, 1).phase = LANE_PHASES.SEALED
      beachLane(zoneState, 2).phase = LANE_PHASES.OBSTACLE_CLEARED

      local plan = RoutePlanner.reserveCourse(zoneState, {
        guid = "ACV-1", launchPos = ORIGIN, routeConfig = buildRouteConfig(),
      })

      assert.are.equal("W1-B2", plan.beachLaneId)
    end)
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

        Breacher.update(config, zone, zoneState, 1000)
        Breacher.update(config, zone, zoneState, 1599)
        assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)

        Breacher.update(config, zone, zoneState, 1600)

        local lane = beachLane(zoneState, 1)
        assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, lane.phase)
        assert.are.equal("toFront", zoneState.breachers["BR-2"].phase)
        assert.are.same({ lane.shorePoint, lane.endPoint }, units["BR-1"].course)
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

      Breacher.update(config, zone, zoneState, 1000)
      Breacher.update(config, zone, zoneState, 1599)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)

      Breacher.update(config, zone, zoneState, 1600)

      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 2).phase)
      assert.is_true(hasLog("event=obstacle_cleared"))
    end)

    it("should stop the obstacle timer when the landed boat is destroyed", function()
      local config = buildConfig()
      local zoneState = buildLanesWithBoats()
      Breacher.update(config, zone, zoneState, 1000)
      units["BOAT-1"] = nil

      Breacher.update(config, zone, zoneState, 1600)

      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)
    end)

    it("should breach a landed boat's lane at once in fast-forward", function()
      local config = buildConfig()
      config.debug = { enabled = true, startPhase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING }
      local zoneState = buildLanesWithBoats()

      Breacher.update(config, zone, zoneState, 1000)

      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 2).phase)
    end)

    it("should restart the obstacle timer when no breacher is left at S_lane", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.BLOCKED, "toShore")
      ranges["BR-1"] = 0
      Breacher.update(config, zone, zoneState, 1000)
      ranges["BR-1"] = 5
      Breacher.update(config, zone, zoneState, 1300)
      ranges["BR-1"] = 0
      Breacher.update(config, zone, zoneState, 1400)

      Breacher.update(config, zone, zoneState, 1700)

      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 1).phase)
    end)

    it("should open the lane after a breacher waits landMine.clearSec at the minefield front", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      ranges["BR-2"] = 0

      Breacher.update(config, zone, zoneState, 1000)
      Breacher.update(config, zone, zoneState, 1899)
      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)

      Breacher.update(config, zone, zoneState, 1900)

      assert.are.equal(LANE_PHASES.OPEN, beachLane(zoneState, 1).phase)
      assert.is_true(hasLog("event=mines_cleared"))
    end)

    it("should seal the lane for good when both breachers are killed while clearing mines", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      ranges["BR-1"] = 0
      Breacher.update(config, zone, zoneState, 1000)

      TrackedUnits.remove(zoneState, "BR-1")
      units["BR-2"] = nil
      Breacher.update(config, zone, zoneState, 1500)
      Breacher.update(config, zone, zoneState, 5000)

      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 1).phase)
      assert.is_true(hasLog("event=sealed"))
    end)

    it("should seal a lane whose breacher seats sank with their ship", function()
      local config = buildConfig()
      local zoneState = buildLaneWithBreachers(LANE_PHASES.OBSTACLE_CLEARED, "toFront")
      zoneState.breachers = {}
      zoneState.breacherSeats = { ["LST-1"] = { { beachLaneId = "W1-B1", slot = 1 } } }
      addShip("LST-1", 0, 1)

      Breacher.update(config, zone, zoneState, 1000)
      assert.are.equal(LANE_PHASES.OBSTACLE_CLEARED, beachLane(zoneState, 1).phase)

      TrackedUnits.remove(zoneState, "LST-1")
      Breacher.update(config, zone, zoneState, 1100)

      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 1).phase)
    end)
  end)

  describe("takeSeats", function()
    it("should hand the ship's seats over once", function()
      local zoneState = ZoneStateFixture({ breacherSeats = { ["LST-1"] = { { beachLaneId = "W1-B1", slot = 1 } } } })

      assert.are.equal(1, #Breacher.takeSeats(zoneState, "LST-1"))
      assert.are.equal(0, #Breacher.takeSeats(zoneState, "LST-1"))
    end)
  end)
end)
