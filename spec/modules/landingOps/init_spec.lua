---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps Init Unit Tests
local LandingOps = require("src.modules.landingOps.init")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local Coordinator = require("src.modules.landingOps.coordinator")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("LandingOps", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub

  before_each(function()
    logStub = stub(Logger, "log")
    errorStub = stub(Logger, "error")
  end)

  ---Create a mock contact with sensible defaults
  ---@param overrides? table
  ---@return table
  local function buildContact(overrides)
    local contact = {
      guid = "CONTACT-001",
      typed = constants.CONTACT_TYPES.FACILITY_MOBILE,
      inArea = function() return true end,
    }
    if overrides then
      for k, v in pairs(overrides) do
        contact[k] = v
      end
    end
    return contact
  end

  ---Wrap an amphibious operations config section into the global config shape
  ---@param amphibOpsConfig table
  ---@return table
  local function buildConfig(amphibOpsConfig)
    return { red = { amphibOps = amphibOpsConfig } }
  end

  ---Create save data holding China's amphibious state
  ---@param amphibOps table
  ---@return table
  local function buildSaveData(amphibOps)
    return { red = { amphibOps = amphibOps, recon = {}, ground = {} } }
  end

  describe("init", function()
    it("should compute the holding positions of every ship in the zone into the saved calculation result", function()
      local rp = { latitude = 25.0, longitude = 121.0 }
      stub(GameApi, "ScenEdit_GetReferencePoints").returns({ rp })
      stub(GameApi, "World_GetPointFromBearing").returns(rp)
      local config = buildConfig({
        formation = {
          shipSpeedKt = 12,
          horizontalDistanceNm = 0.5,
          verticalDistanceNm = 1.0,
          deployLineSetbackNm = 2.0,
          rowBearingOffset = 90,
        },
        zones = { {
          name = "Taoyuan",
          heading = 180,
          landing = { laneCenter = { "RP-CENTER" } },
          fleet = {
            groups = { {
              to = { startingPoint = { "RP-075-1" } },
              shipCounts = {
                type075 = 2,
                type071 = 1,
                type076 = 1,
                type072iii = 1,
                type072a = 1,
                type073a = 1,
                ferry = 1,
                roro = 1,
                barge = 1,
                type082 = 1,
              },
            } }
          },
        } },
      })
      local saveData = buildSaveData({ calculationResult = {} })

      LandingOps.init(config, saveData)

      local result = saveData.red.amphibOps.calculationResult.Taoyuan.result
      assert.are.equal(2, #result.type075.locations)
      assert.are.equal(1, #result.type071.locations)
    end)
  end)

  describe("process", function()
    it("should forward landing state, contacts, time and resolved ships to coordinator, skipping a ship that is no longer found", function()
      local stubProcess = stub(Coordinator, "process")
      local config = buildConfig({})
      local saveData = buildSaveData({})
      local contacts = { buildContact() }
      local sideUnits = { { guid = "SHIP-001" }, { guid = "SHIP-GONE" }, { guid = "SHIP-002" } }
      local ships = { ["SHIP-001"] = { guid = "SHIP-001" }, ["SHIP-002"] = { guid = "SHIP-002" } }
      stub(GameApi, "ScenEdit_GetContacts").returns(contacts)
      stub(GameApi, "VP_GetSide").returns({ unitsBy = function() return sideUnits end })
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return ships[guid] end)
      stub(GameApi, "ScenEdit_CurrentTime").returns(100)

      LandingOps.process(config, saveData)

      local args = stubProcess.calls[1].vals
      assert.are.same(config, args[1])
      assert.are.same(saveData.red.amphibOps, args[2].amphibOps)
      assert.are.same(contacts, args[3].contacts)
      assert.are.equal(100, args[3].currentTime)
      assert.are.same({ ships["SHIP-001"], ships["SHIP-002"] }, args[3].ships)
    end)

    it("should log a heartbeat under the amphibious assault tag with the sim time", function()
      stub(Coordinator, "process")
      local logStub = stub(Logger, "log")
      stub(GameApi, "ScenEdit_GetContacts").returns({ buildContact() })
      stub(GameApi, "VP_GetSide").returns({ unitsBy = function() return {} end })
      stub(GameApi, "ScenEdit_CurrentTime").returns(4321)

      LandingOps.process(buildConfig({}), buildSaveData({}))

      assert.stub(logStub).was.called(1)
      assert.are.equal(constants.TAGS.AMPHIBIOUS_ASSAULT, logStub.calls[1].vals[1])
      local text = logStub.calls[1].vals[2]
      assert.truthy(text:find("scope=landingOpsProcess", 1, true))
      assert.truthy(text:find('time="1970-01-01 01:12:01"', 1, true))
      assert.truthy(text:find("elapsedSec=", 1, true))
    end)

    it("should skip the coordinator when contacts are unavailable", function()
      local stubProcess = stub(Coordinator, "process")
      stub(GameApi, "ScenEdit_GetContacts").returns(nil)

      LandingOps.process(buildConfig({}), buildSaveData({}))

      assert.stub(stubProcess).was_not.called()
    end)
  end)

  describe("removeDestroyedUnit", function()
    it("should remove the unit from the zone that recorded it", function()
      local zoneStateA = ZoneStateFixture({ heliWave = { transport = { currentWave = {} }, attackHelis = {} } })
      local zoneStateB = ZoneStateFixture({ heliWave = { transport = { currentWave = { T1 = {} } }, attackHelis = {} } })
      local saveData = buildSaveData({ zoneStates = { A = zoneStateA, B = zoneStateB } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "T1"))

      assert.is_nil(zoneStateB.heliWave.transport.currentWave.T1)
    end)

    it("should return false when no zone recorded the unit", function()
      local saveData = buildSaveData({ zoneStates = { A = ZoneStateFixture({ heliWave = { transport = { currentWave = {} }, attackHelis = {} } }) } })

      assert.is_false(LandingOps.removeDestroyedUnit(saveData, "NOPE"))
    end)

    it("should remove a destroyed ACV so it no longer counts against the wave quota", function()
      local zoneState = ZoneStateFixture({ acvWave = { guids = { zbd05 = { "ACV-1", "ACV-2" } }, pausedAt = {}, isFirstWaveFull = false } })
      local saveData = buildSaveData({ zoneStates = { A = zoneState } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "ACV-1"))

      assert.are.same({ "ACV-2" }, zoneState.acvWave.guids.zbd05)
    end)

    it("should remove a destroyed assault boat", function()
      local zoneState = ZoneStateFixture({ assaultBoats = { ["BOAT-1"] = { phase = "launched" }, ["BOAT-2"] = { phase = "launched" } } })
      local saveData = buildSaveData({ zoneStates = { A = zoneState } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "BOAT-1"))

      assert.is_nil(zoneState.assaultBoats["BOAT-1"])
      assert.is_not_nil(zoneState.assaultBoats["BOAT-2"])
    end)

    it("should remove a destroyed hovercraft", function()
      local zoneState = ZoneStateFixture({ hovercraft = { ["LCAC-1"] = { phase = "enroute" } } })
      local saveData = buildSaveData({ zoneStates = { A = zoneState } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "LCAC-1"))

      assert.is_nil(zoneState.hovercraft["LCAC-1"])
    end)

    it("should remove a destroyed minesweeper", function()
      local zoneState = ZoneStateFixture({ minesweepers = { ["MCM-1"] = { isDone = false } } })
      local saveData = buildSaveData({ zoneStates = { A = zoneState } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "MCM-1"))

      assert.is_nil(zoneState.minesweepers["MCM-1"])
    end)

    it("should free the parking slot of a destroyed unit at once and keep the slots a dense array", function()
      local zoneState = ZoneStateFixture({ parkingSlots = { ["W1-B1"] = { "ACV-1", "ACV-2" } } })
      local saveData = buildSaveData({ zoneStates = { A = zoneState } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "ACV-1"))

      assert.are.same({ false, "ACV-2" }, zoneState.parkingSlots["W1-B1"])
    end)

    it("should remove a unit from every record that holds it", function()
      local zoneState = ZoneStateFixture({
        assaultBoats = { ["BOAT-1"] = { phase = "arrived" } },
        parkingSlots = { ["W1-B1"] = { false, "BOAT-1" } },
      })
      local saveData = buildSaveData({ zoneStates = { A = zoneState } })

      assert.is_true(LandingOps.removeDestroyedUnit(saveData, "BOAT-1"))

      assert.is_nil(zoneState.assaultBoats["BOAT-1"])
      assert.are.same({ false, false }, zoneState.parkingSlots["W1-B1"])
    end)
  end)
end)
