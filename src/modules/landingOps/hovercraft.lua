local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local CargoRun = require("src.modules.landingOps.cargoRun")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local Leg = require("src.modules.landingOps.leg")
local RoutePlanner = require("src.modules.landingOps.routePlanner")

local Hovercraft = {}

---@param ship CMO__Unit
---@param hovercraftMap table<string, SBJ__HovercraftState>
---@return CMO__Unit[]
local function findReadyHovercraft(ship, hovercraftMap)
  return CargoRun.findReady(ship, constants.PLATFORM_TYPES.BOATS, constants.PLATFORMS.TYPE_726A, hovercraftMap)
end

---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ships CMO__Unit[]
---@return boolean # True if a ready hovercraft is still on its mothership
function Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, ships)
  for _, ship in ipairs(ships) do
    if constants.MOTHERSHIP_DBID_SET[ship.dbid] and ship:inArea(zone.movement.holdingAreas.mothership) and
        #findReadyHovercraft(ship, zoneState.hovercraft) > 0 then
      return true
    end
  end

  return false
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ships CMO__Unit[]
function Hovercraft.launchHovercraft(amphibOps, zone, zoneState, ships)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Launch hovercraft")

  for _, ship in ipairs(ships) do
    if constants.MOTHERSHIP_DBID_SET[ship.dbid] and ship:inArea(zone.movement.holdingAreas.mothership) then
      for _, craft in ipairs(findReadyHovercraft(ship, zoneState.hovercraft)) do
        local plan = RoutePlanner.reserveCourse(zoneState, {
          guid = craft.guid,
          launchPos = { latitude = ship.latitude, longitude = ship.longitude },
          routeConfig = amphibOps.route,
        }, { isFromDeployLine = true })
        if plan then
          local finalPoint = Leg.move(craft, plan.course, {
            speedKt = amphibOps.hovercraft.speedKt,
            brake = amphibOps.hovercraft.brake,
          })

          GameApi.ScenEdit_SetDoctrine({ guid = craft.guid }, constants.DOCTRINES.LANE_RUN)
          craft:Launch(true)
          zoneState.hovercraft[craft.guid] = { finalPoint = finalPoint, phase = CargoRun.PHASE.ENROUTE, }

          report.add("OK", { hovercraft = craft.guid, beachLane = plan.beachLaneId, slot = plan.slot })
        else
          report.add("SKIP", { hovercraft = craft.guid, reason = "no_cleared_lane_slot" })
        end
      end
    end
  end

  report.emit()
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param craft CMO__Unit
---@param entry SBJ__HovercraftState
local function updateHovercraftPhase(amphibOps, craft, entry)
  if entry.phase == CargoRun.PHASE.ENROUTE then
    Leg.catchUp(craft, entry.finalPoint, DebugFlow.isLandingTeleport(amphibOps))
  end

  CargoRun.step(craft, entry, entry.finalPoint, amphibOps.route.arrivalNm)
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
function Hovercraft.updateHovercraft(amphibOps, zoneState)
  for guid, entry in pairs(zoneState.hovercraft) do
    local craft = GameApi.ScenEdit_GetUnit(guid)
    if craft then
      updateHovercraftPhase(amphibOps, craft, entry)
    end
  end
end

return Hovercraft
