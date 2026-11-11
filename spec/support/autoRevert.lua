local luassert = require("luassert")

-- Call once at the top of a describe block: every stub/spy made in a test is reverted after it.
-- Pass busted's own before_each/after_each (they are not visible inside this module).
-- Returns a function that reverts them mid-test, for tests that re-stub the same method.
---@param beforeEach fun(fn: fun())
---@param afterEach fun(fn: fun())
---@return fun()
return function(beforeEach, afterEach)
  ---@type table
  local snapshot

  beforeEach(function()
    snapshot = luassert:snapshot()
  end)

  afterEach(function()
    snapshot:revert()
  end)

  return function()
    snapshot:revert()
    snapshot = luassert:snapshot()
  end
end
