---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
local stub = require("luassert.stub")
local Cycle = require("src.modules.missileSystem.cycle")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("MissileSystem Cycle", function()
  autoRevert(before_each, after_each)

  ---Create missile system config: the reload/stow timers and the Alpha battery's descriptors
  ---@param overrides? table
  ---@return table
  local function makeSystemConfig(overrides)
    local cfg = {
      reloadTime = 60,
      stowTime = 10,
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
          launcher = "Launcher Alpha",
          canisterStock = "Canister Stock",
          weaponCountDefault = 20,
        }
      },
      canisterStocks = {
        ["Canister Stock"] = { name = "Canister Stock", weaponCountDefault = 200 }
      },
    }
    if overrides then
      for k, v in pairs(overrides) do cfg[k] = v end
    end
    return cfg
  end

  local function makeSystemState(overrides)
    local ctx = {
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

    if overrides then
      for k, v in pairs(overrides) do
        ctx[k] = v
      end
    end

    return ctx
  end

  before_each(function()
    stub(Logger, "log")
    stub(Logger, "error")
  end)

  describe("process", function()
    it("should reload launcher when reload conditions are met", function()
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.RELOAD,
            reloadStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } }
            }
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
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function(_, area) return area[1] == "RP-001" end
      }
      local transloader = {
        guid = "R1",
        side = "Taiwan",
        inArea = function(_, area) return area[1] == "RP-001" end
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        if guidOrName == "Ammo Sec, Alpha" then return transloader end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 2, maxWeapons = 10 })
      stub(GameApi, "ScenEdit_AddReloadsToUnit")
      stub(GameApi, "ScenEdit_SetUnit")

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = false }, "Taiwan")

      assert.are.equal(constants.MISSILE_UNIT_POSTURE.STATIC, systemState.launchers["Launcher Alpha"].state)
      assert.is_nil(systemState.launchers["Launcher Alpha"].reloadStartTime)
      assert.are.equal(1, #results)
      assert.are.equal("missile_reload_finished", results[1].fields.action)
    end)

    it("should transfer ammo to transloader when transfer conditions are met", function()
      local systemState = makeSystemState({
        launchers = {},
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.RELOAD,
            reloadStartTime = 1000,
            weaponCountCurrent = 0,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } },
              ATP = { { area = { "ATP-001", "ATP-002", "ATP-003", "ATP-004" } } }
            }
          }
        },
        canisterStocks = {
          ["Canister Stock"] = {
            name = "Canister Stock",
            weaponCountCurrent = 100
          }
        }
      })

      local transloader = {
        guid = "R1",
        name = "Ammo Sec, Alpha",
        side = "Taiwan",
        inArea = function(_, area) return area[1] == "ATP-001" end
      }
      local canisterStockUnit = {
        guid = "AD1",
        side = "Taiwan",
        inArea = function(_, area) return area[1] == "ATP-001" end
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Ammo Sec, Alpha" then return transloader end
        if guidOrName == "Canister Stock" then return canisterStockUnit end
        return nil
      end)

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = false }, "Taiwan")

      assert.are.equal(20, systemState.transloaders["Ammo Sec, Alpha"].weaponCountCurrent)
      assert.are.equal(80, systemState.canisterStocks["Canister Stock"].weaponCountCurrent)
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.STATIC, systemState.transloaders["Ammo Sec, Alpha"].state)
      assert.are.equal(1, #results)
      assert.are.equal("ammo_transload_finished", results[1].fields.action)
    end)

    it("should skip launcher when unit not found in game", function()
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.RELOAD,
            reloadStartTime = 1000,
          }
        },
        transloaders = {}
      })

      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = false }, "Taiwan")

      assert.are.equal(constants.MISSILE_UNIT_POSTURE.RELOAD, systemState.launchers["Launcher Alpha"].state)
      assert.are.equal(0, #results)
    end)

    it("should return empty results when no reload events occurred", function()
      local systemState = makeSystemState({
        launchers = {},
        transloaders = {}
      })

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = false }, "Taiwan")

      assert.are.equal(0, #results)
    end)

    it("should move launcher to reload point when stow elapsed and low ammo in auto mode", function()
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            reloadStartTime = nil,
            stowStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { course = { { latitude = 25.0, longitude = 121.0 } }, area = { "RP-001" } } }
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.REPOSITIONING,
            weaponCountCurrent = 10,
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function() return false end,
      }
      local transloader = { guid = "T1", name = "Ammo Sec, Alpha", side = "Taiwan", inArea = function() return false end }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        if guidOrName == "Ammo Sec, Alpha" then return transloader end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 1, maxWeapons = 10 })
      stub(GameApi, "ScenEdit_SetUnit")
      stub(math, "random").returns(1)

      Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      local launcherState = systemState.launchers["Launcher Alpha"]
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.REPOSITIONING, launcherState.state)
      assert.is_nil(launcherState.stowStartTime)
    end)

    it("should start stow countdown without moving when low ammo first detected in auto mode", function()
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            reloadStartTime = nil,
            stowStartTime = nil,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { course = { { latitude = 25.0, longitude = 121.0 } }, area = { "RP-001" } } }
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            weaponCountCurrent = 10,
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function() return false end,
      }
      local transloader = { guid = "T1", name = "Ammo Sec, Alpha", side = "Taiwan", inArea = function() return false end }

      stub(GameApi, "ScenEdit_CurrentTime").returns(2000)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        if guidOrName == "Ammo Sec, Alpha" then return transloader end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 1, maxWeapons = 10 })
      stub(GameApi, "ScenEdit_SetUnit")

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      local launcherState = systemState.launchers["Launcher Alpha"]
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.STATIC, launcherState.state)
      assert.are.equal(2000, launcherState.stowStartTime)
      assert.are.equal(1, #results)
      assert.are.equal("stow_countdown_started", results[1].fields.action)
      assert.are.equal(2000, results[1].fields.startedAt)
    end)

    it("should return failure result when hide movement has no available HA", function()
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            reloadStartTime = nil,
            stowStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1"
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            weaponCountCurrent = 20,
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function() return false end,
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 10, maxWeapons = 10 })

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      assert.are.equal(1, #results)
      assert.are.equal("FAIL", results[1].tag)
      assert.are.equal("move_to_hide_area", results[1].fields.action)
      assert.are.equal("no_ha_defined", results[1].fields.reason)
      assert.is_nil(results[1].fields.detail)
      -- Not stuck REPOSITIONING, and the stow is not retried every cycle
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.STATIC, systemState.launchers["Launcher Alpha"].state)
      assert.is_nil(systemState.launchers["Launcher Alpha"].stowStartTime)
    end)

    it("should keep an empty transloader STATIC when its ATP move fails", function()
      local systemState = makeSystemState({
        launchers = {},
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            weaponCountCurrent = 0,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001" } } },
              ATP = {}
            }
          }
        }
      })
      local transloader = { guid = "R1", name = "Ammo Sec, Alpha", side = "Taiwan", inArea = function() return true end }

      stub(GameApi, "ScenEdit_GetUnit").returns(transloader)

      local results = Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      assert.are.equal("FAIL", results[1].tag)
      assert.are.equal("move_to_ammunition_transfer_point", results[1].fields.action)
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.STATIC, systemState.transloaders["Ammo Sec, Alpha"].state)
    end)

    it("should move launcher to hide area when stow elapsed and ammo sufficient in auto mode", function()
      local hideCourse = {
        { latitude = "N 25.10.00", longitude = "E 121.10.00" }
      }
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            reloadStartTime = nil,
            stowStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1",
              HA = { { course = hideCourse, area = { "HA-001" } } }
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            weaponCountCurrent = 20,
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function() return false end,
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 10, maxWeapons = 10 })
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(math, "random").returns(1)

      Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      local launcherState = systemState.launchers["Launcher Alpha"]
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.REPOSITIONING, launcherState.state)
      assert.is_nil(launcherState.stowStartTime)
      assert.are.same(hideCourse, stubSetUnit.calls[1].vals[1].course)
    end)

    it("should not move launcher while stow countdown still in progress", function()
      local systemState = makeSystemState({
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            reloadStartTime = nil,
            stowStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { course = { { latitude = 25.0, longitude = 121.0 } }, area = { "RP-001" } } },
              HA = { { course = { { latitude = 25.1, longitude = 121.1 } }, area = { "HA-001" } } }
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.STATIC,
            weaponCountCurrent = 20,
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function() return false end,
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 1, maxWeapons = 10 })
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")

      Cycle.process(systemState, { systemConfig = makeSystemConfig({ stowTime = 300 }), isAuto = true }, "Taiwan")

      local launcherState = systemState.launchers["Launcher Alpha"]
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.STATIC, launcherState.state)
      assert.are.equal(1000, launcherState.stowStartTime)
      assert.stub(stubSetUnit).was_not.called()
    end)

    it("should move non-SAM launcher to hide area after reload in auto mode", function()
      local hideCourse = {
        { latitude = "N 25.10.00", longitude = "E 121.10.00" }
      }
      local systemState = makeSystemState({
        name = "srbm",
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.RELOAD,
            reloadStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } },
              HA = { { course = hideCourse, area = { "HA-001", "HA-002", "HA-003", "HA-004" } } }
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.REPOSITIONING,
            weaponCountCurrent = 10,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } },
              mask = { area = { "MASK-001", "MASK-002", "MASK-003", "MASK-004" } }
            }
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function(_, area) return area[1] == "RP-001" end
      }
      local transloader = {
        guid = "R1",
        name = "Ammo Sec, Alpha",
        side = "Taiwan",
        inArea = function(_, area) return area[1] == "RP-001" end
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        if guidOrName == "Ammo Sec, Alpha" or guidOrName == "R1" then return transloader end
        if guidOrName == "B1" then return { guid = "B1", name = "Building" } end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 2, maxWeapons = 10 })
      stub(GameApi, "ScenEdit_AddReloadsToUnit")
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "VP_GetSide").returns({ unitsInArea = function() return { { guid = "B1" } } end })
      local stubCargo = stub(GameApi, "ScenEdit_UpdateUnitCargo")
      stub(math, "random").returns(1)

      Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      assert.are.equal(constants.MISSILE_UNIT_POSTURE.REPOSITIONING, systemState.launchers["Launcher Alpha"].state)
      assert.stub(stubCargo).was.called(1)
      assert.are.equal("B1", stubCargo.calls[1].vals[1].guid)
      assert.are.equal("add_cargo", stubCargo.calls[1].vals[1].mode)
      assert.are.same(hideCourse, stubSetUnit.calls[1].vals[1].course)
    end)

    it("should move SAM launcher to firing point after reload in auto mode", function()
      local fpCourse = {
        { latitude = "N 25.20.00", longitude = "E 121.20.00" }
      }
      local systemState = makeSystemState({
        name = "sam",
        launchers = {
          ["Launcher Alpha"] = {
            name = "Launcher Alpha",
            state = constants.MISSILE_UNIT_POSTURE.RELOAD,
            reloadStartTime = 1000,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } },
              FP = { { course = fpCourse, area = { "FP-001", "FP-002", "FP-003", "FP-004" } } },
              HA = { { course = { { latitude = "N 25.30.00", longitude = "E 121.30.00" } } } }
            }
          }
        },
        transloaders = {
          ["Ammo Sec, Alpha"] = {
            name = "Ammo Sec, Alpha",
            state = constants.MISSILE_UNIT_POSTURE.REPOSITIONING,
            weaponCountCurrent = 10,
            operationalArea = {
              name = "OPAREA-1",
              RL = { { area = { "RP-001", "RP-002", "RP-003", "RP-004" } } },
              mask = { area = { "MASK-001", "MASK-002", "MASK-003", "MASK-004" } }
            }
          }
        }
      })

      local launcher = {
        guid = "F1",
        name = "Launcher Alpha",
        side = "Taiwan",
        group = { unitlist = { "F1" } },
        inArea = function(_, area) return area[1] == "RP-001" end
      }
      local transloader = {
        guid = "R1",
        name = "Ammo Sec, Alpha",
        side = "Taiwan",
        inArea = function(_, area) return area[1] == "RP-001" end
      }

      stub(GameApi, "ScenEdit_CurrentTime").returns(1100)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" then return launcher end
        if guidOrName == "F1" then return launcher end
        if guidOrName == "Ammo Sec, Alpha" or guidOrName == "R1" then return transloader end
        if guidOrName == "B1" then return { guid = "B1", name = "Building" } end
        return nil
      end)
      stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 2, maxWeapons = 10 })
      stub(GameApi, "ScenEdit_AddReloadsToUnit")
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "VP_GetSide").returns({ unitsInArea = function() return { { guid = "B1" } } end })
      local stubCargo = stub(GameApi, "ScenEdit_UpdateUnitCargo")
      stub(math, "random").returns(1)

      Cycle.process(systemState, { systemConfig = makeSystemConfig(), isAuto = true }, "Taiwan")

      assert.are.equal(constants.MISSILE_UNIT_POSTURE.REPOSITIONING, systemState.launchers["Launcher Alpha"].state)
      assert.stub(stubCargo).was.called(1)
      assert.are.equal("B1", stubCargo.calls[1].vals[1].guid)
      assert.are.equal("add_cargo", stubCargo.calls[1].vals[1].mode)
      assert.are.same(fpCourse, stubSetUnit.calls[1].vals[1].course)
    end)

    it("should judge low ammo by the config threshold when the saved state carries an old one", function()
      local systemConfig = makeSystemConfig()
      systemConfig.launchers["Launcher Alpha"].ammoThreshold = 30
      local systemState = makeSystemState()
      local launcherState = systemState.launchers["Launcher Alpha"]
      launcherState.state = constants.MISSILE_UNIT_POSTURE.STATIC
      launcherState.ammoThreshold = 60
      launcherState.weaponDBID = 9999
      systemState.transloaders["Ammo Sec, Alpha"].state = constants.MISSILE_UNIT_POSTURE.STATIC
      local launcher = { guid = "F1", name = "Launcher Alpha", side = "Taiwan", group = { unitlist = { "F1" } }, inArea = function() return false end }

      stub(GameApi, "ScenEdit_CurrentTime").returns(2000)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guidOrName)
        if guidOrName == "Launcher Alpha" or guidOrName == "F1" then return launcher end
        return nil
      end)
      local getWeaponInfoStub = stub(GameUtils, "getWeaponInfo").returns({ availableWeapons = 5, maxWeapons = 10 })

      local results = Cycle.process(systemState, { systemConfig = systemConfig, isAuto = true }, "Taiwan")

      assert.are.same({}, results)
      assert.is_nil(launcherState.stowStartTime)
      assert.stub(getWeaponInfoStub).was.called_with(launcher, 1234)
    end)

    it("should skip and warn about a unit with no config descriptor", function()
      local systemConfig = makeSystemConfig({ launchers = {}, transloaders = {} })
      local systemState = makeSystemState()
      local getUnitStub = stub(GameApi, "ScenEdit_GetUnit")
      stub(GameApi, "ScenEdit_CurrentTime").returns(2000)

      local results = Cycle.process(systemState, { systemConfig = systemConfig, isAuto = true }, "Taiwan")

      assert.are.same({
        { tag = "WARN", fields = { unit = "Launcher Alpha", action = "reload_cycle", reason = "descriptor_not_found" } },
        { tag = "WARN", fields = { unit = "Ammo Sec, Alpha", action = "reload_cycle", reason = "descriptor_not_found" } },
      }, results)
      assert.stub(getUnitStub).was_not.called()
      assert.are.equal(constants.MISSILE_UNIT_POSTURE.RELOAD, systemState.launchers["Launcher Alpha"].state)
    end)
  end)
end)
