local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local DebugFlow = require("src.modules.landingOps.debugFlow")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Leg = require("src.modules.landingOps.leg")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")

local ShipMovement = {}

-- ============================================================================
-- Constants
-- ============================================================================

---One row of the fleet layout. A row matches a unit by `name` when it has one, otherwise by `dbid`.
---@type {key: string, dbid: number, name?: string}[]
local SHIP_ROWS = {
  { key = "type075",    dbid = constants.PLATFORMS.TYPE_075 },
  { key = "type071",    dbid = constants.PLATFORMS.TYPE_071 },
  { key = "type076",    dbid = constants.PLATFORMS.TYPE_076 },
  { key = "type072iii", dbid = constants.PLATFORMS.TYPE_072III },
  { key = "type072a",   dbid = constants.PLATFORMS.TYPE_072A },
  { key = "type073a",   dbid = constants.PLATFORMS.TYPE_073A },
  { key = "ferry",      dbid = constants.PLATFORMS.FERRY,      name = constants.LANDING_SHIP_NAMES.FERRY },
  { key = "roro",       dbid = constants.PLATFORMS.FERRY,      name = constants.LANDING_SHIP_NAMES.RORO },
  { key = "barge",      dbid = constants.PLATFORMS.BARGE,      name = constants.LANDING_SHIP_NAMES.BARGE },
  { key = "type082",    dbid = constants.PLATFORMS.TYPE_082 }
}

local SAG_FORMATION = {
  FLANK_DISTANCE  = 1.5,
  TRAIL_DISTANCE  = 1.5,
  PORT_ANGLE      = -45,
  STARBOARD_ANGLE = 45,
}

---@type {key: string, from: string, distanceKey: string}[]
local SHIP_ROW_LAYOUT = {
  { key = "type071",    from = "type075",    distanceKey = "verticalDistanceNm" },
  { key = "type076",    from = "type071",    distanceKey = "verticalDistanceNm" },
  { key = "barge",      from = "type075",    distanceKey = "deployLineSetbackNm" },
  { key = "roro",       from = "barge",      distanceKey = "verticalDistanceNm" },
  { key = "ferry",      from = "roro",       distanceKey = "verticalDistanceNm" },
  { key = "type072a",   from = "ferry",      distanceKey = "verticalDistanceNm" },
  { key = "type072iii", from = "type072a",   distanceKey = "verticalDistanceNm" },
  { key = "type073a",   from = "type072iii", distanceKey = "verticalDistanceNm" },
  { key = "type082",    from = "type073a",   distanceKey = "verticalDistanceNm" }
}

-- ============================================================================
-- Ship Movement
-- ============================================================================

---@param unit CMO__Unit
---@param location CMO__Location
---@param amphibOps SBJ__AmphibOpsConfig
local function moveShip(unit, location, amphibOps)
  Leg.move(unit, { location }, {
    speedKt = amphibOps.formation.shipSpeedKt,
    brake = amphibOps.formation.brake,
    isTeleport = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.MOVING),
  })
end

---@param calculationResult table<string, SBJ__OperationZoneCalculationState>|nil
---@param zoneName string
---@return table<string, SBJ__ShipCalculationState>|nil shipRowMap Ship rows by row key
---@return table<string, any>|nil errorFields Log fields describing the failure
local function getShipRowMap(calculationResult, zoneName)
  local zoneResult = calculationResult and calculationResult[zoneName]
  if not zoneResult or not zoneResult.result then
    return nil, { reason = "calculation_result_missing" }
  end

  return zoneResult.result
end

---@param unit CMO__Unit
---@return string|nil # Row key, or nil if no row matches the unit
local function findShipRowKey(unit)
  for _, shipRow in ipairs(SHIP_ROWS) do
    if not shipRow.name and unit.dbid == shipRow.dbid then
      return shipRow.key
    end
  end

  for _, shipRow in ipairs(SHIP_ROWS) do
    if shipRow.name == unit.name then
      return shipRow.key
    end
  end
end

---@param unit CMO__Unit
---@param row SBJ__ShipCalculationState|nil
---@param rowKey string
---@param amphibOps SBJ__AmphibOpsConfig
---@return SBJ__LogResult # Deferred log result describing the outcome
---@return CMO__Location|nil # Where the ship was sent, nil when it was not moved
local function moveToNextLocation(unit, row, rowKey, amphibOps)
  if not row or not row.locations or not row.locationIndex then
    return {
      tag = "FAIL",
      fields = { ship = unit.name, dbid = unit.dbid, dest = rowKey, reason = "calculation_entry_missing" }
    }
  end

  local index = row.locationIndex
  local location = row.locations[index]

  if not location then
    return {
      tag = "SKIP",
      fields = { ship = unit.name, dbid = unit.dbid, dest = rowKey, index = index, reason = "no_location" }
    }
  end

  moveShip(unit, location, amphibOps)
  row.locationIndex = index + 1

  return {
    tag = "OK",
    fields = { ship = unit.name, dbid = unit.dbid, dest = rowKey, index = index }
  }, location
end

---@param unit CMO__Unit
---@param shipRowMap table<string, SBJ__ShipCalculationState>
---@param amphibOps SBJ__AmphibOpsConfig
---@return SBJ__LogResult|nil # Deferred log result describing the outcome, nil when the ship has no row
---@return CMO__Location|nil # Where the ship was sent, nil when it was not moved
local function moveMatchingShip(unit, shipRowMap, amphibOps)
  local rowKey = findShipRowKey(unit)
  if not rowKey then
    return nil
  end

  return moveToNextLocation(unit, shipRowMap[rowKey], rowKey, amphibOps)
end

-- ============================================================================
-- SAG Movement
-- ============================================================================

---@param sagUnit CMO__Unit SAG group whose `group.unitlist` is set
---@param holdingPoint CMO__Location
---@param heading number Zone heading the SAG faces
---@return integer positioned
---@return integer skipped
local function teleportSagToFormation(sagUnit, holdingPoint, heading)
  local type052d, type054a = 0, 0
  local positioned, skipped = 0, 0

  for _, guid in ipairs(sagUnit.group.unitlist) do
    local ship = GameApi.ScenEdit_GetUnit(guid)
    local point, offsetBearing, offsetDistance

    if ship and ship.dbid == constants.PLATFORMS.TYPE_052D then
      if type052d == 0 then
        point = holdingPoint
      else
        offsetBearing, offsetDistance = heading - 180, SAG_FORMATION.TRAIL_DISTANCE
      end

      type052d = type052d + 1
    elseif ship and ship.dbid == constants.PLATFORMS.TYPE_054A then
      local angle = (type054a == 0) and SAG_FORMATION.PORT_ANGLE or SAG_FORMATION.STARBOARD_ANGLE
      offsetBearing, offsetDistance = heading - angle, SAG_FORMATION.FLANK_DISTANCE
      type054a = type054a + 1
    end

    if offsetBearing then
      point = GameApi.World_GetPointFromBearing({
        latitude = holdingPoint.latitude,
        longitude = holdingPoint.longitude,
        bearing = offsetBearing,
        distance = offsetDistance,
      })
    end

    if ship and point then
      DebugFlow.teleport(ship.guid, { latitude = point.latitude, longitude = point.longitude })
      ship.heading = heading
      positioned = positioned + 1
    else
      skipped = skipped + 1
    end
  end

  return positioned, skipped
end

---@param sag SBJ__SAGDescriptor
---@param heading number Zone heading the SAG faces at its holding area
---@param amphibOps SBJ__AmphibOpsConfig
---@return SBJ__LogResult # Deferred log result describing the outcome
local function moveSag(sag, heading, amphibOps)
  local holdingArea = sag.to and sag.to.holdingArea
  if not holdingArea or #holdingArea == 0 then
    return { tag = "FAIL", fields = { sag = sag.groupName, reason = "holding_area_missing" } }
  end

  local holdingPoint = holdingArea[#holdingArea]
  if not holdingPoint or not holdingPoint.latitude or not holdingPoint.longitude then
    return { tag = "FAIL", fields = { sag = sag.groupName, reason = "holding_point_missing" } }
  end

  local sagUnit = GameApi.ScenEdit_GetUnit(sag.groupName)
  if not sagUnit then
    return { tag = "FAIL", fields = { sag = sag.groupName, reason = "sag_group_not_found" } }
  end

  Leg.move(sagUnit, holdingArea, { brake = amphibOps.formation.brake })

  if not DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.MOVING) then
    return { tag = "OK", fields = { sag = sag.groupName, action = "course_set" } }
  end

  if not sagUnit.group or not sagUnit.group.unitlist then
    return { tag = "FAIL", fields = { sag = sag.groupName, reason = "sag_unitlist_missing" } }
  end

  sagUnit.course = nil
  local positioned, skipped = teleportSagToFormation(sagUnit, holdingPoint, heading)

  return {
    tag = "OK",
    fields = { sag = sag.groupName, action = "course_set", positioned = positioned, skipped = skipped }
  }
end

-- ============================================================================
-- Destination Calculation
-- ============================================================================

---@param zoneName string
---@param calculationResult table<string, SBJ__OperationZoneCalculationState>
local function initShipRowMap(zoneName, calculationResult)
  if calculationResult[zoneName] then
    return
  end

  local shipRowMap = {}

  for _, shipRow in ipairs(SHIP_ROWS) do
    shipRowMap[shipRow.key] = { locations = {}, locationIndex = 1, dbid = shipRow.dbid }
  end

  calculationResult[zoneName] = { name = zoneName, result = shipRowMap }
end

---@param startingPoint string[]|nil Reference point names
---@return CMO__Location|nil point Reference point
---@return table<string, any>|nil errorFields Log fields describing the failure
local function getStartingReferencePoint(startingPoint)
  if not startingPoint then
    return nil, { point = "type075", reason = "starting_point_area_missing" }
  end

  local points = GameApi.ScenEdit_GetReferencePoints({ side = constants.SIDES.RED, area = startingPoint })
  if not points or not points[1] then
    return nil, { point = "type075", reason = "reference_point_missing" }
  end

  return points[1]
end

---@param startingPoint string[]|nil Type 075 reference point names
---@param heading number Bearing the ship rows are stacked along
---@param formation SBJ__AmphibFormationConfig
---@return table<string, CMO__Location>|nil startingPointMap Mapping of key to starting location
---@return table<string, any>|nil errorFields Log fields describing the failure
local function calculateStartingPoints(startingPoint, heading, formation)
  local startingPointMap = {}
  local errorFields
  startingPointMap.type075, errorFields = getStartingReferencePoint(startingPoint)

  if not startingPointMap.type075 then
    return nil, errorFields
  end

  for _, row in ipairs(SHIP_ROW_LAYOUT) do
    local fromPoint = startingPointMap[row.from]
    if not fromPoint then
      return nil, { point = row.key, from = row.from, reason = "source_point_missing" }
    end

    startingPointMap[row.key] = GameApi.World_GetPointFromBearing({
      latitude = fromPoint.latitude,
      longitude = fromPoint.longitude,
      bearing = heading,
      distance = formation[row.distanceKey],
    })

    if not startingPointMap[row.key] then
      return nil, { point = row.key, from = row.from, reason = "derived_point_failed" }
    end
  end

  return startingPointMap
end

---Count the formation's columns. Water lanes go in the gaps between columns, so the count leaves
---an even number of spare gaps and the sweeper lanes land on the lane center
---@param shipCounts SBJ__FleetCompositionConfig
---@return integer
local function countColumns(shipCounts)
  local sweepers = shipCounts.type082 or 0
  local columns = sweepers + 1

  for _, count in pairs(shipCounts) do
    columns = math.max(columns, count)
  end

  if (columns - 1 - sweepers) % 2 == 1 then
    columns = columns + 1
  end

  return columns
end

---Put each row's ships in the middle columns of a grid centered on the lane center axis, right to left,
---at the row's distance from the Type 075 reference point
---@param shipRowMap table<string, SBJ__ShipCalculationState>
---@param params SBJ__BuildAllShipLocationsParams
local function buildAllShipLocations(shipRowMap, params)
  local spacingM = params.formation.horizontalDistanceNm * constants.METERS_PER_NM
  local columns = countColumns(params.shipCounts)

  for _, shipRow in ipairs(SHIP_ROWS) do
    local count = params.shipCounts[shipRow.key] or 0
    local alongM = LaneGeometry.projectPoint(params.frame, params.startingPointMap[shipRow.key])
    local firstColumn = math.floor((columns - count) / 2)

    for i = 1, count do
      local lateralM = ((columns - 1) / 2 - (firstColumn + i - 1)) * spacingM
      table.insert(shipRowMap[shipRow.key].locations, LaneGeometry.buildPoint(params.frame, alongM, lateralM))
    end
  end
end

-- ============================================================================
-- Launch Stations
-- ============================================================================

---@type table<string, boolean>
local NON_LST_NAMES = {
  [constants.LANDING_SHIP_NAMES.RORO]  = true,
  [constants.LANDING_SHIP_NAMES.BARGE] = true,
}

---@param unit CMO__Unit
---@return boolean # True if unit is an LST (not RORO, Barge or Type 082)
local function isLST(unit, area)
  return not NON_LST_NAMES[unit.name] and unit.dbid ~= constants.PLATFORMS.TYPE_082
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param entry SBJ__LSTStation
---@param params SBJ__MoveLSTToLaunchStationParams
---@return SBJ__LogResult # Deferred log result describing the outcome
local function moveLSTToLaunchStation(amphibOps, zone, entry, params)
  local unit = entry.unit
  local alongM = entry.alongM + params.shiftM
  local station = LaneGeometry.buildPoint(params.frame, alongM, entry.lateralM)
  params.stations[unit.guid] = station

  Leg.move(unit, { station }, {
    speedKt = zone.landing.lst.speed,
    brake = amphibOps.formation.brake,
    isTeleport = DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.MINE_CLEARING),
  })

  return {
    tag = "OK",
    fields = {
      ship = unit.name,
      offshoreNm = string.format("%.1f", -alongM / constants.METERS_PER_NM),
      speed = zone.landing.lst.speed
    }
  }
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param descriptor SBJ__SAGDescriptor
---@param heading number Zone heading the SAG faces
---@return SBJ__LogResult # Deferred log result describing the outcome
local function setCourseForSAG(amphibOps, descriptor, heading)
  local unit = GameApi.ScenEdit_GetUnit(descriptor.groupName)
  if not unit then
    return { tag = "FAIL", fields = { sag = descriptor.groupName, reason = "sag_unit_not_found" } }
  end

  local route = descriptor.to.amphibiousVehicleStagingArea
  local fields = { sag = descriptor.groupName, dest = "amphibious_vehicle_staging_area" }

  Leg.move(unit, route, { brake = amphibOps.formation.brake })

  if DebugFlow.isFastForward(amphibOps, constants.AMPHIBIOUS_PHASES.MINE_CLEARING) then
    if not unit.group or not unit.group.unitlist then
      return { tag = "FAIL", fields = { sag = descriptor.groupName, reason = "sag_unitlist_missing" } }
    end

    unit.course = nil
    fields.positioned, fields.skipped = teleportSagToFormation(unit, route[#route], heading)
  end

  return { tag = "OK", fields = fields }
end

---@param zone SBJ__OperationalZoneDescriptor
---@param frame SBJ__LaneFrame
---@param sideUnits CMO__SideUnit[]
---@return SBJ__LSTStation[]
local function findDeployLineLSTs(zone, frame, sideUnits)
  local entries = {}

  for _, sideUnit in ipairs(sideUnits) do
    local unit = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    local area = zone.movement.holdingAreas.deployLine

    if unit and unit.type == constants.UNIT_TYPES.SHIP and unit:inArea(area) and isLST(unit) then
      local alongM, lateralM = LaneGeometry.projectPoint(frame, unit)
      table.insert(entries, { unit = unit, alongM = alongM, lateralM = lateralM })
    end
  end

  return entries
end

---Move every LST anchored in a zone to its launch station and record the station by ship GUID.
---The formation keeps its shape. Shift it along the landing bearing to the middle of the offshore band.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param units CMO__SideUnit[]
---@return boolean success True when the formation fits the band
---@return SBJ__LogResult[] results Deferred log results in emission order
local function moveZoneLSTsToLaunchStations(amphibOps, zone, zoneState, units)
  local center = GameUtils.findAreaLocations(constants.SIDES.RED, zone.landing.laneCenter)[1]
  if not center then
    return false, { { tag = "FAIL", fields = { reason = "lane_center_not_set" } } }
  end

  local frame = { origin = center, bearing = zone.heading }
  local entries = findDeployLineLSTs(zone, frame, units)

  if #entries == 0 then
    return true, {}
  end

  local nearM = amphibOps.route.launchStationNearNm * constants.METERS_PER_NM
  local farM = amphibOps.route.launchStationFarNm * constants.METERS_PER_NM
  local seawardM, shoreM = entries[1].alongM, entries[1].alongM

  for _, entry in ipairs(entries) do
    seawardM = math.min(seawardM, entry.alongM)
    shoreM = math.max(shoreM, entry.alongM)
  end

  if shoreM - seawardM > farM - nearM then
    return false, { {
      tag = "FAIL",
      fields = {
        reason = "formation_exceeds_station_band",
        depthNm = string.format("%.2f", (shoreM - seawardM) / constants.METERS_PER_NM),
        bandNm = amphibOps.route.launchStationFarNm - amphibOps.route.launchStationNearNm,
      }
    } }
  end

  local shiftM = -(nearM + farM) / 2 - (seawardM + shoreM) / 2
  local params = { frame = frame, shiftM = shiftM, stations = {} }
  local results = {}

  for _, entry in ipairs(entries) do
    table.insert(results, moveLSTToLaunchStation(amphibOps, zone, entry, params))
  end

  zoneState.launchStations = params.stations

  return true, results
end

---@param amphibOps SBJ__AmphibOpsConfig
---@param sags SBJ__SAGDescriptor[]
---@param heading number Zone heading the SAGs face
---@return boolean success True when no SAG failed
---@return SBJ__LogResult[] results Deferred log results in emission order
local function moveZoneSAGsToLaunchStations(amphibOps, sags, heading)
  local results = {}

  for _, descriptor in ipairs(sags) do
    local result = setCourseForSAG(amphibOps, descriptor, heading)
    table.insert(results, result)

    if result.tag == "FAIL" then
      return false, results
    end
  end

  return true, results
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param zones SBJ__OperationalZoneDescriptor[]
---@param formation SBJ__AmphibFormationConfig
---@param calculationResult table<string, SBJ__OperationZoneCalculationState>
---@return boolean # True if all destination positions were built
function ShipMovement.buildHoldingPositions(zones, formation, calculationResult)
  for _, zone in ipairs(zones) do
    local laneCenter = GameUtils.findAreaLocations(constants.SIDES.RED, zone.landing.laneCenter)[1]
    if not laneCenter then
      Logger.error(LogFormat.line("ERROR", { operation = zone.name, reason = "lane_center_missing" }))
      return false
    end

    for groupIndex, group in ipairs(zone.fleet.groups) do
      initShipRowMap(zone.name, calculationResult)
      local startingPointMap, errorFields = calculateStartingPoints(group.to.startingPoint, zone.heading, formation)

      if not startingPointMap then
        Logger.error(LogFormat.line("ERROR", LogFormat.merge(
          { operation = zone.name, areaIndex = groupIndex },
          errorFields or { reason = "starting_point_calculation_failed" }
        )))

        return false
      end

      buildAllShipLocations(calculationResult[zone.name].result, {
        startingPointMap = startingPointMap,
        shipCounts = group.shipCounts,
        frame = { origin = laneCenter, bearing = zone.heading },
        formation = formation,
      })
    end
  end

  return true
end

---@param zone SBJ__OperationalZoneDescriptor
---@param calculationResult table<string, SBJ__OperationZoneCalculationState> Pre-calculated destination positions indexed by zone name
---@param filteredUnits CMO__SideUnit[]
---@param amphibOps SBJ__AmphibOpsConfig
---@return boolean # True when all movement orders have been issued
---@return table<string, CMO__Location> # Holding position of each moved ship by GUID
function ShipMovement.moveToHoldingAreas(zone, calculationResult, filteredUnits, amphibOps)
  local shipRowMap, errorFields = getShipRowMap(calculationResult, zone.name)
  if not shipRowMap then
    Logger.error(LogFormat.line("ERROR", LogFormat.merge(
      { operation = zone.name },
      errorFields or { reason = "calculation_result_missing" }
    )))

    return false, {}
  end

  local results = {}
  local unmatched = 0
  local stations = {}

  for _, sideUnit in ipairs(filteredUnits) do
    local unit = GameApi.ScenEdit_GetUnit(sideUnit.guid)
    if unit and unit:inArea(zone.fleet.stagingArea) then
      local result, location = moveMatchingShip(unit, shipRowMap, amphibOps)
      if result then
        table.insert(results, result)
        stations[unit.guid] = location
      else
        unmatched = unmatched + 1
      end
    end
  end

  for _, sag in ipairs(zone.sags) do
    table.insert(results, moveSag(sag, zone.heading, amphibOps))
  end

  local report = LogFormat.report(constants.TAGS.SHIP_MOVEMENT, "operation=" .. zone.name, "Move to holding areas")
  report.addAll(results)
  report.emit({ unmatched = unmatched > 0 and unmatched or nil })

  return not LogFormat.hasFailure(results), stations
end

---Return the ships at their holding stations once the fleet counts as arrived: every ship still afloat
---is at its station, or holding.timeoutSec has passed since the first one got there. A sunk ship
---drops out of holdingStations, so it is not waited for. A ship that is afloat but stuck is waited for until the timeout
---@param holding SBJ__HoldingConfig
---@param zoneState SBJ__ZoneState
---@param currentTime number
---@return CMO__Unit[]|nil # Ships at their stations, nil while the fleet is still arriving
function ShipMovement.findArrivedFleet(holding, zoneState, currentTime)
  local arrived = {}
  local isAllArrived = true

  for guid, station in pairs(zoneState.holdingStations) do
    local unit = TrackedUnits.findUnit(zoneState, guid)
    if unit and Leg.isAt(zoneState, guid, station, holding.arrivalNm) then
      table.insert(arrived, unit)
    elseif unit then
      isAllArrived = false

      Leg.logMissedArrival(unit, station)
    end
  end

  if #arrived == 0 then
    return nil
  end

  zoneState.firstHoldingArrivalAt = zoneState.firstHoldingArrivalAt or currentTime
  local isTimedOut = currentTime - zoneState.firstHoldingArrivalAt >= holding.timeoutSec

  if isAllArrived or isTimedOut then
    return arrived
  end
end

---@param zone SBJ__OperationalZoneDescriptor
---@param frame SBJ__LaneFrame
---@param units CMO__SideUnit[]
---@return number[] # Meters to the right of the landing bearing
function ShipMovement.findDeployLineLSTLaterals(zone, frame, units)
  local laterals = {}

  for _, entry in ipairs(findDeployLineLSTs(zone, frame, units)) do
    table.insert(laterals, entry.lateralM)
  end

  return laterals
end

---Move the LSTs to their offshore stations and the SAGs to the staging areas.
---The LSTs on the deploy line keep their formation and move to launchStationNearNm..launchStationFarNm off the shore.
---RORO ships, barges and Type 082s stay put.
---@param amphibOps SBJ__AmphibOpsConfig
---@param zone SBJ__OperationalZoneDescriptor
---@param zoneState SBJ__ZoneState
---@param units CMO__SideUnit[]
---@return boolean # True if all LST courses were set
function ShipMovement.moveToLaunchStations(amphibOps, zone, zoneState, units)
  local report = LogFormat.report(constants.TAGS.AMPHIBIOUS_ASSAULT, "zone=" .. zone.name, "Move to launch stations")
  local success, results = moveZoneLSTsToLaunchStations(amphibOps, zone, zoneState, units)
  report.addAll(results)

  if success then
    local sagResults
    success, sagResults = moveZoneSAGsToLaunchStations(amphibOps, zone.sags, zone.heading)
    report.addAll(sagResults)
  end

  report.emit()

  return success
end

return ShipMovement
