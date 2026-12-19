-- Load the bundled slim/main.lua under Lua 5.4 with every CMO API (Foo_Bar) stubbed to nil.
-- Catches syntax errors, bad bundle order, and load-time globals that are nil.
-- Usage: lua5.4 smoke.lua slim/main.lua
local calls = {}
local function stub(name)
  return function() calls[name] = (calls[name] or 0) + 1 end
end
local env = setmetatable({}, {
  __index = function(_, k)
    if _G[k] ~= nil then return _G[k] end
    if type(k) == "string" and k:match("^[A-Z][A-Za-z]*_") then return stub(k) end
  end,
})
local f, err = loadfile(arg[1], "t", env)
if not f then print("LOAD_FAIL", err) os.exit(1) end
local ok, e = xpcall(f, debug.traceback)
if not ok then print("RUN_FAIL", e) os.exit(2) end
print("SMOKE_OK")
