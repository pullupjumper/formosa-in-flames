import type { BarrierKind } from '@pages/control-panel/logic/barrierRules';
import {
  alignMinefieldBehind,
  calculateBarrierCost,
  calculateBreachPasses,
  calculateCrossingM,
  calculateSpentPoints,
  getBarrierKey,
  resizeBarrier,
  rotateBarrier,
  ROTATION_STEP_DEG,
  type BarrierDimension,
  type BarrierPlan,
  type BarrierPlacementState,
  type BarrierShape,
} from '@/pages/control-panel/logic/barrierSizing';

// ============================================================================
// BarrierSection: engineer points plus a width/depth editor per obstacle area and land minefield
// ============================================================================
const KIND_LABELS: Record<BarrierKind, string> = {
  obstacle: 'Obstacle area',
  'land-minefield': 'Land minefield',
};

const REFUSAL_MESSAGES = {
  'at-limit': 'Warning: Area is at its size limit',
  'over-budget': 'Warning: Not enough engineer points',
} as const;
const TURN_LIMIT_MESSAGE = 'Warning: Area is at its turn limit';

interface BarrierSectionProps {
  plan: BarrierPlan;
  /** Each area where it ends up, as the map draws it */
  shapes: BarrierShape[];
  placements: BarrierPlacementState;
  onPlacementsChange: (next: BarrierPlacementState) => void;
  onError: (message: string) => void;
  /** Sizes show but can no longer be changed */
  isReadOnly: boolean;
}

export function BarrierSection({
  plan,
  shapes,
  placements,
  onPlacementsChange,
  onError,
  isReadOnly,
}: BarrierSectionProps) {
  const spent = calculateSpentPoints(plan.areas, placements);

  const handleStep = (shape: BarrierShape, dimension: BarrierDimension, direction: 1 | -1) => {
    const target = {
      widthM: shape.widthM,
      depthM: shape.depthM,
      [dimension]: shape[dimension] + direction * plan.stepM[dimension],
    };
    const result = resizeBarrier(plan, placements, shape.area, target);
    if (result.ok) onPlacementsChange(alignMinefieldBehind(plan, result.next, shape.area));
    else onError(REFUSAL_MESSAGES[result.reason]);
  };

  const handleTurn = (shape: BarrierShape, direction: 1 | -1) => {
    const targetDeg = shape.rotationDeg + direction * ROTATION_STEP_DEG;
    const next = rotateBarrier(plan, placements, shape.area, targetDeg);
    if (next !== placements) onPlacementsChange(alignMinefieldBehind(plan, next, shape.area));
    else onError(TURN_LIMIT_MESSAGE);
  };

  return (
    <div>
      <div className="mb-3 rounded-xs border-2 border-aip-card-border bg-aip-card p-3">
        <div className="flex items-baseline justify-between">
          <span className="text-[11px] font-bold uppercase tracking-wide text-text-secondary">
            Engineer Points
          </span>
          <span className="text-[11px] text-text-secondary">Used {spent}</span>
        </div>
        <div className="mt-1 flex items-baseline gap-1.5">
          <span className="text-2xl font-bold leading-none text-status-success">
            {plan.points - spent}
          </span>
          <span className="text-xs text-text-secondary">/ {plan.points}</span>
        </div>
        {!isReadOnly && (
          <div className="mt-2 text-[10px] text-text-secondary">
            On the map, click an area to move it, its round dot to turn it, or its square corner to
            resize it. Then move the mouse and click again to confirm. ESC cancels.
          </div>
        )}
      </div>

      <div className="space-y-2">
        {shapes.map((shape) => {
          const { area } = shape;
          const cost = calculateBarrierCost(area, shape);
          const crossingM = calculateCrossingM(shape);
          const passes = calculateBreachPasses(crossingM, plan.passDepthM);
          return (
            <div
              key={getBarrierKey(area)}
              className="rounded-xs border-2 border-aip-card-border bg-aip-card p-2.5 text-xs"
            >
              <div className="mb-2 flex items-baseline justify-between">
                <span className="text-[13px] text-text-primary">
                  {area.zoneName} / {KIND_LABELS[area.kind]}
                </span>
                <span className="font-mono text-[11px] text-text-secondary">
                  {cost > 0 ? `+${cost}` : cost} pts
                </span>
              </div>
              <StepControl
                label="Width"
                subtitle={`${Math.round(area.minWidthM)} to ${Math.round(area.maxWidthM)} m`}
                value={`${Math.round(shape.widthM)} m`}
                isReadOnly={isReadOnly}
                onDecrease={() => handleStep(shape, 'widthM', -1)}
                onIncrease={() => handleStep(shape, 'widthM', 1)}
              />
              <StepControl
                label="Depth"
                subtitle={`${Math.round(crossingM)} m to cross: ${passes} breach ${passes === 1 ? 'pass' : 'passes'}, ${plan.passDepthM} m each`}
                value={`${Math.round(shape.depthM)} m`}
                isReadOnly={isReadOnly}
                onDecrease={() => handleStep(shape, 'depthM', -1)}
                onIncrease={() => handleStep(shape, 'depthM', 1)}
              />
              <StepControl
                label="Turn"
                subtitle={`Up to ${plan.maxRotationDeg} deg off the landing line, free`}
                value={`${shape.rotationDeg} deg`}
                isReadOnly={isReadOnly}
                onDecrease={() => handleTurn(shape, -1)}
                onIncrease={() => handleTurn(shape, 1)}
              />
            </div>
          );
        })}
      </div>
    </div>
  );
}

// ============================================================================
// StepControl
// ============================================================================
interface StepControlProps {
  label: string;
  subtitle: string;
  value: string;
  /** Hides the step buttons, leaving the value */
  isReadOnly: boolean;
  onDecrease: () => void;
  onIncrease: () => void;
}

const STEP_BUTTON_CLASSES =
  'flex h-6 w-6 items-center justify-center border font-bold border-aip-card-border bg-aip-panel hover:border-aip-link hover:bg-aip-link';

function StepControl({
  label,
  subtitle,
  value,
  isReadOnly,
  onDecrease,
  onIncrease,
}: StepControlProps) {
  return (
    <div className="mb-1 flex items-center justify-between border-b border-aip-card-border/50 py-1">
      <div className="flex-1">
        <div className="text-xs font-semibold">{label}</div>
        <div className="text-[10px] text-text-secondary">{subtitle}</div>
      </div>
      <div className="flex items-center gap-1.5">
        {!isReadOnly && (
          <button className={STEP_BUTTON_CLASSES} onClick={onDecrease}>
            -
          </button>
        )}
        <div className="min-w-14 text-center text-xs font-semibold">{value}</div>
        {!isReadOnly && (
          <button className={STEP_BUTTON_CLASSES} onClick={onIncrease}>
            +
          </button>
        )}
      </div>
    </div>
  );
}
