---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps MineClearing Unit Tests
local MineClearing = require("src.modules.landingOps.mineClearing")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("MineClearing", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local errorStub
  ---@type luassert.spy
  local logStub

  before_each(function()
    logStub = stub(Logger, "log")
    errorStub = stub(Logger, "error")
  end)

  local CENTER = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local frame = { origin = CENTER, bearing = BEARING }

  ---@return table
  local function buildConfig()
    return {
      route = {
        deployLineNm = 12,
        launchLineNm = 3,
        assaultLineNm = 2,
        waterLaneSpacingM = 750,
        waterLaneMinSpacingM = 500,
        waterLaneMaxSpacingM = 1000,
        beachLaneOffsetsM = { -180, -60, 60, 180 },
        shoreStandoffM = 100,
        columnSpacingM = 100,
        queueDepth = 5,
        queueSpacingM = 50,
        laneTieNm = 0.5,
        arrivalNm = 0.1,
      },
      seaMine = { areaMarginM = 60, sweepSpeedKt = 5, transitSpeedKt = 8, brake = { distanceNm = 0.2, speedKt = 3 } },
      landMine = { frontStandoffM = 50, exitMarginM = 100 },
    }
  end

  ---@return table
  local function buildZone()
    return {
      name = "Taoyuan",
      heading = BEARING,
      movement = { holdingAreas = { deployLine = { "RP-LST" }, mothership = { "RP-ANC" } } },
      landing = {
        laneCenter = { "RP-CENTER" },
        landMinefieldArea = { "RP-M1", "RP-M2", "RP-M3" },
        sweeper = { missionName = "", settings = {} },
        acv = { area = { "RP-10", "RP-11" } },
        minefield = { area = {}, number = 0, delay = 0 },
        beachheadVehicles = 170,
      },
    }
  end

  ---@param guid string
  ---@param lateral number
  ---@param overrides? table
  ---@return table
  local function buildSweeper(guid, lateral, overrides)
    local pos = LaneGeometry.buildPoint(frame, -20000, lateral)
    local unit = {
      guid = guid,
      name = guid,
      dbid = constants.PLATFORMS.TYPE_082,
      latitude = pos.latitude,
      longitude = pos.longitude,
      inArea = function() return true end,
      RTB = function() end,
    }
    if overrides then
      for k, v in pairs(overrides) do unit[k] = v end
    end
    return unit
  end

  ---@param guid string
  ---@param lateral number
  ---@return table
  local function buildLST(guid, lateral)
    local pos = LaneGeometry.buildPoint(frame, -20000, lateral)
    return {
      guid = guid,
      name = guid,
      type = "Ship",
      dbid = constants.PLATFORMS.TYPE_071,
      latitude = pos.latitude,
      longitude = pos.longitude,
      inArea = function() return true end,
    }
  end

  ---Units registered by stubUnits, by GUID
  ---@type table<string, table>
  local fleet = {}

  ---@param unitMap table<string, table>
  local function stubUnits(unitMap)
    fleet = unitMap
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return unitMap[guid] end)
  end

  local function stubReferencePoints()
    stub(GameApi, "ScenEdit_GetReferencePoints").invokes(function(query)
      if query.area[1] == "RP-CENTER" then return { CENTER } end
      if query.area[1] == "RP-M1" then
        return {
          LaneGeometry.buildPoint(frame, 500, -2000),
          LaneGeometry.buildPoint(frame, 800, 0),
          LaneGeometry.buildPoint(frame, 500, 2000),
        }
      end
      return {
        LaneGeometry.buildPoint(frame, 0, -2000),
        LaneGeometry.buildPoint(frame, 300, 0),
        LaneGeometry.buildPoint(frame, 0, 2000),
      }
    end)
  end

  describe("createMinefield", function()
    it("should lay BLUE sea mines for the zone's minefield", function()
      local stubAdd = stub(GameApi, "ScenEdit_AddMinefield").returns(40)
      local zone = buildZone()
      zone.landing.minefield = { area = { "RP-M1", "RP-M2", "RP-M3" }, number = 40, delay = 0 }

      MineClearing.createMinefield(zone)

      assert.stub(stubAdd).was.called_with({
        side = constants.SIDES.BLUE,
        dbid = constants.WEAPONS.SEA_MINE,
        number = 40,
        delay = 0,
        area = { "RP-M1", "RP-M2", "RP-M3" },
      })
    end)

    it("should clear the zone's old minefield before laying the new one", function()
      local order = {}
      local stubDelete = stub(GameApi, "ScenEdit_DeleteMinefield").invokes(function() table.insert(order, "delete") end)
      stub(GameApi, "ScenEdit_AddMinefield").invokes(function()
        table.insert(order, "add")
        return 40
      end)
      local zone = buildZone()
      zone.landing.minefield = { area = { "RP-M1", "RP-M2", "RP-M3" }, number = 40, delay = 0 }

      MineClearing.createMinefield(zone)

      assert.same({ "delete", "add" }, order)
      assert.stub(stubDelete).was.called_with({ side = constants.SIDES.BLUE, area = { "RP-M1", "RP-M2", "RP-M3" } })
    end)

    -- Empty areas are skipped without calling CMO
    it("should skip the minefield when its area is not set", function()
      local stubAdd = stub(GameApi, "ScenEdit_AddMinefield")

      local stubDelete = stub(GameApi, "ScenEdit_DeleteMinefield")

      MineClearing.createMinefield(buildZone())

      assert.stub(stubAdd).was_not.called()
      assert.stub(stubDelete).was_not.called()
    end)
  end)

  describe("startMineClearing", function()
    it("should build lanes and give each sweeper its sweep course and mission area", function()
      stubReferencePoints()
      local left = buildSweeper("529-L", -800)
      local right = buildSweeper("529-R", 800)
      stubUnits({ ["529-L"] = left, ["529-R"] = right })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-R"], fleet["529-L"] }

      local ok = MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships)

      assert.is_true(ok)
      assert.are.equal(2, #zoneState.lanes.waterLanes)
      for i, sweeper in ipairs({ left, right }) do
        local sweepCourse = zoneState.lanes.waterLanes[i].sweepCourse
        assert.are.same(sweepCourse[1], sweeper.course[1])
        assert.are.same(sweepCourse[#sweepCourse], sweeper.course[#sweeper.course])
        assert.are.same(sweepCourse[#sweepCourse], zoneState.minesweepers[sweeper.guid].finalPoint)
      end
      assert.are.equal("W1", zoneState.minesweepers["529-L"].waterLaneId)
      assert.are.equal(4, #zoneState.minesweepers["529-L"].missionArea)
      assert.is_false(zoneState.minesweepers["529-L"].isDone)
      local beachLane = zoneState.lanes.waterLanes[1].beachLanes[1]
      -- E_lane 50 m short of the minefield front (500 m); exit 100 m past its back (800 m)
      assert.is_near(450, (LaneGeometry.projectPoint(frame, beachLane.endPoint)), 0.5)
      assert.is_near(900, (LaneGeometry.projectPoint(frame, beachLane.exitPoint)), 0.5)
      assert.is_near(300, zoneState.landMinefieldDepthM, 0.5)
      -- 170 beachhead vehicles over 8 beach lanes: 22 rally slots past the minefield, 50 m apart,
      -- then 8 more back through the cleared minefield to one spacing short of E_lane
      assert.are.equal(30, RoutePlanner.countRallySlots(beachLane, buildConfig().route))
    end)

    it("should place water lanes at the midpoints of the gaps between LSTs", function()
      stubReferencePoints()
      stubUnits({
        ["529-L"] = buildSweeper("529-L", -800),
        ["529-R"] = buildSweeper("529-R", 800),
        ["LST-1"] = buildLST("LST-1", -750),
        ["LST-2"] = buildLST("LST-2", 0),
        ["LST-3"] = buildLST("LST-3", 750),
      })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-L"], fleet["529-R"], fleet["LST-1"], fleet["LST-2"], fleet["LST-3"] }

      assert.is_true(MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships))

      local _, left = LaneGeometry.projectPoint(frame, zoneState.lanes.waterLanes[1].launchPoint)
      local _, right = LaneGeometry.projectPoint(frame, zoneState.lanes.waterLanes[2].launchPoint)
      assert.is_near(-375, left, 0.5)
      assert.is_near(375, right, 0.5)
    end)

    it("should fall back to even spacing and warn when the LST gaps cannot hold the lanes", function()
      stubReferencePoints()
      stubUnits({
        ["529-L"] = buildSweeper("529-L", -800),
        ["529-R"] = buildSweeper("529-R", 800),
        ["LST-1"] = buildLST("LST-1", -100),
        ["LST-2"] = buildLST("LST-2", 100),
      })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-L"], fleet["529-R"], fleet["LST-1"], fleet["LST-2"] }

      assert.is_true(MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships))

      local _, left = LaneGeometry.projectPoint(frame, zoneState.lanes.waterLanes[1].launchPoint)
      assert.is_near(-375, left, 0.5)
      local logged = ""
      for _, call in ipairs(logStub.calls) do logged = logged .. tostring(call.vals[2]) end
      assert.truthy(string.find(logged, "ship_gaps_cannot_hold_lanes"))
    end)

    it("should delete only the mines inside lane cells in fast-forward", function()
      stubReferencePoints()
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0) })
      local onLane = LaneGeometry.buildPoint(frame, -5000, 10)
      local offLane = LaneGeometry.buildPoint(frame, -5000, 300)
      stub(GameApi, "ScenEdit_GetMinefield").returns({
        { guid = "M-ON",  latitude = onLane.latitude,  longitude = onLane.longitude },
        { guid = "M-OFF", latitude = offLane.latitude, longitude = offLane.longitude },
      })
      local deleteStub = stub(GameApi, "ScenEdit_DeleteMine").returns(true)
      stub(GameApi, "ScenEdit_SetUnit")
      local config = buildConfig()
      config.debug = { enabled = true }
      config.seaMine.cellSizeM = 50
      local zone = buildZone()
      zone.landing.minefield = { area = { "RP-M1", "RP-M2", "RP-M3" }, number = 2, delay = 0 }

      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-1"] }

      assert.is_true(MineClearing.startMineClearing(config, zone, zoneState, ships))

      assert.stub(deleteStub).was.called(1)
      assert.stub(deleteStub).was.called_with({ side = constants.SIDES.BLUE, guid = "M-ON" })
    end)

    it("should set each sweeper up for sweeping: speed, mission, sonar and EMCON", function()
      stubReferencePoints()
      local sweeper = buildSweeper("529-1", 0)
      stubUnits({ ["529-1"] = sweeper })
      local stubEmcon = stub(GameApi, "ScenEdit_SetEMCON")
      stub(GameApi, "ScenEdit_GetMission").returns({})
      local zone = buildZone()
      zone.landing.sweeper.missionName = "SWEEP/TAOYUAN"
      local zoneState = ZoneStateFixture({})

      local ships = { fleet["529-1"] }

      assert.is_true(MineClearing.startMineClearing(buildConfig(), zone, zoneState, ships))

      local course = zoneState.lanes.waterLanes[1].sweepCourse
      assert.are.equal(5, course[2].desiredSpeed)
      ---@diagnostic disable-next-line: undefined-field
      assert.is_nil(zoneState.lanes.waterLanes[1].launchPoint.desiredSpeed)
      assert.are.equal("SWEEP/TAOYUAN", sweeper.mission)
      assert.are.equal(8, sweeper.manualSpeed)
      assert.is_false(sweeper.obeyEMCON)
      assert.stub(stubEmcon).was.called_with("Unit", "529-1", "Sonar=Active")
      assert.are.equal(course[#course], zoneState.minesweepers["529-1"].finalPoint)
    end)

    it("should create the sweeping mission over the ACV area only when it does not exist yet", function()
      stubReferencePoints()
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0) })
      stub(GameApi, "ScenEdit_SetEMCON")
      local stubGetMission = stub(GameApi, "ScenEdit_GetMission").returns(nil)
      local stubAddMission = stub(GameApi, "ScenEdit_AddMission")
      local zone = buildZone()
      zone.landing.sweeper.missionName = "SWEEP/TAOYUAN"

      local ships = { fleet["529-1"] }
      local zoneState = ZoneStateFixture({})
      MineClearing.startMineClearing(buildConfig(), zone, zoneState, ships)

      assert.stub(stubAddMission).was.called_with(
        constants.SIDES.RED, "SWEEP/TAOYUAN", "Mineclearing", { zone = { "RP-10", "RP-11" } })

      stubAddMission:clear()
      stubGetMission.returns({ name = "SWEEP/TAOYUAN" })
      MineClearing.startMineClearing(buildConfig(), zone, zoneState, ships)

      assert.stub(stubAddMission).was_not.called()
    end)

    it("should use a Type 529 that waits in the mothership area, and ignore one outside both areas", function()
      stubReferencePoints()
      local inMothership = buildSweeper("529-M", -400, {
        inArea = function(_, area) return area[1] == "RP-ANC" end,
      })
      local outside = buildSweeper("529-X", 400, { inArea = function() return false end })
      stubUnits({ ["529-M"] = inMothership, ["529-X"] = outside })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-M"], fleet["529-X"] }

      assert.is_true(MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships))

      assert.are.equal(1, #zoneState.lanes.waterLanes)
      assert.is_not_nil(zoneState.minesweepers["529-M"])
      assert.is_nil(zoneState.minesweepers["529-X"])
    end)

    it("should place water lanes in the LST gaps even when they differ from even spacing", function()
      stubReferencePoints()
      stubUnits({
        ["529-L"] = buildSweeper("529-L", -800),
        ["529-R"] = buildSweeper("529-R", 800),
        ["LST-1"] = buildLST("LST-1", -900),
        ["LST-2"] = buildLST("LST-2", -100),
        ["LST-3"] = buildLST("LST-3", 700),
      })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-L"], fleet["529-R"], fleet["LST-1"], fleet["LST-2"], fleet["LST-3"] }

      assert.is_true(MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships))

      local _, left = LaneGeometry.projectPoint(frame, zoneState.lanes.waterLanes[1].launchPoint)
      local _, right = LaneGeometry.projectPoint(frame, zoneState.lanes.waterLanes[2].launchPoint)
      assert.is_near(-500, left, 0.5)
      assert.is_near(300, right, 0.5)
    end)

    it("should warn and keep even spacing when there is a single LST and so no gap", function()
      stubReferencePoints()
      stubUnits({
        ["529-L"] = buildSweeper("529-L", -800),
        ["529-R"] = buildSweeper("529-R", 800),
        ["LST-1"] = buildLST("LST-1", 0),
      })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-L"], fleet["529-R"], fleet["LST-1"] }

      assert.is_true(MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships))

      local logged = ""
      for _, call in ipairs(logStub.calls) do logged = logged .. tostring(call.vals[2]) end
      assert.truthy(string.find(logged, "ship_gaps_cannot_hold_lanes"))
    end)

    it("should fail when the obstacle area has fewer than 3 points even if the lane center exists", function()
      stub(GameApi, "ScenEdit_GetReferencePoints").invokes(function(query)
        if query.area[1] == "RP-CENTER" then return { CENTER } end
        return { LaneGeometry.buildPoint(frame, 0, -2000), LaneGeometry.buildPoint(frame, 300, 0) }
      end)
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0) })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-1"] }

      local ok = MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships)

      assert.is_false(ok)
      assert.is_nil(zoneState.lanes)
    end)

    it("should fail when the lane center is missing even if the obstacle area exists", function()
      stub(GameApi, "ScenEdit_GetReferencePoints").invokes(function(query)
        if query.area[1] == "RP-CENTER" then return {} end
        return {
          LaneGeometry.buildPoint(frame, 0, -2000),
          LaneGeometry.buildPoint(frame, 300, 0),
          LaneGeometry.buildPoint(frame, 0, 2000),
        }
      end)
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0) })
      local zoneState = ZoneStateFixture({})
      local ships = { fleet["529-1"] }

      assert.is_false(MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships))
      assert.is_nil(zoneState.lanes)
    end)

    it("should move each sweeper to the end of its course in fast-forward", function()
      stubReferencePoints()
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0) })
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      local config = buildConfig()
      config.debug = { enabled = true }
      local zoneState = ZoneStateFixture({})

      local ships = { fleet["529-1"] }

      MineClearing.startMineClearing(config, buildZone(), zoneState, ships)

      local course = zoneState.lanes.waterLanes[1].sweepCourse
      local last = course[#course]
      assert.stub(stubSetUnit).was.called_with({ guid = "529-1", latitude = last.latitude, longitude = last.longitude })
    end)

    it("should not touch the minefield in fast-forward when the zone has none", function()
      stubReferencePoints()
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0) })
      stub(GameApi, "ScenEdit_SetUnit")
      local stubGetMinefield = stub(GameApi, "ScenEdit_GetMinefield")
      local stubDeleteMine = stub(GameApi, "ScenEdit_DeleteMine")
      local config = buildConfig()
      config.debug = { enabled = true }

      local ships = { fleet["529-1"] }
      local zoneState = ZoneStateFixture({})

      MineClearing.startMineClearing(config, buildZone(), zoneState, ships)

      assert.stub(stubGetMinefield).was_not.called()
      assert.stub(stubDeleteMine).was_not.called()
    end)

    it("should fail without changes when lane reference points are not set", function()
      stub(GameApi, "ScenEdit_GetReferencePoints").returns({})
      local zoneState = ZoneStateFixture({})
      local ships = {}

      local ok = MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships)

      assert.is_false(ok)
      assert.is_nil(zoneState.lanes)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=lane_reference_points_not_set"))
    end)

    it("should fail when no Type 529 is in the zone", function()
      stubReferencePoints()
      stubUnits({ ["S-1"] = buildSweeper("S-1", 0, { dbid = constants.PLATFORMS.TYPE_072A }) })

      local zoneState = ZoneStateFixture({})
      local ships = { fleet["S-1"] }

      local ok = MineClearing.startMineClearing(buildConfig(), buildZone(), zoneState, ships)

      assert.is_false(ok)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=no_type082_in_zone"))
    end)
  end)

  describe("updateMineClearing", function()
    local FINAL = { latitude = 24.9, longitude = 121.1 }

    it("should RTB a sweeper that reached its final point and report done", function()
      local rtbCalled = false
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0, { RTB = function() rtbCalled = true end }) })
      stub(GameApi, "Tool_Range").returns(0.05)
      local zoneState = ZoneStateFixture({ minesweepers = { ["529-1"] = { finalPoint = FINAL, isDone = false } } })

      local done = MineClearing.updateMineClearing(buildConfig(), zoneState)

      assert.is_true(done)
      assert.is_true(rtbCalled)
      assert.is_true(zoneState.minesweepers["529-1"].isDone)
    end)

    it("should send the sweeper home with its return-to-base order", function()
      local sweeper = buildSweeper("529-1", 0, { RTB = spy.new(function() end) })
      stubUnits({ ["529-1"] = sweeper })
      stub(GameApi, "Tool_Range").returns(0.05)
      local zoneState = ZoneStateFixture({ minesweepers = { ["529-1"] = { finalPoint = FINAL, isDone = false } } })

      MineClearing.updateMineClearing(buildConfig(), zoneState)

      assert.spy(sweeper.RTB).was.called_with(sweeper, true)
    end)

    it("should not report done while a sweeper is still under way", function()
      local rtbCalled = false
      stubUnits({ ["529-1"] = buildSweeper("529-1", 0, { RTB = function() rtbCalled = true end }) })
      stub(GameApi, "Tool_Range").returns(3)
      local zoneState = ZoneStateFixture({ minesweepers = { ["529-1"] = { finalPoint = FINAL, isDone = false } } })

      assert.is_false(MineClearing.updateMineClearing(buildConfig(), zoneState))
      assert.is_false(rtbCalled)
    end)

    it("should remove a sweeper that is no longer found and report done", function()
      stubUnits({})
      local zoneState = ZoneStateFixture({ minesweepers = { ["529-1"] = { finalPoint = FINAL, isDone = false } } })

      assert.is_true(MineClearing.updateMineClearing(buildConfig(), zoneState))
      assert.is_nil(zoneState.minesweepers["529-1"])
    end)
  end)
end)
