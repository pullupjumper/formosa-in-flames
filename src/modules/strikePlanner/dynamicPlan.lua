local TargetingProcess = require("src.modules.strikePlanner.targetingProcess")
local Recon = require("src.modules.strikePlanner.recon")
local OperationType = require("src.modules.strikePlanner.operationType")
local OperationBatch = require("src.modules.strikePlanner.operationBatch")
local Utils = require("src.utils.utils")
local constants = require("src.core.constants")

local DynamicPlan = {}

-- ============================================================================
-- Internal Helpers
-- ============================================================================

---Abbreviate a reconnaissance source for use in a dynamic instance tag
---Falls back to the uppercased reconType when the source is not mapped.
---@param reconType string Reconnaissance source (e.g., "satellite", "UAV", "SIGINT")
---@return string # Short uppercase source code (e.g., "SAT", "UAV", "SIGINT")
local function formatReconSource(reconType)
  return constants.RECON_SOURCE_ABBREVIATIONS[reconType] or string.upper(reconType)
end

---Generate a unique operation name by appending a dynamic instance tag to the template name.
---The template name (wave-stage number included) is kept verbatim as the prefix so downstream
---wave-number parsing stays intact; the appended "/DYN-<source>-NN" segment uses "-" separators
---to stay visually distinct from the "/" taxonomy path.
---Example: template "AIR/STRIKE/AB/W/2" + "satellite" -> "AIR/STRIKE/AB/W/2/DYN-SAT-01"
---@param templateName string Full operation template name, wave-stage number included (e.g. "AIR/STRIKE/AB/W/2")
---@param reconType string Reconnaissance source that triggered the operation (e.g., "satellite", "UAV", "SIGINT")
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

---Evaluate targets for every package or task in an operation template
---An entry qualifies when it finds at least its minTargetCount targets.
---Recon tracking is requested for every entry that raised it, qualified or not.
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param operationType SBJ__OperationType
---@param template SBJ__WaveTemplate|SBJ__FireSupportExecutionMatrixTemplate
---@return table<integer, string[]> targetsByIndex Evaluated targets keyed by entry index, qualified entries only
---@return integer qualifiedCount Number of entries with enough targets
local function evaluateTargets(config, plannerState, contacts, operationType, template)
  local profile = OperationType.resolve(operationType)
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

---Name, insert and register a generated plan in one step
---buildPlan receives the unique name and returns the wave or matrix to store under it.
---The name is registered in the same call, so a generated name can never go unregistered.
---@param plannerState SBJ__StrikePlannerState
---@param operationType SBJ__OperationType
---@param batchedOp SBJ__BatchedOperation
---@param buildPlan fun(planName: string): table Builds the plan entry for the generated name
---@return string # The generated plan name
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

---Turn one due operation into an inserted plan, or explain why not
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param builder SBJ__DynamicBuilder
---@param batchedOp SBJ__BatchedOperation
---@return SBJ__OperationProcessResult
local function tryInsert(config, plannerState, contacts, builder, batchedOp)
  local template = batchedOp.operation.template
  local targetsByIndex, qualifiedCount = evaluateTargets(
    config, plannerState, contacts, builder.operationType, template
  )

  if qualifiedCount == 0 then
    return {
      success = false,
      tag = "SKIP",
      reason = builder.noTargetsReason,
      fields = builder.noTargetsFields(template)
    }
  end

  -- Copied behind the target gate: the build writes resolved targets into the copy,
  -- and a retrying tick should not pay for a copy it discards.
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

---Run one tick of recon-triggered operations of the builder's type
---Every due operation goes through the same steps: evaluate targets, skip (retryably)
---when none qualify, let the builder fill a template copy, then name, insert and
---register the plan in one step so a generated name can never go unregistered.
---The builder only supplies the fill step; OperationBatch owns the observation window.
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param builder SBJ__DynamicBuilder
---@return SBJ__OperationBatchRunResult # One entry per attempted operation
function DynamicPlan.process(config, plannerState, contacts, builder)
  return OperationBatch.process(plannerState.dynamicOperations.reconTriggeredOperationBatches, builder.operationType, {
    currentTime = builder.currentTime,
    windowSec = config.red.recon.observationWindowSec,
    retryableReasonSet = builder.retryableReasonSet,
    tryInsert = function(batchedOp)
      return tryInsert(config, plannerState, contacts, builder, batchedOp)
    end
  })
end

return DynamicPlan
