import { describe, expect, it } from 'vitest';
import type { LandingAreaPoint, LandingZoneOverlay } from '@/types/generated';
import { BARRIER_RULES, type BarrierRules } from './barrierRules';
import { calculateBearing, calculateDistance, NM_TO_METERS } from '@/utils/geo';
import {
  alignMinefieldBehind,
  applyBarrierPreview,
  buildBarrierPlan,
  buildBarrierCorner,
  buildBarrierShapes,
  buildBarrierRotateHandle,
  buildBarrierVertices,
  commitBarrierEdit,
  calculateBreachPasses,
  calculateCrossingM,
  calculateSpentPoints,
  getBarrierFrame,
  getBarrierKey,
  applyBarrierEdit,
  moveBarrier,
  resizeBarrier,
  resizeBarrierToCorner,
  rotateBarrier,
  rotateBarrierToward,
  toBarrierPlacements,
  type BarrierArea,
  type BarrierPlacementState,
  type BarrierPlan,
} from './barrierSizing';

const OBSTACLE: BarrierArea = {
  zoneName: 'Sishu',
  kind: 'obstacle',
  origin: { latitude: 23.5, longitude: 120.1 },
  bearing: 73,
  alongM: 100,
  lateralM: 0,
  rotationDeg: 0,
  widthM: 1000,
  depthM: 200,
  minWidthM: 200,
  maxWidthM: 2000,
  minDepthM: 100,
  maxDepthM: 400,
  pointsPerHa: 1,
  cornerRpNames: ['A', 'B', 'C', 'D'],
};
const MINEFIELD: BarrierArea = {
  ...OBSTACLE,
  kind: 'land-minefield',
  alongM: 400,
  pointsPerHa: 2,
  cornerRpNames: ['M1', 'M2', 'M3', 'M4'],
};
const PLAN: BarrierPlan = {
  ...BARRIER_RULES,
  points: 10,
  stepM: { widthM: 50, depthM: 50 },
  areas: [OBSTACLE, MINEFIELD],
};
const RICH: BarrierPlan = { ...PLAN, points: 1000 };
const NONE: BarrierPlacementState = new Map();

function distanceMeters(...[from, to]: Parameters<typeof calculateDistance>): number {
  return calculateDistance(from, to) * NM_TO_METERS;
}

function findShape(placements: BarrierPlacementState, area: BarrierArea) {
  return buildBarrierShapes(PLAN, placements).find((shape) => shape.area === area)!;
}

describe('resizeBarrier', () => {
  it('charges hectares added past the scenario size', () => {
    const result = resizeBarrier(PLAN, NONE, OBSTACLE, { widthM: 1000, depthM: 250 });

    expect(result.ok).toBe(true);
    // 1000 m x 50 m more = 5 ha at 1 point
    expect(calculateSpentPoints(PLAN.areas, result.next)).toBe(5);
  });

  it('refunds points when an area shrinks, so they can grow another one', () => {
    const shrunk = resizeBarrier(PLAN, NONE, OBSTACLE, { widthM: 1000, depthM: 150 }).next;
    expect(calculateSpentPoints(PLAN.areas, shrunk)).toBe(-5);

    const grown = resizeBarrier(PLAN, shrunk, MINEFIELD, { widthM: 1000, depthM: 250 });
    // 5 ha at 2 points = 10, less the 5 refunded
    expect(calculateSpentPoints(PLAN.areas, grown.next)).toBe(5);
  });

  it('keeps the seaward edge and the left side where they were', () => {
    const { next } = resizeBarrier(RICH, NONE, OBSTACLE, { widthM: 1200, depthM: 300 });

    const frame = getBarrierFrame(next, OBSTACLE);
    // Seaward-left corner stays at 0 m inland, 500 m left: the center follows the growth
    expect(frame.alongM).toBeCloseTo(150, 6);
    expect(frame.lateralM).toBeCloseTo(100, 6);
    expect(frame).toMatchObject({ widthM: 1200, depthM: 300 });
  });

  it('snaps to whole steps from the scenario size', () => {
    const { next } = resizeBarrier(RICH, NONE, OBSTACLE, { widthM: 1080, depthM: 200 });

    expect(getBarrierFrame(next, OBSTACLE).widthM).toBe(1100);
  });

  it('shrinks all the way to the minimum', () => {
    const { next } = resizeBarrier(PLAN, NONE, OBSTACLE, { widthM: 0, depthM: 0 });

    expect(getBarrierFrame(next, OBSTACLE)).toMatchObject({ widthM: 200, depthM: 100 });
  });

  it('grows only as far as the points left can pay for', () => {
    // 10 points buy 5 ha of minefield: about 50 m more depth, not the 150 m asked
    const { ok, next } = resizeBarrier(PLAN, NONE, MINEFIELD, { widthM: 1000, depthM: 350 });

    expect(ok).toBe(true);
    expect(getBarrierFrame(next, MINEFIELD).depthM).toBeGreaterThanOrEqual(250);
    expect(getBarrierFrame(next, MINEFIELD).depthM).toBeLessThan(255);
    expect(calculateSpentPoints(PLAN.areas, next)).toBeLessThanOrEqual(PLAN.points);
  });

  it('refuses growth when no points are left', () => {
    const spent = resizeBarrier(PLAN, NONE, MINEFIELD, { widthM: 1000, depthM: 350 }).next;

    expect(resizeBarrier(PLAN, spent, MINEFIELD, { widthM: 1000, depthM: 400 })).toEqual({
      ok: false,
      reason: 'over-budget',
      next: spent,
    });
  });

  it('stops at the area limit', () => {
    const atLimit = resizeBarrier(RICH, NONE, OBSTACLE, { widthM: 9000, depthM: 9000 }).next;

    expect(getBarrierFrame(atLimit, OBSTACLE)).toMatchObject({ widthM: 2000, depthM: 400 });
    expect(resizeBarrier(RICH, atLimit, OBSTACLE, { widthM: 9000, depthM: 9000 })).toMatchObject({
      ok: false,
      reason: 'at-limit',
    });
  });
});

describe('resizeBarrierToCorner', () => {
  it('sets width and depth together from where the corner was dropped', () => {
    const corner = buildBarrierCorner({
      area: OBSTACLE,
      alongM: 150,
      lateralM: 250,
      rotationDeg: 0,
      widthM: 1500,
      depthM: 300,
      isChanged: true,
    });

    const { next } = resizeBarrierToCorner(RICH, NONE, OBSTACLE, corner);

    const frame = getBarrierFrame(next, OBSTACLE);
    expect(frame.widthM).toBe(1500);
    expect(frame.depthM).toBe(300);
    expect(frame.lateralM).toBeCloseTo(250, 0);
  });

  it('reads the corner on the turned axes of a turned area', () => {
    const turned = rotateBarrier(RICH, NONE, OBSTACLE, 30);
    const expected = resizeBarrier(RICH, turned, OBSTACLE, { widthM: 1500, depthM: 300 }).next;
    const corner = buildBarrierCorner(findShape(expected, OBSTACLE));

    const { next } = resizeBarrierToCorner(RICH, turned, OBSTACLE, corner);

    const frame = getBarrierFrame(next, OBSTACLE);
    expect(frame).toMatchObject({ rotationDeg: 30, widthM: 1500, depthM: 300 });
    expect(frame.alongM).toBeCloseTo(getBarrierFrame(expected, OBSTACLE).alongM, 0);
    expect(frame.lateralM).toBeCloseTo(getBarrierFrame(expected, OBSTACLE).lateralM, 0);
  });
});

describe('moveBarrier', () => {
  it('puts the center on the cursor and costs nothing', () => {
    const target = buildBarrierRotateHandle({
      ...findShape(NONE, OBSTACLE),
      depthM: 0,
      alongM: 300,
    });

    const moved = moveBarrier(NONE, OBSTACLE, target);

    expect(getBarrierFrame(moved, OBSTACLE).alongM).toBe(300);
    expect(getBarrierFrame(moved, OBSTACLE).lateralM).toBeCloseTo(0, 6);
    expect(calculateSpentPoints(PLAN.areas, moved)).toBe(0);
  });
});

describe('applyBarrierEdit', () => {
  it('runs the edit the clicked handle started', () => {
    const position = buildBarrierCorner({ ...findShape(NONE, OBSTACLE), rotationDeg: 20 });

    expect(applyBarrierEdit(RICH, NONE, OBSTACLE, 'rotate', position)).toEqual(
      rotateBarrierToward(RICH, NONE, OBSTACLE, position)
    );
    expect(applyBarrierEdit(RICH, NONE, OBSTACLE, 'move', position)).toEqual(
      moveBarrier(NONE, OBSTACLE, position)
    );
  });
});

describe('alignMinefieldBehind', () => {
  it('lines the land minefield up 50 m behind the obstacle area, turned the same way', () => {
    const turned = rotateBarrier(RICH, NONE, OBSTACLE, 30);

    const aligned = alignMinefieldBehind(RICH, turned, OBSTACLE);

    const minefield = getBarrierFrame(aligned, MINEFIELD);
    // Centers 100 + 50 + 100 = 250 m apart along the obstacle area's turned depth
    expect(minefield.rotationDeg).toBe(30);
    expect(minefield.alongM).toBe(Math.round(100 + 250 * Math.cos(Math.PI / 6)));
    expect(minefield.lateralM).toBe(Math.round(250 * Math.sin(Math.PI / 6)));
    expect(minefield).toMatchObject({ widthM: 1000, depthM: 200 });
    expect(calculateSpentPoints(PLAN.areas, aligned)).toBe(
      calculateSpentPoints(PLAN.areas, turned)
    );
  });

  it('leaves the obstacle area alone when the land minefield is the one edited', () => {
    const moved = moveBarrier(NONE, MINEFIELD, OBSTACLE.origin);

    expect(alignMinefieldBehind(RICH, moved, MINEFIELD)).toBe(moved);
  });
});

describe('commitBarrierEdit', () => {
  it('lines the land minefield up only once the obstacle area edit is confirmed', () => {
    const position = buildBarrierCorner({ ...findShape(NONE, OBSTACLE), alongM: 600 });

    const previewed = applyBarrierEdit(RICH, NONE, OBSTACLE, 'move', position);
    const committed = commitBarrierEdit(RICH, NONE, OBSTACLE, 'move', position);

    expect(getBarrierFrame(previewed, MINEFIELD)).toEqual(getBarrierFrame(NONE, MINEFIELD));
    expect(getBarrierFrame(committed, MINEFIELD)).toEqual(
      getBarrierFrame(alignMinefieldBehind(RICH, previewed, OBSTACLE), MINEFIELD)
    );
  });
});

describe('buildBarrierShapes', () => {
  it('leaves untouched areas where the scenario put them', () => {
    expect(buildBarrierShapes(PLAN, NONE).map((shape) => shape.isChanged)).toEqual([false, false]);
  });

  it('lets the two areas overlap', () => {
    const overlapping = moveBarrier(NONE, MINEFIELD, OBSTACLE.origin);

    expect(findShape(overlapping, MINEFIELD).alongM).toBe(0);
  });
});

describe('toBarrierPlacements', () => {
  it('sends each corner of only the areas that changed, under its own reference point', () => {
    const deeper = resizeBarrier(RICH, NONE, OBSTACLE, { widthM: 1000, depthM: 300 }).next;

    const points = toBarrierPlacements(buildBarrierShapes(PLAN, deeper));

    expect(points.map((point) => point.rpName)).toEqual(['A', 'B', 'C', 'D']);
    expect(points).toEqual(
      buildBarrierVertices(findShape(deeper, OBSTACLE)).map((vertex, index) => ({
        rpName: OBSTACLE.cornerRpNames[index],
        ...vertex,
      }))
    );
  });

  it('sends nothing once an area is back where it started', () => {
    const grown = resizeBarrier(PLAN, NONE, OBSTACLE, { widthM: 1050, depthM: 200 }).next;
    const back = resizeBarrier(PLAN, grown, OBSTACLE, { widthM: 1000, depthM: 200 }).next;

    expect(toBarrierPlacements(buildBarrierShapes(PLAN, back))).toEqual([]);
  });
});

describe('rotateBarrier', () => {
  it('turns about the center in whole steps, free of points', () => {
    const turned = rotateBarrier(PLAN, NONE, OBSTACLE, 22);

    expect(getBarrierFrame(turned, OBSTACLE)).toMatchObject({ alongM: 100, rotationDeg: 20 });
    expect(calculateSpentPoints(PLAN.areas, turned)).toBe(0);
  });

  it('stops at the turn limit', () => {
    expect(getBarrierFrame(rotateBarrier(PLAN, NONE, OBSTACLE, -80), OBSTACLE).rotationDeg).toBe(
      -45
    );
  });

  it('faces the cursor, measured from the center', () => {
    const handle = buildBarrierRotateHandle({ ...findShape(NONE, OBSTACLE), rotationDeg: 15 });

    const turned = rotateBarrierToward(PLAN, NONE, OBSTACLE, handle);

    expect(getBarrierFrame(turned, OBSTACLE).rotationDeg).toBe(15);
  });
});

describe('calculateCrossingM', () => {
  it('is the depth when squared to the landing line, longer when turned', () => {
    expect(calculateCrossingM(findShape(NONE, OBSTACLE))).toBeCloseTo(200, 6);
    expect(calculateCrossingM({ ...findShape(NONE, OBSTACLE), rotationDeg: 30 })).toBeCloseTo(
      200 / Math.cos(Math.PI / 6),
      6
    );
  });
});

describe('calculateBreachPasses', () => {
  it('takes one pass per passDepthM, at least one', () => {
    expect(calculateBreachPasses(40, 100)).toBe(1);
    expect(calculateBreachPasses(100, 100)).toBe(1);
    expect(calculateBreachPasses(240, 100)).toBe(3);
  });
});

describe('buildBarrierVertices', () => {
  it('spans the width across the bearing and the depth inland from the seaward edge', () => {
    const [nearLeft, nearRight, farRight, farLeft] = buildBarrierVertices(
      findShape(NONE, OBSTACLE)
    );

    expect(distanceMeters(nearLeft, nearRight)).toBeCloseTo(1000, 0);
    expect(distanceMeters(nearRight, farRight)).toBeCloseTo(200, 0);
    expect(distanceMeters(farLeft, nearLeft)).toBeCloseTo(200, 0);
    expect(calculateBearing(nearRight, farRight)).toBeCloseTo(73, 0);
  });
});

describe('applyBarrierPreview', () => {
  const zone: LandingZoneOverlay = {
    name: 'Sishu',
    bearing: OBSTACLE.bearing,
    obstacleArea: ['A', 'B', 'C', 'D'].map((rpName) => ({ rpName, latitude: 0, longitude: 0 })),
    landMinefieldArea: [],
    seaMinefieldArea: [],
    lanes: [],
  };

  it('redraws a changed area under each corner reference point name', () => {
    const wider = resizeBarrier(PLAN, NONE, OBSTACLE, { widthM: 1050, depthM: 200 }).next;

    const [preview] = applyBarrierPreview([zone], buildBarrierShapes(PLAN, wider));

    expect(preview.obstacleArea.map((point) => point.rpName)).toEqual(['A', 'B', 'C', 'D']);
    expect(distanceMeters(preview.obstacleArea[0], preview.obstacleArea[1])).toBeCloseTo(1050, 0);
    expect(preview.landMinefieldArea).toBe(zone.landMinefieldArea);
  });

  it('leaves untouched zones as they are', () => {
    expect(applyBarrierPreview([zone], buildBarrierShapes(PLAN, NONE))[0]).toBe(zone);
  });
});

it('keys areas by zone and kind', () => {
  expect(getBarrierKey(MINEFIELD)).toBe('Sishu/land-minefield');
});

describe('buildBarrierPlan', () => {
  const RULES: BarrierRules = {
    ...BARRIER_RULES,
    points: 100,
    stepM: { widthM: 100, depthM: 20 },
    minM: { widthM: 200, depthM: 100 },
    maxScale: { widthM: 4, depthM: 2 },
  };

  /** A rectangle's corners, seaward left and right then inland right and left, named `prefix`1-4 */
  function placeRectangle(prefix: string, frame: BarrierFrameInput): LandingAreaPoint[] {
    const area = { ...OBSTACLE, ...frame };
    return buildBarrierVertices({ area, ...area, isChanged: false }).map((vertex, index) => ({
      rpName: `${prefix}${index + 1}`,
      ...vertex,
    }));
  }
  type BarrierFrameInput = Pick<
    BarrierArea,
    'alongM' | 'lateralM' | 'rotationDeg' | 'widthM' | 'depthM'
  >;

  function buildZone(obstacleArea: LandingAreaPoint[]): LandingZoneOverlay {
    return {
      name: 'Sishu',
      origin: OBSTACLE.origin,
      bearing: OBSTACLE.bearing,
      obstacleArea,
      landMinefieldArea: placeRectangle('M', {
        alongM: 550,
        lateralM: 0,
        rotationDeg: 0,
        widthM: 1600,
        depthM: 100,
      }),
      seaMinefieldArea: [],
      lanes: [],
    };
  }
  const SQUARE = placeRectangle('O', {
    alongM: 220,
    lateralM: 0,
    rotationDeg: 0,
    widthM: 2000,
    depthM: 240,
  });

  function findArea(plan: BarrierPlan, kind: BarrierArea['kind']) {
    return plan.areas.find((area) => area.kind === kind);
  }

  it('reads each area where the scenario puts it, with its size limits', () => {
    const plan = buildBarrierPlan([buildZone(SQUARE)], 'Taiwan', RULES);

    expect(plan).toMatchObject({ points: 100, stepM: { widthM: 100, depthM: 20 } });
    const obstacle = findArea(plan, 'obstacle')!;
    expect(obstacle.alongM).toBeCloseTo(220, 0);
    expect(obstacle.lateralM).toBeCloseTo(0, 0);
    expect(obstacle.rotationDeg).toBeCloseTo(0, 1);
    expect(obstacle.widthM).toBeCloseTo(2000, 0);
    expect(obstacle.depthM).toBeCloseTo(240, 0);
    expect(obstacle).toMatchObject({ minWidthM: 200, minDepthM: 100, pointsPerHa: 1 });
    expect(obstacle.maxWidthM).toBeCloseTo(8000, 0);
    expect(obstacle.cornerRpNames).toEqual(['O1', 'O2', 'O3', 'O4']);
    // The minefield ships 100 m deep, at the configured minimum already
    expect(findArea(plan, 'land-minefield')!.minDepthM).toBeCloseTo(100, 0);
  });

  it('skips an area that is not 4 reference points, and a zone with no lane origin', () => {
    expect(
      findArea(buildBarrierPlan([buildZone(SQUARE.slice(0, 3))], 'Taiwan', RULES), 'obstacle')
    ).toBeUndefined();
    expect(
      buildBarrierPlan([{ ...buildZone(SQUARE), origin: undefined }], 'Taiwan', RULES).areas
    ).toEqual([]);
  });

  it('gives a side that lays no barriers nothing to resize', () => {
    expect(buildBarrierPlan([buildZone(SQUARE)], 'China', RULES).areas).toEqual([]);
  });

  it('reads a turned area back as the same turn, size and center', () => {
    const turned = { alongM: 300, lateralM: 100, rotationDeg: -30, widthM: 2000, depthM: 240 };

    const obstacle = findArea(
      buildBarrierPlan([buildZone(placeRectangle('O', turned))], 'Taiwan', RULES),
      'obstacle'
    )!;

    expect(obstacle.rotationDeg).toBeCloseTo(-30, 1);
    expect(obstacle.widthM).toBeCloseTo(2000, 0);
    expect(obstacle.depthM).toBeCloseTo(240, 0);
    expect(obstacle.alongM).toBeCloseTo(300, 0);
    expect(obstacle.lateralM).toBeCloseTo(100, 0);
  });

  it('matches every reference point to its own corner, whichever corner the list starts from', () => {
    const [seawardLeft, seawardRight, inlandRight, inlandLeft] = SQUARE;

    const obstacle = findArea(
      buildBarrierPlan(
        [buildZone([inlandRight, seawardRight, seawardLeft, inlandLeft])],
        'Taiwan',
        RULES
      ),
      'obstacle'
    )!;

    expect(obstacle.cornerRpNames).toEqual(['O1', 'O2', 'O3', 'O4']);
    expect(obstacle.rotationDeg).toBeCloseTo(0, 1);
    expect(obstacle.widthM).toBeCloseTo(2000, 0);
  });

  it('reads the points it sent Lua back as the frame the player chose', () => {
    const plan = buildBarrierPlan([buildZone(SQUARE)], 'Taiwan', { ...RULES, points: 1000 });
    const obstacle = findArea(plan, 'obstacle')!;
    const edited = rotateBarrier(
      plan,
      resizeBarrier(plan, NONE, obstacle, { widthM: 2500, depthM: 300 }).next,
      obstacle,
      -20
    );
    const sent = toBarrierPlacements(buildBarrierShapes(plan, edited)).filter((point) =>
      point.rpName.startsWith('O')
    );

    const reread = findArea(buildBarrierPlan([buildZone(sent)], 'Taiwan', RULES), 'obstacle')!;

    const chosen = getBarrierFrame(edited, obstacle);
    expect(reread.rotationDeg).toBeCloseTo(chosen.rotationDeg, 1);
    expect(reread.widthM).toBeCloseTo(chosen.widthM, 0);
    expect(reread.depthM).toBeCloseTo(chosen.depthM, 0);
    expect(reread.alongM).toBeCloseTo(chosen.alongM, 0);
    expect(reread.lateralM).toBeCloseTo(chosen.lateralM, 0);
    expect(reread.cornerRpNames).toEqual(obstacle.cornerRpNames);
  });

  it('takes the turn from the long sides of an area that is only roughly a rectangle', () => {
    const at = (rpName: string, alongM: number, lateralM: number) => ({
      ...placeRectangle(rpName, { alongM, lateralM, rotationDeg: 0, widthM: 0, depthM: 0 })[0],
      rpName,
    });
    // Long sides square to the bearing, 200 m apart; the right side slants 100 m, and the list starts on it
    const rough = [
      at('O1', 100, 1000),
      at('O2', 300, 1100),
      at('O3', 300, -1000),
      at('O4', 100, -1000),
    ];

    const obstacle = findArea(buildBarrierPlan([buildZone(rough)], 'Taiwan', RULES), 'obstacle')!;

    expect(Math.abs(obstacle.rotationDeg)).toBeLessThan(3);
    expect(Math.abs(obstacle.depthM - 200)).toBeLessThan(60);
    expect(Math.abs(obstacle.widthM - 2100)).toBeLessThan(20);
  });
});
