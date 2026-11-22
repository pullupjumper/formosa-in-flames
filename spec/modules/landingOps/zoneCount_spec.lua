---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps ZoneCount Unit Tests
local ZoneCount = require("src.modules.landingOps.zoneCount")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("ZoneCount", function()
  autoRevert(before_each, after_each)

  before_each(function()
    stub(Logger, "log")
    stub(Logger, "warn")
    stub(Logger, "error")
  end)

  ---Create a landing mission descriptor
  ---@param overrides? table
  ---@return table
  local function buildMission(overrides)
    local mission = {
      name = "TestMission",
      startTime = 3600,
    }
    if overrides then
      for k, v in pairs(overrides) do mission[k] = v end
    end
    return mission
  end

  ---Create an operational zone descriptor
  ---@param overrides? table
  ---@return table
  local function buildZone(overrides)
    local zone = {
      name = "ZoneAlpha",
      sags = {},
      heading = 270,
      movement = {
        holdingAreas = {
          deployLine = { "RP-LST-1", "RP-LST-2" },
          mothership = { "RP-ANC-1", "RP-ANC-2" },
        },
      },
      air = {
      },
      landing = {
        laneCenter = { "RP-CENTER" },
        boat = { missions = { buildMission({ name = "BoatMission1" }) } },
        lst = {
          speed = 10,
          distance = 5,
        },
        acv = {
          area = { "RP-ACV-1", "RP-ACV-2" },
          destination = { { latitude = 25.0, longitude = 121.0 } },
        },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do
        if type(zone[k]) == "table" and (k == "movement" or k == "air" or k == "landing" or k == "fleet") then
          for groupKey, groupValue in pairs(v) do zone[k][groupKey] = groupValue end
        else
          zone[k] = v
        end
      end
    end
    return zone
  end

  ---Create a ship unit with sensible defaults
  ---@param overrides? table
  ---@return table
  local function buildUnit(overrides)
    local unit = {
      guid = "SHIP-001",
      name = "TestShip",
      dbid = constants.PLATFORMS.TYPE_071,
      type = "Ship",
      latitude = 25.0,
      longitude = 121.0,
      course = {},
      manualSpeed = 0,
      IsDestroyed = false,
      inArea = function() return false end,
      cargo = {
        [1] = {
          cargo = {
            { guid = "CARGO-ZBD-1", dbid = 241 },
            { guid = "CARGO-ZBD-2", dbid = 241 },
            { guid = "CARGO-ZTD-1", dbid = 240 },
            { guid = "CARGO-ZTD-2", dbid = 240 },
          },
        },
      },
      deleteUnitCargo = function() return true end,
    }
    if overrides then
      for k, v in pairs(overrides) do unit[k] = v end
    end
    return unit
  end

  ---Create a contact
  ---@param overrides? table
  ---@return table
  local function buildContact(overrides)
    local contact = {
      guid = "CONTACT-001",
      typed = 8,
      inArea = function() return true end,
    }
    if overrides then
      for k, v in pairs(overrides) do contact[k] = v end
    end
    return contact
  end

  describe("countUnitsInEachArea", function()
    local config = {
      red = { amphibOps = { zones = { buildZone({ name = "A", air = { attackHelicopter = { zone = "CAS-A" } } }), buildZone({ name = "B", air = { attackHelicopter = { zone = "CAS-B" } } }) } } }
    }

    ---Stub China's units; each unit is a buildUnit override table
    ---@param units table[] Units China owns
    local function stubRedUnits(units)
      local byGuid = {}
      local sideUnits = {}
      for _, overrides in ipairs(units) do
        byGuid[overrides.guid] = buildUnit(overrides)
        table.insert(sideUnits, { guid = overrides.guid })
      end
      stub(GameApi, "VP_GetSide").returns({ units = sideUnits })
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return byGuid[guid] end)
    end

    ---Build an inArea method true only for the given CAS area
    local function inCasArea(casArea)
      return function(_, area) return area == casArea end
    end

    -- Counts each type only in the zone whose CAS area holds the unit
    it("should count unit types separately for each zone", function()
      stubRedUnits({
        { guid = "U-1", dbid = constants.PLATFORMS.ZBD05, inArea = inCasArea("CAS-A") },
        { guid = "U-2", dbid = constants.PLATFORMS.ZBD05, inArea = inCasArea("CAS-A") },
        { guid = "U-3", dbid = constants.PLATFORMS.MC,    inArea = inCasArea("CAS-B") },
      })

      local result = ZoneCount.countUnitsInEachArea(config.red.amphibOps.zones)

      assert.are.equal(2, result.A["ZBD-05"])
      assert.are.equal(0, result.A["AirborneCorps"])
      assert.are.equal(1, result.B["AirborneCorps"])
      assert.are.equal(0, result.B["ZBD-05"])
    end)

    it("should ignore platforms that are not landed unit types", function()
      stubRedUnits({ { guid = "U-1", dbid = constants.PLATFORMS.TYPE_071, inArea = inCasArea("CAS-A") } })

      local result = ZoneCount.countUnitsInEachArea(config.red.amphibOps.zones)

      for _, count in pairs(result.A) do
        assert.are.equal(0, count)
      end
    end)

    -- A unit listed on the side but already gone must not break the count
    it("should skip side units that no longer resolve", function()
      stub(GameApi, "VP_GetSide").returns({ units = { { guid = "GONE" } } })
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      local result = ZoneCount.countUnitsInEachArea(config.red.amphibOps.zones)

      assert.are.equal(0, result.A["ZBD-05"])
    end)
  end)


  describe("countContactsInArea", function()
    local area = { "RP-ZONE-1", "RP-ZONE-2" }

    -- Counts ground contacts (typed == 8) in area
    it("should count ground contacts in the specified area", function()
      local contacts = {
        buildContact(),
        buildContact({ guid = "CONTACT-002" }),
        buildContact({ guid = "CONTACT-003" }),
      }

      local count = ZoneCount.countContactsInArea(contacts, area)

      assert.are.equal(3, count)
    end)

    it("should not count contacts with typed other than 8", function()
      local contacts = {
        buildContact({ typed = 8 }),
        buildContact({ guid = "CONTACT-002", typed = 1 }),
        buildContact({ guid = "CONTACT-003", typed = 3 }),
      }

      local count = ZoneCount.countContactsInArea(contacts, area)

      assert.are.equal(1, count)
    end)

    it("should not count contacts outside the area", function()
      local contacts = {
        buildContact({ inArea = function() return true end }),
        buildContact({ guid = "CONTACT-002", inArea = function() return false end }),
      }

      local count = ZoneCount.countContactsInArea(contacts, area)

      assert.are.equal(1, count)
    end)

    it("should return zero when no contacts are ground type in area", function()
      local contacts = {
        buildContact({ typed = 1 }),
        buildContact({ guid = "CONTACT-002", inArea = function() return false end }),
      }

      local count = ZoneCount.countContactsInArea(contacts, area)

      assert.are.equal(0, count)
    end)
  end)

end)
