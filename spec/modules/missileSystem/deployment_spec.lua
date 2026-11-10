---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
local stub = require("luassert.stub")
local StubTracker = require("spec.support.stubTracker")
local Deployment = require("src.modules.missileSystem.deployment")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local LogRows = require("spec.support.logRows")

describe("MissileSystem Deployment", function()
  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub

  local trackStub = StubTracker.stub

  ---One shared operational area holding every position a battery spawns at
  local function buildArea(name)
    return {
      name = name,
      HA = { { course = { { latitude = 1, longitude = 1 } } } },
      FP = { { course = { { latitude = 2, longitude = 2 } } } },
      RL = { { course = { { latitude = 3, longitude = 3 } } } },
      ATP = { { course = { { latitude = 4, longitude = 4 } } } }
    }
  end

  ---One system with one battery per suffix, linked launcher -> transloader -> canister stock
  ---@param suffixes string[]
  ---@param unitCount? integer
  local function buildSystemConfig(suffixes, unitCount)
    local systemConfig = { launchers = {}, transloaders = {}, canisterStocks = {} }
    for _, suffix in ipairs(suffixes) do
      local area = buildArea("OPAREA-" .. suffix)
      local launcherName = suffix .. " Bn, 1st Bde"
      systemConfig.launchers[launcherName] = { name = launcherName, dbid = 1234, weaponDBID = 5678,
        transloader = "Ammo Sec, " .. launcherName, operationalArea = area }
      systemConfig.transloaders["Ammo Sec, " .. launcherName] = { name = "Ammo Sec, " .. launcherName,
        unitCount = unitCount or 1, canisterStock = "Ammo Revetment, " .. launcherName, launcher = launcherName,
        operationalArea = area }
      systemConfig.canisterStocks["Ammo Revetment, " .. launcherName] = { name = "Ammo Revetment, " .. launcherName }
    end
    return systemConfig
  end

  ---Build every configured battery in the game
  local function deployAll(missileSystemConfigMap, sideName)
    Deployment.deployBatteries(sideName, Deployment.resolveBatteries(missileSystemConfigMap))
  end

  ---Every add succeeds; returns the AddUnit options by unit name
  local function stubEmptyMap()
    trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)
    trackStub(GameApi, "ScenEdit_ClearAllMagazines")
    local added = {}
    trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
      added[opts.unitname] = opts
      return { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
    end)
    return added
  end

  before_each(function()
    logStub = trackStub(Logger, "log")
    errorStub = trackStub(Logger, "error")
  end)

  after_each(function()
    StubTracker.revertAll()
  end)

  describe("deployBatteries", function()
    it("should log add unit failure details for launchers", function()
      trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)
      trackStub(GameApi, "ScenEdit_ClearAllMagazines")
      trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        if opts.unitname == "A Bn, 1st Bde" then
          return nil
        end
        return { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
      end)

      deployAll({ srbm = buildSystemConfig({ "A" }) }, constants.SIDES.RED)

      assert.stub(logStub).was_not.called()
      assert.stub(errorStub).was.called(1)

      local message = errorStub.calls[1].vals[1]
      local failure = LogRows.find(message, { reason = "add_unit_failed" })
      assert.are.equal("srbm", failure.fields.system)
      assert.are.equal("launcher", failure.fields.role)
      assert.are.equal("A Bn, 1st Bde", failure.fields.unit)
      local summary = LogRows.find(message, { system = "srbm", canister_stock = "1/1" })
      assert.are.equal("0/1", summary.fields.launcher)
      assert.are.equal("1/1", summary.fields.transloader)
    end)

    it("should spawn SAM launchers at a firing point and others at the hide area", function()
      local added = stubEmptyMap()

      deployAll({ sam = buildSystemConfig({ "SAM" }), srbm = buildSystemConfig({ "SRBM" }) }, constants.SIDES.BLUE)

      assert.are.equal(2, added["SAM Bn, 1st Bde"].latitude)
      assert.are.equal(1, added["SRBM Bn, 1st Bde"].latitude)
    end)

    it("should spawn the transloader at the reload point and the canister stock at the ammunition transfer point", function()
      local added = stubEmptyMap()

      deployAll({ srbm = buildSystemConfig({ "A" }) }, constants.SIDES.RED)

      assert.are.equal(3, added["Ammo Sec, A Bn, 1st Bde"].latitude)
      assert.are.equal(constants.PLATFORMS.AMMO_TRUCK, added["Ammo Sec, A Bn, 1st Bde"].dbid)
      assert.are.equal(4, added["Ammo Revetment, A Bn, 1st Bde"].latitude)
      assert.are.equal(constants.PLATFORMS.AMMO, added["Ammo Revetment, A Bn, 1st Bde"].dbid)
    end)

    it("should name group members after the launcher for both launchers and transloaders", function()
      local added = stubEmptyMap()

      deployAll({ srbm = buildSystemConfig({ "A" }, 2) }, constants.SIDES.RED)

      assert.is_not_nil(added["1st Coy, A Bn, 1st Bde"])
      assert.is_not_nil(added["2nd Coy, A Bn, 1st Bde"])
      assert.is_not_nil(added["Ammo Sec, 1st Coy, A Bn, 1st Bde"])
      assert.is_not_nil(added["Ammo Sec, 2nd Coy, A Bn, 1st Bde"])
      assert.are.equal("Ammo Sec, A Bn, 1st Bde", added["Ammo Sec, 2nd Coy, A Bn, 1st Bde"].group)
      assert.is_not_nil(added["Ammo Revetment, A Bn, 1st Bde"])
    end)

    it("should reject a transloader whose area has no reload point and still build the rest", function()
      local added = stubEmptyMap()
      local systemConfig = buildSystemConfig({ "A" }, 2)
      systemConfig.launchers["A Bn, 1st Bde"].operationalArea.RL = nil

      deployAll({ srbm = systemConfig }, constants.SIDES.RED)

      local message = errorStub.calls[1].vals[1]
      assert.is_not_nil(LogRows.find(message, { reason = "no_rl_defined" }))
      local summary = LogRows.find(message, { system = "srbm", launcher = "2/2" })
      assert.are.equal("0/2", summary.fields.transloader)
      assert.is_nil(added["Ammo Sec, 1st Coy, A Bn, 1st Bde"])
    end)

    it("should delete every member of an existing group before rebuilding", function()
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(name)
        if name == "A Bn, 1st Bde" then
          return { guid = "G-1", name = name, group = { unitlist = { "M-1", "M-2" } } }
        end
        return nil
      end)
      trackStub(GameApi, "ScenEdit_ClearAllMagazines")
      local deleteStub = trackStub(GameApi, "ScenEdit_DeleteUnit").returns(true)
      trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        return { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
      end)

      deployAll({ srbm = buildSystemConfig({ "A" }) }, constants.SIDES.RED)

      assert.stub(deleteStub).was.called(2)
      assert.stub(deleteStub).was.called_with({ side = constants.SIDES.RED, guid = "M-1" })
      assert.stub(deleteStub).was.called_with({ side = constants.SIDES.RED, guid = "M-2" })
    end)

    it("should rebuild only the given batteries, at each battery's area", function()
      local missileSystemConfigMap = { srbm = buildSystemConfig({ "A", "B" }) }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(name)
        return { guid = "old-" .. name, name = name }
      end)
      trackStub(GameApi, "ScenEdit_ClearAllMagazines")
      local deleteStub = trackStub(GameApi, "ScenEdit_DeleteUnit").returns(true)
      local added = {}
      trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        added[opts.unitname] = opts
        return { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
      end)
      local newArea = buildArea("OPAREA-NEW")
      newArea.HA[1].course[1].latitude = 9

      local battery = Deployment.resolveBattery(missileSystemConfigMap, "srbm", "A Bn, 1st Bde", newArea)
      Deployment.deployBatteries(constants.SIDES.RED, { battery })

      assert.are.equal(9, added["A Bn, 1st Bde"].latitude)
      assert.is_nil(added["B Bn, 1st Bde"])
      assert.stub(deleteStub).was.called_with({ side = constants.SIDES.RED, guid = "old-A Bn, 1st Bde" })
      assert.stub(deleteStub).was_not.called_with({ side = constants.SIDES.RED, guid = "old-B Bn, 1st Bde" })
    end)
  end)

  describe("deployBatteries unit set-up", function()
    local LAUNCHER = "A Bn, 1st Bde"
    local SIDE = constants.SIDES.RED
    local added, addedUnits, clearStub, updateUnitStub, reloadStub

    before_each(function()
      added, addedUnits = {}, {}
      trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)
      clearStub = trackStub(GameApi, "ScenEdit_ClearAllMagazines")
      updateUnitStub = trackStub(GameApi, "ScenEdit_UpdateUnit").returns(true)
      reloadStub = trackStub(GameApi, "ScenEdit_AddReloadsToUnit").returns(true)
      trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        added[opts.unitname] = opts
        local unit = { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
        addedUnits[opts.unitname] = unit
        return unit
      end)
    end)

    it("should report a full battery as built when nothing fails", function()
      deployAll({ srbm = buildSystemConfig({ "A" }) }, SIDE)

      assert.stub(errorStub).was_not.called()
      assert.stub(logStub).was.called(1)
      local message = logStub.calls[1].vals[2]
      local summary = LogRows.find(message, { system = "srbm" })
      assert.are.equal("OK", summary.tag)
      assert.are.equal("1/1", summary.fields.launcher)
      assert.are.equal("1/1", summary.fields.transloader)
      assert.are.equal("1/1", summary.fields.canister_stock)
    end)

    it("should report an old unit that cannot be deleted", function()
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(name)
        if name == LAUNCHER then return { guid = "old-1", name = name } end
        return nil
      end)
      trackStub(GameApi, "ScenEdit_DeleteUnit").returns(false)

      deployAll({ srbm = buildSystemConfig({ "A" }) }, SIDE)

      local message = errorStub.calls[1].vals[1]
      local failure = LogRows.find(message, { reason = "delete_unit_failed" })
      assert.are.equal("old-1", failure.fields.guid)
    end)

    for _, case in ipairs({
      { name = "a launcher area with no hide area", system = "srbm", role = "launcher", reason = "no_ha_defined",
        edit = function(area) area.HA = nil end },
      { name = "a launcher hide area with no course", system = "srbm", role = "launcher", reason = "no_course_defined",
        edit = function(area) area.HA = { { course = {} } } end },
      { name = "a SAM launcher area with no firing point", system = "sam", role = "launcher", reason = "no_fp_defined",
        edit = function(area) area.FP = nil end },
      { name = "an area with no transfer point", system = "srbm", role = "canister_stock", reason = "no_atp_defined",
        edit = function(area) area.ATP = nil end },
    }) do
      it("should reject " .. case.name, function()
        local systemConfig = buildSystemConfig({ "A" })
        case.edit(systemConfig.launchers[LAUNCHER].operationalArea)

        deployAll({ [case.system] = systemConfig }, SIDE)

        local message = errorStub.calls[1].vals[1]
        local failure = LogRows.find(message, { reason = case.reason })
        assert.are.equal(case.role, failure.fields.role)
        assert.is_not_nil(LogRows.find(message, { system = case.system, [case.role] = "0/1" }))
      end)
    end

    it("should add each configured mount to the launcher", function()
      local systemConfig = buildSystemConfig({ "A" })
      systemConfig.launchers[LAUNCHER].mountDescriptors = { { dbid = 77, mountCount = 2 } }

      deployAll({ srbm = systemConfig }, SIDE)

      assert.stub(updateUnitStub).was.called(2)
      assert.stub(updateUnitStub).was.called_with({
        guid = "new-" .. LAUNCHER, mode = "add_mount", dbid = 77, arc_mount = constants.SENSOR_ARCS,
      })
    end)

    it("should report a mount that cannot be added", function()
      local systemConfig = buildSystemConfig({ "A" })
      systemConfig.launchers[LAUNCHER].mountDescriptors = { { dbid = 77, mountCount = 1 } }
      updateUnitStub:revert()
      trackStub(GameApi, "ScenEdit_UpdateUnit").returns(nil)

      deployAll({ srbm = systemConfig }, SIDE)

      local message = errorStub.calls[1].vals[1]
      local failure = LogRows.find(message, { reason = "add_mount_failed" })
      assert.are.equal("77", failure.fields.mount)
    end)

    it("should empty the launcher's magazines and give it only the configured weapon", function()
      trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        local unit = { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
        if opts.unitname == LAUNCHER then
          unit.mounts = { { mount_weapons = {
            { wpn_dbid = 5678, wpn_current = 2 },
            { wpn_dbid = 9999, wpn_current = 3 },
            { wpn_dbid = 8888, wpn_current = 1 },
          } } }
        end
        return unit
      end)

      deployAll({ srbm = buildSystemConfig({ "A" }) }, SIDE)

      assert.stub(clearStub).was.called_with({ side = SIDE, guid = "new-" .. LAUNCHER })
      local removed, loaded = {}, {}
      for _, call in ipairs(reloadStub.calls) do
        local opts = call.vals[1]
        if opts.remove then removed[opts.wpn_dbid] = opts.number else loaded[opts.wpn_dbid] = opts.number end
      end
      assert.are.same({ [9999] = 3, [8888] = 1 }, removed)
      assert.are.same({ [5678] = 4 }, loaded)
    end)

    it("should report weapons that cannot be removed or given back", function()
      trackStub(GameApi, "ScenEdit_AddUnit").invokes(function(opts)
        local unit = { guid = "new-" .. opts.unitname, name = opts.unitname, mounts = {} }
        if opts.unitname == LAUNCHER then
          unit.mounts = { { mount_weapons = {
            { wpn_dbid = 5678, wpn_current = 2 }, { wpn_dbid = 9999, wpn_current = 3 },
          } } }
        end
        return unit
      end)
      reloadStub:revert()
      trackStub(GameApi, "ScenEdit_AddReloadsToUnit").returns(nil)

      deployAll({ srbm = buildSystemConfig({ "A" }) }, SIDE)

      local message = errorStub.calls[1].vals[1]
      assert.is_not_nil(LogRows.find(message, { reason = "remove_reload_failed" }))
      assert.is_not_nil(LogRows.find(message, { reason = "add_reload_failed" }))
    end)

    it("should hide the canister stock from detection", function()
      deployAll({ srbm = buildSystemConfig({ "A" }) }, SIDE)

      assert.is_false(addedUnits["Ammo Revetment, " .. LAUNCHER].autodetectable)
      assert.is_nil(addedUnits[LAUNCHER].autodetectable)
    end)
  end)

  describe("resolveBattery", function()
    it("should join the launcher to its transloader and canister stock by config links", function()
      local systemConfig = buildSystemConfig({ "A", "B" }, 3)
      local newArea = buildArea("OPAREA-NEW")

      local battery = Deployment.resolveBattery({ srbm = systemConfig }, "srbm", "B Bn, 1st Bde", newArea)

      assert.are.equal(systemConfig.launchers["B Bn, 1st Bde"], battery.launcher)
      assert.are.equal(systemConfig.transloaders["Ammo Sec, B Bn, 1st Bde"], battery.transloader)
      assert.are.equal(systemConfig.canisterStocks["Ammo Revetment, B Bn, 1st Bde"], battery.canisterStock)
      assert.are.equal(newArea, battery.operationalArea)
    end)

    it("should return nil for an unknown system or launcher", function()
      local missileSystemConfigMap = { srbm = buildSystemConfig({ "A" }) }

      assert.is_nil(Deployment.resolveBattery(missileSystemConfigMap, "glcm", "A Bn, 1st Bde", {}))
      assert.is_nil(Deployment.resolveBattery(missileSystemConfigMap, "srbm", "Ghost", {}))
    end)
  end)
end)
