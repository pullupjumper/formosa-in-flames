local AttackManager = require("src.modules.attackManager")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local constants = require("src.core.constants")

local CruiseMissileSalvo = {}

---Fire the one-shot LACM salvo from the CSG Type 055s once its start time passes
---@param config SBJ__Config
---@param lacmState SBJ__LACMState
function CruiseMissileSalvo.launchLACM(config, lacmState)
  -- lacm.enabled is sticky once the CSG reaches station, so hasLaunched is what
  -- keeps the salvo one-shot. Strike scheduling reads enabled to tell whether the
  -- LACM element is committed at all.
  if not lacmState.enabled
      or lacmState.hasLaunched
      or not GameUtils.isAfterStartTime(config.red.triggers.launchLACM.startTime) then
    return
  end

  local lacmConfig = config.red.surface.lacm
  local ships = {}

  for _, guid in ipairs(GameApi.ScenEdit_GetUnit(lacmConfig.csg.groupName).group.unitlist) do
    local unit = GameApi.ScenEdit_GetUnit(guid)
    if unit and unit.dbid == constants.PLATFORMS.TYPE_055 then
      table.insert(ships, { name = unit.name })
    end
  end

  AttackManager.attackContacts({
    contacts = lacmConfig.targetlist,
    qty = lacmConfig.salvoQty,
    attackingUnits = ships,
    weaponDBID = lacmConfig.weaponDBID
  })
  lacmState.hasLaunched = true
end

---Surface the SLCM submarines to launch depth and fire the one-shot salvo
---@param config SBJ__Config
---@param slcmState SBJ__SLCMState
function CruiseMissileSalvo.launchSLCM(config, slcmState)
  if not slcmState.enabled or not GameUtils.isAfterStartTime(config.red.triggers.launchSLCM.startTime) then
    return
  end

  local slcmConfig = config.red.subSurface.slcm
  local submarines = {}

  for _, submarine in pairs(slcmConfig.submarines) do
    local actualUnit = GameApi.ScenEdit_GetUnit(submarine.name)

    if actualUnit then
      table.insert(submarines, { name = submarine.name })

      local course = { { latitude = actualUnit.latitude, longitude = actualUnit.longitude, presetDepth = 2 } }
      for _, waypoint in ipairs(actualUnit.course) do
        table.insert(course, { latitude = waypoint.latitude, longitude = waypoint.longitude, presetDepth = 2 })
      end

      actualUnit.course = course
    end
  end

  AttackManager.attackContacts({
    contacts = slcmConfig.targetlist,
    qty = slcmConfig.salvoQty,
    attackingUnits = submarines,
    weaponDBID = slcmConfig.weaponDBID
  })

  slcmState.enabled = false
end

return CruiseMissileSalvo
