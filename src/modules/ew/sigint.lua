local constants = require("src.core.constants")
local PersistentState = require("src.core.persistentState")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local MissileSystem = require("src.modules.missileSystem.init")

local Sigint = {}

local SYSTEMS = constants.MISSILE_SYSTEM_TYPES

local SIGINT_TARGETS = {
  [constants.SIDES.RED] = {
    side = constants.SIDES.BLUE,
    systems = { SYSTEMS.SRBM, SYSTEMS.GLCM, SYSTEMS.MLRS, SYSTEMS.ASCM },
    iadsNodes = { "rocc", "taaoc" },
  },
  [constants.SIDES.ALLY] = {
    side = constants.SIDES.RED,
    systems = { SYSTEMS.MLRS, SYSTEMS.SRBM, SYSTEMS.GLCM },
    iadsNodes = { "c2" },
  },
}

local UNIT_TYPE = {
  C2     = "C2",
  MOBILE = "mobile",
}

local DETECTION_STATUS = {
  DETECTED     = "detected",
  NOT_EMITTING = "not_emitting",
  SKIPPED      = "skipped",
  NOT_FOUND    = "not_found",
  AUTO_ENABLED = "auto_enabled",
  DECAYED      = "decayed",
  NO_CHANGE    = "no_change",
}

local SIGINT_RESULT_TAGS = {
  [DETECTION_STATUS.DETECTED]     = "OK",
  [DETECTION_STATUS.NOT_EMITTING] = "SKIP",
  [DETECTION_STATUS.SKIPPED]      = "SKIP",
  [DETECTION_STATUS.NOT_FOUND]    = "FAIL",
  [DETECTION_STATUS.AUTO_ENABLED] = "OK",
  [DETECTION_STATUS.DECAYED]      = "OK",
  [DETECTION_STATUS.NO_CHANGE]    = "OK",
}

---@param baseDistance number
---@param config SBJ__SIGINTConfig
---@return number
local function calculateSignalDeviation(baseDistance, config)
  local consts = config.formulaConstants
  local randomFactor = consts.randomFactor

  local baseDeviation = (consts.baseCoefficient * (baseDistance ^ consts.baseDistancePower)) / consts.powerDivisor
  local randomDeviation = ((math.random(-randomFactor * baseDistance, randomFactor * baseDistance) ^ 2) / consts.randomDivisor) /
      consts.randomPowerDivisor * ((baseDistance ^ consts.distancePower) / consts.distanceDivisor)

  return baseDeviation + randomDeviation
end

---@param distance number
---@param config SBJ__SIGINTConfig
---@return number
local function calculateDetectionProbability(distance, config)
  local maxRange = config.maxDetectionRangeNm
  local consts = config.formulaConstants

  if distance <= config.detectionThreshold then
    return 1.0
  elseif distance >= math.random(maxRange[1], maxRange[2]) then
    return 0.0
  else
    return math.exp(consts.decayRate * (distance ^ consts.power))
  end
end

---@param unit CMO__Unit
---@param emitter SBJ__SigintEmitter
---@param enemySide string
---@return boolean isEmitting
---@return string reason
local function isUnitEmitting(unit, emitter, enemySide)
  if emitter.kind == UNIT_TYPE.C2 then
    return true, "C2 (always emitting)"
  end

  local courseCount = #unit.course
  if courseCount == 0 then
    return false, "No course set"
  end

  if unit.speed == 0 then
    return false, "Unit not moving"
  end

  if not emitter.operationalArea.RL[1].area or #emitter.operationalArea.RL[1].area == 0 then
    return false, "No RL area defined"
  end

  local lastCoursePoint = unit.course[courseCount]
  local isLeavingRL = not GameUtils.isInArea(enemySide, lastCoursePoint, emitter.operationalArea.RL[1].area)

  return isLeavingRL, isLeavingRL and "Leaving real point" or "Within reload point"
end

---@param emitter SBJ__SigintEmitter
---@param enemySide string
---@return CMO__Unit|nil
local function resolveUnit(emitter, enemySide)
  if emitter.guid then
    return GameApi.ScenEdit_GetUnit(emitter.guid)
  end

  return GameApi.ScenEdit_GetUnit(emitter.name, enemySide)
end

---@param sigintState SBJ__SIGINTState
---@param enemy CMO__Unit
---@param isEmitting boolean
---@param config SBJ__SIGINTConfig
---@return SBJ__SIGINTResult|nil
local function rollDetection(sigintState, enemy, isEmitting, config)
  if not isEmitting then
    return nil
  end

  for reconGuid in pairs(sigintState.reconAircraft) do
    local actualReconAC = GameApi.ScenEdit_GetUnit(reconGuid)
    if not actualReconAC or actualReconAC.condition ~= constants.UNIT_CONDITIONS.AIRBORNE then
      goto continue
    end

    local distance = GameApi.Tool_Range(enemy.guid, reconGuid)
    if not distance then
      goto continue
    end

    local detectionProbability = calculateDetectionProbability(distance, config)
    if math.random() >= detectionProbability then
      goto continue
    end

    local deviation = calculateSignalDeviation(distance, config)
    local pos = GameApi.World_GetPointFromBearing({
      latitude = enemy.latitude,
      longitude = enemy.longitude,
      distance = deviation,
      bearing = math.random(0, 359)
    })

    if pos then
      return {
        longitude = pos.longitude,
        latitude = pos.latitude,
        confidence = detectionProbability,
        timestamp = GameApi.ScenEdit_CurrentTime()
      }
    end

    ::continue::
  end

  return nil
end

---@param pos { latitude: number, longitude: number }
---@param notification string
---@param config SBJ__SIGINTConfig
local function createDetectionNotification(pos, notification, config)
  local display = config.defaultDisplay
  GameApi.ScenEdit_CreateBarkNotification_Geo(
    pos.longitude,
    pos.latitude,
    notification,
    display.r,
    display.g,
    display.b,
    true,
    true,
    display.lifeTime,
    display.fontSize
  )
end

---@param unit CMO__Unit
---@param isAutodetectable boolean
local function updateAutodetectableState(unit, isAutodetectable)
  if unit.group then
    for _, guid in ipairs(unit.group.unitlist) do
      GameApi.ScenEdit_SetUnit({ guid = guid, autodetectable = isAutodetectable })
    end
  else
    GameApi.ScenEdit_SetUnit({ guid = unit.guid, autodetectable = isAutodetectable })
  end
end

---@param sigintState SBJ__SIGINTState
---@param emitter SBJ__SigintEmitter
---@param hit SBJ__SIGINTHit
---@param maxCount integer
---@return string
local function updateTransmissionData(sigintState, emitter, hit, maxCount)
  local unit, result = hit.unit, hit.result
  local transmission = sigintState.transmissions[unit.guid]

  if not transmission then
    transmission = {
      name = emitter.name,
      guid = unit.guid,
      msg = emitter.msg,
      type = emitter.kind,
      latitude = result.latitude,
      longitude = result.longitude,
      contacts = {},
      currentDetectionLevel = 0,
      autodetectable = false,
      firstDetected = result.timestamp,
      lastDetected = result.timestamp,
      detectionCount = 0,
      confidence = 0,
    }
    sigintState.transmissions[unit.guid] = transmission
  end

  transmission.latitude = result.latitude
  transmission.longitude = result.longitude
  transmission.lastDetected = result.timestamp
  transmission.detectionCount = transmission.detectionCount + 1
  transmission.confidence = math.max(transmission.confidence, result.confidence)
  transmission.currentDetectionLevel = transmission.currentDetectionLevel + 1

  local isAutodetectable = transmission.currentDetectionLevel > maxCount
  if isAutodetectable ~= transmission.autodetectable then
    updateAutodetectableState(unit, isAutodetectable)
    transmission.autodetectable = isAutodetectable
  end

  if isAutodetectable then
    return DETECTION_STATUS.AUTO_ENABLED
  end

  return DETECTION_STATUS.DETECTED
end

---@param sigintState SBJ__SIGINTState
---@param unit CMO__Unit
---@param maxCount integer
---@return string
local function processUndetected(sigintState, unit, maxCount)
  local transmission = sigintState.transmissions[unit.guid]
  if not transmission then
    return DETECTION_STATUS.NO_CHANGE
  end

  if transmission.currentDetectionLevel > maxCount - 1 then
    transmission.currentDetectionLevel = transmission.currentDetectionLevel - 1
  end

  if transmission.autodetectable then
    updateAutodetectableState(unit, false)
    transmission.autodetectable = false

    return DETECTION_STATUS.DECAYED
  end

  return DETECTION_STATUS.NO_CHANGE
end

---@param config SBJ__Config
---@param saveData SBJ__SaveData
---@param collectorSide string
---@return SBJ__SigintEmitter[]
local function collectEmitters(config, saveData, collectorSide)
  local targets = SIGINT_TARGETS[collectorSide]
  local emitters = MissileSystem.buildSigintEmitters(config, saveData, targets.side, targets.systems)
  local iadsState = PersistentState.iads(saveData, targets.side)

  for _, node in ipairs(targets.iadsNodes) do
    for _, c2State in pairs(iadsState[node]) do
      table.insert(emitters, { kind = UNIT_TYPE.C2, name = c2State.name, guid = c2State.guid, msg = c2State.msg })
    end
  end

  return emitters
end

---@param sigintConfig SBJ__SIGINTConfig
---@return boolean
local function rollThrottleSkip(sigintConfig)
  return math.random() <= sigintConfig.detectionSkipProbability
end

---Collect SIGINT for a collecting side when its SIGINT is enabled
---Rolls each enemy emitter against the side's recon aircraft and logs one report
---@param config SBJ__Config
---@param saveData SBJ__SaveData
---@param sideName string
function Sigint.processSide(config, saveData, sideName)
  local sigintState = PersistentState.sigint(saveData, sideName)
  if not sigintState.enabled then
    return
  end

  local sideConfig = GameUtils.getCachedSideConfig(sideName)
  local sigintConfig = config[sideConfig.field].sigint
  local emitters = collectEmitters(config, saveData, sideName)
  local enemySide = sideConfig.enemySide
  local maxCount = sigintConfig.maxCount

  local report = LogFormat.report(constants.TAGS.SIGINT, "side=" .. sideName, "Collect SIGINT")
  local totalProcessed = 0
  local totalDetected = 0

  for _, emitter in ipairs(emitters) do
    local actualUnit = resolveUnit(emitter, enemySide)
    if not actualUnit then
      report.add(SIGINT_RESULT_TAGS[DETECTION_STATUS.NOT_FOUND], { unit = emitter.name, reason = "unit_not_found" })
      goto continue
    end

    if rollThrottleSkip(sigintConfig) then
      report.add(SIGINT_RESULT_TAGS[DETECTION_STATUS.SKIPPED], { unit = emitter.name, reason = "throttled" })
      goto continue
    end

    totalProcessed = totalProcessed + 1

    local isEmitting, emissionReason = isUnitEmitting(actualUnit, emitter, enemySide)
    local result = rollDetection(sigintState, actualUnit, isEmitting, sigintConfig)

    if result then
      totalDetected = totalDetected + 1
      local status = updateTransmissionData(sigintState, emitter, { unit = actualUnit, result = result }, maxCount)
      report.add(SIGINT_RESULT_TAGS[status], { unit = emitter.name, result = status })
      createDetectionNotification(result, emitter.msg, sigintConfig)
    else
      local status = processUndetected(sigintState, actualUnit, maxCount)
      report.add(SIGINT_RESULT_TAGS[status], { unit = emitter.name, result = status, reason = emissionReason })
    end

    ::continue::
  end

  report.emit({ processed = totalProcessed, units = #emitters, detections = totalDetected })
end

---Initialize reconnaissance aircraft states for SIGINT operations
---Scans all aircraft units for the specified side and registers RC-135V and Y-9DZ reconnaissance aircraft
---@param saveData SBJ__SaveData
---@param sideName string
---@return number # Number of reconnaissance aircraft initialized
function Sigint.initSide(saveData, sideName)
  local sigintState = PersistentState.sigint(saveData, sideName)
  if not sigintState.enabled then
    return 0
  end

  local filteredUnits = GameApi.VP_GetSide({ side = sideName }):unitsBy(constants.UNIT_TYPES.AIRCRAFT)
  if not filteredUnits then
    Logger.warn(LogFormat.line("WARN", { side = sideName, reason = "no_aircraft_units" }))
    return 0
  end

  local initializedCount = 0
  for _, u in ipairs(filteredUnits) do
    local unit = GameApi.ScenEdit_GetUnit(u.guid)
    if unit and (unit.dbid == constants.PLATFORMS.RC135V or unit.dbid == constants.PLATFORMS.Y9DZ) then
      sigintState.reconAircraft[unit.guid] = { guid = unit.guid }
      initializedCount = initializedCount + 1
    end
  end

  Logger.log(constants.TAGS.SIGINT, LogFormat.line("OK", {
    side = sideName,
    action = "init_recon_aircraft",
    count = initializedCount
  }))

  return initializedCount
end

return Sigint
