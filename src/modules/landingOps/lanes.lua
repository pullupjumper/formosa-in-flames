local constants = require("src.core.constants")

local Lanes = {}

---@param zoneState SBJ__ZoneState
---@return SBJ__LanePlanState
function Lanes.getPlan(zoneState)
  return zoneState.lanes --[[@as SBJ__LanePlanState]]
end

---@param lanes SBJ__LanePlanState
---@param fn fun(beachLane: SBJ__BeachLaneEntry, waterLane: SBJ__WaterLaneEntry)
function Lanes.forEachBeachLane(lanes, fn)
  for _, waterLane in ipairs(lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      fn(beachLane, waterLane)
    end
  end
end

---@param lanes SBJ__LanePlanState
---@param predicate fun(beachLane: SBJ__BeachLaneEntry): boolean
---@return boolean # True if some beach lane matches
function Lanes.hasBeachLane(lanes, predicate)
  for _, waterLane in ipairs(lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if predicate(beachLane) then
        return true
      end
    end
  end

  return false
end

---@param lanes SBJ__LanePlanState
---@param beachLaneId string
---@return SBJ__WaterLaneEntry waterLane
---@return SBJ__BeachLaneEntry beachLane
function Lanes.getBeachLane(lanes, beachLaneId)
  for _, waterLane in ipairs(lanes.waterLanes) do
    for _, beachLane in ipairs(waterLane.beachLanes) do
      if beachLane.id == beachLaneId then
        return waterLane, beachLane
      end
    end
  end

  local foundWaterLane, foundBeachLane
  ---@cast foundWaterLane SBJ__WaterLaneEntry
  ---@cast foundBeachLane SBJ__BeachLaneEntry

  return foundWaterLane, foundBeachLane
end

---@param beachLane SBJ__BeachLaneEntry
---@return boolean # True if the beach lane got through its obstacles and is not sealed
function Lanes.isPastObstacles(beachLane)
  return beachLane.phase == constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED
      or beachLane.phase == constants.BEACH_LANE_PHASES.OPEN
end

---Every write to the parking and rally slot tables (SBJ__LaneSlotsState) goes through here. Each lane's table stays
---a dense array with false in free slots: a sparse table saves as a JSON object, and its integer keys load back as strings
---@param slotsState SBJ__LaneSlotsState
---@param laneId string
---@param slot integer
---@param guid string
function Lanes.setSlotHolder(slotsState, laneId, slot, guid)
  local slotMap = slotsState[laneId] or {}

  for i = #slotMap + 1, slot - 1 do
    slotMap[i] = false
  end

  slotMap[slot] = guid
  slotsState[laneId] = slotMap
end

---@param slotsState SBJ__LaneSlotsState
---@param guid string
---@return boolean # True if the GUID held a slot
function Lanes.removeSlotHolder(slotsState, guid)
  local isRemoved = false

  for _, slotMap in pairs(slotsState) do
    for slot, holder in ipairs(slotMap) do
      if holder == guid then
        slotMap[slot] = false
        isRemoved = true
      end
    end
  end

  return isRemoved
end

return Lanes
