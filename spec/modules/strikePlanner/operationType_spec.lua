-- OperationType Unit Tests
local OperationType = require("src.modules.strikePlanner.operationType")
---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field

describe("OperationType", function()
  ---Create the minimal plannerState shape both plan tables live in
  ---@return table
  local function makePlannerState()
    return {
      air = { airTaskingOrder = { AIR_WAVE = {} } },
      ground = { fireSupportPlan = { GND_MATRIX = {} } }
    }
  end

  it("should describe air operations", function()
    local descriptor = OperationType.resolve("air")
    local plannerState = makePlannerState()
    local config = { red = { air = { strikeInterval = 900 } } }

    assert.is_table(descriptor)
    assert.are.equal("packageTemplates", descriptor.templateSource)
    assert.are.equal("packages", descriptor.templateField)
    assert.are.equal(plannerState.air.airTaskingOrder, descriptor.resolvePlan(plannerState))
    assert.are.equal(900, descriptor.resolveDefaultInterval(config))
  end)

  it("should describe ground operations", function()
    local descriptor = OperationType.resolve("ground")
    local plannerState = makePlannerState()
    local config = { red = { air = { strikeInterval = 900 } } }

    assert.is_table(descriptor)
    assert.are.equal("fireSupportTaskTemplates", descriptor.templateSource)
    assert.are.equal("fireSupportTasks", descriptor.templateField)
    assert.are.equal(plannerState.ground.fireSupportPlan, descriptor.resolvePlan(plannerState))
    -- Ground dynamic FSP is TOT-oriented, so the interval is always zero
    assert.are.equal(0, descriptor.resolveDefaultInterval(config))
  end)

  it("should find only air and ground", function()
    assert.are.equal(OperationType.resolve("air"), OperationType.find("air"))
    assert.are.equal(OperationType.resolve("ground"), OperationType.find("ground"))
    assert.is_nil(OperationType.find("naval"))
    assert.is_nil(OperationType.find(nil))
  end)

  it("should error when resolving an unknown operation type", function()
    assert.has_error(function() OperationType.resolve("naval") end)
  end)
end)
