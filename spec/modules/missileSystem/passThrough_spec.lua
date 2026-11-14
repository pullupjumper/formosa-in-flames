---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- Auto mode: a unit only stops at the RL or ATP its ammunition sends it to, a launcher only stops at
-- the FP or HA of its own battery it was sent to, and a unit that
-- waits there is never left without a way forward. Arrival and Cycle run for real against a
-- fake CMO world; units stand in an area when their `at` field is that area.
local stub = require("luassert.stub")
local Arrival = require("src.modules.missileSystem.arrival")
local Cycle = require("src.modules.missileSystem.cycle")
local Triggers = require("src.modules.missileSystem.triggers")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

local POSTURE = constants.MISSILE_UNIT_POSTURE

describe("MissileSystem auto pass-through", function()
  autoRevert(before_each, after_each)

  local SYSTEM_KEY = constants.MISSILE_SYSTEM_TYPES.SRBM
  local WEAPON_DBID = 1234
  local SYSTEM_CONFIG = {
    stowTime = 10,
    reloadTime = 60,
    launchers = { FU1 = { name = "FU1", transloader = "RS1", weaponDBID = WEAPON_DBID, ammoThreshold = 60 } },
    transloaders = { RS1 = { name = "RS1", launcher = "FU1", canisterStock = "CS1", weaponCountDefault = 8 } },
    canisterStocks = { CS1 = { name = "CS1", weaponCountDefault = 40 } },
  }
  local RUN_CTX = { isAuto = true, hideOnEnterHA = true, hideTransloaderOnRLNoMeeting = true, systemConfig = SYSTEM_CONFIG }
  local COURSE = { { latitude = 25.0, longitude = 121.0 } }

  local OWN_RL = { "RL-1" }
  local OWN_ATP = { "ATP-1" }
  local OWN_FP = { "FP-1" }
  local FOREIGN_RL = { "XRL-1" }
  local FOREIGN_ATP = { "XATP-1" }
  local OWN_HA = { "HA-1" }
  local FOREIGN_FP = { "XFP-1" }
  local FOREIGN_HA = { "XHA-1" }
  local ON_THE_ROAD = { "ROAD-1" }

  local world, now, moveOrders

  local function makeArea()
    return {
      name = "OPAREA-1",
      mask = { area = { "MASK-1" } },
      RL = { { area = OWN_RL, course = COURSE } },
      ATP = { { area = OWN_ATP, course = COURSE } },
      FP = { { area = OWN_FP, course = COURSE } },
      HA = { { area = OWN_HA, course = COURSE } },
    }
  end

  local function addUnit(name, at, missiles)
    local unit = {
      name = name,
      guid = "guid-" .. name:lower(),
      side = "China",
      dbid = 999999,
      at = at,
      mounts = {},
      inArea = function(self, area) return self.at == area end,
    }
    if missiles then
      unit.mounts = { {
        mount_dbid = 1,
        mount_weapons = { { wpn_dbid = WEAPON_DBID, wpn_current = missiles, wpn_maxcap = 10, wpn_default = 10 } },
      } }
    end
    world[unit.guid] = unit
    world[unit.name] = unit
    return unit
  end

  local function destroy(unit)
    world[unit.guid] = nil
    world[unit.name] = nil
  end

  ---@param params {launcher: table, launcherState: table, transloader?: table, transloaderState?: table, stockAt?: table, stock?: number}
  local function buildScenario(params)
    local systemState = {
      enabled = true,
      name = "srbm",
      launchers = { FU1 = params.launcherState },
      transloaders = { RS1 = params.transloaderState },
      canisterStocks = { CS1 = { name = "CS1", weaponCountCurrent = params.stock or 40 } },
    }
    if params.stockAt then
      addUnit("CS1", params.stockAt)
    end
    local groundState = { missileSystemTypes = { [SYSTEM_KEY] = systemState } }

    local scenario = { systemState = systemState }
    function scenario.enter(unit, positionType, area)
      unit.at = area
      Arrival.process({
        missileSystemConfigMap = { [SYSTEM_KEY] = SYSTEM_CONFIG },
        groundState = groundState,
        unit = unit,
        event = { triggers = { { UnitEntersArea = {
          Description = Triggers.formatTriggerName("China", positionType, 1, "AreaA"),
        } } } },
        runCtx = RUN_CTX,
      })
    end
    function scenario.tick(seconds)
      now = now + (seconds or 0)
      return Cycle.process(systemState, SYSTEM_CONFIG, RUN_CTX.isAuto, "China")
    end
    return scenario
  end

  local function launcherState(state)
    return { name = "FU1", state = state, operationalArea = makeArea() }
  end

  local function transloaderState(state, stock)
    return { name = "RS1", state = state, weaponCountCurrent = stock, operationalArea = makeArea() }
  end

  ---@return boolean # Whether a move order went out for the unit
  local function wasSentOff(unit)
    return moveOrders[unit.guid] == true
  end

  before_each(function()
    world, now, moveOrders = {}, 1700000000, {}
    stub(Logger, "log")
    stub(Logger, "warn")
    stub(Logger, "error")
    stub(GameApi, "ScenEdit_SetUnit").invokes(function(params)
      if params.course then
        moveOrders[params.guid] = true
      end
    end)
    stub(GameApi, "ScenEdit_SetDoctrine")
    stub(GameApi, "ScenEdit_UpdateUnitCargo")
    stub(GameApi, "ScenEdit_UnloadCargo")
    stub(GameApi, "ScenEdit_AddReloadsToUnit")
    stub(GameApi, "ScenEdit_WeaponAllocation").returns({})
    stub(GameApi, "ScenEdit_CurrentTime").invokes(function() return now end)
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(idOrName) return world[idOrName] end)
    stub(GameApi, "VP_GetSide").returns({ unitsInArea = function() return { { guid = "guid-bldg" } } end })
    stub(math, "random").returns(1)
    addUnit("Building", nil)
    world["guid-bldg"] = world.Building
  end)

  describe("a launcher with enough ammunition", function()
    it("should pass its own RL on the way to FP even when its transloader is gone, and fire freely at FP", function()
      local launcher = addUnit("FU1", ON_THE_ROAD, 10)
      local state = launcherState(POSTURE.REPOSITIONING)
      local scenario = buildScenario({ launcher = launcher, launcherState = state })

      scenario.enter(launcher, "RL", OWN_RL)
      assert.are.equal(POSTURE.REPOSITIONING, state.state)

      scenario.enter(launcher, "FP", OWN_FP)
      assert.are.equal(POSTURE.STATIC, state.state)
    end)

    it("should pass an ATP", function()
      local launcher = addUnit("FU1", ON_THE_ROAD, 10)
      local state = launcherState(POSTURE.REPOSITIONING)
      local scenario = buildScenario({ launcher = launcher, launcherState = state })

      scenario.enter(launcher, "ATP", OWN_ATP)

      assert.are.equal(POSTURE.REPOSITIONING, state.state)
    end)
  end)

  describe("a low launcher waiting at its own RL", function()
    it("should send for its transloader again, without moving itself, when the transloader never set out", function()
      local launcher = addUnit("FU1", ON_THE_ROAD, 2)
      local transloader = addUnit("RS1", { "HA-1" })
      local state = launcherState(POSTURE.REPOSITIONING)
      local tState = transloaderState(POSTURE.HIDE, 8)
      local scenario = buildScenario({ launcher = launcher, launcherState = state, transloader = transloader, transloaderState = tState })

      scenario.enter(launcher, "RL", OWN_RL)
      for _ = 1, 3 do
        scenario.tick(15)
      end

      assert.is_true(wasSentOff(transloader))
      assert.is_false(wasSentOff(launcher))
      assert.are.equal(POSTURE.REPOSITIONING, tState.state)

      scenario.enter(transloader, "RL", OWN_RL)
      assert.are.equal(POSTURE.RELOAD, state.state)
    end)

    it("should start its reload on the next tick when its loaded transloader already stands there", function()
      local launcher = addUnit("FU1", OWN_RL, 2)
      local transloader = addUnit("RS1", OWN_RL)
      local state = launcherState(POSTURE.STATIC)
      local tState = transloaderState(POSTURE.STATIC, 8)
      local scenario = buildScenario({ launcher = launcher, launcherState = state, transloader = transloader, transloaderState = tState })

      scenario.tick(15)

      assert.are.equal(POSTURE.RELOAD, state.state)
      assert.is_false(wasSentOff(launcher))
    end)

    it("should not pull its transloader away from a transload in progress", function()
      local launcher = addUnit("FU1", OWN_RL, 2)
      local transloader = addUnit("RS1", OWN_ATP)
      local state = launcherState(POSTURE.STATIC)
      local tState = transloaderState(POSTURE.RELOAD, 0)
      tState.reloadStartTime = now
      local scenario = buildScenario({
        launcher = launcher, launcherState = state, transloader = transloader, transloaderState = tState, stockAt = OWN_ATP,
      })

      for _ = 1, 3 do
        scenario.tick(15)
      end

      assert.is_false(wasSentOff(transloader))
      assert.are.equal(POSTURE.RELOAD, tState.state)
    end)
  end)

  describe("a loaded transloader", function()
    it("should pass another battery's RL and still meet its low launcher at its own RL", function()
      local launcher = addUnit("FU1", OWN_RL, 2)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local state = launcherState(POSTURE.STATIC)
      local tState = transloaderState(POSTURE.REPOSITIONING, 8)
      local scenario = buildScenario({ launcher = launcher, launcherState = state, transloader = transloader, transloaderState = tState })

      scenario.enter(transloader, "RL", FOREIGN_RL)
      assert.are.equal(POSTURE.REPOSITIONING, tState.state)

      scenario.enter(transloader, "RL", OWN_RL)
      assert.are.equal(POSTURE.RELOAD, state.state)
    end)

    it("should pass an ATP", function()
      local launcher = addUnit("FU1", { "HA-1" }, 10)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local tState = transloaderState(POSTURE.REPOSITIONING, 8)
      local scenario = buildScenario({
        launcher = launcher, launcherState = launcherState(POSTURE.HIDE), transloader = transloader, transloaderState = tState,
      })

      scenario.enter(transloader, "ATP", OWN_ATP)

      assert.are.equal(POSTURE.REPOSITIONING, tState.state)
    end)
  end)

  describe("an empty transloader", function()
    it("should pass another battery's ATP and still transload at its own", function()
      local launcher = addUnit("FU1", { "HA-1" }, 10)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local tState = transloaderState(POSTURE.REPOSITIONING, 0)
      local scenario = buildScenario({
        launcher = launcher, launcherState = launcherState(POSTURE.HIDE), transloader = transloader, transloaderState = tState,
        stockAt = OWN_ATP,
      })

      scenario.enter(transloader, "ATP", FOREIGN_ATP)
      assert.are.equal(POSTURE.REPOSITIONING, tState.state)

      scenario.enter(transloader, "ATP", OWN_ATP)
      assert.are.equal(POSTURE.RELOAD, tState.state)
    end)

    it("should start its transload on a later tick once its canister stock reaches the ATP", function()
      local launcher = addUnit("FU1", { "HA-1" }, 10)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local tState = transloaderState(POSTURE.REPOSITIONING, 0)
      local scenario = buildScenario({
        launcher = launcher, launcherState = launcherState(POSTURE.HIDE), transloader = transloader, transloaderState = tState,
        stockAt = ON_THE_ROAD,
      })

      scenario.enter(transloader, "ATP", OWN_ATP)
      assert.are.equal(POSTURE.STATIC, tState.state)

      world.CS1.at = OWN_ATP
      scenario.tick(15)

      assert.are.equal(POSTURE.RELOAD, tState.state)
    end)
  end)

  describe("once resupply is no longer possible", function()
    it("should cancel a launcher's reload and send it to its HA when its transloader is destroyed", function()
      local launcher = addUnit("FU1", OWN_RL, 2)
      local transloader = addUnit("RS1", OWN_RL)
      local state = launcherState(POSTURE.STATIC)
      local scenario = buildScenario({
        launcher = launcher, launcherState = state, transloader = transloader,
        transloaderState = transloaderState(POSTURE.STATIC, 8),
      })
      scenario.tick(15)
      assert.are.equal(POSTURE.RELOAD, state.state)

      destroy(transloader)
      scenario.tick(15)

      assert.are.equal(POSTURE.REPOSITIONING, state.state)
      assert.is_nil(state.reloadStartTime)
      assert.is_true(wasSentOff(launcher))
    end)

    it("should send a low launcher waiting at its own RL to its HA, and hide it there, when its transloader is destroyed", function()
      local launcher = addUnit("FU1", ON_THE_ROAD, 2)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local state = launcherState(POSTURE.REPOSITIONING)
      local scenario = buildScenario({
        launcher = launcher, launcherState = state, transloader = transloader,
        transloaderState = transloaderState(POSTURE.REPOSITIONING, 8),
      })
      scenario.enter(launcher, "RL", OWN_RL)
      destroy(transloader)

      scenario.tick(15)
      assert.is_true(wasSentOff(launcher))

      scenario.enter(launcher, "HA", OWN_HA)
      assert.are.equal(POSTURE.HIDE, state.state)
    end)

    it("should end a transload, drive the empty transloader back to RL and hide it there when its canister stock is destroyed, and send the waiting launcher to its HA", function()
      local launcher = addUnit("FU1", OWN_RL, 2)
      local transloader = addUnit("RS1", OWN_ATP)
      local tState = transloaderState(POSTURE.RELOAD, 0)
      tState.reloadStartTime = now
      local scenario = buildScenario({
        launcher = launcher, launcherState = launcherState(POSTURE.STATIC), transloader = transloader,
        transloaderState = tState, stockAt = OWN_ATP,
      })
      destroy(world.CS1)

      scenario.tick(15)

      assert.are.equal(POSTURE.REPOSITIONING, tState.state)
      assert.is_true(wasSentOff(transloader))
      assert.is_true(wasSentOff(launcher))

      scenario.enter(transloader, "RL", OWN_RL)
      scenario.tick(15)

      assert.are.equal(POSTURE.HIDE, tState.state)
    end)

    it("should hide an empty transloader at RL instead of sending it to an empty canister stock", function()
      local launcher = addUnit("FU1", OWN_RL, 2)
      local transloader = addUnit("RS1", OWN_RL)
      local tState = transloaderState(POSTURE.STATIC, 0)
      local scenario = buildScenario({
        launcher = launcher, launcherState = launcherState(POSTURE.STATIC), transloader = transloader,
        transloaderState = tState, stockAt = OWN_ATP, stock = 0,
      })

      for _ = 1, 3 do
        scenario.tick(15)
      end

      assert.is_false(wasSentOff(transloader))
      assert.are.equal(POSTURE.HIDE, tState.state)
      assert.is_true(wasSentOff(launcher))
    end)

    it("should drive a transloader at an empty canister stock back to RL and hide it there", function()
      local launcher = addUnit("FU1", OWN_HA, 10)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local tState = transloaderState(POSTURE.REPOSITIONING, 0)
      local scenario = buildScenario({
        launcher = launcher, launcherState = launcherState(POSTURE.HIDE), transloader = transloader,
        transloaderState = tState, stockAt = OWN_ATP, stock = 0,
      })
      scenario.enter(transloader, "ATP", OWN_ATP)

      scenario.tick(90)

      assert.are.equal(POSTURE.REPOSITIONING, tState.state)
      assert.is_true(wasSentOff(transloader))

      scenario.enter(transloader, "RL", OWN_RL)
      scenario.tick(90)

      assert.are.equal(POSTURE.HIDE, tState.state)
    end)
  end)

  describe("a launcher on its way", function()
    ---A loaded launcher whose stow countdown has run out at RL, so the next tick sends it to its HA
    local function sentToHideArea()
      local launcher = addUnit("FU1", OWN_RL, 10)
      local state = launcherState(POSTURE.STATIC)
      state.stowStartTime = now - 100
      local scenario = buildScenario({ launcher = launcher, launcherState = state })
      scenario.tick(15)
      assert.are.equal(POSTURE.REPOSITIONING, state.state)
      return launcher, state, scenario
    end

    it("should pass another battery's FP and its own FP on the way to HA, and hide at its own HA", function()
      local launcher, state, scenario = sentToHideArea()

      scenario.enter(launcher, "FP", FOREIGN_FP)
      assert.are.equal(POSTURE.REPOSITIONING, state.state)
      scenario.enter(launcher, "FP", OWN_FP)
      assert.are.equal(POSTURE.REPOSITIONING, state.state)

      scenario.enter(launcher, "HA", OWN_HA)
      assert.are.equal(POSTURE.HIDE, state.state)
    end)

    it("should pass another battery's HA without hiding there", function()
      local launcher, state, scenario = sentToHideArea()

      scenario.enter(launcher, "HA", FOREIGN_HA)

      assert.are.equal(POSTURE.REPOSITIONING, state.state)
    end)

    it("should pass its own HA on the way to RL without stopping or hiding", function()
      local launcher = addUnit("FU1", OWN_FP, 2)
      local transloader = addUnit("RS1", OWN_RL)
      local state = launcherState(POSTURE.STATIC)
      state.stowStartTime = now - 100
      local scenario = buildScenario({
        launcher = launcher, launcherState = state, transloader = transloader,
        transloaderState = transloaderState(POSTURE.STATIC, 8), stockAt = OWN_ATP,
      })
      scenario.tick(15)
      assert.are.equal(POSTURE.REPOSITIONING, state.state)

      scenario.enter(launcher, "HA", OWN_HA)

      assert.are.equal(POSTURE.REPOSITIONING, state.state)
    end)

    it("should still stop at its own FP and HA when it was moved before it recorded where it was going", function()
      local launcher = addUnit("FU1", ON_THE_ROAD, 10)
      local state = launcherState(POSTURE.REPOSITIONING)
      local scenario = buildScenario({ launcher = launcher, launcherState = state })

      scenario.enter(launcher, "FP", OWN_FP)

      assert.are.equal(POSTURE.STATIC, state.state)
    end)
  end)

  describe("a low launcher entering its HA", function()
    it("should be sent back to RL, without recalling its transloader on its way to the ATP, while resupply is possible", function()
      local launcher = addUnit("FU1", ON_THE_ROAD, 2)
      local transloader = addUnit("RS1", ON_THE_ROAD)
      local state = launcherState(POSTURE.REPOSITIONING)
      local scenario = buildScenario({
        launcher = launcher, launcherState = state, transloader = transloader,
        transloaderState = transloaderState(POSTURE.REPOSITIONING, 0), stockAt = OWN_ATP,
      })

      scenario.enter(launcher, "HA", OWN_HA)
      assert.are.equal(POSTURE.STATIC, state.state)

      for _ = 1, 3 do
        scenario.tick(15)
      end

      assert.is_true(wasSentOff(launcher))
      assert.is_false(wasSentOff(transloader))
    end)
  end)
end)
