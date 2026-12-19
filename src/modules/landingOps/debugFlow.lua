local constants = require("src.core.constants")
local Phase = require("src.modules.landingOps.phase")

local DebugFlow = {}

---@param amphibOps SBJ__AmphibOpsConfig
---@param phase string One of constants.AMPHIBIOUS_PHASES
---@return boolean # True if the phase must be fast-forwarded. False when debug is off; true for every phase when startPhase is unset
function DebugFlow.isFastForward(amphibOps, phase)
  local debug = amphibOps.debug
  if not debug or not debug.enabled then
    return false
  end
  if not debug.startPhase then
    return true
  end

  return not Phase.isAtOrAfter(phase, debug.startPhase)
end

---@param amphibOps SBJ__AmphibOpsConfig
---@return boolean # True if hovercraft and ACVs teleport to their parking slot
function DebugFlow.isLandingTeleport(amphibOps)
  local debug = amphibOps.debug
  return debug ~= nil and debug.enabled == true and debug.teleportLanding == true
end

return DebugFlow
