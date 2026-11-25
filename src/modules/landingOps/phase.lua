local constants = require("src.core.constants")

---Compare amphibious phases by their position in constants.AMPHIBIOUS_PHASE_ORDER
local Phase = {}

local ORDER = constants.AMPHIBIOUS_PHASE_ORDER

---@param phase string One of constants.AMPHIBIOUS_PHASES
---@param target string One of constants.AMPHIBIOUS_PHASES
---@return boolean
function Phase.isAtOrAfter(phase, target)
  return ORDER[phase] >= ORDER[target]
end

---@param phase string One of constants.AMPHIBIOUS_PHASES
---@param first string One of constants.AMPHIBIOUS_PHASES
---@param last string One of constants.AMPHIBIOUS_PHASES
---@return boolean # True when phase is within first..last, both ends included
function Phase.isBetween(phase, first, last)
  return ORDER[phase] >= ORDER[first] and ORDER[phase] <= ORDER[last]
end

return Phase
