local constants = require("src.core.constants")
local PersistentState = require("src.core.persistentState")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local Coordinator = require("src.modules.landingOps.coordinator")
local MapOverlay = require("src.modules.landingOps.mapOverlay")
local ShipMovement = require("src.modules.landingOps.shipMovement")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")
local ZoneCount = require("src.modules.landingOps.zoneCount")

local LandingOps = {}

---@param config SBJ__Config
---@param saveData SBJ__SaveData
function LandingOps.init(config, saveData)
  local amphibOps = config.red.amphibOps
  ShipMovement.buildHoldingPositions(
    amphibOps.zones,
    amphibOps.formation,
    PersistentState.landingOps(saveData).amphibOps.calculationResult
  )
end

---@param config SBJ__Config
---@param saveData SBJ__SaveData
function LandingOps.process(config, saveData)
  local contacts = GameApi.ScenEdit_GetContacts(constants.SIDES.RED)
  if not contacts then
    Logger.error(LogFormat.line("ERROR", { scope = "landingOps", reason = "contacts_missing" }))
    return
  end

  local sideUnits = GameApi.VP_GetSide({ side = constants.SIDES.RED }):unitsBy(constants.UNIT_TYPES.SHIP)
  if not sideUnits then
    Logger.error(LogFormat.line("ERROR", { scope = "landingOps", reason = "ships_missing" }))
    return
  end

  local ships = {}

  for _, sideUnit in ipairs(sideUnits) do
    local ship = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if ship then
      table.insert(ships, ship)
    end
  end

  local currentTime = GameApi.ScenEdit_CurrentTime()
  local startTime = os.clock()

  Coordinator.process(config, PersistentState.landingOps(saveData), {
    contacts = contacts,
    currentTime = currentTime,
    ships = ships
  })

  local endTime = os.clock()
  Logger.log(constants.TAGS.AMPHIBIOUS_ASSAULT, LogFormat.line("OK", {
    scope = "landingOpsProcess",
    time = os.date(constants.UTC_DATE_FORMAT, currentTime),
    elapsedSec = string.format("%.4f", endTime - startTime)
  }))
end

---Remove a destroyed unit from the landing records of every zone. Units that landingOps does not record are ignored
---@param saveData SBJ__SaveData
---@param guid string
---@return boolean # True if a record held the unit and it is now removed
function LandingOps.removeDestroyedUnit(saveData, guid)
  local isRemoved = false
  for _, zoneState in pairs(PersistentState.landingOps(saveData).amphibOps.zoneStates) do
    isRemoved = TrackedUnits.remove(zoneState, guid) or isRemoved
  end
  return isRemoved
end

---Count landed China units by type in each operational zone's CAS area
---@param config SBJ__Config
---@return SBJ__LandingUnitCountSet # Unit counts keyed by zone name, then by unit type label
function LandingOps.countUnitsInEachArea(config)
  return ZoneCount.countUnitsInEachArea(config.red.amphibOps.zones)
end

---Build the landing zone areas and lanes the control panel map draws
---@param config SBJ__Config
---@param saveData SBJ__SaveData
---@param layers SBJ__LandingMapLayers
---@return SBJ__LandingZoneOverlay[]
function LandingOps.buildMapOverlay(config, saveData, layers)
  return MapOverlay.build(config, saveData, layers)
end

---Move the obstacle area and land minefield reference points the player placed
---@param config SBJ__Config
---@param points SBJ__LandingAreaPoint[]
function LandingOps.placeBarriers(config, points)
  MapOverlay.placeBarriers(config, points)
end

return LandingOps
