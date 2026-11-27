import { describe, expect, it } from 'vitest';
import type { PanelBattery } from '@/types/generated';
import { JAMMER_RANGE_LAYER, buildRangeLayerOptions, toggleRangeLayer } from './rangeLayers';

const battery = (missileSystemType: string) => ({ missileSystemType }) as PanelBattery;

describe('buildRangeLayerOptions', () => {
  it('lists each missile system type once, in first-seen order, then the jammers', () => {
    const options = buildRangeLayerOptions(
      [battery('ascm'), battery('sam'), battery('ascm'), battery('custom')],
      true
    );

    expect(options.map((option) => option.key)).toEqual([
      'ascm',
      'sam',
      'custom',
      JAMMER_RANGE_LAYER,
    ]);
    expect(options[2].label).toBe('CUSTOM');
  });

  it('leaves the jammers out when the side has none', () => {
    expect(buildRangeLayerOptions([battery('sam')], false).map((option) => option.key)).toEqual([
      'sam',
    ]);
  });
});

describe('toggleRangeLayer', () => {
  it('hides a shown layer and shows a hidden one, leaving the input untouched', () => {
    const shown = new Set<string>();
    const hidden = toggleRangeLayer(shown, 'sam');

    expect(hidden.has('sam')).toBe(true);
    expect(toggleRangeLayer(hidden, 'sam').has('sam')).toBe(false);
    expect(shown.size).toBe(0);
  });
});
