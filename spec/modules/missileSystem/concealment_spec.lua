---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
local stub = require("luassert.stub")
local StubTracker = require("spec.support.stubTracker")
local Concealment = require("src.modules.missileSystem.concealment")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")

describe("MissileSystem Concealment", function()
  local trackStub = StubTracker.stub

  local function makeHideUnitState()
    return {
      name = "TEL Alpha",
      operationalArea = {
        name = "OPAREA-1",
        mask = { area = { "MASK-001", "MASK-002", "MASK-003", "MASK-004" } }
      }
    }
  end

  local function makeMockSide(filteredUnits)
    return {
      unitsInArea = function()
        return filteredUnits
      end
    }
  end

  before_each(function()
    trackStub(Logger, "log")
    trackStub(Logger, "error")
  end)

  after_each(function()
    StubTracker.revertAll()
  end)

  describe("hideUnit", function()
    it("should return false when no buildings found in mask area", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide(nil))

      local success, errorFields = Concealment.hideUnit(unitState, unit)

      assert.is_false(success)
      assert.are.equal("no_buildings_in_mask", errorFields.reason)
    end)

    it("should return false when no buildings can be retrieved", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)

      local success, errorFields = Concealment.hideUnit(unitState, unit)
      assert.is_false(success)
      assert.are.equal("no_available_building", errorFields.reason)
    end)

    it("should return false when all buildings are occupied", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }
      local mockBuilding = {
        guid = "B1",
        cargo = { { cargo = { { guid = "OTHER" } } } }
      }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").returns(mockBuilding)

      local success, errorFields = Concealment.hideUnit(unitState, unit)
      assert.is_false(success)
      assert.are.equal("no_available_building", errorFields.reason)
    end)

    it("should load the unit into the building and return true", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }
      local mockBuilding = { guid = "B1", name = "Building 1" }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(idOrName)
        if idOrName == "B1" then return mockBuilding end
        if idOrName == unitState.name or idOrName == unit.guid then return unit end
        return nil
      end)
      trackStub(math, "random").returns(1)
      local cargoStub = trackStub(GameApi, "ScenEdit_UpdateUnitCargo")

      local success, errorMsg = Concealment.hideUnit(unitState, unit, 1234)

      assert.is_true(success)
      assert.is_nil(errorMsg)
      assert.stub(cargoStub).was.called(1)
      assert.are.equal("B1", cargoStub.calls[1].vals[1].guid)
      assert.are.equal("add_cargo", cargoStub.calls[1].vals[1].mode)
    end)

    it("should select a random building from the list", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }
      local buildingsByGuid = {
        B1 = { guid = "B1" }, B2 = { guid = "B2" }, B3 = { guid = "B3" },
      }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({
        { guid = "B1" }, { guid = "B2" }, { guid = "B3" }
      }))
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(idOrName)
        if buildingsByGuid[idOrName] then return buildingsByGuid[idOrName] end
        if idOrName == unitState.name or idOrName == unit.guid then return unit end
        return nil
      end)
      trackStub(math, "random").returns(2)
      local cargoStub = trackStub(GameApi, "ScenEdit_UpdateUnitCargo")

      Concealment.hideUnit(unitState, unit)

      assert.stub(cargoStub).was.called(1)
      assert.are.equal("B2", cargoStub.calls[1].vals[1].guid)
    end)
  end)

  describe("moveFromHideArea", function()
    it("should return false when no buildings found in mask area", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide(nil))

      local success, errorFields = Concealment.moveFromHideArea(unitState, unit)

      assert.is_false(success)
      assert.are.equal("no_buildings_in_mask", errorFields.reason)
    end)

    it("should unload cargo when unit is found in building", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }
      local mockBuilding = {
        guid = "B1",
        cargo = { { cargo = { { guid = "U1" } } } }
      }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").returns(mockBuilding)
      local stubUnload = trackStub(GameApi, "ScenEdit_UnloadCargo")

      local success = Concealment.moveFromHideArea(unitState, unit)

      assert.is_true(success)
      assert.stub(stubUnload).was.called(1)
      assert.are.equal("B1", stubUnload.calls[1].vals[1])
    end)

    it("should not unload when unit is not in building cargo", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }
      local mockBuilding = {
        guid = "B1",
        cargo = { { cargo = { { guid = "OTHER" } } } }
      }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").returns(mockBuilding)
      local stubUnload = trackStub(GameApi, "ScenEdit_UnloadCargo")

      local success = Concealment.moveFromHideArea(unitState, unit)

      assert.is_true(success)
      assert.stub(stubUnload).was_not.called()
    end)

    it("should unload all group units from buildings", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "G1", side = "China", group = { unitlist = { "U1", "U2" } } }

      local mockBuilding1 = {
        guid = "B1",
        cargo = { { cargo = { { guid = "U1" } } } }
      }
      local mockBuilding2 = {
        guid = "B2",
        cargo = { { cargo = { { guid = "U2" } } } }
      }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" }, { guid = "B2" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "B1" then return mockBuilding1 end
        if guid == "B2" then return mockBuilding2 end
        return nil
      end)
      local stubUnload = trackStub(GameApi, "ScenEdit_UnloadCargo")

      local success = Concealment.moveFromHideArea(unitState, unit)

      assert.is_true(success)
      assert.stub(stubUnload).was.called(2)
      assert.are.equal("B1", stubUnload.calls[1].vals[1])
      assert.are.equal("B2", stubUnload.calls[2].vals[1])
    end)

    it("should skip buildings that cannot be retrieved", function()
      local unitState = makeHideUnitState()
      local unit = { guid = "U1", side = "China" }

      trackStub(GameApi, "VP_GetSide").returns(makeMockSide({ { guid = "B1" }, { guid = "B2" } }))
      trackStub(GameApi, "ScenEdit_GetUnit").returns(nil)
      local stubUnload = trackStub(GameApi, "ScenEdit_UnloadCargo")

      local success = Concealment.moveFromHideArea(unitState, unit)

      assert.is_true(success)
      assert.stub(stubUnload).was_not.called()
    end)
  end)
end)
