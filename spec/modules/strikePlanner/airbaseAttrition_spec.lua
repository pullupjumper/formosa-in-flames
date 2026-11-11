---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- AirbaseAttrition Unit Tests
local AirbaseAttrition = require("src.modules.strikePlanner.airbaseAttrition")
local GameApi = require("src.utils.gameApi")
local constants = require("src.core.constants")
local StubTracker = require("spec.support.stubTracker")

describe("AirbaseAttrition", function()
  local trackStub = StubTracker.track

  after_each(function()
    StubTracker.revertAll()
  end)

  -- ============================================================================
  -- Shared mock data builders
  -- ============================================================================

  ---Build a side mock whose `unitsBy` returns the given aircraft GUID list.
  ---@param aircraftGuids string[]
  local function makeSideMock(aircraftGuids)
    local list = {}
    for _, guid in ipairs(aircraftGuids) do
      table.insert(list, { guid = guid })
    end
    return { unitsBy = function(_, _) return list end }
  end

  ---Stub GameApi.ScenEdit_GetUnit with a GUID -> unit map.
  ---@param map table<string, table|nil>
  local function stubGetUnit(map)
    trackStub(stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
      return map[guid]
    end))
  end

  -- ============================================================================
  -- calculate
  -- ============================================================================

  describe("calculate", function()
    -- Positive: multiple bases are aggregated into one summary.
    it("should aggregate attrition across multiple bases", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 3 }, { num = 1 } } } }
        },
        {
          name = "Base B",
          baseGUID = "BASE-B",
          embarkedUnits = { { dbid = 2001, loadouts = { { num = 2 } } } }
        }
      }

      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["BASE-B"] = { guid = "BASE-B" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A3"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["B1"] = { dbid = 2001, base = { guid = "BASE-B" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2", "A3", "B1" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A", "Base B" })

      assert.are.equal(2, #result.bases)
      assert.are.equal(6, result.expectedTotal)
      assert.are.equal(4, result.currentTotal)
      assert.are.equal(2, result.lossTotal)
      assert.are.equal((2 / 6) * 100, result.attritionPct)
      assert.are.equal(0, #result.missingBases)
      assert.is_false(result.bases[1].isDestroyed)
      assert.is_false(result.bases[2].isDestroyed)
    end)

    -- Negative: missing base names are reported without aborting the summary.
    it("should collect missing bases and still return summary", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 2 } } } }
        }
      }

      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A", "Base Z" })

      assert.are.equal(1, #result.bases)
      assert.are.equal(1, #result.missingBases)
      assert.are.equal("Base Z", result.missingBases[1])
      assert.are.equal(2, result.expectedTotal)
      assert.are.equal(1, result.currentTotal)
      assert.are.equal(1, result.lossTotal)
    end)

    -- Positive: airborne aircraft still count when their home base is alive.
    it("should count airborne aircraft as still combat-capable", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 4 } } } }
        }
      }

      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A3"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A4"] = { dbid = 1001, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2", "A3", "A4" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(4, result.expectedTotal)
      assert.are.equal(4, result.currentTotal)
      assert.are.equal(0, result.lossTotal)
      assert.are.equal(0, result.attritionPct)
      assert.is_false(result.bases[1].isDestroyed)
    end)

    -- Negative: a destroyed airbase zeroes the whole wing.
    it("should treat destroyed airbase as total wing loss", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 4 } } } }
        }
      }

      stubGetUnit({
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A3"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A4"] = { dbid = 1001, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2", "A3", "A4" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(1, #result.bases)
      assert.is_true(result.bases[1].isDestroyed)
      assert.are.equal(4, result.expectedTotal)
      assert.are.equal(0, result.currentTotal)
      assert.are.equal(4, result.lossTotal)
      assert.are.equal(100, result.attritionPct)
    end)

    -- Boundary: aircraft are attributed by current base.guid.
    it("should attribute aircraft to current base.guid", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 2 } } } }
        },
        {
          name = "Base B",
          baseGUID = "BASE-B",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 2 } } } }
        }
      }

      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["BASE-B"] = { guid = "BASE-B" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 1001, base = { guid = "BASE-B" } },
        ["B1"] = { dbid = 1001, base = { guid = "BASE-B" } },
        ["B2"] = { dbid = 1001, base = { guid = "BASE-B" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2", "B1", "B2" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A", "Base B" })

      assert.are.equal(1, result.bases[1].currentTotal)
      assert.are.equal(1, result.bases[1].lossTotal)
      assert.are.equal(3, result.bases[2].currentTotal)
      assert.are.equal(0, result.bases[2].lossTotal)
    end)

    -- Boundary: unplanned aircraft DBIDs are ignored.
    it("should ignore aircraft of unrelated DBID", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 2 } } } }
        }
      }

      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 9999, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(2, result.expectedTotal)
      assert.are.equal(1, result.currentTotal)
      assert.are.equal(1, result.lossTotal)
    end)

    it("should query aircraft from the red side by default and the given side when passed", function()
      local sideStub = trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({})))
      stubGetUnit({ ["BASE-A"] = { guid = "BASE-A" } })
      local deployments = { { name = "Base A", baseGUID = "BASE-A", embarkedUnits = {} } }

      AirbaseAttrition.calculate(deployments, { "Base A" })
      AirbaseAttrition.calculate(deployments, { "Base A" }, "Taiwan")

      assert.are.same({ side = constants.SIDES.RED }, sideStub.calls[1].vals[1])
      assert.are.same({ side = "Taiwan" }, sideStub.calls[2].vals[1])
    end)

    it("should report per-dbid expected, current and loss sorted by dbid", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = {
            { dbid = 2001, loadouts = { { num = 2 } } },
            { dbid = 1001, loadouts = { { num = 3 } } },
            { dbid = 2001, loadouts = { { num = 1 } } }
          }
        }
      }
      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["B1"] = { dbid = 2001, base = { guid = "BASE-A" } },
        ["B2"] = { dbid = 2001, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "B1", "B2" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.same({
        { dbid = 1001, expected = 3, current = 1, loss = 2 },
        { dbid = 2001, expected = 3, current = 2, loss = 1 }
      }, result.bases[1].details)
      assert.are.equal(6, result.bases[1].expectedTotal)
    end)

    it("should not report a negative loss when more aircraft than planned are present", function()
      local deployments = {
        { name = "Base A", baseGUID = "BASE-A", embarkedUnits = { { dbid = 1001, loadouts = { { num = 1 } } } } }
      }
      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 1001, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(0, result.bases[1].lossTotal)
      assert.are.equal(0, result.bases[1].details[1].loss)
      assert.are.equal(0, result.lossTotal)
      assert.are.equal(0, result.attritionPct)
    end)

    it("should report zero attrition for a base that expects no aircraft", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 0 } } }, { loadouts = { { num = 5 } } } }
        }
      }
      stubGetUnit({ ["BASE-A"] = { guid = "BASE-A" } })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({})))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(0, result.bases[1].expectedTotal)
      assert.are.equal(0, #result.bases[1].details)
      assert.are.equal(0, result.bases[1].attritionPct)
      assert.are.equal(0, result.attritionPct)
    end)

    it("should report each base's own attrition percentage", function()
      local deployments = {
        { name = "Base A", baseGUID = "BASE-A", embarkedUnits = { { dbid = 1001, loadouts = { { num = 4 } } } } }
      }
      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(75, result.bases[1].attritionPct)
      assert.are.equal(75, result.attritionPct)
    end)

    it("should skip aircraft that have no home base or cannot be resolved", function()
      local deployments = {
        { name = "Base A", baseGUID = "BASE-A", embarkedUnits = { { dbid = 1001, loadouts = { { num = 3 } } } } }
      }
      stubGetUnit({
        ["BASE-A"] = { guid = "BASE-A" },
        ["A1"] = { dbid = 1001, base = { guid = "BASE-A" } },
        ["A2"] = { dbid = 1001 },
        ["A3"] = { dbid = 1001, base = {} }
      })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({ "A1", "A2", "A3", "GONE" })))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(1, result.currentTotal)
    end)

    it("should keep the query order and skip descriptors that have no baseGUID", function()
      local deployments = {
        { name = "Base A", baseGUID = "BASE-A", embarkedUnits = {} },
        { name = "Base B", embarkedUnits = {} },
        { name = "Base C", baseGUID = "BASE-C", embarkedUnits = {} }
      }
      stubGetUnit({ ["BASE-A"] = { guid = "BASE-A" }, ["BASE-C"] = { guid = "BASE-C" } })
      trackStub(stub(GameApi, "VP_GetSide").returns(nil))

      local result = AirbaseAttrition.calculate(deployments, { "Base C", "Base B", "Base A" })

      assert.are.equal("Base C", result.bases[1].baseName)
      assert.are.equal("Base A", result.bases[2].baseName)
      assert.are.same({ "Base B" }, result.missingBases)
      assert.are.same({ "Base C", "Base B", "Base A" }, result.queriedBaseNames)
    end)

    it("should report full attrition when the only planned aircraft is lost", function()
      local deployments = {
        { name = "Base A", baseGUID = "BASE-A", embarkedUnits = { { dbid = 1001, loadouts = { { num = 1 } } } } }
      }
      stubGetUnit({ ["BASE-A"] = { guid = "BASE-A" } })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({})))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(100, result.bases[1].attritionPct)
      assert.are.equal(100, result.attritionPct)
      assert.are.same({ { dbid = 1001, expected = 1, current = 0, loss = 1 } }, result.bases[1].details)
    end)

    it("should treat a loadout without a count as zero aircraft", function()
      local deployments = {
        {
          name = "Base A",
          baseGUID = "BASE-A",
          embarkedUnits = { { dbid = 1001, loadouts = { { num = 2 }, {} } } }
        }
      }
      stubGetUnit({ ["BASE-A"] = { guid = "BASE-A" } })
      trackStub(stub(GameApi, "VP_GetSide").returns(makeSideMock({})))

      local result = AirbaseAttrition.calculate(deployments, { "Base A" })

      assert.are.equal(2, result.expectedTotal)
    end)
  end)
end)
