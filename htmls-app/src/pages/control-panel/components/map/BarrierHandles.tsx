import { Fragment } from 'react';
import { HandleMarker } from '@/components/map/primitives';
import type { BarrierKind } from '../../logic/barrierRules';
import {
  buildBarrierCorner,
  buildBarrierRotateHandle,
  getBarrierKey,
  type BarrierEditAction,
  type BarrierShape,
} from '../../logic/barrierSizing';

// ============================================================================
// BarrierHandles — per area, a circle on the inland edge to turn it and a square on its inland-right corner to resize it
// ============================================================================
const HANDLE_COLOR_BY_KIND: Record<BarrierKind, string> = {
  obstacle: '#f97316',
  'land-minefield': '#dc2626',
};

interface BarrierHandlesProps {
  shapes: BarrierShape[];
  onEdit: (key: string, action: BarrierEditAction) => void;
}

export function BarrierHandles({ shapes, onEdit }: BarrierHandlesProps) {
  return (
    <>
      {shapes.map((shape) => {
        const key = getBarrierKey(shape.area);
        return (
          <Fragment key={key}>
            <HandleMarker
              variant="rotate"
              position={buildBarrierRotateHandle(shape)}
              color={HANDLE_COLOR_BY_KIND[shape.area.kind]}
              tooltip={`Rotate (${shape.rotationDeg} deg)`}
              onClick={() => onEdit(key, 'rotate')}
            />
            <HandleMarker
              variant="resize"
              position={buildBarrierCorner(shape)}
              color={HANDLE_COLOR_BY_KIND[shape.area.kind]}
              tooltip={`Resize (${Math.round(shape.widthM)} x ${Math.round(shape.depthM)} m)`}
              onClick={() => onEdit(key, 'resize')}
            />
          </Fragment>
        );
      })}
    </>
  );
}
