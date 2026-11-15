local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local LogFormat = require("src.utils.logFormat")
local constants = require("src.core.constants")
local PersistentState = require("src.core.persistentState")

local CommsJamming = {}


-- ============================================================================
-- Enumerations & Constants
-- ============================================================================

local DISTANCE_CATEGORY = {
  CLOSE   = "close",
  MEDIUM  = "medium",
  FAR     = "far",
  DISTANT = "distant",
}

local COMMS_JAMMING_RESULT = {
  JAMMED   = "jammed",
  RESISTED = "resisted",
  COOLDOWN = "cooldown",
  RECOVERY = "recovery",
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
  [COMMS_JAMMING_RESULT.COOLDOWN] = "SKIP",
  [COMMS_JAMMING_RESULT.RECOVERY] = "OK",
  [COMMS_JAMMING_RESULT.SKIPPED]  = "SKIP",
}


-- ============================================================================
-- Signal Level Calculation
-- ============================================================================

---Get distance-based modifier category
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param distance number Distance in nautical miles
---@return string|nil # Distance category ('close', 'medium', 'far', 'distant') or nil if out of range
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


---Support one live AEW or ROCC gives a unit at this distance
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param distance number Distance in nautical miles
---@return number # 0 when out of range
local function supportAt(commsJammingConfig, distance)
  local category = getDistanceCategory(commsJammingConfig, distance)
  if not category then
    return 0
  end

  local variance = commsJammingConfig.randomVariance[category]
  return commsJammingConfig.aewSupport[category] + math.random(variance.min, variance.max)
end


---Live units that shape aircraft comms this tick, resolved once per tick
---@class SBJ__CommsInfluencers
---@field jammers CMO__Unit[] Airborne China jammers
---@field aew CMO__Unit[] Airborne Taiwan AEW
---@field rocc CMO__Unit|nil First ROCC still in play; only one ROCC ever counts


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
local function findFirstROCC(roccStateMap)
  for _, c2State in pairs(roccStateMap) do
    local rocc = GameApi.ScenEdit_GetUnit(c2State.guid)

    if rocc then
      return rocc
    end
  end

  return nil
end


---Calculate communication modifier for affected unit based on jammers and support systems
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param influencers SBJ__CommsInfluencers
---@param affectedUnitGUID string
---@return integer # The calculated communication modifier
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
  if influencers.rocc then
    roccSupport = supportAt(commsJammingConfig, GameApi.Tool_Range(affectedUnitGUID, influencers.rocc.guid))
  end

  return math.floor(commsJammingConfig.initialComms + impact + aewSupport + roccSupport)
end


-- ============================================================================
-- Jamming State Machine
-- ============================================================================

---Calculate omnidirectional jamming effectiveness based on distance
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param distance number Distance between jammer and target in nautical miles
---@return number|nil # Effectiveness value (0-1) or nil if out of effective range
local function calculateOmnidirectionalEffectiveness(commsJammingConfig, distance)
  local ratio = distance ^ commsJammingConfig.effectivenessFormula.base /
      commsJammingConfig.rangeNm ^ commsJammingConfig.effectivenessFormula.range

  if ratio >= 1 then
    return nil
  end

  return math.sqrt(1 - ratio)
end


---Calculate directional jamming effectiveness based on bearing alignment
---@param jammer CMO__Unit
---@param targetGUID string
---@param distance number Distance between jammer and target
---@return boolean # Whether directional jamming is effective
local function calculateDirectionalEffectiveness(jammer, targetGUID, distance)
  local bearing = GameApi.Tool_Bearing(jammer.guid, targetGUID)
  local heading = jammer.heading
  local orientation = math.abs(bearing - heading)

  return distance < math.random(75, 100) and orientation < math.random(12, 18)
end


---Apply jamming state transition to an affected unit
---Handles: successful jamming, resistance, cooldown transition, and cooldown recovery
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param affectedUnitState SBJ__RadarState
---@param shouldJam boolean
---@return string # JAMMING_RESULT enum value
local function updateJammingState(commsJammingConfig, affectedUnitState, shouldJam)
  if affectedUnitState.isOutOfComms ~= false then
    return COMMS_JAMMING_RESULT.SKIPPED
  end

  if affectedUnitState.outofcomms < 0 then
    GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = false })
    affectedUnitState.isOutOfComms = false
    affectedUnitState.outofcomms = affectedUnitState.outofcomms + 1
    return COMMS_JAMMING_RESULT.RECOVERY
  end

  local jammingThreshold = math.random(commsJammingConfig.jammingTime.min, commsJammingConfig.jammingTime.max)

  if affectedUnitState.outofcomms < jammingThreshold and affectedUnitState.outofcomms >= 0 then
    if shouldJam then
      GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = true })
      affectedUnitState.outofcomms = affectedUnitState.outofcomms + 1
      affectedUnitState.isOutOfComms = true
      return COMMS_JAMMING_RESULT.JAMMED
    else
      GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = false })
      affectedUnitState.outofcomms = 0
      affectedUnitState.isOutOfComms = false
      return COMMS_JAMMING_RESULT.RESISTED
    end
  end

  GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = false })
  affectedUnitState.isOutOfComms = false
  affectedUnitState.outofcomms = math.random(commsJammingConfig.cooldownTime.min, commsJammingConfig.cooldownTime.max)
  return COMMS_JAMMING_RESULT.COOLDOWN
end


---Whether one jammer hits one unit this tick, by jamming mode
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


-- ============================================================================
-- Communication Recovery
-- ============================================================================

---Recover communications for a jammed unit based on recovery time configuration
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param affectedUnitState SBJ__RadarState
local function recoverComms(commsJammingConfig, affectedUnitState)
  if affectedUnitState.isOutOfComms then
    if affectedUnitState.outofcomms <= math.random(commsJammingConfig.recoveryTime.min, commsJammingConfig.recoveryTime.max) then
      GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = true })
      affectedUnitState.outofcomms = affectedUnitState.outofcomms + 1
    else
      GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = false })
      affectedUnitState.outofcomms = 0
      affectedUnitState.isOutOfComms = false
    end
  elseif affectedUnitState.isOutOfComms == false then
    local actualAffectedUnit = GameApi.ScenEdit_GetUnit(affectedUnitState.guid)

    if actualAffectedUnit and actualAffectedUnit.outOfComms then
      GameApi.ScenEdit_SetUnit({ guid = affectedUnitState.guid, outofcomms = false })
      affectedUnitState.outofcomms = 0
    end
  end
end


-- ============================================================================
-- Target Collection
-- ============================================================================

---@param jammerMap table<string, SBJ__AircraftState>
---@return CMO__Unit[] # Airborne jammers with their jammer switched on
local function findJammers(jammerMap)
  local jammers = {}

  for _, unit in ipairs(findAirborne(jammerMap)) do
    if unit.jammer then
      table.insert(jammers, unit)
    end
  end

  return jammers
end


---Collect all SAM and radar units from IADS systems for jamming operations
---@param iadsState SBJ__IADSState
---@return table<string, SBJ__RadarState> unitStates Map of unit GUIDs to radar/SAM unit states for jamming targets
---@return integer unitCount Total number of collected units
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


-- ============================================================================
-- Jamming Orchestration
-- ============================================================================

---Recover communications for all tracked units
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param unitStateMap table<string, SBJ__RadarState> Map of unit GUIDs to radar/SAM states
local function recoverAllComms(commsJammingConfig, unitStateMap)
  for _, ctx in pairs(unitStateMap) do
    recoverComms(commsJammingConfig, ctx)
  end
end


---Process jamming cycle for all jammers against all targets
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param jammers CMO__Unit[]
---@param unitStateMap table<string, SBJ__RadarState> Map of unit GUIDs to radar/SAM states
---@return SBJ__LogResult[] results One row per jamming attempt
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

    local count = 0
    for _, entry in ipairs(unitsWithDistance) do
      if count >= commsJammingConfig.limit then
        break
      end

      local hit = hitRule(commsJammingConfig, jammer, entry.unitState, entry.distance)
      local result = updateJammingState(commsJammingConfig, entry.unitState, hit)
      table.insert(reportLines, {
        tag = COMMS_RESULT_TAGS[result],
        fields = {
          jammer = jammer.name,
          target = entry.unitState.name,
          distanceNm = math.floor(entry.distance),
          result = result
        }
      })
      count = count + 1
    end
  end

  return reportLines
end


---Process aircraft communications quality and trigger RTB for degraded aircraft
---@param commsJammingConfig SBJ__CommsJammingConfig
---@param aircraftMap table<string, SBJ__AircraftState>
---@param influencers SBJ__CommsInfluencers
---@return integer processed Total aircraft processed
---@return integer rtbCount Total aircraft ordered RTB
---@return SBJ__LogResult[] results RTB detail rows for batch logging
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
        -- An RTB is this module's intended effect, not an error: tagging it FAIL
        -- would route successful jamming into the error sink.
        table.insert(reportLines, {
          tag = "OK",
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


-- ============================================================================
-- Public API
-- ============================================================================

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

  recoverAllComms(commsJammingConfig, unitStateMap)
  local jammingResults = processJammingCycle(commsJammingConfig, jammers, unitStateMap)
  local influencers = {
    jammers = jammers,
    aew = findAirborne(jammingState.aew),
    rocc = findFirstROCC(jammingState.iads.rocc),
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
    rtb = aircraftRTB
  })
end

---Register China's electronic warfare aircraft as jammers when comms jamming is enabled
---@param config SBJ__Config
---@param saveData SBJ__SaveData
local function initJammers(config, saveData)
  local jammingState = PersistentState.commsJamming(saveData)
  if not jammingState.enabled then
    return
  end

  local aircraftDefaults = config.red.commsJamming.aircraftDefaults
  local filteredUnits = GameApi.VP_GetSide({ side = constants.SIDES.RED }):unitsBy(constants.UNIT_TYPES.AIRCRAFT)

  if not filteredUnits then
    return
  end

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
