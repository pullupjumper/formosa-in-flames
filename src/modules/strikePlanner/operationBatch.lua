local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local Utils = require("src.utils.utils")

local OperationBatch = {}

local REASON_OBSERVATION_WINDOW_EXPIRED = "observation_window_expired"

local OBSERVATION_STATE = {
  PRE_TRIGGER = "pre_trigger",
  IN_WINDOW   = "in_window",
  EXPIRED     = "expired",
}

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param callback fun(operation: SBJ__Operation, operationBatch: SBJ__ReconTriggeredOperationBatch)
local function forEachOperation(batches, callback)
  for _, operationBatch in ipairs(batches) do
    if operationBatch.operations then
      for _, operation in ipairs(operationBatch.operations) do
        callback(operation, operationBatch)
      end
    end
  end
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param predicate fun(operation: SBJ__Operation): boolean
---@return SBJ__Operation|nil # nil when none matches
local function findFirstOperation(batches, predicate)
  local found

  forEachOperation(batches, function(operation)
    if found then
      return
    end

    if predicate(operation) then
      found = operation
    end
  end)

  return found
end

---@param operation SBJ__Operation
---@param templateName string
---@param operationType string
---@return boolean # True when both type and template name match
local function isTemplateMatch(operation, templateName, operationType)
  return operation.type == operationType
      and operation.template ~= nil
      and operation.template.name == templateName
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param operationType string
---@return SBJ__BatchedOperation[]
local function filterOperationsByType(batches, operationType)
  local batchedOperations = {}

  for _, operationBatch in ipairs(batches) do
    if not operationBatch.executed and operationBatch.operations then
      for _, operation in ipairs(operationBatch.operations) do
        if operation.type == operationType and not operation.executed then
          table.insert(batchedOperations, {
            operationBatch = operationBatch,
            operation = operation
          })
        end
      end
    end
  end

  return batchedOperations
end

---@param operationBatch SBJ__ReconTriggeredOperationBatch
local function updateBatchCompletion(operationBatch)
  if not operationBatch.operations then
    return
  end

  for _, operation in ipairs(operationBatch.operations) do
    if not operation.executed then
      return
    end
  end

  operationBatch.executed = true
end

---@param operationBatch SBJ__ReconTriggeredOperationBatch
---@param operation SBJ__Operation
---@param planName? string
local function setOperationExecuted(operationBatch, operation, planName)
  operation.executed = true
  operation.planName = planName

  updateBatchCompletion(operationBatch)
end

---@param operationBatch SBJ__ReconTriggeredOperationBatch
---@param operation SBJ__Operation
local function removeOperation(operationBatch, operation)
  if not operationBatch.operations then
    return
  end

  for index, candidate in ipairs(operationBatch.operations) do
    if candidate == operation then
      table.remove(operationBatch.operations, index)
      updateBatchCompletion(operationBatch)

      return
    end
  end
end

---@param currentTime integer Unix timestamp in seconds
---@param operationBatch SBJ__ReconTriggeredOperationBatch
---@param windowSec number Seconds
---@return string # Observation state from OBSERVATION_STATE
local function evaluateObservationWindow(currentTime, operationBatch, windowSec)
  local triggerTime = OperationBatch.resolveTriggerTime(operationBatch)
  if currentTime < triggerTime then
    return OBSERVATION_STATE.PRE_TRIGGER
  end

  if currentTime > triggerTime + windowSec then
    return OBSERVATION_STATE.EXPIRED
  end

  return OBSERVATION_STATE.IN_WINDOW
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param reconEntry SBJ__ReconQueueEntry
---@param operations SBJ__Operation[]
function OperationBatch.add(batches, reconEntry, operations)
  table.insert(batches, {
    time = reconEntry.endTime,
    type = reconEntry.type,
    delay = 0,
    executed = false,
    operations = operations
  })
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param operationType SBJ__OperationType
---@param params SBJ__OperationBatchRunParams
---@return SBJ__OperationBatchRunResult
function OperationBatch.process(batches, operationType, params)
  ---@type SBJ__OperationBatchRunResult
  local result = { entries = {} }

  for _, batchedOp in ipairs(filterOperationsByType(batches, operationType)) do
    local operationBatch = batchedOp.operationBatch
    local operation = batchedOp.operation
    local windowState = evaluateObservationWindow(params.currentTime, operationBatch, params.windowSec)

    if windowState ~= OBSERVATION_STATE.PRE_TRIGGER then
      ---@type SBJ__OperationProcessResult
      local outcome
      if windowState == OBSERVATION_STATE.EXPIRED then
        outcome = { success = false, tag = "WARN", reason = REASON_OBSERVATION_WINDOW_EXPIRED }
      else
        outcome = params.tryInsert(batchedOp)
      end

      local fields = LogFormat.merge({
        operation = (operation.template and operation.template.name) or "unknown",
        batch = operationBatch.type .. "@" .. operationBatch.time
      }, outcome.fields)
      fields.reason = outcome.reason

      if outcome.success then
        setOperationExecuted(operationBatch, operation, outcome.planName)
      elseif params.retryableReasonSet[outcome.reason] then
        fields.state = "observing"
      else
        removeOperation(operationBatch, operation)
        fields.state = "abandoned"
      end

      table.insert(result.entries, { tag = outcome.tag, fields = fields, outcome = outcome })
    end
  end

  return result
end

---@param operationBatch SBJ__ReconTriggeredOperationBatch
---@return integer # Unix timestamp in seconds
function OperationBatch.resolveTriggerTime(operationBatch)
  return Utils.parseDatetimeToTimestamp(operationBatch.time) + (operationBatch.delay or 0)
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param templateName string
---@param operationType string
---@return boolean # True if the operation is in batches (executed or pending)
function OperationBatch.isScheduled(batches, templateName, operationType)
  return findFirstOperation(batches, function(operation)
    return isTemplateMatch(operation, templateName, operationType)
  end) ~= nil
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param templateName string
---@param operationType string
---@return boolean # True if a matching unexecuted operation is queued
function OperationBatch.isPending(batches, templateName, operationType)
  return findFirstOperation(batches, function(operation)
    return not operation.executed and isTemplateMatch(operation, templateName, operationType)
  end) ~= nil
end

---@param templateName string
---@return string|nil seriesPrefix Series prefix ending with "/", or nil when templateName does not end in "/<digits>"
---@return integer|nil waveNumber Wave number, or nil when templateName does not end in "/<digits>"
function OperationBatch.parseWaveName(templateName)
  local seriesPrefix, digits = templateName:match("^(.+/)(%d+)$")
  if not seriesPrefix then
    return nil, nil
  end

  return seriesPrefix, tonumber(digits)
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@param seriesPrefix string
---@param operationType string
---@return SBJ__Operation|nil operation Latest executed operation, or nil when the series has none
---@return integer|nil waveNumber Wave number, or nil when the series has none
function OperationBatch.findLatestExecuted(batches, seriesPrefix, operationType)
  local bestOperation, bestBatch
  local bestWaveNumber, bestTimestamp = -1, nil

  forEachOperation(batches, function(operation, operationBatch)
    if not operation.executed then
      return
    end

    if operation.type ~= operationType or not operation.template or not operation.template.name then
      return
    end

    local prefix, waveNumber = OperationBatch.parseWaveName(operation.template.name)
    if prefix ~= seriesPrefix then
      return
    end
    ---@cast waveNumber integer

    if waveNumber > bestWaveNumber then
      bestWaveNumber = waveNumber
      bestTimestamp = nil
      bestOperation = operation
      bestBatch = operationBatch
    elseif waveNumber == bestWaveNumber then
      bestTimestamp = bestTimestamp or Utils.parseDatetimeToTimestamp(bestBatch.time)
      local batchTimestamp = Utils.parseDatetimeToTimestamp(operationBatch.time)

      if batchTimestamp > bestTimestamp then
        bestTimestamp = batchTimestamp
        bestOperation = operation
        bestBatch = operationBatch
      end
    end
  end)

  if not bestOperation then
    return nil, nil
  end

  return bestOperation, bestWaveNumber
end

---@param batches SBJ__ReconTriggeredOperationBatch[]
---@return SBJ__OperationBatchSnapshot
function OperationBatch.findMostRecentSnapshot(batches)
  ---@type SBJ__OperationBatchSnapshot
  local snapshot = {
    air = {},
    ground = {},
    nextOperationBatchTime = nil,
    mostRecentTime = nil
  }

  if #batches == 0 then
    return snapshot
  end

  local currentTimestamp = GameApi.ScenEdit_CurrentTime()
  if not currentTimestamp then
    return snapshot
  end

  local mostRecentBatch, nextBatch = Utils.bracketByTime(batches, currentTimestamp, function(operationBatch)
    return Utils.parseDatetimeToTimestamp(operationBatch.time)
  end)
  if mostRecentBatch then
    snapshot.mostRecentTime = mostRecentBatch.time
    if mostRecentBatch.operations then
      for _, operation in ipairs(mostRecentBatch.operations) do
        table.insert(snapshot[operation.type], operation)
      end
    end
  end

  if nextBatch then
    snapshot.nextOperationBatchTime = nextBatch.time
  end

  return snapshot
end

return OperationBatch
