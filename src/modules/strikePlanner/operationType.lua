local OperationType = {}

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

---@param operationType string|nil
---@return SBJ__OperationTypeProfile|nil # nil when operationType names no profile
function OperationType.find(operationType)
  return PROFILES[operationType]
end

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
