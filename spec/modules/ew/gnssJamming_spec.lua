---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- GnssJamming Unit Tests
local GnssJamming = require("src.modules.ew.gnssJamming")
local Utils = require("src.utils.utils")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("GnssJamming", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub
  before_each(function()
    logStub = stub(Logger, "log")
    errorStub = stub(Logger, "error")
  end)

  -- ============================================================================
  -- Shared mock data builders
  -- ============================================================================

  ---Create a GNSS jammer descriptor with sensible defaults
  ---@param overrides? table
  ---@return table
  local function makeDescriptor(overrides)
    local d = {
      name = "GNSS Jammer Alpha",
      zoneName = "GNSS Zone Alpha",
      pos = { latitude = 25.0, longitude = 121.0 },
      randomRadiusNm = 5,
      radiusNm = 50,
    }
    if overrides then
      for k, v in pairs(overrides) do d[k] = v end
    end
    return d
  end

  ---Create a CMO unit mock
  ---@param overrides? table
  ---@return table
  local function makeUnit(overrides)
    local u = {
      guid = "UNIT-001",
      name = "UNIT-001",
      dbid = 0,
      latitude = 25.0,
      longitude = 121.0,
    }
    if overrides then
      for k, v in pairs(overrides) do u[k] = v end
    end
    return u
  end

  ---Create a weapon unit mock with course data
  ---@param overrides? table
  ---@return table
  local function makeWeaponUnit(overrides)
    local w = {
      guid = "WPN-001",
      name = "AGM-84 Harpoon",
      dbid = 1001,
      course = {
        { latitude = 24.5, longitude = 120.5, TypeOf = "TerminalPoint" },
      },
      target = { latitude = 24.5, longitude = 120.5 },
    }
    if overrides then
      for k, v in pairs(overrides) do w[k] = v end
    end
    return w
  end

  ---Create a GNSS jamming config section
  ---@param overrides? table
  ---@return table
  local function makeGnssJammingConfig(overrides)
    local cfg = {
      gnssGuidedWeapons = {
        { dbid = 1001, jammingResistance = 30 },
        { dbid = 1002, jammingResistance = 80 },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do cfg[k] = v end
    end
    return cfg
  end

  ---Create a config object with the gnssJamming section
  ---@param sideField? string Side field key ("red", "blue", "ally")
  ---@param gnssOverrides? table Overrides for gnssJamming config
  ---@return table
  local function makeConfig(sideField, gnssOverrides)
    sideField = sideField or "blue"
    local cfg = {}
    cfg[sideField] = { gnssJamming = makeGnssJammingConfig(gnssOverrides) }
    return cfg
  end

  ---Create a zone mock
  ---@param overrides? table
  ---@return table
  local function makeZone(overrides)
    local z = {
      guid = "ZONE-001",
      description = "GNSS Zone Alpha",
    }
    if overrides then
      for k, v in pairs(overrides) do z[k] = v end
    end
    return z
  end

  ---Create a side object mock with standard zones
  ---@param zones? table
  ---@param getStandardZoneResult? table
  ---@return table
  local function makeSideObj(zones, getStandardZoneResult)
    return {
      standardzones = zones or {},
      getstandardzone = function(_, guid)
        return getStandardZoneResult
      end,
    }
  end

  -- ============================================================================
  -- jamming
  -- ============================================================================

  describe("jamming", function()
    local cachedSideConfigStub
    before_each(function()
      cachedSideConfigStub = stub(GameUtils, "getCachedSideConfig").returns({
        field = "blue",
        enemySide = "China",
      })
    end)

    -- ============================================================================
    -- Weapon Resolution
    -- ============================================================================

    describe("weapon resolution", function()
      -- Negative: returns false when no weapon unit found in event
      it("should return false when ScenEdit_UnitX returns nil", function()
        stub(GameApi, "ScenEdit_UnitX").returns(nil)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_false(result)
        assert.stub(errorStub).was.called(1)
      end)

      -- Negative: returns false when weapon unit wrapper fails
      it("should return false when ScenEdit_GetUnit returns nil", function()
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = "WPN-001" })
        stub(GameApi, "ScenEdit_GetUnit").returns(nil)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_false(result)
        assert.stub(errorStub).was.called(1)
      end)
    end)

    -- ============================================================================
    -- Weapon Matching
    -- ============================================================================

    describe("weapon matching", function()
      -- Negative: returns false when weapon is not in gnssGuidedWeapons list
      it("should return false when weapon dbid does not match any guided weapon", function()
        local weapon = makeWeaponUnit({ dbid = 9999 })
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_false(result)
      end)
    end)

    -- ============================================================================
    -- Jamming Success and Course Modification
    -- ============================================================================

    describe("jamming success and course modification", function()
      -- Positive: jams weapon with single waypoint (count == 1)
      it("should modify terminal point for weapon with single waypoint", function()
        local weapon = makeWeaponUnit({ dbid = 1001 })
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        -- jamChance > jammingResistance(30): random(100) returns 50
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 50 end
          if a == -100 and b == 100 then return 10 end
          if a and b then return a end
          return 50
        end)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_true(result)
        assert.are.equal("BOL", weapon.target.guid)
        assert.are.equal("TerminalPoint", weapon.course[1].TypeOf)
      end)

      -- Positive: jams weapon with zero waypoints (count == 0), uses target coordinates
      it("should use target coordinates when weapon has no course waypoints", function()
        local weapon = makeWeaponUnit({
          dbid = 1001,
          course = {},
          target = { latitude = 24.0, longitude = 120.0 },
        })
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 50 end
          if a == -100 and b == 100 then return 10 end
          if a and b then return a end
          return 50
        end)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_true(result)
        assert.are.equal("BOL", weapon.target.guid)
      end)

      -- Positive: modifies last waypoint for weapon with multiple waypoints
      it("should modify only the last waypoint for weapon with multiple waypoints", function()
        local weapon = makeWeaponUnit({
          dbid = 1001,
          course = {
            { latitude = 25.0, longitude = 121.0, TypeOf = "ManualPlottedCourseWaypoint" },
            { latitude = 24.8, longitude = 120.8, TypeOf = "ManualPlottedCourseWaypoint" },
            { latitude = 24.5, longitude = 120.5, TypeOf = "TerminalPoint" },
          },
          target = { latitude = 24.5, longitude = 120.5 },
        })
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 50 end
          if a == -100 and b == 100 then return 10 end
          if a and b then return a end
          return 50
        end)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_true(result)
        -- First two waypoints should be preserved
        assert.are.equal("ManualPlottedCourseWaypoint", weapon.course[1].TypeOf)
        assert.are.equal(25.0, weapon.course[1].latitude)
        assert.are.equal("ManualPlottedCourseWaypoint", weapon.course[2].TypeOf)
        assert.are.equal(24.8, weapon.course[2].latitude)
        -- Last waypoint should be modified to TerminalPoint
        assert.are.equal("TerminalPoint", weapon.course[3].TypeOf)
        assert.are.equal("BOL", weapon.target.guid)
      end)
    end)

    -- ============================================================================
    -- Jamming Resistance
    -- ============================================================================

    describe("jamming resistance", function()
      -- Negative: weapon resists jamming when jamChance <= jammingResistance
      it("should return false when weapon resists jamming", function()
        local weapon = makeWeaponUnit({ dbid = 1001 })
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        -- jamChance(20) <= jammingResistance(30) -> resist
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 20 end
          return 0
        end)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_false(result)
        assert.stub(logStub).was.called(1)
      end)

      -- Boundary: high-resistance weapon almost always resists
      it("should resist jamming for high-resistance weapon", function()
        local weapon = makeWeaponUnit({ dbid = 1002 }) -- jammingResistance = 80
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        -- jamChance(75) <= jammingResistance(80) -> resist
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 75 end
          return 0
        end)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_false(result)
      end)
    end)

    -- ============================================================================
    -- Missing Course Data
    -- ============================================================================

    describe("missing course data", function()
      -- Negative: returns false when weapon has no course data
      it("should return false and log error when weapon has nil course", function()
        local weapon = {
          guid = "WPN-001",
          name = "AGM-84 Harpoon",
          dbid = 1001,
          target = { latitude = 24.5, longitude = 120.5 },
        }
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 50 end
          return 0
        end)

        local result = GnssJamming.processJamming(makeConfig(), "Taiwan")

        assert.is_false(result)
        assert.stub(errorStub).was.called(1)
      end)
    end)

    -- ============================================================================
    -- Side Configuration
    -- ============================================================================

    describe("side configuration", function()
      -- Positive: works correctly with China side config
      it("should use correct side config field for China", function()
        cachedSideConfigStub.returns({
          field = "red",
          enemySide = "Taiwan",
        })

        local weapon = makeWeaponUnit({ dbid = 1001 })
        stub(GameApi, "ScenEdit_UnitX").returns({ guid = weapon.guid })
        stub(GameApi, "ScenEdit_GetUnit").returns(weapon)
        stub(math, "random").invokes(function(a, b)
          if a == 100 and b == nil then return 50 end
          if a == -100 and b == 100 then return 10 end
          if a and b then return a end
          return 50
        end)

        local config = makeConfig("red")
        local result = GnssJamming.processJamming(config, "China")

        assert.is_true(result)
      end)
    end)
  end)

  -- ============================================================================
  -- replaceJammers
  -- ============================================================================

  describe("replaceJammers", function()
    before_each(function()
      stub(GameUtils, "getCachedSideConfig").returns({
        field = "red",
        enemySide = "Taiwan",
      })
    end)

    ---Stub the CMO calls that adding a jammer makes, returning the tryAddUnit stub
    ---@return luassert.spy
    local function stubSuccessfulAdd()
      local tryAddUnitStub = stub(GameUtils, "tryAddUnit", function(params)
        return makeUnit({ name = params.name }), params.pos
      end)
      stub(GameApi, "ScenEdit_SetEMCON")
      stub(GameUtils, "createArea").returns({ "RP-001" })
      stub(GameApi, "ScenEdit_AddZone")
      stub(GameUtils, "setUnitEntersAreaEvent").returns(true)
      return tryAddUnitStub
    end

    -- Positive: removes the old zone, its reference points, trigger, and unit
    it("should remove each matching jamming zone and its unit before adding", function()
      local standardZone = {
        description = "GNSS Zone Alpha",
        area = { { name = "RP-001" }, { name = "RP-002" } },
      }
      stub(GameApi, "VP_GetSide").returns(makeSideObj({ makeZone() }, standardZone))
      local deleteReferencePointStub = stub(GameApi, "ScenEdit_DeleteReferencePoint")
      local removeZoneStub = stub(GameApi, "ScenEdit_RemoveZone")
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      stubSuccessfulAdd()

      GnssJamming.replaceJammers("China", { makeDescriptor() }, false)

      assert.stub(deleteReferencePointStub).was.called(2)
      assert.stub(removeZoneStub).was.called(1)
      assert.stub(deleteUnitStub).was.called_with({ side = "China", unitname = "GNSS Jammer Alpha" })
      assert.stub(GameUtils.setUnitEntersAreaEvent).was.called_with({ name = "GNSS Zone Alpha", mode = "remove" })
    end)

    -- Positive: removes zones for several descriptors
    it("should remove the zone of every descriptor that has one", function()
      local sideObj = {
        standardzones = {
          makeZone({ guid = "ZONE-A", description = "GNSS Zone Alpha" }),
          makeZone({ guid = "ZONE-B", description = "GNSS Zone Bravo" }),
        },
        getstandardzone = function(_, guid)
          if guid == "ZONE-A" then return { description = "GNSS Zone Alpha", area = {} } end
          if guid == "ZONE-B" then return { description = "GNSS Zone Bravo", area = {} } end
        end,
      }
      stub(GameApi, "VP_GetSide").returns(sideObj)
      local removeZoneStub = stub(GameApi, "ScenEdit_RemoveZone")
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      stubSuccessfulAdd()

      GnssJamming.replaceJammers("China", {
        makeDescriptor({ zoneName = "GNSS Zone Alpha" }),
        makeDescriptor({ name = "GNSS Jammer Bravo", zoneName = "GNSS Zone Bravo" }),
      }, false)

      assert.stub(removeZoneStub).was.called(2)
      assert.stub(deleteUnitStub).was.called(2)
    end)

    -- Negative: no zone means nothing to remove
    it("should not delete anything when no zone matches or the zone cannot be loaded", function()
      stub(GameApi, "VP_GetSide").returns(makeSideObj({ makeZone({ description = "Unrelated Zone" }) }))
      local removeZoneStub = stub(GameApi, "ScenEdit_RemoveZone")
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      stubSuccessfulAdd()

      GnssJamming.replaceJammers("China", { makeDescriptor() }, false)

      stub(GameApi, "VP_GetSide").returns(makeSideObj({ makeZone() }, nil))
      GnssJamming.replaceJammers("China", { makeDescriptor() }, false)

      assert.stub(removeZoneStub).was_not.called()
      assert.stub(deleteUnitStub).was_not.called()
    end)

    -- Negative: a missing side object still lets the add run
    it("should still add jammers when the side object is nil", function()
      stub(GameApi, "VP_GetSide").returns(nil)
      stubSuccessfulAdd()

      local count = GnssJamming.replaceJammers("China", { makeDescriptor() }, false)

      assert.are.equal(1, count)
    end)

    -- Positive: exact placement for control panel jammers
    it("should place each jammer exactly at pos on the given side when not scattering", function()
      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      local tryAddUnitStub = stubSuccessfulAdd()
      local setEMCONStub = GameApi.ScenEdit_SetEMCON
      local descriptor = makeDescriptor({ pos = { latitude = 26.0, longitude = 122.0 } })

      local count = GnssJamming.replaceJammers("Taiwan", { descriptor }, false)

      assert.are.equal(1, count)
      assert.stub(tryAddUnitStub).was.called_with({
        side = "Taiwan",
        name = "GNSS Jammer Alpha",
        pos = { latitude = 26.0, longitude = 122.0 },
        randomRadiusNm = 0,
        unitDBID = constants.PLATFORMS.GPS_JAMMER,
      })
      assert.stub(setEMCONStub).was.called(1)
      assert.stub(GameApi.ScenEdit_AddZone).was.called(1)
    end)

    -- Positive: scattered placement uses the descriptor's random radius
    it("should pass the descriptor's randomRadiusNm when scattering", function()
      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      local tryAddUnitStub = stubSuccessfulAdd()

      GnssJamming.replaceJammers("China", { makeDescriptor({ randomRadiusNm = 7 }) }, true)

      assert.are.equal(7, tryAddUnitStub.calls[1].vals[1].randomRadiusNm)
    end)

    -- Negative: area creation failure leaves the jammer without OECM or a zone
    it("should not set EMCON or add a zone when area creation fails", function()
      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      stub(GameUtils, "tryAddUnit").returns(makeUnit(), { latitude = 25.0, longitude = 121.0 })
      local setEMCONStub = stub(GameApi, "ScenEdit_SetEMCON")
      stub(GameUtils, "createArea").returns(false)
      local addZoneStub = stub(GameApi, "ScenEdit_AddZone")

      local count = GnssJamming.replaceJammers("China", { makeDescriptor() }, false)

      assert.are.equal(0, count)
      assert.stub(setEMCONStub).was_not.called()
      assert.stub(addZoneStub).was_not.called()
    end)
  end)

  -- ============================================================================
  -- deploySide
  -- ============================================================================

  describe("deploySide", function()
    before_each(function()
      stub(GameUtils, "getCachedSideConfig").returns({
        field = "red",
        enemySide = "Taiwan",
      })
    end)

    -- Positive: the side's old jammers are cleared before the new ones go in
    it("should remove the side's existing jammer zone and unit before adding new ones", function()
      local descriptor = makeDescriptor({ name = "Jammer A", zoneName = "Zone A" })
      local sideObj = makeSideObj({ makeZone({ description = "Zone A" }) }, { description = "Zone A", area = {} })
      stub(GameApi, "VP_GetSide").returns(sideObj)
      local removeZoneStub = stub(GameApi, "ScenEdit_RemoveZone")
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      stub(GameUtils, "tryAddUnit").returns(nil, nil)
      stub(GameUtils, "setUnitEntersAreaEvent").returns(true)

      GnssJamming.deploySide(makeConfig("red", { jammers = { ["Jammer A"] = descriptor } }), "China")

      assert.stub(removeZoneStub).was.called(1)
      assert.stub(deleteUnitStub).was.called_with({ side = "China", unitname = "Jammer A" })
    end)

    -- Positive: creates multiple jammers successfully
    it("should create multiple jammers and return success count", function()
      local descriptors = {
        alpha = makeDescriptor({ name = "Jammer A", zoneName = "Zone A" }),
        bravo = makeDescriptor({ name = "Jammer B", zoneName = "Zone B" }),
      }

      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      stub(GameUtils, "tryAddUnit", function(params)
        local name = params.name
        return makeUnit({ name = name }), { latitude = 25.0, longitude = 121.0 }
      end)
      stub(GameApi, "ScenEdit_SetEMCON")
      stub(GameUtils, "createArea").returns({ "RP-001" })
      stub(GameApi, "ScenEdit_AddZone")
      stub(GameUtils, "setUnitEntersAreaEvent").returns(true)

      local count = GnssJamming.deploySide(makeConfig("red", { jammers = descriptors }), "China")

      assert.are.equal(2, count)
    end)

    -- Negative: skips failed unit creations
    it("should skip descriptors where tryAddUnit fails", function()
      local descriptors = {
        alpha = makeDescriptor({ name = "Jammer A", zoneName = "Zone A" }),
        bravo = makeDescriptor({ name = "Jammer B", zoneName = "Zone B" }),
      }

      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      stub(GameUtils, "tryAddUnit", function(params)
        local name = params.name
        if name == "Jammer A" then
          return makeUnit({ name = name }), { latitude = 25.0, longitude = 121.0 }
        end
        return nil, nil
      end)
      stub(GameApi, "ScenEdit_SetEMCON")
      stub(GameUtils, "createArea").returns({ "RP-001" })
      stub(GameApi, "ScenEdit_AddZone")
      stub(GameUtils, "setUnitEntersAreaEvent").returns(true)

      local count = GnssJamming.deploySide(makeConfig("red", { jammers = descriptors }), "China")

      assert.are.equal(1, count)
    end)

    -- Negative: returns 0 when area creation fails for all
    it("should return 0 when jamming zone creation fails", function()
      local descriptors = {
        alpha = makeDescriptor({ name = "Jammer A", zoneName = "Zone A" }),
      }

      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      stub(GameUtils, "tryAddUnit").returns(
        makeUnit(), { latitude = 25.0, longitude = 121.0 }
      )
      stub(GameApi, "ScenEdit_SetEMCON")
      stub(GameUtils, "createArea").returns(false)

      local count = GnssJamming.deploySide(makeConfig("red", { jammers = descriptors }), "China")

      assert.are.equal(0, count)
    end)

    -- Boundary: empty descriptors returns 0
    it("should return 0 for empty descriptors table", function()
      stub(GameApi, "VP_GetSide").returns(makeSideObj())
      local tryAddUnitStub = stub(GameUtils, "tryAddUnit")

      local count = GnssJamming.deploySide(makeConfig("red", { jammers = {} }), "China")

      assert.are.equal(0, count)
      assert.stub(tryAddUnitStub).was_not.called()
    end)
  end)

  -- ============================================================================
  -- processJammerDestruction
  -- ============================================================================

  describe("processJammerDestruction", function()
    ---Create config holding China's jammer descriptors keyed by jammer name
    ---@param jammerDescriptorMap table
    ---@return table
    local function makeJammerConfig(jammerDescriptorMap)
      return makeConfig("red", { jammers = jammerDescriptorMap })
    end

    local destroyedJammer = { side = "China", name = "alpha" }

    -- Positive: removes matching zone by descriptor name
    it("should remove zone matching the named descriptor", function()
      local descriptor = makeDescriptor()
      local zone = makeZone({ description = "GNSS Zone Alpha" })
      local standardZone = {
        description = "GNSS Zone Alpha",
        area = { { name = "RP-001" }, { name = "RP-002" } },
      }
      local sideObj = makeSideObj({ zone }, standardZone)

      stub(GameApi, "VP_GetSide").returns(sideObj)
      local deleteReferencePointStub = stub(GameApi, "ScenEdit_DeleteReferencePoint")
      local removeZoneStub = stub(GameApi, "ScenEdit_RemoveZone")
      stub(GameUtils, "setUnitEntersAreaEvent").returns(true)

      local result = GnssJamming.processJammerDestruction(makeJammerConfig({ alpha = descriptor }), destroyedJammer)

      assert.is_true(result)
      assert.stub(deleteReferencePointStub).was.called(2)
      assert.stub(removeZoneStub).was.called(1)
      -- Should NOT delete unit (isDeleted is not passed)
    end)

    -- Positive: does not delete the jammer unit itself
    it("should not delete the jammer unit when removing zone", function()
      local descriptor = makeDescriptor()
      local zone = makeZone({ description = "GNSS Zone Alpha" })
      local standardZone = {
        description = "GNSS Zone Alpha",
        area = { { name = "RP-001" } },
      }
      local sideObj = makeSideObj({ zone }, standardZone)

      stub(GameApi, "VP_GetSide").returns(sideObj)
      stub(GameApi, "ScenEdit_DeleteReferencePoint")
      stub(GameApi, "ScenEdit_RemoveZone")
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      stub(GameUtils, "setUnitEntersAreaEvent").returns(true)

      GnssJamming.processJammerDestruction(makeJammerConfig({ alpha = descriptor }), destroyedJammer)

      assert.stub(deleteUnitStub).was_not.called()
    end)

    -- Negative: returns false when VP_GetSide returns nil
    it("should return false when side object is nil", function()
      stub(GameApi, "VP_GetSide").returns(nil)

      local result = GnssJamming.processJammerDestruction(makeJammerConfig({ alpha = makeDescriptor() }), destroyedJammer)

      assert.is_false(result)
    end)

    -- Negative: returns false when the unit name has no descriptor
    it("should return false when the destroyed unit is not a configured jammer", function()
      local sideObj = makeSideObj()
      local unit = { side = "China", name = "nonexistent" }
      stub(GameApi, "VP_GetSide").returns(sideObj)

      local result = GnssJamming.processJammerDestruction(makeJammerConfig({ alpha = makeDescriptor() }), unit)

      assert.is_false(result)
    end)

    -- Negative: returns false when no zone matches descriptor
    it("should return false when no zone matches the descriptor zoneName", function()
      local sideObj = makeSideObj({
        makeZone({ description = "Some Other Zone" }),
      })

      stub(GameApi, "VP_GetSide").returns(sideObj)

      local result = GnssJamming.processJammerDestruction(makeJammerConfig({ alpha = makeDescriptor() }), destroyedJammer)

      assert.is_false(result)
    end)

    -- Negative: returns false when getstandardzone returns nil
    it("should return false when getstandardzone returns nil for matching zone", function()
      local zone = makeZone({ description = "GNSS Zone Alpha" })
      local sideObj = makeSideObj({ zone }, nil)

      stub(GameApi, "VP_GetSide").returns(sideObj)

      local result = GnssJamming.processJammerDestruction(makeJammerConfig({ alpha = makeDescriptor() }), destroyedJammer)

      assert.is_false(result)
    end)
  end)
end)
