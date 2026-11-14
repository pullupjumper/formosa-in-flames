local constants = require("src.core.constants")
local LogFormat = require("src.utils.logFormat")
local Ammo = require("src.modules.missileSystem.ammo")
local Meeting = require("src.modules.missileSystem.meeting")
local Concealment = require("src.modules.missileSystem.concealment")
local GroundStateStore = require("src.modules.missileSystem.groundStateStore")
local Rules = require("src.modules.missileSystem.rules")
local Shared = require("src.modules.missileSystem.shared")
local Transitions = require("src.modules.missileSystem.transitions")
local Triggers = require("src.modules.missileSystem.triggers")

local Arrival = {}

local STEP = Rules.STEP

---@param event CMO__Event|nil
---@return string|nil # Position type token (FP/ATP/HA/RL)
local function resolvePositionType(event)
  if not event or not event.triggers then
    return nil
  end

  for _, trigger in ipairs(event.triggers) do
    local entersArea = trigger["UnitEntersArea"]
    if entersArea and entersArea.Description then
      local positionType = Triggers.parsePositionType(entersArea.Description)
      if positionType then
        return positionType
      end
    end
  end

  return nil
end

---@param unit CMO__Unit
---@param contacts CMO__Contact[]|nil
local function dropUnitContact(unit, contacts)
  if not contacts then
    return
  end

  for _, contact in ipairs(contacts) do
    if unit.guid == contact.actualunitid then
      contact:DropContact()
    end
  end
end

---@type table<string, fun(ctx: SBJ__ArrivalContext, observation: SBJ__FiringPointObservation): SBJ__LogResult|nil>
local FIRING_POINT_STEPS = {
  [STEP.ARRIVE_AT_FIRING_POINT] = function(ctx, observation)
    Transitions.arriveAtFiringPoint(observation.launcherState, ctx.unit, ctx.runCtx.isAuto)
    return { tag = "OK", fields = { unit = ctx.unit.name, action = "firing_ready", state = "STATIC", wcs = "FREE" } }
  end,
}

---@type table<string, fun(ctx: SBJ__ArrivalContext, observation: SBJ__HideAreaObservation): SBJ__LogResult|nil>
local HIDE_AREA_STEPS = {
  [STEP.HIDE_LAUNCHER] = function(ctx, observation)
    local unit = ctx.unit
    Transitions.hide(observation.launcherState, unit, ctx.runCtx.isAuto)
    local success, errorFields = Concealment.hideUnit(
      observation.launcherState, unit, observation.launcherDescriptor.weaponDBID
    )
    if success == false then
      return {
        tag = "WARN",
        fields = LogFormat.merge({ unit = unit.name, action = "concealment_failed", state = "HIDE" }, errorFields)
      }
    end

    return { tag = "OK", fields = { unit = unit.name, action = "concealed", state = "HIDE" } }
  end,

  [STEP.SET_STATIC] = function(ctx)
    Transitions.setStatic(ctx.systemState, ctx.unit, ctx.runCtx.isAuto)
  end,
}

---@type table<string, fun(ctx: SBJ__ArrivalContext, observation: SBJ__ReloadPointObservation): SBJ__LogResult|nil>
local RELOAD_POINT_STEPS = {
  [STEP.START_RELOAD] = function(ctx, observation)
    local pair = observation.pair --[[@as SBJ__ReloadPair]] -- Rules emits these steps only with a pair
    local launcherState = pair.launcherState
    Transitions.startReload(launcherState, pair.launcher, ctx.runCtx.isAuto)
    return {
      tag = "OK",
      fields = {
        unit = launcherState.name,
        action = "reload_started",
        triggerUnit = ctx.unit.name,
        state = "RELOAD",
        startedAt = os.date(constants.DATE_FORMAT, launcherState.reloadStartTime)
      }
    }
  end,

  [STEP.SET_STATIC] = function(ctx)
    Transitions.setStatic(ctx.systemState, ctx.unit, ctx.runCtx.isAuto)
  end,

  [STEP.HOLD_UNMET_TRANSLOADER] = function(ctx)
    Transitions.holdAtReloadPoint(ctx.unit, ctx.runCtx.isAuto)
  end,

  [STEP.HIDE_UNMET_TRANSLOADER] = function(ctx, observation)
    local pair = observation.pair --[[@as SBJ__ReloadPair]]
    local unit = ctx.unit
    local pairedLauncherName = pair.launcherState.name
    local success, errorFields = Concealment.hideUnit(pair.transloaderState, unit)
    if success == false then
      return {
        tag = "WARN",
        fields = LogFormat.merge({
          unit = unit.name,
          action = "transloader_concealment_failed",
          pairedLauncher = pairedLauncherName
        }, errorFields)
      }
    end

    return {
      tag = "OK",
      fields = {
        unit = unit.name,
        action = "transloader_concealed",
        pairedLauncher = pairedLauncherName,
        ammoStatus = "sufficient"
      }
    }
  end,
}

---@type table<string, fun(ctx: SBJ__ArrivalContext, observation: SBJ__AmmunitionTransferPointObservation): SBJ__LogResult|nil>
local AMMUNITION_TRANSFER_POINT_STEPS = {
  [STEP.START_TRANSLOAD] = function(ctx, observation)
    local transloaderState = observation.transloaderState
    Transitions.startReload(transloaderState, ctx.unit, ctx.runCtx.isAuto)
    return {
      tag = "OK",
      fields = {
        unit = transloaderState.name,
        action = "transload_started",
        state = "RELOAD",
        startedAt = os.date(constants.DATE_FORMAT, transloaderState.reloadStartTime)
      }
    }
  end,

  [STEP.SET_STATIC] = function(ctx)
    Transitions.setStatic(ctx.systemState, ctx.unit, ctx.runCtx.isAuto)
  end,
}

---@param ctx SBJ__ArrivalContext
---@return SBJ__HideAreaObservation|nil # Nil when the unit is a transloader
local function buildHideAreaObservation(ctx)
  local unit = ctx.unit
  local launcherState = ctx.systemState.launchers[unit.name]
  local launcherDescriptor = ctx.systemConfig.launchers[unit.name]
  if not launcherState or not launcherDescriptor then
    return nil
  end

  return {
    launcherState = launcherState,
    launcherDescriptor = launcherDescriptor,
    isLowAmmo = function()
      return Ammo.isLowAmmo(unit, launcherDescriptor.ammoThreshold, launcherDescriptor.weaponDBID)
    end,
    hasTransloaderState = ctx.systemState.transloaders[launcherDescriptor.transloader] ~= nil,
    pair = Meeting.resolveReloadPair(ctx.systemConfig, ctx.systemState, unit),
    isInOwnPosition = function()
      return Meeting.isInOwnPosition(unit, launcherState.operationalArea, constants.POSITION_TYPES.HIDE_AREA)
    end,
  }
end

---@param ctx SBJ__ArrivalContext
---@return SBJ__FiringPointObservation|nil # Nil when the unit is not a tracked launcher
local function buildFiringPointObservation(ctx)
  local unit = ctx.unit
  local launcherState = ctx.systemState.launchers[unit.name]
  if not launcherState then
    return nil
  end

  return {
    launcherState = launcherState,
    isInOwnPosition = function()
      return Meeting.isInOwnPosition(unit, launcherState.operationalArea, constants.POSITION_TYPES.FIRING_POINT)
    end,
  }
end

---@param ctx SBJ__ArrivalContext
---@return SBJ__ReloadPointObservation
local function buildReloadPointObservation(ctx)
  local unit = ctx.unit
  local launcherState = ctx.systemState.launchers[unit.name]
  local unitState = launcherState or ctx.systemState.transloaders[unit.name]
  local launcherDescriptor = ctx.systemConfig.launchers[unit.name]

  return {
    isLauncher = launcherState ~= nil,
    isLowAmmo = function()
      return Ammo.isLowAmmo(unit, launcherDescriptor.ammoThreshold, launcherDescriptor.weaponDBID)
    end,
    isInOwnReloadPoint = function()
      return Meeting.findReloadArea(unit, unitState.operationalArea) ~= nil
    end,
    pair = Meeting.resolveReloadPair(ctx.systemConfig, ctx.systemState, unit),
  }
end

---@param ctx SBJ__ArrivalContext
---@return SBJ__AmmunitionTransferPointObservation|nil # Nil when the unit is a launcher
local function buildAmmunitionTransferPointObservation(ctx)
  local unit = ctx.unit
  local transloaderState = ctx.systemState.transloaders[unit.name]
  local transloaderDescriptor = ctx.systemConfig.transloaders[unit.name]
  if not transloaderState or not transloaderDescriptor then
    return nil
  end

  return {
    transloaderState = transloaderState,
    isInOwnAmmunitionTransferPoint = function()
      return Meeting.findAmmunitionTransferPointArea(unit, transloaderState.operationalArea) ~= nil
    end,
    isInSameAmmunitionTransferPoint = function()
      return Meeting.isInSameAmmunitionTransferPoint(transloaderDescriptor, transloaderState, unit)
    end,
  }
end

---@type table<string, SBJ__ArrivalPosition>
local POSITIONS = {
  [constants.POSITION_TYPES.FIRING_POINT] = {
    observe = buildFiringPointObservation,
    evaluate = Rules.evaluateFiringPointArrival,
    steps = FIRING_POINT_STEPS,
  },
  [constants.POSITION_TYPES.HIDE_AREA] = {
    observe = buildHideAreaObservation,
    evaluate = Rules.evaluateHideAreaArrival,
    steps = HIDE_AREA_STEPS,
  },
  [constants.POSITION_TYPES.RELOAD_POINT] = {
    observe = buildReloadPointObservation,
    evaluate = Rules.evaluateReloadPointArrival,
    steps = RELOAD_POINT_STEPS,
  },
  [constants.POSITION_TYPES.AMMUNITION_TRANSFER_POINT] = {
    observe = buildAmmunitionTransferPointObservation,
    evaluate = Rules.evaluateAmmunitionTransferPointArrival,
    steps = AMMUNITION_TRANSFER_POINT_STEPS,
  },
}

---Handle missile system UnitEntersArea flow for FP/HA/RL/ATP positions
---@param params SBJ__ArrivalParams
function Arrival.process(params)
  local unit = params.unit
  local runCtx = params.runCtx
  local positionType = resolvePositionType(params.event)
  local position = positionType and POSITIONS[positionType]
  if not position then
    return
  end

  if positionType ~= constants.POSITION_TYPES.FIRING_POINT then
    dropUnitContact(unit, params.contacts)
  end

  local report = LogFormat.report(constants.TAGS.MISSILE_SYSTEM, "side=" .. unit.side, "Position event")

  local systemState, missileSystemType = GroundStateStore.findUnitSystem(
    params.groundState, params.missileSystemConfigMap, unit.name
  )
  if systemState and missileSystemType then
    ---@type SBJ__ArrivalContext
    local ctx = {
      systemConfig = params.missileSystemConfigMap[missileSystemType],
      systemState = systemState,
      unit = unit,
      runCtx = runCtx
    }
    local observation = position.observe(ctx)
    local steps = position.evaluate(runCtx, observation)
    for _, row in ipairs(Shared.executeSteps(steps, position.steps, ctx, observation)) do
      row.fields.system = missileSystemType
      report.add(row.tag, row.fields)
    end
  end

  report.emit({ mode = runCtx.isAuto and "auto" or "manual", position = positionType })
end

return Arrival
