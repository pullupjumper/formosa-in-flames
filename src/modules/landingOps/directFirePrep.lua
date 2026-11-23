local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local AttackManager = require("src.modules.attackManager")
local StrikePlanner = require("src.modules.strikePlanner.init")

---Direct fire preparation on the landing zones: SAG naval gunfire and the recon flight that cues air strikes
local DirectFirePrep = {}

---Phases in which the SAGs shell the airlanding zone. They reach their fire stations only when the LSTs head
---for the launch stations, so earlier phases have no ship in range
---@type table<string, true>
local NAVAL_FIRE_PHASES = {
  [constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT]      = true,
  [constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING] = true,
  [constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING]   = true,
}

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
---@return integer # Number of SAGs that opened fire
function DirectFirePrep.attackAirlandingZone(amphibOps, zone, zoneState, contacts)
  if not NAVAL_FIRE_PHASES[zoneState.phase] then
    return 0
  end

  local fireSupport = amphibOps.fireSupport
  local firedCount = 0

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

      firedCount = firedCount + 1
    end
  end

  return firedCount
end

---Schedule the zone's recon flight; the strike planner strikes what it finds
---@param config SBJ__Config
---@param reconState SBJ__ReconState
---@param zone SBJ__OperationalZoneDescriptor
function DirectFirePrep.scheduleAirRecon(config, reconState, zone)
  if zone.air.reconTemplate then
    StrikePlanner.addReconEntry(reconState, config.red.recon.templates[zone.air.reconTemplate])
  end
end

return DirectFirePrep
