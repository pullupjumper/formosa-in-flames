-- Read the project's log text (src/utils/logFormat.lua) back into rows and fields,
-- so a spec asserts what a log says, not how it is spaced or ordered.
local LogRows = {}

---Split key=value tokens; a value may be quoted and carry \" escapes
---@param text string
---@return table<string, string>
local function parseFields(text)
  local fields = {}
  local pos = 1
  while true do
    local keyStart, keyEnd, key = text:find("([%w_]+)=", pos)
    if not keyStart then break end
    local valueStart = keyEnd + 1
    local value
    if text:sub(valueStart, valueStart) == '"' then
      local i = valueStart + 1
      while i <= #text do
        local c = text:sub(i, i)
        if c == "\\" then
          i = i + 2
        elseif c == '"' then
          break
        else
          i = i + 1
        end
      end
      value = text:sub(valueStart + 1, i - 1):gsub('\\"', '"')
      pos = i + 1
    else
      local _, valueEnd = text:find("%S*", valueStart)
      value = text:sub(valueStart, valueEnd)
      pos = valueEnd + 1
    end
    fields[key] = value
  end
  return fields
end

---@class SpecLogRow
---@field tag string OK, WARN, FAIL ...
---@field fields table<string, string>
---@field depth integer 0 for a lone line, 1 for a report row, 2 for a detail row

---@class SpecLogReport
---@field header table<string, string> Fields of the header line: the scope, the rollup (total, ok, fail ...) and any totals added by emit
---@field rows SpecLogRow[]

---Parse one log message: a report section or a lone line
---@param message string
---@return SpecLogReport
function LogRows.parse(message)
  local report = { header = {}, rows = {} }
  for line in (message .. "\n"):gmatch("(.-)\n") do
    local indent, tag, rest = line:match("^(%s*)%[(%u+)%]%s*(.*)$")
    if tag then
      table.insert(report.rows, { tag = tag, fields = parseFields(rest), depth = math.floor(#indent / 2) })
    elseif line:find(" | ", 1, true) then
      local scope, action, rollup = line:match("^(.-): (.-) | (.*)$")
      report.header = parseFields((scope or "") .. " " .. (action or "") .. " " .. (rollup or ""))
    end
  end
  return report
end

---First row of a message whose fields include every given field
---@param message string
---@param where table<string, any> Field values to match, compared as text
---@return SpecLogRow|nil
function LogRows.find(message, where)
  for _, row in ipairs(LogRows.parse(message).rows) do
    local matches = true
    for key, value in pairs(where) do
      if row.fields[key] ~= tostring(value) then
        matches = false
        break
      end
    end
    if matches then
      return row
    end
  end
  return nil
end

---Header fields of a message: total, ok, fail, and totals passed to emit
---@param message string
---@return table<string, string>
function LogRows.header(message)
  return LogRows.parse(message).header
end

return LogRows
