local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local Utils = require("src.utils.utils")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")

---Build what the control panel map draws for the landing zones: the obstacle and land minefield areas,
---the sea minefield for the side that laid it, and the water and beach lanes once mine clearing has built them.
local MapOverlay = {}

---Resolve reference point names to named points; a point missing from the scenario is left out
---@param rpNames string[]
---@return SBJ__LandingAreaPoint[]
local function buildAreaPoints(rpNames)
  local points = {}

  for _, rpName in ipairs(rpNames) do
    local point = GameApi.ScenEdit_GetReferencePoint({ side = constants.SIDES.BLUE, name = rpName })
    if point then
      table.insert(points, {
        rpName = rpName,
        latitude = Utils.toNumber(point.latitude),
        longitude = Utils.toNumber(point.longitude),
      })
    end
  end

  return points
end

---Draw a lane as the rectangle swept by a line from one point to another, widened to both sides
---@param frame SBJ__LaneFrame
---@param from CMO__Location
---@param to CMO__Location
---@param widthM number
---@return CMO__Location[] # 4 corners
local function buildLaneCorners(frame, from, to, widthM)
  local fromAlong, fromLateral = LaneGeometry.projectPoint(frame, from)
  local toAlong, toLateral = LaneGeometry.projectPoint(frame, to)
  local half = widthM / 2

  return {
    LaneGeometry.buildPoint(frame, fromAlong, fromLateral - half),
    LaneGeometry.buildPoint(frame, fromAlong, fromLateral + half),
    LaneGeometry.buildPoint(frame, toAlong, toLateral + half),
    LaneGeometry.buildPoint(frame, toAlong, toLateral - half),
  }
end

---A beach lane stops short of the land minefield until its mines are cleared, then reaches its rally row past it
---@param amphibOps SBJ__AmphibOpsConfig
---@param lanes SBJ__LanePlanState
---@return SBJ__LandingLaneOverlay[]
local function buildLaneOverlays(amphibOps, lanes)
  local frame = LaneGeometry.buildFrame(lanes)
  local waterWidthM = amphibOps.seaMine.cellSizeM
  local beachWidthM = amphibOps.obstacle.cellSizeM
  local overlays = {}

  for _, waterLane in ipairs(lanes.waterLanes) do
    table.insert(overlays, {
      id = waterLane.id,
      kind = "water",
      corners = buildLaneCorners(frame, waterLane.deployPoint, waterLane.assaultPoint, waterWidthM),
    })

    for _, beachLane in ipairs(waterLane.beachLanes) do
      local farPoint = beachLane.phase == constants.BEACH_LANE_PHASES.OPEN and beachLane.rallyPoint or beachLane.endPoint
      table.insert(overlays, {
        id = beachLane.id,
        kind = "beach",
        corners = buildLaneCorners(frame, beachLane.assaultPoint, farPoint, beachWidthM),
        phase = beachLane.phase,
      })
    end
  end

  return overlays
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param config SBJ__Config
---@param saveData SBJ__SaveData
---@param layers SBJ__LandingMapLayers
---@return SBJ__LandingZoneOverlay[]
function MapOverlay.build(config, saveData, layers)
  local amphibOps = config.red.amphibOps
  local overlays = {}

  for _, zone in ipairs(amphibOps.zones) do
    local zoneState = saveData.red.amphibOps.zoneStates[zone.name]
    local lanes = layers.lanes and zoneState and zoneState.lanes

    table.insert(overlays, {
      name = zone.name,
      obstacleArea = buildAreaPoints(zone.landing.obstacleArea),
      landMinefieldArea = buildAreaPoints(zone.landing.landMinefieldArea),
      seaMinefieldArea = layers.seaMinefield and buildAreaPoints(zone.landing.minefield.area) or {},
      lanes = lanes and buildLaneOverlays(amphibOps, lanes) or {},
    })
  end

  return overlays
end

return MapOverlay
