local TargetingProcess = require("src.modules.strikePlanner.targetingProcess")
local Recon = require("src.modules.strikePlanner.recon")
local OperationType = require("src.modules.strikePlanner.operationType")
local OperationBatch = require("src.modules.strikePlanner.operationBatch")
local Utils = require("src.utils.utils")
local constants = require("src.core.constants")

local DynamicPlan = {}

-- ============================================================================
-- Helpers
-- ============================================================================

---@param reconType string
---@return string # Uppercase abbreviation for reconType
local function formatReconSource(reconType)
  return constants.RECON_SOURCE_ABBREVIATIONS[reconType] or string.upper(reconType)
end

---Build a unique operation name keeping templateName verbatim so wave-number parsing stays intact
---@param templateName string
---@param reconType string
---@param registrySet table<string, boolean>
---@param existingPlan table<string, any>|nil
---@return string # Generated unique operation name
local function buildUniqueOperationName(templateName, reconType, registrySet, existingPlan)
  local instancePrefix = templateName .. "/DYN-" .. formatReconSource(reconType) .. "-"
  local sequence = 1

  local operationName
  repeat
    operationName = instancePrefix .. string.format("%02d", sequence)
    sequence = sequence + 1
  until not registrySet[operationName] and not (existingPlan and existingPlan[operationName])

  return operationName
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param operation SBJ__Operation
---@return table<integer, string[]> targetsByIndex
---@return integer qualifiedCount
local function evaluateTargets(config, plannerState, contacts, operation)
  local template = operation.template
  local profile = OperationType.resolve(operation.type)
  local targetsByIndex = {}
  local qualifiedCount = 0
  local trackingRequests = {}

  for index, entryTemplate in ipairs(template[profile.templateField]) do
    ---@cast entryTemplate SBJ__FireSupportTaskTemplate|SBJ__PackageTemplate
    local targets, requests = TargetingProcess.processTargets(
      config,
      plannerState,
      { contacts = contacts, targetConfig = entryTemplate.target },
      { isFirstWave = template.isFirstWave }
    )
    if requests then
      Utils.addAll(trackingRequests, requests)
    end

    if #targets >= entryTemplate.target.minTargetCount then
      targetsByIndex[index] = targets
      qualifiedCount = qualifiedCount + 1
    end
  end

  if #trackingRequests > 0 then
    Recon.trackTargets(plannerState.recon, trackingRequests)
  end

  return targetsByIndex, qualifiedCount
end

---@param plannerState SBJ__StrikePlannerState
---@param operationType SBJ__OperationType
---@param batchedOp SBJ__BatchedOperation
---@param buildPlan fun(planName: string): table
---@return string # Generated plan name
local function addPlan(plannerState, operationType, batchedOp, buildPlan)
  local registrySet = plannerState.dynamicOperations.generatedOperations[operationType]
  local plan = OperationType.resolve(operationType).resolvePlan(plannerState)
  local planName = buildUniqueOperationName(
    batchedOp.operation.template.name, batchedOp.operationBatch.type, registrySet, plan
  )

  plan[planName] = buildPlan(planName)
  registrySet[planName] = true

  return planName
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param tickCtx SBJ__DynamicPlanTickContext
---@param batchedOp SBJ__BatchedOperation
---@return SBJ__OperationProcessResult
local function tryInsert(config, plannerState, tickCtx, batchedOp)
  local builder = tickCtx.builder
  local template = batchedOp.operation.template
  local targetsByIndex, qualifiedCount = evaluateTargets(config, plannerState, tickCtx.contacts, batchedOp.operation)

  if qualifiedCount == 0 then
    return {
      success = false,
      tag = "SKIP",
      reason = builder.noTargetsReason,
      fields = builder.noTargetsFields(template)
    }
  end

  local draft, failure = builder.build(Utils.deepCopy(template), targetsByIndex)
  if not draft then
    return failure --[[@as SBJ__OperationProcessResult]]
  end

  local planName = addPlan(plannerState, builder.operationType, batchedOp, draft.buildPlan)

  return { success = true, tag = "OK", fields = draft.fields, details = draft.details, planName = planName }
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param builder SBJ__DynamicBuilder
---@return SBJ__OperationBatchRunResult
function DynamicPlan.process(config, plannerState, contacts, builder)
  local tickCtx = { contacts = contacts, builder = builder }

  return OperationBatch.process(plannerState.dynamicOperations.reconTriggeredOperationBatches, builder.operationType, {
    currentTime = builder.currentTime,
    windowSec = config.red.recon.observationWindowSec,
    retryableReasonSet = builder.retryableReasonSet,
    tryInsert = function(batchedOp)
      return tryInsert(config, plannerState, tickCtx, batchedOp)
    end
  })
end

return DynamicPlan
