---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
local stub = require("luassert.stub")
local StubTracker = require("spec.support.stubTracker")
local PositionZones = require("src.modules.missileSystem.positionZones")
local Triggers = require("src.modules.missileSystem.triggers")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local LogRows = require("spec.support.logRows")

describe("MissileSystem PositionZones", function()
  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub

  local trackStub = StubTracker.stub

  before_each(function()
    logStub = trackStub(Logger, "log")
    errorStub = trackStub(Logger, "error")
  end)

  after_each(function()
    StubTracker.revertAll()
  end)

  describe("rebuild", function()
    it("should set area color for standard position zones regardless of side", function()
      local operationalAreas = {
        {
          name = "OPAREA-1",
          uShapeVertices = { "MASK-RP-1", "MASK-RP-2", "MASK-RP-3", "MASK-RP-4" },
          RL = {
            { area = { "RL-RP-1", "RL-RP-2", "RL-RP-3", "RL-RP-4" } }
          }
        }
      }
      local createdZones = {}

      trackStub(GameApi, "ScenEdit_GetEvent").returns({ triggers = {} })
      trackStub(GameApi, "VP_GetSide").returns({ standardzones = {} })
      trackStub(GameUtils, "normalizeToRPArray").invokes(function(zone)
        return zone.area
      end)
      trackStub(GameApi, "ScenEdit_SetTrigger").returns(true)
      trackStub(GameApi, "ScenEdit_SetEventTrigger").returns(true)
      trackStub(GameApi, "ScenEdit_AddZone").invokes(function(_, zoneType, opts)
        local zone = {
          description = opts.description,
          area = opts.area,
          zoneType = zoneType,
          areacolor = opts.areacolor
        }
        table.insert(createdZones, zone)
        return zone
      end)

      PositionZones.update(
        constants.SIDES.RED,
        operationalAreas,
        {},
        { constants.POSITION_TYPES.RELOAD_POINT }
      )

      assert.are.equal(2, #createdZones)
      assert.are.equal("4dd9822b", createdZones[1].areacolor)
      assert.are.equal(constants.ZONE_TYPES.STANDARD, createdZones[1].zoneType)
    end)

    it("should create mask zone as standard zone and store converted area", function()
      local operationalArea = {
        name = "OPAREA-1",
        uShapeVertices = { "MASK-RP-1", "MASK-RP-2", "MASK-RP-3", "MASK-RP-4" },
        RL = {
          { area = { "RL-RP-1", "RL-RP-2", "RL-RP-3", "RL-RP-4" } }
        }
      }
      local maskZoneType
      local maskZone

      trackStub(GameApi, "ScenEdit_GetEvent").returns({ triggers = {} })
      trackStub(GameApi, "VP_GetSide").returns({ standardzones = {} })
      trackStub(GameUtils, "normalizeToRPArray").invokes(function(zone)
        return { zone.description .. "-RP-1", zone.description .. "-RP-2" }
      end)
      trackStub(GameApi, "ScenEdit_SetTrigger").returns(true)
      trackStub(GameApi, "ScenEdit_SetEventTrigger").returns(true)
      trackStub(GameApi, "ScenEdit_AddZone").invokes(function(_, zoneType, opts)
        local zone = {
          description = opts.description,
          area = opts.area,
          areacolor = opts.areacolor
        }
        if opts.description == constants.POSITION_TYPES.MASK .. "/" .. operationalArea.name then
          maskZoneType = zoneType
          maskZone = zone
        end
        return zone
      end)

      PositionZones.update(
        constants.SIDES.BLUE,
        { operationalArea },
        {},
        { constants.POSITION_TYPES.RELOAD_POINT }
      )

      assert.are.equal(constants.ZONE_TYPES.STANDARD, maskZoneType)
      assert.are.equal("4dff6b6b", maskZone.areacolor)
      assert.are.same({
        constants.POSITION_TYPES.MASK .. "/" .. operationalArea.name .. "-RP-1",
        constants.POSITION_TYPES.MASK .. "/" .. operationalArea.name .. "-RP-2"
      }, operationalArea.mask.area)
    end)

    it("should log event trigger binding failure reason", function()
      local operationalArea = {
        name = "OPAREA-1",
        uShapeVertices = { "MASK-RP-1", "MASK-RP-2", "MASK-RP-3", "MASK-RP-4" },
        warehousePoints = {
          { latitude = 25.0, longitude = 121.0 }
        },
        RL = {
          { area = { "RL-RP-1", "RL-RP-2", "RL-RP-3", "RL-RP-4" } }
        }
      }

      trackStub(GameApi, "ScenEdit_GetEvent").returns({ triggers = {} })
      trackStub(GameApi, "VP_GetSide").returns({ standardzones = {} })
      trackStub(GameUtils, "normalizeToRPArray").invokes(function(zone)
        return zone.area
      end)
      trackStub(GameApi, "ScenEdit_SetTrigger").returns(true)
      trackStub(GameApi, "ScenEdit_SetEventTrigger").returns(nil)
      trackStub(GameApi, "ScenEdit_AddUnit").returns({ guid = "WAREHOUSE-1" })
      trackStub(GameApi, "ScenEdit_AddZone").invokes(function(_, zoneType, opts)
        return {
          description = opts.description,
          area = opts.area,
          zoneType = zoneType
        }
      end)

      PositionZones.update(
        constants.SIDES.BLUE,
        { operationalArea },
        {},
        { constants.POSITION_TYPES.RELOAD_POINT }
      )

      assert.stub(errorStub).was.called(1)
      local message = errorStub.calls[1].vals[1]
      local failure = LogRows.find(message, { reason = "set_event_trigger_failed" })
      assert.are.equal("OPAREA-1", failure.fields.area)
      -- Two info reports: the cleanup report, plus the init report's non-failing rows,
      -- which the per-row routing keeps out of the error sink.
      assert.stub(logStub).was.called(2)
    end)

    it("should remove only the zones, triggers and warehouses of the areas being left", function()
      local POS = constants.POSITION_TYPES
      local side = constants.SIDES.RED
      local leftTrigger = Triggers.formatTriggerName(side, POS.RELOAD_POINT, 1, "LEFT")
      local keptTrigger = Triggers.formatTriggerName(side, POS.RELOAD_POINT, 1, "KEPT")
      local zones = {
        ["RL/1/LEFT"] = { description = "RL/1/LEFT", area = { { name = "LEFT-RL-1" }, { name = "LEFT-RL-2" } } },
        ["MASK/LEFT"] = { description = "MASK/LEFT", area = { { name = "LEFT-MASK-1" }, { name = "LEFT-MASK-2" } } },
        ["RL/1/KEPT"] = { description = "RL/1/KEPT", area = { { name = "KEPT-RL-1" }, { name = "KEPT-RL-2" } } },
      }
      local sideObj = {
        standardzones = {
          { description = "RL/1/LEFT" }, { description = "MASK/LEFT" }, { description = "RL/1/KEPT" },
        },
        getstandardzone = function(_, description) return zones[description] end,
        unitsInArea = function() return { { guid = "WAREHOUSE-1" } } end,
      }
      local leftArea = {
        name = "LEFT",
        RL = { { area = { "LEFT-RL-1", "LEFT-RL-2" } } },
        mask = { area = { "LEFT-MASK-1", "LEFT-MASK-2" } },
      }

      trackStub(GameApi, "VP_GetSide").returns(sideObj)
      trackStub(GameApi, "ScenEdit_GetEvent").returns({
        triggers = {
          { UnitEntersArea = { Description = leftTrigger, Area = zones["RL/1/LEFT"].area } },
          { UnitEntersArea = { Description = keptTrigger, Area = zones["RL/1/KEPT"].area } },
        },
      })
      local removeZoneStub = trackStub(GameApi, "ScenEdit_RemoveZone").returns(true)
      local setTriggerStub = trackStub(GameApi, "ScenEdit_SetTrigger").returns(true)
      local setEventTriggerStub = trackStub(GameApi, "ScenEdit_SetEventTrigger").returns(true)
      local deleteRPStub = trackStub(GameApi, "ScenEdit_DeleteReferencePoint").returns(true)
      local deleteUnitStub = trackStub(GameApi, "ScenEdit_DeleteUnit").returns(true)

      PositionZones.update(side, {}, { leftArea }, { POS.RELOAD_POINT })

      local removedZones = {}
      for _, call in ipairs(removeZoneStub.calls) do
        table.insert(removedZones, call.vals[3].description)
      end
      table.sort(removedZones)
      assert.are.same({ "MASK/LEFT", "RL/1/LEFT" }, removedZones)

      local removedRPs = {}
      for _, call in ipairs(deleteRPStub.calls) do
        table.insert(removedRPs, call.vals[1].name)
      end
      table.sort(removedRPs)
      assert.are.same({ "LEFT-MASK-1", "LEFT-MASK-2", "LEFT-RL-1", "LEFT-RL-2" }, removedRPs)

      assert.stub(setTriggerStub).was.called(1)
      assert.are.same({ Description = leftTrigger, Mode = "remove" }, setTriggerStub.calls[1].vals[1])
      assert.stub(setEventTriggerStub).was.called(1)
      assert.are.equal(leftTrigger, setEventTriggerStub.calls[1].vals[2].description)

      assert.stub(deleteUnitStub).was.called_with({ guid = "WAREHOUSE-1" })
      assert.stub(errorStub).was_not.called()
    end)
  end)

  describe("update results", function()
    local POS = constants.POSITION_TYPES
    local SIDE = constants.SIDES.BLUE

    ---@type table
    local zoneOutcome
    ---@type luassert.spy
    local setTriggerStub
    ---@type luassert.spy
    local setEventTriggerStub
    ---@type luassert.spy
    local addUnitStub

    ---An area with `rlCount` reload points and a warehouse point
    ---@param rlCount integer
    local function makeArea(rlCount)
      local area = {
        name = "AREA-1",
        uShapeVertices = { "U1", "U2", "U3", "U4" },
        warehousePoints = { { latitude = 25.0, longitude = 121.0 } },
        RL = {},
      }
      for i = 1, rlCount do
        area.RL[i] = { area = { "RL" .. i .. "-A", "RL" .. i .. "-B" } }
      end
      return area
    end

    ---Zones, triggers and warehouses all succeed unless `zoneOutcome` says a description fails
    before_each(function()
      zoneOutcome = {}
      trackStub(GameApi, "ScenEdit_DeleteReferencePoint").returns(true)
      trackStub(GameApi, "VP_GetSide").returns({ standardzones = {} })
      trackStub(GameApi, "ScenEdit_GetEvent").returns({ triggers = {} })
      trackStub(GameUtils, "normalizeToRPArray").invokes(function(zone)
        return { zone.description .. "-RP" }
      end)
      setTriggerStub = trackStub(GameApi, "ScenEdit_SetTrigger").returns(true)
      setEventTriggerStub = trackStub(GameApi, "ScenEdit_SetEventTrigger").returns(true)
      addUnitStub = trackStub(GameApi, "ScenEdit_AddUnit").returns({ guid = "WAREHOUSE-1" })
      trackStub(GameApi, "ScenEdit_AddZone").invokes(function(_, _, opts)
        if zoneOutcome[opts.description] == false then
          return nil
        end
        return { description = opts.description, area = opts.area }
      end)
    end)

    ---@return string[] # Every message the update logged, info and error together
    local function allMessages()
      local messages = {}
      for _, call in ipairs(logStub.calls) do table.insert(messages, call.vals[2]) end
      for _, call in ipairs(errorStub.calls) do table.insert(messages, call.vals[1]) end
      return messages
    end

    ---@param where table<string, any>
    ---@return SpecLogRow|nil # First logged row with these fields
    local function findRow(where)
      for _, message in ipairs(allMessages()) do
        local row = LogRows.find(message, where)
        if row then return row end
      end
      return nil
    end

    ---@param key string
    ---@return table<string, string>|nil # Header fields of the first message that has this key
    local function headerWith(key)
      for _, message in ipairs(allMessages()) do
        local header = LogRows.header(message)
        if header[key] then return header end
      end
      return nil
    end

    it("should bind each position to a trigger named after it, on its side's event", function()
      local area = makeArea(2)

      PositionZones.update(SIDE, { area }, {}, { POS.RELOAD_POINT })

      local triggerName = Triggers.formatTriggerName(SIDE, POS.RELOAD_POINT, 2, "AREA-1")
      local zoneRP = Triggers.formatZoneName(POS.RELOAD_POINT, 2, "AREA-1") .. "-RP"
      local sent
      for _, call in ipairs(setTriggerStub.calls) do
        if call.vals[1].Description == triggerName then sent = call.vals[1] end
      end
      assert.are.same({
        Description = triggerName,
        Mode = "add",
        type = "UnitEntersArea",
        TargetFilter = { TargetSide = SIDE },
        Area = { zoneRP },
        ExitArea = false,
      }, sent)
      assert.stub(setEventTriggerStub).was.called_with(
        Triggers.formatEventName(SIDE, POS.RELOAD_POINT), { mode = "add", name = triggerName })
      assert.are.same({ zoneRP }, area.RL[2].area)
    end)

    it("should report how many triggers, masks and warehouses were built", function()
      PositionZones.update(SIDE, { makeArea(2) }, {}, { POS.RELOAD_POINT })

      local totals = headerWith("triggers")
      assert.are.equal("2/2", totals.triggers)
      assert.are.equal("1/1", totals.masks)
      assert.are.equal("1/1", totals.warehouses)
      assert.stub(errorStub).was_not.called()
    end)

    it("should count a position whose zone cannot be created as a failed trigger", function()
      zoneOutcome[Triggers.formatZoneName(POS.RELOAD_POINT, 2, "AREA-1")] = false

      PositionZones.update(SIDE, { makeArea(2) }, {}, { POS.RELOAD_POINT })

      assert.stub(errorStub).was.called(1)
      local message = errorStub.calls[1].vals[1]
      local failure = LogRows.find(message, { reason = "add_zone_failed" })
      assert.are.equal("2", failure.fields.index)
      assert.are.equal("1/2", LogRows.header(message).triggers)
    end)

    for _, case in ipairs({
      { name = "the trigger", trigger = false, event = true, reason = "set_trigger_failed" },
      { name = "the event binding", trigger = true, event = false, reason = "set_event_trigger_failed" },
      { name = "both", trigger = false, event = false, reason = "set_trigger_and_event_trigger_failed" },
    }) do
      it("should name the reason when " .. case.name .. " fails", function()
        setTriggerStub:revert()
        setEventTriggerStub:revert()
        trackStub(GameApi, "ScenEdit_SetTrigger").returns(case.trigger or nil)
        trackStub(GameApi, "ScenEdit_SetEventTrigger").returns(case.event or nil)

        PositionZones.update(SIDE, { makeArea(1) }, {}, { POS.RELOAD_POINT })

        assert.stub(errorStub).was.called(1)
        local message = errorStub.calls[1].vals[1]
        assert.is_not_nil(LogRows.find(message, { reason = case.reason }))
      end)
    end

    it("should report a mask zone that cannot be created", function()
      zoneOutcome[Triggers.formatMaskZoneName("AREA-1")] = false
      local area = makeArea(1)

      PositionZones.update(SIDE, { area }, {}, { POS.RELOAD_POINT })

      local message = errorStub.calls[1].vals[1]
      assert.is_not_nil(LogRows.find(message, { kind = "mask", reason = "add_zone_failed" }))
      assert.are.equal("0/1", LogRows.header(message).masks)
      assert.is_nil(area.mask)
    end)

    it("should report warehouses that cannot be added", function()
      addUnitStub:revert()
      trackStub(GameApi, "ScenEdit_AddUnit").returns(nil)

      PositionZones.update(SIDE, { makeArea(1) }, {}, { POS.RELOAD_POINT })

      local message = errorStub.calls[1].vals[1]
      assert.is_not_nil(LogRows.find(message, { kind = "warehouse", reason = "add_warehouse_failed" }))
      assert.are.equal("0/1", LogRows.header(message).warehouses)
    end)

    it("should report how many triggers and zones the cleanup removed", function()
      local leftTrigger = Triggers.formatTriggerName(SIDE, POS.RELOAD_POINT, 1, "LEFT")
      local zoneName = Triggers.formatZoneName(POS.RELOAD_POINT, 1, "LEFT")
      local zone = { description = zoneName, area = { { name = "LEFT-RP-1" } } }
      trackStub(GameApi, "VP_GetSide").returns({
        standardzones = { { description = zoneName } },
        getstandardzone = function() return zone end,
        unitsInArea = function() return {} end,
      })
      trackStub(GameApi, "ScenEdit_GetEvent").returns({
        triggers = { { UnitEntersArea = { Description = leftTrigger } } },
      })
      trackStub(GameApi, "ScenEdit_RemoveZone").returns(true)

      PositionZones.update(SIDE, {}, { { name = "LEFT", RL = { { area = {} } } } }, { POS.RELOAD_POINT })

      assert.is_not_nil(findRow({ kind = "trigger", removed = 1 }))
      assert.is_not_nil(findRow({ kind = "zone", removed = 1 }))
      assert.stub(errorStub).was_not.called()
    end)

    it("should fail the cleanup when the side's event is missing", function()
      trackStub(GameApi, "ScenEdit_GetEvent").returns(nil)

      PositionZones.update(SIDE, {}, { { name = "LEFT", RL = { { area = {} } } } }, { POS.RELOAD_POINT })

      local message = errorStub.calls[1].vals[1]
      assert.is_not_nil(LogRows.find(message, { kind = "trigger", reason = "cleanup_incomplete" }))
    end)

    it("should fail the cleanup when a zone cannot be removed", function()
      local zoneName = Triggers.formatZoneName(POS.RELOAD_POINT, 1, "LEFT")
      trackStub(GameApi, "VP_GetSide").returns({
        standardzones = { { description = zoneName } },
        getstandardzone = function() return { description = zoneName, area = { { name = "LEFT-RP-1" } } } end,
        unitsInArea = function() return {} end,
      })
      trackStub(GameApi, "ScenEdit_RemoveZone").returns(false)

      PositionZones.update(SIDE, {}, { { name = "LEFT", RL = { { area = {} } } } }, { POS.RELOAD_POINT })

      local message = errorStub.calls[1].vals[1]
      assert.is_not_nil(LogRows.find(message, { kind = "zone", reason = "cleanup_incomplete" }))
    end)
  end)
end)
