local constants = require("src.core.constants")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local AcvWave = require("src.modules.landingOps.acvWave")
local AdminOffloading = require("src.modules.landingOps.adminOffloading")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local Breacher = require("src.modules.landingOps.breacher")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local DirectFirePrep = require("src.modules.landingOps.directFirePrep")
local FireSupportGate = require("src.modules.landingOps.fireSupportGate")
local HeliWave = require("src.modules.landingOps.heliWave")
local Hovercraft = require("src.modules.landingOps.hovercraft")
local InlandAdvance = require("src.modules.landingOps.inlandAdvance")
local MineClearing = require("src.modules.landingOps.mineClearing")
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local ShipMovement = require("src.modules.landingOps.shipMovement")
local ZoneCount = require("src.modules.landingOps.zoneCount")
local MissileSystem = require("src.modules.missileSystem.init")

local Coordinator = {}

-- ============================================================================
-- Helpers
-- ============================================================================

---@param tickCtx SBJ__LandingTickContext
---@return SBJ__ZoneTickParams
local function buildZoneTickParams(tickCtx)
  return { ships = tickCtx.filteredShips, currentTime = tickCtx.currentTime }
end

---@param config SBJ__Config
---@param landingState SBJ__LandingOpsState
---@param zone SBJ__OperationalZoneDescriptor
local function startZoneAirSetup(config, landingState, zone)
  if zone.air.transportAircraft then
    AmphibiousLogistics.transferTransportAircraftCargo(zone.air.transportAircraft)
  end

  DirectFirePrep.scheduleAirRecon(config, landingState.recon, zone)
end

---@param tickCtx SBJ__LandingTickContext
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@return boolean # True if no ACV, hovercraft or boat is left on the deploy line
local function isDeployLineReleased(tickCtx, zone, zoneState)
  return not AcvWave.hasUnreleasedACV(zoneState, tickCtx.filteredShips) and
      not Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, tickCtx.filteredShips) and
      not AssaultBoat.hasPendingBoats(zoneState)
end

---@type SBJ__PhaseStep
local function stepMoving(tickCtx, zone, zoneState)
  local config = tickCtx.config

  if not GameUtils.isAfterStartTime(config.red.triggers.amphibiousOps.startTime) then
    return
  end

  local done, stations = ShipMovement.moveToHoldingAreas(
    zone,
    tickCtx.landingState.amphibOps.calculationResult,
    tickCtx.filteredShips,
    config.red.amphibOps
  )
  zoneState.holdingStations = stations

  if done then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL
  end
end

---@type SBJ__PhaseStep
local function stepWaitingArrival(tickCtx, zone, zoneState)
  local arrivedShips = ShipMovement.findArrivedFleet(
    tickCtx.config.red.amphibOps.formation.holding,
    zoneState,
    tickCtx.currentTime
  )

  if not arrivedShips then
    return
  end

  local done = AmphibiousLogistics.transfer(zone, arrivedShips)

  if done then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT
    zoneState.assaultStartedAt = tickCtx.currentTime
    startZoneAirSetup(tickCtx.config, tickCtx.landingState, zone)
  end
end

---@type SBJ__PhaseStep
local function stepWaitingAssault(tickCtx, zone, zoneState)
  local amphibOps = tickCtx.config.red.amphibOps
  local contactCount = ZoneCount.countContactsInArea(tickCtx.contacts, zone.air.transportHelicopter.zone)
  local elapsed = tickCtx.currentTime - (zoneState.assaultStartedAt or tickCtx.currentTime)
  local shouldLaunch = contactCount < zone.air.contactThreshold or
      elapsed >= amphibOps.periodSec or
      DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT)

  if not shouldLaunch then
    return
  end

  -- Lay this zone's mines first so the fast-forward sweep in startMineClearing has mines to remove
  if DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.MINE_CLEARING) then
    MineClearing.createMinefield(zone)
  end

  if MineClearing.startMineClearing(amphibOps, zone, zoneState, tickCtx.filteredShips) then
    zoneState.lastCargoLoadAt = tickCtx.currentTime
    zoneState.phase = constants.AMPHIBIOUS_PHASES.MINE_CLEARING
  end
end

---@type SBJ__PhaseStep
local function stepMineClearing(tickCtx, zone, zoneState)
  local amphibOps = tickCtx.config.red.amphibOps

  if not MineClearing.updateMineClearing(amphibOps, zoneState) then
    return
  end

  local done = AssaultBoat.pairBoats(zone, zoneState, tickCtx.filteredShips) and
      Breacher.assignSeats(amphibOps, zone, zoneState, tickCtx.filteredShips) and
      ObstacleClearing.buildCells(amphibOps, zone, zoneState) and
      ShipMovement.moveToLaunchStations(amphibOps, zone, zoneState, tickCtx.filteredShips)

  if done then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT
    HeliWave.schedule(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
  end
end

---Obstacle clearing starts with the first boat ashore. Boats still under way never hold the zone back
---@type SBJ__PhaseStep
local function stepBoatAssault(_, _, zoneState)
  if next(AssaultBoat.findLandedLaneIdSet(zoneState)) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING
  end
end

---The ACVs go once one lane is through its obstacles. They only take cleared lanes
---@type SBJ__PhaseStep
local function stepObstacleClearing(_, _, zoneState)
  if ObstacleClearing.hasClearedLane(zoneState) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
  end
end

---The beachhead holds once enough ACVs are ashore, or once no ship still carries one: sunk ships and lost ACVs
---can leave the zone short of beachheadVehicles for good
---@type SBJ__PhaseStep
local function stepAssaultLanding(tickCtx, zone, zoneState)
  local counts = ZoneCount.countLandedUnits(zone)
  local landedVehicles = 0

  for _, acvType in ipairs(AcvWave.ACV_TYPES) do
    landedVehicles = landedVehicles + (counts[acvType.name] or 0)
  end

  local hasBeachhead = landedVehicles >= zone.landing.beachheadVehicles

  if hasBeachhead or not AcvWave.hasUnreleasedACV(zoneState, tickCtx.filteredShips) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING
  end
end

---@type SBJ__PhaseStep
local function stepWaitingAdminOffloading(tickCtx, zone, zoneState)
  if not isDeployLineReleased(tickCtx, zone, zoneState) then
    return
  end

  local isHalted = AdminOffloading.update(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))

  if isHalted then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.COMPLETED
  end
end

---@type SBJ__PhaseStep
local function stepHovercraft(tickCtx, zone, zoneState)
  local amphibOps = tickCtx.config.red.amphibOps

  if AcvWave.isFirstWaveFull(amphibOps, zone, zoneState, tickCtx.currentTime) then
    Hovercraft.launchHovercraft(amphibOps, zone, zoneState, tickCtx.filteredShips)
  end

  Hovercraft.updateHovercraft(amphibOps, zoneState)
end

---Launch and track the assault boats, breach each lane on its own, and move the columns of open lanes
---across the land minefield. A late boat still breaches its lane after the zone moved on
---@param tickCtx SBJ__LandingTickContext
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
local function stepBeachLanes(tickCtx, zone, zoneState)
  local amphibOps = tickCtx.config.red.amphibOps
  AssaultBoat.launchBoats(amphibOps, zone, zoneState)
  AssaultBoat.updateBoats(amphibOps, zoneState)
  Breacher.update(amphibOps, zone, zoneState, tickCtx.currentTime)
  InlandAdvance.update(amphibOps, zone, zoneState)
end

---Phase order, from top to bottom. The steps are not exclusive: a step that advances the phase lets
---the next step run in the same tick. A zone can cross several phases at once.
---@type { phase: string, step: SBJ__PhaseStep }[]
local PHASE_STEPS = {
  { phase = constants.AMPHIBIOUS_PHASES.MOVING,                   step = stepMoving },
  { phase = constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL,          step = stepWaitingArrival },
  { phase = constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT,          step = stepWaitingAssault },
  { phase = constants.AMPHIBIOUS_PHASES.MINE_CLEARING,            step = stepMineClearing },
  { phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT,             step = stepBoatAssault },
  { phase = constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING,        step = stepObstacleClearing },
  { phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING,          step = stepAssaultLanding },
  { phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING, step = stepWaitingAdminOffloading },
}

---@param tickCtx SBJ__LandingTickContext
---@param zones SBJ__OperationalZoneDescriptor[]
local function processZones(tickCtx, zones)
  for _, zone in ipairs(zones) do
    local zoneState = tickCtx.landingState.amphibOps.zoneStates[zone.name]

    for _, entry in ipairs(PHASE_STEPS) do
      if zoneState.phase == entry.phase then
        entry.step(tickCtx, zone, zoneState)

        if zoneState.phase ~= entry.phase then
          Logger.log(constants.TAGS.AMPHIBIOUS_ASSAULT, LogFormat.line("OK", {
            scope = "phase",
            zone = zone.name,
            from = entry.phase,
            to = zoneState.phase,
            time = os.date(constants.UTC_DATE_FORMAT, tickCtx.currentTime),
          }))
        end
      end
    end

    HeliWave.update(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
    DirectFirePrep.attackAirlandingZone(tickCtx.config.red.amphibOps, zone, zoneState, tickCtx.contacts)

    local phaseOrder = constants.AMPHIBIOUS_PHASE_ORDER
    if phaseOrder[zoneState.phase] >= phaseOrder[constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT] then
      stepBeachLanes(tickCtx, zone, zoneState)
    end

    if constants.AMPHIBIOUS_LANDING_PHASES[zoneState.phase] then
      AcvWave.update(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
      stepHovercraft(tickCtx, zone, zoneState)
    end
  end
end

---@param tickCtx SBJ__LandingTickContext
local function processRemainingCargoTransfer(tickCtx)
  local config, landingState = tickCtx.config, tickCtx.landingState
  local currentTime, filteredShips = tickCtx.currentTime, tickCtx.filteredShips

  for _, zone in ipairs(config.red.amphibOps.zones) do
    local zoneState = landingState.amphibOps.zoneStates[zone.name]

    if zoneState.lastCargoLoadAt then
      local elapsed = currentTime - zoneState.lastCargoLoadAt

      if elapsed >= config.red.amphibOps.heliWave.cargoReloadSec then
        local ok = AmphibiousLogistics.transferRemainingCargos(zone, filteredShips)

        if ok then
          if zone.air.transportAircraft then
            AmphibiousLogistics.transferTransportAircraftCargo(zone.air.transportAircraft)
          end

          zoneState.lastCargoLoadAt = currentTime
        end
      end
    end
  end
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param config SBJ__Config
---@param landingState SBJ__LandingOpsState
---@param params SBJ__LandingTickParams
function Coordinator.process(config, landingState, params)
  ---@type SBJ__LandingTickContext
  local tickCtx = {
    config = config,
    landingState = landingState,
    contacts = params.contacts,
    currentTime = params.currentTime,
    filteredShips = params.filteredShips
  }

  processZones(tickCtx, config.red.amphibOps.zones)
  processRemainingCargoTransfer(tickCtx)
  local gateResult = FireSupportGate.evaluate(config, landingState, MissileSystem.getAmmoInventory)

  if gateResult then
    Logger.log(constants.TAGS.AMPHIBIOUS_ASSAULT, LogFormat.line(gateResult.tag, gateResult.fields))
  end
end

return Coordinator
