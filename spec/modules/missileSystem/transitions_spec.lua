---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- Movement runs for real; only the CMO boundary (GameApi) is faked, so the tests read the unit's posture
-- from its state and the orders it was given from the calls that reach CMO.
local stub = require("luassert.stub")
local Transitions = require("src.modules.missileSystem.transitions")
local Movement = require("src.modules.missileSystem.movement")
local GameApi = require("src.utils.gameApi")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("MissileSystem Transitions", function()
  autoRevert(before_each, after_each)

  local STATE = constants.MISSILE_UNIT_POSTURE

  ---@type luassert.spy
  local setUnitStub
  ---@type luassert.spy
  local doctrineStub
  ---CMO units by guid, as GameApi.ScenEdit_GetUnit finds them
  local world

  ---Put a CMO unit into the world
  ---@param name string
  ---@return table
  local function addUnit(name)
    local unit = { name = name, guid = "guid-" .. name, side = "China", dbid = 999999 }
    world[unit.guid] = unit
    return unit
  end

  ---@param unit table
  ---@return integer|nil # Weapon control status last ordered for the unit
  local function wcsOf(unit)
    for i = #doctrineStub.calls, 1, -1 do
      if doctrineStub.calls[i].vals[1].guid == unit.guid then
        return doctrineStub.calls[i].vals[2].weapon_control_status_land
      end
    end
    return nil
  end

  ---@param unit table
  ---@return table|nil # The last SetUnit order sent for the unit
  local function orderOf(unit)
    for i = #setUnitStub.calls, 1, -1 do
      if setUnitStub.calls[i].vals[1].guid == unit.guid then
        return setUnitStub.calls[i].vals[1]
      end
    end
    return nil
  end

  before_each(function()
    world = {}
    setUnitStub = stub(GameApi, "ScenEdit_SetUnit")
    doctrineStub = stub(GameApi, "ScenEdit_SetDoctrine")
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return world[guid] end)
    stub(GameApi, "ScenEdit_CurrentTime").returns(9000)
  end)

  describe("startMove", function()
    it("should mark the unit REPOSITIONING when the move succeeded", function()
      local course = { { latitude = 25, longitude = 121 } }
      local unitState = { name = "U1", state = STATE.STATIC, operationalArea = { name = "OPAREA-1", HA = { { course = course } } } }
      local unit = addUnit("U1")

      local result = Transitions.startMove(unitState, unit, Movement.ORDER.HIDE_AREA)

      assert.are.equal("OK", result.tag)
      assert.are.equal("move_to_hide_area", result.fields.action)
      assert.are.equal(STATE.REPOSITIONING, unitState.state)
      assert.are.same(course, orderOf(unit).course)
    end)

    it("should keep the state and pass the failure through when the move failed", function()
      local unitState = { name = "U1", state = STATE.HIDE, operationalArea = { name = "OPAREA-1", HA = {} } }
      local unit = addUnit("U1")

      local result = Transitions.startMove(unitState, unit, Movement.ORDER.HIDE_AREA)

      assert.are.equal("FAIL", result.tag)
      assert.are.equal("no_positions_available", result.fields.reason)
      assert.are.equal(STATE.HIDE, unitState.state)
      assert.stub(setUnitStub).was_not.called()
    end)
  end)

  describe("arriveAtFiringPoint", function()
    it("should set STATIC and free weapons", function()
      local launcherState = { state = STATE.REPOSITIONING }
      local unit = addUnit("F1")

      Transitions.arriveAtFiringPoint(launcherState, unit, true)

      assert.are.equal(STATE.STATIC, launcherState.state)
      assert.are.equal(constants.WCS.FREE, wcsOf(unit))
      assert.is_true(orderOf(unit).holdposition)
    end)
  end)

  describe("hide", function()
    it("should set HIDE and hold weapons", function()
      local launcherState = { state = STATE.REPOSITIONING }
      local unit = addUnit("F1")

      Transitions.hide(launcherState, unit, false)

      assert.are.equal(STATE.HIDE, launcherState.state)
      assert.are.equal(constants.WCS.HOLD, wcsOf(unit))
      assert.is_false(orderOf(unit).holdposition)
    end)
  end)

  describe("startReload", function()
    it("should set RELOAD, start the clock and hold weapons", function()
      local unitState = { state = STATE.REPOSITIONING }
      local unit = addUnit("F1")

      Transitions.startReload(unitState, unit, true)

      assert.are.equal(STATE.RELOAD, unitState.state)
      assert.are.equal(9000, unitState.reloadStartTime)
      assert.are.equal(constants.WCS.HOLD, wcsOf(unit))
      assert.is_true(orderOf(unit).holdposition)
    end)
  end)

  describe("ensureReloadClock", function()
    it("should start a missing clock", function()
      local unitState = { state = STATE.RELOAD }

      Transitions.ensureReloadClock(unitState)

      assert.are.equal(9000, unitState.reloadStartTime)
    end)

    it("should keep a running clock", function()
      local unitState = { state = STATE.RELOAD, reloadStartTime = 500 }

      Transitions.ensureReloadClock(unitState)

      assert.are.equal(500, unitState.reloadStartTime)
    end)
  end)

  describe("completeReload", function()
    it("should set STATIC and clear the reload clock", function()
      local unitState = { state = STATE.RELOAD, reloadStartTime = 500 }

      Transitions.completeReload(unitState)

      assert.are.equal(STATE.STATIC, unitState.state)
      assert.is_nil(unitState.reloadStartTime)
    end)
  end)

  describe("setStatic", function()
    local systemState

    before_each(function()
      systemState = {
        launchers = { ["FU1"] = { name = "FU1", state = STATE.RELOAD, reloadStartTime = 500 } },
        transloaders = { ["RU1"] = { name = "RU1", state = STATE.REPOSITIONING, reloadStartTime = 600 } }
      }
    end)

    it("should set a launcher static and hold its weapons without moving it in manual mode", function()
      local unit = addUnit("FU1")

      Transitions.setStatic(systemState, unit, false)

      assert.are.equal(STATE.STATIC, systemState.launchers["FU1"].state)
      assert.is_nil(systemState.launchers["FU1"].reloadStartTime)
      assert.are.equal(constants.WCS.HOLD, wcsOf(unit))
      assert.stub(setUnitStub).was_not.called()
    end)

    it("should only set the state in auto mode", function()
      local unit = addUnit("FU1")

      Transitions.setStatic(systemState, unit, true)

      assert.are.equal(STATE.STATIC, systemState.launchers["FU1"].state)
      assert.stub(setUnitStub).was_not.called()
      assert.stub(doctrineStub).was_not.called()
    end)

    it("should set a transloader static", function()
      Transitions.setStatic(systemState, { name = "RU1" }, true)

      assert.are.equal(STATE.STATIC, systemState.transloaders["RU1"].state)
      assert.is_nil(systemState.transloaders["RU1"].reloadStartTime)
    end)

    it("should prefer the launcher when the name is in both maps", function()
      systemState.transloaders["FU1"] = { name = "FU1", state = STATE.REPOSITIONING }

      Transitions.setStatic(systemState, { name = "FU1" }, true)

      assert.are.equal(STATE.STATIC, systemState.launchers["FU1"].state)
      assert.are.equal(STATE.REPOSITIONING, systemState.transloaders["FU1"].state)
    end)

    it("should do nothing for an unknown unit", function()
      Transitions.setStatic(systemState, addUnit("Unknown"), false)

      assert.stub(setUnitStub).was_not.called()
      assert.stub(doctrineStub).was_not.called()
    end)
  end)

  describe("startStow / completeStow", function()
    it("should start a countdown and report it", function()
      local launcherState = {}

      assert.is_true(Transitions.startStow(launcherState))
      assert.are.equal(9000, launcherState.stowStartTime)
    end)

    it("should keep a running countdown", function()
      local launcherState = { stowStartTime = 500 }

      assert.is_false(Transitions.startStow(launcherState))
      assert.are.equal(500, launcherState.stowStartTime)
    end)

    it("should clear the countdown on end", function()
      local launcherState = { stowStartTime = 500 }

      Transitions.completeStow(launcherState)

      assert.is_nil(launcherState.stowStartTime)
    end)
  end)
end)
