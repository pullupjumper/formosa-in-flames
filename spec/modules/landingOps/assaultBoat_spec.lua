---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, undefined-field
-- LandingOps AssaultBoat Unit Tests
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("AssaultBoat", function()
  autoRevert(before_each, after_each)

  before_each(function()
    stub(Logger, "log")
    stub(Logger, "error")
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

  ---@return table
  local function buildConfig()
    return {
      route = buildRouteConfig(),
      formation = { shipSpeedKt = 14 },
      assaultBoat = { speedKt = 30, brakeSpeedKt = 5, brakeFraction = 0.7, arrivalNm = 0.3 },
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

  local zone = { name = "Sishu", movement = { holdingAreas = { deployLine = { "RP-LST" } } }, landing = { acv = { area = { "RP-ACV" } } } }

  ---Build carriers spread left to right, each with boatsPer assault boats
  ---@param carrierCount integer
  ---@param boatsPer integer
  ---@param offset? number Meters the whole fleet is shifted to the right
  ---@return table unitMap
  ---@return table ships
  local function buildFleet(carrierCount, boatsPer, offset)
    local unitMap, ships = {}, {}
    for i = 1, carrierCount do
      local pos = LaneGeometry.buildPoint(frame, -20000, (i - (carrierCount + 1) / 2) * 400 + (offset or 0))
      local boats = {}
      for j = 1, boatsPer do
        local boatGuid = "BOAT-" .. i .. "-" .. j
        table.insert(boats, boatGuid)
        unitMap[boatGuid] = { guid = boatGuid, dbid = constants.PLATFORMS.ASSAULT_BOAT, readytime_v = 0 }
      end
      local guid = "LST-" .. i
      unitMap[guid] = {
        guid = guid,
        dbid = constants.PLATFORMS.TYPE_072A,
        latitude = pos.latitude,
        longitude = pos.longitude,
        embarkedUnits = { [constants.PLATFORM_TYPES.BOATS] = boats },
        inArea = function() return true end,
      }
      table.insert(ships, { guid = guid })
    end
    return unitMap, ships
  end

  ---@param unitMap table<string, table>
  local function stubUnits(unitMap)
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return unitMap[guid] end)
  end

  ---@param boats table<string, SBJ__AssaultBoatState>
  ---@return table<string, true>
  local function collectLaneIds(boats)
    local laneIdSet = {}
    for _, entry in pairs(boats) do laneIdSet[entry.beachLaneId] = true end
    return laneIdSet
  end

  describe("pairBoats", function()
    it("should pair one boat per beach lane using each carrier's first boat first", function()
      local unitMap, ships = buildFleet(4, 2)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      local count = 0
      for boatGuid, entry in pairs(zoneState.assaultBoats) do
        count = count + 1
        assert.truthy(boatGuid:match("%-1$"))
        assert.are.equal("pending", entry.status)
      end
      assert.are.equal(4, count)
      assert.are.equal("W1-B1", zoneState.assaultBoats["BOAT-1-1"].beachLaneId)
      assert.are.equal("W1-B4", zoneState.assaultBoats["BOAT-4-1"].beachLaneId)
    end)

    -- Sishu has 12 boats for 16 lanes and drops the 4 outermost lanes on one side
    it("should drop the outermost lanes on one side when boats are short", function()
      local unitMap, ships = buildFleet(6, 2)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(4) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      local laneIdSet = collectLaneIds(zoneState.assaultBoats)
      local usedLeft = laneIdSet["W1-B1"] and laneIdSet["W1-B4"]
      local usedRight = laneIdSet["W4-B1"] and laneIdSet["W4-B4"]
      local count = 0
      for _ in pairs(laneIdSet) do count = count + 1 end

      assert.are.equal(12, count)
      assert.is_true((usedLeft and not laneIdSet["W4-B1"]) or (usedRight and not laneIdSet["W1-B4"]))
    end)

    it("should add second boats when first boats are not enough", function()
      local unitMap, ships = buildFleet(3, 2)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      local count = 0
      for _ in pairs(zoneState.assaultBoats) do count = count + 1 end
      assert.are.equal(4, count)
      assert.is_not_nil(zoneState.assaultBoats["BOAT-1-1"])
      assert.is_not_nil(zoneState.assaultBoats["BOAT-3-1"])
    end)

    it("should return false and pair nothing when the zone has no lanes", function()
      local unitMap, ships = buildFleet(2, 1)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({})

      assert.is_false(AssaultBoat.pairBoats(zone, zoneState, ships))
      assert.are.same({}, zoneState.assaultBoats)
    end)

    it("should report success once the boats are paired", function()
      local unitMap, ships = buildFleet(2, 1)
      stubUnits(unitMap)

      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      assert.is_true(AssaultBoat.pairBoats(zone, zoneState, ships))
    end)

    it("should pair a carrier that holds a single boat, and a Type 072III carrier", function()
      local unitMap, ships = buildFleet(2, 1)
      unitMap["LST-2"].dbid = constants.PLATFORMS.TYPE_072III
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      assert.is_not_nil(zoneState.assaultBoats["BOAT-1-1"])
      assert.is_not_nil(zoneState.assaultBoats["BOAT-2-1"])
    end)

    it("should ignore a carrier outside the deploy line, a ship of another type and a non-assault boat", function()
      local unitMap, ships = buildFleet(4, 1)
      unitMap["LST-1"].inArea = function() return false end
      unitMap["LST-2"].dbid = constants.PLATFORMS.TYPE_071
      unitMap["BOAT-3-1"].dbid = constants.PLATFORMS.TYPE_726A
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      assert.same({ "BOAT-4-1" }, (function()
        local guids = {}
        for guid in pairs(zoneState.assaultBoats) do table.insert(guids, guid) end
        return guids
      end)())
    end)

    it("should spread the boats evenly over the carriers from left to right whatever order the ships come in", function()
      local unitMap, ships = buildFleet(8, 1)
      stubUnits(unitMap)
      local reversed = {}
      for i = #ships, 1, -1 do table.insert(reversed, ships[i]) end
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      AssaultBoat.pairBoats(zone, zoneState, reversed)

      -- 8 carriers for 4 lanes: every second carrier, leftmost lane for the leftmost chosen carrier
      assert.are.equal("W1-B1", zoneState.assaultBoats["BOAT-2-1"].beachLaneId)
      assert.are.equal("W1-B2", zoneState.assaultBoats["BOAT-4-1"].beachLaneId)
      assert.are.equal("W1-B3", zoneState.assaultBoats["BOAT-6-1"].beachLaneId)
      assert.are.equal("W1-B4", zoneState.assaultBoats["BOAT-8-1"].beachLaneId)
    end)

    it("should still give the outer lanes to the outer carriers when second boats are added", function()
      local unitMap, ships = buildFleet(3, 2)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(1) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      assert.are.equal("W1-B1", zoneState.assaultBoats["BOAT-1-1"].beachLaneId)
      assert.are.equal("W1-B4", zoneState.assaultBoats["BOAT-3-1"].beachLaneId)
    end)

    it("should keep the lanes on the right when all boats are on the right and one lane is dropped", function()
      local unitMap, ships = buildFleet(7, 1, 2000)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(2) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      local laneIdSet = collectLaneIds(zoneState.assaultBoats)
      assert.is_nil(laneIdSet["W1-B1"])
      assert.is_true(laneIdSet["W2-B4"])
    end)

    it("should keep the lanes on the left when all boats are on the left and two lanes are dropped", function()
      local unitMap, ships = buildFleet(6, 1, -2000)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(2) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      local laneIdSet = collectLaneIds(zoneState.assaultBoats)
      assert.is_true(laneIdSet["W1-B1"])
      assert.is_nil(laneIdSet["W2-B4"])
    end)

    it("should keep the lanes on the right when all boats are on the right and two lanes are dropped", function()
      local unitMap, ships = buildFleet(6, 1, 2000)
      stubUnits(unitMap)
      local zoneState = ZoneStateFixture({ lanes = buildLanes(2) })

      AssaultBoat.pairBoats(zone, zoneState, ships)

      local laneIdSet = collectLaneIds(zoneState.assaultBoats)
      assert.is_nil(laneIdSet["W1-B1"])
      assert.is_true(laneIdSet["W2-B4"])
    end)
  end)

  describe("launchBoats", function()
    it("should set course and speed before launching a boat whose carrier is in the ACV area", function()
      local calls = {}
      local boat = { guid = "BOAT-1", readytime_v = 0 }
      setmetatable(boat, {
        __newindex = function(t, k, v)
          if k == "course" then table.insert(calls, "course") end
          rawset(t, k, v)
        end
      })
      boat.Launch = function() table.insert(calls, "launch") end
      stubUnits({ ["LST-1"] = { guid = "LST-1", inArea = function() return true end }, ["BOAT-1"] = boat })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      assert.are.same({ "course", "launch" }, calls)
      assert.are.equal(30, boat.manualSpeed)
      assert.are.equal(6, #boat.course)
      assert.are.equal("launched", zoneState.assaultBoats["BOAT-1"].status)
      assert.are.same(zoneState.lanes.waterLanes[1].beachLanes[2].shorePoint, zoneState.assaultBoats["BOAT-1"].finalPoint)
    end)

    it("should brake to the brake speed on the back part of the run to S_lane", function()
      local boat = { guid = "BOAT-1", readytime_v = 0, Launch = function() end }
      stubUnits({ ["LST-1"] = { guid = "LST-1", inArea = function() return true end }, ["BOAT-1"] = boat })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })
      local beachLane = zoneState.lanes.waterLanes[1].beachLanes[2]

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      local course = boat.course
      local brakePoint = course[#course - 1]
      assert.are.same(beachLane.shorePoint, course[#course])
      assert.are.same(beachLane.assaultPoint, course[#course - 2])
      assert.are.equal(5, brakePoint.desiredSpeed)
      local legM = LaneGeometry.calculateDistanceM(beachLane.assaultPoint, beachLane.shorePoint)
      assert.is_near(0.7 * legM, LaneGeometry.calculateDistanceM(beachLane.assaultPoint, brakePoint), 1)
      assert.is_nil(beachLane.assaultPoint.desiredSpeed)
    end)

    it("should hold a slot on the boat's beach lane after launching", function()
      stubUnits({
        ["LST-1"] = { guid = "LST-1", inArea = function() return true end },
        ["BOAT-1"] = { guid = "BOAT-1", readytime_v = 0, Launch = function() end },
      })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      local heldSlots = zoneState.parkingSlots["W1-B2"]
      assert.are.equal("BOAT-1", heldSlots[#heldSlots])
    end)

    it("should not launch while the carrier is outside the ACV area", function()
      local launched = false
      stubUnits({
        ["LST-1"] = { guid = "LST-1", inArea = function() return false end },
        ["BOAT-1"] = { guid = "BOAT-1", readytime_v = 0, Launch = function() launched = true end },
      })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      assert.is_false(launched)
      assert.are.equal("pending", zoneState.assaultBoats["BOAT-1"].status)
    end)

    it("should launch the boat with the launch order", function()
      local boat = { guid = "BOAT-1", readytime_v = 0, Launch = spy.new(function() end) }
      stubUnits({ ["LST-1"] = { guid = "LST-1", inArea = function() return true end }, ["BOAT-1"] = boat })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      assert.spy(boat.Launch).was.called_with(boat, true)
    end)

    it("should not launch a boat that is not ready yet", function()
      local boat = { guid = "BOAT-1", readytime_v = 600, Launch = spy.new(function() end) }
      stubUnits({ ["LST-1"] = { guid = "LST-1", inArea = function() return true end }, ["BOAT-1"] = boat })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      assert.spy(boat.Launch).was_not.called()
      assert.are.equal("pending", zoneState.assaultBoats["BOAT-1"].status)
    end)

    it("should not launch a boat twice", function()
      local boat = { guid = "BOAT-1", readytime_v = 0, Launch = spy.new(function() end) }
      stubUnits({ ["LST-1"] = { guid = "LST-1", inArea = function() return true end }, ["BOAT-1"] = boat })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)
      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      assert.spy(boat.Launch).was.called(1)
    end)

    it("should remove a pending boat that is no longer found", function()
      stubUnits({ ["LST-1"] = { guid = "LST-1", inArea = function() return true end } })
      local zoneState = ZoneStateFixture({
        lanes = buildLanes(1),
        assaultBoats = { ["BOAT-1"] = { shipGuid = "LST-1", beachLaneId = "W1-B2", status = "pending" } },
      })

      AssaultBoat.launchBoats(buildConfig(), zone, zoneState)

      assert.is_nil(zoneState.assaultBoats["BOAT-1"])
    end)
  end)

  describe("updateBoats", function()
    it("should mark a boat at S_lane as arrived and drop a boat that is no longer found", function()
      stubUnits({ ["BOAT-1"] = { guid = "BOAT-1" } })
      stub(GameApi, "Tool_Range").returns(0.05)
      local zoneState = ZoneStateFixture({
        assaultBoats = {
          ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT },
          ["BOAT-2"] = { beachLaneId = "W1-B2", status = "launched", finalPoint = FINAL_POINT },
        },
      })

      AssaultBoat.updateBoats(buildConfig(), zoneState)

      assert.are.equal("arrived", zoneState.assaultBoats["BOAT-1"].status)
      assert.is_nil(zoneState.assaultBoats["BOAT-2"])
      assert.are.same({ ["W1-B1"] = true }, AssaultBoat.findLandedLaneIdSet(zoneState))
    end)

    it("should count a boat as landed within its own arrival distance, wider than the route one", function()
      stubUnits({ ["BOAT-1"] = { guid = "BOAT-1" }, ["BOAT-2"] = { guid = "BOAT-2" } })
      stub(GameApi, "Tool_Range").invokes(function(guid)
        return guid == "BOAT-1" and 0.2 or 0.4
      end)
      local zoneState = ZoneStateFixture({
        assaultBoats = {
          ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT },
          ["BOAT-2"] = { beachLaneId = "W1-B2", status = "launched", finalPoint = FINAL_POINT },
        },
      })

      AssaultBoat.updateBoats(buildConfig(), zoneState)

      assert.are.equal("arrived", zoneState.assaultBoats["BOAT-1"].status)
      assert.are.equal("launched", zoneState.assaultBoats["BOAT-2"].status)
    end)

    it("should remove a boat that is no longer found during fast-forward without touching it", function()
      stubUnits({})
      local setUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "Tool_Range").returns(2)
      local config = buildConfig()
      config.debug = { enabled = true }
      local zoneState = ZoneStateFixture({
        phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT,
        assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT } },
      })

      AssaultBoat.updateBoats(config, zoneState)

      assert.is_nil(zoneState.assaultBoats["BOAT-1"])
      assert.stub(setUnit).was.called(0)
    end)

    it("should free the parking slot of a launched boat that is no longer found", function()
      stubUnits({})
      local zoneState = ZoneStateFixture({
        assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT } },
        parkingSlots = { ["W1-B1"] = { "BOAT-1" } },
      })

      AssaultBoat.updateBoats(buildConfig(), zoneState)

      assert.are.same({ false }, zoneState.parkingSlots["W1-B1"])
    end)

    it("should teleport a live boat to its final point during fast-forward", function()
      stubUnits({ ["BOAT-1"] = { guid = "BOAT-1" } })
      local setUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "Tool_Range").returns(2)
      local config = buildConfig()
      config.debug = { enabled = true }
      local zoneState = ZoneStateFixture({
        phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT,
        assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT } },
      })

      AssaultBoat.updateBoats(config, zoneState)

      assert.stub(setUnit).was.called_with({ guid = "BOAT-1", latitude = 25.0, longitude = 121.0 })
    end)

    it("should clear the course of a live boat that is moved to its final point in fast-forward", function()
      local boat = { guid = "BOAT-1", course = { { latitude = 25.1, longitude = 121.1 } } }
      stubUnits({ ["BOAT-1"] = boat })
      stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "Tool_Range").returns(2)
      local config = buildConfig()
      config.debug = { enabled = true }
      local zoneState = ZoneStateFixture({
        phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT,
        assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT } },
      })

      AssaultBoat.updateBoats(config, zoneState)

      assert.is_nil(boat.course)
    end)

    it("should keep an arrived boat arrived after it drifts off S_lane", function()
      stubUnits({ ["BOAT-1"] = { guid = "BOAT-1" } })
      stub(GameApi, "Tool_Range").returns(2)
      local zoneState = ZoneStateFixture({
        assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "arrived", finalPoint = FINAL_POINT } },
      })

      AssaultBoat.updateBoats(buildConfig(), zoneState)

      assert.are.equal("arrived", zoneState.assaultBoats["BOAT-1"].status)
    end)

    it("should leave a boat that is still under way or pending unarrived", function()
      stubUnits({ ["BOAT-1"] = { guid = "BOAT-1" }, ["BOAT-2"] = { guid = "BOAT-2" } })
      stub(GameApi, "Tool_Range").returns(2)
      local zoneState = ZoneStateFixture({
        assaultBoats = {
          ["BOAT-1"] = { beachLaneId = "W1-B1", status = "launched", finalPoint = FINAL_POINT },
          ["BOAT-2"] = { beachLaneId = "W1-B2", status = "pending" },
        },
      })

      AssaultBoat.updateBoats(buildConfig(), zoneState)

      assert.are.equal("launched", zoneState.assaultBoats["BOAT-1"].status)
      assert.are.equal("pending", zoneState.assaultBoats["BOAT-2"].status)
      assert.are.same({}, AssaultBoat.findLandedLaneIdSet(zoneState))
    end)
  end)

  describe("hasPendingBoats", function()
    it("should return true when a boat is still pending", function()
      local zoneState = ZoneStateFixture({ assaultBoats = {
        ["BOAT-1"] = { status = "launched" },
        ["BOAT-2"] = { status = "pending" },
      } })

      assert.is_true(AssaultBoat.hasPendingBoats(zoneState))
    end)

    it("should return false when no boat is pending", function()
      local zoneState = ZoneStateFixture({ assaultBoats = { ["BOAT-1"] = { status = "launched" } } })

      assert.is_false(AssaultBoat.hasPendingBoats(zoneState))
    end)

    it("should return false when no boats were paired", function()
      local zoneState = ZoneStateFixture({})

      assert.is_false(AssaultBoat.hasPendingBoats(zoneState))
    end)
  end)

  describe("estimateShoreArrival", function()
    local NOW = 1000

    ---@return SBJ__AmphibOpsConfig
    local function buildEstimateConfig()
      local amphibOps = buildConfig()
      amphibOps.formation.shipSpeedKt = 14
      amphibOps.route.launchStationFarNm = 4
      return amphibOps
    end

    ---Add a carrier `offshoreNm` off the lane origin with one pending boat
    ---@param unitMap table<string, table>
    ---@param boats table<string, SBJ__AssaultBoatState>
    ---@param guid string
    ---@param offshoreNm number
    ---@param isInArea boolean Whether the carrier is in the ACV staging area
    local function addCarrier(unitMap, boats, guid, offshoreNm, isInArea)
      local pos = LaneGeometry.buildPoint(frame, -offshoreNm * constants.METERS_PER_NM, 0)
      unitMap[guid] = {
        guid = guid,
        latitude = pos.latitude,
        longitude = pos.longitude,
        inArea = function() return isInArea end,
      }
      boats["BOAT-" .. guid] = { shipGuid = guid, beachLaneId = "W1-B1", status = "pending" }
    end

    ---@param boats table<string, SBJ__AssaultBoatState>
    ---@return SBJ__ZoneState
    local function buildEstimateZoneState(boats)
      return ZoneStateFixture({ lanes = { origin = ORIGIN, bearing = BEARING, waterLanes = {} }, assaultBoats = boats })
    end

    it("should launch the boats now when their carrier is already in the staging area", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 5, true)
      stubUnits(unitMap)

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, buildEstimateZoneState(boats), NOW)

      -- By hand: the boat runs 5 nm - 100 m = 4.946 nm at 30 kt = 593.5 s
      assert.is_near(NOW + 593.5, arrivalAt, 1)
    end)

    it("should let a carrier outside the staging area sail to the outer edge of the station band first", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 20, false)
      stubUnits(unitMap)

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, buildEstimateZoneState(boats), NOW)

      -- By hand: the carrier sails 16 nm at 14 kt (4114.3 s), then the boat runs 3.946 nm at 30 kt (473.5 s)
      assert.is_near(NOW + 4587.8, arrivalAt, 1)
    end)

    it("should launch from where the carrier is when it is already inside the outer edge", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 3, false)
      stubUnits(unitMap)

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, buildEstimateZoneState(boats), NOW)

      -- By hand: the boat runs 3 nm - 100 m = 2.946 nm at 30 kt = 353.5 s
      assert.is_near(NOW + 353.5, arrivalAt, 1)
    end)

    it("should wait for the last boat to reach the shore", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 5, true)
      addCarrier(unitMap, boats, "LST-2", 20, false)
      stubUnits(unitMap)

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, buildEstimateZoneState(boats), NOW)

      assert.is_near(NOW + 4587.8, arrivalAt, 1)
    end)

    it("should return now when the zone has no lanes", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 20, false)
      stubUnits(unitMap)

      local zoneState = ZoneStateFixture({ assaultBoats = boats })

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, zoneState, NOW)

      assert.are.equal(NOW, arrivalAt)
    end)

    it("should add no run time for a carrier that is already within the shore standoff", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 0.02, true)
      stubUnits(unitMap)

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, buildEstimateZoneState(boats), NOW)

      assert.are.equal(NOW, arrivalAt)
    end)

    it("should return now when no boat is still pending", function()
      local unitMap, boats = {}, {}
      addCarrier(unitMap, boats, "LST-1", 20, false)
      boats["BOAT-LST-1"].status = "launched"
      stubUnits(unitMap)

      local arrivalAt = AssaultBoat.estimateShoreArrival(buildEstimateConfig(), zone, buildEstimateZoneState(boats), NOW)

      assert.are.equal(NOW, arrivalAt)
    end)
  end)

  describe("findLandedLaneIdSet", function()
    it("should stop looking up a landed boat that is no longer found", function()
      local getUnit = stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = ZoneStateFixture({ assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "arrived" } } })

      assert.are.same({}, AssaultBoat.findLandedLaneIdSet(zoneState))
      assert.are.same({}, AssaultBoat.findLandedLaneIdSet(zoneState))

      assert.stub(getUnit).was.called(1)
    end)

    it("should free the parking slot of a landed boat that is no longer found", function()
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = ZoneStateFixture({
        assaultBoats = { ["BOAT-1"] = { beachLaneId = "W1-B1", status = "arrived" } },
        parkingSlots = { ["W1-B1"] = { false, "BOAT-1" } },
      })

      AssaultBoat.findLandedLaneIdSet(zoneState)

      assert.are.same({ false, false }, zoneState.parkingSlots["W1-B1"])
    end)
  end)
end)
