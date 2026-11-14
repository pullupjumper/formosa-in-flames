local constants = require("src.core.constants")

local Rules = {}

local STATE = constants.MISSILE_UNIT_POSTURE

Rules.STEP = {
  ARRIVE_AT_FIRING_POINT = "arriveAtFiringPoint",
  HIDE_LAUNCHER = "hideLauncher",
  START_RELOAD = "startReload",
  SET_STATIC = "setStatic",
  HOLD_UNMET_TRANSLOADER = "holdUnmetTransloader",
  HIDE_UNMET_TRANSLOADER = "hideUnmetTransloader",
  START_TRANSLOAD = "startTransload",
  START_STOW = "startStow",
  COMPLETE_STOW = "completeStow",
  MOVE_TO_HIDE_AREA = "moveToHideArea",
  UNHIDE_TRANSLOADER = "unhideTransloader",
  MOVE_TRANSLOADER_TO_RELOAD_POINT = "moveTransloaderToReloadPoint",
  WARN_TRANSLOADER_STATE_NOT_FOUND = "warnTransloaderStateNotFound",
  MOVE_TO_RELOAD_POINT = "moveToReloadPoint",
  ENSURE_RELOAD_CLOCK = "ensureReloadClock",
  COMPLETE_RELOAD = "completeReload",
  CANCEL_RELOAD = "cancelReload",
  HIDE_TRANSLOADER_AFTER_RELOAD = "hideTransloaderAfterReload",
  MOVE_TO_FIRING_POINT = "moveToFiringPoint",
  MOVE_TO_AMMUNITION_TRANSFER_POINT = "moveToAmmunitionTransferPoint",
  COMPLETE_TRANSLOAD = "completeTransload",
  FAIL_CANISTER_STOCK_STATE_NOT_FOUND = "failCanisterStockStateNotFound",
  RECALL_TO_RELOAD_POINT = "recallToReloadPoint",
  HIDE_EMPTY_TRANSLOADER = "hideEmptyTransloader",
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
---@return boolean # True if a low launcher and a loaded transloader stand in one RL zone
local function isReadyToReload(pair)
  return pair.isLauncherLowAmmo()
      and pair.transloaderState.weaponCountCurrent > 0
      and pair.isInSameReloadArea()
end

---@param pair SBJ__ReloadPair
---@param isAuto boolean
---@return boolean # True if the reload may start or finish
local function hasMetTransloader(pair, isAuto)
  local triggeringState = pair.isTriggeredByLauncher and pair.launcherState or pair.transloaderState

  return canMeet(triggeringState.state, isAuto) and isReadyToReload(pair)
end

---@param transloaderState SBJ__TransloaderState
---@return boolean # True if the transloader is neither on its way nor busy, so sending it again cannot cut a trip short
local function isTransloaderIdle(transloaderState)
  return transloaderState.state == STATE.HIDE
      or (transloaderState.state == STATE.STATIC and transloaderState.weaponCountCurrent > 0)
end

---Whether a launcher can still get missiles: its transloader is in the game and carries some, or can fetch some
---@param pair SBJ__ReloadPair|nil
---@param hasTransloaderState boolean
---@return boolean # True also when the transloader has no state, so the missing state keeps being warned about
local function canResupply(pair, hasTransloaderState)
  if not pair then
    return not hasTransloaderState
  end

  return pair.transloaderState.weaponCountCurrent > 0 or pair.hasCanisterStockAmmo()
end

---Where a launcher goes once it is done at RL: FP for a system that stays deployed (SAM), HA otherwise
---@param runCtx SBJ__CycleRunContext
---@return string step
local function returnToStationStep(runCtx)
  return runCtx.shouldStayDeployed and STEP.MOVE_TO_FIRING_POINT or STEP.MOVE_TO_HIDE_AREA
end

---An auto-mode launcher stops at an FP or HA only when it was sent to that position type and stands in its own zone of it
---A launcher with no recorded destination (moved by a build that did not record one) stops at any of its own zones
---@param observation SBJ__FiringPointObservation|SBJ__HideAreaObservation
---@param positionType string One of constants.POSITION_TYPES
---@return boolean
local function isPassingPosition(observation, positionType)
  local destination = observation.launcherState.destination
  if destination ~= nil and destination ~= positionType then
    return true
  end

  return not observation.isInOwnPosition()
end

---An auto-mode unit stops only at the RL its ammunition sends it to: a low launcher or any transloader, at its own RL
---@param observation SBJ__ReloadPointObservation
---@return boolean
local function isPassingReloadPoint(observation)
  if not observation.isInOwnReloadPoint() then
    return true
  end

  return observation.isLauncher and not observation.isLowAmmo()
end

---An auto-mode unit stops only at the ATP its ammunition sends it to: an empty transloader, at its own ATP
---@param observation SBJ__AmmunitionTransferPointObservation|nil Nil when the unit is a launcher
---@return boolean
local function isPassingAmmunitionTransferPoint(observation)
  return not observation
      or observation.transloaderState.weaponCountCurrent > 0
      or not observation.isInOwnAmmunitionTransferPoint()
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
---@param observation SBJ__FiringPointObservation|nil Nil when the unit is not a tracked launcher
---@return string[] steps
function Rules.evaluateFiringPointArrival(runCtx, observation)
  if not observation then
    return {}
  end

  if runCtx.isAuto and isPassingPosition(observation, constants.POSITION_TYPES.FIRING_POINT) then
    return {}
  end

  if Rules.countsAsFiringPointArrival(observation.launcherState, runCtx.isAuto) then
    return { STEP.ARRIVE_AT_FIRING_POINT }
  end

  return {}
end

---Evaluate the steps for a unit entering its hide area
---@param runCtx SBJ__ArrivalRunContext
---@param observation SBJ__HideAreaObservation|nil Nil when the unit is a transloader
---@return string[] steps
function Rules.evaluateHideAreaArrival(runCtx, observation)
  if not observation or not runCtx.hideOnEnterHA then
    return {}
  end

  if runCtx.isAuto and isPassingPosition(observation, constants.POSITION_TYPES.HIDE_AREA) then
    return {}
  end

  if not observation.isLowAmmo() then
    return { STEP.HIDE_LAUNCHER }
  end

  if not runCtx.isAuto then
    return {}
  end

  -- A low launcher that can still resupply stops here, so its stow countdown sends it to RL
  if canResupply(observation.pair, observation.hasTransloaderState) then
    return { STEP.SET_STATIC }
  end

  return { STEP.HIDE_LAUNCHER }
end

---Evaluate the steps for a unit entering a reload point
---@param runCtx SBJ__ArrivalRunContext
---@param observation SBJ__ReloadPointObservation
---@return string[] steps
function Rules.evaluateReloadPointArrival(runCtx, observation)
  if runCtx.isAuto and isPassingReloadPoint(observation) then
    return {}
  end

  local pair = observation.pair
  if not pair then
    return { STEP.SET_STATIC }
  end

  if hasMetTransloader(pair, runCtx.isAuto) then
    return { STEP.START_RELOAD }
  end

  local steps = { STEP.SET_STATIC }

  if not pair.isTriggeredByLauncher then
    if pair.isLauncherLowAmmo() then
      table.insert(steps, STEP.HOLD_UNMET_TRANSLOADER)
    elseif runCtx.hideTransloaderOnRLNoMeeting then
      table.insert(steps, STEP.HIDE_UNMET_TRANSLOADER)
    end
  end

  return steps
end

---Evaluate the steps for a unit entering an ammunition transfer point
---@param runCtx SBJ__ArrivalRunContext
---@param observation SBJ__AmmunitionTransferPointObservation|nil Nil when the unit is a launcher
---@return string[] steps
function Rules.evaluateAmmunitionTransferPointArrival(runCtx, observation)
  if observation and hasMetCanisterStock(observation.transloaderState, runCtx.isAuto, observation.isInSameAmmunitionTransferPoint) then
    return { STEP.START_TRANSLOAD }
  end

  if runCtx.isAuto and isPassingAmmunitionTransferPoint(observation) then
    return {}
  end

  return { STEP.SET_STATIC }
end

---@param runCtx SBJ__CycleRunContext
---@param observation SBJ__LauncherTickObservation
---@param stowElapsedSec number|nil
---@return string[] steps
local function evaluateWaitingLauncher(runCtx, observation, stowElapsedSec)
  local pair = observation.pair
  if pair and isReadyToReload(pair) then
    return { STEP.START_RELOAD, STEP.COMPLETE_STOW }
  end

  if not canResupply(pair, observation.hasTransloaderState) then
    return { returnToStationStep(runCtx), STEP.COMPLETE_STOW }
  end

  -- A low launcher already at its own RL stays put; the stow countdown paces how often it sends for its transloader
  if stowElapsedSec == nil then
    return { STEP.START_STOW }
  end

  local steps = {}
  if pair then
    if isTransloaderIdle(pair.transloaderState) then
      table.insert(steps, STEP.UNHIDE_TRANSLOADER)
      table.insert(steps, STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT)
    end
  else
    table.insert(steps, STEP.WARN_TRANSLOADER_STATE_NOT_FOUND)
  end

  table.insert(steps, STEP.COMPLETE_STOW)
  return steps
end

---@param runCtx SBJ__CycleRunContext
---@param observation SBJ__LauncherTickObservation
---@return string[] steps
local function evaluateStaticLauncher(runCtx, observation)
  local pair = observation.pair
  if not runCtx.isAuto then
    return {}
  end

  local stowElapsedSec = calculateElapsedSec(observation.launcherState.stowStartTime, observation.currentTime)
  if stowElapsedSec and stowElapsedSec < runCtx.stowTimeSec then
    return {}
  end

  local isLowAmmo = observation.isLowAmmo()
  if isLowAmmo and observation.isInOwnReloadPoint() then
    return evaluateWaitingLauncher(runCtx, observation, stowElapsedSec)
  end

  local needsReload = isLowAmmo and canResupply(pair, observation.hasTransloaderState)
  if stowElapsedSec == nil then
    return needsReload and { STEP.START_STOW } or {}
  end

  if not needsReload then
    return { returnToStationStep(runCtx), STEP.COMPLETE_STOW }
  end

  local steps = {}
  if pair then
    if isTransloaderIdle(pair.transloaderState) then
      table.insert(steps, STEP.UNHIDE_TRANSLOADER)
      table.insert(steps, STEP.MOVE_TRANSLOADER_TO_RELOAD_POINT)
    end
  else
    table.insert(steps, STEP.WARN_TRANSLOADER_STATE_NOT_FOUND)
  end

  table.insert(steps, STEP.MOVE_TO_RELOAD_POINT)
  table.insert(steps, STEP.COMPLETE_STOW)
  return steps
end

---@param runCtx SBJ__CycleRunContext
---@param observation SBJ__LauncherTickObservation
---@return string[] steps
local function evaluateReloadingLauncher(runCtx, observation)
  local pair = observation.pair
  if runCtx.isAuto and not canResupply(pair, observation.hasTransloaderState) then
    return { STEP.CANCEL_RELOAD, returnToStationStep(runCtx) }
  end

  local steps = { STEP.ENSURE_RELOAD_CLOCK }

  local reloadElapsedSec = calculateElapsedSec(observation.launcherState.reloadStartTime, observation.currentTime) or 0
  if reloadElapsedSec < runCtx.reloadTimeSec or not pair or not hasMetTransloader(pair, runCtx.isAuto) then
    return steps
  end

  table.insert(steps, STEP.COMPLETE_RELOAD)
  if runCtx.isAuto then
    if pair.transloaderState.weaponCountCurrent > pair.buildReload().count then
      table.insert(steps, STEP.HIDE_TRANSLOADER_AFTER_RELOAD)
    end
    table.insert(steps, returnToStationStep(runCtx))
  end

  return steps
end

---Evaluate the steps for one launcher in a reload cycle
---@param runCtx SBJ__CycleRunContext
---@param observation SBJ__LauncherTickObservation
---@return string[] steps
function Rules.evaluateLauncherTick(runCtx, observation)
  local state = observation.launcherState.state

  if state == STATE.STATIC then
    return evaluateStaticLauncher(runCtx, observation)
  end

  if state == STATE.RELOAD then
    return evaluateReloadingLauncher(runCtx, observation)
  end

  return {}
end

---Evaluate the steps for one transloader in a reload cycle
---@param runCtx SBJ__CycleRunContext
---@param observation SBJ__TransloaderTickObservation
---@return string[] steps
function Rules.evaluateTransloaderTick(runCtx, observation)
  local transloaderState = observation.transloaderState

  if transloaderState.state == STATE.STATIC then
    if not runCtx.isAuto or transloaderState.weaponCountCurrent > 0 then
      return {}
    end

    -- Nothing left to restock from: it hides only from RL, so one stranded elsewhere drives back first
    if not observation.hasCanisterStockAmmo() then
      return { observation.isInReloadArea() and STEP.HIDE_EMPTY_TRANSLOADER or STEP.RECALL_TO_RELOAD_POINT }
    end

    if observation.isInSameAmmunitionTransferPoint() then
      return { STEP.START_TRANSLOAD }
    end

    if observation.isInReloadArea() then
      return { STEP.MOVE_TO_AMMUNITION_TRANSFER_POINT }
    end

    return {}
  end

  if transloaderState.state ~= STATE.RELOAD then
    return {}
  end

  -- Cut short at ATP, it drives back to RL empty; the STATIC tick hides it there
  if runCtx.isAuto and not observation.hasCanisterStockAmmo() then
    return { STEP.CANCEL_RELOAD, STEP.RECALL_TO_RELOAD_POINT }
  end

  local steps = { STEP.ENSURE_RELOAD_CLOCK }
  local reloadElapsedSec = calculateElapsedSec(transloaderState.reloadStartTime, observation.currentTime) or 0
  if reloadElapsedSec < runCtx.reloadTimeSec or not hasMetCanisterStock(transloaderState, runCtx.isAuto, observation.isInSameAmmunitionTransferPoint) then
    return steps
  end

  if not observation.hasCanisterStockState then
    table.insert(steps, STEP.FAIL_CANISTER_STOCK_STATE_NOT_FOUND)
    return steps
  end

  table.insert(steps, STEP.COMPLETE_TRANSLOAD)
  if runCtx.isAuto then
    table.insert(steps, STEP.RECALL_TO_RELOAD_POINT)
  end

  return steps
end

return Rules
