local constants = require("src.core.constants")
local PersistentState = require("src.core.persistentState")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")

local CommsJamming = {}

local DISTANCE_CATEGORY = {
  CLOSE   = "close",
  MEDIUM  = "medium",
  FAR     = "far",
  DISTANT = "distant",
}

local COMMS_JAMMING_RESULT = {
  JAMMED   = "jammed",
  RESISTED = "resisted",
  SKIPPED  = "skipped",
}

local COMMS_JAMMING_MODE = {
  OMNIDIRECTIONAL = "omnidirectional",
  DIRECTIONAL     = "directional",
}

local EW_PLATFORM_DBIDS = {
  [constants.PLATFORMS.Y9]   = true,
  [constants.PLATFORMS.J15D] = true,
  [constants.PLATFORMS.J16D] = true,
}

local COMMS_RESULT_TAGS = {
  [COMMS_JAMMING_RESULT.JAMMED]   = "OK",
  [COMMS_JAMMING_RESULT.RESISTED] = "SKIP",
  [COMMS_JAMMING_RESULT.SKIPPED]  = "SKIP",
}

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param distance number
---@return string|nil
local function getDistanceCategory(commsJammingConfig, distance)
  local thresholds = commsJammingConfig.distanceThresholds
  if distance < thresholds.close then
    return DISTANCE_CATEGORY.CLOSE
  elseif distance < thresholds.medium then
    return DISTANCE_CATEGORY.MEDIUM
  elseif distance < thresholds.far then
    return DISTANCE_CATEGORY.FAR
  elseif distance < thresholds.distant then
    return DISTANCE_CATEGORY.DISTANT
  end

  return nil
end

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param distance number
---@return number
local function supportAt(commsJammingConfig, distance)
  local category = getDistanceCategory(commsJammingConfig, distance)
  if not category then
    return 0
  end

  local variance = commsJammingConfig.randomVariance[category]

  return commsJammingConfig.aewSupport[category] + math.random(variance.min, variance.max)
end

---@param stateMap table<string, SBJ__AircraftState>
---@return CMO__Unit[]
local function findAirborne(stateMap)
  local units = {}

  for _, state in pairs(stateMap) do
    local unit = GameApi.ScenEdit_GetUnit(state.guid)
    if unit and unit.condition == constants.UNIT_CONDITIONS.AIRBORNE then
      table.insert(units, unit)
    end
  end

  return units
end

---@param roccStateMap table<string, SBJ__C2State>
---@return CMO__Unit|nil
local function findSingleROCC(roccStateMap)
  for _, c2State in pairs(roccStateMap) do
    local rocc = GameApi.ScenEdit_GetUnit(c2State.guid)
    if rocc then
      return rocc
    end
  end

  return nil
end

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param influencers SBJ__CommsInfluencers
---@param affectedUnitGUID string
---@return integer
local function getCommsLevel(commsJammingConfig, influencers, affectedUnitGUID)
  local impact = 0
  for _, jammer in ipairs(influencers.jammers) do
    impact = commsJammingConfig.baseJammingPower +
        GameApi.Tool_Range(affectedUnitGUID, jammer.guid) ^ commsJammingConfig.distanceExponent + impact
  end

  local aewSupport = 0
  for _, aew in ipairs(influencers.aew) do
    aewSupport = aewSupport + supportAt(commsJammingConfig, GameApi.Tool_Range(affectedUnitGUID, aew.guid))
  end

  local roccSupport = 0
  if influencers.singleROCC then
    roccSupport = supportAt(commsJammingConfig, GameApi.Tool_Range(affectedUnitGUID, influencers.singleROCC.guid))
  end

  return math.floor(commsJammingConfig.initialComms + impact + aewSupport + roccSupport)
end

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param distance number
---@return number|nil
local function calculateOmnidirectionalEffectiveness(commsJammingConfig, distance)
  local ratio = distance ^ commsJammingConfig.effectivenessFormula.base /
      commsJammingConfig.rangeNm ^ commsJammingConfig.effectivenessFormula.range
  if ratio >= 1 then
    return nil
  end

  return math.sqrt(1 - ratio)
end

---@param jammer CMO__Unit
---@param targetGUID string
---@param distance number
---@return boolean
local function calculateDirectionalEffectiveness(jammer, targetGUID, distance)
  local bearing = GameApi.Tool_Bearing(jammer.guid, targetGUID)
  local heading = jammer.heading
  local orientation = math.abs(bearing - heading)

  return distance < math.random(75, 100) and orientation < math.random(12, 18)
end

---@param unitState SBJ__RadarState
---@param hit boolean
---@return string
local function tryJam(unitState, hit)
  if unitState.jammedTicks then
    return COMMS_JAMMING_RESULT.SKIPPED
  end

  if not hit then
    return COMMS_JAMMING_RESULT.RESISTED
  end

  unitState.jammedTicks = 1

  return COMMS_JAMMING_RESULT.JAMMED
end

---@type table<string, fun(commsJammingConfig: SBJ__CommsJammingConfig, jammer: CMO__Unit, unitState: SBJ__RadarState, distance: number): boolean>
local HIT_RULES = {
  [COMMS_JAMMING_MODE.OMNIDIRECTIONAL] = function(commsJammingConfig, _, _, distance)
    local effectiveness = calculateOmnidirectionalEffectiveness(commsJammingConfig, distance)
    return effectiveness ~= nil and effectiveness > (math.random() / 2)
  end,
  [COMMS_JAMMING_MODE.DIRECTIONAL] = function(_, jammer, unitState, distance)
    return calculateDirectionalEffectiveness(jammer, unitState.guid, distance)
  end,
}

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param unitState SBJ__RadarState
local function rollRecovery(commsJammingConfig, unitState)
  if not unitState.jammedTicks then
    return
  end

  local recovery = commsJammingConfig.recoveryTime
  if unitState.jammedTicks <= math.random(recovery.min, recovery.max) then
    unitState.jammedTicks = unitState.jammedTicks + 1
  else
    unitState.jammedTicks = nil
  end
end

---@param jammerMap table<string, SBJ__AircraftState>
---@return CMO__Unit[]
local function findJammers(jammerMap)
  local jammers = {}

  for _, unit in ipairs(findAirborne(jammerMap)) do
    if unit.jammer then
      table.insert(jammers, unit)
    end
  end

  return jammers
end

---@param iadsState SBJ__IADSState
---@return table<string, SBJ__RadarState> unitStates
---@return integer unitCount
local function findSAMAndRadar(iadsState)
  local unitTemp = {}
  local unitCount = 0

  for _, c2State in pairs(iadsState.rocc) do
    for _, ctx in pairs(c2State.sam) do
      unitTemp[ctx.guid] = ctx
      unitCount = unitCount + 1
    end

    for _, ctx in pairs(c2State.radar) do
      unitTemp[ctx.guid] = ctx
      unitCount = unitCount + 1
    end
  end

  for _, c2State in pairs(iadsState.taaoc) do
    for _, ctx in pairs(c2State.sam) do
      unitTemp[ctx.guid] = ctx
      unitCount = unitCount + 1
    end
  end

  return unitTemp, unitCount
end

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param jammers CMO__Unit[]
---@param unitStateMap table<string, SBJ__RadarState>
---@return SBJ__LogResult[] results
local function processJammingCycle(commsJammingConfig, jammers, unitStateMap)
  local reportLines = {}
  local hitRule = HIT_RULES[commsJammingConfig.mode]

  for _, jammer in ipairs(jammers) do
    local unitsWithDistance = {}
    for _, unitState in pairs(unitStateMap) do
      local distance = GameApi.Tool_Range(jammer.guid, unitState.guid)
      if distance then
        table.insert(unitsWithDistance, { unitState = unitState, distance = distance })
      end
    end

    table.sort(unitsWithDistance, function(a, b)
      return a.distance < b.distance
    end)

    for i = 1, math.min(#unitsWithDistance, commsJammingConfig.limit) do
      local entry = unitsWithDistance[i]
      local hit = hitRule(commsJammingConfig, jammer, entry.unitState, entry.distance)
      local result = tryJam(entry.unitState, hit)
      table.insert(reportLines, {
        tag = COMMS_RESULT_TAGS[result],
        fields = {
          jammer = jammer.name,
          target = entry.unitState.name,
          guid = entry.unitState.guid,
          distanceNm = math.floor(entry.distance),
          result = result
        }
      })
    end
  end

  return reportLines
end

---@param commsJammingConfig SBJ__CommsJammingConfig
---@param aircraftMap table<string, SBJ__AircraftState>
---@param influencers SBJ__CommsInfluencers
---@return integer processed
---@return integer rtbCount
---@return SBJ__LogResult[] results
local function processAircraftComms(commsJammingConfig, aircraftMap, influencers)
  local aircraftProcessed = 0
  local aircraftRTB = 0
  local reportLines = {}

  for _, aircraftState in pairs(aircraftMap) do
    local actualAircraft = GameApi.ScenEdit_GetUnit(aircraftState.guid)
    if actualAircraft and actualAircraft.condition == constants.UNIT_CONDITIONS.AIRBORNE then
      aircraftProcessed = aircraftProcessed + 1
      aircraftState.commsLevel = aircraftState.commsBase + getCommsLevel(commsJammingConfig, influencers, actualAircraft.guid)

      if aircraftState.commsLevel < aircraftState.commsThreshold then
        GameApi.ScenEdit_SetUnit({ guid = aircraftState.guid, outofcomms = true, RTB = true })
        aircraftRTB = aircraftRTB + 1

        table.insert(reportLines, {
          tag = COMMS_RESULT_TAGS[COMMS_JAMMING_RESULT.JAMMED],
          fields = {
            aircraft = actualAircraft.name,
            action = "rtb",
            commsLevel = aircraftState.commsLevel,
            threshold = aircraftState.commsThreshold
          }
        })
      end
    end
  end

  return aircraftProcessed, aircraftRTB, reportLines
end

---@param config SBJ__Config
---@param saveData SBJ__SaveData
local function initJammers(config, saveData)
  local jammingState = PersistentState.commsJamming(saveData)
  if not jammingState.enabled then
    return
  end

  local filteredUnits = GameApi.VP_GetSide({ side = constants.SIDES.RED }):unitsBy(constants.UNIT_TYPES.AIRCRAFT)
  if not filteredUnits then
    return
  end

  local aircraftDefaults = config.red.commsJamming.aircraftDefaults

  for _, u in ipairs(filteredUnits) do
    local actualUnit = GameApi.ScenEdit_GetUnit(u.guid)
    if actualUnit and EW_PLATFORM_DBIDS[actualUnit.dbid] then
      jammingState.jammers[actualUnit.guid] = {
        guid = actualUnit.guid,
        OODA = actualUnit.OODA,
        commsLevel = aircraftDefaults.commsLevel,
        commsBase = aircraftDefaults.commsBase,
        commsThreshold = aircraftDefaults.commsThreshold,
        outofcomms = aircraftDefaults.outOfComms,
      }
    end
  end
end

---Run one China comms jamming tick when comms jamming is enabled
---Processes jamming effects on SAM/radar systems and monitors aircraft communication quality
---@param config SBJ__Config
---@param saveData SBJ__SaveData
function CommsJamming.process(config, saveData)
  local jammingState = PersistentState.commsJamming(saveData)
  if not jammingState.enabled then
    return
  end

  local commsJammingConfig = config.red.commsJamming
  local jammers = findJammers(jammingState.jammers)
  local unitStateMap, targetCount = findSAMAndRadar(jammingState.iads)

  for _, unitState in pairs(unitStateMap) do
    rollRecovery(commsJammingConfig, unitState)
  end

  local jammingResults = processJammingCycle(commsJammingConfig, jammers, unitStateMap)

  for _, unitState in pairs(unitStateMap) do
    GameApi.ScenEdit_SetUnit({ guid = unitState.guid, outofcomms = unitState.jammedTicks ~= nil })
  end

  local influencers = {
    jammers = jammers,
    aew = findAirborne(jammingState.aew),
    singleROCC = findSingleROCC(jammingState.iads.rocc),
  }
  local aircraftProcessed, aircraftRTB, rtbResults = processAircraftComms(commsJammingConfig, jammingState.aircraft, influencers)

  local report = LogFormat.report(constants.TAGS.COMMS_JAMMING, "commsJamming", "Handle comms jamming")

  report.addAll(jammingResults)
  report.addAll(rtbResults)
  report.emit({
    jammers = #jammers,
    targets = targetCount,
    aircraft = aircraftProcessed,
    attempts = #jammingResults,
    rtb = aircraftRTB,
    time = GameApi.ScenEdit_CurrentTime(),
  })
end

---Register Taiwan land-based aircraft as comms jamming targets, splitting AEW from other aircraft
---Existing entries are discarded so the registry matches the aircraft currently in play.
---@param config SBJ__Config
---@param saveData SBJ__SaveData
function CommsJamming.updateTargetAircraft(config, saveData)
  local aircraftState = PersistentState.aircraft(saveData, constants.SIDES.BLUE)
  local aircraftDefaults = config.red.commsJamming.aircraftDefaults
  aircraftState.aew = {}
  aircraftState.ac = {}

  local filteredUnits = GameApi.VP_GetSide({ side = constants.SIDES.BLUE }):unitsBy(constants.UNIT_TYPES.AIRCRAFT)
  if not filteredUnits then
    return
  end

  local aewCount = 0
  local acCount = 0

  for _, u in ipairs(filteredUnits) do
    local actualUnit = GameApi.ScenEdit_GetUnit(u.guid)
    if actualUnit then
      local isAEW = actualUnit.dbid == constants.PLATFORMS.E2K
      local group = isAEW and aircraftState.aew or aircraftState.ac
      group[actualUnit.guid] = {
        guid = actualUnit.guid,
        OODA = actualUnit.OODA,
        commsLevel = aircraftDefaults.commsLevel,
        commsBase = aircraftDefaults.commsBase,
        commsThreshold = aircraftDefaults.commsThreshold,
        outofcomms = aircraftDefaults.outOfComms,
      }

      if isAEW then
        aewCount = aewCount + 1
      else
        acCount = acCount + 1
      end
    end
  end

  Logger.log(constants.TAGS.COMMS_JAMMING, LogFormat.line("OK", {
    action = "init_target_aircraft",
    aew = aewCount,
    ac = acCount
  }))
end

---Initialize comms jamming state: China jammers and Taiwan target aircraft
---@param config SBJ__Config
---@param saveData SBJ__SaveData
function CommsJamming.init(config, saveData)
  initJammers(config, saveData)
  CommsJamming.updateTargetAircraft(config, saveData)
end

---Forget a destroyed unit wherever comms jamming tracks it: China jammers, Taiwan aircraft or AEW
---@param saveData SBJ__SaveData
---@param unit CMO__Unit
function CommsJamming.removeDestroyedUnit(saveData, unit)
  local jammingState = PersistentState.commsJamming(saveData)
  local guid = unit.guid
  jammingState.jammers[guid] = nil
  jammingState.aircraft[guid] = nil
  jammingState.aew[guid] = nil
end

return CommsJamming
