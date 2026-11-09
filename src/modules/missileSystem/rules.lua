local constants = require("src.core.constants")

local Rules = {}

local STATE = constants.MISSILE_UNIT_POSTURE

Rules.STEP = {
  ARRIVE_AT_FIRING_POINT = "arriveAtFiringPoint",
  HIDE_LAUNCHER = "hideLauncher",
  START_RELOAD = "startReload",
  STOP_IN_MANUAL_MODE = "stopInManualMode",
  HIDE_UNMET_TRANSLOADER = "hideUnmetTransloader",
  START_TRANSLOAD = "startTransload",
  STOP = "stop",
  START_STOW = "startStow",
  COMPLETE_STOW = "completeStow",
  MOVE_TO_HIDE_AREA = "moveToHideArea",
  UNHIDE_TRANSLOADER = "unhideTransloader",
  MOVE_TRANSLOADER_TO_RELOAD_POINT = "moveTransloaderToReloadPoint",
  WARN_TRANSLOADER_NOT_FOUND = "warnTransloaderNotFound",
  WARN_TRANSLOADER_STATE_NOT_FOUND = "warnTransloaderStateNotFound",
  MOVE_TO_RELOAD_POINT = "moveToReloadPoint",
  ENSURE_RELOAD_CLOCK = "ensureReloadClock",
  COMPLETE_RELOAD = "completeReload",
  HIDE_TRANSLOADER_AFTER_RELOAD = "hideTransloaderAfterReload",
  MOVE_TO_FIRING_POINT = "moveToFiringPoint",
  MOVE_TO_AMMUNITION_TRANSFER_POINT = "moveToAmmunitionTransferPoint",
  COMPLETE_TRANSLOAD = "completeTransload",
  FAIL_CANISTER_STOCK_STATE_NOT_FOUND = "failCanisterStockStateNotFound",
  RECALL_TO_RELOAD_POINT = "recallToReloadPoint",
}

local STEP = Rules.STEP

local DEPLOYED_STATES = {
  [STATE.STATIC] = true,
  [STATE.REPOSITIONING] = true
}

---Whether a missile system keeps its launchers on station after firing
---@param missileSystemType string Missile system name in any case (e.g., "SAM", "sam")
---@return boolean # Whether the system stays deployed
function Rules.shouldStayDeployed(missileSystemType)
  return string.lower(missileSystemType) == constants.MISSILE_SYSTEM_TYPES.SAM
end

---Whether a launcher entering its firing point counts as arriving: REPOSITIONING in auto mode, any tracked state in manual mode
---@param launcherState SBJ__LauncherState|nil
---@param isAuto boolean
---@return boolean
function Rules.countsAsFiringPointArrival(launcherState, isAuto)
  if not launcherState then
    return false
  end

  if isAuto then
    return launcherState.state == STATE.REPOSITIONING
  end

  return true
end

---Whether a launcher stands still at its position, ready to fire once at FP
---@param launcherState SBJ__LauncherState
---@return boolean # True if the unit is STATIC
function Rules.isInPosition(launcherState)
  return launcherState.state == STATE.STATIC
end

---Whether a launcher is out of its hide area, so an aborted fire task has to stow it back
---@param launcherState SBJ__LauncherState
---@return boolean # True if the unit is STATIC or REPOSITIONING
function Rules.isDeployed(launcherState)
  return DEPLOYED_STATES[launcherState.state] == true
end

---Evaluate whether a tracked, present launcher can take a fire support task
---@param launcherState SBJ__LauncherState
---@param isLowAmmo fun(): boolean Called only for a hiding unit
---@return missileSystemReadiness
function Rules.evaluateReadiness(launcherState, isLowAmmo)
  local readiness = constants.MISSILE_SYSTEM_READINESS

  if launcherState.state ~= STATE.HIDE then
    return readiness.NOT_HIDDEN
  end

  if isLowAmmo() then
    return readiness.LOW_AMMO
  end

  return readiness.READY
end

---Whether a fire support plan may send a launcher to its firing point
---@param launcherState SBJ__LauncherState
---@param isLowAmmo fun(): boolean Called only for a hiding unit, as in evaluateReadiness
---@return boolean # True if the unit leaves its hide area
function Rules.canSendToFiringPoint(launcherState, isLowAmmo)
  return launcherState.state == STATE.HIDE and not isLowAmmo()
end

---@param startTime number|nil
---@param currentTime number
---@return number|nil
local function calculateElapsedSec(startTime, currentTime)
  return startTime and currentTime - startTime
end

---@param state integer
---@param isAuto boolean
---@return boolean # True in manual mode, or when REPOSITIONING or RELOAD in auto mode
local function canMeet(state, isAuto)
  if not isAuto then
    return true
  end

  return state == STATE.REPOSITIONING or state == STATE.RELOAD
end

---@param pair SBJ__ReloadPair
---@param isAuto boolean
---@return boolean # True if the reload may start or finish
local function hasMetTransloader(pair, isAuto)
  local triggeringState = pair.isTriggeredByLauncher and pair.launcherState or pair.transloaderState

  return canMeet(triggeringState.state, isAuto)
      and pair.isLauncherLowAmmo()
      and pair.transloaderState.weaponCountCurrent > 0
      and pair.isInSameReloadArea()
end

---@param transloaderState SBJ__TransloaderState
---@param isAuto boolean
---@param isInSameAmmunitionTransferPoint fun(): boolean
---@return boolean # True if the transload may start or finish
local function hasMetCanisterStock(transloaderState, isAuto, isInSameAmmunitionTransferPoint)
  return canMeet(transloaderState.state, isAuto)
      and transloaderState.weaponCountCurrent == 0
      and isInSameAmmunitionTransferPoint()
end

---Evaluate the steps for a unit entering its firing point
---@param runCtx SBJ__ArrivalRunContext
---@param launcherState SBJ__LauncherState|nil Nil when the unit is a transloader
---@return string[] steps
function Rules.evaluateFiringPointArrival(runCtx, launcherState)
  if Rules.countsAsFiringPointArrival(launcherState, runCtx.isAuto) then
    return { STEP.ARRIVE_AT_FIRING_POINT }
  end

  return {}
end

---Evaluate the steps for a unit entering its hide area
---@param runCtx SBJ__ArrivalRunContext
---@param observation SBJ__HideAreaObservation|nil Nil when the unit is a transloader
---@return string[] steps
function Rules.evaluateHideAreaArrival(runCtx, observation)
  if observation and runCtx.hideOnEnterHA and not observation.isLowAmmo() then
    return { STEP.HIDE_LAUNCHER }
  end

  return {}
end

---Evaluate the steps for a unit entering its reload point
---@param runCtx SBJ__ArrivalRunContext
---@param pair SBJ__ReloadPair|nil Nil unless both units of the pair are tracked and in the game
---@return string[] steps
function Rules.evaluateReloadPointArrival(runCtx, pair)
  if not pair then
    return { STEP.STOP_IN_MANUAL_MODE }
  end

  if hasMetTransloader(pair, runCtx.isAuto) then
    return { STEP.START_RELOAD }
  end

  local steps = { STEP.STOP_IN_MANUAL_MODE }
  if runCtx.hideTransloaderOnRLNoMeeting and not pair.isTriggeredByLauncher and not pair.isLauncherLowAmmo() then
    table.insert(steps, STEP.HIDE_UNMET_TRANSLOADER)
  end

  return steps
end

---Evaluate the steps for a unit entering its ammunition transfer point
---@param runCtx SBJ__ArrivalRunContext
---@param observation SBJ__AmmunitionTransferPointObservation|nil Nil when the unit is a launcher
---@return string[] steps
function Rules.evaluateAmmunitionTransferPointArrival(runCtx, observation)
  if observation and hasMetCanisterStock(observation.transloaderState, runCtx.isAuto, observation.isInSameAmmunitionTransferPoint) then
    return { STEP.START_TRANSLOAD }
  end

  return { STEP.STOP }
end

---@param tickCtx SBJ__LauncherTickContext
---@param pair SBJ__ReloadPair|nil
---@return string[] steps
local function evaluateStaticLauncher(tickCtx, pair)
  if not tickCtx.isAuto then
    return {}
  end

  local stowElapsedSec = calculateElapsedSec(tickCtx.launcherState.stowStartTime, tickCtx.currentTime)
  if stowElapsedSec == nil then
    return tickCtx.isLowAmmo() and { STEP.START_STOW } or {}
  end

  if stowElapsedSec < tickCtx.stowTimeSec then
    return {}
  end

  if not tickCtx.isLowAmmo() then
    return { STEP.MOVE_TO_HIDE_AREA, STEP.COMPLETE_STOW }
  end

  local steps = {}
  if pair then
    table.insert(steps, STEP.UNHIDE_TRANSLOADER)
    table.insert(steps, STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT)
  elseif tickCtx.hasTransloaderState then
    table.insert(steps, STEP.WARN_TRANSLOADER_NOT_FOUND)
  else
    table.insert(steps, STEP.WARN_TRANSLOADER_STATE_NOT_FOUND)
  end

  table.insert(steps, STEP.MOVE_TO_RELOAD_POINT)
  table.insert(steps, STEP.COMPLETE_STOW)
  return steps
end

---@param tickCtx SBJ__LauncherTickContext
---@param pair SBJ__ReloadPair|nil
---@return string[] steps
local function evaluateReloadingLauncher(tickCtx, pair)
  local steps = { STEP.ENSURE_RELOAD_CLOCK }

  local reloadElapsedSec = calculateElapsedSec(tickCtx.launcherState.reloadStartTime, tickCtx.currentTime) or 0
  if reloadElapsedSec < tickCtx.reloadTimeSec or not pair or not hasMetTransloader(pair, tickCtx.isAuto) then
    return steps
  end

  table.insert(steps, STEP.COMPLETE_RELOAD)
  if tickCtx.isAuto then
    if pair.transloaderState.weaponCountCurrent > pair.buildReload().count then
      table.insert(steps, STEP.HIDE_TRANSLOADER_AFTER_RELOAD)
    end
    table.insert(steps, tickCtx.shouldStayDeployed and STEP.MOVE_TO_FIRING_POINT or STEP.MOVE_TO_HIDE_AREA)
  end

  return steps
end

---Evaluate the steps for one launcher in a reload cycle
---@param tickCtx SBJ__LauncherTickContext
---@param pair SBJ__ReloadPair|nil Nil unless its transloader is tracked and in the game
---@return string[] steps
function Rules.evaluateLauncherTick(tickCtx, pair)
  local state = tickCtx.launcherState.state

  if state == STATE.STATIC then
    return evaluateStaticLauncher(tickCtx, pair)
  end

  if state == STATE.RELOAD then
    return evaluateReloadingLauncher(tickCtx, pair)
  end

  return {}
end

---Evaluate the steps for one transloader in a reload cycle
---@param tickCtx SBJ__TransloaderTickContext
---@param canisterStockState SBJ__CanisterStockState|nil Nil when its canister stock is not tracked
---@return string[] steps
function Rules.evaluateTransloaderTick(tickCtx, canisterStockState)
  local transloaderState = tickCtx.transloaderState

  if transloaderState.state == STATE.STATIC then
    if tickCtx.isAuto and transloaderState.weaponCountCurrent == 0 and tickCtx.isInReloadArea() then
      return { STEP.MOVE_TO_AMMUNITION_TRANSFER_POINT }
    end

    return {}
  end

  if transloaderState.state ~= STATE.RELOAD then
    return {}
  end

  local steps = { STEP.ENSURE_RELOAD_CLOCK }
  local reloadElapsedSec = calculateElapsedSec(transloaderState.reloadStartTime, tickCtx.currentTime) or 0
  if reloadElapsedSec < tickCtx.reloadTimeSec or not hasMetCanisterStock(transloaderState, tickCtx.isAuto, tickCtx.isInSameAmmunitionTransferPoint) then
    return steps
  end

  if not canisterStockState then
    table.insert(steps, STEP.FAIL_CANISTER_STOCK_STATE_NOT_FOUND)
    return steps
  end

  table.insert(steps, STEP.COMPLETE_TRANSLOAD)
  if tickCtx.isAuto then
    table.insert(steps, STEP.RECALL_TO_RELOAD_POINT)
  end

  return steps
end

return Rules
