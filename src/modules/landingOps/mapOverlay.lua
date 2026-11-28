local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Utils = require("src.utils.utils")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")

---Build what the control panel map draws for the landing zones: the obstacle and land minefield areas,
---the sea minefield for the side that laid it, and the water and beach lanes once mine clearing has built them.
---Taiwan also moves, resizes and turns the obstacle areas and land minefields there before the war, paid in
---engineer points. The panel owns that geometry and its rules: it reads each area off this overlay, holds edits to
---the limits and the point budget, and sends back where each reference point goes; Lua only moves the points.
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

---Reference point names the panel may move: every zone's obstacle area and land minefield, and nothing else
---@param config SBJ__Config
---@return table<string, true>
local function collectBarrierRpNames(config)
  local names = {}

  for _, zone in ipairs(config.red.amphibOps.zones) do
    for _, rpNames in ipairs({ zone.landing.obstacleArea or {}, zone.landing.landMinefieldArea or {} }) do
      for _, rpName in ipairs(rpNames) do
        names[rpName] = true
      end
    end
  end

  return names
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
      origin = GameUtils.findAreaLocations(constants.SIDES.RED, zone.landing.laneCenter)[1],
      bearing = zone.heading,
      obstacleArea = buildAreaPoints(zone.landing.obstacleArea),
      landMinefieldArea = buildAreaPoints(zone.landing.landMinefieldArea),
      seaMinefieldArea = layers.seaMinefield and buildAreaPoints(zone.landing.minefield.area) or {},
      lanes = lanes and buildLaneOverlays(amphibOps, lanes) or {},
    })
  end

  return overlays
end

---Move each barrier reference point the panel placed. A point that belongs to no barrier area is refused, so a bad
---submission cannot move other reference points
---@param config SBJ__Config
---@param points SBJ__LandingAreaPoint[]
function MapOverlay.placeBarriers(config, points)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "side=" .. constants.SIDES.BLUE, "Place barriers")
  local barrierRpNames = collectBarrierRpNames(config)

  for _, point in ipairs(points) do
    if not barrierRpNames[point.rpName] then
      report.add("FAIL", { rp = point.rpName, reason = "not_a_barrier_point" })
    else
      GameApi.ScenEdit_SetReferencePoint({
        side = constants.SIDES.BLUE,
        name = point.rpName,
        latitude = point.latitude,
        longitude = point.longitude,
      })
      report.add("OK", { rp = point.rpName, latitude = point.latitude, longitude = point.longitude })
    end
  end

  report.emit()
end

return MapOverlay
