import type { LandingAreaPoint, LandingZoneOverlay } from '@/types/generated';
import type { Coordinate } from '@/types/geo';
import {
  calculateBearing,
  calculateDistance,
  getPointFromBearing,
  NM_TO_METERS,
} from '@/utils/geo';
import { BARRIER_RULES, type BarrierKind, type BarrierRules } from './barrierRules';

/**
 * Rules for moving, resizing and turning Taiwan's obstacle areas and land
 * minefields. Every area is a rectangle on its zone's lane frame: `along` is
 * meters inland on the landing bearing, `lateral` meters to its right. Width
 * runs across the rectangle and depth through it, turned `rotationDeg`
 * clockwise off the bearing. The page keeps only what the player chose; points
 * spent are always derived. Each area is read here from the map overlay's
 * reference points on its zone's lane frame, and the moved points go back to
 * Lua as they are.
 */

/** A lane frame: where `along` and `lateral` are measured from */
interface LaneFrame {
  origin: Coordinate;
  bearing: number;
}

/** One area the player can move, resize and turn, as the scenario ships it */
export interface BarrierArea extends LaneFrame {
  zoneName: string;
  kind: BarrierKind;
  /** Center, meters inland along the frame */
  alongM: number;
  /** Center, meters right of the frame */
  lateralM: number;
  /** Clockwise turn off the landing bearing (degrees) */
  rotationDeg: number;
  widthM: number;
  depthM: number;
  minWidthM: number;
  maxWidthM: number;
  minDepthM: number;
  maxDepthM: number;
  /** Points per hectare above the scenario's own area */
  pointsPerHa: number;
  /** Reference point at each rectangle corner, in `CORNERS` order, so a placement puts every point back on its own corner */
  cornerRpNames: string[];
}

/** The rules with every area read off the map overlay */
export interface BarrierPlan extends BarrierRules {
  areas: BarrierArea[];
}

const SQUARE_METERS_PER_HECTARE = 10000;
/** Turning snaps to this, and each turn button click moves by it */
export const ROTATION_STEP_DEG = 5;

/** Where, how big and how turned an area is, on its lane frame */
export type BarrierFrame = Pick<
  BarrierArea,
  'alongM' | 'lateralM' | 'rotationDeg' | 'widthM' | 'depthM'
>;
export type BarrierDimensions = Pick<BarrierFrame, 'widthM' | 'depthM'>;
export type BarrierDimension = keyof BarrierDimensions;
/** Chosen frames keyed by `getBarrierKey`; an area missing here stays where the scenario put it */
export type BarrierPlacementState = ReadonlyMap<string, BarrierFrame>;

/** A point on the lane frame */
interface FrameOffset {
  alongM: number;
  lateralM: number;
}

export type ResizeResult =
  | { ok: true; next: BarrierPlacementState }
  | { ok: false; reason: 'at-limit' | 'over-budget'; next: BarrierPlacementState };

const OVERLAY_FIELD_BY_KIND: Record<BarrierKind, 'obstacleArea' | 'landMinefieldArea'> = {
  obstacle: 'obstacleArea',
  'land-minefield': 'landMinefieldArea',
};

export function getBarrierKey({ zoneName, kind }: Pick<BarrierArea, 'zoneName' | 'kind'>): string {
  return `${zoneName}/${kind}`;
}

export function getBarrierFrame(
  placements: BarrierPlacementState,
  area: BarrierArea
): BarrierFrame {
  return (
    placements.get(getBarrierKey(area)) ?? {
      alongM: area.alongM,
      lateralM: area.lateralM,
      rotationDeg: area.rotationDeg,
      widthM: area.widthM,
      depthM: area.depthM,
    }
  );
}

// ============================================================================
// Rectangle geometry on the lane frame
// ============================================================================
const toRadians = (degrees: number) => (degrees * Math.PI) / 180;
const toDegrees = (radians: number) => (radians * 180) / Math.PI;

/** A point `lateralM`, `alongM` on the rectangle's own axes, turned onto the lane frame. */
function rotate(lateralM: number, alongM: number, rotationDeg: number): FrameOffset {
  const theta = toRadians(rotationDeg);
  return {
    alongM: alongM * Math.cos(theta) - lateralM * Math.sin(theta),
    lateralM: alongM * Math.sin(theta) + lateralM * Math.cos(theta),
  };
}

/** Corners on the rectangle's own axes, in half sizes: seaward left and right, then inland right and left */
const CORNERS: ReadonlyArray<readonly [number, number]> = [
  [-1, -1],
  [1, -1],
  [1, 1],
  [-1, 1],
];

function buildFrameCorner(frame: BarrierFrame, [lateral, along]: readonly [number, number]) {
  const offset = rotate(
    (lateral * frame.widthM) / 2,
    (along * frame.depthM) / 2,
    frame.rotationDeg
  );
  return { alongM: frame.alongM + offset.alongM, lateralM: frame.lateralM + offset.lateralM };
}

/**
 * How far a vehicle drives through the area heading along the landing bearing,
 * through its center: the depth when squared to the bearing, longer when turned.
 * Lua times the breach on the same measure (`LaneGeometry.calculateCrossingM`).
 */
export function calculateCrossingM({ widthM, depthM, rotationDeg }: BarrierFrame): number {
  const theta = toRadians(rotationDeg);
  const throughDepth = depthM / Math.abs(Math.cos(theta));
  const throughWidth =
    Math.abs(Math.sin(theta)) > 0 ? widthM / Math.abs(Math.sin(theta)) : Infinity;
  return Math.min(throughDepth, throughWidth);
}

// ============================================================================
// Points
// ============================================================================
/** Points for growing an area past its scenario size; negative when it shrank (a refund). Moving and turning are free. */
export function calculateBarrierCost(area: BarrierArea, { widthM, depthM }: BarrierDimensions) {
  const addedHa = (widthM * depthM - area.widthM * area.depthM) / SQUARE_METERS_PER_HECTARE;
  return Math.round(addedHa * area.pointsPerHa);
}

export function calculateSpentPoints(
  areas: BarrierArea[],
  placements: BarrierPlacementState
): number {
  return areas.reduce(
    (total, area) => total + calculateBarrierCost(area, getBarrierFrame(placements, area)),
    0
  );
}

/** Breach passes needed to cut through `crossingM`, one per `passDepthM`, at least one. */
export function calculateBreachPasses(crossingM: number, passDepthM: number): number {
  return Math.max(1, Math.ceil(crossingM / passDepthM - 1e-6));
}

// ============================================================================
// Resize, turn and move
// ============================================================================
function snapDimension(
  plan: BarrierPlan,
  area: BarrierArea,
  dimension: BarrierDimension,
  targetM: number
): number {
  const stepM = plan.stepM[dimension];
  const [min, max] =
    dimension === 'widthM' ? [area.minWidthM, area.maxWidthM] : [area.minDepthM, area.maxDepthM];
  const snappedM = area[dimension] + Math.round((targetM - area[dimension]) / stepM) * stepM;
  return Math.min(max, Math.max(min, snappedM));
}

/**
 * Resize toward `target`, snapped to `stepM` from the scenario size and held
 * to the area's limits. The seaward-left corner stays put, so the inland-right
 * corner is the one that moves. When the points left cannot pay for it all, it
 * grows as far as they can. Refused only when nothing changes.
 */
export function resizeBarrier(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea,
  target: BarrierDimensions
): ResizeResult {
  const current = getBarrierFrame(placements, area);
  const anchor = buildFrameCorner(current, CORNERS[0]);
  const snapped = {
    widthM: snapDimension(plan, area, 'widthM', target.widthM),
    depthM: snapDimension(plan, area, 'depthM', target.depthM),
  };
  if (snapped.widthM === current.widthM && snapped.depthM === current.depthM) {
    return { ok: false, reason: 'at-limit', next: placements };
  }

  const place = ({ widthM, depthM }: BarrierDimensions) => {
    const toCenter = rotate(widthM / 2, depthM / 2, current.rotationDeg);
    return new Map(placements).set(getBarrierKey(area), {
      ...current,
      alongM: anchor.alongM + toCenter.alongM,
      lateralM: anchor.lateralM + toCenter.lateralM,
      widthM,
      depthM,
    });
  };
  const isAffordable = (next: BarrierPlacementState) =>
    calculateSpentPoints(plan.areas, next) <= plan.points;

  const full = place(snapped);
  if (isAffordable(full)) return { ok: true, next: full };

  // Grow only part of the way: the largest share of the change the points cover
  const lerp = (share: number) => ({
    widthM: Math.round(current.widthM + (snapped.widthM - current.widthM) * share),
    depthM: Math.round(current.depthM + (snapped.depthM - current.depthM) * share),
  });
  let [low, high] = [0, 1];
  for (let i = 0; i < 20; i += 1) {
    const share = (low + high) / 2;
    if (isAffordable(place(lerp(share)))) low = share;
    else high = share;
  }
  const partial = lerp(low);
  if (partial.widthM === current.widthM && partial.depthM === current.depthM) {
    return { ok: false, reason: 'over-budget', next: placements };
  }
  return { ok: true, next: place(partial) };
}

/** Resize so the inland-right corner lands on `position`. */
export function resizeBarrierToCorner(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea,
  position: Coordinate
): ResizeResult {
  const current = getBarrierFrame(placements, area);
  const anchor = buildFrameCorner(current, CORNERS[0]);
  const cursor = projectToFrame(area, position);
  const reach = rotate(
    cursor.lateralM - anchor.lateralM,
    cursor.alongM - anchor.alongM,
    -current.rotationDeg
  );
  return resizeBarrier(plan, placements, area, { widthM: reach.lateralM, depthM: reach.alongM });
}

/** Turn about the center to `targetDeg`, snapped to `ROTATION_STEP_DEG` and held to the plan's limit. Free. */
export function rotateBarrier(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea,
  targetDeg: number
): BarrierPlacementState {
  const current = getBarrierFrame(placements, area);
  const snappedDeg = Math.round(targetDeg / ROTATION_STEP_DEG) * ROTATION_STEP_DEG;
  const rotationDeg = Math.min(plan.maxRotationDeg, Math.max(-plan.maxRotationDeg, snappedDeg));
  if (rotationDeg === current.rotationDeg) return placements;
  return new Map(placements).set(getBarrierKey(area), { ...current, rotationDeg });
}

/** Turn so the area's depth faces from its center toward `position`. */
export function rotateBarrierToward(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea,
  position: Coordinate
): BarrierPlacementState {
  const current = getBarrierFrame(placements, area);
  const cursor = projectToFrame(area, position);
  const cursorDeg = toDegrees(
    Math.atan2(cursor.lateralM - current.lateralM, cursor.alongM - current.alongM)
  );
  return rotateBarrier(plan, placements, area, cursorDeg);
}

/** Move the area so its center sits on `position`. Moving costs nothing. */
export function moveBarrier(
  placements: BarrierPlacementState,
  area: BarrierArea,
  position: Coordinate
): BarrierPlacementState {
  const { alongM, lateralM } = projectToFrame(area, position);
  return new Map(placements).set(getBarrierKey(area), {
    ...getBarrierFrame(placements, area),
    alongM: Math.round(alongM),
    lateralM: Math.round(lateralM),
  });
}

/** What a click on an area or one of its handles starts; the next map click finishes it */
export type BarrierEditAction = 'move' | 'rotate' | 'resize';

/** The placements once `action` follows the cursor to `position`: what the map previews and a click commits. */
export function applyBarrierEdit(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea,
  action: BarrierEditAction,
  position: Coordinate
): BarrierPlacementState {
  switch (action) {
    case 'move':
      return moveBarrier(placements, area, position);
    case 'rotate':
      return rotateBarrierToward(plan, placements, area, position);
    case 'resize':
      return resizeBarrierToCorner(plan, placements, area, position).next;
  }
}

/**
 * Line the zone's land minefield up behind `area` once an obstacle area edit is
 * confirmed: same turn, same center line, its seaward edge `frontStandoffM` past
 * the obstacle area's inland edge, where breachers wait. The minefield keeps its
 * own size, so no points change. Any other area leaves the placements as they are.
 */
export function alignMinefieldBehind(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea
): BarrierPlacementState {
  const minefield = plan.areas.find(
    (other) => other.zoneName === area.zoneName && other.kind === 'land-minefield'
  );
  if (area.kind !== 'obstacle' || !minefield) return placements;

  const obstacleFrame = getBarrierFrame(placements, area);
  const minefieldFrame = getBarrierFrame(placements, minefield);
  const behind = rotate(
    0,
    obstacleFrame.depthM / 2 + plan.frontStandoffM + minefieldFrame.depthM / 2,
    obstacleFrame.rotationDeg
  );
  return new Map(placements).set(getBarrierKey(minefield), {
    ...minefieldFrame,
    alongM: Math.round(obstacleFrame.alongM + behind.alongM),
    lateralM: Math.round(obstacleFrame.lateralM + behind.lateralM),
    rotationDeg: obstacleFrame.rotationDeg,
  });
}

/** Finish an edit at the clicked `position`, lining the land minefield up behind an edited obstacle area. */
export function commitBarrierEdit(
  plan: BarrierPlan,
  placements: BarrierPlacementState,
  area: BarrierArea,
  action: BarrierEditAction,
  position: Coordinate
): BarrierPlacementState {
  const edited = applyBarrierEdit(plan, placements, area, action, position);
  return alignMinefieldBehind(plan, edited, area);
}

// ============================================================================
// Shapes: what the map draws and Lua receives
// ============================================================================
/** One area as the map draws it and Lua receives it */
export interface BarrierShape extends BarrierFrame {
  area: BarrierArea;
  /** Moved, resized or turned away from where the scenario put it */
  isChanged: boolean;
}

/** Every area at its chosen frame, and whether it differs from where the scenario put it. */
export function buildBarrierShapes(
  plan: BarrierPlan,
  placements: BarrierPlacementState
): BarrierShape[] {
  return plan.areas.map((area) => {
    const frame = getBarrierFrame(placements, area);
    const isChanged =
      frame.alongM !== area.alongM ||
      frame.lateralM !== area.lateralM ||
      frame.rotationDeg !== area.rotationDeg ||
      frame.widthM !== area.widthM ||
      frame.depthM !== area.depthM;
    return { area, ...frame, isChanged };
  });
}

/** Reference points of the areas that moved or changed, which is all Lua needs to touch. */
export function toBarrierPlacements(shapes: BarrierShape[]): LandingAreaPoint[] {
  return shapes
    .filter((shape) => shape.isChanged)
    .flatMap((shape) =>
      buildBarrierVertices(shape).map((vertex, index) => ({
        rpName: shape.area.cornerRpNames[index],
        ...vertex,
      }))
    );
}

// ============================================================================
// Map positions
// ============================================================================
const metersToNm = (meters: number) => meters / NM_TO_METERS;

function buildFramePoint(frame: LaneFrame, { alongM, lateralM }: FrameOffset): Coordinate {
  const along = getPointFromBearing(frame.origin, frame.bearing, metersToNm(alongM));
  return getPointFromBearing(along, frame.bearing + 90, metersToNm(lateralM));
}

export function projectToFrame(frame: LaneFrame, position: Coordinate): FrameOffset {
  const distanceM = calculateDistance(frame.origin, position) * NM_TO_METERS;
  const angle = toRadians(calculateBearing(frame.origin, position) - frame.bearing);
  return { alongM: distanceM * Math.cos(angle), lateralM: distanceM * Math.sin(angle) };
}

/** Rectangle corners: seaward edge left and right, then the inland edge right and left. */
export function buildBarrierVertices(shape: BarrierShape): Coordinate[] {
  return CORNERS.map((corner) => buildFramePoint(shape.area, buildFrameCorner(shape, corner)));
}

/** The inland-right corner, where the resize handle sits. */
export function buildBarrierCorner(shape: BarrierShape): Coordinate {
  return buildBarrierVertices(shape)[2];
}

/** The middle of the inland edge, where the rotate handle sits. */
export function buildBarrierRotateHandle(shape: BarrierShape): Coordinate {
  return buildFramePoint(shape.area, buildFrameCorner(shape, [0, 1]));
}

/** The map's landing zones with every changed area redrawn where it now sits. */
export function applyBarrierPreview(
  zones: LandingZoneOverlay[],
  shapes: BarrierShape[]
): LandingZoneOverlay[] {
  return zones.map((zone) =>
    shapes
      .filter((shape) => shape.isChanged && shape.area.zoneName === zone.name)
      .reduce((preview, shape) => {
        const field = OVERLAY_FIELD_BY_KIND[shape.area.kind];
        return {
          ...preview,
          [field]: buildBarrierVertices(shape).map((vertex, index) => ({
            ...vertex,
            rpName: shape.area.cornerRpNames[index],
          })),
        };
      }, zone)
  );
}

// ============================================================================
// Reading the scenario's areas
// ============================================================================
/**
 * Turn of a 4-point area off the landing bearing, folded into +-45 degrees so
 * width is the side closer to running across the bearing. Each edge votes by
 * its length, so an area that is only roughly rectangular takes its turn from
 * the long sides rather than a short one.
 */
function readRotationDeg(points: FrameOffset[]): number {
  let sumCos = 0;
  let sumSin = 0;
  points.forEach((a, index) => {
    const b = points[(index + 1) % points.length];
    const edgeAlong = b.alongM - a.alongM;
    const edgeLateral = b.lateralM - a.lateralM;
    const lengthM = Math.hypot(edgeAlong, edgeLateral);
    // Four times the angle makes edges a right angle apart, or pointing opposite ways, vote alike
    const fourfold = 4 * Math.atan2(-edgeAlong, edgeLateral);
    sumCos += lengthM * Math.cos(fourfold);
    sumSin += lengthM * Math.sin(fourfold);
  });
  return Math.round((toDegrees(Math.atan2(sumSin, sumCos)) / 4) * 100) / 100;
}

/**
 * Read 4 reference points as a rectangle: size and center from their bounds on
 * its own turned axes, and each point matched to the corner it sits at. Two
 * points on one corner means it is no rectangle, so listing order stands in.
 */
function readRectangle(frame: LaneFrame, points: LandingAreaPoint[]) {
  const offsets = points.map((point) => projectToFrame(frame, point));
  const rotationDeg = readRotationDeg(offsets);
  const turned = offsets.map((offset) => rotate(offset.lateralM, offset.alongM, -rotationDeg));
  const alongs = turned.map((offset) => offset.alongM);
  const laterals = turned.map((offset) => offset.lateralM);
  const [alongMin, alongMax] = [Math.min(...alongs), Math.max(...alongs)];
  const [lateralMin, lateralMax] = [Math.min(...laterals), Math.max(...laterals)];
  const midAlong = (alongMin + alongMax) / 2;
  const midLateral = (lateralMin + lateralMax) / 2;

  const cornerRpNames: string[] = [];
  turned.forEach((offset, index) => {
    const lateralSign = offset.lateralM < midLateral ? -1 : 1;
    const alongSign = offset.alongM < midAlong ? -1 : 1;
    const corner = CORNERS.findIndex(
      ([lateral, along]) => lateral === lateralSign && along === alongSign
    );
    cornerRpNames[corner] = points[index].rpName;
  });
  const isRectangle = CORNERS.every((_, corner) => cornerRpNames[corner] !== undefined);

  const center = rotate(midLateral, midAlong, rotationDeg);
  return {
    alongM: center.alongM,
    lateralM: center.lateralM,
    rotationDeg,
    widthM: lateralMax - lateralMin,
    depthM: alongMax - alongMin,
    cornerRpNames: isRectangle ? cornerRpNames : points.map((point) => point.rpName),
  };
}

/**
 * Every obstacle area and land minefield the player can resize: each zone's
 * 4 overlay reference points read as a rectangle on its lane frame. A zone
 * without a lane origin, or an area missing a point, is left out.
 */
export function buildBarrierPlan(
  zones: LandingZoneOverlay[],
  sideName: string,
  rules: BarrierRules = BARRIER_RULES
): BarrierPlan {
  // Only Taiwan lays the barriers
  const editableZones = sideName === 'Taiwan' ? zones : [];
  const areas = editableZones.flatMap((zone) => {
    const { origin, bearing } = zone;
    if (!origin) return [];

    return (Object.keys(OVERLAY_FIELD_BY_KIND) as BarrierKind[]).flatMap((kind): BarrierArea[] => {
      const points = zone[OVERLAY_FIELD_BY_KIND[kind]];
      if (points.length !== CORNERS.length) return [];

      const rectangle = readRectangle({ origin, bearing }, points);
      return [
        {
          zoneName: zone.name,
          kind,
          origin,
          bearing,
          ...rectangle,
          minWidthM: Math.min(rectangle.widthM, rules.minM.widthM),
          maxWidthM: rectangle.widthM * rules.maxScale.widthM,
          minDepthM: Math.min(rectangle.depthM, rules.minM.depthM),
          maxDepthM: rectangle.depthM * rules.maxScale.depthM,
          pointsPerHa: rules.pointsPerHa[kind],
        },
      ];
    });
  });

  return { ...rules, areas };
}
