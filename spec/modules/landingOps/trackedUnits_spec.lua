---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps TrackedUnits Unit Tests
local TrackedUnits = require("src.modules.landingOps.trackedUnits")
local GameApi = require("src.utils.gameApi")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("TrackedUnits", function()
  autoRevert(before_each, after_each)

  ---Build a zone state where one GUID sits in every record that can hold it
  ---@param guid string
  ---@return SBJ__ZoneState
  local function buildZoneStateHolding(guid)
    return ZoneStateFixture({
      acvWave = { guids = { zbd05 = { "ACV-KEEP", guid } }, pausedAt = {}, isFirstWaveFull = false },
      assaultBoats = { [guid] = { phase = "arrived" }, ["BOAT-KEEP"] = { phase = "arrived" } },
      hovercraft = { [guid] = { phase = "enroute" } },
      minesweepers = { [guid] = { isDone = false } },
      heliWave = {
        transport = { currentWave = { [guid] = {} } },
        attackHelis = { [guid] = {} },
        airlift = { currentWave = { [guid] = {} } },
      },
      parkingSlots = { ["W1-B1"] = { guid, "ACV-KEEP" } },
    })
  end

  ---@param zoneState SBJ__ZoneState
  ---@param guid string
  local function assertRemovedEverywhere(zoneState, guid)
    assert.are.same({ "ACV-KEEP" }, zoneState.acvWave.guids.zbd05)
    assert.is_nil(zoneState.assaultBoats[guid])
    assert.is_not_nil(zoneState.assaultBoats["BOAT-KEEP"])
    assert.is_nil(zoneState.hovercraft[guid])
    assert.is_nil(zoneState.minesweepers[guid])
    assert.is_nil(zoneState.heliWave.transport.currentWave[guid])
    assert.is_nil(zoneState.heliWave.attackHelis[guid])
    assert.is_nil(zoneState.heliWave.airlift.currentWave[guid])
    assert.are.same({ false, "ACV-KEEP" }, zoneState.parkingSlots["W1-B1"])
  end

  describe("remove", function()
    it("should remove a unit from every record of the zone", function()
      local zoneState = buildZoneStateHolding("X-1")

      assert.is_true(TrackedUnits.remove(zoneState, "X-1"))

      assertRemovedEverywhere(zoneState, "X-1")
    end)

    it("should return false when no record holds the unit", function()
      assert.is_false(TrackedUnits.remove(buildZoneStateHolding("X-1"), "NOPE"))
    end)

    it("should return false for a zone with no records yet", function()
      assert.is_false(TrackedUnits.remove(ZoneStateFixture(), "X-1"))
    end)

    ---Put a GUID into one unit record of a fresh zone state
    ---@type table<string, fun(zoneState: SBJ__ZoneState, guid: string)>
    local PUT_IN_RECORD = {
      minesweepers = function(zoneState, guid) zoneState.minesweepers[guid] = { isDone = false } end,
      assaultBoats = function(zoneState, guid) zoneState.assaultBoats[guid] = { phase = "arrived" } end,
      breacherSeats = function(zoneState, guid) zoneState.breacherSeats[guid] = { { beachLaneId = "W1-B1", slot = 1 } } end,
      holdingStations = function(zoneState, guid) zoneState.holdingStations[guid] = { latitude = 25, longitude = 121 } end,
      launchStations = function(zoneState, guid) zoneState.launchStations[guid] = { latitude = 25, longitude = 121 } end,
      breachers = function(zoneState, guid) zoneState.breachers[guid] = { beachLaneId = "W1-B1", slot = 1 } end,
      hovercraft = function(zoneState, guid) zoneState.hovercraft[guid] = { phase = "enroute" } end,
      acvWave = function(zoneState, guid) zoneState.acvWave.guids.zbd05 = { guid } end,
      parkingSlots = function(zoneState, guid) zoneState.parkingSlots["W1-B1"] = { guid } end,
      rallySlots = function(zoneState, guid) zoneState.rallySlots["W1-B1"] = { guid } end,
      objectiveSlots = function(zoneState, guid) zoneState.objectiveSlots["W1-B1"] = { guid } end,
    }

    ---Records of a fresh zone state that hold no unit GUID TrackedUnits should clear
    local NOT_UNIT_RECORDS = {
      waterLaneLoads = true,
      -- A lost barge or RORO aborts the zone, so its GUID stays in the group to be found missing
      adminOffloading = true,
    }

    it("should know for every record of a fresh zone state whether it holds units", function()
      for key, value in pairs(ZoneStateFixture()) do
        if type(value) == "table" then
          assert(PUT_IN_RECORD[key] ~= nil or NOT_UNIT_RECORDS[key] == true,
            "add zoneState." .. key .. " to PUT_IN_RECORD or NOT_UNIT_RECORDS")
        end
      end
    end)

    it("should remove a unit from each unit record of a fresh zone state", function()
      for key, putInRecord in pairs(PUT_IN_RECORD) do
        local zoneState = ZoneStateFixture()
        putInRecord(zoneState, "X-1")

        assert(TrackedUnits.remove(zoneState, "X-1"), "zoneState." .. key .. " held the unit")
        assert(not TrackedUnits.remove(zoneState, "X-1"), "zoneState." .. key .. " still holds the unit")
      end
    end)
  end)

  describe("findUnit", function()
    it("should return a unit that is still found and keep its records", function()
      local unit = { guid = "X-1" }
      stub(GameApi, "ScenEdit_GetUnit").returns(unit)
      local zoneState = buildZoneStateHolding("X-1")

      assert.are.equal(unit, TrackedUnits.findUnit(zoneState, "X-1"))
      assert.is_not_nil(zoneState.assaultBoats["X-1"])
    end)

    it("should remove a unit that is no longer found from every record, so it is looked up only once", function()
      local getUnit = stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = buildZoneStateHolding("X-1")

      assert.is_nil(TrackedUnits.findUnit(zoneState, "X-1"))

      assertRemovedEverywhere(zoneState, "X-1")
      assert.stub(getUnit).was.called(1)
    end)
  end)

  describe("prune", function()
    it("should remove a lost unit from every record and keep the living ones", function()
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        return guid ~= "X-1" and { guid = guid } or nil
      end)
      local zoneState = buildZoneStateHolding("X-1")

      TrackedUnits.prune(zoneState)

      assertRemovedEverywhere(zoneState, "X-1")
    end)

    it("should free a rally slot held by a lost unit", function()
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = ZoneStateFixture({ rallySlots = { ["W1-B1"] = { "ACV-DEAD" } } })

      TrackedUnits.prune(zoneState)

      assert.are.same({ false }, zoneState.rallySlots["W1-B1"])
    end)

    it("should free an objective slot held by a lost unit", function()
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local zoneState = ZoneStateFixture({ objectiveSlots = { ["W1-B1"] = { "ACV-DEAD" } } })

      TrackedUnits.prune(zoneState)

      assert.are.same({ false }, zoneState.objectiveSlots["W1-B1"])
    end)
  end)
end)
