import { Fragment } from 'react';
import type L from 'leaflet';
import type { LandingLaneOverlay, LandingZoneOverlay } from '@/types/generated';
import type { BarrierKind } from '@pages/control-panel/logic/barrierRules';
import { ZonePolygon } from '@/components/map/primitives';

// ============================================================================
// LandingZoneLayers — landing zone areas and lanes; hover shows a label, clicks pass through to the map
// ============================================================================
const OBSTACLE_AREA_STYLE: L.PathOptions = {
  color: '#f97316',
  fillColor: '#f97316',
  fillOpacity: 0.15,
  weight: 1.5,
  dashArray: '6, 4',
};
const LAND_MINEFIELD_AREA_STYLE: L.PathOptions = {
  color: '#dc2626',
  fillColor: '#dc2626',
  fillOpacity: 0.15,
  weight: 1.5,
  dashArray: '2, 4',
};
const SEA_MINEFIELD_AREA_STYLE: L.PathOptions = {
  color: '#a855f7',
  fillColor: '#a855f7',
  fillOpacity: 0.12,
  weight: 1.5,
  dashArray: '2, 4',
};
const WATER_LANE_STYLE: L.PathOptions = {
  color: '#38bdf8',
  fillColor: '#38bdf8',
  fillOpacity: 0.25,
  weight: 1,
};
const BEACH_LANE_STYLE_BY_PHASE: Record<string, L.PathOptions> = {
  blocked: { color: '#ef4444', fillColor: '#ef4444', fillOpacity: 0.4, weight: 1 },
  obstacleCleared: { color: '#eab308', fillColor: '#eab308', fillOpacity: 0.4, weight: 1 },
  open: { color: '#22c55e', fillColor: '#22c55e', fillOpacity: 0.4, weight: 1 },
  sealed: { color: '#9ca3af', fillColor: '#9ca3af', fillOpacity: 0.4, weight: 1 },
};
const BEACH_LANE_UNKNOWN_PHASE_STYLE: L.PathOptions = BEACH_LANE_STYLE_BY_PHASE.blocked;

function resolveLaneStyle(lane: LandingLaneOverlay): L.PathOptions {
  if (lane.kind === 'water') return WATER_LANE_STYLE;
  return (lane.phase && BEACH_LANE_STYLE_BY_PHASE[lane.phase]) || BEACH_LANE_UNKNOWN_PHASE_STYLE;
}

interface LandingZoneLayersProps {
  zones: LandingZoneOverlay[];
  /** Clicking an obstacle area or land minefield picks it up; leave unset to let clicks through */
  onBarrierClick?: (zoneName: string, kind: BarrierKind) => void;
}

export function LandingZoneLayers({ zones, onBarrierClick }: LandingZoneLayersProps) {
  return (
    <>
      {zones.map((zone) => (
        <Fragment key={zone.name}>
          <ZonePolygon
            vertices={zone.obstacleArea}
            pathOptions={OBSTACLE_AREA_STYLE}
            tooltip={`${zone.name} obstacle area`}
            onClick={onBarrierClick && (() => onBarrierClick(zone.name, 'obstacle'))}
          />
          <ZonePolygon
            vertices={zone.landMinefieldArea}
            pathOptions={LAND_MINEFIELD_AREA_STYLE}
            tooltip={`${zone.name} land minefield area`}
            onClick={onBarrierClick && (() => onBarrierClick(zone.name, 'land-minefield'))}
          />
          <ZonePolygon
            vertices={zone.seaMinefieldArea}
            pathOptions={SEA_MINEFIELD_AREA_STYLE}
            tooltip={`${zone.name} sea minefield area`}
          />
          {zone.lanes.map((lane) => (
            <ZonePolygon
              key={lane.id}
              vertices={lane.corners}
              pathOptions={resolveLaneStyle(lane)}
              tooltip={`${zone.name} ${lane.kind} lane ${lane.id}${lane.phase ? ` (${lane.phase})` : ''}`}
            />
          ))}
        </Fragment>
      ))}
    </>
  );
}
