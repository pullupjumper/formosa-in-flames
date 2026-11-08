local OperationBatch = require("src.modules.strikePlanner.operationBatch")
local Utils = require("src.utils.utils")

local ScheduleView = {}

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
---@param windowSec number
---@return SBJ__ScheduleOperationBatch
local function buildOperationBatch(operationBatch, windowSec)
  local operations = {}
  for _, operation in ipairs(operationBatch.operations or {}) do
    table.insert(operations, {
      type = operation.type,
      name = (operation.template and operation.template.name) or "unknown",
      isExecuted = operation.executed,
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

---Flatten the China recon queue and its triggered operation batches into timeline rows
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
  }
end

return ScheduleView
