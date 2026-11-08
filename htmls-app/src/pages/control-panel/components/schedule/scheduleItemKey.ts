// ============================================================================
// Schedule item keys — each timeline item is addressed as `<kind>:<id>`
// (`wave:<name>`, `batch:<index>`), so selection, expansion and jumps share one id
// ============================================================================
export type ScheduleItemKind = 'recon' | 'batch' | 'wave' | 'matrix';

export function toItemKey(kind: ScheduleItemKind, id: string | number): string {
  return `${kind}:${id}`;
}

export function parseItemKey(itemKey: string): { kind: ScheduleItemKind; id: string } {
  const separator = itemKey.indexOf(':');
  return {
    kind: itemKey.slice(0, separator) as ScheduleItemKind,
    id: itemKey.slice(separator + 1),
  };
}

export function toRowId(itemKey: string): string {
  return `schedule-${itemKey}`;
}
