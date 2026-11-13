local Utils = require("src.utils.utils")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local AssignMission = require("src.modules.assignMission")
local Recon = require("src.modules.strikePlanner.recon")
local PackageRole = require("src.modules.strikePlanner.packageRole")
local constants = require("src.core.constants")

local AirTaskingOrder = {}

-- A loadout counts as ready this many seconds before its expected ready time.
local LOADOUT_READY_ADVANCE_SEC = 5

local LOG_SCOPE = "airTaskingOrder"
local LOG_ACTION = "Execute packages"

-- ============================================================================
-- Loadout Timing
-- ============================================================================

---Calculate the start time for weapon loading
---@param packageData SBJ__Package
---@return number|nil # Unix timestamp for when loadout should start, or nil if cannot be calculated
local function calculateLoadoutStartTime(packageData)
  local earliestStartTimestamp = nil

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]

    if roleData and roleData.startTime then
      local startTimeTimestamp = Utils.parseDatetimeToTimestamp(roleData.startTime)
      if not earliestStartTimestamp or startTimeTimestamp < earliestStartTimestamp then
        earliestStartTimestamp = startTimeTimestamp
      end
    end
  end

  if not earliestStartTimestamp then
    return nil
  end

  return earliestStartTimestamp - packageData.timeToReady
end

---Ensure loadout start time is calculated and cached
---@param packageData SBJ__Package
local function ensureLoadoutStartTime(packageData)
  local loadoutStatus = packageData.loadoutStatus
  if not loadoutStatus.loadoutStartTime then
    loadoutStatus.loadoutStartTime = calculateLoadoutStartTime(packageData)
  end
end

---Check if it's time to start weapon loading
---@param packageData SBJ__Package
---@param assignmentSafetyMargin number Seconds reserved before planned takeoff
---@return boolean # True if current time has reached or passed the loadout start time
local function isTimeToStartLoadout(packageData, assignmentSafetyMargin)
  local loadoutStatus = packageData.loadoutStatus
  if not loadoutStatus.loadoutStartTime then
    return false
  end

  return GameUtils.isAfterStartTime(loadoutStatus.loadoutStartTime, assignmentSafetyMargin)
end

-- ============================================================================
-- Loadout Execution
-- ============================================================================

---Set loadout for a single role's aircraft at their base
---@param roleData SBJ__MissionDeploymentDescriptor
---@param timeToReady number Time to ready in seconds
local function setLoadoutForRole(roleData, timeToReady)
  local loadoutID = roleData.loadoutID
  local unitCount = roleData.unitCount
  local requiredUnitDBID = roleData.unitDBID

  if not requiredUnitDBID then
    return
  end

  local baseUnit = GameApi.ScenEdit_GetUnit(roleData.baseGUID)
  if not (baseUnit and #baseUnit.embarkedUnits.Aircraft > 0) then
    return
  end

  local processedUnitCount = 0

  for _, unitGUID in ipairs(baseUnit.embarkedUnits.Aircraft) do
    if processedUnitCount >= unitCount then
      break
    end

    local unit = GameApi.ScenEdit_GetUnit(unitGUID)
    if unit and unit.dbid == requiredUnitDBID and unit.mission == nil then
      local loadoutUpdated = GameApi.ScenEdit_SetLoadout({
        unitname = unit.name,
        LoadoutID = loadoutID,
        TimeToReady_Minutes = timeToReady / 60
      })

      if loadoutUpdated then
        processedUnitCount = processedUnitCount + 1
      end
    end
  end
end

---Set weapon loadouts for all flight groups and update loadout status
---@param packageData SBJ__Package
local function startLoadoutForPackage(packageData)
  local timeToReady = packageData.timeToReady

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]

    if roleData and roleData.loadoutID then
      setLoadoutForRole(roleData, timeToReady)
    end
  end

  local currentTime = GameApi.ScenEdit_CurrentTime()
  local loadoutStatus = packageData.loadoutStatus
  loadoutStatus.isLoadoutInitiated = true
  loadoutStatus.loadoutInitiatedTime = currentTime
  loadoutStatus.expectedReadyTime = currentTime + timeToReady
end

---Check if weapon loading is complete
---@param packageData SBJ__Package
---@return boolean # True if loadout has been initiated and expected ready time has passed
local function isLoadoutReady(packageData)
  local loadoutStatus = packageData.loadoutStatus
  if not (loadoutStatus.isLoadoutInitiated and loadoutStatus.expectedReadyTime) then
    return false
  end

  return GameUtils.isAfterStartTime(loadoutStatus.expectedReadyTime, LOADOUT_READY_ADVANCE_SEC)
end

-- ============================================================================
-- Mission Creation
-- ============================================================================

---Create one unscheduled mission for a package role
---@param roleData SBJ__MissionDeploymentDescriptor
---@param missionCreationParams SBJ__MissionCreationParams
---@return CMO__Mission|nil # Created mission object, or nil on failure
local function createPackageMission(roleData, missionCreationParams)
  local mission = GameUtils.createMission(constants.SIDES.RED, missionCreationParams, { emcon = roleData.emcon })

  if mission and missionCreationParams.type == "strike" then
    GameApi.ScenEdit_SetDoctrine(
      { side = constants.SIDES.RED, mission = mission.name },
      { automatic_evasion = false }
    )
  end

  return mission
end

---Create all missions for a package, abort if striker creation fails
---@param packageData SBJ__Package
---@return boolean success True if all critical missions created successfully
---@return table<string, CMO__Mission> createdMissionMap Created missions indexed by mission name
local function createPackageMissions(packageData)
  local createdMissionMap = {}

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]

    if roleData then
      for _, missionCreationParams in ipairs(PackageRole.missions(role, roleData)) do
        local mission = createPackageMission(roleData, missionCreationParams)

        if mission then
          createdMissionMap[missionCreationParams.name] = mission
        elseif role == "striker" then
          return false, createdMissionMap
        end
      end
    end
  end

  return true, createdMissionMap
end

-- ============================================================================
-- Mission Scheduling
-- ============================================================================

---Apply one role schedule after aircraft assignment has completed
---@param mission CMO__Mission
---@param roleData SBJ__MissionDeploymentDescriptor
local function setMissionSchedule(mission, roleData)
  mission.OnDeactivateDelete = true
  mission.OnDeactivateRTB = true

  if roleData.endTime then
    mission.endtime = roleData.endTime .. constants.TIME_FORMATS
  end

  if roleData.timeOnStation then
    mission.TakeOffTime = nil
    mission.TimeOnTargetStation = roleData.timeOnStation .. constants.TIME_FORMATS
  elseif roleData.startTime then
    mission.TimeOnTargetStation = nil
    mission.TakeOffTime = roleData.startTime .. constants.TIME_FORMATS
  end
end

---Apply schedules to all created missions after unit assignment
---@param packageData SBJ__Package
---@param createdMissionMap table<string, CMO__Mission>
local function setPackageMissionSchedules(packageData, createdMissionMap)
  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]

    if roleData then
      for _, missionCreationParams in ipairs(PackageRole.missions(role, roleData)) do
        local mission = createdMissionMap[missionCreationParams.name]
        if mission then
          setMissionSchedule(mission, roleData)
        end
      end
    end
  end
end

-- ============================================================================
-- Target Assignment
-- ============================================================================

---Validate package target data before lifecycle processing
---@param packageData SBJ__Package
---@return SBJ__LogResult|nil # Validation failure row, or nil when valid
local function validatePackageTargets(packageData)
  local targetList = packageData.target.list

  if targetList and #targetList > 0 then
    return nil
  end

  return {
    tag = "SKIP",
    fields = {
      mission = packageData.striker.missionCreationParams.name,
      targets = 0,
      required = packageData.target.minTargetCount,
      reason = "invalid_package_targets"
    }
  }
end

---Assign targets to strike mission
---@param packageData SBJ__Package
---@return boolean # True if targets successfully assigned
local function assignTargetsToMission(packageData)
  local targetList = packageData.target.list
  local targetsAssigned = GameApi.ScenEdit_AssignUnitAsTarget(
    targetList,
    packageData.striker.missionCreationParams.name
  )
  return targetsAssigned ~= nil
end

-- ============================================================================
-- Unit Assignment
-- ============================================================================

---Assign one role's units evenly across its missions and prepare support flight plans
---@param role SBJ__RoleKey
---@param roleData SBJ__MissionDeploymentDescriptor
---@return boolean # True when striker units were assigned
local function assignUnitsForRole(role, roleData)
  local missions = PackageRole.missions(role, roleData)
  local missionCount = #missions

  if missionCount == 0 or roleData.unitCount % missionCount ~= 0 then
    return false
  end

  local isStrikerAssigned = false

  for _, missionCreationParams in ipairs(missions) do
    local missionName = missionCreationParams.name
    local assignedUnitGUIDs = AssignMission.assignEmbarkedUnitToStrikeMission({
      baseGUID = roleData.baseGUID,
      unitCount = roleData.unitCount / missionCount,
      weaponDBID = roleData.weaponDBID,
      unitDBID = roleData.unitDBID,
      missionName = missionName
    })

    if role == "striker" then
      isStrikerAssigned = assignedUnitGUIDs ~= nil and #assignedUnitGUIDs > 0
    elseif role ~= "tanker" then
      GameApi.ScenEdit_CreateMissionFlightPlan(constants.SIDES.RED, missionName, {})
    end
  end

  return isStrikerAssigned
end

---Assign all units in the package to their respective missions
---@param packageData SBJ__Package
---@return boolean # True if the primary striker units were successfully assigned
local function assignPackageUnits(packageData)
  local isStrikerAssigned = false

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]

    if roleData and assignUnitsForRole(role, roleData) then
      isStrikerAssigned = true
    end
  end

  return isStrikerAssigned
end

-- ============================================================================
-- Recon UAV Scheduling
-- ============================================================================

---Schedule reconnaissance UAV if configured in package
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param packageData SBJ__Package
---@return SBJ__ReconUAVEntry|nil # The inserted entry, or nil if no entry was inserted
local function scheduleReconUAV(config, plannerState, packageData)
  if not packageData.reconUAV then
    return
  end

  local _, flightTime = GameUtils.calculatePathDistanceAndTime(packageData.reconUAV.course, packageData.reconUAV.speed)
  local takeoffTime = Utils.parseDatetimeToTimestamp(packageData.striker.endTime) +
      config.red.ground.missileSystemTypes.srbm.reloadTime -
      flightTime
  local takeoffTimeStr = os.date(constants.DATE_FORMAT, takeoffTime) --[[@as string]]
  return Recon.addEntry(plannerState.recon, packageData.reconUAV, takeoffTimeStr)
end

-- ============================================================================
-- Package Lifecycle
-- ============================================================================

---Advance package preparation until mission assignment may begin
---@param packageData SBJ__Package
---@param assignmentSafetyMargin number Assignment safety margin in seconds
---@return boolean isReadyForAssignment Whether mission assignment may begin
---@return SBJ__LogResult|nil preparationResult Interim row, or nil while waiting
local function updatePackagePreparation(packageData, assignmentSafetyMargin)
  ensureLoadoutStartTime(packageData)

  if not isTimeToStartLoadout(packageData, assignmentSafetyMargin) then
    return false, nil
  end

  if not packageData.loadoutStatus.isLoadoutInitiated then
    startLoadoutForPackage(packageData)
    local readyTime = os.date(constants.DATE_FORMAT, packageData.loadoutStatus.expectedReadyTime)

    return false, {
      tag = "OK",
      fields = {
        mission = packageData.striker.missionCreationParams.name,
        action = "initiate_loadout",
        readyTime = readyTime
      }
    }
  end

  if not isLoadoutReady(packageData) then
    return false, nil
  end

  -- No separate pre-takeoff gate: isTimeToStartLoadout advances the loadout start by
  -- assignmentSafetyMargin, so loadout readiness already lands that margin ahead of the
  -- earliest planned takeoff, reserving it for the assignment performed next.
  return true, nil
end

---Create missions and assign package targets and units
---@param packageData SBJ__Package
---@return table<string, CMO__Mission>|nil createdMissionMap Created missions, or nil on failure
---@return SBJ__LogResult|nil failureResult Failure row, or nil on success
local function createAndAssignPackageMissions(packageData)
  local missionName = packageData.striker.missionCreationParams.name
  local missionsCreated, createdMissionMap = createPackageMissions(packageData)

  if not missionsCreated then
    return nil, {
      tag = "FAIL",
      fields = { mission = missionName, reason = "striker_mission_creation_failed" }
    }
  end

  if not assignTargetsToMission(packageData) then
    return nil, {
      tag = "FAIL",
      fields = {
        mission = missionName,
        targets = #packageData.target.list,
        required = packageData.target.minTargetCount,
        reason = "target_assignment_failed"
      }
    }
  end

  if not assignPackageUnits(packageData) then
    return nil, {
      tag = "FAIL",
      fields = { mission = missionName, reason = "striker_assignment_failed" }
    }
  end

  return createdMissionMap, nil
end

---Apply schedules and build a successful package launch result
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param packageData SBJ__Package
---@param createdMissionMap table<string, CMO__Mission>
---@return SBJ__LogResult # Successful launch row
local function completePackageLaunch(config, plannerState, packageData, createdMissionMap)
  setPackageMissionSchedules(packageData, createdMissionMap)
  local reconUAVEntry = scheduleReconUAV(config, plannerState, packageData)

  ---@type SBJ__LogResult
  local launchResult = {
    tag = "OK",
    fields = {
      mission = packageData.striker.missionCreationParams.name,
      action = "launch",
      targets = #packageData.target.list
    }
  }

  if reconUAVEntry then
    launchResult.fields.reconUavTakeoff = reconUAVEntry.takeoffTime
  end

  return launchResult
end

---Processes a single strike package through its complete lifecycle
---Returns structured status for centralized logging in the public API
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param packageData SBJ__Package
---@return boolean launched Whether package was successfully launched
---@return SBJ__LogResult|nil result Processed package row, or nil when nothing should be logged
local function processPackage(config, plannerState, packageData)
  local validationResult = validatePackageTargets(packageData)
  if validationResult then
    return false, validationResult
  end

  local isReadyForAssignment, preparationResult = updatePackagePreparation(
    packageData,
    config.red.air.timing.assignmentSafetyMargin
  )

  if not isReadyForAssignment then
    return false, preparationResult
  end

  local createdMissionMap, failureResult = createAndAssignPackageMissions(packageData)
  if not createdMissionMap then
    return false, failureResult
  end

  local launchResult = completePackageLaunch(config, plannerState, packageData, createdMissionMap)
  return true, launchResult
end

-- ============================================================================
-- Wave Management
-- ============================================================================

---Checks if all packages in a wave have been launched
---@param waveData SBJ__Wave
---@return boolean # True if all packages in the wave have been launched
local function isWaveFinished(waveData)
  for _, packageData in ipairs(waveData.packages) do
    if not packageData.hasLaunched then
      return false
    end
  end
  return true
end

---Process packages in a wave, launching at most one per tick
---Returns processed package results for centralized logging in the public API
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param waveName string
---@param waveData SBJ__Wave
---@return SBJ__LogResult[] # Processed package rows from this wave
local function processWave(config, plannerState, waveName, waveData)
  ---@type SBJ__LogResult[]
  local processedResults = {}

  for _, packageData in ipairs(waveData.packages) do
    if not packageData.hasLaunched then
      local launched, packageResult = processPackage(config, plannerState, packageData)

      if launched then
        packageData.hasLaunched = true
      end

      if packageResult then
        packageResult.fields.wave = waveName
        table.insert(processedResults, packageResult)
      end

      if launched then
        break
      end
    end
  end

  return processedResults
end

-- ============================================================================
-- Public API
-- ============================================================================

---The main entry point for air strikes
---Iterates through ATO waves and packages, processing each strike package sequentially
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
function AirTaskingOrder.process(config, plannerState)
  local report = LogFormat.report(constants.TAGS.AIR, LOG_SCOPE, LOG_ACTION)

  for waveName, waveData in pairs(plannerState.air.airTaskingOrder) do
    if waveData.isActivated and not waveData.hasLaunched then
      report.addAll(processWave(config, plannerState, waveName, waveData))

      if isWaveFinished(waveData) then
        waveData.hasLaunched = true
      end
    end
  end

  report.emit()
end

return AirTaskingOrder
