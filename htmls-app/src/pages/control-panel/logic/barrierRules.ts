/**
 * How far and at what price Taiwan may move, resize and turn each zone's
 * obstacle area and land minefield before the war. Values are provisional,
 * pending in-game tuning.
 */

export type BarrierKind = 'obstacle' | 'land-minefield';

export const BARRIER_RULES = {
  /** Engineer points Taiwan starts with */
  points: 300,
  /** Change per click (m) */
  stepM: { widthM: 100, depthM: 20 },
  /** Smallest size (m); a scenario area already smaller keeps its own size as the floor */
  minM: { widthM: 200, depthM: 100 },
  /** Largest size, as a multiple of the scenario's own size */
  maxScale: { widthM: 4, depthM: 2 },
  /** Furthest an area may turn off the landing bearing, either way (degrees) */
  maxRotationDeg: 45,
  /** Points per hectare above the scenario's own area; shrinking refunds at the same rate */
  pointsPerHa: { obstacle: 1, 'land-minefield': 2 } satisfies Record<BarrierKind, number>,
  // Lua's breach and lane timing use these two too; spec/modules/landingOps/barrierRules_spec.lua keeps them equal
  /** Depth one breach pass opens, `config.red.amphibOps.breachPassDepthM` (m) */
  passDepthM: 100,
  /** Gap between an obstacle area's inland edge and its land minefield, `config.red.amphibOps.landMine.frontStandoffM` (m) */
  frontStandoffM: 50,
};

export type BarrierRules = typeof BARRIER_RULES;
