local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local Utils = require("src.utils.utils")
local Ammo = require("src.modules.missileSystem.ammo")
local Meeting = require("src.modules.missileSystem.meeting")
local Movement = require("src.modules.missileSystem.movement")
local Concealment = require("src.modules.missileSystem.concealment")
local Rules = require("src.modules.missileSystem.rules")
local Shared = require("src.modules.missileSystem.shared")
local Transitions = require("src.modules.missileSystem.transitions")

local Cycle = {}

local STEP = Rules.STEP
local ORDER = Movement.ORDER

---@param order SBJ__MoveOrder
---@return fun(tickCtx: SBJ__LauncherTickContext): SBJ__LogResult
local function departLauncher(order)
  return function(tickCtx)
    return Transitions.startMove(tickCtx.launcherState, tickCtx.launcher, order)
  end
end

---@type table<string, fun(tickCtx: SBJ__LauncherTickContext, observation: SBJ__LauncherTickObservation): SBJ__LogResult|nil>
local LAUNCHER_STEPS = {
  [STEP.START_STOW] = function(tickCtx)
    local launcherState = tickCtx.launcherState
    Transitions.startStow(launcherState)
    return {
      tag = "OK",
      fields = {
        unit = launcherState.name,
        action = "stow_countdown_started",
        startedAt = launcherState.stowStartTime
      }
    }
  end,

  [STEP.COMPLETE_STOW] = function(tickCtx)
    Transitions.completeStow(tickCtx.launcherState)
  end,

  [STEP.MOVE_TO_HIDE_AREA] = departLauncher(ORDER.HIDE_AREA),

  [STEP.START_RELOAD] = function(tickCtx)
    local launcherState = tickCtx.launcherState
    Transitions.startReload(launcherState, tickCtx.launcher, tickCtx.runCtx.isAuto)
    return { tag = "OK", fields = { unit = launcherState.name, action = "reload_started", state = "RELOAD" } }
  end,

  [STEP.UNHIDE_TRANSLOADER] = function(tickCtx, observation)
    local success, errorFields = Concealment.moveFromHideArea(observation.pair.transloaderState, observation.pair.transloader)
    if not success then
      return {
        tag = "WARN",
        fields = LogFormat.merge({
          unit = observation.pair.transloaderState.name,
          action = "unload_from_hide_area"
        }, errorFields)
      }
    end
  end,

  [STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT] = function(tickCtx, observation)
    return Transitions.startMove(observation.pair.transloaderState, observation.pair.transloader, ORDER.TRANSLOADER_VIA_WHRL)
  end,

  [STEP.WARN_TRANSLOADER_STATE_NOT_FOUND] = function(tickCtx)
    return {
      tag = "WARN",
      fields = {
        unit = tickCtx.launcherDescriptor.transloader,
        action = ORDER.TRANSLOADER_VIA_WHRL.action,
        reason = "transloader_state_not_found"
      }
    }
  end,

  [STEP.MOVE_TO_RELOAD_POINT] = departLauncher(ORDER.RELOAD_POINT),

  [STEP.ENSURE_RELOAD_CLOCK] = function(tickCtx)
    Transitions.ensureReloadClock(tickCtx.launcherState)
  end,

  [STEP.COMPLETE_RELOAD] = function(tickCtx, observation)
    local loaded = Ammo.reloadLauncher(observation.pair.transloaderState, observation.pair.buildReload())
    Transitions.completeReload(tickCtx.launcherState)
    return {
      tag = "OK",
      fields = {
        unit = tickCtx.launcherState.name,
        action = "missile_reload_finished",
        loaded = loaded
      }
    }
  end,

  [STEP.CANCEL_RELOAD] = function(tickCtx)
    Transitions.completeReload(tickCtx.launcherState)
    return {
      tag = "WARN",
      fields = { unit = tickCtx.launcherState.name, action = "missile_reload_cancelled", reason = "no_resupply" }
    }
  end,

  [STEP.HIDE_TRANSLOADER_AFTER_RELOAD] = function(tickCtx, observation)
    local success, errorFields = Concealment.hideUnit(observation.pair.transloaderState, observation.pair.transloader)
    if not success then
      return {
        tag = "WARN",
        fields = LogFormat.merge({
          unit = observation.pair.transloaderState.name,
          action = "hide_transloader"
        }, errorFields)
      }
    end
  end,

  [STEP.MOVE_TO_FIRING_POINT] = departLauncher(ORDER.FIRING_POINT),
}

---@type table<string, fun(tickCtx: SBJ__TransloaderTickContext, observation: SBJ__TransloaderTickObservation): SBJ__LogResult|nil>
local TRANSLOADER_STEPS = {
  [STEP.MOVE_TO_AMMUNITION_TRANSFER_POINT] = function(tickCtx)
    return Transitions.startMove(tickCtx.transloaderState, tickCtx.transloader, ORDER.AMMUNITION_TRANSFER_POINT)
  end,

  [STEP.START_TRANSLOAD] = function(tickCtx)
    local transloaderState = tickCtx.transloaderState
    Transitions.startReload(transloaderState, tickCtx.transloader, tickCtx.runCtx.isAuto)
    return { tag = "OK", fields = { unit = transloaderState.name, action = "transload_started", state = "RELOAD" } }
  end,

  [STEP.ENSURE_RELOAD_CLOCK] = function(tickCtx)
    Transitions.ensureReloadClock(tickCtx.transloaderState)
  end,

  [STEP.FAIL_CANISTER_STOCK_STATE_NOT_FOUND] = function(tickCtx)
    return {
      tag = "FAIL",
      fields = {
        unit = tickCtx.transloaderState.name,
        action = "ammo_transload_finished",
        reason = "canister_stock_state_not_found"
      }
    }
  end,

  [STEP.COMPLETE_TRANSLOAD] = function(tickCtx)
    local transloaderState = tickCtx.transloaderState
    local weaponCountBefore = transloaderState.weaponCountCurrent
    local beforeCanisterStock = tickCtx.canisterStockState.weaponCountCurrent
    Ammo.transferCanisters(transloaderState, tickCtx.canisterStockState, tickCtx.transloaderDescriptor.weaponCountDefault)
    Transitions.completeReload(transloaderState)
    return {
      tag = "OK",
      fields = {
        unit = transloaderState.name,
        action = "ammo_transload_finished",
        transferred = transloaderState.weaponCountCurrent - weaponCountBefore,
        canisterStockBefore = beforeCanisterStock,
        canisterStockAfter = tickCtx.canisterStockState.weaponCountCurrent
      }
    }
  end,

  [STEP.RECALL_TO_RELOAD_POINT] = function(tickCtx)
    return Transitions.startMove(tickCtx.transloaderState, tickCtx.transloader, ORDER.TRANSLOADER_RECALL)
  end,

  [STEP.CANCEL_RELOAD] = function(tickCtx)
    Transitions.completeReload(tickCtx.transloaderState)
    return {
      tag = "WARN",
      fields = { unit = tickCtx.transloaderState.name, action = "ammo_transload_cancelled", reason = "no_canister_stock" }
    }
  end,

  [STEP.HIDE_EMPTY_TRANSLOADER] = function(tickCtx)
    local transloaderState = tickCtx.transloaderState
    Transitions.hide(transloaderState, tickCtx.transloader, tickCtx.runCtx.isAuto)
    local success, errorFields = Concealment.hideUnit(transloaderState, tickCtx.transloader)
    if not success then
      return {
        tag = "WARN",
        fields = LogFormat.merge({ unit = transloaderState.name, action = "hide_transloader" }, errorFields)
      }
    end

    return { tag = "OK", fields = { unit = transloaderState.name, action = "transloader_concealed", ammoStatus = "no_resupply" } }
  end,
}

---@param systemState SBJ__MissileSystemState
---@param systemConfig SBJ__MissileSystemConfig
---@param runCtx SBJ__CycleRunContext
---@param launcherState SBJ__LauncherState Its config descriptor must exist
---@param launcher CMO__Unit
---@return SBJ__LogResult[] results Collected structured results
local function processLauncher(systemState, systemConfig, runCtx, launcherState, launcher)
  local launcherDescriptor = systemConfig.launchers[launcherState.name]
  ---@type SBJ__LauncherTickContext
  local tickCtx = {
    launcherState = launcherState,
    launcherDescriptor = launcherDescriptor,
    launcher = launcher,
    runCtx = runCtx,
  }
  ---@type SBJ__LauncherTickObservation
  local observation = {
    launcherState = launcherState,
    currentTime = GameApi.ScenEdit_CurrentTime(),
    hasTransloaderState = systemState.transloaders[launcherDescriptor.transloader] ~= nil,
    isLowAmmo = function()
      return Ammo.isLowAmmo(launcher, launcherDescriptor.ammoThreshold, launcherDescriptor.weaponDBID)
    end,
    isInOwnReloadPoint = function()
      return Meeting.findReloadArea(launcher, launcherState.operationalArea) ~= nil
    end,
    pair = Meeting.resolveReloadPair(systemConfig, systemState, launcher),
  }

  return Shared.executeSteps(Rules.evaluateLauncherTick(runCtx, observation), LAUNCHER_STEPS, tickCtx, observation)
end

---@param systemState SBJ__MissileSystemState
---@param systemConfig SBJ__MissileSystemConfig
---@param runCtx SBJ__CycleRunContext
---@param transloaderState SBJ__TransloaderState Its config descriptor must exist
---@param transloader CMO__Unit
---@return SBJ__LogResult[] results Collected structured results
local function processTransloader(systemState, systemConfig, runCtx, transloaderState, transloader)
  local transloaderDescriptor = systemConfig.transloaders[transloaderState.name]
  local canisterStockState = systemState.canisterStocks[transloaderDescriptor.canisterStock]
  ---@type SBJ__TransloaderTickContext
  local tickCtx = {
    transloaderState = transloaderState,
    transloaderDescriptor = transloaderDescriptor,
    transloader = transloader,
    canisterStockState = canisterStockState,
    runCtx = runCtx,
  }
  ---@type SBJ__TransloaderTickObservation
  local observation = {
    transloaderState = transloaderState,
    currentTime = GameApi.ScenEdit_CurrentTime(),
    hasCanisterStockState = canisterStockState ~= nil,
    isInReloadArea = function()
      return Meeting.findReloadArea(transloader, transloaderState.operationalArea) ~= nil
    end,
    isInSameAmmunitionTransferPoint = function()
      return Meeting.isInSameAmmunitionTransferPoint(transloaderDescriptor, transloaderState, transloader)
    end,
    hasCanisterStockAmmo = function()
      return Meeting.hasCanisterStockAmmo(transloaderDescriptor, canisterStockState, transloader.side)
    end,
  }

  return Shared.executeSteps(Rules.evaluateTransloaderTick(runCtx, observation), TRANSLOADER_STEPS, tickCtx, observation)
end

---@param unitName string
---@return SBJ__LogResult
local function buildDescriptorNotFound(unitName)
  return { tag = "WARN", fields = { unit = unitName, action = "reload_cycle", reason = "descriptor_not_found" } }
end

---Process missile-system reload cycles and return structured results
---@param systemState SBJ__MissileSystemState
---@param systemConfig SBJ__MissileSystemConfig
---@param isAuto boolean
---@param sideName string
---@return SBJ__LogResult[] results Collected structured results
function Cycle.process(systemState, systemConfig, isAuto, sideName)
  ---@type SBJ__CycleRunContext
  local runCtx = {
    isAuto = isAuto,
    stowTimeSec = systemConfig.stowTime,
    reloadTimeSec = systemConfig.reloadTime,
    shouldStayDeployed = Rules.shouldStayDeployed(systemState.name),
  }
  local results = {}
  for name, launcherState in pairs(systemState.launchers) do
    local descriptor = systemConfig.launchers[name]
    local launcher = descriptor and GameApi.ScenEdit_GetUnit(name, sideName)
    if not descriptor then
      table.insert(results, buildDescriptorNotFound(name))
    elseif launcher then
      Utils.addAll(results, processLauncher(systemState, systemConfig, runCtx, launcherState, launcher))
    end
  end

  for name, transloaderState in pairs(systemState.transloaders) do
    local descriptor = systemConfig.transloaders[name]
    local transloader = descriptor and GameApi.ScenEdit_GetUnit(name, sideName)
    if not descriptor then
      table.insert(results, buildDescriptorNotFound(name))
    elseif transloader then
      Utils.addAll(results, processTransloader(systemState, systemConfig, runCtx, transloaderState, transloader))
    end
  end

  return results
end

return Cycle
