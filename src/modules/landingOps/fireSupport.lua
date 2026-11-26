local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local AttackManager = require("src.modules.attackManager")
local Phase = require("src.modules.landingOps.phase")
local StrikePlanner = require("src.modules.strikePlanner.init")

---Fire support for the landings: hold SRBM fire until the fleet arrives, then prepare the landing zones with
---SAG naval gunfire and the recon flight that cues air strikes
local FireSupport = {}

---@param sag SBJ__SAGDescriptor
---@param stationNm number
---@return CMO__Unit[] # The SAG's Type 052Ds within stationNm of the last waypoint of its staging route
local function findDestroyersOnStation(sag, stationNm)
  local route = sag.to and sag.to.amphibiousVehicleStagingArea
  local sagUnit = GameApi.ScenEdit_GetUnit(sag.groupName)

  if not route or #route == 0 or not sagUnit or not sagUnit.group then
    return {}
  end

  local station = route[#route]
  local destroyers = {}

  for _, guid in ipairs(sagUnit.group.unitlist) do
    local ship = GameApi.ScenEdit_GetUnit(guid)
    if ship and ship.dbid == constants.PLATFORMS.TYPE_052D and GameUtils.isWithinNm(guid, station, stationNm) then
      table.insert(destroyers, ship)
    end
  end

  return destroyers
end

---@param contacts CMO__Contact[]
---@param area string[]
---@return string[] # GUIDs of the mobile facility contacts inside the area
local function findMobileFacilities(contacts, area)
  local guids = {}

  for _, contact in ipairs(contacts) do
    if contact.typed == constants.CONTACT_TYPES.FACILITY_MOBILE and contact:inArea(area) then
      table.insert(guids, contact.guid)
    end
  end

  return guids
end

---Each SAG whose Type 052Ds reached their fire station shells the mobile facilities in its area during the assault
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param contacts CMO__Contact[]
function FireSupport.directFirePrep(amphibOps, zone, zoneState, contacts)
  local phases = constants.AMPHIBIOUS_PHASES
  -- The SAGs reach their fire stations only when the LSTs head for the launch stations,
  -- so earlier phases have no ship in range
  if not Phase.isBetween(zoneState.phase, phases.BOAT_ASSAULT, phases.ASSAULT_LANDING) then
    return
  end

  local fireSupport = amphibOps.fireSupport

  for _, sag in ipairs(zone.sags) do
    local targets = sag.area and findMobileFacilities(contacts, sag.area) or {}
    local destroyers = #targets > 0 and findDestroyersOnStation(sag, fireSupport.sagStationNm) or {}

    if #destroyers > 0 then
      GameApi.ScenEdit_SetDoctrine(
        { side = constants.SIDES.RED, unitname = sag.groupName },
        { weapon_control_status_land = constants.WCS.TIGHT }
      )

      AttackManager.attackContacts({
        contacts = targets,
        qty = math.floor(fireSupport.airlandingShotQty / #targets),
        attackingUnits = destroyers,
        weaponDBID = constants.WEAPONS.HPJ_38,
      })
    end
  end
end

---Schedule the zone's recon flight; the strike planner strikes what it finds
---@param config SBJ__Config
---@param reconState SBJ__ReconState
---@param zone SBJ__OperationalZoneDescriptor
function FireSupport.scheduleAirRecon(config, reconState, zone)
  if zone.air.reconTemplate then
    StrikePlanner.addReconEntry(reconState, config.red.recon.templates[zone.air.reconTemplate])
  end
end

---@param config SBJ__Config
---@param amphibOps SBJ__AmphibOpsState
---@return boolean # True when every zone's phase is at WAITING_ASSAULT or beyond
local function hasAllZonesArrived(config, amphibOps)
  for _, zone in ipairs(config.red.amphibOps.zones) do
    local zoneState = amphibOps.zoneStates[zone.name]
    if not zoneState or not Phase.isAtOrAfter(zoneState.phase, constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT) then
      return false
    end
  end

  return true
end

---Evaluate the fire support gate from the SRBM ammo level and the fleet arrival status.
---The hold starts when ammo drops below the threshold while at least one zone has not arrived.
---The hold ends when every zone reaches WAITING_ASSAULT or later. The phase machine only moves forward,
---so the hold stays released.
---@param config SBJ__Config
---@param landingState SBJ__LandingOpsState
---@param getAmmoInventory fun(config: SBJ__Config, ground: SBJ__GroundState, sideName: string, missileType: string): SBJ__AmmoInventoryResult|nil # Only called while the gate can still change
---@return SBJ__LogResult|nil # Set when the gate switched between hold and resume
function FireSupport.evaluateGate(config, landingState, getAmmoInventory)
  local amphib = landingState.amphibOps
  local arrived = hasAllZonesArrived(config, amphib)

  if amphib.fireSupportOnHold and arrived then
    amphib.fireSupportOnHold = false
    return { tag = "RESUME", fields = { scope = "fireSupportGate", reason = "all_zones_at_staging_waters" } }
  end

  if amphib.fireSupportOnHold or arrived then
    return nil
  end

  local report = landingState.ground and getAmmoInventory(
    config,
    landingState.ground,
    constants.SIDES.RED,
    constants.MISSILE_SYSTEM_TYPES.SRBM
  )
  if not report then
    return nil
  end

  if report.total.percentage < config.red.amphibOps.fireSupport.srbmHoldAmmoPct then
    amphib.fireSupportOnHold = true

    return {
      tag = "HOLD",
      fields = {
        scope = "fireSupportGate",
        reason = "srbm_low",
        total = report.total.percentage,
        threshold = config.red.amphibOps.fireSupport.srbmHoldAmmoPct,
        launcher = report.launcher.percentage,
        transloader = report.transloader.percentage,
        canisterStock = report.canisterStock.percentage
      }
    }
  end

  return nil
end

return FireSupport
