---@diagnostic disable: missing-fields, param-type-mismatch
-- Each row: observations in, ordered steps out. Rules never calls CMO, so no stubs are needed.
local Rules = require("src.modules.missileSystem.rules")
local constants = require("src.core.constants")

local STATE = constants.MISSILE_UNIT_POSTURE
local POSITION = constants.POSITION_TYPES
local READINESS = constants.MISSILE_SYSTEM_READINESS
local STEP = Rules.STEP

---Observation function that answers, or fails the test when the rule must not read it
---@param value boolean|nil nil means the rule must not call it
---@return fun(): boolean
local function answer(value)
  return function()
    assert.is_not_nil(value)
    return value --[[@as boolean]]
  end
end

---Copy defaults, then apply overrides
---@param defaults table
---@param overrides table|nil
---@return table
local function buildParams(defaults, overrides)
  local params = {}
  for k, v in pairs(defaults) do
    params[k] = v
  end
  for k, v in pairs(overrides or {}) do
    params[k] = v
  end
  return params
end

---Run each row through evaluate and compare the steps
---@param rows {name: string, params: table, steps: string[]}[]
---@param evaluate fun(params: table): string[]
local function runRows(rows, evaluate)
  for _, row in ipairs(rows) do
    it(row.name, function()
      assert.are.same(row.steps, evaluate(row.params))
    end)
  end
end

describe("MissileSystem Rules", function()
  describe("shouldStayDeployed", function()
    it("should be true for SAM in any case", function()
      assert.is_true(Rules.shouldStayDeployed("sam"))
      assert.is_true(Rules.shouldStayDeployed("SAM"))
    end)

    it("should be false for other systems", function()
      assert.is_false(Rules.shouldStayDeployed("srbm"))
    end)
  end)

  describe("countsAsFiringPointArrival", function()
    it("should return false when launcherState is nil", function()
      assert.is_false(Rules.countsAsFiringPointArrival(nil, true))
    end)

    it("should follow the REPOSITIONING state in auto mode", function()
      assert.is_true(Rules.countsAsFiringPointArrival({ state = STATE.REPOSITIONING }, true))
      assert.is_false(Rules.countsAsFiringPointArrival({ state = STATE.STATIC }, true))
    end)

    it("should always return true in manual mode", function()
      assert.is_true(Rules.countsAsFiringPointArrival({ state = STATE.STATIC }, false))
    end)
  end)

  describe("isDeployed", function()
    local rows = {
      { state = STATE.HIDE, expected = false },
      { state = STATE.RELOAD, expected = false },
      { state = STATE.STATIC, expected = true },
      { state = STATE.REPOSITIONING, expected = true },
    }

    for _, row in ipairs(rows) do
      it("should return " .. tostring(row.expected) .. " for state " .. row.state, function()
        assert.are.equal(row.expected, Rules.isDeployed({ state = row.state }))
      end)
    end
  end)

  describe("evaluateReadiness", function()
    it("should report NOT_HIDDEN for a unit that is not hiding", function()
      assert.are.equal(READINESS.NOT_HIDDEN, Rules.evaluateReadiness({ state = STATE.STATIC }, answer(nil)))
    end)

    it("should report LOW_AMMO for a hiding unit with low ammo", function()
      assert.are.equal(READINESS.LOW_AMMO, Rules.evaluateReadiness({ state = STATE.HIDE }, answer(true)))
    end)

    it("should report READY for a hiding unit with enough ammo", function()
      assert.are.equal(READINESS.READY, Rules.evaluateReadiness({ state = STATE.HIDE }, answer(false)))
    end)
  end)

  describe("canSendToFiringPoint", function()
    local cases = {
      { name = "should send a hiding unit with enough ammo", state = STATE.HIDE, isLowAmmo = false, expected = true },
      { name = "should keep a hiding unit with low ammo", state = STATE.HIDE, isLowAmmo = true, expected = false },
      { name = "should leave a STATIC unit alone", state = STATE.STATIC, expected = false },
      { name = "should leave a REPOSITIONING unit alone", state = STATE.REPOSITIONING, expected = false },
    }
    for _, case in ipairs(cases) do
      it(case.name, function()
        assert.are.equal(case.expected, Rules.canSendToFiringPoint({ state = case.state }, answer(case.isLowAmmo)))
      end)
    end
  end)

  ---Pair with a met launcher FU1 and transloader RS1; overrides are plain values, wrapped into observation functions
  ---@param overrides table|nil launcherState, transloaderState, stock, isTriggeredByLauncher, isLow, isInSameArea, reloadCount, hasCanisterStockAmmo
  ---@return SBJ__ReloadPair
  local function buildPair(overrides)
    local o = buildParams({
      launcherState = STATE.REPOSITIONING,
      transloaderState = STATE.REPOSITIONING,
      stock = 8,
      isTriggeredByLauncher = true,
      isLow = true,
      isInSameArea = true,
      reloadCount = 6,
    }, overrides)
    return {
      launcherState = { name = "FU1", state = o.launcherState },
      transloaderState = { name = "RS1", state = o.transloaderState, weaponCountCurrent = o.stock },
      isTriggeredByLauncher = o.isTriggeredByLauncher,
      isLauncherLowAmmo = answer(o.isLow),
      isInSameReloadArea = answer(o.isInSameArea),
      hasCanisterStockAmmo = answer(o.hasCanisterStockAmmo),
      buildReload = function() return { entries = {}, count = o.reloadCount } end,
    }
  end

  describe("arrival", function()
    local runCtx = { isAuto = true, hideOnEnterHA = true, hideTransloaderOnRLNoMeeting = true }

    describe("FP", function()
      runRows({
        { name = "should arrive when repositioning in auto mode", params = { launcherState = { state = STATE.REPOSITIONING } }, steps = { STEP.ARRIVE_AT_FIRING_POINT } },
        { name = "should do nothing when static in auto mode", params = { launcherState = { state = STATE.STATIC } }, steps = {} },
        { name = "should arrive in manual mode whatever the state", params = { isAuto = false, launcherState = { state = STATE.STATIC } }, steps = { STEP.ARRIVE_AT_FIRING_POINT } },
        { name = "should do nothing for a unit that is not a launcher", params = {}, steps = {} },
        { name = "should pass another battery's FP in auto mode", params = { launcherState = { state = STATE.REPOSITIONING }, isInOwnPosition = false }, steps = {} },
        { name = "should pass its own FP in auto mode when sent elsewhere", params = { launcherState = { state = STATE.REPOSITIONING, destination = "HA" } }, steps = {} },
        { name = "should arrive at its own FP in auto mode when sent there", params = { launcherState = { state = STATE.REPOSITIONING, destination = "FP" } }, steps = { STEP.ARRIVE_AT_FIRING_POINT } },
        { name = "should arrive at any FP in manual mode", params = { isAuto = false, launcherState = { state = STATE.STATIC, destination = "HA" }, isInOwnPosition = false }, steps = { STEP.ARRIVE_AT_FIRING_POINT } },
      }, function(params)
        local observation = params.launcherState and {
          launcherState = params.launcherState,
          isInOwnPosition = answer(params.isInOwnPosition ~= false),
        } or nil
        return Rules.evaluateFiringPointArrival(buildParams(runCtx, { isAuto = params.isAuto ~= false }), observation)
      end)
    end)

    describe("HA", function()
      runRows({
        { name = "should hide a launcher with enough ammo when the policy hides on HA", params = { isLow = false }, steps = { STEP.HIDE_LAUNCHER } },
        { name = "should stop a low launcher that can still resupply, without hiding it", params = { isLow = true }, steps = { STEP.SET_STATIC } },
        { name = "should stop a low launcher whose empty transloader can still restock", params = { isLow = true, pair = { stock = 0, hasCanisterStockAmmo = true } }, steps = { STEP.SET_STATIC } },
        { name = "should stop a low launcher whose transloader has no state", params = { isLow = true, pair = false, hasTransloaderState = false }, steps = { STEP.SET_STATIC } },
        { name = "should hide a low launcher whose transloader is gone", params = { isLow = true, pair = false }, steps = { STEP.HIDE_LAUNCHER } },
        { name = "should hide a low launcher whose transloader and canister stock are empty", params = { isLow = true, pair = { stock = 0, hasCanisterStockAmmo = false } }, steps = { STEP.HIDE_LAUNCHER } },
        { name = "should neither hide nor stop a low launcher in manual mode", params = { isLow = true, isAuto = false, pair = false }, steps = {} },
        { name = "should not hide or read ammo when the policy is off", params = { hideOnEnterHA = false }, steps = {} },
        { name = "should do nothing for a unit that is not a launcher", params = { isLauncher = false }, steps = {} },
        { name = "should pass another battery's HA in auto mode", params = { isLow = false, isInOwnPosition = false }, steps = {} },
        { name = "should pass its own HA in auto mode when sent elsewhere", params = { isLow = true, destination = "RL" }, steps = {} },
        { name = "should hide at its own HA in auto mode when sent there", params = { isLow = false, destination = "HA" }, steps = { STEP.HIDE_LAUNCHER } },
      }, function(params)
        local observation = params.isLauncher ~= false and {
          launcherState = { state = STATE.REPOSITIONING, destination = params.destination },
          isInOwnPosition = answer(params.isInOwnPosition ~= false),
          isLowAmmo = answer(params.isLow),
          hasTransloaderState = params.hasTransloaderState ~= false,
          pair = params.pair ~= false and buildPair(params.pair) or nil,
        } or nil
        local ctx = buildParams(runCtx, { isAuto = params.isAuto ~= false, hideOnEnterHA = params.hideOnEnterHA ~= false })
        return Rules.evaluateHideAreaArrival(ctx, observation)
      end)
    end)

    describe("RL", function()
      local alone = { isTriggeredByLauncher = false, isLow = false }
      runRows({
        { name = "should begin the reload after a meeting", params = {}, steps = { STEP.START_RELOAD } },
        { name = "should begin the reload when the transloader arrives to meet", params = { isTriggeredByLauncher = false }, steps = { STEP.START_RELOAD } },
        { name = "should begin the reload in manual mode whatever the state", params = { isAuto = false, launcherState = STATE.HIDE }, steps = { STEP.START_RELOAD } },
        { name = "should set static when the pair is incomplete", params = { noPair = true }, steps = { STEP.SET_STATIC } },
        { name = "should leave a launcher alone in auto mode when it is not on its way", params = { launcherState = STATE.STATIC, isLow = false }, steps = {} },
        { name = "should leave a launcher passing through in auto mode when it has enough ammo", params = { isLow = false }, steps = {} },
        { name = "should wait at its own RL in auto mode when low and the transloader is empty", params = { stock = 0 }, steps = { STEP.SET_STATIC } },
        { name = "should wait at its own RL in auto mode when low and the transloader is elsewhere", params = { isInSameArea = false }, steps = { STEP.SET_STATIC } },
        { name = "should pass its own RL in auto mode with enough ammo when the pair is incomplete", params = { noPair = true, isLow = false }, steps = {} },
        { name = "should pass another battery's RL in auto mode", params = { isInOwnZone = false }, steps = {} },
        { name = "should let a transloader pass another battery's RL in auto mode", params = buildParams(alone, { isInOwnZone = false }), steps = {} },
        { name = "should not tell own zones apart in manual mode", params = { isAuto = false, isInOwnZone = false, isInSameArea = false }, steps = { STEP.SET_STATIC } },
        { name = "should set a launcher static when it does not meet in manual mode", params = { isAuto = false, isLow = false }, steps = { STEP.SET_STATIC } },
        { name = "should set static and hide the transloader when its launcher has ammo", params = alone, steps = { STEP.SET_STATIC, STEP.HIDE_UNMET_TRANSLOADER } },
        { name = "should not hide when the policy is off", params = buildParams(alone, { hideTransloaderOnRLNoMeeting = false }), steps = { STEP.SET_STATIC } },
        { name = "should hold the transloader instead of hiding it when the paired launcher is low", params = buildParams(alone, { isLow = true, isInSameArea = false }), steps = { STEP.SET_STATIC, STEP.HOLD_UNMET_TRANSLOADER } },
        { name = "should hold the transloader for a low launcher even when the hide policy is off", params = buildParams(alone, { isLow = true, isInSameArea = false, hideTransloaderOnRLNoMeeting = false }), steps = { STEP.SET_STATIC, STEP.HOLD_UNMET_TRANSLOADER } },
        { name = "should hold the transloader for a low launcher in manual mode", params = buildParams(alone, { isAuto = false, isLow = true, isInSameArea = false }), steps = { STEP.SET_STATIC, STEP.HOLD_UNMET_TRANSLOADER } },
        { name = "should not hold the launcher itself when it arrives low before its transloader", params = { isInSameArea = false }, steps = { STEP.SET_STATIC } },
        { name = "should not hold a transloader passing another battery's RL in auto mode", params = buildParams(alone, { isLow = true, isInSameArea = false, isInOwnZone = false }), steps = {} },
        { name = "should not hide a transloader when the launcher arrives", params = buildParams(alone, { isAuto = false, isTriggeredByLauncher = true }), steps = { STEP.SET_STATIC } },
      }, function(params)
        local ctx = buildParams(runCtx, {
          isAuto = params.isAuto ~= false,
          hideTransloaderOnRLNoMeeting = params.hideTransloaderOnRLNoMeeting ~= false,
        })
        return Rules.evaluateReloadPointArrival(ctx, {
          isLauncher = params.isTriggeredByLauncher ~= false,
          isLowAmmo = answer(params.isLow ~= false),
          isInOwnReloadPoint = answer(params.isInOwnZone ~= false),
          pair = not params.noPair and buildPair(params) or nil,
        })
      end)
    end)

    describe("ATP", function()
      runRows({
        { name = "should begin the transload after meeting its canister stock", params = { isInSameAmmunitionTransferPoint = true }, steps = { STEP.START_TRANSLOAD } },
        { name = "should set static when not at its canister stock", params = { isInSameAmmunitionTransferPoint = false }, steps = { STEP.SET_STATIC } },
        { name = "should pass an ATP in auto mode while it still carries missiles", params = { stock = 2 }, steps = {} },
        { name = "should set static in manual mode while it still carries missiles", params = { isAuto = false, stock = 2 }, steps = { STEP.SET_STATIC } },
        { name = "should pass another battery's ATP in auto mode", params = { isInOwnZone = false, isInSameAmmunitionTransferPoint = false }, steps = {} },
        { name = "should set static in auto mode when not on its way", params = { state = STATE.STATIC }, steps = { STEP.SET_STATIC } },
        { name = "should leave a launcher passing through in auto mode", params = { isTransloader = false }, steps = {} },
        { name = "should set a launcher static in manual mode", params = { isAuto = false, isTransloader = false }, steps = { STEP.SET_STATIC } },
      }, function(params)
        local o = buildParams({ state = STATE.REPOSITIONING, stock = 0, isTransloader = true, isAuto = true }, params)
        local observation = o.isTransloader and {
          transloaderState = { state = o.state, weaponCountCurrent = o.stock },
          isInSameAmmunitionTransferPoint = answer(o.isInSameAmmunitionTransferPoint),
          isInOwnAmmunitionTransferPoint = answer(o.isInOwnZone ~= false),
        } or nil
        return Rules.evaluateAmmunitionTransferPointArrival(buildParams(runCtx, { isAuto = o.isAuto }), observation)
      end)
    end)
  end)

  describe("evaluateLauncherTick", function()
    ---Run context plus launcher observation, with its pair unless params.pair is false
    ---@param params table state, isAuto, isLow, stowStartTime, reloadStartTime, shouldStayDeployed, hasTransloaderState, pair (overrides or false)
    local function buildTickCtx(params)
      local o = buildParams({
        state = STATE.STATIC,
        isAuto = true,
        currentTime = 10000,
        shouldStayDeployed = false,
        hasTransloaderState = true,
      }, params)
      local pair = params.pair ~= false and buildPair(buildParams({ launcherState = o.state }, params.pair)) or nil
      return Rules.evaluateLauncherTick({
        isAuto = o.isAuto,
        stowTimeSec = 600,
        reloadTimeSec = 1800,
        shouldStayDeployed = o.shouldStayDeployed,
      }, {
        launcherState = { state = o.state, stowStartTime = o.stowStartTime, reloadStartTime = o.reloadStartTime },
        currentTime = o.currentTime,
        hasTransloaderState = o.hasTransloaderState,
        isLowAmmo = answer(o.isLow),
        isInOwnReloadPoint = answer(o.isAtReloadPoint or false),
        pair = pair,
      })
    end

    describe("STATIC", function()
      local sendToReloadPoint = {
        STEP.UNHIDE_TRANSLOADER,
        STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT,
        STEP.MOVE_TO_RELOAD_POINT,
        STEP.COMPLETE_STOW,
      }
      local stowed = 10000 - 600
      local idle = { transloaderState = STATE.HIDE }
      runRows({
        { name = "should do nothing with enough ammo and no countdown", params = { isLow = false }, steps = {} },
        { name = "should begin the stow countdown when low", params = { isLow = true }, steps = { STEP.START_STOW } },
        { name = "should wait without reading ammo while the countdown runs", params = { stowStartTime = stowed + 1 }, steps = {} },
        { name = "should move to HA with enough ammo once stowed", params = { isLow = false, stowStartTime = stowed }, steps = { STEP.MOVE_TO_HIDE_AREA, STEP.COMPLETE_STOW } },
        { name = "should move with its idle transloader to RL when low once stowed", params = { isLow = true, stowStartTime = stowed, pair = idle }, steps = sendToReloadPoint },
        { name = "should move to RL alone when its transloader is on its way", params = { isLow = true, stowStartTime = stowed }, steps = { STEP.MOVE_TO_RELOAD_POINT, STEP.COMPLETE_STOW } },
        { name = "should move to HA instead of RL when low once stowed but its transloader is gone", params = { isLow = true, stowStartTime = stowed, pair = false }, steps = { STEP.MOVE_TO_HIDE_AREA, STEP.COMPLETE_STOW } },
        { name = "should move to HA instead of RL when its transloader and canister stock are empty", params = { isLow = true, stowStartTime = stowed, pair = { stock = 0, hasCanisterStockAmmo = false } }, steps = { STEP.MOVE_TO_HIDE_AREA, STEP.COMPLETE_STOW } },
        { name = "should not begin the stow countdown when low but its transloader is gone", params = { isLow = true, pair = false }, steps = {} },
        { name = "should move SAM back to FP when low once stowed but its transloader is gone", params = { isLow = true, shouldStayDeployed = true, stowStartTime = stowed, pair = false }, steps = { STEP.MOVE_TO_FIRING_POINT, STEP.COMPLETE_STOW } },
        { name = "should warn and still move to RL when the transloader has no state", params = { isLow = true, stowStartTime = stowed, pair = false, hasTransloaderState = false }, steps = { STEP.WARN_TRANSLOADER_STATE_NOT_FOUND, STEP.MOVE_TO_RELOAD_POINT, STEP.COMPLETE_STOW } },
        { name = "should begin the stow countdown for SAM when low", params = { isLow = true, shouldStayDeployed = true }, steps = { STEP.START_STOW } },
        { name = "should wait out the stow time for SAM before RL", params = { isLow = true, shouldStayDeployed = true, stowStartTime = stowed + 1 }, steps = {} },
        { name = "should move SAM with its transloader to RL when low once stowed", params = { isLow = true, shouldStayDeployed = true, stowStartTime = stowed, pair = idle }, steps = sendToReloadPoint },
        { name = "should do nothing in manual mode", params = { isAuto = false, stowStartTime = stowed }, steps = {} },
      }, buildTickCtx)

      describe("waiting low at its own RL", function()
        local waiting = { isLow = true, isAtReloadPoint = true, pair = { isInSameArea = false } }
        runRows({
          { name = "should begin the reload when its loaded transloader stands in the same zone", params = buildParams(waiting, { pair = {} }), steps = { STEP.START_RELOAD, STEP.COMPLETE_STOW } },
          { name = "should begin the stow countdown as its retry timer", params = waiting, steps = { STEP.START_STOW } },
          { name = "should wait without reading ammo while the countdown runs", params = buildParams(waiting, { isLow = nil, stowStartTime = stowed + 1 }), steps = {} },
          { name = "should send for an idle transloader without moving itself", params = buildParams(waiting, { stowStartTime = stowed, pair = { isInSameArea = false, transloaderState = STATE.HIDE } }), steps = { STEP.UNHIDE_TRANSLOADER, STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT, STEP.COMPLETE_STOW } },
          { name = "should send for a loaded transloader standing elsewhere", params = buildParams(waiting, { stowStartTime = stowed, pair = { isInSameArea = false, transloaderState = STATE.STATIC } }), steps = { STEP.UNHIDE_TRANSLOADER, STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT, STEP.COMPLETE_STOW } },
          { name = "should leave a transloader that is on its way", params = buildParams(waiting, { stowStartTime = stowed }), steps = { STEP.COMPLETE_STOW } },
          { name = "should leave a transloader that is transloading", params = buildParams(waiting, { stowStartTime = stowed, pair = { isInSameArea = false, transloaderState = STATE.RELOAD, stock = 0, hasCanisterStockAmmo = true } }), steps = { STEP.COMPLETE_STOW } },
          { name = "should leave an empty transloader to its own trip to ATP", params = buildParams(waiting, { stowStartTime = stowed, pair = { stock = 0, transloaderState = STATE.STATIC, hasCanisterStockAmmo = true } }), steps = { STEP.COMPLETE_STOW } },
          { name = "should only warn when the transloader has no state", params = buildParams(waiting, { stowStartTime = stowed, pair = false, hasTransloaderState = false }), steps = { STEP.WARN_TRANSLOADER_STATE_NOT_FOUND, STEP.COMPLETE_STOW } },
          { name = "should move to HA at once when the transloader is gone", params = buildParams(waiting, { pair = false }), steps = { STEP.MOVE_TO_HIDE_AREA, STEP.COMPLETE_STOW } },
          { name = "should move to HA at once when its transloader and canister stock are empty", params = buildParams(waiting, { pair = { isInSameArea = false, stock = 0, hasCanisterStockAmmo = false } }), steps = { STEP.MOVE_TO_HIDE_AREA, STEP.COMPLETE_STOW } },
          { name = "should move SAM back to FP at once when the transloader is gone", params = buildParams(waiting, { pair = false, shouldStayDeployed = true }), steps = { STEP.MOVE_TO_FIRING_POINT, STEP.COMPLETE_STOW } },
        }, buildTickCtx)
      end)
    end)

    describe("RELOAD", function()
      local ready = { state = STATE.RELOAD, reloadStartTime = 10000 - 1800 }
      runRows({
        { name = "should only keep the clock running before the reload time", params = buildParams(ready, { reloadStartTime = 10000 - 1799 }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should only keep the clock running when the clock has not started", params = { state = STATE.RELOAD }, steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should cancel and move to HA when its transloader is gone", params = buildParams(ready, { pair = false }), steps = { STEP.CANCEL_RELOAD, STEP.MOVE_TO_HIDE_AREA } },
        { name = "should cancel and move SAM back to FP when its transloader is gone", params = buildParams(ready, { pair = false, shouldStayDeployed = true }), steps = { STEP.CANCEL_RELOAD, STEP.MOVE_TO_FIRING_POINT } },
        { name = "should not finish when its transloader has no state", params = buildParams(ready, { pair = false, hasTransloaderState = false }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should not finish or cancel without its transloader in manual mode", params = buildParams(ready, { pair = false, isAuto = false }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should not finish without a meeting", params = buildParams(ready, { pair = { isInSameArea = false } }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should not finish when no longer low", params = buildParams(ready, { pair = { isLow = false } }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should finish, hide the transloader and move to HA", params = ready, steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_RELOAD, STEP.HIDE_TRANSLOADER_AFTER_RELOAD, STEP.MOVE_TO_HIDE_AREA } },
        { name = "should not hide a transloader the reload empties exactly", params = buildParams(ready, { pair = { stock = 6, reloadCount = 6 } }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_RELOAD, STEP.MOVE_TO_HIDE_AREA } },
        { name = "should hide a transloader one missile left after the reload", params = buildParams(ready, { pair = { stock = 7, reloadCount = 6 } }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_RELOAD, STEP.HIDE_TRANSLOADER_AFTER_RELOAD, STEP.MOVE_TO_HIDE_AREA } },
        { name = "should move SAM back to FP", params = buildParams(ready, { shouldStayDeployed = true }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_RELOAD, STEP.HIDE_TRANSLOADER_AFTER_RELOAD, STEP.MOVE_TO_FIRING_POINT } },
        { name = "should only finish in manual mode", params = buildParams(ready, { isAuto = false }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_RELOAD } },
      }, buildTickCtx)
    end)

    runRows({
      { name = "should do nothing while repositioning", params = { state = STATE.REPOSITIONING, stowStartTime = 0 }, steps = {} },
      { name = "should do nothing while hiding", params = { state = STATE.HIDE }, steps = {} },
    }, buildTickCtx)
  end)

  describe("evaluateTransloaderTick", function()
    ---Run context plus transloader observation; its canister stock is tracked unless params.hasCanisterStockState is false
    ---@param params table state, isAuto, stock, reloadStartTime, isInReloadArea, isInSameAmmunitionTransferPoint, hasCanisterStockState, hasCanisterStockAmmo
    local function buildTickCtx(params)
      local o = buildParams({ state = STATE.STATIC, isAuto = true, stock = 0, hasCanisterStockState = true, hasCanisterStockAmmo = true }, params)
      return Rules.evaluateTransloaderTick({
        isAuto = o.isAuto,
        stowTimeSec = 600,
        reloadTimeSec = 1800,
        shouldStayDeployed = false,
      }, {
        transloaderState = { state = o.state, weaponCountCurrent = o.stock, reloadStartTime = o.reloadStartTime },
        currentTime = 10000,
        hasCanisterStockState = o.hasCanisterStockState,
        isInReloadArea = answer(o.isInReloadArea),
        isInSameAmmunitionTransferPoint = answer(o.isInSameAmmunitionTransferPoint),
        hasCanisterStockAmmo = answer(o.hasCanisterStockAmmo),
      })
    end

    describe("STATIC", function()
      runRows({
        { name = "should move an empty unit in an RL zone to ATP", params = { isInSameAmmunitionTransferPoint = false, isInReloadArea = true }, steps = { STEP.MOVE_TO_AMMUNITION_TRANSFER_POINT } },
        { name = "should keep a unit that still carries missiles", params = { stock = 4 }, steps = {} },
        { name = "should hide an empty unit in an RL zone instead of sending it to a canister stock that is gone or empty", params = { hasCanisterStockAmmo = false, isInReloadArea = true }, steps = { STEP.HIDE_EMPTY_TRANSLOADER } },
        { name = "should send an empty unit outside its RL zones back to RL when its canister stock is gone or empty", params = { hasCanisterStockAmmo = false, isInReloadArea = false }, steps = { STEP.RECALL_TO_RELOAD_POINT } },
        { name = "should keep a unit outside its RL zones", params = { isInSameAmmunitionTransferPoint = false, isInReloadArea = false }, steps = {} },
        { name = "should begin the transload once its canister stock stands in the same ATP zone", params = { isInSameAmmunitionTransferPoint = true }, steps = { STEP.START_TRANSLOAD } },
        { name = "should do nothing in manual mode", params = { isAuto = false }, steps = {} },
      }, buildTickCtx)
    end)

    describe("RELOAD", function()
      local ready = { state = STATE.RELOAD, reloadStartTime = 10000 - 1800, isInSameAmmunitionTransferPoint = true }
      runRows({
        { name = "should only keep the clock running before the reload time", params = buildParams(ready, { reloadStartTime = 10000 - 1799 }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should not finish without a meeting", params = buildParams(ready, { isInSameAmmunitionTransferPoint = false }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should not finish when it carries missiles", params = buildParams(ready, { stock = 2 }), steps = { STEP.ENSURE_RELOAD_CLOCK } },
        { name = "should fail when the canister stock has no state", params = buildParams(ready, { hasCanisterStockState = false }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.FAIL_CANISTER_STOCK_STATE_NOT_FOUND } },
        { name = "should finish and recall to RL", params = ready, steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_TRANSLOAD, STEP.RECALL_TO_RELOAD_POINT } },
        { name = "should only finish in manual mode", params = buildParams(ready, { isAuto = false }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_TRANSLOAD } },
        { name = "should cancel and drive back to RL when its canister stock is gone or empty", params = buildParams(ready, { hasCanisterStockAmmo = false }), steps = { STEP.CANCEL_RELOAD, STEP.RECALL_TO_RELOAD_POINT } },
        { name = "should not cancel in manual mode", params = buildParams(ready, { isAuto = false, hasCanisterStockAmmo = false }), steps = { STEP.ENSURE_RELOAD_CLOCK, STEP.COMPLETE_TRANSLOAD } },
      }, buildTickCtx)
    end)

    it("should do nothing while repositioning", function()
      assert.are.same({}, buildTickCtx({ state = STATE.REPOSITIONING }))
    end)
  end)
end)
