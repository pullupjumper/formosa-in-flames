local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local CargoRun = require("src.modules.landingOps.cargoRun")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local Leg = require("src.modules.landingOps.leg")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

---Route loaded Type 726A hovercraft from the LHD and LPDs through cleared lanes to a parking slot.
---Route each hovercraft once. After it arrives, it unloads at its parking slot.
local Hovercraft = {}

---@param ship CMO__Unit
---@param hovercraftMap table<string, SBJ__HovercraftState>
---@return CMO__Unit[]
local function findReadyHovercraft(ship, hovercraftMap)
  return CargoRun.findReady(ship, constants.PLATFORM_TYPES.BOATS, constants.PLATFORMS.TYPE_726A, hovercraftMap)
end

---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ships CMO__SideUnit[]
---@return boolean # True if a ready hovercraft is still on its mothership
function Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, ships)
  for _, sideUnit in ipairs(ships) do
    local ship = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if ship and constants.MOTHERSHIP_DBID_SET[ship.dbid] and ship:inArea(zone.movement.holdingAreas.mothership) and
        #findReadyHovercraft(ship, zoneState.hovercraft) > 0 then
      return true
    end
  end

  return false
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param ships CMO__SideUnit[]
function Hovercraft.launchHovercraft(amphibOps, zone, zoneState, ships)
  if not zoneState.lanes then
    return
  end

  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Launch hovercraft")

  for _, sideUnit in ipairs(ships) do
    local ship = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if ship and constants.MOTHERSHIP_DBID_SET[ship.dbid] and ship:inArea(zone.movement.holdingAreas.mothership) then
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

          GameApi.ScenEdit_SetDoctrine({ guid = craft.guid }, { automatic_evasion = false, navigation_surface = 2 })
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
  if entry.phase == CargoRun.PHASE.ENROUTE and DebugFlow.isLandingTeleport(amphibOps) then
    craft.course = nil
    DebugFlow.teleport(craft.guid, entry.finalPoint)
  end

  CargoRun.step(craft, entry, entry.finalPoint, amphibOps.route.arrivalNm)
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zoneState SBJ__ZoneState
function Hovercraft.updateHovercraft(amphibOps, zoneState)
  for guid, entry in pairs(zoneState.hovercraft) do
    local craft = TrackedUnits.findUnit(zoneState, guid)
    if craft then
      updateHovercraftPhase(amphibOps, craft, entry)
    end
  end
end

return Hovercraft
