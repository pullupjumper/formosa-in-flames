---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
local stub = require("luassert.stub")
local StubTracker = require("spec.support.stubTracker")
local Ammo = require("src.modules.missileSystem.ammo")
local Meeting = require("src.modules.missileSystem.meeting")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")

describe("MissileSystem Ammo And Meeting", function()
  local trackStub = StubTracker.stub

  local function makeSystemConfig()
    return {
      launchers = {
        ["Launcher Alpha"] = {
          name = "Launcher Alpha",
          transloader = "Ammo Sec, Alpha",
          weaponDBID = 1234,
          ammoThreshold = 60,
        }
      },
      transloaders = {
        ["Ammo Sec, Alpha"] = {
          name = "Ammo Sec, Alpha",
          weaponCountDefault = 20,
          launcher = "Launcher Alpha",
          canisterStock = "Ammo Revetment, Alpha",
        }
      },
      canisterStocks = {},
    }
  end

  local function makeSystemState()
    return {
      name = "srbm",
      launchers = {
        ["Launcher Alpha"] = {
          name = "Launcher Alpha",
          state = constants.MISSILE_UNIT_POSTURE.RELOAD,
          operationalArea = {
            name = "OPAREA-1",
            RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } }
          },
        }
      },
      transloaders = {
        ["Ammo Sec, Alpha"] = {
          name = "Ammo Sec, Alpha",
          state = constants.MISSILE_UNIT_POSTURE.REPOSITIONING,
          weaponCountCurrent = 10,
          operationalArea = {
            name = "OPAREA-1",
            RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } }
          }
        }
      },
      canisterStocks = {}
    }
  end

  before_each(function()
    trackStub(Logger, "log")
    trackStub(Logger, "error")
  end)

  after_each(function()
    StubTracker.revertAll()
  end)

  describe("isLowAmmo", function()
    it("should return false when percentage is nil", function()
      local unit = { guid = "UNIT-001" }
      assert.is_false(Ammo.isLowAmmo(unit, nil, 1234))
    end)

    it("should return false when weaponDBID is nil", function()
      local unit = { guid = "UNIT-001" }
      assert.is_false(Ammo.isLowAmmo(unit, 50, nil))
    end)

    it("should return false when total max ammo is zero", function()
      local unit = { guid = "UNIT-001" }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 0, maxWeapons = 0 })

      assert.is_false(Ammo.isLowAmmo(unit, 50, 1234))
    end)

    it("should return true when ammo percentage is equal to threshold", function()
      local unit = { guid = "UNIT-001" }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 5, maxWeapons = 10 })

      assert.is_true(Ammo.isLowAmmo(unit, 50, 1234))
    end)

    it("should return false when ammo percentage is above threshold", function()
      local unit = { guid = "UNIT-001" }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 6, maxWeapons = 10 })

      assert.is_false(Ammo.isLowAmmo(unit, 50, 1234))
    end)

    it("should sum ammo across group units", function()
      local unit = { guid = "GROUP-001", group = { unitlist = { "U1", "U2" } } }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "U1" then return { guid = "U1" } end
        if guid == "U2" then return { guid = "U2" } end
        return nil
      end)
      trackStub(GameUtils, "getWeaponInfo").invokes(function(u)
        if u.guid == "U1" then return { availableWeapons = 2, maxWeapons = 10 } end
        if u.guid == "U2" then return { availableWeapons = 1, maxWeapons = 10 } end
        return { availableWeapons = 0, maxWeapons = 0 }
      end)

      assert.is_true(Ammo.isLowAmmo(unit, 15, 1234))
    end)

    it("should ignore missing units in group list", function()
      local unit = { guid = "GROUP-001", group = { unitlist = { "U1", "U2" } } }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "U1" then return { guid = "U1" } end
        return nil
      end)
      trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 5, maxWeapons = 10 })

      assert.is_true(Ammo.isLowAmmo(unit, 50, 1234))
    end)

    it("should pass weaponDBID to GameUtils.getWeaponInfo", function()
      local unit = { guid = "UNIT-001" }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      local stubGetWeaponInfo = trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 1, maxWeapons = 10 })

      Ammo.isLowAmmo(unit, 90, 4321)

      assert.stub(stubGetWeaponInfo).was.called()
      assert.are.equal(4321, stubGetWeaponInfo.calls[1].vals[2])
    end)

    it("should aggregate ammo across multiple weapon DBIDs", function()
      local unit = { guid = "UNIT-001" }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      trackStub(GameUtils, "getWeaponInfo").invokes(function(_, dbid)
        if dbid == 1111 then return { availableWeapons = 3, maxWeapons = 10 } end
        if dbid == 2222 then return { availableWeapons = 2, maxWeapons = 10 } end
        return { availableWeapons = 0, maxWeapons = 0 }
      end)

      assert.is_true(Ammo.isLowAmmo(unit, 25, { 1111, 2222 }))
    end)

    it("should return false when multi-weapon total is above threshold", function()
      local unit = { guid = "UNIT-001" }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(unit)
      trackStub(GameUtils, "getWeaponInfo").invokes(function(_, dbid)
        if dbid == 1111 then return { availableWeapons = 8, maxWeapons = 10 } end
        if dbid == 2222 then return { availableWeapons = 9, maxWeapons = 10 } end
        return { availableWeapons = 0, maxWeapons = 0 }
      end)

      assert.is_false(Ammo.isLowAmmo(unit, 50, { 1111, 2222 }))
    end)
  end)

  describe("buildReload", function()
    ---Stub a two-member group whose members each miss `missing` missiles of every weapon
    ---@param missing integer
    ---@return table launcher
    local function stubGroup(missing)
      local members = {
        F1 = { guid = "F1", side = "Taiwan" },
        F2 = { guid = "F2", side = "Taiwan" },
      }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return members[guid] end)
      trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 10 - missing, maxWeapons = 10 })
      return { guid = "F1", side = "Taiwan", group = { unitlist = { "F1", "F2" } } }
    end

    it("should fill every member and weapon when the stock covers them", function()
      local plan = Ammo.buildReload(stubGroup(3), { 1111, 2222 }, 20)

      assert.are.equal(12, plan.count)
      assert.are.same({ guid = "F1", side = "Taiwan", weaponDBID = 1111, number = 3 }, plan.entries[1])
      assert.are.same({ guid = "F2", side = "Taiwan", weaponDBID = 2222, number = 3 }, plan.entries[4])
    end)

    it("should stop filling when the stock runs out", function()
      local plan = Ammo.buildReload(stubGroup(3), 1111, 4)

      assert.are.equal(4, plan.count)
      assert.are.same({ guid = "F1", side = "Taiwan", weaponDBID = 1111, number = 3 }, plan.entries[1])
      assert.are.same({ guid = "F2", side = "Taiwan", weaponDBID = 1111, number = 1 }, plan.entries[2])
      assert.are.equal(2, #plan.entries)
    end)

    it("should build an empty plan for a full group", function()
      local plan = Ammo.buildReload(stubGroup(0), 1111, 10)

      assert.are.equal(0, plan.count)
      assert.are.same({}, plan.entries)
    end)

    it("should load every entry and take the count from the transloader", function()
      local plan = Ammo.buildReload(stubGroup(3), 1111, 10)
      local addReloads = trackStub(GameApi, "ScenEdit_AddReloadsToUnit")
      local transloaderState = { weaponCountCurrent = 10 }

      local loaded = Ammo.reloadLauncher(transloaderState, plan)

      assert.are.equal(6, loaded)
      assert.are.equal(4, transloaderState.weaponCountCurrent)
      assert.stub(addReloads).was.called(2)
      assert.stub(addReloads).was.called_with({ guid = "F2", side = "Taiwan", wpn_dbid = 1111, number = 3 })
    end)
  end)

  describe("getInventory", function()
    it("should return zeros when system has no launcher/transloader/canister stock entries", function()
      local emptySystem = { launchers = {}, transloaders = {}, canisterStocks = {} }

      local report = Ammo.getInventory(emptySystem, emptySystem, "Taiwan")

      assert.are.same({ current = 0, max = 0, percentage = 0 }, report.launcher)
      assert.are.same({ current = 0, max = 0, percentage = 0 }, report.transloader)
      assert.are.same({ current = 0, max = 0, percentage = 0 }, report.canisterStock)
      assert.are.same({ current = 0, max = 0, percentage = 0 }, report.total)
    end)

    it("should aggregate subtotals across launchers, transloaders, and canister stocks", function()
      local systemConfig = {
        launchers = {
          ["FU-Alpha"] = { name = "FU-Alpha", weaponDBID = 1234 },
        },
        transloaders = {
          ["RU-Alpha"] = { name = "RU-Alpha", weaponCountDefault = 10 },
          ["RU-Bravo"] = { name = "RU-Bravo", weaponCountDefault = 10 },
        },
        canisterStocks = {
          ["Canister stock-1"] = { name = "Canister stock-1", weaponCountDefault = 100 },
        },
      }
      local systemState = {
        launchers = {
          ["FU-Alpha"] = { name = "FU-Alpha" },
        },
        transloaders = {
          ["RU-Alpha"] = { name = "RU-Alpha", weaponCountCurrent = 6 },
          ["RU-Bravo"] = { name = "RU-Bravo", weaponCountCurrent = 4 },
        },
        canisterStocks = {
          ["Canister stock-1"] = { name = "Canister stock-1", weaponCountCurrent = 50 },
        },
      }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(nameOrGuid)
        if nameOrGuid == "FU-Alpha" then return { guid = "FU-Alpha" } end
        return { guid = nameOrGuid }
      end)
      local getWeaponInfoStub = trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 8, maxWeapons = 20 })

      local report = Ammo.getInventory(systemConfig, systemState, "Taiwan")

      assert.stub(getWeaponInfoStub).was.called_with({ guid = "FU-Alpha" }, 1234)

      assert.are.same({ current = 8, max = 20, percentage = 40 }, report.launcher)
      assert.are.same({ current = 10, max = 20, percentage = 50 }, report.transloader)
      assert.are.same({ current = 50, max = 100, percentage = 50 }, report.canisterStock)
      assert.are.equal(68, report.total.current)
      assert.are.equal(140, report.total.max)
      assert.are.equal(49, report.total.percentage)
    end)

    it("should skip launchers that cannot be resolved in game state", function()
      local systemConfig = {
        launchers = { ["FU-Ghost"] = { name = "FU-Ghost", weaponDBID = 1234 } },
        transloaders = { ["RU-Alpha"] = { name = "RU-Alpha", weaponCountDefault = 10 } },
        canisterStocks = {},
      }
      local systemState = {
        launchers = { ["FU-Ghost"] = { name = "FU-Ghost" } },
        transloaders = { ["RU-Alpha"] = { name = "RU-Alpha", weaponCountCurrent = 5 } },
        canisterStocks = {},
      }
      trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)
      trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 99, maxWeapons = 99 })

      local report = Ammo.getInventory(systemConfig, systemState, "Taiwan")

      assert.are.same({ current = 0, max = 0, percentage = 0 }, report.launcher)
      assert.are.same({ current = 5, max = 10, percentage = 50 }, report.transloader)
      assert.are.equal(5, report.total.current)
      assert.are.equal(10, report.total.max)
      assert.are.equal(50, report.total.percentage)
    end)

    it("should return percentage 0 when subtotal max is zero", function()
      local systemConfig = {
        launchers = {},
        transloaders = { ["RU-Empty"] = { name = "RU-Empty", weaponCountDefault = 0 } },
        canisterStocks = {},
      }
      local systemState = {
        launchers = {},
        transloaders = { ["RU-Empty"] = { name = "RU-Empty", weaponCountCurrent = 0 } },
        canisterStocks = {},
      }

      local report = Ammo.getInventory(systemConfig, systemState, "Taiwan")

      assert.are.equal(0, report.transloader.percentage)
      assert.are.equal(0, report.total.percentage)
    end)

    it("should expand groups and multi-weaponDBID for launchers", function()
      local systemConfig = {
        launchers = { ["FU-Group"] = { name = "FU-Group", weaponDBID = { 1111, 2222 } } },
        transloaders = {},
        canisterStocks = {},
      }
      local systemState = {
        launchers = { ["FU-Group"] = { name = "FU-Group" } },
        transloaders = {},
        canisterStocks = {},
      }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(nameOrGuid)
        if nameOrGuid == "FU-Group" then
          return { guid = "FU-Group", group = { unitlist = { "U1", "U2" } } }
        end
        if nameOrGuid == "U1" then return { guid = "U1" } end
        if nameOrGuid == "U2" then return { guid = "U2" } end
        return nil
      end)
      trackStub(GameUtils, "getWeaponInfo").invokes(function(unit, dbid)
        if unit.guid == "U1" and dbid == 1111 then return { availableWeapons = 3, maxWeapons = 10 } end
        if unit.guid == "U1" and dbid == 2222 then return { availableWeapons = 2, maxWeapons = 10 } end
        if unit.guid == "U2" and dbid == 1111 then return { availableWeapons = 4, maxWeapons = 10 } end
        if unit.guid == "U2" and dbid == 2222 then return { availableWeapons = 1, maxWeapons = 10 } end
        return { availableWeapons = 0, maxWeapons = 0 }
      end)

      local report = Ammo.getInventory(systemConfig, systemState, "Taiwan")

      assert.are.equal(10, report.launcher.current)
      assert.are.equal(40, report.launcher.max)
      assert.are.equal(25, report.launcher.percentage)
    end)

    it("should skip units that have no config descriptor", function()
      local systemConfig = { launchers = {}, transloaders = {}, canisterStocks = {} }
      local systemState = {
        launchers = { ["FU-Gone"] = { name = "FU-Gone" } },
        transloaders = { ["RU-Gone"] = { name = "RU-Gone", weaponCountCurrent = 5 } },
        canisterStocks = { ["CS-Gone"] = { name = "CS-Gone", weaponCountCurrent = 50 } },
      }
      local getUnitStub = trackStub(GameApi, "ScenEdit_GetUnit").returns({ guid = "X" })

      local report = Ammo.getInventory(systemConfig, systemState, "Taiwan")

      assert.are.same({ current = 0, max = 0, percentage = 0 }, report.total)
      assert.stub(getUnitStub).was_not.called()
    end)
  end)

  describe("resolveReloadPair", function()
    local mockSystemConfig
    local mockSystemState
    local launcher
    local transloader

    before_each(function()
      mockSystemConfig = makeSystemConfig()
      mockSystemState = makeSystemState()
      launcher = {
        guid = "FIRING-001",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "FIRING-001" } },
        inArea = function(_, area) return area[1] == "RP-001" end
      }
      transloader = {
        guid = "RESUPPLY-001",
        name = "Ammo Sec, Alpha",
        side = "Taiwan",
        inArea = function(_, area) return area[1] == "RP-001" end
      }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Ammo Sec, Alpha" then return transloader end
        if guidOrName == "Launcher Alpha" or guidOrName == "FIRING-001" then return launcher end
        return nil
      end)
    end)

    it("should return nil when unit name not in launchers or transloaders", function()
      local unit = { guid = "UNIT-001", name = "Unknown Unit", side = "Taiwan" }
      assert.is_nil(Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, unit))
    end)

    it("should return nil when the partner unit is not in the game", function()
      transloader = nil
      assert.is_nil(Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher))
    end)

    it("should return nil without a lookup when the partner has no state", function()
      mockSystemState.transloaders = {}
      assert.is_nil(Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher))
      assert.stub(GameApi.ScenEdit_GetUnit).was_not.called()
    end)

    it("should resolve both ends from the launcher", function()
      local pair = Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher)

      assert.are.equal(launcher, pair.launcher)
      assert.are.equal(transloader, pair.transloader)
      assert.are.equal(mockSystemState.launchers["Launcher Alpha"], pair.launcherState)
      assert.are.equal(mockSystemState.transloaders["Ammo Sec, Alpha"], pair.transloaderState)
      assert.is_true(pair.isTriggeredByLauncher)
      assert.stub(GameApi.ScenEdit_GetUnit).was.called_with("Ammo Sec, Alpha", "Taiwan")
    end)

    it("should resolve both ends from the transloader", function()
      local pair = Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, transloader)

      assert.are.equal(launcher, pair.launcher)
      assert.are.equal(transloader, pair.transloader)
      assert.is_false(pair.isTriggeredByLauncher)
    end)

    it("should report both units in one RL zone", function()
      assert.is_true(Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher).isInSameReloadArea())
    end)

    it("should report different zones when the transloader is elsewhere", function()
      transloader.inArea = function() return false end
      assert.is_false(Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher).isInSameReloadArea())
    end)

    it("should report different zones when the launcher is in no RL zone", function()
      launcher.inArea = function() return false end
      assert.is_false(Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher).isInSameReloadArea())
    end)

    it("should read the launcher's ammo against its config threshold", function()
      local getWeaponInfoStub = trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 5, maxWeapons = 10 })
      local pair = Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher)

      assert.is_true(pair.isLauncherLowAmmo())
      assert.stub(getWeaponInfoStub).was.called_with(launcher, 1234)
      mockSystemConfig.launchers["Launcher Alpha"].ammoThreshold = 40
      assert.is_false(pair.isLauncherLowAmmo())
    end)

    it("should build the reload once from the transloader's stock", function()
      local getWeaponInfoStub = trackStub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 2, maxWeapons = 10 })
      local pair = Meeting.resolveReloadPair(mockSystemConfig, mockSystemState, launcher)

      local reload = pair.buildReload()

      assert.are.equal(8, reload.count)
      assert.are.equal(reload, pair.buildReload())
      assert.stub(getWeaponInfoStub).was.called(1)
    end)
  end)

  describe("isInSameAmmunitionTransferPoint", function()
    local transloaderDescriptor = { name = "Ammo Sec, Alpha", canisterStock = "Ammo Revetment, Alpha" }
    local transloaderState
    local transloader
    local canisterStock

    before_each(function()
      transloaderState = {
        name = "Ammo Sec, Alpha",
        operationalArea = {
          name = "OPAREA-1",
          ATP = { { area = { "RP-101", "RP-102", "RP-103", "RP-104" } } }
        }
      }
      transloader = {
        guid = "RESUPPLY-001",
        name = "Ammo Sec, Alpha",
        side = "China",
        inArea = function(_, area) return area[1] == "RP-101" end
      }
      canisterStock = {
        guid = "AMMO-001",
        side = "China",
        inArea = function(_, area) return area[1] == "RP-101" end
      }
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Ammo Revetment, Alpha" then return canisterStock end
        return nil
      end)
    end)

    it("should return true when transloader meets canister stock in same ATP", function()
      assert.is_true(Meeting.isInSameAmmunitionTransferPoint(transloaderDescriptor, transloaderState, transloader))
      assert.stub(GameApi.ScenEdit_GetUnit).was.called_with("Ammo Revetment, Alpha", "China")
    end)

    it("should return false when the transloader is in no ATP zone", function()
      transloader.inArea = function() return false end
      assert.is_false(Meeting.isInSameAmmunitionTransferPoint(transloaderDescriptor, transloaderState, transloader))
    end)

    it("should return false when transloader and canister stock are in different areas", function()
      canisterStock.inArea = function() return false end
      assert.is_false(Meeting.isInSameAmmunitionTransferPoint(transloaderDescriptor, transloaderState, transloader))
    end)

    it("should return false when canister stock does not exist", function()
      canisterStock = nil
      assert.is_false(Meeting.isInSameAmmunitionTransferPoint(transloaderDescriptor, transloaderState, transloader))
    end)
  end)
end)
