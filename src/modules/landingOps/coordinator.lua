local constants = require("src.core.constants")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local AcvWave = require("src.modules.landingOps.acvWave")
local AdminOffloading = require("src.modules.landingOps.adminOffloading.init")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local FireSupport = require("src.modules.landingOps.fireSupport")
local HeliWave = require("src.modules.landingOps.heliWave")
local Hovercraft = require("src.modules.landingOps.hovercraft")
local InlandAdvance = require("src.modules.landingOps.inlandAdvance")
local MineClearing = require("src.modules.landingOps.mineClearing")
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local Phase = require("src.modules.landingOps.phase")
local ShipMovement = require("src.modules.landingOps.shipMovement")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")
local ZoneCount = require("src.modules.landingOps.zoneCount")
local MissileSystem = require("src.modules.missileSystem.init")

local Coordinator = {}

---@param tickCtx SBJ__LandingTickContext
---@return SBJ__ZoneTickParams
local function buildZoneTickParams(tickCtx)
  return { ships = tickCtx.ships, currentTime = tickCtx.currentTime }
end

---@param config SBJ__Config
---@param landingState SBJ__LandingOpsState
---@param zone SBJ__OperationalZoneDescriptor
local function startZoneAirSetup(config, landingState, zone)
  if zone.air.transportAircraft then
    AmphibiousLogistics.transferTransportAircraftCargo(zone.air.transportAircraft)
  end

  FireSupport.scheduleAirRecon(config, landingState.recon, zone)
end

---@param tickCtx SBJ__LandingTickContext
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@return boolean # True if no ACV, hovercraft or boat is left on the deploy line
local function isDeployLineReleased(tickCtx, zone, zoneState)
  return not AcvWave.hasUnreleasedACV(zoneState, tickCtx.ships) and
      not Hovercraft.hasUnlaunchedHovercraft(zone, zoneState, tickCtx.ships) and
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
    tickCtx.ships,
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

  AmphibiousLogistics.transfer(zone, arrivedShips)
  zoneState.phase = constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT
  zoneState.assaultStartedAt = tickCtx.currentTime

  startZoneAirSetup(tickCtx.config, tickCtx.landingState, zone)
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

  if MineClearing.startMineClearing(amphibOps, zone, zoneState, tickCtx.ships) then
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

  AssaultBoat.pairBoats(zone, zoneState, tickCtx.ships)
  AcvWave.assignBreacherSeats(amphibOps, zone, zoneState, tickCtx.ships)
  ObstacleClearing.buildCells(amphibOps, zone, zoneState)

  if ShipMovement.moveToLaunchStations(amphibOps, zone, zoneState, tickCtx.ships) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT
    HeliWave.schedule(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
  end
end

---@type SBJ__PhaseStep
local function stepBoatAssault(_, _, zoneState)
  if next(AssaultBoat.findLandedLaneIdSet(zoneState)) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING
  end
end

---@type SBJ__PhaseStep
local function stepObstacleClearing(_, _, zoneState)
  if ObstacleClearing.hasClearedLane(zoneState) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
  end
end

---@type SBJ__PhaseStep
local function stepAssaultLanding(tickCtx, zone, zoneState)
  local counts = ZoneCount.countLandedUnits(zone)
  local landedVehicles = 0

  for _, acvType in ipairs(AcvWave.ACV_TYPES_BY_PRIORITY) do
    landedVehicles = landedVehicles + (counts[acvType.name] or 0)
  end

  local hasBeachhead = landedVehicles >= zone.landing.beachheadVehicles
  if hasBeachhead or not AcvWave.hasUnreleasedACV(zoneState, tickCtx.ships) then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING
  end
end

---@type SBJ__PhaseStep
local function stepWaitingAdminOffloading(tickCtx, zone, zoneState)
  if not isDeployLineReleased(tickCtx, zone, zoneState) then
    return
  end

  local isAborted = AdminOffloading.update(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
  if isAborted then
    zoneState.phase = constants.AMPHIBIOUS_PHASES.COMPLETED
  end
end

---@type SBJ__PhaseStep
local function stepHovercraft(tickCtx, zone, zoneState)
  local amphibOps = tickCtx.config.red.amphibOps
  if zoneState.acvWave.isFirstWaveFull then
    Hovercraft.launchHovercraft(amphibOps, zone, zoneState, tickCtx.ships)
  end

  Hovercraft.updateHovercraft(amphibOps, zoneState)
end

---@param tickCtx SBJ__LandingTickContext
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
local function stepBeachLanes(tickCtx, zone, zoneState)
  local amphibOps = tickCtx.config.red.amphibOps
  AssaultBoat.launchBoats(amphibOps, zone, zoneState)
  AssaultBoat.updateBoats(amphibOps, zoneState)
  ObstacleClearing.update(amphibOps, zone, zoneState, tickCtx.currentTime)
  InlandAdvance.update(amphibOps, zone, zoneState)
end

---@type table<SBJ__AmphibiousPhaseType, SBJ__PhaseStep>
local PHASE_STEP_MAP = {
  [constants.AMPHIBIOUS_PHASES.MOVING]                   = stepMoving,
  [constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL]          = stepWaitingArrival,
  [constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT]          = stepWaitingAssault,
  [constants.AMPHIBIOUS_PHASES.MINE_CLEARING]            = stepMineClearing,
  [constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT]             = stepBoatAssault,
  [constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING]        = stepObstacleClearing,
  [constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING]          = stepAssaultLanding,
  [constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING] = stepWaitingAdminOffloading,
}

---@param tickCtx SBJ__LandingTickContext
---@param zones SBJ__OperationalZoneDescriptor[]
local function processZones(tickCtx, zones)
  for _, zone in ipairs(zones) do
    local zoneState = tickCtx.landingState.amphibOps.zoneStates[zone.name]
    TrackedUnits.removeMissing(zoneState)

    local step = PHASE_STEP_MAP[zoneState.phase]
    while step do
      local previousPhase = zoneState.phase

      step(tickCtx, zone, zoneState)

      if zoneState.phase == previousPhase then
        break
      end

      Logger.log(constants.TAGS.AMPHIBIOUS_ASSAULT, LogFormat.line("OK", {
        scope = "phase",
        zone = zone.name,
        from = previousPhase,
        to = zoneState.phase,
        time = os.date(constants.UTC_DATE_FORMAT, tickCtx.currentTime),
      }))

      if Phase.isAtOrAfter(previousPhase, zoneState.phase) then
        break
      end

      step = PHASE_STEP_MAP[zoneState.phase]
    end

    HeliWave.update(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
    FireSupport.directFirePrep(tickCtx.config.red.amphibOps, zone, zoneState, tickCtx.contacts)

    if Phase.isAtOrAfter(zoneState.phase, constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT) then
      stepBeachLanes(tickCtx, zone, zoneState)
    end

    if Phase.isAtOrAfter(zoneState.phase, constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING) then
      AcvWave.update(tickCtx.config.red.amphibOps, zone, zoneState, buildZoneTickParams(tickCtx))
      stepHovercraft(tickCtx, zone, zoneState)
    end
  end
end

---@param tickCtx SBJ__LandingTickContext
local function processRemainingCargoTransfer(tickCtx)
  local config, landingState = tickCtx.config, tickCtx.landingState
  local currentTime, ships = tickCtx.currentTime, tickCtx.ships

  for _, zone in ipairs(config.red.amphibOps.zones) do
    local zoneState = landingState.amphibOps.zoneStates[zone.name]
    if zoneState.lastCargoLoadAt then
      local elapsed = currentTime - zoneState.lastCargoLoadAt
      if elapsed >= config.red.amphibOps.heliWave.cargoReloadSec then
        AmphibiousLogistics.transferRemainingCargos(zone, ships)

        if zone.air.transportAircraft then
          AmphibiousLogistics.transferTransportAircraftCargo(zone.air.transportAircraft)
        end

        zoneState.lastCargoLoadAt = currentTime
      end
    end
  end
end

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
    ships = params.ships
  }
  processZones(tickCtx, config.red.amphibOps.zones)
  processRemainingCargoTransfer(tickCtx)
  local gateResult = FireSupport.evaluateGate(config, landingState, MissileSystem.getAmmoInventory)

  if gateResult then
    Logger.log(constants.TAGS.AMPHIBIOUS_ASSAULT, LogFormat.line(gateResult.tag, gateResult.fields))
  end
end

return Coordinator
