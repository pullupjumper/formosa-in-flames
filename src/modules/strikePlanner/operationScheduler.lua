local FrontlineRedirect = require("src.modules.strikePlanner.frontlineRedirect")
local OperationBatch = require("src.modules.strikePlanner.operationBatch")
local OperationType = require("src.modules.strikePlanner.operationType")
local LogFormat = require("src.utils.logFormat")
local constants = require("src.core.constants")

local OperationScheduler = {}

local LOG_SCOPE = "dynamicOperationScheduling"

---@param templateName string
---@return string # Config key with "/" replaced by "_"
local function buildTemplateKey(templateName)
  return (templateName:gsub("/", "_"))
end

---@param tag string
---@param strikeMapping SBJ__ReconStrikeMapping
---@param fields table<string, any>
---@return SBJ__LogResult
local function buildMappingResult(tag, strikeMapping, fields)
  return {
    tag = tag,
    fields = LogFormat.merge({ operation = strikeMapping.name, type = strikeMapping.type }, fields)
  }
end

---@param operationType SBJ__OperationType
---@param typeProfile SBJ__OperationTypeProfile
---@param params SBJ__NewOperationParams
---@return SBJ__Operation
local function buildOperation(operationType, typeProfile, params)
  local operation = {
    type = operationType,
    executed = false,
    template = {
      name = params.name,
      isFirstWave = params.isFirstWave,
      strikeInterval = params.strikeInterval,
      [typeProfile.templateField] = params.templateEntries
    }
  }
  ---@cast operation SBJ__Operation

  return operation
end

-- ============================================================================
-- Operation Building
-- ============================================================================

---@param config SBJ__Config
---@param strikeMapping SBJ__ReconStrikeMapping
---@param typeProfile SBJ__OperationTypeProfile
---@return SBJ__Operation|nil operation nil when template is not found
---@return SBJ__LogResult result
local function buildFirstWaveOperation(config, strikeMapping, typeProfile)
  local template = config.red[typeProfile.templateSource][buildTemplateKey(strikeMapping.name)]
  if not template then
    return nil, buildMappingResult("ERROR", strikeMapping, { reason = "template_not_found" })
  end

  local operation = buildOperation(strikeMapping.type, typeProfile, {
    name = strikeMapping.name,
    templateEntries = template,
    isFirstWave = true,
    strikeInterval = typeProfile.resolveDefaultInterval(config),
  })

  return operation, buildMappingResult("OK", strikeMapping, { action = "schedule_new" })
end

---@param config SBJ__Config
---@param previousOperation SBJ__Operation
---@param nextName string
---@param typeProfile SBJ__OperationTypeProfile
---@return SBJ__Operation nextOperation
---@return string status "found_next" or "reused_current"
local function buildNextOperation(config, previousOperation, nextName, typeProfile)
  local strikeInterval = previousOperation.template.strikeInterval or typeProfile.resolveDefaultInterval(config)
  local nextTemplate = config.red[typeProfile.templateSource][buildTemplateKey(nextName)]

  if nextTemplate then
    return buildOperation(previousOperation.type, typeProfile, {
      name = nextName,
      templateEntries = nextTemplate,
      isFirstWave = false,
      strikeInterval = strikeInterval,
    }), "found_next"
  end

  return buildOperation(previousOperation.type, typeProfile, {
    name = previousOperation.template.name,
    templateEntries = previousOperation.template[typeProfile.templateField],
    isFirstWave = false,
    strikeInterval = strikeInterval,
  }), "reused_current"
end

---@param config SBJ__Config
---@param operationBatches SBJ__ReconTriggeredOperationBatch[]
---@param strikeMapping SBJ__ReconStrikeMapping
---@param typeProfile SBJ__OperationTypeProfile
---@return SBJ__Operation|nil nextOperation nil when skipped
---@return SBJ__LogResult result
local function buildNextWaveOperation(config, operationBatches, strikeMapping, typeProfile)
  local seriesPrefix = OperationBatch.parseWaveName(strikeMapping.name)
  if not seriesPrefix then
    return nil, buildMappingResult("SKIP", strikeMapping, { action = "schedule_next", reason = "unnumbered_template" })
  end

  local previousOperation, previousWaveNumber =
      OperationBatch.findLatestExecuted(operationBatches, seriesPrefix, strikeMapping.type)
  if not previousOperation then
    return nil, buildMappingResult("SKIP", strikeMapping, { action = "schedule_next", reason = "no_executed_predecessor" })
  end

  local nextOperation, status = buildNextOperation(config, previousOperation,
    seriesPrefix .. (previousWaveNumber + 1), typeProfile)
  if OperationBatch.isPending(operationBatches, nextOperation.template.name, strikeMapping.type) then
    return nil, buildMappingResult("SKIP", strikeMapping, {
      operation = nextOperation.template.name,
      reason = "already_pending"
    })
  end

  return nextOperation, buildMappingResult("OK", strikeMapping, {
    operation = previousOperation.template.name,
    nextOperation = nextOperation.template.name,
    action = "schedule_next",
    status = status
  })
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param strikeMapping SBJ__ReconStrikeMapping
---@return SBJ__Operation|nil operation Built operation, or nil when skipped, held, or invalid
---@return SBJ__LogResult result
local function buildMappingOperation(config, plannerState, strikeMapping)
  if strikeMapping.requiresLACM and not plannerState.lacm.isOnStation then
    return nil, buildMappingResult("SKIP", strikeMapping, { reason = "lacm_not_committed" })
  end

  if strikeMapping.consumesSRBM and plannerState.fireSupportOnHold then
    return nil, buildMappingResult("HOLD", strikeMapping, { reason = "fire_support_on_hold" })
  end

  local typeProfile = OperationType.find(strikeMapping.type)
  if not typeProfile then
    return nil, buildMappingResult("ERROR", strikeMapping, { reason = "unknown_operation_type" })
  end

  local operationBatches = plannerState.dynamicOperations.reconTriggeredOperationBatches
  if not OperationBatch.isScheduled(operationBatches, strikeMapping.name, strikeMapping.type) then
    return buildFirstWaveOperation(config, strikeMapping, typeProfile)
  end

  return buildNextWaveOperation(config, operationBatches, strikeMapping, typeProfile)
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param reconEntry SBJ__ReconQueueEntry
---@return SBJ__Operation[] operations
---@return SBJ__LogResult[] results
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
    local operation, result = buildMappingOperation(config, plannerState, strikeMapping)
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

---@param reconEntry SBJ__ReconQueueEntry
---@param batchSnapshot SBJ__OperationBatchSnapshot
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

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param reconEntry SBJ__ReconQueueEntry
function OperationScheduler.schedule(config, plannerState, reconEntry)
  local operationBatches = plannerState.dynamicOperations.reconTriggeredOperationBatches
  -- Snapshot before add so the log reflects pre-insertion state.
  local batchSnapshot = OperationBatch.findMostRecentSnapshot(operationBatches)

  local operations, results = buildOperationsForReconObjective(config, plannerState, reconEntry)
  if #operations > 0 then
    OperationBatch.add(operationBatches, reconEntry, operations)
  end

  logSchedule(reconEntry, batchSnapshot, operations, results)
end

return OperationScheduler
