local Utils = require("src.utils.utils")
local OperationBatch = require("src.modules.strikePlanner.operationBatch")
local PackageRole = require("src.modules.strikePlanner.packageRole")

local ScheduleView = {}

-- ============================================================================
-- Helpers
-- ============================================================================

---@param entry SBJ__ReconQueueEntry
---@return SBJ__ScheduleReconEntry
local function buildReconEntry(entry)
  return {
    type = entry.type,
    label = entry.templateId or entry.reconObjectiveId or entry.type,
    reconObjectiveId = entry.reconObjectiveId,
    startTime = entry.takeoffTime and Utils.parseDatetimeToTimestamp(entry.takeoffTime) or nil,
    endTime = Utils.parseDatetimeToTimestamp(entry.endTime),
    hasLaunched = entry.hasLaunched,
    isFinished = entry.isFinished,
    hasScheduledOperations = entry.hasScheduledOperations,
    unitGUID = entry.unitGUID,
  }
end

---@param operationBatch SBJ__ReconTriggeredOperationBatch
---@param windowSec number Seconds
---@return SBJ__ScheduleOperationBatch
local function buildOperationBatch(operationBatch, windowSec)
  local operations = {}
  for _, operation in ipairs(operationBatch.operations) do
    table.insert(operations, {
      type = operation.type,
      name = (operation.template and operation.template.name) or "unknown",
      isExecuted = operation.executed,
      planName = operation.planName,
    })
  end

  local triggerTime = OperationBatch.resolveTriggerTime(operationBatch)

  return {
    type = operationBatch.type,
    reconTime = Utils.parseDatetimeToTimestamp(operationBatch.time),
    triggerTime = triggerTime,
    windowEndTime = triggerTime + windowSec,
    isExecuted = operationBatch.executed,
    operations = operations,
  }
end

---@param packageData SBJ__Package
---@param index integer
---@return SBJ__SchedulePackage
local function buildPackage(packageData, index)
  local roles = {}
  local label

  for _, role in ipairs(PackageRole.ALL) do
    local roleData = packageData[role]
    if roleData and roleData.startTime then
      local missionNames = {}
      for _, missionCreationParams in ipairs(PackageRole.missions(role, roleData)) do
        table.insert(missionNames, missionCreationParams.name)
      end

      local missionName = #missionNames > 0 and table.concat(missionNames, ", ") or nil
      table.insert(roles, {
        role = role,
        missionName = missionName,
        startTime = Utils.parseDatetimeToTimestamp(roleData.startTime),
      })

      if role == "striker" then
        label = missionName
      end
    end
  end

  return {
    label = label or ("Package " .. index),
    hasLaunched = packageData.hasLaunched == true,
    readyTime = packageData.loadoutStatus and packageData.loadoutStatus.expectedReadyTime,
    roles = roles,
  }
end

---@param name string
---@param wave SBJ__Wave
---@param opts? SBJ__ScheduleRowOpts
---@return SBJ__ScheduleWave
local function buildWave(name, wave, opts)
  local packages = {}
  for index, packageData in ipairs(wave.packages) do
    table.insert(packages, buildPackage(packageData, index))
  end

  return {
    name = name,
    isGenerated = opts ~= nil and opts.isGenerated == true,
    isActivated = wave.isActivated == true,
    hasLaunched = wave.hasLaunched == true,
    packages = packages,
  }
end

---@param name string
---@param matrix SBJ__FireSupportExecutionMatrix
---@param opts? SBJ__ScheduleRowOpts
---@return SBJ__ScheduleMatrix
local function buildMatrix(name, matrix, opts)
  local tasks = {}
  for _, task in ipairs(matrix.fireSupportTasks) do
    if task.startTime then
      table.insert(tasks, {
        name = task.name,
        missileSystemType = task.missileSystemType,
        startTime = Utils.parseDatetimeToTimestamp(task.startTime),
        isFinished = task.isFinished == true,
      })
    end
  end

  return {
    name = name,
    isGenerated = opts ~= nil and opts.isGenerated == true,
    isActivated = matrix.isActivated == true,
    allLaunchersInPosition = matrix.allLaunchersInPosition == true,
    isFinished = matrix.isFinished == true,
    tasks = tasks,
  }
end

---@generic T
---@param plan table<string, T>
---@param generatedNames table<string, boolean>
---@param build fun(name: string, entry: T, opts?: SBJ__ScheduleRowOpts): table
---@param collectTimes fun(row: table): number[]
---@return table[] # Built rows sorted by earliest timestamp, then name
local function buildSortedRows(plan, generatedNames, build, collectTimes)
  local rows = {}
  local earliestByName = {}

  for name, entry in pairs(plan) do
    local row = build(name, entry, { isGenerated = generatedNames[name] == true })
    local earliest = math.huge

    for _, time in ipairs(collectTimes(row)) do
      earliest = math.min(earliest, time)
    end

    earliestByName[name] = earliest

    table.insert(rows, row)
  end

  table.sort(rows, function(a, b)
    local aTime, bTime = earliestByName[a.name], earliestByName[b.name]
    if aTime ~= bTime then
      return aTime < bTime
    end

    return a.name < b.name
  end)

  return rows
end

---@param wave SBJ__ScheduleWave
---@return number[] # Role start Unix timestamps in seconds
local function collectWaveTimes(wave)
  local times = {}
  for _, packageRow in ipairs(wave.packages) do
    for _, roleStart in ipairs(packageRow.roles) do
      table.insert(times, roleStart.startTime)
    end
  end

  return times
end

---@param matrix SBJ__ScheduleMatrix
---@return number[] # Task start Unix timestamps in seconds
local function collectMatrixTimes(matrix)
  local times = {}
  for _, task in ipairs(matrix.tasks) do
    table.insert(times, task.startTime)
  end

  return times
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param params SBJ__ScheduleViewParams
---@return SBJ__ScheduleDebugData
function ScheduleView.build(params)
  local reconEntries = {}
  for _, entry in ipairs(params.reconQueue) do
    table.insert(reconEntries, buildReconEntry(entry))
  end

  local operationBatches = {}
  for _, operationBatch in ipairs(params.operationBatches) do
    table.insert(operationBatches, buildOperationBatch(operationBatch, params.windowSec))
  end

  return {
    currentTime = params.currentTime,
    reconEntries = reconEntries,
    operationBatches = operationBatches,
    airWaves = buildSortedRows(params.airTaskingOrder, params.generatedOperations.air, buildWave, collectWaveTimes),
    fireSupportMatrices = buildSortedRows(
      params.fireSupportPlan, params.generatedOperations.ground, buildMatrix, collectMatrixTimes
    ),
  }
end

return ScheduleView
