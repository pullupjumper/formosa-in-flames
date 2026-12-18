local GameUtils = require("src.utils.gameUtils")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local LogFormat = require("src.utils.logFormat")
local Utils = require("src.utils.utils")
local constants = require("src.core.constants")

local Recon = {}

local ENTRY_TYPE = {
  UAV = "UAV",
  SATELLITE = "satellite",
  SIGINT = "SIGINT"
}

local MAX_TRACKING_DISTANCE_NM = 1000
local WZ8_INITIAL_ALTITUDE = 20574
local WZ8_INITIAL_HEADING = 180
local WZ8_INITIAL_SPEED = 3300

-- ============================================================================
-- Unit Launch
-- ============================================================================

---@param params SBJ__LaunchUnitsParams
---@return CMO__Unit[]
local function launchUnits(params)
  local baseGUID, course, unitCount = params.baseGUID, params.course, params.unitCount
  local unitDBID, unitType = params.unitDBID, params.unitType
  local base = GameApi.ScenEdit_GetUnit(baseGUID)
  if not base then
    return {}
  end

  local count = 0
  local launched = {}

  -- Empty hangars may omit embarkedUnits; throwing aborts the tick before save.
  local embarked = base.embarkedUnits and base.embarkedUnits[unitType]
  if not embarked or #embarked == 0 then
    return {}
  end

  for _, guid in ipairs(embarked) do
    local candidate = GameApi.ScenEdit_GetUnit(guid)

    if candidate and candidate.dbid == unitDBID and candidate.readytime_v == 0 then
      GameApi.ScenEdit_SetDoctrine({ guid = candidate.guid, }, { automatic_evasion = false })
      candidate:Launch(true)
      candidate.course = course
      count = count + 1
      table.insert(launched, candidate)
    end

    if count >= unitCount then
      break
    end
  end

  return launched
end

---@param wz8GUID string
---@param reason string
---@return nil
local function abortWZ8Launch(wz8GUID, reason)
  GameApi.ScenEdit_DeleteUnit({ guid = wz8GUID })
  Logger.error(LogFormat.line("FAIL", {
    module = constants.TAGS.RECON,
    scope = "launchWZ8",
    guid = wz8GUID,
    action = "abort_launch",
    reason = reason
  }))

  return nil
end

---@param h6n CMO__Unit
---@param course CMO__Waypoint[]
---@return CMO__Unit|nil # nil if spawning or configuring the WZ-8 failed
local function createWZ8(h6n, course)
  local wz8 = GameApi.ScenEdit_AddUnit({
    side = constants.SIDES.RED,
    type = "Aircraft",
    name = "WZ-8",
    dbid = constants.PLATFORMS.WZ8,
    latitude = h6n.latitude,
    longitude = h6n.longitude,
    loadoutid = constants.LOADOUTS.WZ8_RECON,
    altitude = WZ8_INITIAL_ALTITUDE,
    heading = WZ8_INITIAL_HEADING,
    speed = WZ8_INITIAL_SPEED
  })
  if not wz8 then
    return nil
  end

  local updatedUnit = GameApi.ScenEdit_UpdateUnit({
    guid = wz8.guid,
    mode = "add_sensor",
    dbid = constants.SENSORS.WZ8_RADAR,
    arc_detect = constants.SENSOR_ARCS,
    arc_track = constants.SENSOR_ARCS
  })
  if not updatedUnit then
    return abortWZ8Launch(wz8.guid, "add_sensor_failed")
  end

  -- ScenEdit_SetUnit return value is not guaranteed truthy; intentionally unchecked.
  GameApi.ScenEdit_SetUnit({ guid = wz8.guid, base = constants.BASES.LONGTIAN_AAB })

  if not GameApi.ScenEdit_SetEMCON("Unit", wz8.guid, "Radar=Active") then
    return abortWZ8Launch(wz8.guid, "set_emcon_failed")
  end

  wz8.course = course
  h6n.course = nil
  h6n:RTB(true)

  return wz8
end

---Find the unsettled UAV entry for unitGUID, ignoring settled entries that may hold a stale GUID
---@param queue SBJ__ReconQueueEntry[]
---@param unitGUID string
---@return SBJ__ReconUAVEntry|nil # nil when no unsettled UAV entry matches unitGUID
local function findActiveUAVEntry(queue, unitGUID)
  for _, entry in ipairs(queue) do
    if entry.type == ENTRY_TYPE.UAV and entry.unitGUID == unitGUID and not entry.isFinished then
      return entry
    end
  end

  return nil
end

---@param reconState SBJ__ReconState
---@param h6n CMO__Unit
---@return CMO__Unit|nil # nil when no active entry matches h6n or launch failed
function Recon.launchWZ8(reconState, h6n)
  local entry = findActiveUAVEntry(reconState.queue, h6n.guid)
  if not entry then
    return nil
  end

  local wz8 = createWZ8(h6n, constants.COURSES.WZ8)
  if not wz8 then
    return nil
  end

  entry.unitGUID = wz8.guid

  Logger.log(constants.TAGS.RECON, LogFormat.line("OK", {
    scope = "launchWZ8",
    unit = wz8.name,
    guid = wz8.guid,
    carrier = h6n.name,
    carrierGuid = h6n.guid,
    action = "launch_wz8"
  }))

  return wz8
end

-- ============================================================================
-- Recon Flight Management
-- ============================================================================

---@param reconConfig SBJ__ReconConfig
---@param shortcut "skipTransit"|"skipEndTime"
---@return boolean # True if debug is on and the shortcut is set
local function isDebugShortcut(reconConfig, shortcut)
  local debug = reconConfig.debug
  return debug ~= nil and debug.enabled == true and debug[shortcut] == true
end

---@param entry SBJ__ReconUAVEntry
---@return SBJ__LogResult
local function startLaunchPhase(entry)
  if not GameUtils.isAfterStartTime(entry.takeoffTime) then
    return { tag = "SKIP", fields = { base = entry.baseGUID, reason = "takeoff_time_not_reached" } }
  end

  local launchedUnit = launchUnits({
    baseGUID = entry.baseGUID,
    course = entry.course,
    unitCount = 1,
    unitDBID = entry.unitDBID,
    unitType = "Aircraft"
  })[1]
  if not launchedUnit then
    return { tag = "FAIL", fields = { base = entry.baseGUID, reason = "launch_failed" } }
  end

  entry.unitGUID = launchedUnit.guid
  entry.hasLaunched = true

  return {
    tag = "OK",
    fields = {
      unit = launchedUnit.name,
      guid = launchedUnit.guid,
      base = entry.baseGUID,
      template = entry.templateId,
      endTime = entry.endTime,
      action = "launch"
    }
  }
end

---@param entry SBJ__ReconUAVEntry
---@param reconUnit CMO__Unit
---@return boolean isUpdated True if course was updated
---@return SBJ__LogResult result
local function updateTrackingCourse(entry, reconUnit)
  local trackingSpeed = entry.trackingSpeed or entry.speed
  if not trackingSpeed then
    return false, {
      tag = "FAIL",
      fields = { unit = reconUnit.name, guid = reconUnit.guid, reason = "speed_not_configured" }
    }
  end

  local target = GameApi.ScenEdit_GetContact(constants.SIDES.RED, entry.trackingTargetGUID)
  if not target then
    return false, {
      tag = "FAIL",
      fields = {
        unit = reconUnit.name,
        guid = reconUnit.guid,
        target = entry.trackingTargetGUID,
        reason = "tracking_target_lost"
      }
    }
  end

  reconUnit.course = { {
    latitude = target.latitude,
    longitude = target.longitude,
    desiredSpeed = trackingSpeed,
    presetThrottle = "Military"
  } }

  return true, {
    tag = "OK",
    fields = {
      unit = reconUnit.name,
      guid = reconUnit.guid,
      target = entry.trackingTargetGUID,
      action = "update_tracking"
    }
  }
end

---@param completed SBJ__ReconQueueEntry[]
---@param entry SBJ__ReconQueueEntry
---@param success boolean
local function settleReconMission(completed, entry, success)
  if entry.isFinished then
    return
  end

  entry.isFinished = true

  -- Never cleared so a re-tracked entry does not schedule its wave twice.
  if success and not entry.hasScheduledOperations then
    entry.hasScheduledOperations = true
    table.insert(completed, entry)
  end
end

---@param entry SBJ__ReconUAVEntry
---@param opts? SBJ__ResolveDestroyedUAVOutcomeOpts
---@return boolean success True if endTime was reached before loss
---@return SBJ__LogResult result
local function resolveDestroyedUAVOutcome(entry, opts)
  if opts and opts.isEndTimeReached then
    return true, {
      tag = "OK",
      fields = { guid = entry.unitGUID, state = "destroyed", result = "success", reason = "end_time_reached" }
    }
  end

  return false, {
    tag = "FAIL",
    fields = { guid = entry.unitGUID, state = "destroyed", result = "failed", reason = "destroyed_before_end_time" }
  }
end

---@param entry SBJ__ReconUAVEntry
---@param reconUnit CMO__Unit
---@return boolean shouldSettle True if the mission should settle as successful
---@return SBJ__LogResult result
local function resolvePostCourseUAVAction(entry, reconUnit)
  if entry.isTracking and entry.trackingTargetGUID then
    local isUpdated, trackingResult = updateTrackingCourse(entry, reconUnit)
    if isUpdated then
      return false, trackingResult
    end

    trackingResult.fields.state = "tracking_failed"
    trackingResult.fields.missionStatus = "completed"

    return true, trackingResult
  end

  return true, {
    tag = "OK",
    fields = { unit = reconUnit.name, guid = reconUnit.guid, action = "complete_mission" }
  }
end

---@param reconConfig SBJ__ReconConfig
---@param completed SBJ__ReconQueueEntry[]
---@param entry SBJ__ReconUAVEntry
---@return SBJ__LogResult|nil # nil when entry is already finished
local function processUAVEntry(reconConfig, completed, entry)
  if not entry.hasLaunched then
    return startLaunchPhase(entry)
  end

  if entry.isFinished then
    return nil
  end

  local reconUnit = GameApi.ScenEdit_GetUnit(entry.unitGUID)
  local isEndTimeReached = GameUtils.isAfterStartTime(entry.endTime)

  if not reconUnit then
    local success, result = resolveDestroyedUAVOutcome(entry, { isEndTimeReached = isEndTimeReached })
    settleReconMission(completed, entry, success)

    return result
  end

  if #reconUnit.course > 0 then
    return {
      tag = "SKIP",
      fields = { unit = reconUnit.name, guid = reconUnit.guid, state = "in_flight", reason = "course_not_completed" }
    }
  end

  if not isEndTimeReached and not isDebugShortcut(reconConfig, "skipEndTime") then
    return {
      tag = "SKIP",
      fields = { unit = reconUnit.name, guid = reconUnit.guid, state = "waiting_end_time", endTime = entry.endTime }
    }
  end

  local shouldSettle, result = resolvePostCourseUAVAction(entry, reconUnit)
  if shouldSettle then
    settleReconMission(completed, entry, true)
  end

  return result
end

---@param completed SBJ__ReconQueueEntry[]
---@param entry SBJ__ReconPassiveEntry
---@return SBJ__LogResult|nil # nil when entry is already finished
local function processPassiveEntry(completed, entry)
  if entry.isFinished then
    return nil
  end

  local isEndTimeReached = GameUtils.isAfterStartTime(entry.endTime)
  if not isEndTimeReached then
    return { tag = "SKIP", fields = { state = "waiting_end_time", endTime = entry.endTime } }
  end

  settleReconMission(completed, entry, true)

  return { tag = "OK", fields = { action = "complete_mission", endTime = entry.endTime } }
end

-- ============================================================================
-- Target Tracking
-- ============================================================================

---@param queue SBJ__ReconQueueEntry[]
---@param targetGUID string
---@return boolean # True if an active UAV is tracking targetGUID
local function isTargetAlreadyTracked(queue, targetGUID)
  for _, entry in ipairs(queue) do
    if entry.type == ENTRY_TYPE.UAV and
        entry.trackingTargetGUID == targetGUID and
        entry.unitGUID and
        not entry.isFinished then
      local unit = GameApi.ScenEdit_GetUnit(entry.unitGUID)
      if unit then
        return true
      end
    end
  end

  return false
end

---@param queue SBJ__ReconQueueEntry[]
---@param unitGUID string
---@return SBJ__ReconUAVEntry|nil # nil when no UAV entry matches unitGUID
local function findQueueEntryByUnitGUID(queue, unitGUID)
  for _, entry in ipairs(queue) do
    if entry.type == ENTRY_TYPE.UAV and entry.unitGUID == unitGUID then
      return entry
    end
  end

  return nil
end

---@param queue SBJ__ReconQueueEntry[]
---@param unitGUID string
---@return boolean # True if the UAV is committed to an active tracking target
local function isUAVAlreadyTracking(queue, unitGUID)
  local entry = findQueueEntryByUnitGUID(queue, unitGUID)
  return entry ~= nil and entry.trackingTargetGUID ~= nil and not entry.isFinished
end

---@param queue SBJ__ReconQueueEntry[]
---@param sideUnits CMO__SideUnit[]
---@param uavDBID number
---@param target CMO__Contact
---@return CMO__Unit|nil # nil if no available UAV is within MAX_TRACKING_DISTANCE_NM
local function findClosestUAV(queue, sideUnits, uavDBID, target)
  local uav = nil
  local minDistance = MAX_TRACKING_DISTANCE_NM

  for _, sideUnit in ipairs(sideUnits) do
    local candidate = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if candidate and candidate.dbid == uavDBID and candidate.condition == "Airborne"
        and not isUAVAlreadyTracking(queue, candidate.guid) then
      local distance = GameApi.Tool_Range({
        latitude = candidate.latitude,
        longitude = candidate.longitude
      }, target.guid)

      if distance and distance < minDistance then
        minDistance = distance
        uav = candidate
      end
    end
  end

  return uav
end

---@param queueEntry SBJ__ReconUAVEntry
---@param targetGUID string
local function assignTrackingMission(queueEntry, targetGUID)
  queueEntry.isTracking = true
  queueEntry.trackingTargetGUID = targetGUID
  queueEntry.isFinished = false
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param reconConfig SBJ__ReconConfig
---@param reconState SBJ__ReconState
---@return SBJ__ReconQueueEntry[] # Entries settled successfully for the first time this tick
function Recon.processQueue(reconConfig, reconState)
  local completed = {}
  local hasRows = false
  local report = LogFormat.report(constants.TAGS.RECON, "reconQueue", "Process queue")

  for _, entry in ipairs(reconState.queue) do
    local result
    if entry.type == ENTRY_TYPE.UAV then
      result = processUAVEntry(reconConfig, completed, entry)
    elseif entry.type == ENTRY_TYPE.SATELLITE or entry.type == ENTRY_TYPE.SIGINT then
      result = processPassiveEntry(completed, entry)
    end

    if result then
      hasRows = true
      result.fields.entryType = entry.type
      report.add(result.tag, result.fields)
    end
  end

  if hasRows then
    local currentTime = GameApi.ScenEdit_CurrentTime()
    local totals = currentTime and { time = os.date(constants.UTC_DATE_FORMAT, currentTime) } or nil
    report.emit(totals)
  end

  return completed
end

---@param reconConfig SBJ__ReconConfig
---@param reconState SBJ__ReconState
---@param unit CMO__Unit
function Recon.skipTransit(reconConfig, reconState, unit)
  if not isDebugShortcut(reconConfig, "skipTransit") then
    return
  end

  local entry = findActiveUAVEntry(reconState.queue, unit.guid)
  if not entry or #entry.course < 2 then
    return
  end

  local course = Utils.deepCopy(entry.course)
  table.remove(course, 1)
  GameUtils.teleport(unit, course[1], course)
end

---@param reconState SBJ__ReconState
---@param sideUnits CMO__SideUnit[]
---@param uavDBID number
---@param target CMO__Contact
---@return boolean # True if a UAV was assigned to track target
local function trackTarget(reconState, sideUnits, uavDBID, target)
  local uav = findClosestUAV(reconState.queue, sideUnits, uavDBID, target)
  if not uav then
    Logger.log(constants.TAGS.RECON, LogFormat.line("SKIP", {
      scope = "targetTracking",
      target = target.guid,
      platformDBID = uavDBID,
      reason = "no_available_uav"
    }))

    return false
  end

  local queueEntry = findQueueEntryByUnitGUID(reconState.queue, uav.guid)
  if not queueEntry then
    Logger.error(LogFormat.line("FAIL", {
      module = constants.TAGS.RECON,
      scope = "targetTracking",
      unit = uav.name,
      guid = uav.guid,
      target = target.guid,
      reason = "uav_not_in_recon_queue"
    }))

    return false
  end

  assignTrackingMission(queueEntry, target.guid)
  Logger.log(constants.TAGS.RECON, LogFormat.line("OK", {
    scope = "targetTracking",
    unit = uav.name,
    guid = uav.guid,
    target = target.guid,
    action = "assign_tracking"
  }))

  return true
end

---@param reconState SBJ__ReconState
---@param requests SBJ__TrackingRequestEntry[]
function Recon.trackTargets(reconState, requests)
  local aircraft
  for _, request in ipairs(requests) do
    if not isTargetAlreadyTracked(reconState.queue, request.target.guid) then
      if aircraft == nil then
        local side = GameApi.VP_GetSide({ side = constants.SIDES.RED })
        aircraft = side and side:unitsBy(constants.UNIT_TYPES.AIRCRAFT) or false
      end

      if not aircraft then
        return
      end

      trackTarget(reconState, aircraft, request.platformDBID, request.target)
    end
  end
end

---@param reconConfig SBJ__ReconConfig
---@param reconState SBJ__ReconState
function Recon.initQueue(reconConfig, reconState)
  local entries = Utils.deepCopy(reconConfig.queue)

  for _, entry in ipairs(entries) do
    ---@cast entry SBJ__ReconQueueEntry
    entry.hasScheduledOperations = false
    entry.isFinished = false

    if entry.type == ENTRY_TYPE.UAV then
      entry.hasLaunched = false
    end
  end

  reconState.queue = entries
end

---@param reconState SBJ__ReconState
---@return SBJ__ReconQueueEntry|nil mostRecentEntry Latest ended satellite entry, or nil when none has ended
---@return SBJ__ReconQueueEntry|nil nextEntry Earliest future satellite entry, or nil when none exists
local function findSatellitePassWindow(reconState)
  return Utils.bracketByTime(reconState.queue, GameApi.ScenEdit_CurrentTime(), function(entry)
    -- Only satellite passes anchor the window so prior UAVs do not skew it.
    if entry.type == ENTRY_TYPE.SATELLITE then
      return Utils.parseDatetimeToTimestamp(entry.endTime)
    end

    return nil
  end)
end

---@param reconState SBJ__ReconState
---@param templateId string
---@param mostRecentEntry SBJ__ReconQueueEntry|nil
---@param nextEntry SBJ__ReconQueueEntry
---@return SBJ__ReconUAVEntry|nil # nil if no unfinished entry covers the window
local function findMatchingUAVEntry(reconState, templateId, mostRecentEntry, nextEntry)
  local mostRecentTimestamp = mostRecentEntry and Utils.parseDatetimeToTimestamp(mostRecentEntry.endTime) or -1
  local nextTimestamp = Utils.parseDatetimeToTimestamp(nextEntry.endTime)

  for _, entry in ipairs(reconState.queue) do
    if not entry.isFinished and entry.type == ENTRY_TYPE.UAV
        and entry.templateId == templateId then
      local takeoffTimestamp = Utils.parseDatetimeToTimestamp(entry.takeoffTime)
      local endTimestamp = Utils.parseDatetimeToTimestamp(entry.endTime)

      if takeoffTimestamp > mostRecentTimestamp and
          takeoffTimestamp <= nextTimestamp and
          endTimestamp > mostRecentTimestamp and
          endTimestamp <= nextTimestamp then
        return entry
      end
    end
  end

  return nil
end

---@param reconState SBJ__ReconState
---@param entryTemplate SBJ__ReconUAVTemplate
---@param startTime string|nil
---@return SBJ__ReconUAVEntry|nil # nil if skipped (covered window or past next satellite pass)
function Recon.addEntry(reconState, entryTemplate, startTime)
  local entry = Utils.deepCopy(entryTemplate)
  ---@cast entry SBJ__ReconUAVEntry
  local _, flightTime = GameUtils.calculatePathDistanceAndTime(entry.course, entry.speed)
  local startTimestamp = startTime and Utils.parseDatetimeToTimestamp(startTime) or GameApi.ScenEdit_CurrentTime()
  local endTime = startTimestamp + flightTime
  local mostRecentEntry, nextEntry = findSatellitePassWindow(reconState)
  if not nextEntry then
    return nil
  end

  local matchingUAVEntry = findMatchingUAVEntry(reconState, entryTemplate.templateId, mostRecentEntry, nextEntry)
  if matchingUAVEntry then
    return nil
  end

  local nextEntryTimestamp = Utils.parseDatetimeToTimestamp(nextEntry.endTime)
  if endTime > nextEntryTimestamp then
    return nil
  end

  entry.takeoffTime = os.date(constants.UTC_DATE_FORMAT, startTimestamp) --[[@as string]]
  entry.endTime = os.date(constants.UTC_DATE_FORMAT, endTime) --[[@as string]]
  entry.hasLaunched = false
  entry.isFinished = false
  entry.hasScheduledOperations = false
  entry.trackingTargetGUID = nil
  table.insert(reconState.queue, entry)

  return entry
end

return Recon
