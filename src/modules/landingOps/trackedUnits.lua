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

---@param zoneState SBJ__ZoneState
---@return table<string, any>[] # Records of the zone keyed by unit GUID
local function listUnitMaps(zoneState)
  local heliWave = zoneState.heliWave or {}

  return {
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
  }
end

---Remove a destroyed unit from every record of the zone. One unit can sit in two records,
---for example an assault boat and the parking slot it holds. A sunk ship takes its breacher seats and launch station with it
---@param zoneState SBJ__ZoneState
---@param guid string
---@return boolean # True if a record held the unit and it is now removed
function TrackedUnits.remove(zoneState, guid)
  local isMapRemoved = removeFromMaps(listUnitMaps(zoneState), guid)
  local isACVRemoved = removeACV(zoneState.acvWave.guids, guid)
  local isSlotRemoved = removeSlotHolder(zoneState.parkingSlots, guid)
  local isRallySlotRemoved = removeSlotHolder(zoneState.rallySlots, guid)
  return isMapRemoved or isACVRemoved or isSlotRemoved or isRallySlotRemoved
end

---Remove every recorded unit that no longer exists, for kills the destroyed event missed.
---Run it at the start of a zone's tick so the rest of the tick reads only living units
---@param zoneState SBJ__ZoneState
function TrackedUnits.prune(zoneState)
  local guidSet = {}

  for _, unitMap in ipairs(listUnitMaps(zoneState)) do
    for guid in pairs(unitMap) do
      guidSet[guid] = true
    end
  end

  for _, guids in pairs(zoneState.acvWave.guids) do
    for _, guid in ipairs(guids) do
      guidSet[guid] = true
    end
  end

  for _, slotsState in ipairs({ zoneState.parkingSlots, zoneState.rallySlots }) do
    for _, slotMap in pairs(slotsState) do
      for _, holder in ipairs(slotMap) do
        if holder then
          guidSet[holder] = true
        end
      end
    end
  end

  for guid in pairs(guidSet) do
    if not GameApi.ScenEdit_GetUnit(guid) then
      TrackedUnits.remove(zoneState, guid)
    end
  end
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
