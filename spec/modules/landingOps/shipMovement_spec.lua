---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps ShipMovement Unit Tests
local ShipMovement = require("src.modules.landingOps.shipMovement")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("ShipMovement", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub

  before_each(function()
    logStub = stub(Logger, "log")
    stub(Logger, "warn")
    errorStub = stub(Logger, "error")
  end)

  ---Create a ship unit with sensible defaults
  ---@param overrides? table
  ---@return table
  local function buildUnit(overrides)
    local unit = {
      guid = "SHIP-001",
      name = "TestShip",
      dbid = constants.PLATFORMS.TYPE_075,
      course = {},
      manualSpeed = 0,
      inArea = function() return false end,
      group = nil,
    }
    if overrides then
      for k, v in pairs(overrides) do unit[k] = v end
    end
    return unit
  end

  ---Create a location coordinate
  ---@param overrides? table
  ---@return table
  local function buildLocation(overrides)
    local loc = { latitude = 25.0, longitude = 121.0 }
    if overrides then
      for k, v in pairs(overrides) do loc[k] = v end
    end
    return loc
  end

  ---Create a ship calculation result entry
  ---@param overrides? table
  ---@return table
  local function buildShipRow(overrides)
    local row = {
      locations = { buildLocation(), buildLocation({ latitude = 25.1 }) },
      locationIndex = 1,
      dbid = constants.PLATFORMS.TYPE_075,
    }
    if overrides then
      for k, v in pairs(overrides) do row[k] = v end
    end
    return row
  end

  ---Create a full result table for all ship types
  ---@param overrides? table
  ---@return table
  local function buildShipRowMap(overrides)
    local result = {
      type075 = buildShipRow({ dbid = constants.PLATFORMS.TYPE_075 }),
      type076 = buildShipRow({ dbid = constants.PLATFORMS.TYPE_076 }),
      type072iii = buildShipRow({ dbid = constants.PLATFORMS.TYPE_072III }),
      type072a = buildShipRow({ dbid = constants.PLATFORMS.TYPE_072A }),
      type073a = buildShipRow({ dbid = constants.PLATFORMS.TYPE_073A }),
      type071 = buildShipRow({ dbid = constants.PLATFORMS.TYPE_071 }),
      ferry = buildShipRow({ dbid = constants.PLATFORMS.FERRY }),
      roro = buildShipRow({ dbid = constants.PLATFORMS.FERRY }),
      barge = buildShipRow({ dbid = constants.PLATFORMS.BARGE }),
      type082 = buildShipRow({ dbid = constants.PLATFORMS.TYPE_082 }),
    }
    if overrides then
      for k, v in pairs(overrides) do result[k] = v end
    end
    return result
  end

  ---Create formation settings
  ---@param overrides? table
  ---@return table
  local function buildFormation(overrides)
    local settings = {
      shipSpeedKt = 12,
      brake = { distanceNm = 0.5, speedKt = 5 },
      horizontalDistanceNm = 0.5,
      verticalDistanceNm = 1.0,
      deployLineSetbackNm = 2.0,
      rowBearingOffset = 90,
    }
    if overrides then
      for k, v in pairs(overrides) do settings[k] = v end
    end
    return settings
  end

  ---Create a SAG descriptor
  ---@param overrides? table
  ---@return table
  local function buildSAGDescriptor(overrides)
    local desc = {
      groupName = "SAG Alpha",
      to = {
        holdingArea = {
          { latitude = 24.0, longitude = 120.0 },
          { latitude = 24.1, longitude = 120.1 },
        },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do desc[k] = v end
    end
    return desc
  end

  ---Create an operational zone descriptor
  ---@param overrides? table
  ---@return table
  local function buildZone(overrides)
    local zone = {
      name = "Taoyuan",
      heading = 180,
      sags = {},
      landing = { laneCenter = { "RP-CENTER" } },
      fleet = {
        stagingArea = { "RP-STAGING-1", "RP-STAGING-2" },
        groups = {
          {
            from = { heading = 220, startingPoint = { "RP-FROM-075" } },
            to = {
              startingPoint = { "RP-075-1" },
            },
            shipCounts = {
              type075 = 2,
              type071 = 2,
              type076 = 1,
              type072iii = 2,
              type072a = 2,
              type073a = 1,
              ferry = 1,
              roro = 1,
              barge = 1,
              type082 = 1,
            },
          },
        },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do zone[k] = v end
    end
    return zone
  end

  ---Create an amphibOpsConfig; `sags` overrides land in the zone
  ---@param overrides? table
  ---@return table
  local function buildAmphibOpsConfig(overrides)
    local config = {
      formation = buildFormation(),
      zones = { buildZone() },
    }
    if overrides then
      for k, v in pairs(overrides) do
        if k == "sags" then config.zones[1].sags = v else config[k] = v end
      end
    end
    return config
  end

  ---Create a calculationResult map indexed by zone name
  ---@param result? table Taoyuan ship calculation table (defaults to buildShipRowMap())
  ---@return table
  local function buildCalculationResult(result)
    return {
      Taoyuan = {
        name = "Taoyuan",
        result = result or buildShipRowMap(),
      },
    }
  end

  describe("moveToHoldingAreas", function()
    it("should move a Type 075 ship to the first calculated location", function()
      local shipRowMap = buildShipRowMap()
      local targetLocation = shipRowMap.type075.locations[1]
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_true(result)
      assert.are.same(targetLocation, unit.course[#unit.course])
      assert.are.equal(12, unit.manualSpeed)
      assert.stub(logStub).was.called(1)
    end)

    it("should record each moved ship's holding position by GUID", function()
      local shipRowMap = buildShipRowMap()
      local unit = buildUnit({ dbid = constants.PLATFORMS.TYPE_075, inArea = function() return true end })
      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local _, stations = ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(shipRowMap),
        { { guid = "SHIP-001", name = "SHIP-001" } }, config)

      assert.are.same({ ["SHIP-001"] = shipRowMap.type075.locations[1] }, stations)
    end)

    it("should count ships without a row in the header instead of logging a row each", function()
      local shipRowMap = buildShipRowMap()
      local units = {
        ["SHIP-001"] = buildUnit({ guid = "SHIP-001", dbid = constants.PLATFORMS.TYPE_075, inArea = function() return true end }),
        ["SHIP-002"] = buildUnit({ guid = "SHIP-002", dbid = 999999, inArea = function() return true end }),
        ["SHIP-003"] = buildUnit({ guid = "SHIP-003", dbid = 999999, inArea = function() return true end }),
      }
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return units[guid] end)

      local config = buildAmphibOpsConfig()
      ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(shipRowMap),
        { { guid = "SHIP-001", name = "SHIP-001" }, { guid = "SHIP-002", name = "SHIP-002" }, { guid = "SHIP-003", name = "SHIP-003" } }, config)

      local text = logStub.calls[1].vals[2]
      assert.truthy(string.find(text, "unmatched=2", 1, true))
      assert.is_nil(string.find(text, "reason=unmatched", 1, true))
    end)

    it("should move a Type 071 ship to LPD area location when index is within range", function()
      local shipRowMap = buildShipRowMap()
      local targetLocation = shipRowMap.type071.locations[1]
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_071,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.same(targetLocation, unit.course[#unit.course])
    end)

    -- No overflow row; a Type 071 beyond the configured count is skipped in place
    it("should skip a Type 071 ship when its row locations are exhausted", function()
      local shipRowMap = buildShipRowMap({
        type071 = buildShipRow({
          dbid = constants.PLATFORMS.TYPE_071,
          locations = { buildLocation() },
          locationIndex = 2,
        }),
      })
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_071,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.same({}, unit.course)
    end)

    it("should move a Ferry ship matched by name", function()
      local shipRowMap = buildShipRowMap()
      local targetLocation = shipRowMap.ferry.locations[1]
      local unit = buildUnit({
        name = "Ferry",
        dbid = 99999,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.same(targetLocation, unit.course[#unit.course])
    end)

    it("should move a RORO ship matched by name", function()
      local shipRowMap = buildShipRowMap()
      local targetLocation = shipRowMap.roro.locations[1]
      local unit = buildUnit({
        name = "RORO",
        dbid = 99999,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.same(targetLocation, unit.course[#unit.course])
    end)

    it("should move a Barge ship matched by name", function()
      local shipRowMap = buildShipRowMap()
      local targetLocation = shipRowMap.barge.locations[1]
      local unit = buildUnit({
        name = "Barge",
        dbid = 99999,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.same(targetLocation, unit.course[#unit.course])
    end)

    it("should increment locationIndex after moving a ship", function()
      local shipRowMap = buildShipRowMap()
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" }, { guid = "SHIP-002" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.equal(3, shipRowMap.type075.locationIndex)
    end)

    it("should teleport ship via SetUnit when debug is enabled", function()
      local shipRowMap = buildShipRowMap()
      local targetLocation = shipRowMap.type075.locations[1]
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig({ debug = { enabled = true } })
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.stub(stubSetUnit).was.called(1)
      assert.stub(stubSetUnit).was.called_with({
        guid = "SHIP-001",
        latitude = targetLocation.latitude,
        longitude = targetLocation.longitude,
      })
      assert.are.equal(0, unit.manualSpeed)
    end)

    it("should issue course to SAG group ships", function()
      local sagDesc = buildSAGDescriptor()
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = {} },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      stub(GameApi, "ScenEdit_GetUnit").returns(sagUnit)

      local config = buildAmphibOpsConfig({ sags = { sagDesc } })
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      local holdingArea = sagDesc.to.holdingArea
      assert.are.same(holdingArea[1], sagUnit.course[1])
      assert.are.same(holdingArea[#holdingArea], sagUnit.course[#sagUnit.course])
    end)

    it("should position Type 052D destroyer at holding point in testing mode", function()
      local sagDesc = buildSAGDescriptor()
      local destroyer = buildUnit({
        guid = "DDG-001",
        dbid = constants.PLATFORMS.TYPE_052D,
      })
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = { "DDG-001" } },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(id)
        if id == "SAG Alpha" then return sagUnit end
        if id == "DDG-001" then return destroyer end
        return nil
      end)

      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.stub(stubSetUnit).was.called(1)
      local callArgs = stubSetUnit.calls[1].vals[1]
      assert.are.equal("DDG-001", callArgs.guid)
      assert.are.equal(sagDesc.to.holdingArea[2].latitude, callArgs.latitude)
      assert.are.equal(sagDesc.to.holdingArea[2].longitude, callArgs.longitude)
      assert.are.equal(180, destroyer.heading)
    end)

    it("should position second Type 052D behind the first one in testing mode", function()
      local sagDesc = buildSAGDescriptor()
      local ddg1 = buildUnit({ guid = "DDG-001", dbid = constants.PLATFORMS.TYPE_052D })
      local ddg2 = buildUnit({ guid = "DDG-002", dbid = constants.PLATFORMS.TYPE_052D })
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = { "DDG-001", "DDG-002" } },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()
      local behindPoint = buildLocation({ latitude = 24.5, longitude = 120.5 })
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "World_GetPointFromBearing").returns(behindPoint)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(id)
        if id == "SAG Alpha" then return sagUnit end
        if id == "DDG-001" then return ddg1 end
        if id == "DDG-002" then return ddg2 end
        return nil
      end)

      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.stub(stubSetUnit).was.called(2)
      local secondCall = stubSetUnit.calls[2].vals[1]
      assert.are.equal("DDG-002", secondCall.guid)
      assert.are.equal(behindPoint.latitude, secondCall.latitude)
      assert.are.equal(behindPoint.longitude, secondCall.longitude)
    end)

    it("should position Type 054A frigates at flanking angles in testing mode", function()
      local sagDesc = buildSAGDescriptor()
      local frigate1 = buildUnit({ guid = "FFG-001", dbid = constants.PLATFORMS.TYPE_054A })
      local frigate2 = buildUnit({ guid = "FFG-002", dbid = constants.PLATFORMS.TYPE_054A })
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = { "FFG-001", "FFG-002" } },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()
      local flankPoint = buildLocation({ latitude = 24.3, longitude = 120.3 })
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      local stubGetPoint = stub(GameApi, "World_GetPointFromBearing").returns(flankPoint)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(id)
        if id == "SAG Alpha" then return sagUnit end
        if id == "FFG-001" then return frigate1 end
        if id == "FFG-002" then return frigate2 end
        return nil
      end)

      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.stub(stubSetUnit).was.called(2)
      assert.stub(stubGetPoint).was.called(2)

      local firstBearingCall = stubGetPoint.calls[1].vals[1]
      local secondBearingCall = stubGetPoint.calls[2].vals[1]
      assert.are.equal(180 - (-45), firstBearingCall.bearing)
      assert.are.equal(180 - 45, secondBearingCall.bearing)
    end)

    it("should skip units that cannot be retrieved", function()
      local filteredUnits = { { guid = "MISSING-001" } }
      local calculationResult = buildCalculationResult()

      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_true(result)
    end)

    it("should skip units not in any staging area", function()
      local shipRowMap = buildShipRowMap()
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return false end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.are.equal(1, shipRowMap.type075.locationIndex)
    end)

    it("should fail and log SAG group when group unit is not found", function()
      local sagDesc = buildSAGDescriptor()
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      local config = buildAmphibOpsConfig({ sags = { sagDesc } })
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_false(result)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=sag_group_not_found"))
    end)

    it("should fail and log when operation calculation result is missing", function()
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = {}

      local stubGetUnit = stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_false(result)
      assert.stub(stubGetUnit).was_not.called()
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=calculation_result_missing"))
    end)

    -- Absent calculationResult map must fail the same way as a missing zone entry
    it("should fail and log when calculationResult is nil", function()
      local filteredUnits = { { guid = "SHIP-001" } }

      local stubGetUnit = stub(GameApi, "ScenEdit_GetUnit")

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, nil, filteredUnits, config)

      assert.is_false(result)
      assert.stub(stubGetUnit).was_not.called()
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=calculation_result_missing"))
    end)

    it("should fail and log when a ship calculation entry is missing", function()
      local shipRowMap = buildShipRowMap()
      shipRowMap.type075 = nil
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_false(result)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=calculation_entry_missing"))
    end)

    it("should fail and log when SAG unitlist is missing in testing mode", function()
      local sagDesc = buildSAGDescriptor()
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = nil,
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      stub(GameApi, "ScenEdit_GetUnit").returns(sagUnit)

      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_false(result)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=sag_unitlist_missing"))
    end)

    it("should fail and log when SAG holding area is missing", function()
      local sagDesc = buildSAGDescriptor({ to = {} })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      stub(GameApi, "ScenEdit_GetUnit")

      local config = buildAmphibOpsConfig({ sags = { sagDesc } })
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_false(result)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=holding_area_missing"))
    end)

    it("should skip missing ships in SAG unitlist during testing mode", function()
      local sagDesc = buildSAGDescriptor()
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = { "MISSING-DDG" } },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(id)
        if id == "SAG Alpha" then return sagUnit end
        return nil
      end)

      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_true(result)
      assert.stub(stubSetUnit).was_not.called()
      assert.truthy(string.find(logStub.calls[1].vals[2], "skipped=1"))
    end)

    it("should skip positioning when getNextPosition returns nil for SAG ships", function()
      local sagDesc = buildSAGDescriptor()
      local frigate = buildUnit({ guid = "FFG-001", dbid = constants.PLATFORMS.TYPE_054A })
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = { "FFG-001" } },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "World_GetPointFromBearing").returns(nil)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(id)
        if id == "SAG Alpha" then return sagUnit end
        if id == "FFG-001" then return frigate end
        return nil
      end)

      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })
      local zone = config.zones[1]
      local result = ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.is_true(result)
      assert.stub(stubSetUnit).was_not.called()
      assert.truthy(string.find(logStub.calls[1].vals[2], "skipped=1"))
    end)

    it("should not teleport ship when debug is disabled", function()
      local shipRowMap = buildShipRowMap()
      local unit = buildUnit({
        dbid = constants.PLATFORMS.TYPE_075,
        inArea = function() return true end,
      })
      local filteredUnits = { { guid = "SHIP-001" } }
      local calculationResult = buildCalculationResult(shipRowMap)

      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_GetUnit").returns(unit)

      local config = buildAmphibOpsConfig()
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      assert.stub(stubSetUnit).was_not.called()
    end)

    it("should only set course for SAG and not position ships when not testing", function()
      local sagDesc = buildSAGDescriptor()
      local sagUnit = buildUnit({
        guid = "SAG-001",
        group = { unitlist = { "DDG-001" } },
      })
      local filteredUnits = {}
      local calculationResult = buildCalculationResult()

      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_GetUnit").returns(sagUnit)

      local config = buildAmphibOpsConfig({ sags = { sagDesc } })
      local zone = config.zones[1]
      ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, config)

      local holdingArea = sagDesc.to.holdingArea
      assert.are.same(holdingArea[1], sagUnit.course[1])
      assert.are.same(holdingArea[#holdingArea], sagUnit.course[#sagUnit.course])
      assert.stub(stubSetUnit).was_not.called()
    end)
  end)

  describe("buildHoldingPositions", function()
    local stubGetRPs, stubGetPoint

    before_each(function()
      stubGetRPs = stub(GameApi, "ScenEdit_GetReferencePoints")
      stubGetPoint = stub(GameApi, "World_GetPointFromBearing")
    end)

    it("should create the operation entry in calculationResult when it does not exist", function()
      local rp075 = buildLocation({ latitude = 25.0 })
      local derivedPoint = buildLocation({ latitude = 26.0 })

      stubGetRPs.invokes(function(rpName)
        if rpName == "RP-075-1" then return { rp075 } end
        return { buildLocation() }
      end)
      stubGetPoint.returns(derivedPoint)

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      assert.is_not_nil(calculationResult.Taoyuan)
      assert.are.equal("Taoyuan", calculationResult.Taoyuan.name)
      assert.is_not_nil(calculationResult.Taoyuan.result.type075)
      assert.is_not_nil(calculationResult.Taoyuan.result.type071)
      assert.is_not_nil(calculationResult.Taoyuan.result.type076)
      assert.is_not_nil(calculationResult.Taoyuan.result.type072iii)
      assert.is_not_nil(calculationResult.Taoyuan.result.type072a)
      assert.is_not_nil(calculationResult.Taoyuan.result.type073a)
      assert.is_not_nil(calculationResult.Taoyuan.result.ferry)
      assert.is_not_nil(calculationResult.Taoyuan.result.roro)
      assert.is_not_nil(calculationResult.Taoyuan.result.barge)
    end)

    it("should assign correct DBIDs for all ship types in the result", function()
      local rp = buildLocation()
      stubGetRPs.returns({ rp })
      stubGetPoint.returns(rp)

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      local result = calculationResult.Taoyuan.result
      assert.are.equal(constants.PLATFORMS.TYPE_075, result.type075.dbid)
      assert.are.equal(constants.PLATFORMS.TYPE_071, result.type071.dbid)
      assert.are.equal(constants.PLATFORMS.TYPE_076, result.type076.dbid)
      assert.are.equal(constants.PLATFORMS.TYPE_072III, result.type072iii.dbid)
      assert.are.equal(constants.PLATFORMS.TYPE_072A, result.type072a.dbid)
      assert.are.equal(constants.PLATFORMS.TYPE_073A, result.type073a.dbid)
      assert.are.equal(constants.PLATFORMS.FERRY, result.ferry.dbid)
      assert.are.equal(constants.PLATFORMS.FERRY, result.roro.dbid)
      assert.are.equal(constants.PLATFORMS.BARGE, result.barge.dbid)
    end)

    it("should build one location per ship for every ship type", function()
      local rp = buildLocation()
      stubGetRPs.returns({ rp })
      stubGetPoint.returns(rp)

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      local result = calculationResult.Taoyuan.result
      local counts = config.zones[1].fleet.groups[1].shipCounts
      for key, count in pairs(counts) do
        assert.are.equal(count, #result[key].locations, key)
      end
    end)

    it("should derive Type 071 from Type 075 and Type 076 from Type 071 using vertical distance", function()
      local rp075 = buildLocation({ latitude = 25.0 })
      local derivedRp071 = buildLocation({ latitude = 25.5 })

      stubGetRPs.invokes(function(rpTable)
        if rpTable.area and rpTable.area[1] == "RP-075-1" then return { rp075 } end
        return { buildLocation() }
      end)
      stubGetPoint.invokes(function(params)
        if params.latitude == rp075.latitude and params.distance == 1.0 then
          return derivedRp071
        end
        return buildLocation()
      end)

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      local found = false
      for _, call in ipairs(stubGetPoint.calls) do
        local point = call.vals[1]
        if point.latitude == derivedRp071.latitude
            and point.longitude == derivedRp071.longitude
            and point.distance == 1.0 then
          found = true
          break
        end
      end
      assert.is_true(found)
    end)

    it("should derive barge position from Type 075 using deployLineSetbackNm", function()
      local rp075 = buildLocation({ latitude = 25.0 })

      stubGetRPs.invokes(function(rpTable)
        if rpTable.area and rpTable.area[1] == "RP-075-1" then return { rp075 } end
        return { buildLocation() }
      end)
      stubGetPoint.returns(buildLocation())

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      local found = false
      for _, call in ipairs(stubGetPoint.calls) do
        local point = call.vals[1]
        if point.latitude == rp075.latitude
            and point.longitude == rp075.longitude
            and point.distance == 2.0 then
          found = true
          break
        end
      end
      assert.is_true(found)
    end)

    it("should not overwrite existing operation entry in calculationResult", function()
      local rp = buildLocation()
      stubGetRPs.returns({ rp })
      stubGetPoint.returns(rp)

      local existingResult = buildShipRowMap()
      local calculationResult = {
        Taoyuan = { name = "Taoyuan", result = existingResult },
      }
      local config = buildAmphibOpsConfig()
      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      assert.are.equal(existingResult, calculationResult.Taoyuan.result)
    end)

    it("should process multiple operations independently", function()
      local rp = buildLocation()
      stubGetRPs.returns({ rp })
      stubGetPoint.returns(rp)

      local config = buildAmphibOpsConfig({})
      config.zones = { buildZone(), buildZone({ name = "Penghu" }) }
      local calculationResult = {}

      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      assert.is_not_nil(calculationResult.Taoyuan)
      assert.is_not_nil(calculationResult.Penghu)
    end)

    ---@param shipCounts table<string, integer>
    ---@return table<string, number[]> lateralsByRow Meters right of the lane center axis, per row
    ---@return number[]|nil waterLaneLaterals Lanes rebuilt from the gaps between the LST columns
    ---@return table calculationResult
    local function buildCenteredFormation(shipCounts)
      local center = { latitude = 25.0, longitude = 121.0 }
      stubGetRPs.invokes(function(rpTable)
        if rpTable.area[1] == "RP-CENTER" then return { center } end
        return { { latitude = 25.2, longitude = 120.95 } }
      end)
      stubGetPoint.invokes(function(params) return { latitude = params.latitude, longitude = params.longitude } end)
      local config = buildAmphibOpsConfig()
      config.zones[1].fleet.groups[1].shipCounts = shipCounts
      local calculationResult = {}

      assert.is_true(ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult))

      local frame = { origin = center, bearing = config.zones[1].heading }
      local lateralsByRow, all = {}, {}
      for key, row in pairs(calculationResult.Taoyuan.result) do
        lateralsByRow[key] = {}
        for _, location in ipairs(row.locations) do
          local _, lateralM = LaneGeometry.projectPoint(frame, location)
          table.insert(lateralsByRow[key], lateralM)
          table.insert(all, lateralM)
        end
      end
      local routeConfig = { waterLaneMinSpacingM = 500, waterLaneMaxSpacingM = 1000 }
      return lateralsByRow, LaneGeometry.buildWaterLaneLaterals(all, shipCounts.type082, routeConfig), calculationResult
    end

    it("should center one sweeper lane on the lane center when the widest row has an odd count", function()
      local spacingM = 0.5 * constants.METERS_PER_NM
      local lateralsByRow, lanes = buildCenteredFormation({ type072a = 3, type073a = 1, type082 = 1 })

      assert.are.equal(1, #lanes)
      assert.is_near(0, lanes[1], 1)
      assert.is_near(1.5 * spacingM, lateralsByRow.type072a[1], 1)
      assert.is_near(0.5 * spacingM, lateralsByRow.type072a[2], 1)
      assert.is_near(-0.5 * spacingM, lateralsByRow.type072a[3], 1)
    end)

    it("should center four sweeper lanes on the lane center when the widest row has an even count", function()
      local spacingM = 0.5 * constants.METERS_PER_NM
      local _, lanes = buildCenteredFormation({ type072a = 8, type073a = 7, ferry = 4, type082 = 4 })

      assert.are.equal(4, #lanes)
      for i, expected in ipairs({ -1.5, -0.5, 0.5, 1.5 }) do
        assert.is_near(expected * spacingM, lanes[i], 1)
      end
    end)

    it("should keep each row at its distance from the Type 075 reference point", function()
      local rp075 = { latitude = 25.2, longitude = 120.95 }
      local frame = { origin = { latitude = 25.0, longitude = 121.0 }, bearing = 180 }
      local _, _, calculationResult = buildCenteredFormation({ type075 = 2, type082 = 1 })

      local expectedAlong = LaneGeometry.projectPoint(frame, rp075)
      for _, location in ipairs(calculationResult.Taoyuan.result.type075.locations) do
        assert.is_near(expectedAlong, (LaneGeometry.projectPoint(frame, location)), 1)
      end
    end)

    it("should fail and log when the lane center reference point is missing", function()
      stubGetRPs.invokes(function(rpTable)
        if rpTable.area[1] == "RP-CENTER" then return {} end
        return { buildLocation() }
      end)
      stubGetPoint.returns(buildLocation())

      local result = ShipMovement.buildHoldingPositions(buildAmphibOpsConfig().zones, buildFormation(), {})

      assert.is_false(result)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=lane_center_missing"))
    end)

    it("should fail and log when a starting reference point is missing", function()
      stubGetRPs.invokes(function(rpTable)
        if rpTable.area and rpTable.area[1] == "RP-075-1" then return {} end
        return { buildLocation() }
      end)
      stubGetPoint.returns(buildLocation())

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      local result = ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      assert.is_false(result)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=reference_point_missing"))
    end)

    it("should fail and log when a derived starting point cannot be calculated", function()
      stubGetRPs.returns({ buildLocation() })
      stubGetPoint.returns(nil)

      local calculationResult = {}
      local config = buildAmphibOpsConfig()
      local result = ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      assert.is_false(result)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "reason=derived_point_failed"))
    end)

    it("should leave a ship type empty when its count is zero", function()
      local rp = buildLocation()
      stubGetRPs.returns({ rp })
      stubGetPoint.returns(rp)

      local config = buildAmphibOpsConfig()
      config.zones[1].fleet.groups[1].shipCounts.type075 = 0
      local calculationResult = {}

      ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult)

      assert.are.same({}, calculationResult.Taoyuan.result.type075.locations)
    end)
  end)

  describe("movement details", function()
    ---@param unitMap table<string, table>
    local function stubUnits(unitMap)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(id) return unitMap[id] end)
    end

    it("should send successive ships of one type to successive locations", function()
      local shipRowMap = buildShipRowMap()
      local first = buildUnit({ guid = "SHIP-001", dbid = constants.PLATFORMS.TYPE_075, inArea = function() return true end })
      local second = buildUnit({ guid = "SHIP-002", dbid = constants.PLATFORMS.TYPE_075, inArea = function() return true end })
      stubUnits({ ["SHIP-001"] = first, ["SHIP-002"] = second })
      local config = buildAmphibOpsConfig()
      local filteredUnits = { { guid = "SHIP-001" }, { guid = "SHIP-002" } }

      ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(shipRowMap), filteredUnits, config)

      assert.are.same(shipRowMap.type075.locations[1], first.course[#first.course])
      assert.are.same(shipRowMap.type075.locations[2], second.course[#second.course])
    end)

    it("should start every ship type at its first location after the positions are built", function()
      stub(GameApi, "ScenEdit_GetReferencePoints").returns({ buildLocation() })
      stub(GameApi, "World_GetPointFromBearing").returns(buildLocation())
      local config = buildAmphibOpsConfig()
      local calculationResult = {}

      assert.is_true(ShipMovement.buildHoldingPositions(config.zones, config.formation, calculationResult))

      for key, row in pairs(calculationResult.Taoyuan.result) do
        assert.are.equal(1, row.locationIndex, key)
      end
    end)

    it("should place a second and third Type 052D one trail distance behind the holding point", function()
      local sagDesc = buildSAGDescriptor()
      local sagUnit = buildUnit({ guid = "SAG-001", group = { unitlist = { "D1", "D2", "D3" } } })
      stubUnits({
        ["SAG Alpha"] = sagUnit,
        D1 = buildUnit({ guid = "D1", dbid = constants.PLATFORMS.TYPE_052D }),
        D2 = buildUnit({ guid = "D2", dbid = constants.PLATFORMS.TYPE_052D }),
        D3 = buildUnit({ guid = "D3", dbid = constants.PLATFORMS.TYPE_052D }),
      })
      stub(GameApi, "ScenEdit_SetUnit")
      local stubGetPoint = stub(GameApi, "World_GetPointFromBearing").returns(buildLocation())
      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })

      ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(), {}, config)

      local holdingPoint = sagDesc.to.holdingArea[2]
      assert.stub(stubGetPoint).was.called(2)
      for call = 1, 2 do
        local args = stubGetPoint.calls[call].vals[1]
        -- Zone heading 180, so behind the leader is bearing 0
        assert.are.equal(0, args.bearing)
        assert.are.equal(1.5, args.distance)
        assert.are.equal(holdingPoint.latitude, args.latitude)
        assert.are.equal(holdingPoint.longitude, args.longitude)
      end
    end)

    it("should place Type 054A frigates one flank distance from the holding point", function()
      local sagDesc = buildSAGDescriptor()
      local sagUnit = buildUnit({ guid = "SAG-001", group = { unitlist = { "F1" } } })
      stubUnits({ ["SAG Alpha"] = sagUnit, F1 = buildUnit({ guid = "F1", dbid = constants.PLATFORMS.TYPE_054A }) })
      stub(GameApi, "ScenEdit_SetUnit")
      local stubGetPoint = stub(GameApi, "World_GetPointFromBearing").returns(buildLocation())
      local config = buildAmphibOpsConfig({ sags = { sagDesc }, debug = { enabled = true } })

      ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(), {}, config)

      assert.are.equal(1.5, stubGetPoint.calls[1].vals[1].distance)
    end)

    it("should place only the SAG's Type 052D and Type 054A ships that still exist", function()
      local sagUnit = buildUnit({ guid = "SAG-001", group = { unitlist = { "D1", "GONE", "F1", "OTHER" } } })
      stubUnits({
        ["SAG Alpha"] = sagUnit,
        D1 = buildUnit({ guid = "D1", dbid = constants.PLATFORMS.TYPE_052D }),
        F1 = buildUnit({ guid = "F1", dbid = constants.PLATFORMS.TYPE_054A }),
        OTHER = buildUnit({ guid = "OTHER", dbid = constants.PLATFORMS.FERRY }),
      })
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "World_GetPointFromBearing").returns(buildLocation())
      local config = buildAmphibOpsConfig({ sags = { buildSAGDescriptor() }, debug = { enabled = true } })

      ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(), {}, config)

      local placed = {}
      for _, call in ipairs(stubSetUnit.calls) do
        placed[call.vals[1].guid] = true
      end
      assert.is_true(placed.D1)
      assert.is_true(placed.F1)
      assert.is_nil(placed.OTHER)
      assert.is_nil(placed.GONE)
    end)

    it("should set the SAG course when its holding area is a single point", function()
      local holdingArea = { buildLocation({ latitude = 24.0, longitude = 120.0 }) }
      local sagUnit = buildUnit({ guid = "SAG-001" })
      stubUnits({ ["SAG Alpha"] = sagUnit })
      local config = buildAmphibOpsConfig({ sags = { buildSAGDescriptor({ to = { holdingArea = holdingArea } }) } })

      local result = ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(), {}, config)

      assert.is_true(result)
      assert.are.same(holdingArea[1], sagUnit.course[#sagUnit.course])
    end)

    ---@param point table
    local function expectSagHoldingPointFailure(point)
      local sagUnit = buildUnit({ guid = "SAG-001", course = "untouched" })
      stubUnits({ ["SAG Alpha"] = sagUnit })
      local config = buildAmphibOpsConfig({ sags = { buildSAGDescriptor({ to = { holdingArea = { point } } }) } })

      local result = ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(), {}, config)

      assert.is_false(result)
      assert.are.equal("untouched", sagUnit.course)
    end

    it("should fail when the SAG holding point lacks a longitude", function()
      expectSagHoldingPointFailure({ latitude = 24.0 })
    end)

    it("should fail when the SAG holding point lacks a latitude", function()
      expectSagHoldingPointFailure({ longitude = 120.0 })
    end)

    it("should clear the SAG course once its ships are teleported in fast-forward", function()
      local sagUnit = buildUnit({ guid = "SAG-001", group = { unitlist = { "D1" } } })
      stubUnits({ ["SAG Alpha"] = sagUnit, D1 = buildUnit({ guid = "D1", dbid = constants.PLATFORMS.TYPE_052D }) })
      stub(GameApi, "ScenEdit_SetUnit")
      local config = buildAmphibOpsConfig({ sags = { buildSAGDescriptor() }, debug = { enabled = true } })

      ShipMovement.moveToHoldingAreas(config.zones[1], buildCalculationResult(), {}, config)

      assert.is_nil(sagUnit.course)
    end)
  end)
end)

describe("ShipMovement moveToLaunchStations", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local logStub

  before_each(function()
    logStub = stub(Logger, "log")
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

  describe("findArrivedFleet", function()
    local HOLDING = { arrivalNm = 0.15, timeoutSec = 1800 }
    local STATION_A = { latitude = 25.0, longitude = 121.0 }
    local STATION_B = { latitude = 25.1, longitude = 121.0 }

    ---@param ranges table<string, number|nil> Range to its station by GUID; nil means the ship is gone
    local function stubFleet(ranges)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if ranges[guid] then return { guid = guid } end
      end)
      stub(GameApi, "Tool_Range").invokes(function(guid) return ranges[guid] end)
    end

    local function buildZoneState()
      return ZoneStateFixture({ holdingStations = { ["SHIP-A"] = STATION_A, ["SHIP-B"] = STATION_B } })
    end

    it("should wait while no ship has reached its station", function()
      stubFleet({ ["SHIP-A"] = 5, ["SHIP-B"] = 5 })

      assert.is_nil(ShipMovement.findArrivedFleet(HOLDING, buildZoneState(), 1000))
    end)

    it("should return every ship once all of them are at their stations", function()
      stubFleet({ ["SHIP-A"] = 0.05, ["SHIP-B"] = 0.1 })

      local arrived = ShipMovement.findArrivedFleet(HOLDING, buildZoneState(), 1000)

      assert.are.equal(2, #arrived)
    end)

    it("should wait for a straggler that is still afloat before the timeout", function()
      stubFleet({ ["SHIP-A"] = 0.05, ["SHIP-B"] = 3 })
      local zoneState = buildZoneState()

      assert.is_nil(ShipMovement.findArrivedFleet(HOLDING, zoneState, 1000))
      assert.is_nil(ShipMovement.findArrivedFleet(HOLDING, zoneState, 1000 + 1799))
    end)

    it("should go without the straggler once the timeout after the first arrival has passed", function()
      stubFleet({ ["SHIP-A"] = 0.05, ["SHIP-B"] = 3 })
      local zoneState = buildZoneState()

      ShipMovement.findArrivedFleet(HOLDING, zoneState, 1000)
      local arrived = ShipMovement.findArrivedFleet(HOLDING, zoneState, 1000 + 1800)

      assert.are.same({ { guid = "SHIP-A" } }, arrived)
    end)

    it("should not wait for a sunk ship", function()
      stubFleet({ ["SHIP-A"] = 0.05 })
      local zoneState = buildZoneState()

      local arrived = ShipMovement.findArrivedFleet(HOLDING, zoneState, 1000)

      assert.are.same({ { guid = "SHIP-A" } }, arrived)
      assert.is_nil(zoneState.holdingStations["SHIP-B"])
    end)

    it("should never count a fleet with no ship left as arrived", function()
      stubFleet({})

      assert.is_nil(ShipMovement.findArrivedFleet(HOLDING, buildZoneState(), 99999))
    end)
  end)

  describe("moveToLaunchStations", function()
    local stubGetUnit, stubGetReferencePoints
    -- degrees of latitude per nautical mile (laneGeometry flat-earth scale)
    local NM = constants.METERS_PER_NM / constants.METERS_PER_DEGREE

    -- Zone heading 0 (north) with the lane center at 25.0N: along = (latitude - 25.0) in meters toward the north
    local center = { latitude = 25.0, longitude = 121.0 }

    local amphibOps = {
      route = { launchStationNearNm = 2, launchStationFarNm = 4 },
      formation = { brake = { distanceNm = 0.5, speedKt = 5 } },
    }

    ---Create a side unit entry as returned by the side's unit list
    ---@param guid string
    ---@return table
    local function sideUnit(guid)
      return { guid = guid, name = guid }
    end

    ---Create a zone heading north toward the shore
    ---@return table
    local function buildNorthZone()
      return buildZone({ heading = 0 })
    end

    ---Create an LST at the given distance offshore
    ---@param zone table
    ---@param offshoreNm number
    ---@param overrides? table
    ---@return table
    local function buildLST(zone, offshoreNm, overrides)
      local unit = buildUnit({
        latitude = center.latitude - offshoreNm * NM,
        longitude = center.longitude,
        inArea = function(_, area)
          return area == zone.movement.holdingAreas.deployLine
        end,
      })
      if overrides then
        for k, v in pairs(overrides) do unit[k] = v end
      end
      return unit
    end

    before_each(function()
      stubGetUnit = stub(GameApi, "ScenEdit_GetUnit")
      stubGetReferencePoints = stub(GameApi, "ScenEdit_GetReferencePoints").returns({ center })
    end)

    it("should move the formation to the middle of the 2-4 nm band keeping its shape", function()
      local zone = buildNorthZone()
      local rear = buildLST(zone, 12, sideUnit("SHIP-001"))
      local front = buildLST(zone, 11.2, sideUnit("SHIP-002"))
      stubGetUnit.invokes(function(id)
        return id == "SHIP-001" and rear or front
      end)

      local result = ShipMovement.moveToLaunchStations(
        amphibOps, zone, ZoneStateFixture(), { sideUnit("SHIP-001"), sideUnit("SHIP-002") }
      )

      assert.is_true(result)
      local rearStation, frontStation = rear.course[#rear.course], front.course[#front.course]
      assert.is_near(center.latitude - 3.4 * NM, rearStation.latitude, 1e-6)
      assert.is_near(center.latitude - 2.6 * NM, frontStation.latitude, 1e-6)
      assert.is_near(center.longitude, rearStation.longitude, 1e-6)
      assert.are.equal(zone.landing.lst.speed, rear.manualSpeed)
      assert.stub(logStub).was.called()
    end)

    it("should record each LST's launch station by GUID", function()
      local zone = buildNorthZone()
      local unit = buildLST(zone, 12)
      stubGetUnit.returns(unit)
      local zoneState = ZoneStateFixture()

      ShipMovement.moveToLaunchStations(amphibOps, zone, zoneState, { sideUnit("SHIP-001") })

      assert.are.same({ [unit.guid] = unit.course[#unit.course] }, zoneState.launchStations)
    end)

    it("should record no launch station for a RORO", function()
      local zone = buildNorthZone()
      stubGetUnit.returns(buildLST(zone, 12, { name = "RORO" }))
      local zoneState = ZoneStateFixture()

      ShipMovement.moveToLaunchStations(amphibOps, zone, zoneState, { sideUnit("SHIP-001") })

      assert.are.same({}, zoneState.launchStations)
    end)

    it("should keep the lateral position of each LST", function()
      local zone = buildNorthZone()
      local unit = buildLST(zone, 12, { longitude = center.longitude + 0.01 })
      stubGetUnit.returns(unit)

      ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), { sideUnit("SHIP-001") })

      local station = unit.course[#unit.course]
      assert.is_near(center.longitude + 0.01, station.longitude, 1e-6)
      assert.is_near(center.latitude - 3 * NM, station.latitude, 1e-6)
    end)

    it("should return false and leave courses untouched when the formation is deeper than the band", function()
      local zone = buildNorthZone()
      local rear = buildLST(zone, 12, sideUnit("SHIP-001"))
      local front = buildLST(zone, 9.5, sideUnit("SHIP-002"))
      stubGetUnit.invokes(function(id)
        return id == "SHIP-001" and rear or front
      end)

      local result = ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(),
        { sideUnit("SHIP-001"), sideUnit("SHIP-002") })

      assert.is_false(result)
      assert.are.same({}, rear.course)
      assert.are.same({}, front.course)
    end)

    -- No lane center means no reference to measure the band from
    it("should return false when the lane center is not set", function()
      stubGetReferencePoints.returns({})
      local zone = buildNorthZone()
      stubGetUnit.returns(buildLST(zone, 12))

      local result = ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), { sideUnit("SHIP-001") })

      assert.is_false(result)
    end)

    it("should not set course for RORO ships even when in holding area", function()
      local zone = buildNorthZone()
      local unit = buildLST(zone, 12, { name = "RORO" })
      stubGetUnit.returns(unit)

      ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), { sideUnit("SHIP-001") })

      assert.are.same({}, unit.course)
      assert.are.equal(0, unit.manualSpeed)
    end)

    it("should not set course for Barge ships even when in holding area", function()
      local zone = buildNorthZone()
      local unit = buildLST(zone, 12, { name = "Barge" })
      stubGetUnit.returns(unit)

      ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), { sideUnit("SHIP-001") })

      assert.are.same({}, unit.course)
    end)

    it("should not set course for Type 529 sweepers in the holding area", function()
      local zone = buildNorthZone()
      local sweepCourse = { { latitude = 24.0, longitude = 120.0 } }
      local unit = buildLST(zone, 12, { name = "Type 529", dbid = constants.PLATFORMS.TYPE_082, course = sweepCourse })
      stubGetUnit.returns(unit)

      local result = ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), { sideUnit("SHIP-001") })

      assert.is_true(result)
      assert.are.same(sweepCourse, unit.course)
    end)

    it("should set course for SAG groups to staging area", function()
      local sagCourse = { { latitude = 24.0, longitude = 120.0 } }
      local sagUnit = buildUnit({ guid = "SAG-001" })
      stubGetUnit.invokes(function(id)
        if id == "SAG Alpha" then return sagUnit end
        return nil
      end)

      local zone = buildZone()
      zone.sags = {
        {
          groupName = "SAG Alpha",
          to = { amphibiousVehicleStagingArea = sagCourse },
        },
      }

      local result = ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), {})

      assert.is_true(result)
      assert.are.same(sagCourse[1], sagUnit.course[#sagUnit.course])
      assert.stub(logStub).was.called()
    end)

    it("should teleport every SAG ship into formation and clear the SAG course in fast-forward", function()
      local ffConfig = {
        route = amphibOps.route,
        formation = amphibOps.formation,
        debug = { enabled = true, startPhase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT },
      }
      local sagCourse = { { latitude = 24.0, longitude = 120.0 } }
      local sagUnit = buildUnit({ guid = "SAG-001", group = { unitlist = { "D-1", "F-1" } } })
      local destroyer = buildUnit({ guid = "D-1", dbid = constants.PLATFORMS.TYPE_052D })
      local frigate = buildUnit({ guid = "F-1", dbid = constants.PLATFORMS.TYPE_054A })
      stubGetUnit.invokes(function(id)
        return ({ ["SAG Alpha"] = sagUnit, ["D-1"] = destroyer, ["F-1"] = frigate })[id]
      end)
      stub(GameApi, "World_GetPointFromBearing").returns({ latitude = 24.01, longitude = 120.01 })
      local setUnit = stub(GameApi, "ScenEdit_SetUnit")

      local zone = buildZone()
      zone.sags = { { groupName = "SAG Alpha", to = { amphibiousVehicleStagingArea = sagCourse } } }

      assert.is_true(ShipMovement.moveToLaunchStations(ffConfig, zone, ZoneStateFixture(), {}))

      assert.stub(setUnit).was.called_with({ guid = "D-1", latitude = 24.0, longitude = 120.0 })
      assert.stub(setUnit).was.called_with({ guid = "F-1", latitude = 24.01, longitude = 120.01 })
      assert.is_nil(sagUnit.course)
    end)

    it("should return false when SAG unit is not found", function()
      stubGetUnit.returns(nil)

      local zone = buildZone()
      zone.sags = {
        {
          groupName = "SAG Alpha",
          to = { amphibiousVehicleStagingArea = {} },
        },
      }

      local result = ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), {})

      assert.is_false(result)
    end)

    it("should skip units that cannot be retrieved", function()
      stubGetUnit.returns(nil)

      local zone = buildNorthZone()
      local units = { sideUnit("MISSING-001") }

      local result = ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), units)

      assert.is_true(result)
    end)

    it("should skip units that are not of type Ship", function()
      local zone = buildNorthZone()
      local unit = buildUnit({
        type = "Aircraft",
        inArea = function(_, area)
          return area == zone.movement.holdingAreas.deployLine
        end,
      })

      stubGetUnit.invokes(function(id)
        if id == "SHIP-001" then return unit end
        return nil
      end)

      local units = { sideUnit("SHIP-001") }

      ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), units)

      assert.are.same({}, unit.course)
    end)

    it("should not set course for ships not in any holding area", function()
      local unit = buildUnit({
        inArea = function() return false end,
      })

      stubGetUnit.invokes(function(id)
        if id == "SHIP-001" then return unit end
        return nil
      end)

      local zone = buildNorthZone()
      local units = { sideUnit("SHIP-001") }

      ShipMovement.moveToLaunchStations(amphibOps, zone, ZoneStateFixture(), units)

      assert.are.same({}, unit.course)
    end)
  end)

end)
