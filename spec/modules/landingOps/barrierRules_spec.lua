-- The control panel keeps its own copy of two landing values Lua's breach and lane timing also use
local config = require("src.core.config")

describe("Control panel barrier rules", function()
  it("should use the same breach pass depth and minefield standoff as Lua", function()
    local file = assert(io.open("htmls-app/src/pages/control-panel/logic/barrierRules.ts", "r"))
    local source = file:read("*a")
    file:close()

    assert.are.same({
      passDepthM = config.red.amphibOps.breachPassDepthM,
      frontStandoffM = config.red.amphibOps.landMine.frontStandoffM,
    }, {
      passDepthM = tonumber(source:match("\n%s*passDepthM:%s*([%d.]+)")),
      frontStandoffM = tonumber(source:match("\n%s*frontStandoffM:%s*([%d.]+)")),
    })
  end)
end)
