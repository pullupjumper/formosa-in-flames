local GameApi = require("src.utils.gameApi")
local Utils = require("src.utils.utils")
local LogFormat = require("src.utils.logFormat")
local AssignMission = require("src.modules.assignMission")
local DynamicPlan = require("src.modules.strikePlanner.dynamicPlan")
local PackageTiming = require("src.modules.strikePlanner.packageTiming")
local PackageRole = require("src.modules.strikePlanner.packageRole")
local constants = require("src.core.constants")

local AtoBuilder = {}

local LOG_SCOPE = "dynamicAirOperations"
local LOG_ACTION = "Process operations"
local TIMING_LOG_SCOPE = "dynamicAirTiming"
local TIMING_LOG_ACTION = "Build ATO wave timing"

local PROCESS_REASON = {
  NO_VALID_PACKAGES = "no_valid_packages",
}

local RETRYABLE_REASON = {
  [PROCESS_REASON.NO_VALID_PACKAGES] = true
}

-- ============================================================================
-- Target Processing
-- ============================================================================

---@param baseGUID string
---@param unitDBID number|nil
---@return string # Reservation key pairing baseGUID and unitDBID
local function buildReservationKey(baseGUID, unitDBID)
  return baseGUID .. "#" .. tostring(unitDBID)
end

---@param packageData SBJ__Package
---@param reservedAircraftMap table<string, integer>
local function addPackageAircraft(packageData, reservedAircraftMap)
  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]
    if roleData then
      local key = buildReservationKey(roleData.baseGUID, roleData.unitDBID)
      reservedAircraftMap[key] = (reservedAircraftMap[key] or 0) + (roleData.unitCount or 0)
    end
  end
end

---@param wave SBJ__Wave
---@param reservedAircraftMap table<string, integer>
local function addWaveAircraft(wave, reservedAircraftMap)
  for _, packageData in ipairs(wave.packages) do
    if not packageData.hasLaunched then
      addPackageAircraft(packageData, reservedAircraftMap)
    end
  end
end

---@param plannerState SBJ__StrikePlannerState
---@return table<string, integer> # Reserved aircraft count keyed by reservation key
local function collectReservedAircraft(plannerState)
  local reservedAircraftMap = {}

  for _, wave in pairs(plannerState.air.airTaskingOrder) do
    if wave.isActivated and not wave.hasLaunched then
      addWaveAircraft(wave, reservedAircraftMap)
    end
  end

  return reservedAircraftMap
end

---@param baseGUID string
---@return table<number, integer> # Idle aircraft count keyed by unit DBID
local function getBaseFreeAircraft(baseGUID)
  local freeByDBID = {}

  local baseUnit = GameApi.ScenEdit_GetUnit(baseGUID)
  if not baseUnit or not baseUnit.embarkedUnits or not baseUnit.embarkedUnits.Aircraft then
    return freeByDBID
  end

  for _, aircraftGUID in ipairs(baseUnit.embarkedUnits.Aircraft) do
    local aircraft = GameApi.ScenEdit_GetUnit(aircraftGUID)
    if aircraft and aircraft.dbid and AssignMission.isIdleAircraft(aircraft) then
      freeByDBID[aircraft.dbid] = (freeByDBID[aircraft.dbid] or 0) + 1
    end
  end

  return freeByDBID
end

---@param freeAircraftCache table<string, table<number, integer>>
---@param baseGUID string
---@param requiredUnitDBID number
---@return integer # Idle aircraft count for requiredUnitDBID at baseGUID
local function getFreeAircraftCount(freeAircraftCache, baseGUID, requiredUnitDBID)
  local freeByDBID = freeAircraftCache[baseGUID]
  if not freeByDBID then
    freeByDBID = getBaseFreeAircraft(baseGUID)
    freeAircraftCache[baseGUID] = freeByDBID
  end

  return freeByDBID[requiredUnitDBID] or 0
end

---@param roleData SBJ__MissionDeploymentDescriptor
---@param role SBJ__RoleKey
---@param packageIndex integer
---@param context SBJ__AircraftValidationContext
---@return string|nil baseGUID Selected base GUID, or nil when no candidate has enough spare aircraft
---@return table<string, any>|nil errorFields Failure log fields, or nil on success
local function selectRoleBase(roleData, role, packageIndex, context)
  local requiredCount = roleData.unitCount or 0
  local requiredUnitDBID = roleData.unitDBID
  local minimumCount = requiredCount * context.minimumStrengthRatio

  local candidates = { roleData.baseGUID }
  if roleData.baseGUIDCandidates then
    for _, guid in ipairs(roleData.baseGUIDCandidates) do
      table.insert(candidates, guid)
    end
  end

  local bestSpareCount = 0
  for _, baseGUID in ipairs(candidates) do
    local key = buildReservationKey(baseGUID, requiredUnitDBID)
    local reservedCount = context.reservedAircraft[key] or 0
    local freeAtBase = getFreeAircraftCount(context.freeAircraftCache, baseGUID, requiredUnitDBID)
    local spareCount = freeAtBase - reservedCount

    if spareCount >= minimumCount then
      local reserveCount = math.min(spareCount, requiredCount)
      context.reservedAircraft[key] = reservedCount + reserveCount

      return baseGUID, nil
    end

    if spareCount > bestSpareCount then
      bestSpareCount = spareCount
    end
  end

  return nil, {
    package = packageIndex,
    role = role,
    required = requiredCount,
    available = bestSpareCount,
    bases = #candidates,
    reason = "insufficient_aircraft"
  }
end

---@param tankerData SBJ__TankerMissionDeploymentDescriptor|nil
---@param packageIndex integer
---@return boolean success True if tanker mission configuration is valid
---@return table<string, any>|nil errorFields Failure log fields, or nil on success
local function validateTankerMissionConfig(tankerData, packageIndex)
  if not tankerData or not tankerData.missionCreationParams then
    return true, nil
  end

  local missionParamsEntries = tankerData.missionCreationParams
  local missionCount = #missionParamsEntries
  local context = { package = packageIndex, role = "tanker" }

  if missionCount == 0 then
    return false, LogFormat.merge(context, { reason = "empty_tanker_missions" })
  end

  local unitCount = tankerData.unitCount or 0
  if unitCount <= 0 or unitCount % missionCount ~= 0 then
    return false, LogFormat.merge(context, {
      unitCount = unitCount,
      missions = missionCount,
      reason = "indivisible_tanker_unit_count"
    })
  end

  local missionNames = {}
  for missionIndex, missionParams in ipairs(missionParamsEntries) do
    if type(missionParams.name) ~= "string" or missionParams.name == "" then
      return false, LogFormat.merge(context, {
        mission = missionIndex,
        reason = "invalid_tanker_mission_name"
      })
    end

    if missionNames[missionParams.name] then
      return false, LogFormat.merge(context, {
        mission = missionParams.name,
        reason = "duplicate_tanker_mission_name"
      })
    end

    missionNames[missionParams.name] = true
  end

  return true, nil
end

---@param packageData SBJ__PackageTemplate
---@param packageIndex integer
---@param context SBJ__AircraftValidationContext
---@return table<SBJ__RoleKey, string>|nil baseGUIDByRole Selected base GUID per role, or nil when any role lacks a base
---@return table<string, any>|nil errorFields Failure log fields, or nil on success
local function selectPackageBases(packageData, packageIndex, context)
  local tankerValid, tankerError = validateTankerMissionConfig(packageData.tanker, packageIndex)
  if not tankerValid then
    return nil, tankerError
  end

  local stagedReservations = Utils.deepCopy(context.reservedAircraft)
  local validationCtx = {
    reservedAircraft = stagedReservations,
    freeAircraftCache = context.freeAircraftCache,
    minimumStrengthRatio = context.minimumStrengthRatio
  }
  local baseGUIDByRole = {}

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]
    if roleData then
      local baseGUID, errorFields = selectRoleBase(roleData, role, packageIndex, validationCtx)
      if not baseGUID then
        return nil, errorFields
      end

      baseGUIDByRole[role] = baseGUID
    end
  end

  for key, reservedCount in pairs(stagedReservations) do
    context.reservedAircraft[key] = reservedCount
  end

  return baseGUIDByRole, nil
end

-- ============================================================================
-- Package Assembly
-- ============================================================================

---@param plannerState SBJ__StrikePlannerState
---@param waveTemplate SBJ__WaveTemplate
---@param targetsByPackageIndex table<integer, string[]>
---@param passCtx SBJ__AtoPassContext
---@return SBJ__PackageTemplate[] validPackages
---@return table<string, any> fields
---@return SBJ__LogResult[] details
local function buildExecutablePackages(plannerState, waveTemplate, targetsByPackageIndex, passCtx)
  local validPackages = {}
  local context = {
    reservedAircraft = collectReservedAircraft(plannerState),
    freeAircraftCache = passCtx.freeAircraftCache,
    minimumStrengthRatio = passCtx.config.red.air.minimumStrengthRatio
  }
  local totalTargets = 0
  local previousPackage = nil
  local details = {}

  for packageIndex, packageTemplate in ipairs(waveTemplate.packages) do
    local packageTargets = targetsByPackageIndex[packageIndex]
    if packageTargets then
      local baseGUIDByRole, errorFields = selectPackageBases(packageTemplate, packageIndex, context)
      if baseGUIDByRole then
        for role, baseGUID in pairs(baseGUIDByRole) do
          packageTemplate[role].baseGUID = baseGUID
        end

        packageTemplate.target.list = packageTargets
        local builtPackage = PackageTiming.createPackageWithTiming(
          passCtx.config,
          packageTemplate,
          previousPackage,
          waveTemplate.strikeInterval
        )
        table.insert(validPackages, builtPackage)
        previousPackage = builtPackage
        totalTargets = totalTargets + #packageTargets
      elseif errorFields then
        table.insert(details, { tag = "SKIP", fields = errorFields })
      end
    end
  end

  local fields = {
    packages = string.format("%d/%d", #validPackages, #waveTemplate.packages),
    targets = totalTargets
  }

  return validPackages, fields, details
end

-- ============================================================================
-- Wave Construction
-- ============================================================================

---@param waveTemplate SBJ__WaveTemplate
---@param waveName string
---@param packages SBJ__Package[]
---@return SBJ__Wave
local function buildATOWave(waveTemplate, waveName, packages)
  return {
    name = waveName,
    isActivated = true,
    isFirstWave = waveTemplate.isFirstWave,
    hasLaunched = false,
    strikeInterval = waveTemplate.strikeInterval,
    packages = packages
  }
end

---@param wave SBJ__Wave
---@return SBJ__LogResult[]
local function collectWaveTimingResults(wave)
  local timingResults = {}

  for packageIndex, packageData in ipairs(wave.packages) do
    for _, role in ipairs(PackageRole.ALL) do
      local roleData = packageData[role]
      if roleData then
        table.insert(timingResults, {
          tag = "OK",
          fields = {
            wave = wave.name,
            package = packageIndex,
            role = role,
            startTime = roleData.startTime or "unknown",
            timeOnStation = roleData.timeOnStation or "unknown",
            endTime = roleData.endTime or "unknown"
          }
        })
      end
    end
  end

  return timingResults
end

---@param plannerState SBJ__StrikePlannerState
---@param waveTemplate SBJ__WaveTemplate
---@param targetsByPackageIndex table<integer, string[]>
---@param passCtx SBJ__AtoPassContext
---@return SBJ__DynamicPlanDraft|nil draft Wave draft, or nil when no package survived
---@return SBJ__OperationProcessResult|nil failure Failure result, or nil on success
local function buildWaveDraft(plannerState, waveTemplate, targetsByPackageIndex, passCtx)
  local validPackages, fields, details = buildExecutablePackages(
    plannerState,
    waveTemplate,
    targetsByPackageIndex,
    passCtx
  )
  if #validPackages == 0 then
    return nil, {
      success = false,
      tag = "SKIP",
      reason = PROCESS_REASON.NO_VALID_PACKAGES,
      fields = fields,
      details = details
    }
  end

  return {
    fields = fields,
    details = details,
    buildPlan = function(waveName)
      fields.wave = waveName
      return buildATOWave(waveTemplate, waveName, validPackages)
    end
  }
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
function AtoBuilder.build(config, plannerState, contacts)
  -- Pass-scoped: base counts go stale across ticks.
  ---@type SBJ__AtoPassContext
  local passCtx = {
    config = config,
    freeAircraftCache = {}
  }

  local result = DynamicPlan.process(config, plannerState, contacts, {
    operationType = "air",
    currentTime = GameApi.ScenEdit_CurrentTime(),
    retryableReasonSet = RETRYABLE_REASON,
    noTargetsReason = PROCESS_REASON.NO_VALID_PACKAGES,
    noTargetsFields = function(waveTemplate)
      return { packages = string.format("0/%d", #waveTemplate.packages), targets = 0 }
    end,
    build = function(waveTemplate, targetsByPackageIndex)
      return buildWaveDraft(plannerState, waveTemplate, targetsByPackageIndex, passCtx)
    end
  })

  local opReport = LogFormat.report(constants.TAGS.DYNAMIC_OPERATIONS, LOG_SCOPE, LOG_ACTION)
  local timingReport = LogFormat.report(constants.TAGS.DYNAMIC_OPERATIONS, TIMING_LOG_SCOPE, TIMING_LOG_ACTION)

  for _, entry in ipairs(result.entries) do
    opReport.add(entry.tag, entry.fields, entry.outcome.details)

    if entry.outcome.success then
      timingReport.addAll(collectWaveTimingResults(plannerState.air.airTaskingOrder[entry.outcome.planName]))
    end
  end

  opReport.emit()
  timingReport.emit()
end

return AtoBuilder
