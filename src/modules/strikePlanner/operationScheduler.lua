local FrontlineRedirect = require("src.modules.strikePlanner.frontlineRedirect")
local OperationBatch = require("src.modules.strikePlanner.operationBatch")
local OperationType = require("src.modules.strikePlanner.operationType")
local LogFormat = require("src.utils.logFormat")
local constants = require("src.core.constants")

local OperationScheduler = {}

local LOG_SCOPE = "dynamicOperationScheduling"

-- ============================================================================
-- Helpers
-- ============================================================================

---Convert an operation template name into its config table key
---@param templateName string Slash-separated template name, e.g. "AIR/STRIKE/AB/W/1"
---@return string # Underscore-separated config key, e.g. "AIR_STRIKE_AB_W_1"
local function buildTemplateKey(templateName)
  return (templateName:gsub("/", "_"))
end

---Build a scheduling row identified by the strike mapping
---@param tag string
---@param strikeMapping SBJ__ReconStrikeMapping
---@param fields table<string, any> Row fields; may override operation
---@return SBJ__LogResult
local function mappingResult(tag, strikeMapping, fields)
  return {
    tag = tag,
    fields = LogFormat.merge({ operation = strikeMapping.name, type = strikeMapping.type }, fields)
  }
end

---@param operationType SBJ__OperationType
---@param typeProfile SBJ__OperationTypeProfile
---@param name string Template name
---@param templateEntries SBJ__PackageTemplate[]|SBJ__FireSupportTaskTemplate[]
---@param isFirstWave boolean
---@param strikeInterval number
---@return SBJ__Operation
local function newOperation(operationType, typeProfile, name, templateEntries, isFirstWave, strikeInterval)
  local operation = {
    type = operationType,
    executed = false,
    template = {
      name = name,
      isFirstWave = isFirstWave,
      strikeInterval = strikeInterval,
      [typeProfile.templateField] = templateEntries
    }
  }
  ---@cast operation SBJ__Operation
  return operation
end

-- ============================================================================
-- Operation Building
-- ============================================================================

---Build a single first-wave operation from a strike mapping configuration
---Rejects an unresolved template: downstream builders iterate the array unconditionally.
---@param strikeMapping SBJ__ReconStrikeMapping
---@param typeProfile SBJ__OperationTypeProfile
---@param config SBJ__Config
---@return SBJ__Operation|nil operation Built operation, or nil when it cannot be resolved
---@return SBJ__LogResult result Deferred log result describing the outcome
local function buildFirstWaveOperation(strikeMapping, typeProfile, config)
  local template = config.red[typeProfile.templateSource][buildTemplateKey(strikeMapping.name)]
  if not template then
    return nil, mappingResult("ERROR", strikeMapping, { reason = "template_not_found" })
  end

  local operation = newOperation(strikeMapping.type, typeProfile, strikeMapping.name, template, true,
    typeProfile.resolveDefaultInterval(config))
  return operation, mappingResult("OK", strikeMapping, { action = "schedule_new" })
end

---Build the operation for the wave after an executed one
---Reuses the executed wave's template when no next one is configured.
---@param previousOperation SBJ__Operation Executed wave of the series
---@param baseName string Series prefix the previous operation's name starts with, e.g. "AIR/STRIKE/AB/W/"
---@param typeProfile SBJ__OperationTypeProfile
---@param config SBJ__Config
---@return SBJ__Operation|nil nextOperation Nil when the previous name has no plain wave number
---@return string status "found_next"|"reused_current", or "parse_error" when nextOperation is nil
local function buildNextOperation(previousOperation, baseName, typeProfile, config)
  local previousName = previousOperation.template.name
  -- findLatestExecuted accepts any tonumber suffix; only plain digits ("1", not "1.5") advance
  local waveNumber = previousName:sub(#baseName + 1):match("^%d+$")
  if not waveNumber then
    return nil, "parse_error"
  end

  local strikeInterval = previousOperation.template.strikeInterval or typeProfile.resolveDefaultInterval(config)
  local nextName = baseName .. (tonumber(waveNumber) + 1)
  local nextTemplate = config.red[typeProfile.templateSource][buildTemplateKey(nextName)]

  if nextTemplate then
    return newOperation(previousOperation.type, typeProfile, nextName, nextTemplate, false, strikeInterval),
        "found_next"
  end

  return newOperation(previousOperation.type, typeProfile, previousName,
    previousOperation.template[typeProfile.templateField], false, strikeInterval), "reused_current"
end

---Advance an existing strike series to its next wave
---Every path reports a result, so the caller never has to infer silence.
---@param strikeMapping SBJ__ReconStrikeMapping
---@param typeProfile SBJ__OperationTypeProfile
---@param config SBJ__Config
---@param operationBatches SBJ__ReconTriggeredOperationBatch[]
---@return SBJ__Operation|nil nextOperation Generated next operation, or nil when none applies
---@return SBJ__LogResult result Deferred log result describing the outcome
local function buildNextWaveOperation(strikeMapping, typeProfile, config, operationBatches)
  local baseName = strikeMapping.name:match("^(.+/)%d+$")
  if not baseName then
    return nil, mappingResult("SKIP", strikeMapping, { action = "schedule_next", reason = "unnumbered_template" })
  end

  local previousOperation = OperationBatch.findLatestExecuted(operationBatches, baseName, strikeMapping.type)
  -- Only executed operations qualify, so a nil here means the series is scheduled
  -- but has not fired yet; there is nothing to advance from.
  if not previousOperation then
    return nil, mappingResult("SKIP", strikeMapping, { action = "schedule_next", reason = "no_executed_predecessor" })
  end

  local nextOperation, status = buildNextOperation(previousOperation, baseName, typeProfile, config)
  if not nextOperation then
    return nil, mappingResult("WARN", strikeMapping, {
      operation = previousOperation.template.name,
      action = "schedule_next",
      reason = status
    })
  end

  -- Blocks a second pending copy of the same wave, which would double the strike
  -- package. reused_current reuses the executed source's name, and OperationBatch.isPending
  -- ignores executed operations, so the wave still re-queues once the copy has fired.
  if OperationBatch.isPending(operationBatches, nextOperation.template.name, strikeMapping.type) then
    return nil, mappingResult("SKIP", strikeMapping, {
      operation = nextOperation.template.name,
      reason = "already_pending"
    })
  end

  return nextOperation, mappingResult("OK", strikeMapping, {
    operation = previousOperation.template.name,
    nextOperation = nextOperation.template.name,
    action = "schedule_next",
    status = status
  })
end

---Build the operation one strike mapping contributes, if any
---Gates sit at mapping level, not inside the builders, so the first wave and every
---follow-on wave share them.
---@param strikeMapping SBJ__ReconStrikeMapping
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@return SBJ__Operation|nil operation
---@return SBJ__LogResult result
local function buildMappingOperation(strikeMapping, config, plannerState)
  if strikeMapping.requiresLACM and not plannerState.lacm.enabled then
    return nil, mappingResult("SKIP", strikeMapping, { reason = "lacm_not_committed" })
  end

  if strikeMapping.consumesSRBM and plannerState.fireSupportOnHold then
    return nil, mappingResult("HOLD", strikeMapping, { reason = "fire_support_on_hold" })
  end

  if not OperationType.isKnown(strikeMapping.type) then
    return nil, mappingResult("ERROR", strikeMapping, { reason = "unknown_operation_type" })
  end
  local typeProfile = OperationType.resolve(strikeMapping.type)

  local operationBatches = plannerState.dynamicOperations.reconTriggeredOperationBatches
  if not OperationBatch.isScheduled(operationBatches, strikeMapping.name, strikeMapping.type) then
    return buildFirstWaveOperation(strikeMapping, typeProfile, config)
  end

  return buildNextWaveOperation(strikeMapping, typeProfile, config, operationBatches)
end

---Build follow-on operations unlocked by a completed reconnaissance objective
---Each objective maps to zero or more air/ground operations.
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param reconEntry SBJ__ReconQueueEntry
---@return SBJ__Operation[] operations Operations to add to the batch
---@return SBJ__LogResult[] results Per-mapping scheduling results for batched output
local function buildOperationsForReconObjective(config, plannerState, reconEntry)
  if not reconEntry.reconObjectiveId then
    return {}, { { tag = "SKIP", fields = { type = reconEntry.type, reason = "recon_objective_not_assigned" } } }
  end

  local strikeMappings = config.red.recon.strikeMappings[reconEntry.reconObjectiveId]
  if not strikeMappings then
    return {}, { {
      tag = "SKIP",
      fields = { type = reconEntry.type, objective = reconEntry.reconObjectiveId, reason = "strike_mapping_not_found" }
    } }
  end

  local operations = {}
  local results = {}
  for _, strikeMapping in ipairs(FrontlineRedirect.updateMappings(config, plannerState.recon, strikeMappings)) do
    local operation, result = buildMappingOperation(strikeMapping, config, plannerState)
    table.insert(results, result)
    if operation then
      table.insert(operations, operation)
    end
  end

  return operations, results
end

-- ============================================================================
-- Logging
-- ============================================================================

---Emit batched scheduling logs, routing failures to the error sink
---Batch-level metadata lives in the report action so the rollup stays per-mapping.
---@param reconEntry SBJ__ReconQueueEntry
---@param batchSnapshot SBJ__OperationBatchSnapshot Scheduler state snapshot taken before insertion
---@param operations SBJ__Operation[]
---@param results SBJ__LogResult[]
local function logSchedule(reconEntry, batchSnapshot, operations, results)
  local action = "Schedule dynamic operations " .. LogFormat.fields({
    endTime = reconEntry.endTime,
    scheduled = #operations,
    mostRecentTime = batchSnapshot.mostRecentTime or "none",
    nextOperationBatchTime = batchSnapshot.nextOperationBatchTime or "none",
    airOps = #batchSnapshot.air,
    groundOps = #batchSnapshot.ground
  })

  local report = LogFormat.report(constants.TAGS.DYNAMIC_OPERATIONS, LOG_SCOPE, action)

  if #results == 0 then
    report.add("SKIP", { reason = "no_operations_to_schedule" })
  else
    report.addAll(results)
  end

  report.emit()
end

-- ============================================================================
-- Public API
-- ============================================================================

---Schedule dynamic operations for next wave based on completed reconnaissance
---Only called when reconnaissance completes successfully with complete intelligence.
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param reconEntry SBJ__ReconQueueEntry
function OperationScheduler.schedule(config, plannerState, reconEntry)
  local operationBatches = plannerState.dynamicOperations.reconTriggeredOperationBatches
  -- Taken before insertion so the log reports the state this scheduling run saw
  local batchSnapshot = OperationBatch.findMostRecentSnapshot(operationBatches)

  local operations, results = buildOperationsForReconObjective(config, plannerState, reconEntry)

  if #operations > 0 then
    OperationBatch.add(operationBatches, reconEntry, operations)
  end

  logSchedule(reconEntry, batchSnapshot, operations, results)
end

return OperationScheduler
