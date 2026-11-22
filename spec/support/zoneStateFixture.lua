local Utils = require("src.utils.utils")
local saveData = require("src.core.saveData")

---Build a zone state with the scenario's default shape, then set the given fields over it
---@param fields? table
---@return SBJ__ZoneState
return function(fields)
  local zoneState = Utils.deepCopy(saveData.red.amphibOps.zoneStates.Taoyuan)
  for key, value in pairs(fields or {}) do
    zoneState[key] = value
  end
  return zoneState
end
