import type { PanelBattery } from '@/types/generated';
import { CONFIG } from '@/constants/controlPanel';

/** A missile system type key, or the GNSS jammers */
export type RangeLayerKey = string;

export const JAMMER_RANGE_LAYER: RangeLayerKey = 'jammer';

export interface RangeLayerOption {
  key: RangeLayerKey;
  label: string;
}

/** One option per missile system type, in the order each first appears, then the jammers when there are any */
export function buildRangeLayerOptions(
  batteries: PanelBattery[],
  hasJammers: boolean
): RangeLayerOption[] {
  const types = [...new Set(batteries.map((battery) => battery.missileSystemType))];
  const options = types.map((type) => ({
    key: type,
    label: CONFIG.WEAPON_NAMES[type] || type.toUpperCase(),
  }));
  return hasJammers ? [...options, { key: JAMMER_RANGE_LAYER, label: 'GPS Jammer' }] : options;
}

/** Show a hidden layer or hide a shown one. Every layer starts hidden. */
export function toggleRangeLayer(
  shownLayers: ReadonlySet<RangeLayerKey>,
  key: RangeLayerKey
): ReadonlySet<RangeLayerKey> {
  const next = new Set(shownLayers);
  if (!next.delete(key)) next.add(key);
  return next;
}
