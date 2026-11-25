local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local AdminQueries = require("src.modules.landingOps.adminOffloading.queries")
local AdminSteps = require("src.modules.landingOps.adminOffloading.steps")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Lanes = require("src.modules.landingOps.lanes")
local Leg = require("src.modules.landingOps.leg")

---Park one barge and two RORO queues on three adjacent open beach lanes of each water lane, then unload the ROROs
---onto the beach through the barge bridge. Every tick is idempotent: all progress lives in zoneState.adminOffloading.
local AdminOffloading = {}

---Find every group ship and bridge. CMO stops finding a unit once it is destroyed, so a unit not found is lost.
---@param state SBJ__AdminOffloadingState
---@return table<string, CMO__Unit> unitMap Group ships and bridges still found, keyed by GUID
---@return string|nil lostGuid First group ship or bridge not found; nil when all are found
local function findGroupUnits(state)
  local unitMap = {}
  local lostGuid

  for _, group in ipairs(state.groups) do
    local guids = AdminQueries.findGroupShipGuids(group)
    if group.bridgeGuid then
      table.insert(guids, group.bridgeGuid)
    end

    for _, guid in ipairs(guids) do
      local unit = GameApi.ScenEdit_GetUnit(guid)
      if unit then
        unitMap[guid] = unit
      else
        lostGuid = lostGuid or guid
      end
    end
  end

  return unitMap, lostGuid
end

---@param offloadCtx SBJ__AdminOffloadingContext
---@param lostGuid string
local function abort(offloadCtx, lostGuid)
  offloadCtx.state.isAborted = true

  for _, group in ipairs(offloadCtx.state.groups) do
    for _, guid in ipairs(AdminQueries.findGroupShipGuids(group)) do
      local ship = offloadCtx.unitMap[guid]
      if ship then
        Leg.hold(ship)
      end
    end
  end

  offloadCtx.report.add("WARN", { event = "aborted", lost = lostGuid })
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param params SBJ__ZoneTickParams
---@return SBJ__AdminOffloadingContext offloadCtx
---@return string|nil lostGuid First group ship or bridge not found; nil when all are found
local function buildContext(amphibOps, zone, zoneState, params)
  local unitMap, lostGuid = findGroupUnits(zoneState.adminOffloading)
  local lanes = Lanes.getPlan(zoneState)

  return {
    adminConfig = amphibOps.adminOffloading,
    brake = amphibOps.formation.brake,
    routeConfig = amphibOps.route,
    zone = zone,
    zoneState = zoneState,
    state = zoneState.adminOffloading,
    currentTime = params.currentTime,
    isFastForward = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING),
    lanes = lanes,
    frame = LaneGeometry.buildFrame(lanes),
    unitMap = unitMap,
    report = LogFormat.report(constants.TAGS.ADMIN_OFFLOADING, "zone=" .. zone.name, "Admin offloading"),
  }, lostGuid
end

---Update administrative offloading of a zone for one tick, in this order: loss check, barge groups, RORO queues,
---then for each group the barge parking and bridge, the berth recall and shift, and the offload of the active berth.
---Any lost group ship or bridge aborts the zone for good and holds every remaining group ship in place.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param params SBJ__ZoneTickParams
---@return boolean # True once the zone is aborted, so the caller completes the phase
function AdminOffloading.update(amphibOps, zone, zoneState, params)
  local state = zoneState.adminOffloading
  if state.isAborted then
    return true
  end

  local offloadCtx, lostGuid = buildContext(amphibOps, zone, zoneState, params)
  if lostGuid then
    abort(offloadCtx, lostGuid)
    offloadCtx.report.emit()

    return true
  end

  AdminSteps.assignBarges(offloadCtx, params.ships)
  AdminSteps.assignROROs(offloadCtx, params.ships)

  for _, group in ipairs(state.groups) do
    AdminSteps.holdBarge(offloadCtx, group)
    AdminSteps.createBridge(offloadCtx, group)
    AdminSteps.holdArrivedROROs(offloadCtx, group)
    AdminSteps.recallEmptyROROs(offloadCtx, group)
    AdminSteps.offloadFromActiveBerth(offloadCtx, group)
  end

  offloadCtx.report.emit()

  return false
end

return AdminOffloading
