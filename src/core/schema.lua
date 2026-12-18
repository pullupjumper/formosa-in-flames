-- ============================================================================
-- CMO Game API Types
-- ============================================================================
-- CMO native API type definitions provided by the game engine

---@meta

---Display weapon allocation from attacker to target
---Supply attacker GUID and contact GUID to see salvos between units
---@param attackerGUID string
---@param contactGUID string
---@param attackingSideGUID string
---@return table<integer, { weapon: integer, qtyFired: integer, shooter: string, target: string, qtyAssigned: integer, weaponName: string }>|nil # Returns a weapon allocation table
function ScenEdit_WeaponAllocation(attackerGUID, contactGUID, attackingSideGUID) end

---Create a new flight plan for a mission
---@param sideName string
---@param missionName string
---@param opts CMO__FlightPlanOptions
---@return table<number, any>|nil # Returns all the flights on the mission (currently only returns the first flight, will be fixed in an upcoming release)
function ScenEdit_CreateMissionFlightPlan(sideName, missionName, opts) end

---Get a zone by name or GUID
---@param sideName string
---@param zoneName string
---@param zoneType number The zone type (constants.ZONE_TYPES)
---@return CMO__Zone|nil
function ScenEdit_GetZone(sideName, zoneName, zoneType) end

---@param params CMO__MinefieldDescriptor
---@return number
function ScenEdit_AddMinefield(params) end

---@param params CMO__DeleteMinefieldDescriptor
---@return number
function ScenEdit_DeleteMinefield(params) end

---@param params CMO__DeleteMinefieldDescriptor
---@return table<integer, CMO__Mine>|nil
function ScenEdit_GetMinefield(params) end

---@param params CMO__DeleteMineDescriptor
---@return boolean
function ScenEdit_DeleteMine(params) end

---@class CMO__MinefieldDescriptor: table
---@field side string
---@field dbid number
---@field number number
---@field delay number
---@field area string[]

---@class CMO__DeleteMinefieldDescriptor: table
---@field side string
---@field area string[]

---@class CMO__DeleteMineDescriptor: table
---@field guid string
---@field side string

---Unit OODA (Observe, Orient, Decide, Act) loop characteristics
---@class CMO__OODA: table
---@field evasion number The evasion of the unit
---@field targeting number The targeting of the unit
---@field detection number The detection of the unit

---Flight plan options for creating mission flight plans
---@class CMO__FlightPlanOptions: table
---@field DATEONTARGET string The mission time on target day, YYYY/MM/DD
---@field TIMEONTARGET string The mission time on target, HH:MM:SS
---@field TAKEOFFDATE string The takeoff date, YYYY/MM/DD
---@field TAKEOFFTIME string The takeoff time, HH:MM:SS

---@class CMO__TriggerResult: table
---@field Type? string @ Type of Trigger string code [required only for 'add' option]
---@field SideID? string @ guid of side involved.
---@field PointValue? number @ point value [Points]
---@field ReachDirection? any @ ?? [Points]
---@field EarliestTime? number @ .netticktime [RandomTime]
---@field LatestTime? number @ .netticktime [RandomTime]
---@field Interval? number @ enumcode 0-11 if I recall right [RegularTime] see CMO__Constants.EventTimeInterval.
---@field Time? string|osdate @ .netticktime [Time]
---@field DamagePercent? number @ [UnitDamaged]
---@field TargetFilter? CMO__TargetFilter-UnitsInArea @ table of targetfilter options [UnitDamaged, UnitDestroyed, UnitDetected, UnitEmissions, UnitEntersArea, UnitRemainsInArea, UnitBaseStatus]
---@field Area? {Name:string}[] @ [UnitDetected, UnitEmissions, UnitEntersArea, UnitRemainsInArea]
---@field DetectorSideID? string @ guid of detecting side.[UnitDetected, UnitEmissions]
---@field MCL? any @ detection classification level [UnitDetected, UnitEmissions]
---@field NOT? boolean @ invoke opposite of the set parameters. [UnitEntersArea]
---@field ETOA? number @ .netticktime? entertime limits related [UnitEntersArea]
---@field LTOA? number @ .netticktime? leavetime limits related [UnitEntersArea]
---@field ExitArea? boolean @ treat trigger as unit Exits area instead of entering. [UnitEntersArea]
---@field TD? any @ Target Duration in the area?  [UnitRemainsInArea]
---@field TargetCondition? any @ Condition of the base. [UnitBaseStatus]
---@field BaseUnit? string @ the guid of the base unit? [UnitCargoMoved]
---@field CargoFilter? table @ cargo filter table [UnitCargoMoved]

---Formation configuration for unit groupings
---@class CMO__FormationGroup: table
---@field name? string The name of the formation
---@field spacing number The spacing of the formation
---@field spacing_unit? string Multiplier to the spacing if required
---@field bearing? number Desired bearing of formation lead (0-360)
---@field transpose boolean Units jump to the new stations immediately

---Weapon load information on a mount
---@class CMO__Mount: table
---@field mount_dbid number The database ID of the mount
---@field mount_name string The name of the mount
---@field mount_guid string The GUID of the mount
---@field mount_status string The status of the mount (Active/Inactive/Destroyed)
---@field mount_statusR string Reason why inoperative [if not operational]
---@field mount_damage string Damage Severity [if not operational]
---@field mount_weapons CMO__WeaponLoaded[] Table of weapon loads on mount

---Cargo item information on a unit
---@class CMO__CargoInfo: table
---@field name string The name of the unit
---@field guid string The GUID of the unit
---@field cargo CMO__Cargo[] Table of cargo items on the unit


-- ============================================================================
-- Logging
-- ============================================================================
-- Deferred log result types shared by modules that emit batched summaries

---One outcome captured for batched log emission
---Producers return this shape instead of a formatted string, so field ordering
---and status counting stay owned by LogFormat at emit time.
---@class SBJ__LogResult: table
---@field tag string Status tag accepted by LogFormat ("OK"/"SKIP"/"FAIL"/"ERROR"/"WARN"/"HOLD"/"RESUME")
---@field fields table<string, any> Log fields keyed by field name
---@field details? SBJ__LogResult[] Rows nested one level under this one, excluded from the rollup

---Batched log collector returned by LogFormat.report
---Rows are buffered until emit routes FAIL and ERROR to the error sink and
---everything else to the info log; empty sinks emit nothing.
---@class SBJ__LogReport: table
---@field add fun(tag: string, fields: table<string, any>|nil, details?: SBJ__LogResult[]) Buffer one row and its nested detail rows
---@field addAll fun(results: SBJ__LogResult[]|nil) Buffer every result in order, ignoring nil
---@field emit fun(actionFields?: table<string, any>) Emit the buffered rows; optional batch-level counters are appended to the action


-- ============================================================================
-- Core Configuration & Data
-- ============================================================================
-- Core configuration and persistent data structures

---Logging module configuration
---@class SBJ__LoggingModuleConfig: table
---@field verbose boolean Whether verbose logging is enabled

---Logging configuration for all modules
---@class SBJ__LoggingConfig: table
---@field modules table<string, SBJ__LoggingModuleConfig> Module logging settings indexed by module name

---Trigger timing configuration
---@class SBJ__TriggerConfig: table
---@field scenBegin { startTime: string }
---@field amphibiousOps { startTime: string } Amphibious operations start time
---@field launchLACM { startTime: string } LACM launch start time
---@field launchSLCM { startTime: string } SLCM launch start time

---SIGINT detection formula constants
---@class SBJ__SIGINTFormulaConfig: table
---@field decayRate number Decay rate coefficient for probability calculation
---@field power number Power factor for distance calculation
---@field baseCoefficient number Base coefficient for signal deviation
---@field baseDistancePower number Distance exponent of the base signal deviation
---@field powerDivisor number Power divisor for signal deviation
---@field randomFactor number Random factor multiplier
---@field randomDivisor number Random divisor for deviation calculation
---@field randomPowerDivisor number Random power divisor
---@field distancePower number Distance power factor
---@field distanceDivisor number Distance divisor for deviation calculation

---SIGINT display configuration
---@class SBJ__SIGINTDisplayConfig: table
---@field r integer Red color component (0-255)
---@field g integer Green color component (0-255)
---@field b integer Blue color component (0-255)
---@field lifeTime integer Display lifetime in minutes
---@field fontSize integer Font size for map notifications

---SIGINT operation configuration
---@class SBJ__SIGINTConfig: table
---@field maxCount integer Maximum detection count before unit becomes autodetectable
---@field maxRangeNm number Maximum detection range (nautical miles)
---@field detectionThreshold number Distance threshold for guaranteed detection (nautical miles)
---@field maxDetectionRangeNm number[] Range [min, max] for random maximum detection distance
---@field formulaConstants SBJ__SIGINTFormulaConfig Detection formula constants
---@field defaultDisplay SBJ__SIGINTDisplayConfig Default display configuration
---@field minPolygonPoints integer Minimum polygon points for area validation
---@field detectionSkipProbability number Probability to skip detection check for performance (0-1)

---Aircraft communications default values
---@class SBJ__AircraftCommsConfig: table
---@field commsLevel number Default communications level
---@field commsBase number Default communications base level
---@field commsThreshold number Communications threshold for RTB trigger
---@field outOfComms number Default out-of-communications counter

---Communications jamming configuration
---@class SBJ__CommsJammingConfig: table
---@field limit number Jammer unit limit
---@field rangeNm number Jamming range (nautical miles)
---@field initialComms number Initial communications level
---@field baseJammingPower number Base jamming power
---@field distanceExponent number Distance decay exponent
---@field effectivenessFormula { base: number, range: number } Effectiveness formula parameters
---@field distanceThresholds { close: number, medium: number, far: number, distant: number } Distance thresholds
---@field aewSupport { close: number, medium: number, far: number, distant: number } AEW support values
---@field recoveryTime { min: number, max: number } Recovery time range
---@field randomVariance table<string, { min: number, max: number }> Random variance by distance
---@field mode string Jamming mode ('omnidirectional' or 'directional')
---@field aircraftDefaults SBJ__AircraftCommsConfig Aircraft communications default values

---GNSS jammer weapon configuration
---@class SBJ__GNSSJammedWeapon: table
---@field dbid number Weapon database ID
---@field jammingResistance number Jamming resistance value

---Outcome of one GNSS jamming attempt and how it is logged
---@class SBJ__GNSSJammingResult
---@field name string Value logged as result=
---@field tag string Log row tag
---@field isError? boolean Logged through Logger.error and counted as a failure
---@field reason? string Value logged as reason=

---GNSS jamming configuration
---@class SBJ__GNSSJammingConfig: table
---@field randomRadiusNm number Random deployment radius (nautical miles)
---@field radiusNm number Jamming effectiveness radius (nautical miles)
---@field gnssGuidedWeapons SBJ__GNSSJammedWeapon[] GNSS-guided weapons to jam
---@field jammers table<string, SBJ__GNSSJammerDescriptor> GNSS jammer descriptors indexed by jammer name

---Weapon system configuration
---@class SBJ__MissileSystemConfig: table
---@field weaponCountDefault number Default weapon count
---@field ammoThreshold number Ammunition threshold for resupply
---@field contactAge? number Contact valid age in seconds
---@field reloadTime number Reload time in seconds
---@field stowTime number Stow time in seconds
---@field canisterStocks table<string, SBJ__CanisterStockDescriptor> Canister stock units indexed by unit name
---@field transloaders table<string, SBJ__TransloaderDescriptor> Transloaders indexed by unit name
---@field launchers table<string, SBJ__LauncherDescriptor> Launchers indexed by unit name

---Per-side ground policy; the only differences between the China and Taiwan event scripts
---@class SBJ__GroundPolicyConfig: table
---@field isAuto boolean Whether the reload/hide cycle and position events run in automatic mode
---@field hideOnEnterHA boolean Whether entering HA should force hide flow
---@field hideTransloaderOnRLNoMeeting boolean Whether RL no-meeting fallback may hide transloader

---Ground force configuration
---@class SBJ__GroundConfig: table
---@field policy SBJ__GroundPolicyConfig Ground policy
---@field missileSystemTypes table<string,SBJ__MissileSystemConfig>  Missile system type configurations

---Dynamic operation type discriminator
---@alias SBJ__OperationType "air"|"ground"

---Strike mapping rewrite rule used by frontline redirect
---@class SBJ__StrikeMappingRewriteRule: table
---@field fromPrefix string Prefix that identifies the original mapping family (e.g. "AIR/STRIKE/AB/W/")
---@field toPrefix string Prefix substituted into the rewritten mapping name (e.g. "AIR/STRIKE/AB/W/AAR/")
---@field type SBJ__OperationType Strike mission type the rule applies to

---Frontline strike redirect configuration
---Switches strike mappings from frontline bases to rear bases with AAR support
---@class SBJ__FrontlineRedirectConfig: table
---@field enabled boolean Whether the redirect mechanism is active
---@field attritionThresholdPct number Aggregated attrition percentage that triggers redirect (0-100)
---@field frontlineBaseNames string[] Frontline airbase names (must match config.red.air.deployedACs[].name)
---@field mappings SBJ__StrikeMappingRewriteRule[] Strike mapping rewrites applied once redirect is active

---Reconnaissance configuration
---@class SBJ__ReconConfig: table
---@field templates table<string, SBJ__ReconUAVTemplate> Reconnaissance templates indexed by template name
---@field queue SBJ__ReconQueueDescriptor[] Reconnaissance queue as authored in config; initQueue turns each plan into its SBJ__ReconQueueEntry form
---@field strikeMappings table<string, SBJ__ReconStrikeMapping[]> Strike mappings indexed by reconnaissance objective ID
---@field frontlineRedirect SBJ__FrontlineRedirectConfig Frontline strike redirect configuration
---@field debug SBJ__ReconDebugConfig Live-test shortcuts
---@field observationWindowSec number Dynamic operation observation window in seconds, shared by air and ground (window starts at recon trigger time; operations re-evaluate every tick within it, and are dropped from their batch once it expires)
---@field fsemStaleAfterSec number Age in seconds after which an active unfinished FSEM is retired by FsemBuilder, releasing its launchers back to the assignable pool
---@field wz8ExtraSortieChance number Chance (0-1) per strike planner tick of queueing one extra WZ-8 island sortie

---Live-test shortcuts for recon UAVs
---@class SBJ__ReconDebugConfig: table
---@field enabled boolean Master switch; false disables every shortcut
---@field skipTransit boolean A UAV that takes off jumps to its second waypoint and flies the rest of its course
---@field skipEndTime boolean A UAV that finished its course settles without waiting for endTime

---Air package timing configuration
---@class SBJ__AirTimingConfig: table
---@field assignmentSafetyMargin number Seconds reserved between assignment completion and planned takeoff
---@field flightTimeSafetyMargin number Extra seconds added to estimated transit time
---@field supportLeadTime table<string, number> Support-role arrival lead time before striker TOT
---@field tankerSetupTime number Seconds tanker should be on station before the earliest receiver arrives
---@field tankerUnresolvedArrivalLeadTime number Tanker lead time before striker TOT when receiver arrival cannot be resolved
---@field unresolvedFlightTime { striker: number, support: number } Fallback flight times when route data cannot be resolved
---@field missionDuration { standard: number, tanker: number } Mission durations measured from TOS/TOT, or takeoff in takeoff-only mode
---@field cruiseSpeed { combatAircraft: number, tanker: number } Cruise speeds used for flight-time estimation in knots

---Air operations configuration
---@class SBJ__AirOperationsConfig: table
---@field strikeInterval number Default interval between strike packages of an air operation (seconds)
---@field minimumStrengthRatio number Fraction of a role's requested aircraft a base must supply for the package to be dispatched; at or above it the package launches understrength rather than being skipped
---@field timing SBJ__AirTimingConfig Dynamic ATO timing and safety margins
---@field deployedACs SBJ__AirbaseDeploymentDescriptor[] Land-based aircraft deployment
---@field weaponCount? number Weapons per loadout slot (Taiwan only)

---Surface operations configuration (LACM)
---@class SBJ__SurfaceLACMConfig: table
---@field weaponDBID number LACM weapon database ID
---@field salvoQty number Missiles fired per target in the one-shot salvo
---@field csg SBJ__CSGDescriptor Carrier Strike Group configuration
---@field targetlist string[] Target GUID list

---Surface operations configuration
---@class SBJ__SurfaceOperationsConfig: table
---@field lacm SBJ__SurfaceLACMConfig LACM configuration
---@field sags? table<string, SBJ__SAGDescriptor> Surface Action Groups (Taiwan only)
---@field deployedShips? SBJ__AirbaseDeploymentDescriptor[] Deployed ships (Taiwan only)

---Submarine SLCM configuration
---@class SBJ__SubSurfaceSLCMConfig: table
---@field weaponDBID number SLCM weapon database ID
---@field salvoQty number Missiles fired per target in the one-shot salvo
---@field submarines table<string, SBJ__SubmarineDescriptor> Submarines indexed by submarine name
---@field targetlist string[] Target GUID list
---@field randomRadiusNm number Random deployment radius (nautical miles)

---Subsurface operations configuration
---@class SBJ__SubsurfaceOperationsConfig: table
---@field slcm SBJ__SubSurfaceSLCMConfig SLCM configuration

---IADS configuration for faction
---@class SBJ__IADSFactionConfig: table
---@field taaoc? SBJ__C2Descriptor[] TAAOC descriptors
---@field rocc? SBJ__C2Descriptor[] ROCC descriptors

---Red side configuration (script-driven attacker)
---@class SBJ__RedConfig: table
---@field triggers SBJ__TriggerConfig Trigger timing configuration
---@field targetScanning SBJ__TargetScanningConfig Target scanning configuration
---@field repairRunway SBJ__RedRunwayRepairConfig Runway repair configuration
---@field sigint SBJ__SIGINTConfig SIGINT configuration
---@field iads SBJ__IADSConfig IADS configuration
---@field commsJamming SBJ__CommsJammingConfig Communications jamming configuration
---@field gnssJamming SBJ__GNSSJammingConfig GNSS jamming configuration
---@field ground SBJ__GroundConfig Ground force configuration
---@field recon SBJ__ReconConfig Reconnaissance configuration
---@field air SBJ__AirOperationsConfig Air operations configuration
---@field amphibOps SBJ__AmphibOpsConfig Amphibious operations configuration
---@field surface SBJ__SurfaceOperationsConfig Surface operations configuration
---@field subSurface SBJ__SubsurfaceOperationsConfig Subsurface operations configuration
---@field fireSupportTaskTemplates table<string, SBJ__FireSupportTaskTemplate[]> Fire support task templates
---@field packageTemplates table<string, SBJ__PackageTemplate[]> Air package templates

---Blue side configuration (player defender)
---@class SBJ__BlueConfig: table
---@field gnssJamming SBJ__GNSSJammingConfig GNSS jamming configuration
---@field ground SBJ__GroundConfig Ground force configuration
---@field iads SBJ__IADSFactionConfig IADS configuration
---@field repairRunway SBJ__BlueRunwayRepairConfig Runway repair configuration
---@field air SBJ__AirOperationsConfig Air operations configuration
---@field surface SBJ__SurfaceOperationsConfig Surface operations configuration

---Ally side configuration (supports blue)
---@class SBJ__AllyConfig: table
---@field sigint SBJ__SIGINTConfig SIGINT configuration

---Scoring system configuration
---@class SBJ__ScoringConfig: table
---@field destroyingAircraftOnTheGround number Points for destroying aircraft on ground
---@field destroyingAmmo number Points for destroying ammunition
---@field destroyingAmmoTruck number Points for destroying ammunition truck
---@field lhd number Points for LHD
---@field lst number Points for LST
---@field ddg number Points for DDG
---@field cv number Points for CV
---@field ifv number Points for IFV
---@field infantry number Points for infantry
---@field sub number Points for submarine
---@field uav number Points for UAV
---@field tel number Points for TEL
---@field weaponDBID number Weapon database ID for scoring
---@field attackBeforeTheHHour number Penalty for early attack
---@field undergroundShelterIsDestroyed number Penalty for destroying shelter
---@field destroyingCivilianFacility number Penalty for destroying civilian facility

---@class SBJ__SideKey: table

---Global configuration data structure
---@class SBJ__Config: table
---@field version string Version of the game
---@field isEditMode boolean Reset saved state on every load so init reruns; build.sh -p sets false for play
---@field difficulty string Difficulty level
---@field logging SBJ__LoggingConfig Logging configuration
---@field aircraftReadySec number Ready time for aircraft after landing and for package templates (seconds)
---@field red SBJ__RedConfig Red side configuration
---@field blue SBJ__BlueConfig Blue side configuration
---@field ally SBJ__AllyConfig Ally side configuration
---@field score SBJ__ScoringConfig Scoring system configuration
---@field [SBJ__SideKey] SBJ__RedConfig|SBJ__BlueConfig|SBJ__AllyConfig

---GNSS jamming state: GNSS denial operations
---@class SBJ__GNSSJammingState: table
---@field enabled boolean Whether GNSS jamming system is activated
---@field jammers table<string, SBJ__GNSSJammerState> GNSS jammer states indexed by jammer name

---Submarine-launched cruise missile state: SLCM operations
---@class SBJ__SLCMState: table
---@field enabled boolean Whether the SLCM salvo is part of this scenario
---@field hasLaunched boolean Whether the salvo has already been fired

---Surface operations state managing surface-launched weapons
---@class SBJ__SurfaceOperationsState: table
---@field lacm SBJ__LACMState Land-Attack Cruise Missile state

---Subsurface operations state managing submarine-launched weapons
---@class SBJ__SubsurfaceOperationsState: table
---@field slcm SBJ__SLCMState Submarine-launched cruise missile state

---Red side saved data structure
---@class SBJ__RedSaveData: table
---@field targetlist SBJ__TargetEntry[] Target list for strike planning
---@field sigint SBJ__SIGINTState Signals intelligence state
---@field iads SBJ__IADSState Integrated Air Defense System state
---@field commsJamming SBJ__CommsJammerState Communications jamming state
---@field gnssJamming SBJ__GNSSJammingState GNSS jamming state
---@field ground SBJ__StrikingGroundState Ground force systems state with fire support
---@field recon SBJ__ReconState Reconnaissance operations state
---@field air SBJ__AirOperationsState Air operations state
---@field amphibOps SBJ__AmphibOpsState Amphibious operations state
---@field surface SBJ__SurfaceOperationsState Surface operations state
---@field subSurface SBJ__SubsurfaceOperationsState Subsurface operations state
---@field repairRunway SBJ__RunwayRepairmentState Runway repair state
---@field dynamicOperations SBJ__DynamicOperationsState Dynamic operations state
---@field isDeploymentLocked boolean Play-mode control panel deployment already submitted

---Blue side saved data structure
---@class SBJ__BlueSaveData: table
---@field ground SBJ__GroundState Ground force systems state
---@field repairRunway SBJ__RunwayRepairmentState Runway repair state
---@field iads SBJ__IADSState Integrated Air Defense System state (includes ROCC and TAAOC)
---@field air SBJ__AircraftSliceState Aircraft state
---@field gnssJamming SBJ__GNSSJammingState GNSS jamming state
---@field isDeploymentLocked boolean Play-mode control panel deployment already submitted

---Ally side saved data structure
---@class SBJ__AllySaveData: table
---@field sigint SBJ__SIGINTState Signals intelligence state

---Saved data structure for persistent state
---@class SBJ__SaveData: table
---@field red SBJ__RedSaveData Red side data
---@field blue SBJ__BlueSaveData Blue side data
---@field ally SBJ__AllySaveData Ally side data
---@field [SBJ__SideKey] SBJ__RedSaveData|SBJ__BlueSaveData|SBJ__AllySaveData


-- ============================================================================
-- Faction & Side Configuration
-- ============================================================================
-- Faction configuration related types

---Side configuration for faction settings
---@class SBJ__SideConfig: table
---@field field SBJ__SideKey Side field identifier ("red", "blue" or "ally")
---@field enemySide string Enemy side name


-- ============================================================================
-- Unit Placement & Deployment Utilities
-- ============================================================================
-- Unit placement and deployment parameters for unitGenerator and other modules

---Linear placement parameters for positioning multiple units in a line
---Input table for GameUtils.buildLocations
---@class SBJ__LinearPlacementParams: table
---@field initialLocation CMO__Location Starting position
---@field num number Number of units to place
---@field bearing number Direction angle (degrees)
---@field distance number Distance between units (nautical miles)
---@field firstDistance? number Distance for the first unit; falls back to distance

---Random units descriptor for creating multiple units at random positions
---@class SBJ__RandomUnitsDescriptor: table
---@field centerPoint CMO__Waypoint Center point for random positioning
---@field randomRadiusNm number Maximum radius from center point (nautical miles)
---@field autodetectable boolean Whether units are automatically detectable
---@field unitname string Base name for created units (random suffix will be added if useRandomSuffix is true)
---@field sideName string Side name (e.g., "China", "Taiwan", "US")
---@field unitType string Unit type (e.g., "Facility", "Ship", "Submarine", "Aircraft")
---@field count number Number of units to create
---@field dbids number[] Array of database IDs to randomly select from
---@field useRandomSuffix? boolean Whether to append random text suffix to unit names (default: true)

---Unit descriptor for creating units with specific properties
---@class SBJ__UnitDescriptor: CMO__SetUnitDescriptor
---@field cargo SBJ__CargoDescriptor[] Cargo items to load onto the unit

---Ship formation specification - defines a single ship's configuration within a formation
---Used to specify ship positioning, armament, and embarked units in naval groups
---@class SBJ__ShipFormationEntry: table
---@field dbid number Ship platform database ID
---@field unitname string Ship unit name
---@field distance number Distance from formation center (nautical miles)
---@field angle number Angle offset from formation heading (degrees)
---@field embarkedUnits? SBJ__EmbarkedUnit[] Embarked aircraft/boats
---@field loadouts? SBJ__Loadout[] Ammunition stockpile configuration

---Formation configuration for internal ship creation
---Used internally by createShipFormation() to configure ship group formations
---@class SBJ__SAGFormationParams: table
---@field centerPoint CMO__Location Formation center point coordinates
---@field heading number Formation heading angle
---@field groupName string Ship group name
---@field sideName string Side name (e.g., 'China', 'Taiwan')
---@field shipTypes SBJ__ShipFormationEntry[] Array of ship configurations to create

---@alias SBJ__AmphibShipType
---| '"type075"'
---| '"type071"'
---| '"type076"'
---| '"type072iii"'
---| '"type072a"'
---| '"type073a"'
---| '"ferry"'
---| '"barge"'
---| '"roro"'
---| '"type082"'

-- ============================================================================
-- Cargo & Logistics
-- ============================================================================
-- Cargo and logistics types for amphibiousLogistics module

---Cargo descriptor defining parameters for creating cargo units on ships
---@class SBJ__CargoDescriptor: table
---@field type number Cargo type identifier
---@field num number Quantity of cargo items to create
---@field dbid number Database ID of the cargo platform

---Cargo manifest organized by loadout configuration
---Maps a specific loadout to its associated cargo items
---@class SBJ__LoadoutCargoManifest: table
---@field loadoutId number Loadout configuration ID
---@field cargoItems table<number, SBJ__CargoDescriptor[]> Cargo items for this loadout

---Cargo transfer manifest organized by ship type
---Different ship types carry different loadout configurations
---@class SBJ__ShipTypeCargoManifest: table
---@field type075 SBJ__LoadoutCargoManifest[] Type 075 ship cargo manifests
---@field type071 SBJ__LoadoutCargoManifest[] Type 071 ship cargo manifests


-- ============================================================================
-- Airbase & Embarked Units
-- ============================================================================
-- Airbase and embarked unit configuration

---Per-DBID attrition detail for an airbase
---@class SBJ__AirbaseAttritionEntry: table
---@field dbid number Aircraft DBID
---@field expected integer Planned aircraft count
---@field current integer Current aircraft count
---@field loss integer Attrition count (expected - current)

---Per-airbase attrition summary
---@class SBJ__AirbaseAttritionBaseEntry: table
---@field baseName string Queried base name
---@field baseGUID string|nil Base GUID in deployment descriptor
---@field expectedTotal integer Planned aircraft total
---@field currentTotal integer Current aircraft total
---@field lossTotal integer Attrition total
---@field attritionPct number Attrition percentage (0-100)
---@field isDestroyed boolean Whether the airbase unit has been destroyed (entire wing loses combat capability)
---@field details SBJ__AirbaseAttritionEntry[] DBID-level attrition details

---Aggregated attrition summary for multiple airbases
---@class SBJ__AirbaseAttritionResult: table
---@field queriedBaseNames string[] Queried base names
---@field expectedTotal integer Planned aircraft total across all found bases
---@field currentTotal integer Current aircraft total across all found bases
---@field lossTotal integer Attrition total across all found bases
---@field attritionPct number Aggregated attrition percentage (0-100)
---@field bases SBJ__AirbaseAttritionBaseEntry[] Per-airbase summaries
---@field missingBases string[] Queried base names not found in deployment descriptors

-- ============================================================================
-- Naval Operations
-- ============================================================================
-- Naval operations types for shipMovement and other modules

---Departure point definition with starting coordinates and heading
---@class SBJ__DeparturePoint: table
---@field pos CMO__Location Starting coordinates
---@field heading number Initial heading angle

---Destination area definition with waypoints
---@class SBJ__DestinationArea: table
---@field area? CMO__Location[] Destination area waypoints

---Destination staging area with holding and vehicle staging zones
---Extends destination area with additional staging and holding areas
---@class SBJ__DestinationStagingArea: SBJ__DestinationArea
---@field holdingArea CMO__Waypoint[] Holding area waypoints
---@field amphibiousVehicleStagingArea CMO__Waypoint[] Amphibious vehicle staging area waypoints

---Where a ship group spawns: heading plus a literal position or reference point names
---@class SBJ__Placement: table
---@field heading number Heading at spawn (degrees)
---@field pos? CMO__Location Literal coordinate (SAG, CSG, submarines)
---@field startingPoint? string[] Reference point names of the first Type 075; the other ship rows derive from it (amphibious fleet)

---Ship group that spawns at `from` and sails to `to`; shared by fleet groups and SAGs
---@class SBJ__ShipGroup: table
---@field from SBJ__Placement Spawn placement
---@field to? table Destination, shape depends on the group kind

---Submarine descriptor for SLCM operations
---@class SBJ__SubmarineDescriptor: table
---@field name string Submarine name/identifier
---@field course CMO__Waypoint[] Submarine patrol route waypoints
---@field from SBJ__DeparturePoint Starting location with heading
---@field weaponDBID number Weapon database ID for SLCM

---Surface Action Group descriptor
---@class SBJ__SAGDescriptor: SBJ__ShipGroup
---@field groupName string Group name
---@field from SBJ__DeparturePoint Starting location
---@field to? SBJ__DestinationStagingArea Destination staging area; arrival heading is the zone heading
---@field unitMap table<string, SBJ__AirbaseDeploymentDescriptor> Unit list indexed by unit name
---@field area? string[] Operational area reference points
---@field missionName? string Mission name

---Carrier Strike Group descriptor
---@class SBJ__CSGDescriptor: table
---@field groupName string Group name
---@field from SBJ__DeparturePoint Starting location
---@field to SBJ__DestinationArea Destination area
---@field unitMap table<string, SBJ__AirbaseDeploymentDescriptor> Unit list indexed by unit name


-- ============================================================================
-- Amphibious Operations
-- ============================================================================
-- Amphibious operations types for the landingOps modules

---Three adjacent open beach lanes picked for one offload group
---@class SBJ__BeachLaneWindow: table
---@field left SBJ__BeachLaneEntry Lane of the left RORO berth
---@field barge SBJ__BeachLaneEntry Middle lane, where the barge parks
---@field right SBJ__BeachLaneEntry Lane of the right RORO berth

---One RORO berth: a beach lane beside the barge lane, with its queue of ROROs
---@class SBJ__RoroBerth: table
---@field beachLaneId string Beach lane the berth parks on
---@field queue string[] RORO GUIDs, front first; the front one offloads
---@field parkedAt? number Sim time (seconds) the front RORO reached its park point; nil while it is not parked

---One beach lane whose rally row takes the vehicles of an offload group
---@class SBJ__RallyLaneEntry: table
---@field beachLaneId string
---@field sentCount integer Vehicles sent to the rally row of this lane

---One barge and two RORO berths on three adjacent open beach lanes of one water lane
---@class SBJ__OffloadGroup: table
---@field waterLaneId string
---@field bargeLaneId string Middle beach lane of the window
---@field bargeGuid string
---@field phase SBJ__OffloadGroupPhaseType
---@field bridgeGuid? string Bridge unit; set when the phase is BRIDGED
---@field berths SBJ__RoroBerth[] Exactly 2: left lane then right lane of the barge lane
---@field activeBerth? integer Index of the berth whose front RORO holds the barge deck; nil while the deck is free
---@field rallyLanes SBJ__RallyLaneEntry[] Lanes that take vehicles in turn: left berth lane, barge lane, right berth lane

---Administrative offloading state of one zone
---@class SBJ__AdminOffloadingState: table
---@field isAborted boolean Latched when any group ship or bridge is lost
---@field groups SBJ__OffloadGroup[]
---@field finalPoints table<string, CMO__Location> End point of each barge and RORO keyed by GUID, written when the ship is moved

---Per-tick inputs shared by the admin offloading steps
---@class SBJ__AdminOffloadingContext: table
---@field adminConfig SBJ__AdminOffloadingConfig
---@field brake SBJ__BrakeConfig Brake of the barges and ROROs (config.red.amphibOps.formation.brake)
---@field routeConfig SBJ__RouteConfig
---@field zone SBJ__OperationalZoneDescriptor
---@field zoneState SBJ__ZoneState
---@field state SBJ__AdminOffloadingState
---@field currentTime number Seconds since scenario start
---@field isFastForward boolean True if barges and ROROs teleport to their park points (config.red.amphibOps.debug)
---@field lanes SBJ__LanePlanState
---@field frame SBJ__LaneFrame
---@field unitMap table<string, CMO__Unit> Group ships and bridges keyed by GUID, found at the start of the tick or assigned during it
---@field report SBJ__LogReport

---Per-tick inputs of a zone step that needs the side's ships and the time
---@class SBJ__ZoneTickParams: table
---@field ships CMO__Unit[]
---@field currentTime number Seconds since scenario start

---One cargo item extracted from a ship for offloading
---@class SBJ__CargoItem: table
---@field guid string Cargo unit GUID
---@field dbid number Cargo platform DBID
---@field name string Cargo unit name
---@field type number CMO cargo type code

---One cargo transfer from a manifest onto a platform
---@class SBJ__ShipTransferEntry: table
---@field platform string Platform type of the receiving unit (constants.PLATFORM_TYPES)
---@field configKey string Key of the receiving unit's config in the zone landing config
---@field loadoutIdx integer Loadout slot of the manifest that supplies the cargo

---Cargo transfers for the ship DBIDs that share one manifest
---@class SBJ__ShipTransferRule: table
---@field dbids number[] Ship DBIDs the spec applies to
---@field manifestKey string Key into the zone's transferManifest
---@field transfers SBJ__ShipTransferEntry[]

---Ship position calculation result for amphibious operation planning
---@class SBJ__ShipCalculationState: table
---@field locations CMO__Location[] Calculated positions for ship formation
---@field locationIndex number Current position index in the locations array
---@field dbid number Platform database ID for this ship type

---Operation zone calculation result containing all ship type positions
---Stores calculated ship formation positions for each ship type in the operation zone
---@class SBJ__OperationZoneCalculationState: table
---@field name string Operation zone name (e.g., "Taoyuan", "Penghu", "Sishu")
---@field result table<string, SBJ__ShipCalculationState> Ship type calculation results indexed by ship type name (type075, type071, type076, type072iii, type072a, type073a, ferry, roro, barge)

---Inputs for laying out every ship row of one fleet group
---@class SBJ__BuildAllShipLocationsParams
---@field startingPointMap table<string, CMO__Location>
---@field shipCounts SBJ__FleetCompositionConfig
---@field frame SBJ__LaneFrame Lane center and zone heading; ships of one type line up perpendicular to the heading
---@field formation SBJ__AmphibFormationConfig

---Per-zone state for amphibious operation phase tracking
---@class SBJ__ZoneState: table
---@field phase SBJ__AmphibiousPhaseType
---@field holdingStations table<string, CMO__Location> Fleet holding positions indexed by ship GUID, set when the fleet is sent from the staging area
---@field firstHoldingArrivalAt? number Time the first ship reached its holding position
---@field launchStations table<string, CMO__Location> LST launch stations indexed by ship GUID, set when the LSTs leave the deploy line
---@field lanes? SBJ__LanePlanState Water and beach lanes, built when mine clearing starts
---@field waterLaneLoads table<string, integer> Units routed per water lane id
---@field parkingSlots SBJ__LaneSlotsState Parking slot holders per beach lane
---@field rallySlots SBJ__LaneSlotsState Rally slot holders past the land minefield per beach lane
---@field objectiveSlots SBJ__LaneSlotsState Holders of the slots at the zone's airfield per beach lane; a holder was sent there and is never ordered again
---@field minesweepers table<string, SBJ__MinesweeperState> Type 082 progress indexed by GUID
---@field assaultStartedAt? number Amphibious assault start timestamp
---@field assaultBoats table<string, SBJ__AssaultBoatState> Assault boat pairing and progress indexed by boat GUID
---@field obstacle? SBJ__ObstacleState Beach obstacle cells, built when the boat assault begins
---@field landMinefieldDepthM? number Depth of the land minefield along the lanes, set when mine clearing starts
---@field breacherSeats table<string, SBJ__BreacherSeat[]> Breacher seats still aboard, indexed by ship GUID
---@field breachers table<string, SBJ__BreacherState> Launched breachers indexed by GUID
---@field hovercraft table<string, SBJ__HovercraftState> Routed hovercraft indexed by GUID
---@field acvWave SBJ__ACVWaveState Launched ACVs and the wave quota
---@field heliWave? SBJ__HeliWaveState Transport and escort helicopter waves, set when the boat assault begins
---@field lastCargoLoadAt? number Time of the last remaining-cargo load, set when the assault begins
---@field adminOffloading SBJ__AdminOffloadingState Barge groups and RORO queues

---ACVs of one zone and their wave quota
---@class SBJ__ACVWaveState: table
---@field guids table<string, string[]> Launched ACV GUIDs per type key (zbd05, ztd05)
---@field pausedAt table<string, number> Pause start per ACV type key; nil while releasing
---@field isFirstWaveFull boolean Latched once the first ACV wave is full or the wait timed out; hovercraft wait for it
---@field waitStartedAt? number Time hovercraft first started waiting for the first ACV wave

---Local flat frame for lane geometry
---@class SBJ__LaneFrame: table
---@field origin CMO__Location Lane center on the shore
---@field bearing number Bearing toward the shore (degrees)

---All lanes of a zone
---@class SBJ__LanePlanState: SBJ__LaneFrame
---@field waterLanes SBJ__WaterLaneEntry[] Water lanes ordered left to right (facing the shore)

---One water lane (one Type 082 / one battalion)
---@class SBJ__WaterLaneEntry: table
---@field id string Water lane id ("W1")
---@field deployPoint CMO__Location Point on the deployment line
---@field launchPoint CMO__Location L_i, point on the launch line
---@field assaultPoint CMO__Location A_i, point on the assault line
---@field beachLanes SBJ__BeachLaneEntry[] Beach lanes ordered left to right
---@field sweepCourse CMO__Waypoint[] Type 082 course: water lane then serpentine over beach lanes
---@field missionArea CMO__Location[] Sweep mission rectangle (4 corners)

---One beach lane
---@class SBJ__BeachLaneEntry: table
---@field id string Beach lane id ("W1-B2")
---@field waterLaneId string Parent water lane id
---@field assaultPoint CMO__Location A_lane, start on the assault line
---@field shorePoint CMO__Location S_lane, just off the shore
---@field endPoint CMO__Location E_lane, parking slot 1 just short of the land minefield
---@field exitPoint CMO__Location Just past the land minefield
---@field rallyPoint CMO__Location Deepest rally slot past the land minefield
---@field phase SBJ__BeachLanePhaseType
---@field breacherSlots? integer Front parking slots held for the lane's breachers, set when seats are marked
---@field obstacleStartedAt? number Time the lane's landed boat or a breacher began breaching its obstacles
---@field mineClearStartedAt? number Time a breacher began clearing the lane's land mines

---Square cell on a water or beach lane, used to find mines to remove in fast-forward
---@class SBJ__MineCell: table
---@field laneId string Water lane or beach lane id
---@field corners CMO__Location[] 4 corners

---One lane cut into mine cells
---@class SBJ__MineCorridor: table
---@field laneId string
---@field alongMin number Seaward end, meters toward shore from the lane origin
---@field alongMax number Shoreward end
---@field lateralM number Center line, meters to the right of the landing bearing
---@field halfWidthM number
---@field cellSizeM number
---@field cells SBJ__MineCell[] Seaward to shoreward

---@class SBJ__BuildLanesParams: table
---@field origin CMO__Location Lane center on the shore
---@field bearing number Bearing toward the shore (degrees)
---@field count integer Number of water lanes (Type 082 count)
---@field laterals? number[] Lateral position per water lane; omitted spaces them evenly by waterLaneSpacingM
---@field inlandDepthM number E_lane distance inland
---@field exitDepthM number Minefield exit distance inland
---@field rallyDepthM number Deepest rally slot distance inland
---@field areaMarginM number Sweep mission area margin
---@field routeConfig SBJ__RouteConfig

---One obstacle cell
---@class SBJ__ObstacleCellEntry: table
---@field corners CMO__Location[] 4 corners
---@field state SBJ__ObstacleCellStateType
---@field beachLaneId? string Beach lane that cleared this cell

---@class SBJ__ObstacleState: table
---@field cells SBJ__ObstacleCellEntry[]
---@field depthM number Depth of the obstacle area along the lanes

---Breacher seat marked aboard a ship
---@class SBJ__BreacherSeat: table
---@field beachLaneId string
---@field slot integer Front parking slot the breacher holds

---@class SBJ__BreacherState: table
---@field beachLaneId string
---@field slot integer Front parking slot the breacher holds
---@field phase SBJ__BreacherPhaseType toShore: breaching the obstacles at S_lane; toFront: at the minefield front

---Per-tick inputs of the march to the airfield, shared by every beach lane of a zone
---@class SBJ__InlandMarchContext: table
---@field zone SBJ__OperationalZoneDescriptor
---@field frame SBJ__LaneFrame
---@field acvSet table<string, true> GUIDs of the zone's ZBD-05 and ZTD-05
---@field report SBJ__LogReport
---@field centerPath? CMO__Location[]|false Zone-wide path, built on first use; false when the airfield has no reference points

---Slot holders per beach lane id, shared by ACVs and hovercraft so no two units take the same slot
---@alias SBJ__LaneSlotsState table<string, table<integer, string|false>>

---Inputs shared by the routes that enter a water lane abeam of the launch position
---@class SBJ__SideApproachParams: table
---@field lanes SBJ__LanePlanState
---@field launchPos CMO__Location Where the unit starts
---@field routeConfig SBJ__RouteConfig
---@field waterLaneLoads table<string, integer> Also used as water lane load

---@class SBJ__AssignShoreSlotParams: table
---@field lanes SBJ__LanePlanState
---@field routeConfig SBJ__RouteConfig
---@field parkingSlots SBJ__LaneSlotsState
---@field guid string Unit holding the slot

---@class SBJ__BuildRouteParams: SBJ__SideApproachParams
---@field guid string Unit taking the slot
---@field parkingSlots SBJ__LaneSlotsState Slot holders per beach lane id (shared by every unit kind)
---@field cells SBJ__ObstacleCellEntry[]|nil
---@field lanesAwaitingBreachers? table<string, true> Beach lanes closed to other units until their breachers leave the ships

---@class SBJ__BuildRouteOpts: table
---@field isFromDeployLine? boolean Prepend the water lane's deployment line point (units launched far offshore)

---One unit asking RoutePlanner for a course in a zone
---@class SBJ__CourseRequest: table
---@field guid string Unit that will hold the parking slot
---@field launchPos CMO__Location Where the unit starts
---@field routeConfig SBJ__RouteConfig

---@class SBJ__RoutePlanResult: table
---@field course CMO__Location[]
---@field waterLaneId string
---@field beachLaneId string
---@field slot integer

---@class SBJ__MinesweeperState: table
---@field waterLaneId string
---@field missionArea CMO__Location[] Sweep mission rectangle (4 corners), for the mine clearing mission
---@field finalPoint CMO__Location Last waypoint of the sweep course
---@field isDone boolean Reached the final point (and sent RTB) or was destroyed

---@class SBJ__AssaultBoatState: table
---@field shipGuid string Carrying LST
---@field beachLaneId string Paired beach lane
---@field phase SBJ__AssaultBoatPhaseType
---@field finalPoint? CMO__Location S_lane, set at launch

---@class SBJ__HovercraftState: table
---@field finalPoint CMO__Location Parking slot
---@field phase SBJ__CargoRunPhaseType

---Helicopter waves of one zone: the transport waves, the airlift batches and the attack helicopters
---@alias SBJ__AirWaveKey "transport"|"airlift"

---@class SBJ__HeliWaveState: table
---@field transport SBJ__AirWaveState Transport helicopter waves
---@field airlift? SBJ__AirWaveState Transport aircraft batches (nil = zone has no transport aircraft)
---@field attackHelis table<string, SBJ__WaveAircraftState> Attack helicopters of the zone indexed by GUID; kept across waves, removed when destroyed

---Wave progress of one group of transports. Hold only the wave in the air; a new wave replaces it
---@class SBJ__AirWaveState: table
---@field waveIndex integer Waves launched so far (0 = none yet)
---@field launchAt number Time the first wave launches
---@field waveLaunchedAt? number Time the current wave launched; drives the timeout
---@field currentWave table<string, SBJ__WaveAircraftState> Transports of the current wave indexed by GUID
---@field isWaitingLogged? boolean Latched after logging that no loaded transport is available

---Inputs of one heliWave tick
---@class SBJ__HeliWaveTick: table
---@field heliConfig SBJ__HeliWaveConfig
---@field ships CMO__Unit[]
---@field currentTime number Seconds since scenario start

---Geometry shared by every course of one air wave (helicopter or airlift)
---@class SBJ__AirWaveFlightContext: table
---@field frame SBJ__LaneFrame Lane frame; wings are lateral offsets from its center line
---@field center CMO__Location Center of the air landing zone
---@field heliConfig SBJ__HeliWaveConfig
---@field flightPath SBJ__HeliFlightPathConfig

---Build one wing's course of an air wave from its start position
---@alias SBJ__AirWaveCourseBuilder fun(flightCtx: SBJ__AirWaveFlightContext, startPos: CMO__Location, wing: SBJ__HeliWingType): CMO__Waypoint[]

---One wave to launch from a group of ready aircraft
---@class SBJ__AirWaveLaunch: table
---@field aircraft CMO__Unit[] Ready aircraft to pick the wave from
---@field size integer Aircraft per wave
---@field role SBJ__HeliRoleType
---@field courseOf fun(aircraft: CMO__Unit, wing: SBJ__HeliWingType): CMO__Waypoint[]
---@field holdReason string HOLD reason logged while no aircraft is ready

---One aircraft of the current wave (transport helicopter, attack helicopter or transport aircraft)
---@class SBJ__WaveAircraftState: table
---@field role SBJ__HeliRoleType
---@field wing SBJ__HeliWingType
---@field phase SBJ__HeliPhaseType
---@field landingPoint CMO__Location Where this helicopter lands (transport) or joins the CAS mission nearby (attack)

---Amphibious operations state: all amphibious operations
---@class SBJ__AmphibOpsState: table
---@field zoneStates table<string, SBJ__ZoneState> Per-zone state indexed by zone name
---@field calculationResult table<string, SBJ__OperationZoneCalculationState> Operation zone calculation results indexed by zone name
---@field fireSupportOnHold? boolean Whether SRBM fire-support strikes are on hold for ammo conservation; set true when ammo low and not all zones arrived, cleared once all zones reach staging

---ACV type picked for a zone
---@class SBJ__ACVType: table
---@field name string Unit name
---@field dbid number Database ID
---@field key string Key in the ACV config

---Number of ACVs to launch of one type
---@class SBJ__ACVAllocation: table
---@field acvType SBJ__ACVType
---@field count number ACVs to launch

---Inputs for MineClearing buildLaterals
---@class SBJ__BuildLateralsParams: table
---@field frame SBJ__LaneFrame
---@field ships CMO__SideUnit[]
---@field count integer Number of water lanes wanted
---@field routeConfig SBJ__RouteConfig

---Inputs for ShipMovement moveLSTToLaunchStation
---@class SBJ__MoveLSTToLaunchStationParams: table
---@field frame SBJ__LaneFrame
---@field shiftM number Meters toward shore applied to the whole formation
---@field stations table<string, CMO__Location> Launch station per LST GUID, filled as each LST is moved

---Inputs for LaneGeometry isStepRangeValid
---@class SBJ__IsStepRangeValidParams: table
---@field first integer Index of the first value
---@field last integer Index of the last value
---@field minM number Smallest allowed step
---@field maxM number Largest allowed step

---Inputs for LaneGeometry buildMineCorridor
---@class SBJ__BuildMineCorridorParams: table
---@field laneId string
---@field a CMO__Location Seaward end of the strip
---@field b CMO__Location Shoreward end of the strip
---@field cellSizeM number

---Station of an LST in the lane frame
---@class SBJ__LSTStation: table
---@field unit CMO__Unit
---@field alongM number Meters along the shore-normal axis
---@field lateralM number Meters along the shore

---Landing ship that carries assault boats
---@class SBJ__BoatCarrier: table
---@field guid string Ship GUID
---@field lateral number Meters along the shore
---@field boats string[] Assault boat GUIDs

---Assault boat chosen for a water lane
---@class SBJ__BoatPick: table
---@field boatGuid string
---@field shipGuid string
---@field lateral number Meters along the shore

---Landing mission descriptor for amphibious operations
---@class SBJ__LandingMissionDescriptor: table
---@field name string Mission name
---@field loadoutId number Loadout configuration ID
---@field unitCount integer Number of units
---@field startTime? number Mission start time; unused by helicopter waves

---Air Cushion Vehicle deployment configuration
---@class SBJ__ACVDescriptor: table
---@field capacity table<string, integer> Alive ACV cap per type key (zbd05, ztd05); sized to the zone's landing force
---@field destination CMO__Waypoint[] Destination waypoints
---@field area string[] Staging area reference points

---Amphibious landing platform base descriptor
---Common configuration for platforms that conduct landing missions with cargo transfer
---@class SBJ__CargoLandingPlatformDescriptor: table
---@field dbid number Platform database ID
---@field zone string[] Landing zone reference points
---@field transferManifest SBJ__ShipTypeCargoManifest Cargo transfer manifest by ship type

---Landing craft mission configuration for boat-based amphibious landings
---@class SBJ__HovercraftMissionDescriptor: SBJ__CargoLandingPlatformDescriptor

---Transport helicopter configuration for air assault operations
---@class SBJ__TransportHelicopterDescriptor: SBJ__CargoLandingPlatformDescriptor

---Attack helicopter mission configuration for close air support
---No cargo transfer capability
---@class SBJ__AttackHelicopterDescriptor: table
---@field dbid number Attack helicopter platform database ID
---@field zone string[] CAS area reference points

---Transport aircraft configuration for airlift operations
---Defines transport aircraft deployment from airbases for airborne assault missions
---@class SBJ__TransportAircraftDescriptor: table
---@field name string Airbase name where transport aircraft are stationed
---@field guid string Airbase GUID reference
---@field dbid number Transport aircraft platform database ID
---@field cargoItemsForTransfer SBJ__LoadoutCargoManifest[] Cargo manifest for airlift operations

---Landing Ship Tank movement configuration
---Defines LST approach to beach
---@class SBJ__LSTMovementDescriptor: table
---@field speed number LST transit speed (knots)

---@class SBJ__SweeperDescriptor: table
---@field missionName string
---@field settings CMO__Mission

---Operational zone descriptor for amphibious operations
---Defines one landing zone: its fleet and SAGs, plus holding areas, air and landing setup
---@class SBJ__OperationalZoneDescriptor: table
---@field name string Operational zone name (e.g., "Taoyuan", "Sishu", "Penghu")
---@field heading number Approach bearing toward the shore (degrees); lane, LST, ACV and SAG bearings derive from it
---@field fleet SBJ__FleetDescriptor Ship groups leaving for and holding in this zone
---@field sags SBJ__SAGDescriptor[] Surface Action Groups assigned to this zone
---@field movement SBJ__ZoneMovement Home base and holding areas
---@field air SBJ__ZoneAir Air landing and air support
---@field landing SBJ__ZoneLanding Landing craft, vehicles and beach setup

---Fleet movement setup of a zone: home base and where the fleet waits
---@class SBJ__ZoneMovement: table
---@field baseGUID string Home base GUID for embarked units
---@field holdingAreas SBJ__ZoneHoldingLayout Where the fleet waits before the assault

---Waiting areas of a zone's fleet (docs/landingOps/assaultTimeline.md)
---@class SBJ__ZoneHoldingLayout: table
---@field mothership string[] Mothership area (登陸母艦乘載區): Type 075/076/071 reference points
---@field deployLine string[] Deploy line (登陸艦艇展開線): other landing ships' reference points

---Air landing and air support of a zone
---@class SBJ__ZoneAir: table
---@field contactThreshold integer Contact threshold for amphibious assault in air landing zone
---@field transportAircraft? SBJ__TransportAircraftDescriptor Land-based transport aircraft airlifted when the zone leaves WAITING_ARRIVAL (nil = none)
---@field reconTemplate? string Key of config.red.recon.templates queued when the zone leaves WAITING_ARRIVAL (nil = none)
---@field transportHelicopter SBJ__TransportHelicopterDescriptor Transport helicopter configuration
---@field attackHelicopter SBJ__AttackHelicopterDescriptor Attack helicopter configuration

---Landing craft, vehicles and beach setup of a zone
---@class SBJ__ZoneLanding: table
---@field hovercraft SBJ__HovercraftMissionDescriptor Landing craft configuration
---@field lst SBJ__LSTMovementDescriptor LST movement configuration
---@field acv SBJ__ACVDescriptor Amphibious combat vehicle configuration
---@field beachheadVehicles integer Landed ZBD-05 + ZTD-05 in the zone needed to count as a secured beachhead (force size differs per zone)
---@field laneCenter string[] Reference point name of the lane center on the shore (one point)
---@field obstacleArea string[] Beach obstacle polygon reference point names (BLUE side)
---@field landMinefieldArea string[] Land minefield polygon behind the obstacle area, reference point names (BLUE side)
---@field inlandRoute? string[] RED reference point names in march order between the rally row and the airfield (air.transportHelicopter.zone); nil or empty = straight line
---@field minefield SBJ__MinefieldDescriptor BLUE offshore minefield the zone's sweepers clear
---@field sweeper SBJ__SweeperDescriptor

---Formation settings for amphibious operation layouts
---Defines spacing and movement parameters for amphibious assault ship formations
---Used internally for calculating ship positions during landing operations
---@class SBJ__AmphibFormationConfig: table
---@field deployLineSetbackNm number Nautical miles from the mothership area to the deploy line
---@field horizontalDistanceNm number Horizontal spacing between ships in formation
---@field verticalDistanceNm number Vertical spacing between ships in formation
---@field rowBearingOffset number Degrees between the zone heading and the direction ships of one type line up along
---@field shipSpeedKt number Ship movement speed (knots)
---@field brake SBJ__BrakeConfig Brake of every big ship (fleet, LST, barge, RORO, SAG) before its final point
---@field holding SBJ__HoldingConfig Holding-area arrival check

---Where a moving ship or boat slows down before its final point, so it stops within the arrival range
---@class SBJ__BrakeConfig: table
---@field distanceNm number Distance before the final point where the unit starts to slow down
---@field speedKt number Speed from the brake point to the final point (knots)

---@class SBJ__LegMoveOpts: table
---@field speedKt? number Manual speed (knots); the current speed stays when nil
---@field brake? SBJ__BrakeConfig Slow down before the final point; no brake point when nil
---@field isTeleport? boolean Jump to the final point instead of sailing there (debug fast-forward)

---@class SBJ__HoldingConfig: table
---@field arrivalNm number Distance to its holding position that counts as a ship arrived
---@field timeoutSec number Seconds after the first ship arrives before the fleet goes without the stragglers

---@class SBJ__AssaultBoatConfig: table
---@field speedKt number Assault boat manual speed (knots)
---@field brake SBJ__BrakeConfig Brake before S_lane
---@field arrivalNm number Distance to S_lane that counts as an assault boat landed

---@class SBJ__HovercraftConfig: table
---@field speedKt number Hovercraft manual speed (knots)
---@field brake SBJ__BrakeConfig Brake before the parking slot

---Fleet composition configuration for amphibious operations
---Defines the number of ships by type for amphibious assault fleets
---@class SBJ__FleetCompositionConfig: table
---@field type075 integer Number of Type 075 amphibious assault ships
---@field type071 integer Number of Type 071 amphibious transport docks
---@field type076 integer Number of Type 076 amphibious assault ships
---@field type072iii integer Number of Type 072III landing ships
---@field type072a integer Number of Type 072A landing ships
---@field type073a integer Number of Type 073A landing craft
---@field ferry integer Number of ferries
---@field roro integer Number of roll-on/roll-off ships
---@field barge integer Number of barges
---@field type082 integer

---Fleet group destination: the Type 075 reference point the other ship rows hold relative to
---@class SBJ__FleetDestination: table
---@field startingPoint string[] Reference point names of the first Type 075 holding position

---One fleet group: ships spawn at `from`, sail to `to`, composition in `shipCounts`
---Several groups may land in the same zone
---@class SBJ__FleetGroup: SBJ__ShipGroup
---@field from SBJ__Placement Spawn placement
---@field to SBJ__FleetDestination Holding placement
---@field shipCounts SBJ__FleetCompositionConfig Ship quantity configuration

---Amphibious fleet descriptor
---Unit naming and ship groups of one zone
---Used for scenario initialization and deployment planning
---@class SBJ__FleetDescriptor: table
---@field names string[] Unit name array
---@field stagingArea string[] Staging area reference points; ships inside belong to this zone
---@field groups SBJ__FleetGroup[] Ship groups

---Live-test shortcuts for the amphibious flow
---@class SBJ__AmphibDebugConfig: table
---@field enabled boolean Master switch; false disables every shortcut
---@field startPhase? SBJ__AmphibiousPhaseType Phase to start testing at; earlier phases are fast-forwarded. nil fast-forwards all phases
---@field teleportLanding boolean Hovercraft and ACVs teleport to their parking slot instead of sailing

---Ship definition created for each fleet group
---@class SBJ__AmphibShipDescriptor: table
---@field dbid number Platform database ID
---@field name string Unit name
---@field cargo? SBJ__CargoDescriptor[] Manifest loaded aboard
---@field embarkedUnits? SBJ__EmbarkedUnit[] Aircraft and boats carried aboard

---Amphibious Operations system configuration
---Comprehensive configuration for amphibious assault operations including
---cargo manifests, ship layouts, operational zones, and mission timing
---@class SBJ__AmphibOpsConfig: table
---@field debug SBJ__AmphibDebugConfig Live-test shortcuts
---@field periodSec number Check interval in seconds
---@field formation SBJ__AmphibFormationConfig Ship formation layout configuration
---@field route SBJ__RouteConfig Lane layout and routing through swept lanes
---@field seaMine SBJ__SeaMineConfig Offshore minefield clearing by Type 082
---@field breachPassDepthM number Depth one breach pass opens through the obstacles or the land minefield (m)
---@field obstacle SBJ__ObstacleConfig Beach obstacle settings
---@field landMine SBJ__LandMineConfig Land minefield and breacher settings
---@field assaultBoat SBJ__AssaultBoatConfig Assault boat speeds and landing check
---@field hovercraft SBJ__HovercraftConfig Hovercraft settings
---@field acvWave SBJ__ACVWaveConfig ACV wave limits
---@field heliWave SBJ__HeliWaveConfig Helicopter waves and airlift batches
---@field adminOffloading SBJ__AdminOffloadingConfig RORO and barge offloading
---@field fireSupport SBJ__AmphibFireSupportConfig SRBM hold and SAG airlanding fire
---@field cargo table<string, SBJ__CargoDescriptor[]> Cargo manifest by ship type
---@field ships table<SBJ__AmphibShipType, SBJ__AmphibShipDescriptor> Ship definitions by ship type
---@field transferCargo table<string, SBJ__CargoDescriptor[]> Transfer cargo groups
---@field zones SBJ__OperationalZoneDescriptor[] Operation zone descriptors (fleet, SAGs and landing setup per zone)

---@class SBJ__AdminOffloadingConfig: table
---@field roroBatchSize integer Vehicles a RORO unloads per tick
---@field bargeStandoffM number Barge park distance offshore on its beach lane, also the first RORO berth slot (m)
---@field bridgeStandoffM number Bridge distance offshore on the barge beach lane (m)
---@field roroQueueSpacingM number Spacing between queued ROROs on one berth lane (m)
---@field shipArrivalNm number A ship counts as parked when closer than this to its park point (nm)

---@class SBJ__AmphibFireSupportConfig: table
---@field srbmHoldAmmoPct number SRBM total-ammo % below which recon-driven SRBM strikes (consumesSRBM mappings) are held until all zones reach staging waters
---@field airlandingShotQty number Total shots a SAG fires at the airlanding zone contacts, split among them
---@field sagStationNm number A Type 052D fires once closer than this to the last waypoint of its SAG's staging route (nm)

---Lane layout and routing settings (distances measured from the lane center on the shore)
---@class SBJ__RouteConfig: table
---@field deployLineNm number Deployment line distance offshore (water lane start)
---@field launchLineNm number Launch line distance offshore (L_i)
---@field assaultLineNm number Assault line distance offshore (A_i, A_lane)
---@field launchStationNearNm number Inner edge of the LST station band, distance offshore
---@field launchStationFarNm number Outer edge of the LST station band, distance offshore
---@field waterLaneSpacingM number Spacing between adjacent water lanes; fallback when the ship gaps give no valid lanes
---@field waterLaneMinSpacingM number Narrowest ship gap that can hold a water lane, and narrowest spacing between lanes
---@field waterLaneMaxSpacingM number Widest spacing between adjacent water lanes
---@field beachLaneOffsetsM number[] Beach lane lateral offsets from their water lane, ascending
---@field shoreStandoffM number S_lane distance offshore
---@field columnSpacingM number Spacing between queue entry points along the water lane
---@field queueDepth integer Number of queue entry points per water lane
---@field queueSpacingM number Spacing between parking slots inside a beach lane
---@field laneTieNm number Distance difference treated as a tie when choosing a water lane
---@field laneTieM number Sideways distance treated as a tie when a unit released beside the lanes picks a water lane
---@field arrivalNm number Distance to the final waypoint that counts as arrived

---@class SBJ__SeaMineConfig: table
---@field areaMarginM number Extra width of the sweep mission area beyond the outermost beach lane
---@field cellSizeM number Fast-forward mine cell edge length
---@field sweepSpeedKt number Sweeper speed from the second point of the serpentine sweep course, in knots
---@field transitSpeedKt number Sweeper speed to the start of the sweep course, in knots
---@field brake SBJ__BrakeConfig Brake before the end of the sweep course

---BLUE offshore minefield in front of a zone's beach
---@class SBJ__MinefieldDescriptor: table
---@field area string[] BLUE-side reference point names; empty skips this minefield
---@field number integer Number of mines
---@field delay number CMO arming delay

---@class SBJ__HeliWaveConfig: table
---@field waveTimeoutSec number A wave or airlift batch still in the air after this long counts as finished
---@field cargoReloadSec number Seconds between transfers of the remaining cargo while an airlanding mission runs
---@field flightPath SBJ__HeliFlightPathConfig Wing course geometry shared by helicopters and airlift
---@field transport SBJ__HeliTransportConfig Transport helicopter waves
---@field attack SBJ__HeliAttackConfig Attack helicopters sent with the waves
---@field airlift SBJ__AirliftConfig Fixed-wing transport batches

---@class SBJ__HeliFlightPathConfig: table
---@field wingOffsetM number Lateral distance of each wing from the lane center line
---@field inlandEntryM number Distance inland where a wing turns toward its landing point
---@field landingSpreadM number Lateral offset of each wing's landing point from the landing zone center

---@class SBJ__HeliTransportConfig: table
---@field waveSize integer Transport helicopters per wave
---@field cruiseSpeedKt number Cruise speed used to work back the launch time from the boat arrival
---@field cruiseAltitudeM number Altitude the helicopters fly at after launch
---@field arrivalNm number Distance to the landing point that counts as arrived

---@class SBJ__HeliAttackConfig: table
---@field count integer Attack helicopters kept per zone, assigned or on the way
---@field casAssignNm number Distance to the landing point where an attack helicopter joins the CAS mission

---@class SBJ__AirliftConfig: table
---@field batchSize integer Transport aircraft per batch
---@field delaySec number Seconds later than the boats a batch reaches the landing points
---@field cruiseSpeedKt number Cruise speed used to work back the launch time
---@field cruiseAltitudeM number Altitude the aircraft fly at after launch
---@field arrivalNm number Distance to the landing point that counts as arrived

---@class SBJ__ObstacleConfig: table
---@field cellSizeM number Obstacle cell edge length
---@field clearSec number Seconds per breach pass through the obstacles

---@class SBJ__LandMineConfig: table
---@field breachersPerLane integer Breacher ZBD-05s marked aboard per beach lane
---@field clearSec number Seconds per breach pass a breacher waits at the minefield front
---@field frontStandoffM number Distance from E_lane to the minefield front
---@field exitMarginM number Distance from the minefield back edge to the rally row

---@class SBJ__ACVWaveConfig: table
---@field launchBatchSize integer ACVs released per launch call
---@field spacingNm number Lateral spacing between ACVs released from a ship or offloaded from a RORO
---@field lossRatio number Resume when alive drops below capacity * (1 - lossRatio)
---@field holdSec number Resume when paused longer than this
---@field hovercraftWaitSec number Hovercraft stop waiting for the first ACV wave after this many seconds
---@field shipArrivalNm number A ship releases ACVs only when closer than this to its launch station (nm)

---Land-Attack Cruise Missile state: LACM operations
---@class SBJ__LACMState: table
---@field isOnStation boolean Whether the CSG has reached its launch station; never cleared
---@field hasLaunched boolean Whether the salvo has already been fired

-- ============================================================================
-- Air Operations & Missions
-- ============================================================================
-- Air operations and mission types for assignMission and other modules

---Mission creation parameters for CMO API
---Maps directly to ScenEdit_AddMission parameters
---@class SBJ__MissionCreationParams: table
---@field name string The name of the mission
---@field side? string The side of the mission
---@field type string The type of the mission
---@field opts CMO__MissionOpts The options for the mission

---Mission deployment descriptor for air operations
---Complete mission deployment configuration including base, units, weapons, and timing
---@class SBJ__MissionDeploymentDescriptor: table
---@field baseGUID string The GUID of the base to use for the mission (resolved after validation)
---@field baseGUIDCandidates? string[] Fallback bases tried in order when the primary base lacks aircraft of unitDBID; validator narrows to a single resolved baseGUID before persisting
---@field missionCreationParams SBJ__MissionCreationParams The parameters for the mission
---@field unitCount integer The number of units to assign to the mission
---@field weaponDBID number The weapon DBID to use for the mission
---@field unitDBID number The unit DBID to use for the mission
---@field loadoutID? number The loadout ID to filter by, 0 for any loadout
---@field startTime? string The start time of the mission
---@field endTime? string The end time of the mission
---@field timeOnStation? string The time on station
---@field emcon string The EMCON settings for the mission

---Calculated timestamps for one air package role
---@class SBJ__RoleTiming: table
---@field startTime number Conservative planned takeoff timestamp
---@field timeOnStation? number CMO time-on-station timestamp
---@field endTime number Mission end timestamp

---Tanker deployment descriptor supporting multiple tanker missions
---@class SBJ__TankerMissionDeploymentDescriptor: SBJ__MissionDeploymentDescriptor
---@field missionCreationParams SBJ__MissionCreationParams[] One entry per tanker mission; unitCount splits evenly across them

---Air operations state managing air tasking orders and aircraft status
---@class SBJ__AirOperationsState: table
---@field enabled boolean Whether air operations system is activated
---@field airTaskingOrder table<string, SBJ__Wave> Air Tasking Order waves indexed by wave name


-- ============================================================================
-- Launcher & TEL Systems
-- ============================================================================
-- Launcher and Transporter-Erector-Launcher (TEL) systems for launcher module

---Area creation parameters for GameUtils.createArea
---@class SBJ__AreaParams: table
---@field side string Side name
---@field shape string Area shape ("circle" or "square")
---@field distance number Distance from center to each vertex (nautical miles)
---@field name? string Area name (default: "RP")
---@field bearOffset? number Bearing offset in degrees for square areas (default: 0)

---Position definition with course and area reference points
---@class SBJ__Position: table
---@field course CMO__Waypoint[] Waypoints to area
---@field area string[] Area reference points, e.g., {"rp-100","rp-101","rp-102","rp-103","rp-104"}

---@class SBJ__PositionType: table

---Operational area definition with multiple tactical position types
---Defines fire positions, hide areas, and reload locations for TEL operations
---@class SBJ__OperationalArea: table
---@field FP SBJ__Position[] Fire Points
---@field HA SBJ__Position[] Hide Areas
---@field ATP SBJ__Position[] Ammunition Transfer Points
---@field RL SBJ__Position[] Reload Points
---@field mask {area: string[]} Mask area reference points
---@field name? string Area name
---@field uShapeVertices? CMO__Location[] U shape vertices
---@field warehousePoints? CMO__Location[] Warehouse points
---@field WHRL? SBJ__Position[] Warehouse-hide-reload loop path
---@field [SBJ__PositionType] SBJ__Position[]

---One battery: a launcher, its transloader and its canister stock, joined by config links
---The descriptors are config tables and are never written to. `operationalArea` is where the battery
---is built: the saved (or, before the first deploy, config) area for deploySide, the drawn area for a control panel deploy.
---@class SBJ__Battery: table
---@field missileSystemType string Missile system type key (constants.MISSILE_SYSTEM_TYPES)
---@field launcher SBJ__LauncherDescriptor
---@field transloader SBJ__TransloaderDescriptor Reached by launcher.transloader
---@field canisterStock SBJ__CanisterStockDescriptor Reached by transloader.canisterStock
---@field operationalArea SBJ__OperationalArea Area the launcher and transloader are built in

---What config builds for one canister stock
---@class SBJ__CanisterStockDescriptor: table
---@field name string Unit name
---@field weaponCountCurrent number Starting missile count
---@field weaponCountDefault number Full missile count

---What config builds for one transloader
---@class SBJ__TransloaderDescriptor: table
---@field name string Group name
---@field state missileUnitPosture Starting state
---@field operationalArea SBJ__OperationalArea Starting operational area
---@field weaponCountCurrent number Starting missile count
---@field weaponCountDefault number Full missile count
---@field unitCount number Number of vehicles in this transloader
---@field canisterStock string Associated canister stock unit name for this transloader
---@field launcher string Associated launcher name for this transloader

---What config builds for one launcher
---@class SBJ__LauncherDescriptor: table
---@field name string Group name
---@field state missileUnitPosture Starting state
---@field operationalArea SBJ__OperationalArea Starting operational area
---@field weaponDBID number|number[] The weapon database ID(s) to use for the launcher
---@field ammoThreshold number Ammo percentage at or below which the launcher counts as low on ammo
---@field transloader string The transloader name associated with this launcher
---@field msg string The status message to display for the launcher
---@field dbid number The launcher database ID
---@field missileSystem string Missile system designation (e.g. "HF-3")
---@field mountDescriptors? {dbid:number, mountCount:integer}[] Mount DBIDs and counts on the launcher

---What changes at runtime for one canister stock; everything else is read from its descriptor by name
---@class SBJ__CanisterStockState: table
---@field name string Unit name, the key of its descriptor
---@field weaponCountCurrent number Missiles left

---What changes at runtime for one transloader; everything else is read from its descriptor by name
---@class SBJ__TransloaderState: table
---@field name string Group name, the key of its descriptor
---@field state missileUnitPosture Current state
---@field operationalArea SBJ__OperationalArea Where the battery is deployed now
---@field weaponCountCurrent number Missiles carried
---@field reloadStartTime number|nil Reload operation start timestamp, nil if not currently reloading
---@field destination string|nil Position type (constants.POSITION_TYPES) of its last move order; nil until it is first sent somewhere

---What changes at runtime for one launcher; everything else is read from its descriptor by name
---@class SBJ__LauncherState: table
---@field name string Group name, the key of its descriptor
---@field state missileUnitPosture Current state
---@field operationalArea SBJ__OperationalArea Where the battery is deployed now
---@field reloadStartTime number|nil Reload operation start timestamp, nil if not currently reloading
---@field stowStartTime number|nil Stowing start timestamp, nil if not currently stowing
---@field destination string|nil Position type (constants.POSITION_TYPES) of its last move order; nil until it is first sent somewhere

---Missile system runtime state data structure
---Contains the missile system name, runtime status, and all system components
---@class SBJ__MissileSystemState: table
---@field name string Missile system identifier
---@field enabled boolean Whether the weapon system is currently active
---@field launchers table<string, SBJ__LauncherState> Launchers indexed by GUID for attack operations
---@field transloaders table<string, SBJ__TransloaderState> Transloaders indexed by GUID for ammunition replenishment
---@field canisterStocks table<string, SBJ__CanisterStockState> Canister stock units indexed by unit name
---@field test? table Test data structure

---Ammunition subtotal with current/max counts and usage percentage
---@class SBJ__AmmoSubtotalEntry: table
---@field current number Current ammunition count
---@field max number Maximum ammunition count
---@field percentage integer Usage percentage (current/max * 100), rounded to nearest integer; 0 when max is 0

---Ammunition inventory report aggregating launcher/transloader/canister stock subtotals and overall total
---@class SBJ__AmmoInventoryResult: table
---@field launcher SBJ__AmmoSubtotalEntry Launchers total (queried from live game state)
---@field transloader SBJ__AmmoSubtotalEntry Transloaders total (sum of state weaponCountCurrent/weaponCountDefault)
---@field canisterStock SBJ__AmmoSubtotalEntry Canister stocks total (sum of state weaponCountCurrent/weaponCountDefault)
---@field total SBJ__AmmoSubtotalEntry Combined total across launcher + transloader + canister stock

---Ground state base - common missile systems for all ground operations
---@class SBJ__GroundState: table
---@field enabled boolean Whether ground force systems are activated
---@field missileSystemTypes table<string, SBJ__MissileSystemState> Missile system runtime state by type

---Ground state with fire support - for strike operations (China/Taiwan)
---Extends base state with dynamic fire support execution matrices
---@class SBJ__StrikingGroundState: SBJ__GroundState
---@field fireSupportPlan table<string, SBJ__FireSupportExecutionMatrix> Fire Support Plan execution matrices (always initialized)

---Optional unit property overrides for ground units
---Passing nil applies every default
---@class SBJ__SetUnitPropertiesOpts: table
---@field throttle? string Throttle setting (default: 'Stop')
---@field speed? number|"OFF" Speed (default: 0); "OFF" releases manual speed
---@field course? CMO__Waypoint[] Waypoints
---@field holdPosition? boolean Whether to hold position (default: true)
---@field wcs? integer Weapon control status: 1=Free, 2=Hold
---@field formation? CMO__FormationGroup Formation settings

---Required input for GameUtils.setUnitEntersAreaEvent
---@class SBJ__UnitEntersAreaEventParams: table
---@field name string Event name (must be unique within the scenario)
---@field mode string Operation mode: 'add', 'update' or 'remove'
---@field filter? table Unit filter criteria (e.g. side name, unit type)
---@field area? table Reference point area defining the trigger zone
---@field script? string Lua script executed when the event triggers

---Optional settings for GameUtils.setUnitEntersAreaEvent
---Passing nil applies every default
---@class SBJ__UnitEntersAreaEventOpts: table
---@field exit? boolean Trigger on EXIT instead of ENTER (default: false)
---@field isRepeatable? boolean Whether the event can trigger more than once (default: false)
---@field isActive? boolean Whether the event is active immediately (default: true)

---Required input for GameUtils.tryAddUnit
---@class SBJ__TryAddUnitParams: table
---@field side string Side that owns the unit
---@field name string Unique name for the unit to be created
---@field pos CMO__Location Center point for unit placement
---@field randomRadiusNm number Maximum distance in nautical miles from the center point; 0 places the unit exactly at pos
---@field unitDBID integer CMO platform DBID of the unit type to create

---Optional settings for GameUtils.tryAddUnit
---Passing nil applies every default
---@class SBJ__TryAddUnitOpts: table
---@field maxAttempts? integer Maximum placement attempts before giving up (default: 50)

---Required input for AssignMission.assignEmbarkedUnitToStrikeMission
---@class SBJ__AssignEmbarkedUnitParams: table
---@field baseGUID string GUID of the unit carrying the embarked aircraft
---@field unitCount integer Number of units to assign to the mission
---@field weaponDBID number Weapon DBID to filter by, or 0 for any weapon
---@field unitDBID? number Unit DBID to filter by, or nil for any unit
---@field missionName string Name of the mission to assign units to

---Optional settings for AssignMission.assignEmbarkedUnitToStrikeMission
---Passing nil applies every default
---@class SBJ__AssignEmbarkedUnitOpts: table
---@field isEscort? boolean Whether the mission is an escort mission (default: false)

---Optional settings for GameUtils.createMission
---Passing nil applies every default
---@class SBJ__CreateMissionOpts: table
---@field emcon? string EMCON settings string applied to the mission

---Required input for TargetingProcess.processTargets
---@class SBJ__ProcessTargetsParams: table
---@field contacts CMO__Contact[] Available sensor contacts
---@field targetConfig SBJ__TargetTemplate Target configuration (from taskTemplate.target or packageData.target)

---Optional settings for TargetingProcess.processTargets
---Passing nil applies every default
---@class SBJ__ProcessTargetsOpts: table
---@field isFirstWave? boolean Whether this is the first wave (default: false)

---@class SBJ__NewOperationParams: table
---@field name string Template name
---@field templateEntries SBJ__PackageTemplate[]|SBJ__FireSupportTaskTemplate[]
---@field isFirstWave boolean
---@field strikeInterval number

---@class SBJ__DynamicPlanTickContext: table
---@field contacts CMO__Contact[]
---@field builder SBJ__DynamicBuilder

---@class SBJ__ResolveDestroyedUAVOutcomeOpts: table
---@field isEndTimeReached? boolean Whether endTime was reached before destruction (default: false)

---@class SBJ__ScheduleRowOpts: table
---@field isGenerated? boolean Whether the plan was generated from recon (default: false)

---One path that sends a battery unit somewhere: where, how, and what the log calls it
---@class SBJ__MoveOrder: table
---@field action string Log action of this path
---@field positionType string Position type logged on failure (constants.POSITION_TYPES)
---@field positionKeys string[] Operational area fields tried in order; the first one defined is used
---@field absentReason? string Fail reason when none of positionKeys is defined; without it an absent area counts as empty
---@field wcs? integer Weapon control status set with the move; nil leaves doctrine untouched
---@field useLastCourse? boolean Send only the last waypoint of the chosen course

---One reload command of a missileSystem reload plan
---@class SBJ__ReloadEntry: table
---@field guid string Group member that takes the missiles
---@field side string Side of that member
---@field weaponDBID number Weapon loaded
---@field number integer Missiles loaded

---Reloads a launcher's group takes from its transloader, worked out before any is written
---@class SBJ__ReloadPlan: table
---@field entries SBJ__ReloadEntry[] Commands in load order
---@field count integer Missiles the entries load in total; never more than the stock the plan was built with

---Per-run mode shared by every unit handled in one missileSystem run
---@class SBJ__MissileRunContext: table
---@field isAuto boolean Whether the run is automatic (computer-controlled side)

---Per-run settings shared by every unit of one missile system in a reload cycle
---@class SBJ__CycleRunContext: SBJ__MissileRunContext
---@field stowTimeSec number Stow countdown length in seconds
---@field reloadTimeSec number Reload and transload length in seconds
---@field shouldStayDeployed boolean Whether the system returns to FP instead of HA after a reload (SAM)

---Side-specific switches shared by every system in one UnitEntersArea event
---@class SBJ__ArrivalRunContext: SBJ__MissileRunContext
---@field hideOnEnterHA boolean Whether entering HA should force hide flow
---@field hideTransloaderOnRLNoMeeting boolean Whether RL no-meeting fallback may hide transloader

---Input parameters for missileSystem UnitEntersArea event handling
---@class SBJ__ArrivalParams: table
---@field missileSystemConfigMap table<string, SBJ__MissileSystemConfig> The unit's side config by system type
---@field groundState SBJ__GroundState The unit's side ground state
---@field unit CMO__Unit Unit that triggered UnitEntersArea
---@field event CMO__Event Event payload from CMO
---@field contacts? CMO__Contact[] Current side contacts used for drop-contact handling
---@field runCtx SBJ__ArrivalRunContext Side-specific switches for this event

---Names one launcher of a missile system
---@class SBJ__LauncherParams: table
---@field missileSystemType string Missile system name in any case (e.g., "SRBM", "srbm")
---@field launcherName string

---Input parameters for MissileSystem.evaluateReadiness
---@class SBJ__EvaluateReadinessParams: SBJ__LauncherParams
---@field getUnit fun(name: string): CMO__Unit|nil Called only when the unit has a runtime state and a config descriptor

---A launcher and its transloader, both tracked and both in the game
---Meeting.resolveReloadPair returns nil rather than a pair with a missing member, so no field is optional.
---@class SBJ__ReloadPair: table
---@field launcherState SBJ__LauncherState
---@field launcher CMO__Unit
---@field transloaderState SBJ__TransloaderState
---@field transloader CMO__Unit
---@field isTriggeredByLauncher boolean Whether the pair was resolved from the launcher rather than the transloader
---@field isLauncherLowAmmo fun(): boolean Reads CMO: whether the launcher is at or below its ammo threshold
---@field isInSameReloadArea fun(): boolean Reads CMO: whether both stand in one RL zone of the launcher's operational area
---@field hasCanisterStockAmmo fun(): boolean Reads CMO: whether the transloader's canister stock is in the game with missiles left (true when it has no state)
---@field buildReload fun(): SBJ__ReloadPlan Reads CMO once: the reload the launcher's group would take from the transloader's stock

---What every step of a missileSystem UnitEntersArea event may read; steps never write it
---@class SBJ__ArrivalContext: table
---@field systemConfig SBJ__MissileSystemConfig Config of the missile system that tracks the unit
---@field systemState SBJ__MissileSystemState Missile system that tracks the unit
---@field unit CMO__Unit Unit that entered the zone
---@field runCtx SBJ__ArrivalRunContext Side-specific switches for this event

---A launcher entering its hide area
---@class SBJ__HideAreaObservation: table
---@field launcherState SBJ__LauncherState
---@field isLowAmmo fun(): boolean Reads CMO: whether it is at or below its ammo threshold
---@field hasTransloaderState boolean Whether the paired transloader has a runtime state
---@field pair SBJ__ReloadPair|nil Nil unless both units of the pair are tracked and in the game
---@field isInOwnPosition fun(): boolean Reads CMO: whether the launcher stands in an HA zone of its own operational area

---A launcher entering a firing point
---@class SBJ__FiringPointObservation: table
---@field launcherState SBJ__LauncherState
---@field isInOwnPosition fun(): boolean Reads CMO: whether the launcher stands in an FP zone of its own operational area

---A launcher or transloader entering a reload point
---@class SBJ__ReloadPointObservation: table
---@field isLauncher boolean Whether the unit is a launcher rather than a transloader
---@field isLowAmmo fun(): boolean Reads CMO: whether the launcher is at or below its ammo threshold; call only for a launcher
---@field isInOwnReloadPoint fun(): boolean Reads CMO: whether the unit stands in an RL zone of its own operational area
---@field pair SBJ__ReloadPair|nil Nil unless both units of the pair are tracked and in the game

---A transloader entering an ammunition transfer point
---@class SBJ__AmmunitionTransferPointObservation: table
---@field transloaderState SBJ__TransloaderState
---@field isInOwnAmmunitionTransferPoint fun(): boolean Reads CMO: whether it stands in an ATP zone of its own operational area
---@field isInSameAmmunitionTransferPoint fun(): boolean Reads CMO: whether it and its canister stock stand in one ATP zone

---How arrival observes, decides and carries out one position type
---@class SBJ__ArrivalPosition: table
---@field observe fun(ctx: SBJ__ArrivalContext): any Observation for the position's evaluate and steps; nil when the unit has none here
---@field evaluate fun(runCtx: SBJ__ArrivalRunContext, observation: any): string[] One of Rules.evaluate*Arrival
---@field steps table<string, fun(ctx: SBJ__ArrivalContext, observation: any): SBJ__LogResult|nil> Handlers keyed by Rules.STEP

---What every step of one launcher in a missileSystem reload cycle may read; steps never write it
---@class SBJ__LauncherTickContext: table
---@field launcherState SBJ__LauncherState
---@field launcherDescriptor SBJ__LauncherDescriptor
---@field launcher CMO__Unit
---@field runCtx SBJ__CycleRunContext

---What Rules reads about one launcher in a reload cycle
---@class SBJ__LauncherTickObservation: table
---@field launcherState SBJ__LauncherState
---@field currentTime number Scenario time of this cycle
---@field hasTransloaderState boolean Whether the paired transloader has a runtime state
---@field isLowAmmo fun(): boolean Reads CMO: whether the launcher is at or below its ammo threshold
---@field isInOwnReloadPoint fun(): boolean Reads CMO: whether the launcher stands in an RL zone of its operational area
---@field pair SBJ__ReloadPair|nil Nil unless its transloader is tracked and in the game

---What every step of one transloader in a missileSystem reload cycle may read; steps never write it
---@class SBJ__TransloaderTickContext: table
---@field transloaderState SBJ__TransloaderState
---@field transloaderDescriptor SBJ__TransloaderDescriptor
---@field transloader CMO__Unit
---@field canisterStockState SBJ__CanisterStockState|nil Nil when its canister stock is not tracked
---@field runCtx SBJ__CycleRunContext

---What Rules reads about one transloader in a reload cycle
---@class SBJ__TransloaderTickObservation: table
---@field transloaderState SBJ__TransloaderState
---@field currentTime number Scenario time of this cycle
---@field hasCanisterStockState boolean Whether its canister stock is tracked
---@field isInReloadArea fun(): boolean Reads CMO: whether the transloader stands in an RL zone of its operational area
---@field isInSameAmmunitionTransferPoint fun(): boolean Reads CMO: whether it and its canister stock stand in one ATP zone
---@field hasCanisterStockAmmo fun(): boolean Reads CMO: whether its canister stock is in the game with missiles left (true when it has no state)

---Parameters for adding a unit-enters-area trigger to an event
---@class SBJ__AddTriggerParams: table
---@field positionType string Position type (RL/HA/FP)
---@field position SBJ__Position Position configuration
---@field index integer Position index within operational area
---@field operationalArea SBJ__OperationalArea Operational area configuration
---@field sideName string Owner side name

---Structured result from missile-system supply asset destruction handling
---@class SBJ__SupplyAssetDestructionResult: table
---@field tag string Result tag (e.g. "OK")
---@field system string Missile system name
---@field unitName string Destroyed unit name
---@field unitStateName string Context unit name whose ammunition changed
---@field role string Supply asset role
---@field ammoBefore number Ammunition count before adjustment
---@field ammoAfter number Ammunition count after adjustment
---@field delta number Ammunition delta applied

---@class SBJ__BatteryRole
---@field role "launcher"|"transloader"|"canister_stock" Log `role` field and summary column
---@field resolveDescriptor fun(battery: SBJ__Battery): SBJ__LauncherDescriptor|SBJ__TransloaderDescriptor|SBJ__CanisterStockDescriptor
---@field dbid? number Fixed platform; nil uses the launcher's dbid
---@field isGroup boolean Builds battery.transloader.unitCount vehicles grouped under the descriptor name; otherwise one
---@field findRejection fun(area: SBJ__OperationalArea, isDeployed: boolean): string|nil Reason the area cannot hold this role
---@field buildSpawnPosition fun(area: SBJ__OperationalArea, isDeployed: boolean): CMO__Location Called per vehicle
---@field setUp? fun(battery: SBJ__Battery, addedUnit: CMO__Unit, sideName: string, context: table): SBJ__LogResult[]


-- ============================================================================
-- Air Operations Validation
-- ============================================================================
-- Aircraft validation context for air package processing

---Aircraft validation context for package processing
---Encapsulates aircraft reservations, available aircraft cache, and strength threshold
---@class SBJ__AircraftValidationContext: table
---@field reservedAircraft table<string, integer> Map of reservation key to reserved aircraft count; mutated on success
---@field freeAircraftCache table<string, table<number, integer>> Pass-scoped free aircraft cache keyed by base GUID, with per-DBID counts; mutated
---@field strikeInterval number Default interval between strike packages of an air operation (seconds)
---@field minimumStrengthRatio number Fraction of the requested aircraft a base must supply to be accepted (0-1)


-- ============================================================================
-- Strike Planning & Targeting
-- ============================================================================
-- Strike planning and targeting types for strikePlanner module

---Airfield pattern configuration for target matching
---@class SBJ__AirfieldPatternConfig: table
---@field runwayPattern string Lua pattern for runway matching (e.g., "Runway %(%d+m%)")
---@field taxiwayPattern string Lua pattern for taxiway matching
---@field shelterPattern string Lua pattern for aircraft shelter matching
---@field hangarPattern string Lua pattern for hangar matching
---@field tarmacPattern string Lua pattern for tarmac matching
---@field helipadPattern string Lua pattern for helipad matching
---@field ammoBunkerPattern string Lua pattern for ammunition bunker matching
---@field ammoRevetmentPattern string Lua pattern for ammunition revetment matching

---Port pattern configuration for target matching
---@class SBJ__PortPatternConfig: table
---@field pierPattern string Lua pattern for pier matching

---Radar pattern configuration for target matching
---@class SBJ__RadarPatternConfig: table
---@field radarPattern string Lua pattern for radar facility matching

---SAM pattern configuration for target matching
---@class SBJ__SAMPatternConfig: table
---@field skyBowPattern string Lua pattern for Sky Bow SAM system matching

---ASM pattern configuration for target matching
---@class SBJ__ASMPatternConfig: table
---@field asmPattern string Lua pattern for anti-ship missile system matching

---C2 pattern configuration for target matching
---@class SBJ__C2PatternConfig: table
---@field hengshanPattern string Lua pattern for Hengshan command center matching

---Target category patterns configuration
---@class SBJ__TargetCategoryPatternConfig: table
---@field airfield SBJ__AirfieldPatternConfig Airfield-related patterns
---@field port SBJ__PortPatternConfig Port-related patterns
---@field radar SBJ__RadarPatternConfig Radar facility patterns
---@field sam SBJ__SAMPatternConfig SAM system patterns
---@field asm SBJ__ASMPatternConfig ASM system patterns
---@field c2 SBJ__C2PatternConfig Command and control patterns

---Target scanning configuration for contact categorization
---@class SBJ__TargetScanningConfig: table
---@field distanceThreshold number Maximum distance threshold in nautical miles for base/port proximity matching
---@field blueAirBases string[] Array of Taiwan airbase names to scan for
---@field bluePorts string[] Array of Taiwan port names to scan for
---@field targetCategories SBJ__TargetCategoryPatternConfig Pattern configurations for each target category

---Target entry representing a scanned and categorized target
---@class SBJ__TargetEntry: table
---@field name string Target display name (format: "BaseName/Description" for base-related targets, or just "Description" for standalone targets)
---@field guid string Target contact GUID
---@field category string Target category ("Airfield", "Port", "ISR", "SAM", "ASM", "C2")
---@field subType string Target sub-type description (e.g., "Runway (3000m)", "Shelter", "Pier", "Radar")

---Target query parameter for filtering targets by base name and facility sub-types
---@class SBJ__TargetQueryEntry: table
---@field baseName? string Base name pattern for matching; omit to match all
---@field subTypes string[] Array of facility sub-type patterns to match

---Target template for strike planning
---@class SBJ__TargetTemplate: table
---@field objs? SBJ__TargetQueryEntry[] Target query entries (for fixed targets)
---@field areas? string[][] Operation areas
---@field filterNames? string[] Filter function names (for dynamic targets)
---@field contactAge number Contact valid time (seconds)
---@field minTargetCount number Minimum target count threshold
---@field ammoPerTarget? number Ammunition count per target

---Target definition extending template with contact list
---@class SBJ__Target: SBJ__TargetTemplate
---@field list string[] List of target contact GUIDs

---Task definition with target information
---@class SBJ__Task: table
---@field target SBJ__Target Target information

---Filter parameters for target selection and filtering
---Built once per pass by buildFilterParams and shared by every filter function
---@class SBJ__FilterParams: table
---@field contacts CMO__Contact[] Contact array
---@field areas string[][] Target areas a contact must be inside
---@field contactAge number Maximum acceptable contact age in seconds
---@field config SBJ__Config Configuration data
---@field transmissions table<string, SBJ__RadioTransmissionState> SIGINT transmissions read by findRadioDirection

---Recon tracking a target filter asks for; produced by TargetingProcess, served by Recon.trackTargets
---@class SBJ__TrackingRequestEntry: table
---@field platformDBID number UAV platform database ID to send
---@field target CMO__Contact Resolved target contact to shadow

---A unit ordered to attack, by name, with the weapon it fires
---@class SBJ__AttackingUnit: table
---@field name string Unit or group name
---@field weaponDBID? number Weapon to fire when the attack names none; nil uses the unit's default weapon

---Fire Support Task template extending task with launchers
---@class SBJ__FireSupportTaskTemplate: SBJ__Task
---@field name string FST name
---@field missileSystemType string Missile system type key (constants.MISSILE_SYSTEM_TYPES)
---@field launcherNames string[] Launchers that may take the task, by name

---Fire Support Task execution state
---@class SBJ__FireSupportTask: SBJ__FireSupportTaskTemplate
---@field startTime string Task start time
---@field isFinished boolean Whether task is finished

---Fire Support Execution Matrix template
---@class SBJ__FireSupportExecutionMatrixTemplate: table
---@field name string FSEM name
---@field isFirstWave boolean Whether it's the first wave attack
---@field strikeInterval number Strike interval time (seconds)
---@field fireSupportTasks SBJ__FireSupportTaskTemplate[] FST template array

---Fire Support Execution Matrix with execution state
---@class SBJ__FireSupportExecutionMatrix: SBJ__FireSupportExecutionMatrixTemplate
---@field isActivated boolean Whether FSEM is activated
---@field allLaunchersInPosition boolean Whether all launchers are in position
---@field isFinished boolean Whether FSEM is finished
---@field createdAt number Creation unix timestamp for stale retirement
---@field fireSupportTasks SBJ__FireSupportTask[] Fire support tasks array

---Attack contacts parameters for coordinating strikes
---@class SBJ__AttackContactsParams: table
---@field contacts table<integer, string> A table of contact GUIDs to attack
---@field qty? integer The number of salvos to launch (default: 1)
---@field attackingUnits SBJ__AttackingUnit[] Units that fire, in rotation order
---@field weaponDBID? number Weapon for every attacking unit, overriding their own; nil uses each unit's weaponDBID
---@field sideName? string The side to use for the attack (default: constants.SIDES.RED)

---Inputs for attacking one contact
---@class SBJ__AttackContactParams: table
---@field ammoToAllocate integer Total ammunition to allocate for this contact
---@field attackingUnits SBJ__AttackingUnit[] Units that fire, in rotation order
---@field weaponDBID? number Weapon for every attacking unit, overriding their own; nil uses each unit's weaponDBID

---Attacking unit / shooter rotation carried across contacts
---@class SBJ__AttackRotationState: table
---@field attackingUnitIdx integer Current attacking unit index
---@field shooterIdx integer Current shooter index within a group

---One receiver role's inputs for tanker arrival timing
---@class SBJ__ReceiverContext: table
---@field role SBJ__RoleKey Receiver role name
---@field receiver SBJ__MissionDeploymentDescriptor Receiver role deployment descriptor
---@field receiverTiming SBJ__RoleTiming Calculated receiver timing

---Parameters for generating missile flight paths
---@class SBJ__GenerateMissilePathsParams: table
---@field targetLat number Target latitude
---@field targetLon number Target longitude
---@field launcherLat number Launcher latitude
---@field launcherLon number Launcher longitude
---@field radarRange number Radar range (nautical miles)
---@field missileCount? number Number of missiles (default: 5)
---@field missileSpeedKts? number Missile speed in knots (default: 600)
---@field missileRangeNm? number Maximum missile range in nautical miles (default: 100)

---Missile path definition with waypoints and timing
---@class SBJ__MissilePath: table
---@field waypoints CMO__Waypoint[] Missile waypoint list
---@field launchTime number Launch time (UTC timestamp)


-- ============================================================================
-- Reconnaissance & Intelligence
-- ============================================================================
-- Reconnaissance and intelligence types for recon module

---Reconnaissance platform discriminator
---@alias SBJ__ReconType "UAV"|"satellite"|"SIGINT"

---Execution state attached when a queue plan is initialized
---Both flags are always present on a queued entry, which is what separates
---SBJ__ReconQueueEntry from SBJ__ReconQueueDescriptor.
---@class SBJ__ReconRunState: table
---@field isFinished boolean Whether the mission has settled
---@field hasScheduledOperations boolean Whether follow-on operations were queued; never cleared, unlike isFinished

---UAV reconnaissance blueprint held in config.red.recon.templates
---Carries no timings: addEntry resolves those when the entry is queued.
---@class SBJ__ReconUAVTemplate: table
---@field type "UAV" Platform discriminator
---@field templateId string Unique identifier matching its key in config.red.recon.templates; used to detect duplicate queue entries
---@field reconObjectiveId? string Recon objective used to schedule follow-on strike mappings; omit for recon that does not trigger strikes
---@field baseGUID string Base GUID where the UAV is stationed
---@field unitDBID number Platform database ID of the unit launched from baseGUID
---@field course CMO__Waypoint[] Waypoints for the reconnaissance route
---@field speed number Cruise speed in knots of the launched unit; also drives flight-time estimation
---@field trackingSpeed? number Desired speed in knots while shadowing a contact; falls back to speed when the tracking airframe is the launched one
---@field isTracking boolean Whether this mission may be handed a tracking target

---UAV blueprint plus resolved timings, as authored directly in config.red.recon.queue
---Recon.addEntry produces this shape too, by computing the timings from the course.
---@class SBJ__ReconUAVDescriptor: SBJ__ReconUAVTemplate
---@field takeoffTime string Scheduled takeoff time in format "YYYY-MM-DD HH:MM:SS"
---@field endTime string Scheduled end time in format "YYYY-MM-DD HH:MM:SS"

---UAV plan once queued, with execution state attached by initQueue
---@class SBJ__ReconUAVEntry: SBJ__ReconUAVDescriptor, SBJ__ReconRunState
---@field hasLaunched boolean Whether the launch phase has run
---@field unitGUID? string Unit being monitored: the launched aircraft, or the WZ-8 it released
---@field trackingTargetGUID? string Target contact GUID being shadowed

---Satellite or SIGINT pass as authored in config.red.recon.queue
---These have no launch phase, so the plan needs nothing beyond its objective and timing.
---@class SBJ__ReconPassiveDescriptor: table
---@field type "satellite"|"SIGINT" Platform discriminator
---@field reconObjectiveId? string Recon objective used to schedule follow-on strike mappings
---@field endTime string Scheduled end time in format "YYYY-MM-DD HH:MM:SS"

---Satellite or SIGINT pass once queued
---@class SBJ__ReconPassiveEntry: SBJ__ReconPassiveDescriptor, SBJ__ReconRunState

---Union of what config.red.recon.queue holds before initQueue runs
---@alias SBJ__ReconQueueDescriptor SBJ__ReconUAVDescriptor|SBJ__ReconPassiveDescriptor

---Union of every queued reconnaissance entry
---@alias SBJ__ReconQueueEntry SBJ__ReconUAVEntry|SBJ__ReconPassiveEntry

---Reconnaissance operations state
---@class SBJ__ReconState: table
---@field enabled boolean Whether reconnaissance system is activated
---@field queue SBJ__ReconQueueEntry[] Reconnaissance mission queue
---@field frontlineRedirected boolean Sticky flag set true once frontline strike redirect activates; never cleared

---Inputs ScheduleView.build flattens into SBJ__ScheduleDebugData
---@class SBJ__ScheduleViewParams: table
---@field reconQueue SBJ__ReconQueueEntry[] China recon queue
---@field operationBatches SBJ__ReconTriggeredOperationBatch[] Recon-triggered operation batches
---@field windowSec number Observation window length in seconds
---@field airTaskingOrder table<string, SBJ__Wave> China ATO waves by name
---@field fireSupportPlan table<string, SBJ__FireSupportExecutionMatrix> China fire support matrices by name
---@field generatedOperations SBJ__GeneratedOperationsTracker Names dynamic operations inserted
---@field currentTime integer Scenario unix time

---Reconnaissance-Strike mapping entry
---Defines strike mission to execute after reconnaissance platform detects target
---@class SBJ__ReconStrikeMapping: table
---@field name string Strike mission name
---@field type SBJ__OperationType Strike mission type
---@field requiresLACM? boolean Only schedule while the LACM element is committed; gates the first wave and every follow-on wave alike
---@field consumesSRBM? boolean Held while landing ops put SRBM fire support on hold to conserve ammo

-- ============================================================================
-- Dynamic Operations (ATO/FSEM)
-- ============================================================================
-- Dynamic operations types for atoBuilder and fsemBuilder modules

---Generated operations tracker for dynamic operations
---@class SBJ__GeneratedOperationsTracker: table
---@field air table<string, boolean> Generated air operation names indexed by operation name
---@field ground table<string, boolean> Generated ground operation names indexed by operation name

---Per-type facts that let the scheduler and DynamicPlan stay generic over air and ground
---Owned by OperationType; every air/ground dispatch reads one of these instead of branching on the type string.
---@class SBJ__OperationTypeProfile: table
---@field templateSource string Key under config.red holding the templates ("packageTemplates" or "fireSupportTaskTemplates")
---@field templateField string Array field inside an operation template ("packages" or "fireSupportTasks")
---@field resolvePlan fun(plannerState: SBJ__StrikePlannerState): table<string, any> The plan table generated operations are inserted into
---@field resolveDefaultInterval fun(config: SBJ__Config): number Strike interval used when a template carries none

---Outcome of turning one recon-triggered operation into an inserted ATO wave or FSEM
---Deliberately NOT a SBJ__LogResult: fields is a partial contribution that the
---caller merges with the operation identity (operation=, batch=) before it
---becomes a row, so this shape is not interchangeable with one. details and
---timing, by contrast, are complete rows handed straight to a report.
---A producer whose caller only needs "did it produce something" should return
---SBJ__LogResult directly instead; this type exists because the caller must
---also tell retryable failures apart from terminal ones, which needs reason.
---@class SBJ__OperationProcessResult: table
---@field success boolean Whether the operation produced an inserted wave or FSEM
---@field reason? string Failure reason token when success is false, also written into the row
---@field tag string Status tag for the operation row
---@field fields? table<string, any> Evaluation counters merged into the operation row
---@field details? SBJ__LogResult[] Complete rows nested under the operation row
---@field planName? string Name the wave or FSEM was inserted under; set when success is true

---What an ATO or FSEM builder hands DynamicPlan.process for one tick
---DynamicPlan owns target evaluation, the no-target skip, the template copy and the
---insert; the builder only fills the copy with aircraft or launchers.
---@class SBJ__DynamicBuilder: table
---@field operationType SBJ__OperationType Which pending operations, plan table and registry this tick serves
---@field currentTime integer Scenario time for the observation window
---@field retryableReasonSet table<string, true> Failure reasons that keep an operation pending inside the window; must include noTargetsReason
---@field noTargetsReason string SKIP reason when no entry of the template has enough targets
---@field noTargetsFields fun(template: table): table<string, any> Row fields for that SKIP
---@field build fun(templateCopy: table, targetsByIndex: table<integer, string[]>): SBJ__DynamicPlanDraft|nil, SBJ__OperationProcessResult|nil Fill the copy; return a draft, or nil and the failure

---A filled plan waiting for its generated name
---@class SBJ__DynamicPlanDraft: table
---@field fields table<string, any> Counters merged into the OK row
---@field details? SBJ__LogResult[] Rows nested under the OK row
---@field buildPlan fun(planName: string): table Builds the wave or matrix stored under the generated name

---Dynamic operations state managing intelligence-driven adaptive strike planning
---@class SBJ__DynamicOperationsState: table
---@field enabled boolean Whether dynamic operations system is enabled
---@field generatedOperations SBJ__GeneratedOperationsTracker Generated operation name tracker
---@field reconTriggeredOperationBatches SBJ__ReconTriggeredOperationBatch[] Reconnaissance-triggered operation batches

---Air operation definition for dynamic ATO insertion
---@class SBJ__AirOperation: table
---@field type "air" Operation type discriminator
---@field executed boolean Whether the ATO wave was inserted into the plan; an operation given up on is removed from its batch instead of being marked, and insertion does not guarantee the package ever took off
---@field template SBJ__WaveTemplate ATO wave template
---@field planName? string ATO wave name once executed; nil on saves from before it was recorded

---Ground operation definition for dynamic fire support insertion
---@class SBJ__GroundOperation: table
---@field type "ground" Operation type discriminator
---@field executed boolean Whether the FSEM was inserted into the plan; an operation given up on is removed from its batch instead of being marked, and insertion does not guarantee the tasks ever fired
---@field template SBJ__FireSupportExecutionMatrixTemplate FSEM template
---@field planName? string Fire support plan matrix name once executed; nil on saves from before it was recorded

---Operation definition for dynamic operations
---@alias SBJ__Operation SBJ__AirOperation|SBJ__GroundOperation

---Operation batch triggered by completed reconnaissance
---@class SBJ__ReconTriggeredOperationBatch: table
---@field time string Reconnaissance time in format "2027-06-09 14:30:00"
---@field type string Reconnaissance type: "satellite", "aircraft", or "UAV"
---@field delay number Delay trigger time (seconds)
---@field executed boolean Whether already executed
---@field operations SBJ__Operation[] Operations to execute

---Operation paired with the reconnaissance-triggered batch that owns it
---Handed to the builder's tryInsert by OperationBatch.process; execution status is written back by OperationBatch, not the builder
---@class SBJ__BatchedOperation: table
---@field operationBatch SBJ__ReconTriggeredOperationBatch Parent batch owning the operation
---@field operation SBJ__Operation Operation to execute

---Inputs for one OperationBatch.process tick
---The builder only answers "can this template be inserted right now"; every batch
---policy (observation window, retry, abandon, expiry) stays inside OperationBatch.
---@class SBJ__OperationBatchRunParams: table
---@field currentTime integer Current scenario time in unix timestamp
---@field windowSec number Observation window duration in seconds
---@field retryableReasonSet table<string, true> Failure reasons that keep an operation pending inside the window
---@field tryInsert fun(batchedOp: SBJ__BatchedOperation): SBJ__OperationProcessResult Attempt to build and insert the operation's plan

---One attempted operation from an OperationBatch.process tick
---fields already carries operation=, batch=, reason= and state=, ready for a report row.
---@class SBJ__OperationBatchRunEntry: table
---@field tag string Status tag for the operation row
---@field fields table<string, any> Merged row fields
---@field outcome SBJ__OperationProcessResult Raw outcome returned by tryInsert or synthesized on expiry

---Outcome of one OperationBatch.process tick
---@class SBJ__OperationBatchRunResult: table
---@field entries SBJ__OperationBatchRunEntry[] One entry per operation that was due this tick

---Most recent batch's operations by type plus the next batch time
---@class SBJ__OperationBatchSnapshot: table
---@field air SBJ__Operation[] Air operations of the most recent elapsed batch
---@field ground SBJ__Operation[] Ground operations of the most recent elapsed batch
---@field nextOperationBatchTime string|nil Time of the earliest batch still in the future
---@field mostRecentTime string|nil Time of the most recent elapsed batch

---Wave template for Dynamic ATO Insertion
---@class SBJ__WaveTemplate: table
---@field name string ATO wave name
---@field isFirstWave boolean Whether it's the first wave attack
---@field strikeInterval number Strike interval time (seconds)
---@field packages SBJ__PackageTemplate[] ATO package array

---@alias SBJ__RoleKey "tanker"|"striker"|"escort"|"wildWeasel"|"jammer"

---Package template for air operation coordination
---@class SBJ__PackageTemplate: SBJ__Task
---@field striker? SBJ__MissionDeploymentDescriptor Main striker configuration
---@field escort? SBJ__MissionDeploymentDescriptor Escort configuration
---@field wildWeasel? SBJ__MissionDeploymentDescriptor Wild Weasel configuration
---@field jammer? SBJ__MissionDeploymentDescriptor Jammer configuration
---@field tanker? SBJ__TankerMissionDeploymentDescriptor Tanker configuration
---@field reconUAV? SBJ__ReconUAVTemplate Reconnaissance UAV configuration
---@field timeToReady number Ready time in seconds
---@field [SBJ__RoleKey] SBJ__MissionDeploymentDescriptor

---Loadout status tracking for mission preparation
---@class SBJ__LoadoutStatus: table
---@field isLoadoutInitiated boolean Whether loadout process has started
---@field loadoutInitiatedTime number|nil Loadout initiation timestamp
---@field expectedReadyTime number|nil Expected ready timestamp
---@field loadoutStartTime number|nil Loadout start timestamp

---Package execution state extending template with launch and loadout status
---@class SBJ__Package: SBJ__PackageTemplate
---@field hasLaunched boolean Whether package has launched
---@field loadoutStatus SBJ__LoadoutStatus Loadout preparation status

---Wave execution state with packages and activation status
---@class SBJ__Wave: SBJ__WaveTemplate
---@field packages SBJ__Package[] Array of packages in this wave
---@field hasLaunched boolean Whether wave has launched
---@field isActivated boolean Whether wave is activated


-- ============================================================================
-- Electronic Warfare
-- ============================================================================
-- Electronic warfare types for EW modules (SIGINT, GNSS Jamming, Comms Jamming)

---GNSS jammer state extending descriptor with runtime state
---@class SBJ__GNSSJammerState: SBJ__GNSSJammerDescriptor

---A SIGINT fix on a detected emitter
---@class SBJ__SIGINTResult: table
---@field longitude number Detected longitude coordinate
---@field latitude number Detected latitude coordinate
---@field confidence number Detection confidence level (0-1)
---@field timestamp number Detection timestamp

---Radio transmission state data structure
---Tracks and manages detected radio transmission sources with detection metadata
---@class SBJ__RadioTransmissionState: table
---@field name string Unit name of the transmission source
---@field guid string Unit GUID of the transmission source
---@field msg string Message content
---@field type string Type of the transmission source
---@field latitude number Latitude of the transmission source
---@field longitude number Longitude of the transmission source
---@field contacts table Contact list associated with this transmission
---@field currentDetectionLevel number Current detection level (increases on detection, decreases when undetected, determines autodetectable threshold)
---@field autodetectable boolean Whether the transmission can be automatically detected
---@field firstDetected number Timestamp of first detection
---@field lastDetected number Timestamp of last detection
---@field detectionCount number Number of times this transmission has been detected
---@field confidence number Confidence level/reliability of the detection

---SIGINT state managing all transmission tracking
---@class SBJ__SIGINTState: table
---@field transmissions table<string, SBJ__RadioTransmissionState> Radio transmission states indexed by GUID
---@field reconAircraft table<string, { guid: string }> Recon aircraft indexed by GUID
---@field enabled boolean Whether SIGINT is activated

---Communications jamming state managing electronic warfare jamming operations
---@class SBJ__CommsJammerState: table
---@field enabled boolean Whether communications jamming system is activated
---@field jammers table<string, SBJ__AircraftState> Jamming aircraft indexed by GUID

---State slices the China strike planner reads and mutates in one tick
---@class SBJ__StrikePlannerState: table
---@field targetlist SBJ__TargetEntry[] Persisted fixed-target list, refilled in place at init
---@field transmissions table<string, SBJ__RadioTransmissionState> China SIGINT transmissions read by radio-direction targeting
---@field recon SBJ__ReconState China recon state
---@field dynamicOperations SBJ__DynamicOperationsState Recon-triggered batches and generated operation names
---@field air SBJ__AirOperationsState China air operations, including the ATO
---@field ground SBJ__StrikingGroundState China ground forces, including the FSP
---@field lacm SBJ__LACMState CSG land-attack cruise missile state
---@field slcm SBJ__SLCMState Submarine-launched cruise missile state
---@field fireSupportOnHold boolean Landing ops hold on SRBM fire support, read at slice time

---State slices landing operations read and mutate: own amphibious state, recon queue, SRBM inventory
---@class SBJ__LandingOpsState: table
---@field amphibOps SBJ__AmphibOpsState China amphibious operations state
---@field recon SBJ__ReconState China recon state the Taoyuan setup queues GJ-11 recon into
---@field ground SBJ__GroundState China ground forces the fire support gate reads SRBM ammo from

---State slices read and mutated by one comms jamming cycle
---@class SBJ__CommsJammingState: table
---@field enabled boolean Whether China comms jamming is active
---@field jammers table<string, SBJ__AircraftState> China jamming aircraft indexed by GUID
---@field iads SBJ__IADSState Taiwan IADS whose SAM/radar comms are jammed
---@field aircraft table<string, SBJ__AircraftState> Taiwan land-based aircraft indexed by GUID
---@field aew table<string, SBJ__AircraftState> Taiwan AEW aircraft indexed by GUID

---@class SBJ__CommsInfluencers: table
---@field jammers CMO__Unit[]
---@field aew CMO__Unit[]
---@field singleROCC CMO__Unit|nil

-- ============================================================================
-- Command & Control (C2) and IADS
-- ============================================================================
-- Command & Control and Integrated Air Defense System types for IADS module

---Radar state for tracking radar status and communications
---@class SBJ__RadarState: table
---@field name string Radar unit name
---@field guid string Radar unit GUID
---@field OODA CMO__OODA Radar OODA data
---@field currOODA CMO__OODA Current OODA state
---@field jammedTicks? integer Ticks of the current comms jamming spell; nil while comms are up
---@field EMCONSetting? string EMCON setting for radar

---@class SBJ__C2UnitKey: table

---@class SBJ__C2TypeKey: table

---A unit SIGINT listens to: a battery's launcher or a C2 node
---@class SBJ__SigintEmitter: table
---@field kind "C2"|"mobile" C2 nodes always emit; also the transmission type
---@field name string Unit name; a launcher is looked up by it
---@field msg string Message shown when the unit is detected
---@field guid? string C2 nodes only; a C2 node is looked up by it
---@field operationalArea? SBJ__OperationalArea Launchers only; its RL zone decides whether it emits

---Command and Control (C2) state data structure
---@class SBJ__C2State: table
---@field name string C2 node name
---@field msg string Status message
---@field guid string C2 node GUID
---@field areas table<number, string[]> Associated operational areas
---@field sam table<string, SBJ__RadarState> Surface-to-Air Missile systems
---@field radar? table<string, SBJ__RadarState> Radar systems
---@field [SBJ__C2UnitKey] table<string, SBJ__RadarState>

---C2 node deployment descriptor
---Defines how to create and deploy a single Command and Control node
---@class SBJ__C2Descriptor: table
---@field pos? CMO__Location C2 position coordinates
---@field areas string[][] Operation areas array
---@field name string Operation area name

---Integrated Air Defense System configuration
---Defines C2 facility parameters and deployment settings for IADS
---@class SBJ__IADSConfig: table
---@field c2FacilityDBIDs number[] Database IDs for C2 facility types
---@field randomRadiusNm number Random deployment radius (nautical miles)
---@field radarDistanceNm number Backup radar search distance when a radar is destroyed (nautical miles)
---@field c2Deployments SBJ__C2Descriptor[] C2 node deployment descriptors

---IADS state: integrated air defense system
---Tracks all Command and Control nodes and system activation status
---@class SBJ__IADSState: table
---@field c2? table<string, SBJ__C2State> C2 node state data structure indexed by GUID
---@field rocc? table<string, SBJ__C2State> ROCC state data structure indexed by GUID
---@field taaoc? table<string, SBJ__C2State> TAAOC state data structure indexed by GUID
---@field enabled boolean Whether IADS is activated
---@field [SBJ__C2TypeKey] table<string, SBJ__C2State>

-- ============================================================================
-- Aircraft & Communications Tracking
-- ============================================================================
-- Aircraft and communications tracking types for commsJamming and other modules

---Aircraft state for tracking aircraft status and communications
---@class SBJ__AircraftState: table
---@field guid string Aircraft unit GUID
---@field OODA CMO__OODA Aircraft OODA data
---@field commsLevel number Aircraft communications level
---@field commsBase number Aircraft communications base level
---@field commsThreshold number Aircraft communications threshold
---@field outofcomms number Aircraft out of communications threshold

---Aircraft slice tracking aircraft and AEW
---@class SBJ__AircraftSliceState: table
---@field ac table<string, SBJ__AircraftState> Aircraft state data structure indexed by GUID
---@field aew table<string, SBJ__AircraftState> AEW aircraft state data structure indexed by GUID


-- ============================================================================
-- Runway Repairment
-- ============================================================================
-- Runway damage assessment and repair management types

---Runway entry for tracking runway damage and repair progress
---@class SBJ__RunwayEntry: table
---@field guid string Runway unit GUID
---@field startTime number|nil Repair operation start timestamp, nil if not yet started

---China runway repair configuration
---@class SBJ__RedRunwayRepairConfig: table
---@field percentagePerHour number Repair percentage per hour
---@field runwayDBIDs number[] List of runway database IDs to repair

---Taiwan runway repair configuration
---@class SBJ__BlueRunwayRepairConfig: table
---@field percentagePerHour number Repair percentage per hour
---@field airBases string[] List of Taiwan airbases with runways to repair
---@field runwaySubTypes string[] Array of runway facility sub-type patterns to match

---Runway repair state managing runway damage repair operations
---@class SBJ__RunwayRepairmentState: table
---@field enabled boolean Whether runway repair system is activated
---@field runways SBJ__RunwayEntry[] Array of runways being tracked for repair


-- ============================================================================
-- Control Panel Contract
-- ============================================================================
-- Everything the control panel page and Lua send each other. tools/gen_ui_types.py turns this block
-- into htmls-app/src/types/generated.ts, so rerun it after any change here. A type named inside the
-- block must be declared inside it or mapped in the tool's EXTERNAL_TYPES.
-- UI_CONTRACT_BEGIN

---Loadout configuration for units
---@class SBJ__Loadout: table
---@field loadoutId number Ammunition configuration ID
---@field name? string Loadout display name
---@field num number Unit count
---@field missionName? string Mission name

---Embarked unit configuration for ships and airbases
---@class SBJ__EmbarkedUnit: table
---@field side string Side name (e.g., "China", "Taiwan", "US")
---@field type string Unit type (e.g., "Aircraft", "Helicopter")
---@field name? string Unit name; nil takes the fleet name
---@field platformName string Display name of aircraft platform
---@field dbid number Unit database ID
---@field loadouts? SBJ__Loadout[] Unit ammunition configuration

---Airbase deployment descriptor
---Comprehensive configuration for aircraft deployment and ammunition stockpile at an airbase
---Used for scenario initialization and deployment planning
---@class SBJ__AirbaseDeploymentDescriptor: table
---@field name? string Airbase name
---@field baseGUID? string Airbase unit GUID reference
---@field dbid? number Database ID if the object is a ship
---@field embarkedUnits? SBJ__EmbarkedUnit[] Aircraft units stationed at this base
---@field loadouts? SBJ__Loadout[] Ammunition stockpile in base magazines
---@field latitude? number Airbase latitude; the control panel fills it from the base unit
---@field longitude? number Airbase longitude; the control panel fills it from the base unit

---GNSS jammer deployment descriptor
---Serves as a blueprint for creating jammer units, related events, and jamming zones
---@class SBJ__GNSSJammerDescriptor: table
---@field name string Jammer unit identifier
---@field zoneName string Associated jamming zone name for area creation
---@field pos? CMO__Location Deployment coordinates
---@field randomRadiusNm number Position randomization radius (nautical miles)
---@field radiusNm number GNSS jamming effectiveness radius (nautical miles)

---Where a battery's zones and paths sit, in the shape the control panel map draws
---@class SBJ__BatteryPlacement: table
---@field center CMO__Location Center of the U-shape
---@field openingAngle number U-shape opening angle in degrees
---@field tacticalAreas SBJ__TacticalAreaLayout Zones
---@field paths SBJ__MovementPathSet Movement paths

---A battery and where it is placed; the control panel sends these back for the batteries the player moved
---@class SBJ__PlacedBattery: table
---@field name string Launcher name in the side's ground force config
---@field missileSystemType string Missile system type key (constants.MISSILE_SYSTEM_TYPES)
---@field placement SBJ__BatteryPlacement Where the battery is placed

---One battery the control panel lists: where it is placed and, once deployed, how it is doing
---@class SBJ__PanelBattery: SBJ__PlacedBattery
---@field missileSystem string Missile system designation (e.g. "HF-3")
---@field weaponRange number Weapon range in NM, drives the range circle on the map: air range for SAMs, land range otherwise, farthest of its missiles; 0 without one
---@field status? SBJ__BatteryStatus Absent before the battery's first deploy

---A battery's launcher, transloader and canister stock as the control panel shows them
---@class SBJ__BatteryStatus: table
---@field launcherPosture string Launcher posture label (constants.MISSILE_UNIT_POSTURE key)
---@field transloaderPosture string Paired transloader posture label
---@field transloaderMissiles number Missiles carried by the transloader
---@field transloaderMissilesDefault number Full missile count of the transloader
---@field canisterMissiles number Missiles left in the paired canister stock
---@field canisterMissilesDefault number Full missile count of the canister stock
---@field launcherReloadMinutes number Minutes elapsed in the launcher's reload, 0 when not reloading
---@field transloaderReloadMinutes number Minutes elapsed in the transloader's reload, 0 when not reloading
---@field reloadMinutesDefault number Configured reload time in minutes

---An amphibious operation's route on the map
---@class SBJ__AmphibiousLocation: table
---@field name string Amphibious zone name
---@field waypoints CMO__Location[] Staging point, then boat zone; a point missing from the scenario is left out

---One reference point of a landing zone area, named so a later resize can move it
---@class SBJ__LandingAreaPoint: table
---@field rpName string CMO reference point name
---@field latitude number
---@field longitude number

---One water or beach lane drawn as a rectangle
---@class SBJ__LandingLaneOverlay: table
---@field id string Lane id ("W1", "W1-B2")
---@field kind "water"|"beach"
---@field corners CMO__Location[] 4 corners
---@field phase? string constants.BEACH_LANE_PHASES value, beach lanes only

---A landing zone's obstacle and land minefield areas, and its lanes once mine clearing has built them. Its lane frame
---(along = meters inland on the landing bearing, lateral = meters to its right) is what the control panel reads
---each barrier area on as a rectangle
---@class SBJ__LandingZoneOverlay: table
---@field name string Zone name
---@field origin? CMO__Location Lane frame origin, the lane center; missing when the scenario lacks its reference point
---@field bearing number Landing bearing (degrees)
---@field obstacleArea SBJ__LandingAreaPoint[]
---@field landMinefieldArea SBJ__LandingAreaPoint[]
---@field seaMinefieldArea SBJ__LandingAreaPoint[] Empty for China, which does not know where Taiwan laid it
---@field lanes SBJ__LandingLaneOverlay[] Empty until mine clearing builds them, always empty for Taiwan

---Which landing zone layers a side's control panel map draws
---@class SBJ__LandingMapLayers: table
---@field lanes boolean Water and beach lanes, once mine clearing has built them
---@field seaMinefield boolean The sea minefield area

---C2 nodes the control panel shows, keyed by node GUID
---@alias SBJ__C2NodeSet table<string, SBJ__C2Node>

---A C2 node and the live units under it
---@class SBJ__C2Node: table
---@field type SBJ__C2TypeKey IADS group the node belongs to ('c2', 'rocc' or 'taaoc')
---@field name string C2 node name
---@field pos? CMO__Location Node position; absent when the node unit no longer exists
---@field areas CMO__Location[][] Each coverage area's points
---@field sam? table<string, SBJ__C2SamUnit> Live SAM units keyed by GUID
---@field radar? table<string, SBJ__C2Unit> Live radars keyed by GUID

---A live SAM or radar under a C2 node
---@class SBJ__C2Unit: table
---@field type SBJ__C2TypeKey IADS group of its C2 node
---@field name string Unit name
---@field OODADetection string Current over full detection OODA, e.g. "3/5"
---@field OODATargeting string Current over full targeting OODA
---@field isOutOfComms boolean Whether the unit lost its C2 link
---@field EMCONSetting string EMCON setting
---@field isDestroyed boolean Always false: destroyed units are left out
---@field pos CMO__Location Unit position

---A live SAM under a C2 node
---@class SBJ__C2SamUnit: SBJ__C2Unit
---@field weaponFree boolean False when weapons control is hold

---A detected radio transmission the control panel lists
---@class SBJ__Signal: table
---@field name string Unit name of the transmission source
---@field type string Type of the transmission source
---@field autodetectable boolean Whether the transmission can be automatically detected
---@field latitude number Latitude of the transmission source
---@field longitude number Longitude of the transmission source
---@field firstDetected number Timestamp of first detection
---@field lastDetected number Timestamp of last detection
---@field detectionCount number Number of times this transmission has been detected
---@field confidence number Confidence level of the detection
---@field currentDetectionLevel number Current detection level

---Landed unit counts by zone name, then by unit type label
---@alias SBJ__LandingUnitCountSet table<string, table<string, number>>

---One add-units option the page lists
---@class SBJ__AddUnitOption: table
---@field id string Stable id sent back by the page
---@field label string Text shown next to the checkbox

---Where a battery's zones sit; like SBJ__OperationalArea, each position type holds one polygon per position
---@class SBJ__TacticalAreaLayout: table
---@field uShapeVertices CMO__Location[] U-shape boundary vertices
---@field FP CMO__Location[][] Fire point areas
---@field HA CMO__Location[][] Hide areas
---@field ATP CMO__Location[][] Ammunition transfer point areas
---@field RL CMO__Location[][] Reload areas
---@field warehousePoints? CMO__Location[] Warehouse points

---Movement path between two tactical positions
---@class SBJ__MovementPath: table
---@field waypoints CMO__Location[] Array of waypoints forming the path

---Movement paths, one per position like SBJ__OperationalArea courses
---@class SBJ__MovementPathSet: table
---@field FP SBJ__MovementPath[] Fire point paths: hide area or warehouse gateway -> each fire point
---@field HA SBJ__MovementPath[] Hide area paths: reload point -> each hide area
---@field ATP SBJ__MovementPath[] Ammunition transfer point paths: reload point -> each ATP
---@field RL SBJ__MovementPath[] Reload paths: route into each reload area
---@field WHRL SBJ__MovementPath[] Warehouse loop paths: warehouse -> reload point

---Point budget the player spent in the control panel
---@class SBJ__BudgetResult: table
---@field initial number Points available at the start
---@field used number Points spent
---@field remaining number Points left

---Control panel deployment result containing user selections
---@class SBJ__ControlPanelResult: table
---@field budget SBJ__BudgetResult Point budget the player spent
---@field jammers SBJ__GNSSJammerDescriptor[] GNSS jammer deployment configurations
---@field airbases SBJ__AirbaseDeploymentDescriptor[] Airbase deployment configurations
---@field batteries SBJ__PlacedBattery[] Batteries the player moved; unmoved batteries are left out
---@field barriers SBJ__LandingAreaPoint[] Reference points of the obstacle areas and land minefields that moved or changed size; unchanged areas are left out

---Add-units menu result containing the ticked action ids
---@class SBJ__AddUnitsMenuResult: table
---@field actionIds string[] Ids of the `addXXX` actions to run

---Weapons control choice for one live SAM unit
---@class SBJ__SamDoctrineEntry: table
---@field guid string SAM unit GUID
---@field name string SAM unit name
---@field weaponFree boolean True for weapons free, false for hold fire

---A C2 node whose SAM units changed, shaped like SBJ__C2State
---@class SBJ__C2ContextEntry: table
---@field guid string GUID of the C2 node
---@field type SBJ__C2TypeKey IADS group the node lives in ('c2', 'rocc' or 'taaoc')
---@field name string C2 node name
---@field sam table<string, {guid: string, name: string}> SAM units now under the node, indexed by GUID

---EMCON configuration result containing user selections
---@class SBJ__EmconResult: table
---@field sams SBJ__SamDoctrineEntry[] SAM units with the weapons control status the player chose
---@field c2Nodes SBJ__C2ContextEntry[]|nil C2 nodes whose SAM units changed after redeployment

---One China recon queue entry on the edit-mode schedule timeline
---@class SBJ__ScheduleReconEntry: table
---@field type "UAV"|"satellite"|"SIGINT" Platform discriminator
---@field label string templateId for UAVs, else reconObjectiveId, else the type
---@field reconObjectiveId? string Recon objective that schedules follow-on strikes
---@field startTime? number Takeoff unix time; nil for satellite and SIGINT passes
---@field endTime number Scheduled end unix time
---@field hasLaunched? boolean UAV only: whether the launch phase has run
---@field isFinished boolean Whether the mission has settled
---@field hasScheduledOperations boolean Whether follow-on operations were queued
---@field unitGUID? string UAV only: unit being monitored

---One operation inside a recon-triggered batch on the schedule timeline
---@class SBJ__ScheduleOperation: table
---@field type "air"|"ground" Air wave or ground FSEM
---@field name string Template name
---@field isExecuted boolean Whether the wave or FSEM was inserted into the plan
---@field planName? string ATO wave or FSEM it was inserted as; nil before execution or on older saves

---One recon-triggered operation batch on the schedule timeline
---@class SBJ__ScheduleOperationBatch: table
---@field type string Recon type that triggered the batch
---@field reconTime number Recon end unix time the batch is stamped with
---@field triggerTime number Unix time the observation window opens (reconTime + delay)
---@field windowEndTime number Unix time pending operations are dropped
---@field isExecuted boolean Whether every operation has executed
---@field operations SBJ__ScheduleOperation[] Operations still in the batch; abandoned ones are already removed

---One package role's mission takeoff on the schedule timeline
---@class SBJ__ScheduleRoleStart: table
---@field role string Package role key (tanker, striker, escort, wildWeasel, jammer)
---@field missionName? string CMO mission name the role creates
---@field startTime number Takeoff unix time

---One ATO package on the schedule timeline
---@class SBJ__SchedulePackage: table
---@field label string Striker mission name, else the package position
---@field hasLaunched boolean Whether the package has launched
---@field readyTime? number Unix time the loadout is expected ready; nil until loadout starts
---@field roles SBJ__ScheduleRoleStart[] Roles with a takeoff time, in launch order

---One ATO wave on the schedule timeline
---@class SBJ__ScheduleWave: table
---@field name string Wave name, the key in the air tasking order
---@field isGenerated boolean Whether recon-triggered dynamic operations inserted it
---@field isActivated boolean Whether the wave is activated
---@field hasLaunched boolean Whether the wave has launched
---@field packages SBJ__SchedulePackage[] Packages in wave order

---One fire support task on the schedule timeline
---@class SBJ__ScheduleFireTask: table
---@field name string Task name
---@field missileSystemType string Missile system type key
---@field startTime number Fire unix time
---@field isFinished boolean Whether the task is finished

---One fire support execution matrix on the schedule timeline
---@class SBJ__ScheduleMatrix: table
---@field name string FSEM name, the key in the fire support plan
---@field isGenerated boolean Whether recon-triggered dynamic operations inserted it
---@field isActivated boolean Whether the FSEM is activated
---@field allLaunchersInPosition boolean Whether every launcher reached its firing point
---@field isFinished boolean Whether the FSEM is finished
---@field tasks SBJ__ScheduleFireTask[] Tasks in matrix order

---China recon queue, recon-triggered operation batches, ATO and fire support plan for the edit-mode schedule tab
---@class SBJ__ScheduleDebugData: table
---@field currentTime number Scenario unix time when the panel opened
---@field reconEntries SBJ__ScheduleReconEntry[] Recon queue in queue order
---@field operationBatches SBJ__ScheduleOperationBatch[] Batches in creation order
---@field airWaves SBJ__ScheduleWave[] ATO waves, earliest takeoff first
---@field fireSupportMatrices SBJ__ScheduleMatrix[] Fire support plan matrices, earliest task first

-- UI_CONTRACT_END

---One `addXXX` option in the add-units menu, with the action that adds its units
---@class SBJ__AddUnitAction: SBJ__AddUnitOption
---@field run fun(config: SBJ__Config) Add the units

-- ============================================================================
-- Ground Operations (Fire Support) - FSEM Builder
-- ============================================================================
-- Fire support execution matrix types for fsemBuilder module

---Launcher count per readiness outcome, plus "assigned" for units already taken this pass
---@alias SBJ__LauncherReadinessCount table<string, number>

---Pass-scoped state for one ATO insertion pass
---The free aircraft cache is local to the pass so a later tick never counts aircraft already committed
---@class SBJ__AtoPassContext: table
---@field config SBJ__Config Global configuration
---@field freeAircraftCache table<string, table<number, integer>> Free aircraft per base GUID and DBID; mutated as packages are built

---Pass-scoped caches for launcher lookups within one execution pass
---Caches are local to prevent cross-tick stale data while building FSEMs
---@class SBJ__FsemPassContext: table
---@field currentTime integer Game time captured at the start of this pass
---@field config SBJ__Config Scenario config, for launcher readiness
---@field launcherCache table<string, CMO__Unit|false> Launcher lookups resolved in this pass; false means "looked up and missing"
---@field assignedLauncherNames table<string, boolean> Launcher names already committed, seeded from the FSP and grown as tasks are built

---Game snapshot handed to Coordinator.process for one event tick
---@class SBJ__LandingTickParams: table
---@field contacts CMO__Contact[] Contact list from the game
---@field currentTime number Current scenario time in seconds
---@field ships CMO__Unit[] Ships of the side, resolved once for the tick

---Inputs shared by every landing phase in one event tick
---@class SBJ__LandingTickContext: table
---@field config SBJ__Config Global configuration table
---@field landingState SBJ__LandingOpsState Amphibious, recon, and ground force slices
---@field contacts CMO__Contact[] Contact list from the game
---@field currentTime number Current scenario time in seconds
---@field ships CMO__Unit[] Ships of the side, resolved once for the tick

---One amphibious phase handler: checks its exit condition and advances zoneState.phase
---@alias SBJ__PhaseStep fun(tickCtx: SBJ__LandingTickContext, zone: SBJ__OperationalZoneDescriptor, zoneState: SBJ__ZoneState)

---Ammunition totals and weapon choice for one group-attack step
---@class SBJ__GroupAttackRequest: table
---@field totalAmmoRequested integer Total amount of ammunition requested for this attack
---@field ammoAlreadyAllocated integer Amount of ammunition already allocated in this attack
---@field weaponDBID? number Specific weapon DBID to use; nil uses the unit's default weapon

---A detected SIGINT emitter paired with its detection result
---@class SBJ__SIGINTHit: table
---@field unit CMO__Unit Actual unit object for autodetectable state updates
---@field result SBJ__SIGINTResult Detection result with position and confidence

---Inputs for launching embarked units from a base
---@class SBJ__LaunchUnitsParams: table
---@field baseGUID string The base GUID to launch units from
---@field course CMO__Waypoint[] The course waypoints for launched units
---@field unitCount number The number of units to launch
---@field unitDBID number The unit database ID to filter by
---@field unitType string The unit type to launch (e.g., 'Aircraft' or 'Boats')

---Settings shared by every group member when loading cargo proxies onto a ship
---@class SBJ__CargoLoadContext: table
---@field weaponDBIDSet table<number, boolean> Set of weapon DBIDs to track
---@field sideName string Side name

---Group, fleet, layout and cargo shared by every ship type created for one fleet group
---@class SBJ__ShipFormationContext: table
---@field group SBJ__FleetGroup Group configuration
---@field fleet SBJ__FleetDescriptor Fleet configuration of the zone
---@field shipSettings SBJ__AmphibFormationConfig Amphibious layout configuration
---@field ships table<SBJ__AmphibShipType, SBJ__AmphibShipDescriptor> Ship definitions

---Position emitter describing one opArea field and where to find its AREAS const
---@class SBJ__OpAreaPositionEmitter
---@field field string opArea field name (RL/HA/FP/ATP/WHRL)
---@field keyPrefix string areaRefMap subkey; combined with position index as `keyPrefix .. "_" .. i` when indexed
---@field indexed boolean When true, subkey varies per position; when false, keyPrefix is the full subkey

---Inputs for emitting one position block
---@class SBJ__PositionBlockParams
---@field key string Operational-area key (e.g. "ANW")
---@field map table<string, table<string, string>> Phase 2's [opKey][posType_index] -> AREAS const-name map

---Shared state for Phase 4 field serializers
---@class SBJ__FieldSerializerContext
---@field configPath string Current config.{side}.ground.missileSystemTypes.{sys} path
---@field opAreaMap table<table, string> opArea table ref -> constant key
---@field reverseState table<any, string> state value -> constant key
---@field reverseWeapons table<integer, string> weapon DBID -> constant key
---@field reversePlatforms table<integer, string> platform DBID -> constant key

---Per-field serializer signature; return nil to fall through to default
---@alias SBJ__FieldSerializer fun(value: any, ctx: SBJ__FieldSerializerContext): string|nil

---Embarked platform selector for cargo transfer
---@class SBJ__TransferCargoParams
---@field platformType string Embarked unit type ('Aircraft' or 'Boats')
---@field platformDBID number DBID of the receiving platform
---@field loadoutDBID number Loadout ID for aircraft filtering (ignored for boats)
