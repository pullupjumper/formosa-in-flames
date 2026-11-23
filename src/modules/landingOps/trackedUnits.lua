local GameApi = require("src.utils.gameApi")

---Own the rule for units that landingOps tracks and that are destroyed: remove the GUID from every record of the zone.
---The kill event calls remove. Each poll looks units up through findUnit, so a unit that the event missed
---is removed at the first failed lookup and is not looked up again.
local TrackedUnits = {}

---@param unitMaps table<string, any>[]
---@param guid string
---@return boolean # True if a record held the GUID
local function removeFromMaps(unitMaps, guid)
  local isRemoved = false
  for _, unitMap in ipairs(unitMaps) do
    if unitMap[guid] then
      unitMap[guid] = nil
      isRemoved = true
    end
  end
  return isRemoved
end

---@param acvGuidMap table<string, string[]>
---@param guid string
---@return boolean # True if an ACV list held the GUID
local function removeACV(acvGuidMap, guid)
  for _, guids in pairs(acvGuidMap) do
    for i = #guids, 1, -1 do
      if guids[i] == guid then
        table.remove(guids, i)
        return true
      end
    end
  end
  return false
end

---Free every parking slot that a GUID holds. Write false, not nil, to keep each slot table a dense array
---@param parkingSlots SBJ__LaneSlotsState
---@param guid string
---@return boolean # True if the GUID held a slot
local function removeSlotHolder(parkingSlots, guid)
  local isRemoved = false
  for _, slotMap in pairs(parkingSlots) do
    for slot, holder in ipairs(slotMap) do
      if holder == guid then
        slotMap[slot] = false
        isRemoved = true
      end
    end
  end
  return isRemoved
end

---Remove a destroyed unit from every record of the zone. One unit can sit in two records,
---for example an assault boat and the parking slot it holds. A sunk ship takes its breacher seats and launch station with it
---@param zoneState SBJ__ZoneState
---@param guid string
---@return boolean # True if a record held the unit and it is now removed
function TrackedUnits.remove(zoneState, guid)
  local heliWave = zoneState.heliWave or {}
  local isMapRemoved = removeFromMaps({
    zoneState.assaultBoats,
    zoneState.hovercraft,
    zoneState.minesweepers,
    zoneState.breachers,
    zoneState.breacherSeats,
    zoneState.launchStations,
    zoneState.holdingStations,
    heliWave.transport and heliWave.transport.currentWave or {},
    heliWave.attackHelis or {},
    heliWave.airlift and heliWave.airlift.currentWave or {},
  }, guid)
  local isACVRemoved = removeACV(zoneState.acvWave.guids, guid)
  local isSlotRemoved = removeSlotHolder(zoneState.parkingSlots, guid)
  local isRallySlotRemoved = removeSlotHolder(zoneState.rallySlots, guid)
  return isMapRemoved or isACVRemoved or isSlotRemoved or isRallySlotRemoved
end

---@param zoneState SBJ__ZoneState
---@param guid string
---@return boolean # True if the unit is no longer found and is now removed
function TrackedUnits.removeMissing(zoneState, guid)
  return TrackedUnits.findUnit(zoneState, guid) == nil
end

---Find a tracked unit. A unit that is no longer found is removed from every record of the zone
---@param zoneState SBJ__ZoneState
---@param guid string
---@return CMO__Unit|nil # nil when the unit is no longer found
function TrackedUnits.findUnit(zoneState, guid)
  local unit = GameApi.ScenEdit_GetUnit(guid)
  if not unit then
    TrackedUnits.remove(zoneState, guid)
  end
  return unit
end

return TrackedUnits
