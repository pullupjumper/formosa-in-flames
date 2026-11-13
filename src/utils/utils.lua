local Utils = {}

---Generate a random string of uppercase letters
---@param numLetters number
---@return string # A string containing random uppercase letters
function Utils.buildRandomText(numLetters)
  local totTxt = ""
  for i = 1, numLetters do
    totTxt = totTxt .. string.char(math.random(65, 90))
  end
  return totTxt
end

---Coerce a value (e.g. a CMO coordinate) to a number
---@param value number|string|nil
---@return number # The parsed number, or 0 when it cannot be parsed
function Utils.toNumber(value)
  return tonumber(value) or 0
end

---Get the count of items in a list
---@param list table
---@return number # The number of items in the list
function Utils.getCount(list)
  if list == nil then return 0 end
  local count = 0

  for k, v in pairs(list) do
    count = count + 1
  end

  return count
end

---Insert a items of items into another items
---@param items table
---@param newItems table
---@return table # The updated items with items inserted
function Utils.addAll(items, newItems)
  local count = Utils.getCount(newItems)

  for i = 1, count, 1 do
    table.insert(items, newItems[i])
  end

  return items
end

---Find the items whose timestamps sit on either side of now
---Ties keep the first item in list order.
---@generic T
---@param items T[]
---@param now number
---@param getTimestamp fun(item: T): number|nil Nil skips the item
---@return T|nil latestPast Item with the latest timestamp at or before now
---@return T|nil earliestFuture Item with the earliest timestamp after now
function Utils.bracketByTime(items, now, getTimestamp)
  local latestPast, latestPastTimestamp = nil, -1
  local earliestFuture, earliestFutureTimestamp = nil, math.huge

  for _, item in ipairs(items) do
    local timestamp = getTimestamp(item)
    if timestamp then
      if timestamp <= now and timestamp > latestPastTimestamp then
        latestPast, latestPastTimestamp = item, timestamp
      elseif timestamp > now and timestamp < earliestFutureTimestamp then
        earliestFuture, earliestFutureTimestamp = item, timestamp
      end
    end
  end

  return latestPast, earliestFuture
end

---Parse a datetime string in the format "YYYY-MM-DD HH:MM:SS" to a UTC timestamp
---@param datetimeStr string The datetime string in the format "YYYY-MM-DD HH:MM:SS"
---@return number # The UTC timestamp corresponding to the datetime string
function Utils.parseDatetimeToTimestamp(datetimeStr)
  local pattern = "(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)"
  local year, month, day, hour, min, sec = datetimeStr:match(pattern)

  if not (year and month and day and hour and min and sec) then
    error("Invalid datetime format: " .. tostring(datetimeStr))
  end

  -- First convert to UTC table
  local utcTable = {
    year = tonumber(year),
    month = tonumber(month),
    day = tonumber(day),
    hour = tonumber(hour),
    min = tonumber(min),
    sec = tonumber(sec),
    isdst = false,
  }

  -- The string is UTC, but os.time() reads utcTable as local time, so the result
  -- falls short by exactly the local UTC offset -- add it back.
  -- This must stay a "+": subtracting under-shoots by twice the offset, which a
  -- hardcoded +16h once masked on UTC+8 machines and nowhere else.
  local localTimestamp = os.time(utcTable)
  local date = os.date("!*t")
  ---@cast date osdate
  local tzOffset = os.difftime(os.time(), os.time(date))
  return localTimestamp + tzOffset
end

---Safely call a function with error handling
---Example usage: local result, err = Utils.tryCall("MyFunction", MyFunction, arg1, arg2)
---@param funcName string
---@param func function
---@param ... any The arguments to pass to the function
---@return any|nil result The result of the function call, or nil if an error occurred
---@return string|nil err An error message if an error occurred, or nil if the call was successful
function Utils.tryCall(funcName, func, ...)
  local args = { ... }

  local function errorHandler(err)
    return string.format(
      "[ERROR in %s] %s\n%s",
      funcName,
      tostring(err),
      debug.traceback("", 2)
    )
  end

  local ok, result = xpcall(function() return func(table.unpack(args)) end, errorHandler)

  if not ok then
    -- print(result)  -- result is complete error + line number stack
    return nil, result
  end

  return result
end

---Calculate arctangent of y/x with proper quadrant handling
---Implements atan2 function for Lua (handles all quadrants correctly)
---@param y number
---@param x number
---@return number # Angle in radians (-π to π)
function Utils.atan2(y, x)
  if x > 0 then
    return math.atan(y / x)
  elseif x < 0 then
    if y >= 0 then
      return math.atan(y / x) + math.pi
    else
      return math.atan(y / x) - math.pi
    end
  elseif x == 0 then
    if y > 0 then
      return math.pi / 2
    elseif y < 0 then
      return -math.pi / 2
    else
      return 0 -- undefined (0,0), default to 0
    end
  end

  return 0
end

---Calculate the spherical center point from a set of latitude/longitude coordinates
---Uses Cartesian coordinate transformation to find the geometric center on a sphere
---@param coords table<number, {latitude: number, longitude: number}> Array of coordinate points (minimum 4 points required)
---@return {latitude: number, longitude: number}|nil # Center point coordinates, or nil if input is invalid
function Utils.calculateSphericalCenter(coords)
  if not coords or #coords < 4 then
    return nil
  end

  local xSum = 0
  local ySum = 0
  local zSum = 0

  -- Convert latitude/longitude to Cartesian coordinates and calculate sum
  for _, point in ipairs(coords) do
    if not point.latitude or not point.longitude then
      return nil
    end

    -- Convert angles to radians
    local latRad = math.rad(point.latitude)
    local lonRad = math.rad(point.longitude)

    -- Convert to Cartesian coordinates
    local x = math.cos(latRad) * math.cos(lonRad)
    local y = math.cos(latRad) * math.sin(lonRad)
    local z = math.sin(latRad)

    xSum = xSum + x
    ySum = ySum + y
    zSum = zSum + z
  end

  local count = #coords
  local xAvg = xSum / count
  local yAvg = ySum / count
  local zAvg = zSum / count

  -- Convert average Cartesian coordinates back to latitude/longitude
  local hyp = math.sqrt(xAvg * xAvg + yAvg * yAvg)
  local centerLat = math.deg(Utils.atan2(zAvg, hyp))
  local centerLon = math.deg(Utils.atan2(yAvg, xAvg))

  return {
    latitude = centerLat,
    longitude = centerLon
  }
end

---Deep copy a table recursively
---@generic T
---@param original T
---@return T # A deep copy of the original table
function Utils.deepCopy(original)
  if type(original) ~= "table" then
    return original
  end

  local copy = {}
  for key, value in pairs(original) do
    copy[Utils.deepCopy(key)] = Utils.deepCopy(value)
  end

  return copy
end

---Check if point is within polygon using ray casting algorithm
---@param point CMO__Location
---@param polygon CMO__Location[]
---@return boolean # Whether point is inside polygon
function Utils.isPointInPolygon(point, polygon)
  local minPolygonPoints = 3

  if not point or not polygon or #polygon < minPolygonPoints then
    return false
  end

  local crossings = 0
  local n = #polygon

  for i = 1, n do
    local p1 = polygon[i]
    local p2 = polygon[i % n + 1]

    if (p1.latitude > point.latitude) ~= (p2.latitude > point.latitude) then
      local intersectLon = (p2.longitude - p1.longitude) * (point.latitude - p1.latitude) /
          (p2.latitude - p1.latitude) + p1.longitude
      if point.longitude < intersectLon then
        crossings = crossings + 1
      end
    end
  end

  return (crossings % 2 == 1)
end

return Utils
