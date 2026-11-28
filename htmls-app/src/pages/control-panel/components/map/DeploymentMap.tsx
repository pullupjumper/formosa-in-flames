import type {
  AirbaseDeploymentDescriptor,
  GNSSJammerDescriptor,
  LandingZoneOverlay,
  Signal,
} from '@/types/generated';
import type { Coordinate } from '@/types/geo';
import type { BarrierKind } from '@pages/control-panel/logic/barrierRules';
import type { DeployedBattery } from '@/types/deployment';
import {
  BaseMap,
  AirbaseMarkers,
  SignalMarkers,
  C2Layers,
  DeployedBatteries,
  BatteryPreview,
  AreaRelocatePreview,
  DeployedJammers,
  JammerRelocatePreview,
} from '@/components/map';
import type { RelocatingArea } from '@/types/deployment';
import type { C2MapLayers } from '../../logic/c2Nodes';
import type { DeploymentPreview } from '../../hooks/useDeploymentPreviews';
import { JAMMER_RANGE_LAYER, type RangeLayerKey } from '../../logic/rangeLayers';
import { LandingZoneLayers } from './LandingZoneLayers';
import { BarrierHandles } from './BarrierHandles';
import type { BarrierEditAction, BarrierShape } from '../../logic/barrierSizing';

// ============================================================================
// DeploymentMap — the map layer stack for the Deployment tab
// ============================================================================
interface DeploymentMapProps {
  sideName: string;
  airbases: AirbaseDeploymentDescriptor[];
  jammers: GNSSJammerDescriptor[];
  deployedBatteries: Map<string, DeployedBattery>;
  weaponRanges: ReadonlyMap<string, number>;
  /** Range layers switched off in the layer menu */
  hiddenRangeLayers: ReadonlySet<RangeLayerKey>;
  deployedJammers: Map<number, Coordinate>;
  /** Detected signals shown as suspected C2 markers */
  signals: Signal[];
  /** C2 operating zones and C2 / SAM / radar markers */
  c2Layers: C2MapLayers;
  /** Landing zone areas and lanes, drawn under the units */
  landingZones: LandingZoneOverlay[];
  /** Obstacle areas and land minefields showing resize and turn handles; empty once locked or while one moves */
  barrierShapes: BarrierShape[];
  /** A rotate or resize handle was clicked */
  onBarrierEdit: (key: string, action: BarrierEditAction) => void;
  /** Picks an obstacle area or land minefield up; unset while something else owns the map click */
  onBarrierClick?: (zoneName: string, kind: BarrierKind) => void;

  /** True while some mode owns the next map click; drives cursor and hover */
  isPlacementActive: boolean;
  mousePosition: Coordinate | null;

  /** Area currently armed for relocation, highlighted on the map */
  relocatingArea: RelocatingArea | null;
  rotatingBatteryName: string | null;
  /** Jammer index being relocated, null while deploying a fresh one */
  relocatingJammerIndex: number | null;
  /** Jammer whose range circle follows the cursor, null outside jammer modes */
  placingJammerUnit: GNSSJammerDescriptor | null;

  deployPreview: DeploymentPreview | null;
  rotationPreview: DeploymentPreview | null;
  relocatePreviewVertices: Coordinate[] | null;

  onMapClick: (position: Coordinate) => void;
  onMouseMove: (position: Coordinate) => void;
  onAreaClick: (area: RelocatingArea) => void;
  onRotateClick: (batteryName: string) => void;
  onJammerRelocateClick: (index: number) => void;
}

export function DeploymentMap({
  sideName,
  airbases,
  jammers,
  deployedBatteries,
  weaponRanges,
  hiddenRangeLayers,
  deployedJammers,
  signals,
  c2Layers,
  landingZones,
  barrierShapes,
  onBarrierEdit,
  onBarrierClick,
  isPlacementActive,
  mousePosition,
  relocatingArea,
  rotatingBatteryName,
  relocatingJammerIndex,
  placingJammerUnit,
  deployPreview,
  rotationPreview,
  relocatePreviewVertices,
  onMapClick,
  onMouseMove,
  onAreaClick,
  onRotateClick,
  onJammerRelocateClick,
}: DeploymentMapProps) {
  return (
    <BaseMap
      onMapClick={onMapClick}
      onMouseMove={isPlacementActive ? onMouseMove : undefined}
      cursorStyle={isPlacementActive ? 'crosshair' : undefined}
      sideName={sideName}
    >
      <LandingZoneLayers zones={landingZones} onBarrierClick={onBarrierClick} />
      <BarrierHandles shapes={barrierShapes} onEdit={onBarrierEdit} />
      <C2Layers layers={c2Layers} />
      <AirbaseMarkers airbases={airbases} />
      <DeployedBatteries
        deployedBatteries={deployedBatteries}
        weaponRanges={weaponRanges}
        hiddenRangeTypes={hiddenRangeLayers}
        onAreaClick={onAreaClick}
        onRotateClick={onRotateClick}
        relocatingArea={relocatingArea}
        rotatingBatteryName={rotatingBatteryName}
      />
      <SignalMarkers signals={signals} />
      <DeployedJammers
        jammers={jammers}
        deployedPositions={deployedJammers}
        relocatingIndex={relocatingJammerIndex}
        isRangeShown={!hiddenRangeLayers.has(JAMMER_RANGE_LAYER)}
        onRelocateClick={onJammerRelocateClick}
      />

      {placingJammerUnit && mousePosition && (
        <JammerRelocatePreview radius={placingJammerUnit.radiusNm} position={mousePosition} />
      )}
      {relocatePreviewVertices && relocatingArea && (
        <AreaRelocatePreview vertices={relocatePreviewVertices} areaType={relocatingArea.type} />
      )}
      {rotationPreview && <BatteryPreview {...rotationPreview} />}
      {deployPreview && <BatteryPreview {...deployPreview} />}
    </BaseMap>
  );
}
