---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- Only the CMO boundary (GameApi) and the logger are faked. Every missile-system module runs for real,
-- so the tests read results from the saved state, from the orders sent to CMO and from the log.
-- The two exceptions, PositionZones.update and PanelBattery.buildOperationalArea in deployFromControlPanel,
-- are stubbed because they draw map zones and read control-panel geometry.
local stub = require("luassert.stub")
local StubTracker = require("spec.support.stubTracker")
local MissileSystem = require("src.modules.missileSystem.init")
local Deployment = require("src.modules.missileSystem.deployment")
local PositionZones = require("src.modules.missileSystem.positionZones")
local GroundStateStore = require("src.modules.missileSystem.groundStateStore")
local PanelBattery = require("src.modules.missileSystem.panelBattery")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local LogRows = require("spec.support.logRows")

local POSTURE = constants.MISSILE_UNIT_POSTURE

describe("MissileSystem", function()
  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub
  ---@type luassert.spy
  local warnStub
  ---@type luassert.spy
  local setUnitStub
  ---@type luassert.spy
  local doctrineStub
  ---@type luassert.spy
  local unloadStub
  ---@type luassert.spy
  local cargoStub
  ---@type luassert.spy
  local addUnitStub

  ---CMO units by guid and by name, as GameApi.ScenEdit_GetUnit finds them
  local world
  ---Buildings the hide mask area holds; nil when the side cannot list units in an area
  local buildings
  local NOW = 1700000000

  local RL_AREA = { "RL-1", "RL-2", "RL-3", "RL-4" }

  local trackStub = StubTracker.stub

  before_each(function()
    world = {}
    buildings = {}
    logStub = trackStub(Logger, "log")
    errorStub = trackStub(Logger, "error")
    warnStub = trackStub(Logger, "warn")
  end)

  after_each(function()
    StubTracker.revertAll()
  end)

  ---Fake the CMO calls that unit orders, hiding and ammunition counts go through
  local function installWorld()
    setUnitStub = trackStub(GameApi, "ScenEdit_SetUnit")
    doctrineStub = trackStub(GameApi, "ScenEdit_SetDoctrine")
    unloadStub = trackStub(GameApi, "ScenEdit_UnloadCargo")
    cargoStub = trackStub(GameApi, "ScenEdit_UpdateUnitCargo")
    trackStub(GameApi, "ScenEdit_CurrentTime").returns(NOW)
    trackStub(GameApi, "ScenEdit_WeaponAllocation").returns({})
    trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(idOrName)
      return world[idOrName]
    end)
    trackStub(GameApi, "VP_GetSide").returns({
      unitsInArea = function() return buildings end,
    })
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

  ---A launcher unit holding `current` of 10 missiles of weapon 1
  ---@param name string
  ---@param current integer
  ---@param fields? table
  ---@return table
  local function addLauncher(name, current, fields)
    local unit = addUnit(name, fields)
    unit.mounts = { {
      mount_dbid = 1,
      mount_weapons = { { wpn_dbid = 1, wpn_current = current, wpn_maxcap = 10, wpn_default = 10 } },
    } }
    return unit
  end

  ---@param unit table
  ---@return integer|nil # Weapon control status last ordered for the unit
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
  ---@return table|nil # The last SetUnit order sent for the unit
  local function lastOrderOf(unit)
    for i = #setUnitStub.calls, 1, -1 do
      if setUnitStub.calls[i].vals[1].guid == unit.guid then
        return setUnitStub.calls[i].vals[1]
      end
    end
    return nil
  end

  ---@return boolean # Whether any unit was loaded into a building
  local function wasLoadedIntoBuilding()
    for _, call in ipairs(cargoStub.calls) do
      if call.vals[1].mode == "add_cargo" then
        return true
      end
    end
    return false
  end

  ---An operational area with one position of every kind; `lat` tells areas apart
  ---@param name string
  ---@param lat number
  ---@return table
  local function makeArea(name, lat)
    local function pos(offset)
      return { course = { { latitude = lat + offset, longitude = 121 } }, area = { name .. offset } }
    end
    return {
      name = name,
      HA = { pos(0.1) },
      FP = { pos(0.2) },
      RL = { { course = { { latitude = lat + 0.3, longitude = 121 } }, area = RL_AREA } },
      ATP = { pos(0.4) },
      mask = { area = { "MASK-" .. name } },
      uShapeVertices = { { latitude = lat, longitude = 121 } },
      warehousePoints = { { latitude = lat, longitude = 121 } },
    }
  end

  ---A missile system config with one battery
  ---@param key string Missile system type
  ---@param launcherName string
  ---@param area table
  ---@return table
  local function makeSystemConfig(key, launcherName, area)
    local transloaderName, stockName = launcherName .. "-RS", launcherName .. "-CS"
    return {
      name = key,
      reloadTime = 600,
      stowTime = 300,
      missileSystem = "HF-3",
      launchers = {
        [launcherName] = {
          name = launcherName, state = POSTURE.STATIC, dbid = 1, weaponDBID = 1, ammoThreshold = 40,
          transloader = transloaderName, operationalArea = area, msg = "radio " .. launcherName,
        },
      },
      transloaders = {
        [transloaderName] = {
          name = transloaderName, state = POSTURE.STATIC, launcher = launcherName, canisterStock = stockName,
          unitCount = 1, weaponCountDefault = 8, weaponCountCurrent = 8, operationalArea = area,
        },
      },
      canisterStocks = {
        [stockName] = { name = stockName, weaponCountDefault = 40, weaponCountCurrent = 40 },
      },
    }
  end

  ---China and Taiwan, each with an SRBM battery and an MRBM battery; China runs auto, Taiwan manual.
  ---Both sides have their ground state seeded; no battery state exists yet.
  ---@return table config, table saveData
  local function makeSides()
    local config = {
      red = { ground = {
        policy = { isAuto = true, hideOnEnterHA = true, hideTransloaderOnRLNoMeeting = true },
        missileSystemTypes = {
          srbm = makeSystemConfig("srbm", "FU-R", makeArea("OPAREA-R", 25)),
          mrbm = makeSystemConfig("mrbm", "FU-R2", makeArea("OPAREA-R2", 26)),
        },
      } },
      blue = { ground = {
        policy = { isAuto = false, hideOnEnterHA = false, hideTransloaderOnRLNoMeeting = false },
        missileSystemTypes = {
          srbm = makeSystemConfig("srbm", "FU-B", makeArea("OPAREA-B", 23)),
          mrbm = makeSystemConfig("mrbm", "FU-B2", makeArea("OPAREA-B2", 24)),
        },
      } },
    }
    local saveData = { red = { ground = { enabled = true } }, blue = { ground = { enabled = true } } }
    MissileSystem.ensureGroundState(config, saveData, constants.SIDES.RED)
    MissileSystem.ensureGroundState(config, saveData, constants.SIDES.BLUE)
    return config, saveData
  end

  ---Let deployment add units: nothing exists yet, every add succeeds
  local function spawnUnits()
    trackStub(GameUtils, "resolveUnitType").returns("Coy")
    addUnitStub = trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
      return { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
    end)
    trackStub(GameApi, "ScenEdit_ClearAllMagazines")
  end

  ---@param unitName string
  ---@return table|nil # The AddUnit options a unit was added with
  local function addedUnit(unitName)
    for _, call in ipairs(addUnitStub.calls) do
      if call.vals[1].unitname == unitName then
        return call.vals[1]
      end
    end
    return nil
  end

  describe("sendToFiringPoint", function()
    local FP_COURSE = { { latitude = 25.5, longitude = 121.5 } }

    before_each(installWorld)

    ---Send FU1 of a China SRBM battery whose state, game unit and config descriptors are given
    ---@param launcherState table|nil
    ---@param launcher table|nil Put into the world when given
    ---@param descriptorMap? table Config launchers; defaults to FU1 with a 40% threshold on weapon 1
    ---@return boolean inPosition
    ---@return boolean isMissing
    local function sendToFiringPoint(launcherState, launcher, descriptorMap)
      if launcher then
        world[launcher.name] = launcher
        world[launcher.guid] = launcher
      end
      local launchers = descriptorMap or { FU1 = { name = "FU1", ammoThreshold = 40, weaponDBID = 1 } }
      local config = { red = { ground = { missileSystemTypes = { srbm = { launchers = launchers } } } } }
      local groundState = { missileSystemTypes = { srbm = { launchers = { FU1 = launcherState } } } }
      return MissileSystem.sendToFiringPoint(
        config, groundState, constants.SIDES.RED, { missileSystemType = "SRBM", launcherName = "FU1" }
      )
    end

    ---A launcher state hiding in a building, with an FP to go to unless `withFp` is false
    local function hidingState(withFp)
      return {
        name = "FU1",
        state = POSTURE.HIDE,
        operationalArea = {
          name = "OPAREA-1",
          mask = { area = { "MASK-1" } },
          FP = withFp ~= false and { { course = FP_COURSE } } or nil,
        },
      }
    end

    ---A building that holds the launcher, found in the mask area
    local function buildingHolding(launcher)
      local building = addUnit("Building", { guid = "guid-bldg", cargo = { { cargo = { { guid = launcher.guid } } } } })
      buildings = { { guid = building.guid } }
      return building
    end

    it("should report a missing unit without moving anything when the unit is gone", function()
      local inPosition, isMissing = sendToFiringPoint(hidingState(), nil)

      assert.is_false(inPosition)
      assert.is_true(isMissing)
      assert.stub(setUnitStub).was_not.called()
    end)

    it("should report a missing unit when it has no runtime state", function()
      local inPosition, isMissing = sendToFiringPoint(nil, addLauncher("FU1", 10))

      assert.is_false(inPosition)
      assert.is_true(isMissing)
    end)

    it("should report a missing unit when it has no config descriptor", function()
      local inPosition, isMissing = sendToFiringPoint(hidingState(), addLauncher("FU1", 10), {})

      assert.is_false(inPosition)
      assert.is_true(isMissing)
      assert.stub(setUnitStub).was_not.called()
    end)

    it("should report a present unit as not missing", function()
      local _, isMissing = sendToFiringPoint({ name = "FU1", state = POSTURE.STATIC }, addLauncher("FU1", 10))

      assert.is_false(isMissing)
    end)

    it("should unload and move a hiding unit with enough ammo", function()
      local launcher = addLauncher("FU1", 10)
      local launcherState = hidingState()
      buildingHolding(launcher)

      local inPosition = sendToFiringPoint(launcherState, launcher)

      assert.is_false(inPosition)
      assert.stub(unloadStub).was.called_with("guid-bldg", { launcher.guid })
      local order = lastOrderOf(launcher)
      assert.are.same(FP_COURSE, order.course)
      assert.is_false(order.holdposition)
      assert.are.equal(POSTURE.REPOSITIONING, launcherState.state)
      assert.stub(errorStub).was_not.called()
    end)

    it("should report in position for a STATIC unit without moving it", function()
      local launcher = addLauncher("FU1", 10)
      buildingHolding(launcher)

      local inPosition = sendToFiringPoint({ name = "FU1", state = POSTURE.STATIC }, launcher)

      assert.is_true(inPosition)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(unloadStub).was_not.called()
    end)

    it("should keep a hiding unit with low ammo in place", function()
      local launcher = addLauncher("FU1", 2)
      local launcherState = hidingState()
      buildingHolding(launcher)

      local inPosition = sendToFiringPoint(launcherState, launcher)

      assert.is_false(inPosition)
      assert.are.equal(POSTURE.HIDE, launcherState.state)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(unloadStub).was_not.called()
    end)

    it("should log an error and keep a hiding unit HIDE when it has no firing point to go to", function()
      local launcher = addLauncher("FU1", 10)
      local launcherState = hidingState(false)
      buildingHolding(launcher)

      sendToFiringPoint(launcherState, launcher)

      assert.are.equal(POSTURE.HIDE, launcherState.state)
      assert.stub(errorStub).was.called(1)
      local message = errorStub.calls[1].vals[1]
      local row = LogRows.parse(message).rows[1]
      assert.are.equal("FAIL", row.tag)
      assert.are.equal("FU1", row.fields.unit)
      assert.are.equal("move_to_firing_point", row.fields.action)
      assert.are.equal("no_positions_available", row.fields.reason)
      assert.are.equal("OPAREA-1", row.fields.area)
    end)

    it("should warn when unloading from the hide area fails", function()
      local launcher = addLauncher("FU1", 10)
      local launcherState = hidingState()
      buildings = nil

      sendToFiringPoint(launcherState, launcher)

      assert.stub(warnStub).was.called(1)
      local message = warnStub.calls[1].vals[1]
      local row = LogRows.parse(message).rows[1]
      assert.are.equal("WARN", row.tag)
      assert.are.equal("FU1", row.fields.unit)
      assert.are.equal("unload_from_hide_area", row.fields.action)
      assert.are.equal("no_buildings_in_mask", row.fields.reason)
      assert.are.same(FP_COURSE, lastOrderOf(launcher).course)
      assert.are.equal(POSTURE.REPOSITIONING, launcherState.state)
    end)
  end)

  describe("evaluateReadiness", function()
    local STATE = constants.MISSILE_UNIT_POSTURE

    ---@param launcherState table|nil
    ---@return SBJ__GroundState
    local function buildGroundState(launcherState)
      return { missileSystemTypes = { srbm = { launchers = { FU1 = launcherState } } } }
    end

    ---China config whose SRBM FU1 is low on ammo at or below 40% of weapon 1
    local function buildConfig()
      return { red = { ground = { missileSystemTypes = {
        srbm = { launchers = { FU1 = { name = "FU1", ammoThreshold = 40, weaponDBID = 1 } } },
      } } } }
    end

    local function evaluateReadiness(groundState, missileSystemType, getUnit, config)
      return MissileSystem.evaluateReadiness(config or buildConfig(), groundState, constants.SIDES.RED, {
        missileSystemType = missileSystemType,
        launcherName = "FU1",
        getUnit = getUnit,
      })
    end

    ---@param current integer
    ---@param max integer
    ---@return table
    local function buildUnit(current, max)
      return {
        name = "FU1",
        guid = "guid-FU1",
        mounts = { { mount_dbid = 10, mount_weapons = { { wpn_dbid = 1, wpn_default = max, wpn_current = current, wpn_maxcap = max } } } }
      }
    end

    ---@param unit table|nil
    ---@return table getUnit spy
    local function trackGetUnit(unit)
      trackStub(GameApi, "ScenEdit_WeaponAllocation").returns(nil)
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      return spy.new(function() return unit end)
    end

    it("should report context_not_found without looking up the unit when it has no state", function()
      local getUnit = trackGetUnit(buildUnit(6, 6))

      local readiness = evaluateReadiness(buildGroundState(nil), "SRBM", getUnit)

      assert.are.equal("context_not_found", readiness)
      assert.spy(getUnit).was_not.called()
    end)

    it("should report context_not_found for a missile system the side does not field", function()
      local getUnit = trackGetUnit(buildUnit(6, 6))
      local groundState = buildGroundState({ name = "FU1", state = STATE.HIDE })

      local readiness = evaluateReadiness(groundState, "GLCM", getUnit)

      assert.are.equal("context_not_found", readiness)
    end)

    it("should report context_not_found without looking up the unit when it has no config descriptor", function()
      local getUnit = trackGetUnit(buildUnit(6, 6))
      local config = buildConfig()
      config.red.ground.missileSystemTypes.srbm.launchers.FU1 = nil

      local readiness = evaluateReadiness(buildGroundState({ name = "FU1", state = STATE.HIDE }), "SRBM", getUnit, config)

      assert.are.equal("context_not_found", readiness)
      assert.spy(getUnit).was_not.called()
    end)

    it("should report unit_not_found when the tracked unit is gone from the game", function()
      local getUnit = trackGetUnit(nil)
      local groundState = buildGroundState({ name = "FU1", state = STATE.HIDE })

      local readiness = evaluateReadiness(groundState, "SRBM", getUnit)

      assert.are.equal("unit_not_found", readiness)
      assert.spy(getUnit).was.called_with("FU1")
    end)

    it("should report bad_state for a unit that is not hiding", function()
      local getUnit = trackGetUnit(buildUnit(6, 6))
      local groundState = buildGroundState({ name = "FU1", state = STATE.STATIC })

      local readiness = evaluateReadiness(groundState, "SRBM", getUnit)

      assert.are.equal("bad_state", readiness)
    end)

    it("should report low_ammo for a hiding unit at or below its ammo threshold", function()
      local getUnit = trackGetUnit(buildUnit(2, 6))
      local groundState = buildGroundState({ name = "FU1", state = STATE.HIDE })

      local readiness = evaluateReadiness(groundState, "SRBM", getUnit)

      assert.are.equal("low_ammo", readiness)
    end)

    it("should report available for a hiding unit above its ammo threshold", function()
      local getUnit = trackGetUnit(buildUnit(3, 6))
      local groundState = buildGroundState({ name = "FU1", state = STATE.HIDE })

      local readiness = evaluateReadiness(groundState, "SRBM", getUnit)

      assert.are.equal("available", readiness)
    end)
  end)

  describe("processSide", function()
    before_each(installWorld)

    ---Put the launcher of every battery of a side into the world, holding `current` of 10 missiles
    ---@param names string[]
    ---@param current integer
    local function stockLaunchers(names, current)
      for _, name in ipairs(names) do
        addLauncher(name, current)
      end
    end

    it("should start the stow countdown of a low-ammo launcher and log it, in the side's auto mode", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      stockLaunchers({ "FU-R" }, 2)

      MissileSystem.processSide(config, saveData, constants.SIDES.RED)

      assert.are.equal(NOW, saveData.red.ground.missileSystemTypes.srbm.launchers["FU-R"].stowStartTime)
      assert.stub(logStub).was.called(1)
      assert.are.equal(constants.TAGS.MISSILE_SYSTEM, logStub.calls[1].vals[1])
      local message = logStub.calls[1].vals[2]
      local row = LogRows.parse(message).rows[1]
      assert.are.equal("stow_countdown_started", row.fields.action)
      assert.are.equal("FU-R", row.fields.unit)
      assert.are.equal("srbm", row.fields.system)
      assert.are.equal("auto", LogRows.header(message).mode)
    end)

    it("should leave a low-ammo launcher alone on a side that runs manually", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)
      stockLaunchers({ "FU-B" }, 2)

      MissileSystem.processSide(config, saveData, constants.SIDES.BLUE)

      assert.is_nil(saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-B"].stowStartTime)
      assert.stub(logStub).was_not.called()
    end)

    it("should judge each side's launcher against that side's own ammo threshold", function()
      local config, saveData = makeSides()
      config.blue.ground.policy.isAuto = true
      config.red.ground.missileSystemTypes.srbm.launchers["FU-R"].ammoThreshold = 40
      config.blue.ground.missileSystemTypes.srbm.launchers["FU-B"].ammoThreshold = 60
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)
      stockLaunchers({ "FU-R", "FU-B" }, 5)

      MissileSystem.processSide(config, saveData, constants.SIDES.RED)
      MissileSystem.processSide(config, saveData, constants.SIDES.BLUE)

      assert.is_nil(saveData.red.ground.missileSystemTypes.srbm.launchers["FU-R"].stowStartTime)
      assert.are.equal(NOW, saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-B"].stowStartTime)
    end)

    it("should aggregate per-system results into a single tagged log entry", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      stockLaunchers({ "FU-R", "FU-R2" }, 2)

      MissileSystem.processSide(config, saveData, constants.SIDES.RED)

      assert.stub(logStub).was.called(1)
      assert.are.equal(constants.TAGS.MISSILE_SYSTEM, logStub.calls[1].vals[1])
      local message = logStub.calls[1].vals[2]
      assert.are.equal("2", LogRows.header(message).total)
      assert.are.equal("srbm", LogRows.find(message, { unit = "FU-R" }).fields.system)
      assert.are.equal("mrbm", LogRows.find(message, { unit = "FU-R2" }).fields.system)
    end)

    it("should skip a disabled system and not log when nothing happened", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      saveData.red.ground.missileSystemTypes.srbm.enabled = false
      stockLaunchers({ "FU-R" }, 2)

      MissileSystem.processSide(config, saveData, constants.SIDES.RED)

      assert.is_nil(saveData.red.ground.missileSystemTypes.srbm.launchers["FU-R"].stowStartTime)
      assert.stub(logStub).was_not.called()
    end)

    it("should log reload cycle failures through Logger.error", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      local transloaderState = saveData.red.ground.missileSystemTypes.srbm.transloaders["FU-R-RS"]
      transloaderState.weaponCountCurrent = 0
      transloaderState.operationalArea.ATP = {}
      addUnit("FU-R-RS", { at = transloaderState.operationalArea.RL[1].area })

      MissileSystem.processSide(config, saveData, constants.SIDES.RED)

      assert.stub(logStub).was_not.called()
      assert.stub(errorStub).was.called(1)
      local message = errorStub.calls[1].vals[1]
      assert.are.equal("FAIL", LogRows.find(message, { reason = "no_positions_available" }).tag)
    end)

    it("should report the run mode in the log", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)
      saveData.blue.ground.missileSystemTypes.srbm.launchers.Ghost = { name = "Ghost" }

      MissileSystem.processSide(config, saveData, constants.SIDES.BLUE)

      local message = logStub.calls[1].vals[2]
      assert.is_not_nil(LogRows.find(message, { reason = "descriptor_not_found" }))
      assert.are.equal("manual", LogRows.header(message).mode)
    end)
  end)

  describe("ensureGroundState", function()
    it("should seed the side's slice from the side's ground config", function()
      local config = makeSides()
      local saveData = { red = { ground = {} }, blue = { ground = {} } }

      MissileSystem.ensureGroundState(config, saveData, constants.SIDES.BLUE)

      local systemState = saveData.blue.ground.missileSystemTypes.srbm
      assert.are.equal("srbm", systemState.name)
      assert.is_true(systemState.enabled)
      assert.are.same({}, systemState.launchers)
      assert.is_not_nil(saveData.blue.ground.missileSystemTypes.mrbm)
      assert.is_nil(saveData.red.ground.missileSystemTypes)
    end)
  end)

  describe("initSide", function()
    it("should set battery states from the side's ground config when the side is enabled", function()
      local config, saveData = makeSides()

      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)

      local systemState = saveData.blue.ground.missileSystemTypes.srbm
      assert.are.equal(POSTURE.STATIC, systemState.launchers["FU-B"].state)
      assert.are.equal("OPAREA-B", systemState.launchers["FU-B"].operationalArea.name)
      assert.are.equal(8, systemState.transloaders["FU-B-RS"].weaponCountCurrent)
      assert.are.equal(40, systemState.canisterStocks["FU-B-CS"].weaponCountCurrent)
      assert.is_nil(systemState.launchers["FU-R"])
      assert.is_nil(next(saveData.red.ground.missileSystemTypes.srbm.launchers))
    end)

    it("should skip a side whose ground forces are disabled", function()
      local config, saveData = makeSides()
      saveData.red.ground.enabled = false

      MissileSystem.initSide(config, saveData, constants.SIDES.RED)

      assert.is_nil(next(saveData.red.ground.missileSystemTypes.srbm.launchers))
    end)
  end)

  describe("deploySide", function()
    before_each(function()
      installWorld()
      spawnUnits()
    end)

    it("should deploy every battery and set its state from the side's ground config", function()
      local config, saveData = makeSides()

      MissileSystem.deploySide(config, saveData, constants.SIDES.BLUE)

      for _, name in ipairs({ "FU-B", "FU-B2", "FU-B-RS", "FU-B-CS" }) do
        assert.are.equal(constants.SIDES.BLUE, addedUnit(name).side)
      end
      assert.is_nil(addedUnit("FU-R"))
      local systemState = saveData.blue.ground.missileSystemTypes.srbm
      assert.are.equal("OPAREA-B", systemState.launchers["FU-B"].operationalArea.name)
      assert.are.equal(POSTURE.STATIC, systemState.launchers["FU-B"].state)
      assert.is_nil(next(saveData.red.ground.missileSystemTypes.srbm.launchers))
    end)

    -- A battery the control panel moved is added back where the player put it,
    -- because the zones of its config area were deleted by that move
    it("should place a moved battery at its saved area", function()
      local config, saveData = makeSides()
      local savedArea = makeArea("#MOVED", 40)
      saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-B"] = { name = "FU-B", operationalArea = savedArea }

      MissileSystem.deploySide(config, saveData, constants.SIDES.BLUE)

      assert.are.equal(40.1, addedUnit("FU-B").latitude)
      assert.are.equal("#MOVED", saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-B"].operationalArea.name)
    end)

    it("should place a battery without a saved area at its config area", function()
      local config, saveData = makeSides()

      MissileSystem.deploySide(config, saveData, constants.SIDES.BLUE)

      assert.are.equal(23.1, addedUnit("FU-B").latitude)
    end)
  end)

  describe("buildPanelBatteries", function()
    before_each(function()
      installWorld()
      trackStub(GameApi, "ScenEdit_QueryDB").returns(nil)
      trackStub(GameApi, "ScenEdit_GetReferencePoints").returns(nil)
    end)

    it("should list only the side's own batteries", function()
      local config, saveData = makeSides()

      local batteries = MissileSystem.buildPanelBatteries(config, saveData, constants.SIDES.BLUE)

      local names = {}
      for _, battery in ipairs(batteries) do
        table.insert(names, battery.name)
      end
      table.sort(names)
      assert.are.same({ "FU-B", "FU-B2" }, names)
    end)

    it("should show how long a reloading launcher has been reloading at the current time", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)
      local launcherState = saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-B"]
      launcherState.state = POSTURE.RELOAD
      launcherState.reloadStartTime = NOW - 120

      local batteries = MissileSystem.buildPanelBatteries(config, saveData, constants.SIDES.BLUE)

      for _, battery in ipairs(batteries) do
        if battery.name == "FU-B" then
          assert.are.equal(2, battery.status.launcherReloadMinutes)
        end
      end
    end)
  end)

  describe("processArrival", function()
    before_each(installWorld)

    it("should run a China unit against the China slice, contacts and policy", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      local unit = addLauncher("FU-R", 10)
      addUnit("Building", { guid = "guid-bldg" })
      buildings = { { guid = "guid-bldg" } }
      local contact = { actualunitid = unit.guid, DropContact = function() end }
      local dropContactStub = trackStub(contact, "DropContact")
      local getContactsStub = trackStub(GameApi, "ScenEdit_GetContacts").returns({ contact })
      local event = { triggers = { { UnitEntersArea = { Description = "(China) Arrive in HA - 1 - AreaA" } } } }

      MissileSystem.processArrival(config, saveData, unit, event)

      assert.stub(getContactsStub).was.called_with(constants.SIDES.RED)
      assert.stub(dropContactStub).was.called(1)
      assert.are.equal(POSTURE.HIDE, saveData.red.ground.missileSystemTypes.srbm.launchers["FU-R"].state)
      assert.is_true(wasLoadedIntoBuilding())
      assert.is_true(lastOrderOf(unit).holdposition)
    end)

    it("should use the Taiwan slice and manual policy for a Taiwan unit", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)
      local unit = addUnit("FU-B-RS", { side = constants.SIDES.BLUE })
      local transloaderState = saveData.blue.ground.missileSystemTypes.srbm.transloaders["FU-B-RS"]
      transloaderState.state = POSTURE.REPOSITIONING
      trackStub(GameApi, "ScenEdit_GetContacts").returns(nil)
      local event = { triggers = { { UnitEntersArea = { Description = "(Taiwan) Arrive in ATP - 1 - AreaA" } } } }

      MissileSystem.processArrival(config, saveData, unit, event)

      assert.are.equal(POSTURE.STATIC, transloaderState.state)
      assert.is_false(lastOrderOf(unit).holdposition)
    end)

    it("should not hide a Taiwan launcher on HA because Taiwan's policy does not ask for it", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.BLUE)
      local unit = addLauncher("FU-B", 10, { side = constants.SIDES.BLUE })
      addUnit("Building", { guid = "guid-bldg" })
      buildings = { { guid = "guid-bldg" } }
      trackStub(GameApi, "ScenEdit_GetContacts").returns(nil)
      local event = { triggers = { { UnitEntersArea = { Description = "(Taiwan) Arrive in HA - 1 - AreaA" } } } }

      MissileSystem.processArrival(config, saveData, unit, event)

      assert.are.equal(POSTURE.STATIC, saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-B"].state)
      assert.is_false(wasLoadedIntoBuilding())
    end)
  end)

  describe("completeFireTask / abortFireTask", function()
    local STATE = constants.MISSILE_UNIT_POSTURE

    local function makeGroundState()
      return {
        missileSystemTypes = {
          srbm = {
            launchers = {
              ["FU-Static"] = { name = "FU-Static", state = STATE.STATIC },
              ["FU-Hide"] = { name = "FU-Hide", state = STATE.HIDE },
              ["FU-Stowing"] = { name = "FU-Stowing", state = STATE.STATIC, stowStartTime = 500 },
            }
          },
          sam = {
            launchers = {
              ["SAM-1"] = { name = "SAM-1", state = STATE.STATIC },
            }
          }
        }
      }
    end

    before_each(function()
      trackStub(GameApi, "ScenEdit_CurrentTime").returns(9000)
    end)

    it("should stamp stowStartTime on every listed unit regardless of state", function()
      local groundState = makeGroundState()
      local launcherNames = { "FU-Static", "FU-Hide" }

      MissileSystem.completeFireTask(groundState, "SRBM", launcherNames)

      assert.are.equal(9000, groundState.missileSystemTypes.srbm.launchers["FU-Static"].stowStartTime)
      assert.are.equal(9000, groundState.missileSystemTypes.srbm.launchers["FU-Hide"].stowStartTime)
    end)

    it("should keep an existing stowStartTime", function()
      local groundState = makeGroundState()
      local launcherNames = { "FU-Stowing" }

      MissileSystem.completeFireTask(groundState, "srbm", launcherNames)

      assert.are.equal(500, groundState.missileSystemTypes.srbm.launchers["FU-Stowing"].stowStartTime)
    end)

    it("should skip non-deployed units when the task is aborted", function()
      local groundState = makeGroundState()
      local launcherNames = { "FU-Static", "FU-Hide" }

      MissileSystem.abortFireTask(groundState, "SRBM", launcherNames)

      assert.are.equal(9000, groundState.missileSystemTypes.srbm.launchers["FU-Static"].stowStartTime)
      assert.is_nil(groundState.missileSystemTypes.srbm.launchers["FU-Hide"].stowStartTime)
    end)

    it("should not stamp SAM launchers", function()
      local groundState = makeGroundState()
      local launcherNames = { "SAM-1" }

      MissileSystem.completeFireTask(groundState, "SAM", launcherNames)
      MissileSystem.abortFireTask(groundState, "SAM", launcherNames)

      assert.is_nil(groundState.missileSystemTypes.sam.launchers["SAM-1"].stowStartTime)
    end)

    it("should ignore missing contexts and nil inputs", function()
      local groundState = makeGroundState()
      local ghostUnits = { { name = "Ghost" } }
      local staticUnits = { { name = "FU-Static" } }

      assert.has_no.Error(function()
        MissileSystem.completeFireTask(groundState, "SRBM", ghostUnits)
        MissileSystem.completeFireTask(groundState, "GLCM", staticUnits)
        MissileSystem.completeFireTask(groundState, nil, staticUnits)
        MissileSystem.completeFireTask(groundState, "SRBM", nil)
      end)
      assert.is_nil(groundState.missileSystemTypes.srbm.launchers["FU-Static"].stowStartTime)
    end)
  end)

  describe("processSupplyAssetDestruction", function()
    it("should zero the canister stock of whichever system on the unit's side owns it and log the delta", function()
      local srbmState = {
        name = "srbm",
        transloaders = {},
        canisterStocks = {
          ["Canister Stock Alpha"] = { name = "Canister Stock Alpha", weaponCountCurrent = 100 }
        }
      }
      local saveData = {
        red = { ground = { missileSystemTypes = { srbm = { name = "srbm", transloaders = {}, canisterStocks = {} } } } },
        blue = {
          ground = {
            missileSystemTypes = {
              mlrs = { name = "mlrs", transloaders = {}, canisterStocks = {} },
              srbm = srbmState,
            },
          },
        },
      }
      local unit = { name = "Canister Stock Alpha", side = constants.SIDES.BLUE }
      local config = { blue = { ground = { missileSystemTypes = { mlrs = { transloaders = {} }, srbm = { transloaders = {} } } } } }

      local processed = MissileSystem.processSupplyAssetDestruction(config, saveData, unit)

      assert.is_true(processed)
      assert.are.equal(0, srbmState.canisterStocks["Canister Stock Alpha"].weaponCountCurrent)
      assert.stub(logStub).was.called(1)

      local tag = logStub.calls[1].vals[1]
      local message = logStub.calls[1].vals[2]
      assert.are.equal(constants.TAGS.MISSILE_SYSTEM, tag)
      local row = LogRows.parse(message).rows[1]
      assert.are.equal("srbm", row.fields.system)
      assert.are.equal("canister_stock", row.fields.role)
      assert.are.equal("-100", row.fields.delta)
    end)

    it("should return false and stay silent for an untracked unit", function()
      local saveData = { red = { ground = { missileSystemTypes = { srbm = { name = "srbm", transloaders = {}, canisterStocks = {} } } } } }
      local unit = { name = "Random Truck", side = constants.SIDES.RED }
      local config = { red = { ground = { missileSystemTypes = { srbm = { transloaders = {} } } } } }

      local processed = MissileSystem.processSupplyAssetDestruction(config, saveData, unit)

      assert.is_false(processed)
      assert.stub(logStub).was_not.called()
    end)
  end)

  describe("getAmmoInventory", function()
    before_each(installWorld)

    it("should report inventory for the requested system", function()
      local config, saveData = makeSides()
      MissileSystem.initSide(config, saveData, constants.SIDES.RED)
      local systemState = saveData.red.ground.missileSystemTypes.srbm
      systemState.transloaders["FU-R-RS"].weaponCountCurrent = 4
      systemState.canisterStocks["FU-R-CS"].weaponCountCurrent = 20
      addLauncher("FU-R", 3)

      local report = MissileSystem.getAmmoInventory(
        config, saveData.red.ground, constants.SIDES.RED, "srbm"
      )

      assert.are.same({ current = 3, max = 10, percentage = 30 }, report.launcher)
      assert.are.same({ current = 4, max = 8, percentage = 50 }, report.transloader)
      assert.are.same({ current = 20, max = 40, percentage = 50 }, report.canisterStock)
      assert.are.same({ current = 27, max = 58, percentage = 47 }, report.total)
    end)

    it("should return nil when the system is absent", function()
      local groundState = { missileSystemTypes = {} }
      local config = { red = { ground = { missileSystemTypes = {} } } }
      assert.is_nil(MissileSystem.getAmmoInventory(config, groundState, constants.SIDES.RED, "srbm"))
    end)
  end)

  describe("buildSigintEmitters", function()
    it("should list each tracked launcher with its config message and saved area", function()
      local srbmArea, glcmArea = { name = "#SRBM" }, { name = "#GLCM" }
      local config = { blue = { ground = { missileSystemTypes = {
        srbm = { launchers = { FU1 = { name = "FU1", msg = "SRBM radio" } } },
        glcm = { launchers = { FU2 = { name = "FU2", msg = "GLCM radio" } } },
      } } } }
      local saveData = { blue = { ground = { missileSystemTypes = {
        srbm = { launchers = { FU1 = { name = "FU1", msg = "old copy", operationalArea = srbmArea } } },
        glcm = { launchers = { FU2 = { name = "FU2", operationalArea = glcmArea } } },
      } } } }

      local emitters = MissileSystem.buildSigintEmitters(config, saveData, constants.SIDES.BLUE, { "glcm", "srbm" })

      assert.are.same({
        { name = "FU2", msg = "GLCM radio", operationalArea = glcmArea },
        { name = "FU1", msg = "SRBM radio", operationalArea = srbmArea },
      }, emitters)
    end)

    it("should leave out a launcher with no config descriptor", function()
      local config = { blue = { ground = { missileSystemTypes = { srbm = { launchers = {} } } } } }
      local saveData = { blue = { ground = { missileSystemTypes = {
        srbm = { launchers = { FU1 = { name = "FU1", operationalArea = {} } } },
      } } } }

      assert.are.same({}, MissileSystem.buildSigintEmitters(config, saveData, constants.SIDES.BLUE, { "srbm" }))
    end)
  end)

  describe("deployFromControlPanel", function()
    ---Let deployment run against an empty map: no old units, every add succeeds
    local function stubUnitSpawning()
      trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)
      trackStub(GameUtils, "resolveUnitType").returns("Coy")
      addUnitStub = trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        return { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
      end)
      trackStub(GameApi, "ScenEdit_ClearAllMagazines")
    end

    ---One battery whose config area is OPAREA-CONFIG, already moved to OPAREA-SAVED in saved state
    local function makeMovedBattery()
      local configArea = { name = "OPAREA-CONFIG", HA = { { course = { { latitude = 1, longitude = 1 } } } },
        RL = { { course = { { latitude = 2, longitude = 2 } } } }, ATP = { { course = { { latitude = 3, longitude = 3 } } } } }
      local config = {
        blue = { ground = { missileSystemTypes = { srbm = {
          launchers = { ["FU-A"] = { name = "FU-A", dbid = 1, weaponDBID = 2, transloader = "RU-A", operationalArea = configArea } },
          transloaders = { ["RU-A"] = { name = "RU-A", unitCount = 1, canisterStock = "AMMO-A", launcher = "FU-A",
            operationalArea = configArea } },
          canisterStocks = { ["AMMO-A"] = { name = "AMMO-A" } }
        } } } }
      }
      local saveData = { blue = { ground = {} } }
      local configMap = config.blue.ground.missileSystemTypes
      GroundStateStore.ensureGroundState(configMap, saveData.blue.ground)
      local systemState = saveData.blue.ground.missileSystemTypes.srbm
      systemState.launchers["FU-A"] = { name = "FU-A", operationalArea = { name = "OPAREA-SAVED" } }
      systemState.transloaders["RU-A"] = { name = "RU-A", operationalArea = { name = "OPAREA-SAVED" } }
      systemState.canisterStocks["AMMO-A"] = { name = "AMMO-A" }
      return config, saveData
    end

    it("should remove the zones of the battery's saved area, not its config area", function()
      local config, saveData = makeMovedBattery()
      local newArea = { name = "OPAREA-NEW", HA = { { course = { { latitude = 4, longitude = 4 } } } },
        RL = { { course = { { latitude = 5, longitude = 5 } } } }, ATP = { { course = { { latitude = 6, longitude = 6 } } } } }
      trackStub(PanelBattery, "buildOperationalArea").returns(newArea)
      local triggersStub = trackStub(PositionZones, "update")
      stubUnitSpawning()

      MissileSystem.deployFromControlPanel(config, saveData, constants.SIDES.BLUE,
        { { missileSystemType = "srbm", name = "FU-A", placement = {} } })

      local newAreas, removedAreas = triggersStub.calls[1].vals[2], triggersStub.calls[1].vals[3]
      assert.are.same({ "OPAREA-NEW" }, { newAreas[1].name })
      assert.are.same({ "OPAREA-SAVED" }, { removedAreas[1].name })
    end)

    it("should leave the side's config unchanged", function()
      local config, saveData = makeMovedBattery()
      local srbmConfig = config.blue.ground.missileSystemTypes.srbm
      local launcherDescriptor = srbmConfig.launchers["FU-A"]
      local transloaderDescriptor = srbmConfig.transloaders["RU-A"]
      local canisterStockDescriptor = srbmConfig.canisterStocks["AMMO-A"]
      local configArea = launcherDescriptor.operationalArea
      trackStub(PanelBattery, "buildOperationalArea").returns({ name = "OPAREA-NEW" })
      trackStub(PositionZones, "update")
      stubUnitSpawning()

      MissileSystem.deployFromControlPanel(config, saveData, constants.SIDES.BLUE,
        { { missileSystemType = "srbm", name = "FU-A", placement = {} } })

      assert.are.equal(launcherDescriptor, srbmConfig.launchers["FU-A"])
      assert.are.equal(transloaderDescriptor, srbmConfig.transloaders["RU-A"])
      assert.are.equal(canisterStockDescriptor, srbmConfig.canisterStocks["AMMO-A"])
      assert.are.equal(configArea, launcherDescriptor.operationalArea)
      assert.are.equal("OPAREA-CONFIG", configArea.name)
      assert.are.equal("OPAREA-NEW", saveData.blue.ground.missileSystemTypes.srbm.launchers["FU-A"].operationalArea.name)
    end)

    it("should reset only the redeployed battery and keep the other batteries' state", function()
      local function makeBattery(suffix)
        return { name = "FU-" .. suffix, state = constants.MISSILE_UNIT_POSTURE.HIDE, transloader = "RU-" .. suffix,
            operationalArea = { name = "OPAREA-" .. suffix } },
          { name = "RU-" .. suffix, weaponCountCurrent = 8, unitCount = 1, canisterStock = "AMMO-" .. suffix,
            operationalArea = { name = "OPAREA-" .. suffix } },
          { name = "AMMO-" .. suffix, weaponCountCurrent = 40 }
      end
      local launcherA, transloaderA, ammoA = makeBattery("A")
      local launcherB, transloaderB, ammoB = makeBattery("B")
      local config = {
        blue = { ground = { missileSystemTypes = { srbm = {
          launchers = { ["FU-A"] = launcherA, ["FU-B"] = launcherB },
          transloaders = { ["RU-A"] = transloaderA, ["RU-B"] = transloaderB },
          canisterStocks = { ["AMMO-A"] = ammoA, ["AMMO-B"] = ammoB }
        } } } }
      }
      local saveData = { blue = { ground = {} } }
      local configMap = config.blue.ground.missileSystemTypes
      GroundStateStore.ensureGroundState(configMap, saveData.blue.ground)
      GroundStateStore.resetBatteryStates(saveData.blue.ground, Deployment.resolveBatteries(configMap))

      local systemState = saveData.blue.ground.missileSystemTypes.srbm
      systemState.launchers["FU-A"].weaponCountCurrent = 1
      systemState.launchers["FU-B"].state = constants.MISSILE_UNIT_POSTURE.RELOAD
      systemState.launchers["FU-B"].reloadStartTime = 123
      systemState.transloaders["RU-B"].weaponCountCurrent = 2
      systemState.canisterStocks["AMMO-B"].weaponCountCurrent = 5

      local newArea = makeArea("#NEW", 50)
      trackStub(PanelBattery, "buildOperationalArea").returns(newArea)
      trackStub(PositionZones, "update")
      stubUnitSpawning()
      local redeployments = {
        { missileSystemType = "srbm", name = "FU-A", placement = {} },
        { missileSystemType = "srbm", name = "Ghost", placement = {} },
      }

      MissileSystem.deployFromControlPanel(config, saveData, constants.SIDES.BLUE, redeployments)

      assert.is_not_nil(addedUnit("FU-A"))
      assert.is_nil(addedUnit("FU-B"))
      assert.is_nil(addedUnit("Ghost"))
      assert.are.same(newArea, systemState.launchers["FU-A"].operationalArea)
      assert.is_nil(systemState.launchers["FU-A"].weaponCountCurrent)
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.RELOAD, systemState.launchers["FU-B"].state)
      assert.are.equal(123, systemState.launchers["FU-B"].reloadStartTime)
      assert.are.equal(2, systemState.transloaders["RU-B"].weaponCountCurrent)
      assert.are.equal(5, systemState.canisterStocks["AMMO-B"].weaponCountCurrent)
    end)
  end)
end)
