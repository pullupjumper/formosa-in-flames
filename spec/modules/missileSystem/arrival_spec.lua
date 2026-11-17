---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- Only the CMO boundary (GameApi) and the logger are faked. Transitions, Meeting, Concealment,
-- Movement and Ammo run for real, so the tests read their results back from the shared state,
-- from the orders sent to CMO and from the log line.
local stub = require("luassert.stub")
local Arrival = require("src.modules.missileSystem.arrival")
local Triggers = require("src.modules.missileSystem.triggers")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local LogRows = require("spec.support.logRows")

local POSTURE = constants.MISSILE_UNIT_POSTURE

local autoRevert = require("spec.support.autoRevert")

describe("MissileSystem Arrival", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local warnStub
  ---@type luassert.spy
  local setUnitStub
  ---@type luassert.spy
  local doctrineStub
  ---@type luassert.spy
  local cargoStub

  ---CMO units by guid and by name, as GameApi.ScenEdit_GetUnit finds them
  local world
  ---Buildings the hide mask area holds
  local buildings
  local NOW = 1700000000

  local RL_AREA = { "RL-1", "RL-2", "RL-3", "RL-4" }
  local OTHER_AREA = { "FAR-1", "FAR-2", "FAR-3", "FAR-4" }
  local ATP_AREA = { "ATP-1", "ATP-2", "ATP-3", "ATP-4" }
  local FP_AREA = { "FP-1", "FP-2", "FP-3", "FP-4" }
  local HA_AREA = { "HA-1", "HA-2", "HA-3", "HA-4" }

  before_each(function()
    world = {}
    buildings = { { guid = "guid-bldg" } }
    logStub = stub(Logger, "log")
    warnStub = stub(Logger, "warn")
    stub(Logger, "error")

    setUnitStub = stub(GameApi, "ScenEdit_SetUnit")
    doctrineStub = stub(GameApi, "ScenEdit_SetDoctrine")
    cargoStub = stub(GameApi, "ScenEdit_UpdateUnitCargo")
    stub(GameApi, "ScenEdit_CurrentTime").returns(NOW)
    stub(GameApi, "ScenEdit_WeaponAllocation").returns({})
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(idOrName)
      return world[idOrName]
    end)
    stub(GameApi, "VP_GetSide").returns({
      unitsInArea = function() return buildings end,
    })
  end)

  describe("process", function()
    local SYSTEM_KEY = constants.MISSILE_SYSTEM_TYPES.SRBM
    local WEAPON_DBID = 1234
    local SYSTEM_CONFIG = {
      launchers = { FU1 = { name = "FU1", transloader = "RS1", weaponDBID = WEAPON_DBID, ammoThreshold = 60 } },
      transloaders = { RS1 = { name = "RS1", launcher = "FU1", canisterStock = "CS1", weaponCountDefault = 8 } },
      canisterStocks = { CS1 = { name = "CS1", weaponCountDefault = 40 } },
    }

    ---@return table # Operational area every unit state of a test shares
    local function makeArea()
      return {
        name = "OPAREA-1",
        mask = { area = { "MASK-1", "MASK-2", "MASK-3", "MASK-4" } },
        RL = { { area = RL_AREA } },
        ATP = { { area = ATP_AREA } },
        FP = { { area = FP_AREA } },
        HA = { { area = HA_AREA } },
      }
    end

    ---Put a CMO unit into the world
    ---@param name string
    ---@param fields? table
    ---@return table
    local function addUnit(name, fields)
      local unit = {
        name = name,
        guid = "guid-" .. name:lower(),
        side = "China",
        dbid = 999999,
        mounts = {},
        inArea = function(self, area) return self.at == area end,
      }
      for k, v in pairs(fields or {}) do
        unit[k] = v
      end
      world[unit.guid] = unit
      world[unit.name] = unit
      return unit
    end

    ---A launcher unit holding `current` of 10 missiles
    ---@param name string
    ---@param current integer
    ---@param fields? table
    local function addLauncher(name, current, fields)
      local unit = addUnit(name, fields)
      unit.mounts = { {
        mount_dbid = 1,
        mount_weapons = { { wpn_dbid = WEAPON_DBID, wpn_current = current, wpn_maxcap = 10, wpn_default = 10 } },
      } }
      return unit
    end

    ---@param overrides? table Fields to override on the default enabled, empty system state
    local function makeSystemState(overrides)
      local systemState = { enabled = true, launchers = {}, transloaders = {}, canisterStocks = {} }
      for k, v in pairs(overrides or {}) do
        systemState[k] = v
      end
      return systemState
    end

    ---@param overrides? table Fields to override on the default policy-derived state
    local function buildRunCtx(overrides)
      local runCtx = { isAuto = true, hideOnEnterHA = false, hideTransloaderOnRLNoMeeting = false }
      for k, v in pairs(overrides or {}) do
        runCtx[k] = v
      end
      return runCtx
    end

    local function groundStateWith(systemState)
      return { missileSystemTypes = { [SYSTEM_KEY] = systemState } }
    end

    ---Fire UnitEntersArea against the given slice, with move switches built from params.policy
    ---@param params {groundState: table, unit: table, event: table, contacts?: table, policy?: table}
    ---An FP or HA event puts the unit in its own zone of that type; RL and ATP tests place units themselves
    local function enterArea(params)
      local ownZone = ({ FP = FP_AREA, HA = HA_AREA })[params.event.positionType]
      if ownZone then
        params.unit.at = ownZone
      end
      Arrival.process({
        missileSystemConfigMap = { [SYSTEM_KEY] = SYSTEM_CONFIG },
        groundState = params.groundState,
        unit = params.unit,
        event = params.event,
        contacts = params.contacts,
        runCtx = buildRunCtx(params.policy),
      })
    end

    local function enterEvent(positionType, areaName)
      local description = Triggers.formatTriggerName("China", positionType, 1, areaName or "AreaA")
      return { triggers = { { UnitEntersArea = { Description = description } } }, positionType = positionType }
    end

    local function enterEventRaw(description)
      return { triggers = { { UnitEntersArea = { Description = description } } } }
    end

    ---@return string|nil # The arrival log line, nil when arrival logged nothing
    local function arrivalLog()
      for _, call in ipairs(logStub.calls) do
        if LogRows.header(call.vals[2]).position then
          return call.vals[2]
        end
      end
      return nil
    end

    ---@return SpecLogRow|nil # The row the arrival logged, nil when arrival logged nothing
    local function arrivalRow()
      local message = arrivalLog()
      return message and LogRows.parse(message).rows[1]
    end

    ---@param unit table
    ---@return string|nil # Weapon control status last ordered for the unit
    local function wcsOf(unit)
      for i = #doctrineStub.calls, 1, -1 do
        local call = doctrineStub.calls[i]
        if call.vals[1].guid == unit.guid then
          return call.vals[2].weapon_control_status_land
        end
      end
      return nil
    end

    ---@param unit table
    ---@return boolean|nil # Hold-position flag last ordered for the unit
    local function holdPositionOf(unit)
      for i = #setUnitStub.calls, 1, -1 do
        local call = setUnitStub.calls[i]
        if call.vals[1].guid == unit.guid then
          return call.vals[1].holdposition
        end
      end
      return nil
    end

    ---@return boolean # Whether the unit was loaded into the hide building
    local function wasLoadedIntoBuilding()
      for _, call in ipairs(cargoStub.calls) do
        if call.vals[1].guid == "guid-bldg" and call.vals[1].mode == "add_cargo" then
          return true
        end
      end
      return false
    end

    it("should leave other systems alone when a unit enters FP", function()
      local unit = addUnit("FU1", { at = FP_AREA })
      addUnit("OTHER")
      local ownState = makeSystemState({ launchers = { FU1 = { name = "FU1", state = POSTURE.REPOSITIONING, operationalArea = makeArea() } } })
      local otherState = makeSystemState({ launchers = { OTHER = { name = "OTHER", state = POSTURE.REPOSITIONING, operationalArea = makeArea() } } })

      Arrival.process({
        missileSystemConfigMap = { [SYSTEM_KEY] = SYSTEM_CONFIG, other = SYSTEM_CONFIG },
        groundState = { missileSystemTypes = { [SYSTEM_KEY] = ownState, other = otherState } },
        unit = unit,
        event = enterEvent("FP"),
        runCtx = buildRunCtx(),
      })

      assert.are.equal(POSTURE.STATIC, ownState.launchers.FU1.state)
      assert.are.equal(POSTURE.REPOSITIONING, otherState.launchers.OTHER.state)
      assert.is_nil(wcsOf(world.OTHER))
    end)

    it("should stand still and fire freely, reported once, when entering FP while repositioning", function()
      local unit = addUnit("FU1")
      local launcherState = { name = "FU1", state = POSTURE.REPOSITIONING, operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      enterArea({ groundState = groundStateWith(systemState), unit = unit, event = enterEvent("FP") })

      assert.are.equal(POSTURE.STATIC, launcherState.state)
      assert.are.equal(constants.WCS.FREE, wcsOf(unit))
      assert.is_true(holdPositionOf(unit))
      assert.are.equal(1, #logStub.calls)
      assert.are.equal(constants.TAGS.MISSILE_SYSTEM, logStub.calls[1].vals[1])
      assert.are.equal("firing_ready", arrivalRow().fields.action)
      assert.are.equal("FP", LogRows.header(arrivalLog()).position)
    end)

    it("should not drop contacts when entering FP", function()
      local unit = addUnit("FU1")
      local contact = { actualunitid = unit.guid, DropContact = function() end }
      local systemState = makeSystemState({ launchers = { FU1 = { name = "FU1", operationalArea = makeArea() } } })
      local dropContactStub = stub(contact, "DropContact")

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("FP"),
        contacts = { contact },
      })

      assert.stub(dropContactStub).was_not.called()
    end)

    it("should drop only contacts whose actualunitid matches the incoming unit", function()
      local unit = addUnit("FU1", { side = "Taiwan" })
      local matchingContact = { actualunitid = unit.guid, DropContact = function() end }
      local otherContact = { actualunitid = "guid-other", DropContact = function() end }
      local systemState = makeSystemState({ launchers = { FU1 = { name = "FU1" } } })
      local matchingDropContactStub = stub(matchingContact, "DropContact")
      local otherDropContactStub = stub(otherContact, "DropContact")

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("HA"),
        contacts = { matchingContact, otherContact },
      })

      assert.stub(matchingDropContactStub).was.called(1)
      assert.stub(otherDropContactStub).was_not.called()
    end)

    it("should hold fire and load the launcher into a building when hideOnEnterHA is enabled", function()
      local unit = addLauncher("FU1", 10)
      addUnit("Building", { guid = "guid-bldg" })
      local launcherState = { name = "FU1", operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("HA"),
        policy = { hideOnEnterHA = true },
      })

      assert.are.equal(POSTURE.HIDE, launcherState.state)
      assert.are.equal(constants.WCS.HOLD, wcsOf(unit))
      assert.is_true(wasLoadedIntoBuilding())
      assert.are.equal("concealed", arrivalRow().fields.action)
    end)

    it("should not hide a launcher on HA when hideOnEnterHA is off", function()
      local unit = addLauncher("FU1", 10)
      addUnit("Building", { guid = "guid-bldg" })
      local launcherState = { name = "FU1", operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("HA"),
        policy = { hideOnEnterHA = false },
      })

      assert.is_nil(launcherState.state)
      assert.is_false(wasLoadedIntoBuilding())
    end)

    it("should stop a low launcher on HA without hiding it while it can still resupply", function()
      local unit = addLauncher("FU1", 2)
      addUnit("Building", { guid = "guid-bldg" })
      local launcherState = { name = "FU1", operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("HA"),
        policy = { hideOnEnterHA = true },
      })

      assert.are.equal(POSTURE.STATIC, launcherState.state)
      assert.is_false(wasLoadedIntoBuilding())
    end)

    -- WARN rows ride the info log: report routes only FAIL/ERROR to the error sink.
    it("should log a warning with the reason when no building is free to hide in", function()
      local unit = addLauncher("FU1", 10)
      buildings = {}
      local launcherState = { name = "FU1", operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("HA"),
        policy = { hideOnEnterHA = true },
      })

      assert.stub(warnStub).was_not.called()
      assert.is_false(wasLoadedIntoBuilding())
      local row = arrivalRow()
      assert.are.equal("WARN", row.tag)
      assert.are.equal("concealment_failed", row.fields.action)
      assert.are.equal("no_available_building", row.fields.reason)
    end)

    it("should leave a unit with no config descriptor alone on HA", function()
      local unit = addLauncher("FU-GONE", 10)
      addUnit("Building", { guid = "guid-bldg" })
      local launcherState = { name = "FU-GONE", operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { ["FU-GONE"] = launcherState } })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("HA"),
        policy = { hideOnEnterHA = true },
      })

      assert.is_nil(launcherState.state)
      assert.is_nil(wcsOf(unit))
      assert.is_false(wasLoadedIntoBuilding())
    end)

    ---A launcher and its transloader, both tracked by one system and both in game
    ---@param opts? {launcherAmmo?: integer, launcherAt?: table, transloaderAt?: table, launcherState?: integer}
    ---@return table launcher
    ---@return table transloader
    ---@return table launcherState
    ---@return table transloaderState
    ---@return table systemState
    local function buildPair(opts)
      opts = opts or {}
      local area = makeArea()
      local launcher = addLauncher("FU1", opts.launcherAmmo or 2, { at = opts.launcherAt or RL_AREA })
      local transloader = addUnit("RS1", { at = opts.transloaderAt or RL_AREA })
      local launcherState = {
        name = "FU1",
        state = opts.launcherState or POSTURE.REPOSITIONING,
        operationalArea = area,
      }
      local transloaderState = {
        name = "RS1",
        state = POSTURE.REPOSITIONING,
        weaponCountCurrent = 8,
        operationalArea = area,
      }
      local systemState = makeSystemState({
        launchers = { FU1 = launcherState },
        transloaders = { RS1 = transloaderState },
      })
      return launcher, transloader, launcherState, transloaderState, systemState
    end

    it("should start the reload clock and hold fire on RL when launcher has met transloader", function()
      local launcher, _, launcherState, _, systemState = buildPair()

      enterArea({ groundState = groundStateWith(systemState), unit = launcher, event = enterEvent("RL") })

      assert.are.equal(POSTURE.RELOAD, launcherState.state)
      assert.are.equal(NOW, launcherState.reloadStartTime)
      assert.are.equal(constants.WCS.HOLD, wcsOf(launcher))
      local row = arrivalRow()
      assert.are.equal("reload_started", row.fields.action)
      assert.are.equal(SYSTEM_KEY, row.fields.system)
      assert.are.equal(os.date(constants.UTC_DATE_FORMAT, NOW), row.fields.startedAt)
    end)

    it("should start the reload when the transloader arrives and meets the launcher", function()
      local _, transloader, launcherState, _, systemState = buildPair()

      enterArea({ groundState = groundStateWith(systemState), unit = transloader, event = enterEvent("RL") })

      assert.are.equal(POSTURE.RELOAD, launcherState.state)
      assert.are.equal(NOW, launcherState.reloadStartTime)
    end)

    it("should only set a unit static on RL when it has no complete pair", function()
      local transloader = addUnit("RS1", { at = RL_AREA })
      addUnit("Building", { guid = "guid-bldg" })
      local transloaderState = {
        name = "RS1",
        state = POSTURE.REPOSITIONING,
        reloadStartTime = 5,
        operationalArea = makeArea(),
      }
      local systemState = makeSystemState({ transloaders = { RS1 = transloaderState } })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = transloader,
        event = enterEvent("RL"),
        policy = { hideTransloaderOnRLNoMeeting = true },
      })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_nil(transloaderState.reloadStartTime)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(doctrineStub).was_not.called()
      assert.is_false(wasLoadedIntoBuilding())
      assert.is_nil(arrivalLog())
    end)

    it("should let a launcher pass through RL on its way to FP and still fire freely there", function()
      local launcher, _, launcherState, _, systemState = buildPair({ launcherAmmo = 10, transloaderAt = OTHER_AREA })
      local groundState = groundStateWith(systemState)

      enterArea({ groundState = groundState, unit = launcher, event = enterEvent("RL") })

      assert.are.equal(POSTURE.REPOSITIONING, launcherState.state)
      assert.is_nil(wcsOf(launcher))

      enterArea({ groundState = groundState, unit = launcher, event = enterEvent("FP") })

      assert.are.equal(POSTURE.STATIC, launcherState.state)
      assert.are.equal(constants.WCS.FREE, wcsOf(launcher))
    end)

    it("should not begin a reload on RL in auto mode when the arriving unit is not repositioning", function()
      local launcher, _, launcherState, _, systemState = buildPair({ launcherState = POSTURE.HIDE })

      enterArea({ groundState = groundStateWith(systemState), unit = launcher, event = enterEvent("RL") })

      assert.are_not.equal(POSTURE.RELOAD, launcherState.state)
      assert.is_nil(launcherState.reloadStartTime)
    end)

    it("should set a launcher static with weapons on hold on RL in manual mode when there is no reload", function()
      local launcher, _, launcherState, _, systemState = buildPair({ transloaderAt = OTHER_AREA })
      launcherState.reloadStartTime = NOW

      enterArea({
        groundState = groundStateWith(systemState),
        unit = launcher,
        event = enterEvent("RL"),
        policy = { isAuto = false },
      })

      assert.are.equal(POSTURE.STATIC, launcherState.state)
      assert.is_nil(launcherState.reloadStartTime)
      assert.are.equal(constants.WCS.HOLD, wcsOf(launcher))
      assert.stub(setUnitStub).was_not.called()
    end)

    it("should begin a reload on RL in manual mode even when the arriving unit is not repositioning", function()
      local launcher, _, launcherState, _, systemState = buildPair({ launcherState = POSTURE.HIDE })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = launcher,
        event = enterEvent("RL"),
        policy = { isAuto = false },
      })

      assert.are.equal(POSTURE.RELOAD, launcherState.state)
    end)

    it("should hide transloader on RL no-meeting when launcher ammo is sufficient", function()
      local _, transloader, _, transloaderState, systemState = buildPair({ launcherAmmo = 10 })
      addUnit("Building", { guid = "guid-bldg" })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = transloader,
        event = enterEvent("RL"),
        policy = { hideTransloaderOnRLNoMeeting = true },
      })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_true(wasLoadedIntoBuilding())
      local row = arrivalRow()
      assert.are.equal("transloader_concealed", row.fields.action)
      assert.are.equal("FU1", row.fields.pairedLauncher)
    end)

    it("should not hide transloader on RL no-meeting when the policy does not ask for it", function()
      local _, transloader, _, transloaderState, systemState = buildPair({ launcherAmmo = 10 })
      addUnit("Building", { guid = "guid-bldg" })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = transloader,
        event = enterEvent("RL"),
        policy = { hideTransloaderOnRLNoMeeting = false },
      })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_false(wasLoadedIntoBuilding())
    end)

    it("should not hide transloader on RL no-meeting when launcher ammo is low", function()
      local _, transloader, _, transloaderState, systemState = buildPair({ launcherAmmo = 2, launcherAt = OTHER_AREA })
      addUnit("Building", { guid = "guid-bldg" })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = transloader,
        event = enterEvent("RL"),
        policy = { hideTransloaderOnRLNoMeeting = true },
      })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_false(wasLoadedIntoBuilding())
      assert.is_nil(arrivalLog())
    end)

    it("should not hide on RL no-meeting when the arriving unit is the launcher", function()
      local launcher, _, _, transloaderState, systemState = buildPair({ launcherAmmo = 10 })
      addUnit("Building", { guid = "guid-bldg" })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = launcher,
        event = enterEvent("RL"),
        policy = { hideTransloaderOnRLNoMeeting = true },
      })

      assert.are.equal(POSTURE.REPOSITIONING, transloaderState.state)
      assert.is_false(wasLoadedIntoBuilding())
    end)

    ---An empty transloader and its canister stock, both in game
    ---@param opts? {carried?: integer, stockAt?: table|false}
    local function buildTransload(opts)
      opts = opts or {}
      local transloader = addUnit("RS1", { at = ATP_AREA })
      if opts.stockAt ~= false then
        addUnit("CS1", { at = opts.stockAt or ATP_AREA })
      end
      local transloaderState = {
        name = "RS1",
        state = POSTURE.REPOSITIONING,
        weaponCountCurrent = opts.carried or 0,
        operationalArea = makeArea(),
      }
      local systemState = makeSystemState({ transloaders = { RS1 = transloaderState } })
      return transloader, transloaderState, systemState
    end

    it("should start the transload clock on ATP when canister stock meeting is confirmed", function()
      local transloader, transloaderState, systemState = buildTransload()

      enterArea({ groundState = groundStateWith(systemState), unit = transloader, event = enterEvent("ATP") })

      assert.are.equal(POSTURE.RELOAD, transloaderState.state)
      assert.are.equal(NOW, transloaderState.reloadStartTime)
      assert.are.equal(constants.WCS.HOLD, wcsOf(transloader))
      local row = arrivalRow()
      assert.are.equal("transload_started", row.fields.action)
      assert.are.equal(os.date(constants.UTC_DATE_FORMAT, NOW), row.fields.startedAt)
    end)

    it("should only set the transloader static on ATP in auto mode when the canister stock is elsewhere", function()
      local transloader, transloaderState, systemState = buildTransload({ stockAt = OTHER_AREA })

      enterArea({ groundState = groundStateWith(systemState), unit = transloader, event = enterEvent("ATP") })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_nil(transloaderState.reloadStartTime)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(doctrineStub).was_not.called()
      assert.is_nil(arrivalLog())
    end)

    it("should set the transloader static with weapons on hold on ATP in manual mode when there is no transload", function()
      local transloader, transloaderState, systemState = buildTransload({ stockAt = OTHER_AREA })

      enterArea({
        groundState = groundStateWith(systemState),
        unit = transloader,
        event = enterEvent("ATP"),
        policy = { isAuto = false },
      })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.are.equal(constants.WCS.HOLD, wcsOf(transloader))
      assert.stub(setUnitStub).was_not.called()
    end)

    it("should stand still on ATP when the canister stock is not in the game", function()
      local transloader, transloaderState, systemState = buildTransload({ stockAt = false })

      enterArea({ groundState = groundStateWith(systemState), unit = transloader, event = enterEvent("ATP") })

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_nil(transloaderState.reloadStartTime)
    end)

    it("should not begin a transload on ATP when the transloader still carries missiles", function()
      local transloader, transloaderState, systemState = buildTransload({ carried = 3 })

      enterArea({ groundState = groundStateWith(systemState), unit = transloader, event = enterEvent("ATP") })

      assert.are_not.equal(POSTURE.RELOAD, transloaderState.state)
      assert.is_nil(transloaderState.reloadStartTime)
    end)

    it("should return early when event description has no position type token", function()
      local unit = addUnit("FU1")
      local contact = { actualunitid = unit.guid, DropContact = function() end }
      local launcherState = { name = "FU1", state = POSTURE.REPOSITIONING }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })
      local dropContactStub = stub(contact, "DropContact")

      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEventRaw("(China) Arrive in MASK - 1 - AreaA"),
        contacts = { contact },
      })

      assert.stub(dropContactStub).was_not.called()
      assert.are.equal(POSTURE.REPOSITIONING, launcherState.state)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(logStub).was_not.called()
    end)

    it("should ignore descriptions that do not follow the 'Arrive in <TYPE>' format", function()
      local unit = addUnit("FU1")
      local launcherState = { name = "FU1", state = POSTURE.REPOSITIONING }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      local bogus = {
        "(China) Leaving HA - 1 - AreaA",     -- wrong verb
        "(China) Arrive in MASK - 1 - AreaA", -- unknown token
        "Random text with RL inside",         -- free-form, no 'Arrive in'
        "Arrive in HAPPY - 1 - AreaA",        -- 'HA' is not a standalone token
      }

      for _, description in ipairs(bogus) do
        enterArea({
          groundState = groundStateWith(systemState),
          unit = unit,
          event = enterEventRaw(description),
        })
      end

      assert.are.equal(POSTURE.REPOSITIONING, launcherState.state)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(logStub).was_not.called()
    end)

    it("should match the real position type when areaName contains position-like substrings", function()
      local unit = addLauncher("FU1", 10)
      local launcherState = { name = "FU1", state = POSTURE.REPOSITIONING, operationalArea = makeArea() }
      local systemState = makeSystemState({ launchers = { FU1 = launcherState } })

      -- areaName "HALLWAY-RL-FP" contains HA/RL/FP substrings; pos type must still be FP
      enterArea({
        groundState = groundStateWith(systemState),
        unit = unit,
        event = enterEvent("FP", "HALLWAY-RL-FP"),
        policy = { hideOnEnterHA = true },
      })

      assert.are.equal(POSTURE.STATIC, launcherState.state)
      assert.are.equal(constants.WCS.FREE, wcsOf(unit))
    end)

    it("should skip processing when the missile system is disabled", function()
      local unit = addUnit("FU1")
      local launcherState = { name = "FU1", state = POSTURE.REPOSITIONING }
      local disabledState = makeSystemState({ enabled = false, launchers = { FU1 = launcherState } })

      enterArea({ groundState = groundStateWith(disabledState), unit = unit, event = enterEvent("FP") })

      assert.are.equal(POSTURE.REPOSITIONING, launcherState.state)
      assert.stub(setUnitStub).was_not.called()
    end)
  end)
end)
