---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps DirectFirePrep Unit Tests
local DirectFirePrep = require("src.modules.landingOps.directFirePrep")
local GameApi = require("src.utils.gameApi")
local AttackManager = require("src.modules.attackManager")
local StrikePlanner = require("src.modules.strikePlanner.init")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("DirectFirePrep", function()
  autoRevert(before_each, after_each)

  local STATION = { latitude = 25.1, longitude = 121.1 }

  ---Create a mock contact with sensible defaults
  ---@param overrides? table
  ---@return table
  local function buildContact(overrides)
    local contact = {
      guid = "CONTACT-001",
      typed = constants.CONTACT_TYPES.FACILITY_MOBILE,
      inArea = function() return true end,
    }
    for k, v in pairs(overrides or {}) do contact[k] = v end
    return contact
  end

  ---@return table
  local function buildAmphibOps()
    return { fireSupport = { airlandingShotQty = 440, sagStationNm = 2 } }
  end

  ---Zone A with SAG Alpha, whose staging route ends at STATION
  ---@return table
  local function buildZone()
    return {
      name = "A",
      sags = {
        {
          groupName = "SAG Alpha",
          area = { "RP-SAG-1", "RP-SAG-2" },
          to = { amphibiousVehicleStagingArea = { { latitude = 25.0, longitude = 121.0 }, STATION } },
        },
      },
    }
  end

  ---Stub the SAG Alpha group: ships by GUID, with their range to STATION in nm
  ---@param ships { guid: string, dbid: number, rangeNm: number }[]
  local function stubSag(ships)
    local units = { ["SAG Alpha"] = { group = { unitlist = {} } } }
    local ranges = {}
    for _, ship in ipairs(ships) do
      table.insert(units["SAG Alpha"].group.unitlist, ship.guid)
      units[ship.guid] = { guid = ship.guid, name = ship.guid, dbid = ship.dbid }
      ranges[ship.guid] = ship.rangeNm
    end
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(id) return units[id] end)
    stub(GameApi, "Tool_Range").invokes(function(guid, point)
      assert.are.same(STATION, point)
      return ranges[guid]
    end)
    return units
  end

  ---@param phase string
  ---@return table
  local function buildZoneState(phase)
    return { phase = phase }
  end

  describe("attackAirlandingZone", function()
    it("fires the SAG's on-station Type 052Ds at the mobile facilities in its area", function()
      local units = stubSag({
        { guid = "D-ON", dbid = constants.PLATFORMS.TYPE_052D, rangeNm = 1.5 },
        { guid = "D-FAR", dbid = constants.PLATFORMS.TYPE_052D, rangeNm = 5 },
        { guid = "F-ON", dbid = constants.PLATFORMS.TYPE_054A, rangeNm = 1 },
      })
      local contacts = {
        buildContact({ guid = "C-1" }),
        buildContact({ guid = "C-2" }),
        buildContact({ guid = "C-3", typed = constants.CONTACT_TYPES.AIR }),
        buildContact({ guid = "C-4", inArea = function() return false end }),
      }
      local stubSetDoctrine = stub(GameApi, "ScenEdit_SetDoctrine")
      local stubAttackContacts = stub(AttackManager, "attackContacts")

      local firedCount = DirectFirePrep.attackAirlandingZone(
        buildAmphibOps(), buildZone(), buildZoneState(constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT), contacts
      )

      assert.are.equal(1, firedCount)
      assert.stub(stubSetDoctrine).was.called_with(
        { side = constants.SIDES.RED, unitname = "SAG Alpha" },
        { weapon_control_status_land = constants.WCS.TIGHT }
      )
      assert.stub(stubAttackContacts).was.called_with({
        contacts = { "C-1", "C-2" },
        qty = 220,
        attackingUnits = { units["D-ON"] },
        weaponDBID = constants.WEAPONS.HPJ_38,
      })
    end)

    it("holds fire while no Type 052D has reached the fire station", function()
      stubSag({ { guid = "D-FAR", dbid = constants.PLATFORMS.TYPE_052D, rangeNm = 5 } })
      local stubAttackContacts = stub(AttackManager, "attackContacts")

      local firedCount = DirectFirePrep.attackAirlandingZone(
        buildAmphibOps(), buildZone(), buildZoneState(constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT), { buildContact() }
      )

      assert.are.equal(0, firedCount)
      assert.stub(stubAttackContacts).was_not.called()
    end)

    it("holds fire when no mobile facility is in the SAG area", function()
      stubSag({ { guid = "D-ON", dbid = constants.PLATFORMS.TYPE_052D, rangeNm = 1 } })
      local stubSetDoctrine = stub(GameApi, "ScenEdit_SetDoctrine")
      local contacts = { buildContact({ inArea = function() return false end }) }

      local firedCount = DirectFirePrep.attackAirlandingZone(
        buildAmphibOps(), buildZone(), buildZoneState(constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT), contacts
      )

      assert.are.equal(0, firedCount)
      assert.stub(stubSetDoctrine).was_not.called()
    end)

    for _, phase in ipairs({ "MOVING", "WAITING_ARRIVAL", "WAITING_ASSAULT", "MINE_CLEARING", "WAITING_ADMIN_OFFLOADING" }) do
      it("holds fire in " .. phase, function()
        stubSag({ { guid = "D-ON", dbid = constants.PLATFORMS.TYPE_052D, rangeNm = 1 } })
        local stubAttackContacts = stub(AttackManager, "attackContacts")

        local firedCount = DirectFirePrep.attackAirlandingZone(
          buildAmphibOps(), buildZone(), buildZoneState(constants.AMPHIBIOUS_PHASES[phase]), { buildContact() }
        )

        assert.are.equal(0, firedCount)
        assert.stub(stubAttackContacts).was_not.called()
      end)
    end

    for _, phase in ipairs({ "BOAT_ASSAULT", "OBSTACLE_CLEARING", "ASSAULT_LANDING" }) do
      it("fires in " .. phase, function()
        stubSag({ { guid = "D-ON", dbid = constants.PLATFORMS.TYPE_052D, rangeNm = 1 } })
        stub(GameApi, "ScenEdit_SetDoctrine")
        local stubAttackContacts = stub(AttackManager, "attackContacts")

        DirectFirePrep.attackAirlandingZone(
          buildAmphibOps(), buildZone(), buildZoneState(constants.AMPHIBIOUS_PHASES[phase]), { buildContact() }
        )

        assert.stub(stubAttackContacts).was.called(1)
      end)
    end
  end)

  describe("scheduleAirRecon", function()
    it("should queue the zone's recon template", function()
      local template = { templateId = "GJ11_RECON" }
      local config = { red = { recon = { templates = { GJ11_RECON = template } } } }
      local reconState = {}
      local stubAddReconEntry = stub(StrikePlanner, "addReconEntry")

      DirectFirePrep.scheduleAirRecon(config, reconState, { air = { reconTemplate = "GJ11_RECON" } })

      assert.stub(stubAddReconEntry).was.called_with(reconState, template)
    end)

    it("should skip zones without a recon template", function()
      local stubAddReconEntry = stub(StrikePlanner, "addReconEntry")

      DirectFirePrep.scheduleAirRecon({ red = { recon = { templates = {} } } }, {}, { air = {} })

      assert.stub(stubAddReconEntry).was_not.called()
    end)
  end)
end)
