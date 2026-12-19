---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps Lanes Unit Tests
local Lanes = require("src.modules.landingOps.lanes")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("Lanes", function()
  local function buildLanes()
    return {
      origin = { latitude = 25, longitude = 121 },
      bearing = 90,
      waterLanes = {
        {
          id = "W1",
          beachLanes = {
            { id = "W1-B1" },
            { id = "W1-B2" },
          },
        },
        {
          id = "W2",
          beachLanes = {
            { id = "W2-B1" },
          },
        },
      },
    }
  end

  describe("getPlan", function()
    it("should return the zone's lane plan when initialized", function()
      local lanes = buildLanes()
      local zoneState = ZoneStateFixture({ lanes = lanes })

      assert.are.equal(lanes, Lanes.getPlan(zoneState))
    end)
  end)

  describe("getBeachLane", function()
    it("should return the matching water lane and beach lane", function()
      local lanes = buildLanes()

      local waterLane, beachLane = Lanes.getBeachLane(lanes, "W2-B1")

      assert.are.equal("W2", waterLane.id)
      assert.are.equal("W2-B1", beachLane.id)
    end)

    it("should return nil when the beach lane id does not exist", function()
      local lanes = buildLanes()

      local waterLane, beachLane = Lanes.getBeachLane(lanes, "W9-B9")

      assert.is_nil(waterLane)
      assert.is_nil(beachLane)
    end)
  end)
end)
