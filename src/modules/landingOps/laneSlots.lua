---Own every write to the parking and rally slot tables (SBJ__LaneSlotsState). Each lane's table stays a dense array
---with false in free slots: a sparse table saves as a JSON object, and its integer keys load back as strings
local LaneSlots = {}

---@param slotsState SBJ__LaneSlotsState
---@param laneId string
---@param slot integer
---@param guid string
function LaneSlots.setHolder(slotsState, laneId, slot, guid)
  local slotMap = slotsState[laneId] or {}
  for i = #slotMap + 1, slot - 1 do
    slotMap[i] = false
  end

  slotMap[slot] = guid
  slotsState[laneId] = slotMap
end

---Free every slot that a GUID holds
---@param slotsState SBJ__LaneSlotsState
---@param guid string
---@return boolean # True if the GUID held a slot
function LaneSlots.removeHolder(slotsState, guid)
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

return LaneSlots
