---@diagnostic disable: need-check-nil
local GameUtils = require("src.utils.gameUtils")
local GameApi = require("src.utils.gameApi")
local autoRevert = require("spec.support.autoRevert")

describe("GameUtils.tryAddUnit", function()
  autoRevert(before_each, after_each)

  local params = {
    side = "Taiwan",
    name = "Jammer A",
    pos = { latitude = 25.0, longitude = 121.0 },
    randomRadiusNm = 0,
    unitDBID = 42,
  }

  it("should add the unit exactly at pos on the given side when randomRadiusNm is 0", function()
    local circleStub = stub(GameApi, "World_GetCircleFromPoint")
    local addUnitStub = stub(GameApi, "ScenEdit_AddUnit").returns({ guid = "U1" })

    local unit, point = GameUtils.tryAddUnit(params)

    assert.are.equal("U1", unit.guid)
    assert.are.same(params.pos, point)
    assert.stub(circleStub).was_not.called()
    local added = addUnitStub.calls[1].vals[1]
    assert.are.equal("Taiwan", added.side)
    assert.are.equal(25.0, added.latitude)
    assert.are.equal(121.0, added.longitude)
  end)

  it("should place the unit on a point of the random circle when randomRadiusNm is positive", function()
    local circlePoint = { latitude = 25.1, longitude = 121.1 }
    stub(GameApi, "World_GetCircleFromPoint").returns({ circlePoint })
    stub(GameApi, "ScenEdit_AddUnit").returns({ guid = "U1" })

    local _, point = GameUtils.tryAddUnit({
      side = "China", name = "Jammer A", pos = params.pos, randomRadiusNm = 20, unitDBID = 42,
    })

    assert.are.same(circlePoint, point)
  end)
end)
