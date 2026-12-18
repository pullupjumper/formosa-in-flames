local GameApi = require("src.utils.gameApi")
local Utils = require("src.utils.utils")
local PackageRole = require("src.modules.strikePlanner.packageRole")
local constants = require("src.core.constants")
local GameUtils = require("src.utils.gameUtils")

local PackageTiming = {}

-- ============================================================================
-- Flight Time Calculation
-- ============================================================================

---@param missionCreationParams SBJ__MissionCreationParams
---@return CMO__Location|nil # nil if zone reference point is unavailable
local function getMissionZonePoint(missionCreationParams)
  local opts = missionCreationParams and missionCreationParams.opts
  if not opts then
    return nil
  end

  local zone = opts.PatrolZone or opts.Zone
  if not zone or #zone == 0 then
    return nil
  end

  local point = GameApi.ScenEdit_GetReferencePoint({ side = constants.SIDES.RED, name = zone[1] })
  if not point then
    return nil
  end

  return { latitude = point.latitude, longitude = point.longitude }
end

---@param distance number Nautical miles
---@param role? SBJ__RoleKey
---@param timingConfig SBJ__AirTimingConfig
---@return integer # Seconds
local function calculateFlightTimeFromDistance(distance, role, timingConfig)
  local speed = role == "tanker" and
      timingConfig.cruiseSpeed.tanker or
      timingConfig.cruiseSpeed.combatAircraft

  return math.ceil((distance / speed) * 3600)
end

---@param packageData SBJ__PackageTemplate
---@param role SBJ__RoleKey
---@param timingConfig SBJ__AirTimingConfig
---@return integer|nil # Seconds, or nil if unavailable
local function calculateSupportRoleFlightTime(packageData, role, timingConfig)
  local roleData = packageData[role]
  if not roleData or not roleData.baseGUID then
    return nil
  end

  local maxFlightTime = nil
  local missionParamsEntries = PackageRole.missions(role, roleData)

  for _, missionCreationParams in ipairs(missionParamsEntries) do
    local targetPoint = getMissionZonePoint(missionCreationParams)
    if targetPoint then
      local distance = GameApi.Tool_Range(roleData.baseGUID, targetPoint)
      if distance and distance > 0 then
        local flightTime = calculateFlightTimeFromDistance(distance, role, timingConfig)
        if not maxFlightTime or flightTime > maxFlightTime then
          maxFlightTime = flightTime
        end
      end
    end
  end

  return maxFlightTime
end

---@param packageData SBJ__PackageTemplate
---@param timingConfig SBJ__AirTimingConfig
---@return integer|nil # Seconds, or nil if range data is unavailable
local function calculateStrikerFlightTime(packageData, timingConfig)
  if not packageData.striker or not packageData.striker.baseGUID or
      not packageData.striker.weaponDBID or
      not packageData.target or not packageData.target.list or #packageData.target.list == 0 then
    return nil
  end

  local weaponRange = GameUtils.findWeaponRange(packageData.striker.weaponDBID)
  if not weaponRange then
    return nil
  end

  local targetRange = tonumber(GameApi.Tool_Range(packageData.striker.baseGUID, packageData.target.list[1]))
  if not targetRange then
    return nil
  end

  local distance = targetRange - weaponRange
  if not distance or distance <= 0 then
    return nil
  end

  return calculateFlightTimeFromDistance(distance, nil, timingConfig)
end

-- ============================================================================
-- Package Timing
-- ============================================================================

---@param flightTime number Seconds
---@param timingConfig SBJ__AirTimingConfig
---@return number # Seconds
local function addFlightTimeSafetyMargin(flightTime, timingConfig)
  return flightTime + (timingConfig.flightTimeSafetyMargin or 0)
end

---@param packageData SBJ__PackageTemplate
---@param role SBJ__RoleKey
---@param timingConfig SBJ__AirTimingConfig
---@return number # Seconds
local function resolveRoleFlightTime(packageData, role, timingConfig)
  local estimatedFlightTime
  local fallbackFlightTime

  if role == "striker" then
    estimatedFlightTime = calculateStrikerFlightTime(packageData, timingConfig)
    fallbackFlightTime = timingConfig.unresolvedFlightTime.striker
  else
    estimatedFlightTime = calculateSupportRoleFlightTime(packageData, role, timingConfig)
    fallbackFlightTime = timingConfig.unresolvedFlightTime.support
  end

  return addFlightTimeSafetyMargin(estimatedFlightTime or fallbackFlightTime, timingConfig)
end

---@param packageData SBJ__PackageTemplate
---@param missionName string
---@return SBJ__MissionCreationParams|nil # nil when no tanker mission matches missionName
local function findTankerMissionParams(packageData, missionName)
  if not packageData.tanker then
    return nil
  end

  local missionParamsEntries = PackageRole.missions("tanker", packageData.tanker)
  for _, missionParams in ipairs(missionParamsEntries) do
    if missionParams.name == missionName then
      return missionParams
    end
  end

  return nil
end

---@param currentArrival number|nil Unix timestamp in seconds
---@param candidateArrival number|nil Unix timestamp in seconds
---@return number|nil # Earlier Unix timestamp in seconds, or nil when both are nil
local function findEarlierArrival(currentArrival, candidateArrival)
  if candidateArrival and (not currentArrival or candidateArrival < currentArrival) then
    return candidateArrival
  end

  return currentArrival
end

---@param timingConfig SBJ__AirTimingConfig
---@param packageData SBJ__PackageTemplate
---@param receiverCtx SBJ__ReceiverContext
---@param tankerMissionName string
---@return number|nil # Unix timestamp in seconds, or nil when range data is unavailable
local function calculateReceiverArrivalAtTankerMission(timingConfig, packageData, receiverCtx, tankerMissionName)
  local receiver = receiverCtx.receiver
  local role = receiverCtx.role
  local tankerMissionParams = findTankerMissionParams(packageData, tankerMissionName)
  local tankerZonePoint = tankerMissionParams and getMissionZonePoint(tankerMissionParams)

  if not tankerZonePoint then
    return nil
  end

  local distance = GameApi.Tool_Range(receiver.baseGUID, tankerZonePoint)
  if not distance or distance <= 0 then
    return nil
  end

  local transitTime = calculateFlightTimeFromDistance(distance, role, timingConfig)

  return receiverCtx.receiverTiming.startTime + addFlightTimeSafetyMargin(transitTime, timingConfig)
end

---@param packageData SBJ__PackageTemplate
---@param roleTimingMap table<SBJ__RoleKey, SBJ__RoleTiming>
---@param role SBJ__RoleKey
---@param timingConfig SBJ__AirTimingConfig
---@return number|nil # Unix timestamp in seconds, or nil when unresolved
local function calculateEarliestRoleReceiverArrival(packageData, roleTimingMap, role, timingConfig)
  local receiver = packageData[role]
  local receiverTiming = roleTimingMap[role]
  local opts = receiver and receiver.missionCreationParams and receiver.missionCreationParams.opts

  if not receiver or not receiverTiming or not opts or not opts.TankerMissionList then
    return nil
  end

  local receiverCtx = { role = role, receiver = receiver, receiverTiming = receiverTiming }
  local earliestArrival = nil

  for _, tankerMissionName in ipairs(opts.TankerMissionList) do
    local arrivalTime = calculateReceiverArrivalAtTankerMission(timingConfig, packageData, receiverCtx, tankerMissionName)
    earliestArrival = findEarlierArrival(earliestArrival, arrivalTime)
  end

  return earliestArrival
end

---@param packageData SBJ__PackageTemplate
---@param roleTimingMap table<SBJ__RoleKey, SBJ__RoleTiming>
---@param timingConfig SBJ__AirTimingConfig
---@return number|nil # Unix timestamp in seconds, or nil when unresolved
local function calculateEarliestReceiverArrival(packageData, roleTimingMap, timingConfig)
  local earliestArrival = nil

  for _, role in ipairs(PackageRole.RECEIVERS) do
    local arrivalTime = calculateEarliestRoleReceiverArrival(packageData, roleTimingMap, role, timingConfig)
    earliestArrival = findEarlierArrival(earliestArrival, arrivalTime)
  end

  return earliestArrival
end

---@param roleData SBJ__MissionDeploymentDescriptor
---@param plannedTimeOnStation number Unix timestamp in seconds
---@param flightTime number Seconds
---@param duration number Seconds
---@return SBJ__RoleTiming
local function buildRoleTiming(roleData, plannedTimeOnStation, flightTime, duration)
  local usesTakeoffTime = roleData.startTime ~= nil and roleData.timeOnStation == nil
  local startTime = usesTakeoffTime and
      Utils.parseDatetimeToTimestamp(roleData.startTime) or
      plannedTimeOnStation - flightTime
  local timeOnStation = nil

  if not usesTakeoffTime then
    timeOnStation = plannedTimeOnStation
  end

  return {
    startTime = startTime,
    timeOnStation = timeOnStation,
    endTime = (usesTakeoffTime and startTime or plannedTimeOnStation) + duration
  }
end

---@param packageData SBJ__PackageTemplate
---@param strikerTimeOnTarget number Unix timestamp in seconds
---@param timingConfig SBJ__AirTimingConfig
---@return table<SBJ__RoleKey, SBJ__RoleTiming> # Role timings keyed by role
local function buildRoleTimings(packageData, strikerTimeOnTarget, timingConfig)
  local roleTimingMap = {}
  local strikerDuration = packageData.tanker and
      timingConfig.missionDuration.tanker or
      timingConfig.missionDuration.standard

  roleTimingMap.striker = buildRoleTiming(
    packageData.striker,
    strikerTimeOnTarget,
    resolveRoleFlightTime(packageData, "striker", timingConfig),
    strikerDuration
  )

  for _, role in ipairs(PackageRole.SUPPORT) do
    local roleData = packageData[role]
    if roleData then
      local leadTime = timingConfig.supportLeadTime[role] or 0
      local timeOnStation = strikerTimeOnTarget - leadTime
      roleTimingMap[role] = buildRoleTiming(
        roleData,
        timeOnStation,
        resolveRoleFlightTime(packageData, role, timingConfig),
        timingConfig.missionDuration.standard
      )
    end
  end

  if packageData.tanker then
    local earliestReceiverArrival = calculateEarliestReceiverArrival(packageData, roleTimingMap, timingConfig)
    local timeOnStation = earliestReceiverArrival and
        earliestReceiverArrival - timingConfig.tankerSetupTime or
        strikerTimeOnTarget - timingConfig.tankerUnresolvedArrivalLeadTime
    roleTimingMap.tanker = buildRoleTiming(
      packageData.tanker,
      timeOnStation,
      resolveRoleFlightTime(packageData, "tanker", timingConfig),
      timingConfig.missionDuration.tanker
    )
  end

  return roleTimingMap
end

---@param roleTimingMap table<SBJ__RoleKey, SBJ__RoleTiming>
---@param delta number Seconds
local function updateRoleTimings(roleTimingMap, delta)
  if delta <= 0 then
    return
  end

  for _, timing in pairs(roleTimingMap) do
    timing.startTime = timing.startTime + delta
    timing.endTime = timing.endTime + delta

    if timing.timeOnStation then
      timing.timeOnStation = timing.timeOnStation + delta
    end
  end
end

---@param roleTimingMap table<SBJ__RoleKey, SBJ__RoleTiming>
---@return number # Unix timestamp in seconds
local function getEarliestTakeoff(roleTimingMap)
  local earliestTakeoff = nil
  for _, timing in pairs(roleTimingMap) do
    if not earliestTakeoff or timing.startTime < earliestTakeoff then
      earliestTakeoff = timing.startTime
    end
  end

  return earliestTakeoff or GameApi.ScenEdit_CurrentTime()
end

---@param packageData SBJ__PackageTemplate
---@param timingConfig SBJ__AirTimingConfig
---@return number|nil # Unix timestamp in seconds, or nil when unscheduled
local function calculateStrikerTimeOnTarget(packageData, timingConfig)
  if packageData.striker.timeOnStation then
    return Utils.parseDatetimeToTimestamp(packageData.striker.timeOnStation)
  end

  if packageData.striker.startTime then
    return Utils.parseDatetimeToTimestamp(packageData.striker.startTime) +
        resolveRoleFlightTime(packageData, "striker", timingConfig)
  end

  return nil
end

---@param roleData SBJ__MissionDeploymentDescriptor
---@param timing SBJ__RoleTiming
local function setRoleTiming(roleData, timing)
  roleData.startTime = os.date(constants.UTC_DATE_FORMAT, timing.startTime) --[[@as string]]
  if timing.timeOnStation then
    roleData.timeOnStation = os.date(constants.UTC_DATE_FORMAT, timing.timeOnStation) --[[@as string]]
  else
    roleData.timeOnStation = nil
  end

  roleData.endTime = os.date(constants.UTC_DATE_FORMAT, timing.endTime) --[[@as string]]
end

---@param config SBJ__Config
---@param packageData SBJ__PackageTemplate
---@param previousPackage SBJ__Package|nil
---@param strikeInterval integer Seconds
---@return SBJ__Package
function PackageTiming.createPackageWithTiming(config, packageData, previousPackage, strikeInterval)
  local timingConfig = config.red.air.timing
  local strikerTimeOnTarget = calculateStrikerTimeOnTarget(packageData, timingConfig) or
      GameApi.ScenEdit_CurrentTime()
  local roleTimingMap = buildRoleTimings(packageData, strikerTimeOnTarget, timingConfig)
  local earliestAllowedTakeoff = GameApi.ScenEdit_CurrentTime() +
      packageData.timeToReady + timingConfig.assignmentSafetyMargin
  local readinessShift = earliestAllowedTakeoff - getEarliestTakeoff(roleTimingMap)
  local intervalShift = 0

  if previousPackage then
    local previousTimeOnTarget = calculateStrikerTimeOnTarget(previousPackage, timingConfig)
    if previousTimeOnTarget then
      intervalShift = previousTimeOnTarget + strikeInterval - strikerTimeOnTarget
    end
  end

  local scheduleShift = math.max(0, readinessShift, intervalShift)
  updateRoleTimings(roleTimingMap, scheduleShift)

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]
    if roleData and roleTimingMap[role] then
      setRoleTiming(roleData, roleTimingMap[role])
    end
  end

  ---@cast packageData SBJ__Package
  packageData.loadoutStatus = {
    isLoadoutInitiated = false,
    loadoutInitiatedTime = nil,
    expectedReadyTime = nil,
    loadoutStartTime = nil
  }
  packageData.hasLaunched = false

  return packageData
end

return PackageTiming
