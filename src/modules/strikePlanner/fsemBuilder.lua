local GameApi = require("src.utils.gameApi")
local Utils = require("src.utils.utils")
local LogFormat = require("src.utils.logFormat")
local MissileSystem = require("src.modules.missileSystem.init")
local DynamicPlan = require("src.modules.strikePlanner.dynamicPlan")
local constants = require("src.core.constants")

local FsemBuilder = {}

local READINESS = constants.MISSILE_SYSTEM_READINESS

local ASSIGNED_STATUS = "assigned"

local READINESS_COUNTERS = {
  { status = READINESS.READY,          field = "launcherAvailable" },
  { status = ASSIGNED_STATUS,          field = "launcherAssigned" },
  { status = READINESS.UNIT_NOT_FOUND, field = "launcherNotFound" },
  { status = READINESS.NO_STATE,       field = "launcherContextNotFound" },
  { status = READINESS.NOT_HIDDEN,     field = "launcherBadState" },
  { status = READINESS.LOW_AMMO,       field = "launcherLowAmmo" },
}

local PROCESS_REASON = {
  INSUFFICIENT_TARGETS = "insufficient_targets",
  NO_AVAILABLE_LAUNCHERS = "no_available_launchers",
  NO_VALID_TASKS = "no_valid_tasks"
}

local RETRYABLE_REASON = {
  [PROCESS_REASON.INSUFFICIENT_TARGETS] = true,
  [PROCESS_REASON.NO_AVAILABLE_LAUNCHERS] = true
}

local LOG_SCOPE = "dynamicGroundOperations"
local LOG_ACTION = "Process operations"
local NO_LAUNCHERS_FIELDS = { launchers = "none" }

-- ============================================================================
-- Launcher Readiness Count
-- ============================================================================

---@return SBJ__LauncherReadinessCount
local function createReadinessCount()
  local readinessCount = {}

  for _, counter in ipairs(READINESS_COUNTERS) do
    readinessCount[counter.status] = 0
  end

  return readinessCount
end

---@param readinessCount SBJ__LauncherReadinessCount
---@param status string
local function updateReadinessCount(readinessCount, status)
  if readinessCount[status] ~= nil then
    readinessCount[status] = readinessCount[status] + 1
  end
end

---@param readinessCount SBJ__LauncherReadinessCount
---@return table<string, any> # Non-zero readiness log fields, or NO_LAUNCHERS_FIELDS
local function formatReadinessCount(readinessCount)
  local statusFields = {}
  local hasAnyCount = false

  for _, counter in ipairs(READINESS_COUNTERS) do
    local count = readinessCount[counter.status] or 0
    if count > 0 then
      statusFields[counter.field] = count
      hasAnyCount = true
    end
  end

  if not hasAnyCount then
    return NO_LAUNCHERS_FIELDS
  end

  return statusFields
end

-- ============================================================================
-- Launcher Availability
-- ============================================================================

---@param plannerState SBJ__StrikePlannerState
---@return table<string, boolean> # Assigned launcher names keyed by launcher name
local function collectAssignedLauncherNames(plannerState)
  local assignedLauncherNameSet = {}

  for _, matrix in pairs(plannerState.ground.fireSupportPlan) do
    if not matrix.isFinished and matrix.isActivated then
      for _, task in ipairs(matrix.fireSupportTasks) do
        if not task.isFinished then
          for _, launcherName in ipairs(task.launcherNames) do
            assignedLauncherNameSet[launcherName] = true
          end
        end
      end
    end
  end

  return assignedLauncherNameSet
end

---@param launcherCache table<string, CMO__Unit|false>
---@param launcherName string
---@return CMO__Unit|nil # nil when unit no longer exists
local function getCachedLauncher(launcherCache, launcherName)
  local actualUnit = launcherCache[launcherName]
  if actualUnit == nil then
    -- Cache misses as false: ScenEdit_GetUnit logs a stack trace on every missing unit.
    actualUnit = GameApi.ScenEdit_GetUnit(launcherName) or false
    launcherCache[launcherName] = actualUnit
  end

  return actualUnit or nil
end

---@param plannerState SBJ__StrikePlannerState
---@param missileSystemType string
---@param launcherName string
---@param passCtx SBJ__FsemPassContext
---@return string # ASSIGNED_STATUS or a constants.MISSILE_SYSTEM_READINESS value
local function evaluateLauncherReadiness(plannerState, missileSystemType, launcherName, passCtx)
  if passCtx.assignedLauncherNames[launcherName] then
    return ASSIGNED_STATUS
  end

  return MissileSystem.evaluateReadiness(passCtx.config, plannerState.ground, constants.SIDES.RED, {
    missileSystemType = missileSystemType,
    launcherName = launcherName,
    getUnit = function(name)
      return getCachedLauncher(passCtx.launcherCache, name)
    end,
  })
end

---@param plannerState SBJ__StrikePlannerState
---@param taskTemplate SBJ__FireSupportTaskTemplate
---@param readinessCount SBJ__LauncherReadinessCount
---@param passCtx SBJ__FsemPassContext
---@return string[] # Ready launcher names
local function filterAvailableLaunchers(plannerState, taskTemplate, readinessCount, passCtx)
  local availableLaunchers = {}

  for _, launcherName in ipairs(taskTemplate.launcherNames) do
    local status = evaluateLauncherReadiness(plannerState, taskTemplate.missileSystemType, launcherName, passCtx)
    updateReadinessCount(readinessCount, status)

    if status == READINESS.READY then
      table.insert(availableLaunchers, launcherName)
    end
  end

  return availableLaunchers
end

-- ============================================================================
-- Task Construction
-- ============================================================================

---@param matrixStartTime integer Unix timestamp in seconds
---@param strikeInterval integer Seconds
---@param slotIndex integer
---@return string # UTC datetime string
local function buildTaskStartTime(matrixStartTime, strikeInterval, slotIndex)
  return os.date(constants.UTC_DATE_FORMAT, matrixStartTime + (slotIndex * strikeInterval)) --[[@as string]]
end

---@param assignedLauncherNameSet table<string, boolean>
---@param availableLaunchers string[]
local function setLaunchersAssigned(assignedLauncherNameSet, availableLaunchers)
  for _, launcherName in ipairs(availableLaunchers) do
    assignedLauncherNameSet[launcherName] = true
  end
end

---@param plannerState SBJ__StrikePlannerState
---@param matrixTemplate SBJ__FireSupportExecutionMatrixTemplate
---@param targetsByTaskIndex table<integer, string[]>
---@param passCtx SBJ__FsemPassContext
---@return SBJ__FireSupportTask[] fireSupportTasks
---@return SBJ__LauncherReadinessCount readinessCount
---@return number launcherBlockedTaskCount
local function buildExecutableTasks(plannerState, matrixTemplate, targetsByTaskIndex, passCtx)
  local fireSupportTasks = {}
  local readinessCount = createReadinessCount()
  local launcherBlockedTaskCount = 0
  local slotIndex = 0

  for taskIndex, taskTemplate in ipairs(matrixTemplate.fireSupportTasks) do
    local targets = targetsByTaskIndex[taskIndex]
    if targets then
      slotIndex = slotIndex + 1
      local availableLaunchers = filterAvailableLaunchers(
        plannerState,
        taskTemplate,
        readinessCount,
        passCtx
      )

      if #availableLaunchers == 0 then
        launcherBlockedTaskCount = launcherBlockedTaskCount + 1
      else
        local task = Utils.deepCopy(taskTemplate) --[[@as SBJ__FireSupportTask]]
        task.launcherNames = availableLaunchers
        task.startTime = buildTaskStartTime(passCtx.currentTime, matrixTemplate.strikeInterval, slotIndex)
        task.isFinished = false
        task.target.list = targets

        setLaunchersAssigned(passCtx.assignedLauncherNames, availableLaunchers)
        table.insert(fireSupportTasks, task)
      end
    end
  end

  return fireSupportTasks, readinessCount, launcherBlockedTaskCount
end

-- ============================================================================
-- Operation Processing
-- ============================================================================

---@param matrixTemplate SBJ__FireSupportExecutionMatrixTemplate
---@param matrixName string
---@param fireSupportTasks SBJ__FireSupportTask[]
---@param createdAt integer Unix timestamp in seconds
---@return SBJ__FireSupportExecutionMatrix
local function buildMatrix(matrixTemplate, matrixName, fireSupportTasks, createdAt)
  ---@type SBJ__FireSupportExecutionMatrix
  local matrix = {
    name = matrixName,
    isActivated = true,
    isFinished = false,
    isFirstWave = matrixTemplate.isFirstWave,
    allLaunchersInPosition = false,
    fireSupportTasks = fireSupportTasks,
    createdAt = createdAt,
    -- Ground dynamic FSP is TOT-oriented; interval is disabled after generation.
    strikeInterval = 0
  }

  return matrix
end

---@param plannerState SBJ__StrikePlannerState
---@param matrixTemplate SBJ__FireSupportExecutionMatrixTemplate
---@param targetsByTaskIndex table<integer, string[]>
---@param passCtx SBJ__FsemPassContext
---@return SBJ__DynamicPlanDraft|nil draft Matrix draft, or nil when no task survived
---@return SBJ__OperationProcessResult|nil failure Failure result, or nil on success
local function buildMatrixDraft(plannerState, matrixTemplate, targetsByTaskIndex, passCtx)
  local fireSupportTasks, readinessCount, launcherBlockedTaskCount = buildExecutableTasks(
    plannerState,
    matrixTemplate,
    targetsByTaskIndex,
    passCtx
  )
  local statusFields = formatReadinessCount(readinessCount)

  if #fireSupportTasks == 0 then
    local isRetryable = launcherBlockedTaskCount > 0

    return nil, {
      success = false,
      tag = isRetryable and "SKIP" or "FAIL",
      reason = isRetryable and PROCESS_REASON.NO_AVAILABLE_LAUNCHERS or PROCESS_REASON.NO_VALID_TASKS,
      fields = statusFields
    }
  end

  return {
    fields = statusFields,
    buildPlan = function(matrixName)
      return buildMatrix(matrixTemplate, matrixName, fireSupportTasks, passCtx.currentTime)
    end
  }
end

-- ============================================================================
-- Stale Matrix Retirement
-- ============================================================================

---@param matrix SBJ__FireSupportExecutionMatrix
---@param currentTime integer Unix timestamp in seconds
---@param staleAfterSec number Seconds
---@return boolean # True if matrix age exceeds staleAfterSec
local function isMatrixStale(matrix, currentTime, staleAfterSec)
  return (currentTime - matrix.createdAt) > staleAfterSec
end

---@param plannerState SBJ__StrikePlannerState
---@param currentTime integer Unix timestamp in seconds
---@param staleAfterSec number Seconds
---@param opReport SBJ__LogReport
local function retireStaleMatrices(plannerState, currentTime, staleAfterSec, opReport)
  for _, matrix in pairs(plannerState.ground.fireSupportPlan) do
    if not matrix.isFinished and matrix.isActivated and isMatrixStale(matrix, currentTime, staleAfterSec) then
      matrix.isFinished = true

      for _, task in ipairs(matrix.fireSupportTasks) do
        if not task.isFinished then
          MissileSystem.abortFireTask(plannerState.ground, task.missileSystemType, task.launcherNames)
        end
      end

      opReport.add("WARN", {
        matrix = matrix.name,
        reason = "fsem_stale_timeout",
        ageSec = currentTime - matrix.createdAt
      })
    end
  end
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
function FsemBuilder.build(config, plannerState, contacts)
  local currentTime = GameApi.ScenEdit_CurrentTime()
  local opReport = LogFormat.report(constants.TAGS.DYNAMIC_OPERATIONS, LOG_SCOPE, LOG_ACTION)

  -- Retire before building so freed launchers are assignable on this tick and quiet ticks.
  retireStaleMatrices(plannerState, currentTime, config.red.recon.fsemStaleAfterSec, opReport)

  ---@type SBJ__FsemPassContext
  local passCtx = {
    config = config,
    currentTime = currentTime,
    launcherCache = {},
    assignedLauncherNames = collectAssignedLauncherNames(plannerState)
  }

  local result = DynamicPlan.process(config, plannerState, contacts, {
    operationType = "ground",
    currentTime = currentTime,
    retryableReasonSet = RETRYABLE_REASON,
    noTargetsReason = PROCESS_REASON.INSUFFICIENT_TARGETS,
    noTargetsFields = function() return NO_LAUNCHERS_FIELDS end,
    build = function(matrixTemplate, targetsByTaskIndex)
      return buildMatrixDraft(plannerState, matrixTemplate, targetsByTaskIndex, passCtx)
    end
  })

  for _, entry in ipairs(result.entries) do
    opReport.add(entry.tag, entry.fields, entry.outcome.details)
  end

  opReport.emit()
end

return FsemBuilder
