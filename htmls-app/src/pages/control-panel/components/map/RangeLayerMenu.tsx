import { useEffect, useRef, useState } from 'react';
import type { RangeLayerKey, RangeLayerOption } from '../../logic/rangeLayers';

// ============================================================================
// RangeLayerMenu — dropdown of checkboxes that show or hide range circles by system type
// ============================================================================
interface RangeLayerMenuProps {
  options: RangeLayerOption[];
  hiddenLayers: ReadonlySet<RangeLayerKey>;
  onToggle: (key: RangeLayerKey) => void;
}

/** Top-left of the map, right of the coordinate search; the list opens below without moving the button */
export function RangeLayerMenu({ options, hiddenLayers, onToggle }: RangeLayerMenuProps) {
  const [isOpen, setIsOpen] = useState(false);
  const menuRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!isOpen) return;
    const handlePointerDown = (event: PointerEvent) => {
      if (!menuRef.current?.contains(event.target as Node)) setIsOpen(false);
    };
    document.addEventListener('pointerdown', handlePointerDown);
    return () => document.removeEventListener('pointerdown', handlePointerDown);
  }, [isOpen]);

  if (options.length === 0) return null;

  const shownCount = options.filter((option) => !hiddenLayers.has(option.key)).length;

  return (
    <div ref={menuRef} className="absolute top-2.5 left-80 z-1100 text-xs text-map-control-text">
      <button
        type="button"
        onClick={() => setIsOpen((wasOpen) => !wasOpen)}
        className="cursor-pointer rounded-xs border border-map-control-border bg-map-control-bg px-2 py-1"
      >
        Range Layers ({shownCount}/{options.length}) {isOpen ? '▴' : '▾'}
      </button>
      {isOpen && (
        <div className="absolute top-full left-0 mt-1 flex flex-col gap-1 rounded-xs border border-map-control-border bg-map-control-bg p-2 shadow-[0_1px_3px_rgba(0,0,0,0.45)]">
          {options.map(({ key, label }) => (
            <label key={key} className="flex cursor-pointer items-center gap-2 whitespace-nowrap">
              <input
                type="checkbox"
                checked={!hiddenLayers.has(key)}
                onChange={() => onToggle(key)}
              />
              {label}
            </label>
          ))}
        </div>
      )}
    </div>
  );
}
