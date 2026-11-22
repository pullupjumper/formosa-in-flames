local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")

---Own the cargo run of a transport (helicopter, airlifter, hovercraft): it waits loaded aboard its host,
---goes out to its drop point, unloads there, then heads home.
---Callers set the course and launch; this module finds the ready transports and moves each run through its phases.
local CargoRun = {}

---@enum SBJ__CargoRunPhaseType
CargoRun.PHASE = {
  ENROUTE   = "enroute",
  UNLOADING = "unloading",
  RETURNING = "returning",
}

---@param unit CMO__Unit
---@return boolean
local function isCargoUnloaded(unit)
  return unit.condition == constants.UNIT_CONDITIONS.UNDERWAY and unit.cargo == nil
end

---Find the transports aboard a host that are ready and loaded
---@param host CMO__Unit Ship or airfield
---@param platformType string Key of host.embarkedUnits
---@param dbid number Transport DBID
---@param skipMap? table<string, any> GUIDs to leave out, for example transports already on a run
---@return CMO__Unit[]
function CargoRun.findReady(host, platformType, dbid, skipMap)
  local ready = {}
  local embarked = host.embarkedUnits and host.embarkedUnits[platformType] or {}

  for _, guid in ipairs(embarked) do
    if not (skipMap and skipMap[guid]) then
      local unit = GameApi.ScenEdit_GetUnit(guid)
      if unit and unit.dbid == dbid and unit.readytime_v == 0 and #AmphibiousLogistics.getCargo(unit) > 0 then
        table.insert(ready, unit)
      end
    end
  end

  return ready
end

---@param unit CMO__Unit
---@param run {phase: SBJ__CargoRunPhaseType}
function CargoRun.recallToBase(unit, run)
  unit:RTB(true)
  run.phase = CargoRun.PHASE.RETURNING
end

---Move a run one step: at the drop point unload the cargo, and once the cargo is out recall it to base
---@param unit CMO__Unit
---@param run {phase: SBJ__CargoRunPhaseType}
---@param dropPoint CMO__Location
---@param arrivalNm number
function CargoRun.step(unit, run, dropPoint, arrivalNm)
  if run.phase == CargoRun.PHASE.ENROUTE then
    if GameUtils.isWithinNm(unit.guid, dropPoint, arrivalNm) then
      GameApi.ScenEdit_UnloadCargo(unit.guid)
      run.phase = CargoRun.PHASE.UNLOADING
    end
  elseif run.phase == CargoRun.PHASE.UNLOADING and isCargoUnloaded(unit) then
    CargoRun.recallToBase(unit, run)
  end
end

return CargoRun
