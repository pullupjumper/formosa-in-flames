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
  it('shows a hidden layer and hides a shown one, leaving the input untouched', () => {
    const none = new Set<string>();
    const shown = toggleRangeLayer(none, 'sam');

    expect(shown.has('sam')).toBe(true);
    expect(toggleRangeLayer(shown, 'sam').has('sam')).toBe(false);
    expect(none.size).toBe(0);
  });
});
