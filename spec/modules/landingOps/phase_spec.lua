local constants = require("src.core.constants")
local Phase = require("src.modules.landingOps.phase")

local PHASES = constants.AMPHIBIOUS_PHASES

describe("Phase", function()
  describe("isAtOrAfter", function()
    it("is true for the target and later phases, false for earlier ones", function()
      assert.is_false(Phase.isAtOrAfter(PHASES.MINE_CLEARING, PHASES.BOAT_ASSAULT))
      assert.is_true(Phase.isAtOrAfter(PHASES.BOAT_ASSAULT, PHASES.BOAT_ASSAULT))
      assert.is_true(Phase.isAtOrAfter(PHASES.COMPLETED, PHASES.BOAT_ASSAULT))
    end)
  end)

  describe("isBetween", function()
    it("includes both ends and excludes phases outside the range", function()
      local first, last = PHASES.BOAT_ASSAULT, PHASES.ASSAULT_LANDING
      assert.is_false(Phase.isBetween(PHASES.MINE_CLEARING, first, last))
      assert.is_true(Phase.isBetween(PHASES.BOAT_ASSAULT, first, last))
      assert.is_true(Phase.isBetween(PHASES.OBSTACLE_CLEARING, first, last))
      assert.is_true(Phase.isBetween(PHASES.ASSAULT_LANDING, first, last))
      assert.is_false(Phase.isBetween(PHASES.WAITING_ADMIN_OFFLOADING, first, last))
    end)
  end)
end)
