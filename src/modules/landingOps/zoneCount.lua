local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")

---Count units in the operational zones: enemy ground contacts in an air landing zone, and landed China units
---in a zone's CAS area for the beachhead check and the control panel.
local ZoneCount = {}

---@type {name: string, dbid: number}[]
local LANDED_UNIT_TYPES = {
  { name = "ZBD-05",        dbid = constants.PLATFORMS.ZBD05 },
  { name = "ZTD-05",        dbid = constants.PLATFORMS.ZTD05 },
  { name = "PLL-05",        dbid = constants.PLATFORMS.PLL05 },
  { name = "PLZ-96",        dbid = constants.PLATFORMS.PLZ96 },
  { name = "PGZ-09",        dbid = constants.PLATFORMS.PGZ09 },
  { name = "PGZ-95",        dbid = constants.PLATFORMS.PGZ95 },
  { name = "SA-15",         dbid = constants.PLATFORMS.SA15 },
  { name = "AirborneCorps", dbid = constants.PLATFORMS.MC },
  { name = "HMMWV",         dbid = constants.PLATFORMS.HMMWV },
  { name = "ZBD-03",        dbid = constants.PLATFORMS.ZBD03 },
}

---@param zone SBJ__OperationalZoneDescriptor
---@param sideUnits CMO__SideUnit[]
---@return table<string, number> # Unit counts keyed by unit type label
local function countLandedIn(zone, sideUnits)
  local counts = {}
  for _, unitType in ipairs(LANDED_UNIT_TYPES) do
    counts[unitType.name] = 0
  end

  for _, sideUnit in ipairs(sideUnits) do
    local unit = GameApi.ScenEdit_GetUnit(sideUnit.guid)

    if unit and unit:inArea(zone.air.attackHelicopter.zone) then
      for _, unitType in ipairs(LANDED_UNIT_TYPES) do
        if unit.dbid == unitType.dbid then
          counts[unitType.name] = counts[unitType.name] + 1
        end
      end
    end
  end

  return counts
end

---Count enemy ground force contacts in the air landing zone.
---@param contacts CMO__Contact[]
---@param area CMO__ReferencePoint[]
---@return integer # Number of enemy ground units in the area
function ZoneCount.countContactsInArea(contacts, area)
  local count = 0
  for _, contact in ipairs(contacts) do
    if contact:inArea(area) and contact.typed == constants.CONTACT_TYPES.FACILITY_MOBILE then
      count = count + 1
    end
  end
  return count
end

---Count landed China units by type in one zone's CAS area
---@param zone SBJ__OperationalZoneDescriptor
---@return table<string, number> # Unit counts keyed by unit type label
function ZoneCount.countLandedUnits(zone)
  return countLandedIn(zone, GameApi.VP_GetSide({ side = constants.SIDES.RED }).units)
end

---Count landed China units by type in each operational zone's CAS area
---@param zones SBJ__OperationalZoneDescriptor[]
---@return table<string, table<string, number>> # Unit counts keyed by zone name, then by unit type label
function ZoneCount.countUnitsInEachArea(zones)
  local sideUnits = GameApi.VP_GetSide({ side = constants.SIDES.RED }).units
  local result = {}

  for _, zone in ipairs(zones) do
    result[zone.name] = countLandedIn(zone, sideUnits)
  end

  return result
end

return ZoneCount
