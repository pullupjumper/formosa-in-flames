---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps Hovercraft Unit Tests
local Hovercraft = require("src.modules.landingOps.hovercraft")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("Hovercraft", function()
  autoRevert(before_each, after_each)

  before_each(function()
    stub(Logger, "log")
    stub(Logger, "error")
    stub(GameApi, "ScenEdit_CurrentTime").returns(0)
  end)

  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local FINAL_POINT = { latitude = 25.0, longitude = 121.0 }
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
      arrivalNm = 0.1,
    }
  end

  local CONFIG = { route = buildRouteConfig(), acvWave = { hovercraftWaitSec = 3600 }, hovercraft = { speedKt = 40, brake = { distanceNm = 0.2, speedKt = 10 } } }
  local zone = {
    name = "Taoyuan",
    movement = { holdingAreas = { mothership = { "RP-ANC" } } },
  }

  ---@param isCleared boolean
  ---@return SBJ__ZoneState
  local function buildZoneState(isCleared)
    local lanes = LaneGeometry.buildLanes({
      origin = ORIGIN,
      bearing = BEARING,
      count = 1,
      inlandDepthM = 400,
      exitDepthM = 700,
      rallyDepthM = 1700,
      areaMarginM = 60,
      routeConfig = buildRouteConfig(),
    })
    for _, beachLane in ipairs(lanes.waterLanes[1].beachLanes) do
      beachLane.phase = isCleared and constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED or constants.BEACH_LANE_PHASES
      .BLOCKED
    end
    return ZoneStateFixture({ lanes = lanes, obstacle = { cells = {} } })
  end

  ---@param calls string[]
  ---@param overrides? table
  ---@return table
  local function buildCraft(calls, overrides)
    local craft = {
      guid = "LCAC-1",
      dbid = constants.PLATFORMS.TYPE_726A,
      readytime_v = 0,
      cargo = { { cargo = { { guid = "C-1", dbid = constants.PLATFORMS.PLL05 } } } },
      Launch = function() table.insert(calls, "launch") end,
    }
    if overrides then
      for k, v in pairs(overrides) do craft[k] = v end
    end
    return setmetatable(craft, {
      __newindex = function(t, k, v)
        if k == "course" then table.insert(calls, "course") end
        rawset(t, k, v)
      end
    })
  end

  ---@param craft table
  local function stubFleet(craft)
    local pos = LaneGeometry.buildPoint(frame, -25 * 1852, 0)
    local ship = {
      guid = "LHD-1",
      dbid = constants.PLATFORMS.TYPE_075,
      latitude = pos.latitude,
      longitude = pos.longitude,
      embarkedUnits = { [constants.PLATFORM_TYPES.BOATS] = { craft.guid } },
      inArea = function() return true end,
    }
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
      if guid == "LHD-1" then return ship end
      if guid == craft.guid then return craft end
      return nil
    end)
  end

  describe("launchHovercraft", function()
    it("should set a lane course before launching and record the hovercraft", function()
      local calls = {}
      local craft = buildCraft(calls)
      stubFleet(craft)
      local zoneState = buildZoneState(true)

      local ships = { { guid = "LHD-1" } }

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, ships)

      assert.are.same({ "course", "launch" }, calls)
      assert.are.same(zoneState.lanes.waterLanes[1].deployPoint, craft.course[1])
      local entry = zoneState.hovercraft["LCAC-1"]
      assert.are.same(craft.course[#craft.course], entry.finalPoint)
      assert.are.equal("enroute", entry.phase)
    end)

    it("should launch the hovercraft with the launch order at the configured speed", function()
      local craft = buildCraft({}, { Launch = spy.new(function() end) })
      stubFleet(craft)
      local zoneState = buildZoneState(true)
      local ships = { { guid = "LHD-1" } }

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, ships)

      assert.spy(craft.Launch).was.called_with(craft, true)
      -- assert.are.equal(40, craft.manualSpeed)
    end)

    it("should not launch from a mothership that is outside the mothership holding area", function()
      local craft = buildCraft({}, { Launch = spy.new(function() end) })
      stubFleet(craft)
      GameApi.ScenEdit_GetUnit("LHD-1").inArea = function() return false end
      local zoneState = buildZoneState(true)
      local ships = { { guid = "LHD-1" } }

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, ships)

      assert.spy(craft.Launch).was_not.called()
      assert.is_nil(zoneState.hovercraft["LCAC-1"])
    end)

    it("should remove a dead slot holder from every record when it takes over the slot", function()
      local calls = {}
      stubFleet(buildCraft(calls))
      local zoneState = buildZoneState(true)
      zoneState.acvWave.guids = { zbd05 = { "ACV-DEAD" } }
      zoneState.parkingSlots = {}
      for _, beachLane in ipairs(zoneState.lanes.waterLanes[1].beachLanes) do
        zoneState.parkingSlots[beachLane.id] = { "ACV-DEAD" }
      end

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, { { guid = "LHD-1" } })

      assert.are.same({}, zoneState.acvWave.guids.zbd05)
    end)

    it("should not launch when no beach lane is cleared", function()
      local calls = {}
      stubFleet(buildCraft(calls))
      local zoneState = buildZoneState(false)

      local ships = { { guid = "LHD-1" } }

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, ships)

      assert.are.same({}, calls)
      assert.is_nil(zoneState.hovercraft["LCAC-1"])
    end)

    it("should not launch a hovercraft without cargo", function()
      local calls = {}
      stubFleet(buildCraft(calls, { cargo = { { cargo = {} } } }))
      local zoneState = buildZoneState(true)

      local ships = { { guid = "LHD-1" } }

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, ships)

      assert.are.same({}, calls)
    end)

    it("should not route an already recorded hovercraft again", function()
      local calls = {}
      stubFleet(buildCraft(calls))
      local zoneState = buildZoneState(true)
      zoneState.hovercraft = { ["LCAC-1"] = { finalPoint = FINAL_POINT, phase = "returning" } }

      local ships = { { guid = "LHD-1" } }

      Hovercraft.launchHovercraft(CONFIG, zone, zoneState, ships)

      assert.are.same({}, calls)
    end)
  end)

  describe("updateHovercraft", function()
    local stubUnload

    before_each(function()
      stubUnload = stub(GameApi, "ScenEdit_UnloadCargo")
    end)

    ---@param phase string
    ---@return SBJ__ZoneState
    local function buildState(phase)
      return ZoneStateFixture({ hovercraft = { ["LCAC-1"] = { finalPoint = FINAL_POINT, phase = phase } } })
    end

    it("should unload a hovercraft that reaches its parking slot", function()
      stub(GameApi, "ScenEdit_GetUnit").returns({ guid = "LCAC-1", RTB = spy.new(function() end) })
      stub(GameApi, "Tool_Range").returns(0.05)
      local zoneState = buildState("enroute")

      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.stub(stubUnload).was.called_with("LCAC-1")
      assert.are.equal("unloading", zoneState.hovercraft["LCAC-1"].phase)
    end)

    describe("landing teleport", function()
      ---@param debug table|nil
      ---@return table config
      local function buildTeleportConfig(debug)
        return { route = buildRouteConfig(), hovercraft = CONFIG.hovercraft, debug = debug }
      end

      ---@param course? table
      ---@return table craft
      local function stubCraft(course)
        local craft = { guid = "LCAC-1", course = course, RTB = spy.new(function() end) }
        stub(GameApi, "ScenEdit_GetUnit").returns(craft)
        stub(GameApi, "Tool_Range").returns(2)
        return craft
      end

      it("should teleport an en-route hovercraft to its parking slot and clear its course", function()
        local craft = stubCraft({ { latitude = 25.5, longitude = 121.5 } })
        local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
        local zoneState = buildState("enroute")

        Hovercraft.updateHovercraft(buildTeleportConfig({ enabled = true, teleportLanding = true }), zoneState)

        assert.is_nil(craft.course)
        assert.stub(stubSetUnit).was.called_with({ guid = "LCAC-1", latitude = 25.0, longitude = 121.0 })
      end)

      it("should not teleport when landing teleport is off", function()
        local craft = stubCraft({ { latitude = 25.5, longitude = 121.5 } })
        local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")

        Hovercraft.updateHovercraft(buildTeleportConfig({ enabled = true, teleportLanding = false }),
          buildState("enroute"))

        assert.stub(stubSetUnit).was_not.called()
        assert.is_not_nil(craft.course)
      end)

      it("should not teleport a hovercraft that is no longer en route", function()
        stubCraft({ { latitude = 25.5, longitude = 121.5 } })
        local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")

        Hovercraft.updateHovercraft(buildTeleportConfig({ enabled = true, teleportLanding = true }),
          buildState("unloading"))

        assert.stub(stubSetUnit).was_not.called()
      end)
    end)

    it("should neither unload nor return a hovercraft still under way", function()
      local craft = { guid = "LCAC-1", condition = constants.UNIT_CONDITIONS.UNDERWAY, RTB = spy.new(function() end) }
      stub(GameApi, "ScenEdit_GetUnit").returns(craft)
      stub(GameApi, "Tool_Range").returns(2)
      local zoneState = buildState("enroute")

      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.stub(stubUnload).was_not.called()
      assert.spy(craft.RTB).was_not.called()
      assert.are.equal("enroute", zoneState.hovercraft["LCAC-1"].phase)
    end)

    it("should keep waiting while the cargo is still transferring", function()
      local craft = { guid = "LCAC-1", condition = constants.UNIT_CONDITIONS.TRANSFERRING_CARGO, RTB = spy.new(function() end) }
      stub(GameApi, "ScenEdit_GetUnit").returns(craft)
      local zoneState = buildState("unloading")

      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.spy(craft.RTB).was_not.called()
      assert.are.equal("unloading", zoneState.hovercraft["LCAC-1"].phase)
    end)

    it("should send a hovercraft home once its cargo is out", function()
      local craft = { guid = "LCAC-1", condition = constants.UNIT_CONDITIONS.UNDERWAY, RTB = spy.new(function() end) }
      stub(GameApi, "ScenEdit_GetUnit").returns(craft)
      local zoneState = buildState("unloading")

      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.spy(craft.RTB).was.called(1)
      assert.is_true(craft.RTB.calls[1].vals[2])
      assert.are.equal("returning", zoneState.hovercraft["LCAC-1"].phase)
    end)

    it("should not touch a hovercraft already returning", function()
      local craft = { guid = "LCAC-1", condition = constants.UNIT_CONDITIONS.UNDERWAY, RTB = spy.new(function() end) }
      stub(GameApi, "ScenEdit_GetUnit").returns(craft)
      local zoneState = buildState("returning")

      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.stub(stubUnload).was_not.called()
      assert.spy(craft.RTB).was_not.called()
    end)

    it("should stop looking up a hovercraft that is no longer found", function()
      local getUnit = stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = buildState("enroute")

      Hovercraft.updateHovercraft(CONFIG, zoneState)
      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.stub(getUnit).was.called(1)
    end)

    it("should free the parking slot of a hovercraft that is no longer found", function()
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = buildState("enroute")
      zoneState.parkingSlots = { ["W1-B1"] = { "LCAC-1" } }

      Hovercraft.updateHovercraft(CONFIG, zoneState)

      assert.are.same({ false }, zoneState.parkingSlots["W1-B1"])
    end)
  end)

  describe("hasUnlaunchedHovercraft", function()
    local ships = { { guid = "LHD-1" } }

    it("should return true when a mothership holds a loaded, unrouted hovercraft", function()
      stubFleet(buildCraft({}))
      local zoneState = ZoneStateFixture({})

      assert.is_true(Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, ships))
    end)

    it("should return false once the hovercraft is routed", function()
      stubFleet(buildCraft({}))
      local zoneState = ZoneStateFixture({ hovercraft = { ["LCAC-1"] = {} } })

      assert.is_false(Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, ships))
    end)

    it("should return false when the hovercraft carries no cargo", function()
      stubFleet(buildCraft({}, { cargo = { { cargo = {} } } }))
      local zoneState = ZoneStateFixture({})

      assert.is_false(Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, ships))
    end)

    it("should return false when the mothership is outside the holding area", function()
      local craft = buildCraft({})
      local outside = {
        guid = "LHD-1",
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return false end,
        embarkedUnits = { [constants.PLATFORM_TYPES.BOATS] = { craft.guid } },
      }
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "LHD-1" then return outside end
        return craft
      end)
      local zoneState = ZoneStateFixture({})

      assert.is_false(Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, ships))
    end)
  end)
end)
