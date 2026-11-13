local OperationType = {}

---Per-type facts that let the scheduler and the insert pipeline stay generic over air and ground
---Air waves stagger by the configured interval, ground FSEMs are TOT-oriented.
---@type table<SBJ__OperationType, SBJ__OperationTypeProfile>
local PROFILES = {
  air = {
    templateSource = "packageTemplates",
    templateField = "packages",
    resolvePlan = function(plannerState) return plannerState.air.airTaskingOrder end,
    resolveDefaultInterval = function(config) return config.red.air.strikeInterval end,
  },
  ground = {
    templateSource = "fireSupportTaskTemplates",
    templateField = "fireSupportTasks",
    resolvePlan = function(plannerState) return plannerState.ground.fireSupportPlan end,
    resolveDefaultInterval = function() return 0 end,
  }
}

---Check whether a type names a profile; config input is checked here before resolve
---@param operationType string|nil
---@return boolean
function OperationType.isKnown(operationType)
  return PROFILES[operationType] ~= nil
end

---Resolve the profile for an operation type
---@param operationType SBJ__OperationType
---@return SBJ__OperationTypeProfile
function OperationType.resolve(operationType)
  local profile = PROFILES[operationType]
  if not profile then
    error("OperationType: unknown operation type " .. tostring(operationType))
  end
  return profile
end

return OperationType
