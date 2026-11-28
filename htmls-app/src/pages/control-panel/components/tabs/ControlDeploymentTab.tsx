import { useCallback, useMemo, useState } from 'react';
import type { BarrierKind } from '@pages/control-panel/logic/barrierRules';
import type { Coordinate } from '@/types/geo';
import { DeploymentMap } from '@pages/control-panel/components/map/DeploymentMap';
import { toControlPanelResult } from '@/pages/control-panel/logic/deploymentPayload';
import { submitDeployment, type ControlPanelPayload } from '../../logic/controlPanelPayload';
import type { DeploymentSession } from '@pages/control-panel/hooks/useDeploymentSession';
import { useBatteryGroups } from '@pages/control-panel/hooks/useBatteryGroups';
import { useC2Nodes } from '@pages/control-panel/hooks/useC2Nodes';
import { useDeploymentState } from '@pages/control-panel/hooks/useDeploymentState';
import { Panel } from '@pages/control-panel/components/shared/Panel';
import { JammerSection } from '@pages/control-panel/components/sections/JammerSection';
import { LandingUnitsSection } from '@pages/control-panel/components/sections/LandingUnitsSection';
import { MapStatusBar } from '@pages/control-panel/components/map/MapStatusBar';
import { RangeLayerMenu } from '@pages/control-panel/components/map/RangeLayerMenu';
import {
  buildRangeLayerOptions,
  toggleRangeLayer,
  type RangeLayerKey,
} from '@pages/control-panel/logic/rangeLayers';
import { SubmitBar } from '@pages/control-panel/components/shared/SubmitBar';
import { SignalSection } from '@pages/control-panel/components/sections/SignalSection';
import { C2NodesSection } from '@pages/control-panel/components/sections/C2NodesSection';
import { AircraftBasesSection } from '@pages/control-panel/components/sections/AircraftBasesSection';
import { BatterySection } from '@pages/control-panel/components/sections/BatterySection';
import { BarrierSection } from '@pages/control-panel/components/sections/BarrierSection';
import {
  applyBarrierPreview,
  buildBarrierShapes,
  calculateSpentPoints,
  applyBarrierEdit,
  commitBarrierEdit,
  getBarrierKey,
  toBarrierPlacements,
  type BarrierEditAction,
} from '@pages/control-panel/logic/barrierSizing';
import { ResizeHandle } from '@pages/control-panel/components/shared/ResizeHandle';

const MIN_SIDEBAR_WIDTH = 300;
const MAX_SIDEBAR_WIDTH = 900;
const DEFAULT_SIDEBAR_WIDTH = 650;

interface ControlDeploymentTabProps {
  /** Injected payload; its airbases are the untouched budget floor. See BaseEditor. */
  payload: ControlPanelPayload;
  /** What the player has deployed and spent so far; lives above the tabs */
  session: DeploymentSession;
  shouldShowLandingUnits: boolean;
  /** Jammers, batteries and aircraft can be inspected but not changed; EMCON stays editable */
  isDeploymentLocked: boolean;
}

/**
 * Deployment tab, AIP-terminal style: stacked panels on the left (jammers,
 * batteries, aircraft), map on the right.
 */
export function ControlDeploymentTab({
  payload,
  session,
  shouldShowLandingUnits,
  isDeploymentLocked,
}: ControlDeploymentTabProps) {
  const { jammers, sideName, signals, landingUnits, landingZones, barrierPlan } = payload;
  const {
    airbases,
    budget,
    deployedBatteries,
    injectedBatteries,
    deployedJammers,
    barrierPlacements,
    setBarrierPlacements,
    setBudget: onBudgetChange,
    updateAirbase: onUpdateAirbase,
  } = session;
  const shouldValidateTaiwanBoundary = sideName === 'Taiwan';
  const barrierAreaByKey = useMemo(
    () => new Map(barrierPlan.areas.map((area) => [getBarrierKey(area), area])),
    [barrierPlan]
  );
  const handleEditBarrier = useCallback(
    (key: string, action: BarrierEditAction, position: Coordinate) => {
      const area = barrierAreaByKey.get(key);
      if (!area) return;
      setBarrierPlacements((placements) =>
        commitBarrierEdit(barrierPlan, placements, area, action, position)
      );
    },
    [barrierPlan, barrierAreaByKey, setBarrierPlacements]
  );
  const batteries = useBatteryGroups(payload, deployedBatteries);
  const c2 = useC2Nodes(payload, batteries.samBatteries);
  const deployment = useDeploymentState({
    jammers,
    deployedBatteries,
    deployedJammers,
    shouldValidateTaiwanBoundary,
    isLocked: isDeploymentLocked,
    validateMissilePosition: c2.validateMissilePosition,
    onDeployBattery: session.deployBattery,
    onUndeploySystem: session.undeployBattery,
    onDeployJammer: session.deployJammer,
    onUndeployJammer: session.undeployJammer,
    onEditBarrier: handleEditBarrier,
  });
  const { isPlacementActive, coordinates, status } = deployment;

  // The host input holds the last submitted result; it goes stale as soon as any
  // input of that result changes, so remember which inputs it was built from
  const resultInputs = [
    budget,
    airbases,
    deployedJammers,
    deployedBatteries,
    c2.samWeaponsFreeChoice,
    barrierPlacements,
  ];
  const [submittedInputs, setSubmittedInputs] = useState<unknown[] | null>(null);
  const isSubmitted =
    submittedInputs !== null && submittedInputs.every((input, i) => input === resultInputs[i]);

  const handleSubmit = () => {
    const result = toControlPanelResult({
      budget,
      airbases,
      jammers,
      deployedJammers,
      deployedBatteries,
      injectedBatteries,
      barriers: toBarrierPlacements(buildBarrierShapes(barrierPlan, barrierPlacements)),
    });
    const doctrine = c2.buildEmconResult();
    console.log('Export data:', result, doctrine);
    if (submitDeployment(result, doctrine)) setSubmittedInputs(resultInputs);
  };

  const [sidebarWidth, setSidebarWidth] = useState(DEFAULT_SIDEBAR_WIDTH);

  const rangeLayerOptions = useMemo(
    () => buildRangeLayerOptions(payload.batteries, jammers.length > 0),
    [payload.batteries, jammers.length]
  );
  // While an area follows the cursor, draw it there; it only lands on the next map click
  const { editingBarrier, mousePosition } = deployment;
  const editingArea = editingBarrier && barrierAreaByKey.get(editingBarrier.key);
  const shownPlacements =
    editingArea && editingBarrier && mousePosition
      ? applyBarrierEdit(
          barrierPlan,
          barrierPlacements,
          editingArea,
          editingBarrier.action,
          mousePosition
        )
      : barrierPlacements;
  const barrierShapes = useMemo(
    () => buildBarrierShapes(barrierPlan, shownPlacements),
    [barrierPlan, shownPlacements]
  );
  const previewLandingZones = useMemo(
    () => applyBarrierPreview(landingZones, barrierShapes),
    [landingZones, barrierShapes]
  );
  const handleBarrierClick = (zoneName: string, kind: BarrierKind) => {
    const key = getBarrierKey({ zoneName, kind });
    if (barrierAreaByKey.has(key)) deployment.handleBarrierEdit(key, 'move');
  };
  const isBarrierEditable = !isDeploymentLocked && !isPlacementActive;

  const [hiddenRangeLayers, setHiddenRangeLayers] = useState<ReadonlySet<RangeLayerKey>>(
    () => new Set()
  );

  return (
    <div className="flex h-full">
      {/* Left column: stacked panels + submit */}
      <div
        className="flex shrink-0 flex-col gap-9 overflow-y-auto bg-aip-pane p-9"
        style={{ width: sidebarWidth }}
      >
        <Panel
          title="GPS Jammers"
          locked={isDeploymentLocked}
          badge={`${deployedJammers.size}/${jammers.length}`}
        >
          <JammerSection
            jammers={jammers}
            deployedJammers={deployedJammers}
            expandedJammerIndex={deployment.expandedJammerIndex}
            selectedJammerIndex={deployment.selectedJammerIndex}
            onJammerSelect={deployment.handleJammerSelect}
            onUndeployJammer={deployment.handleUndeployJammer}
            onCancelSelection={deployment.handleCancelSelect}
          />
        </Panel>

        <Panel title="C2 Nodes" badge={`${c2.nodes.length}`}>
          <C2NodesSection
            nodes={c2.nodes}
            isSamWeaponsFree={c2.isAllSamWeaponsFree}
            onSamWeaponsFreeChange={c2.setSamWeaponsFreeChoice}
            expandedBatteryName={deployment.expandedBatteryName}
            selectedBatteryName={deployment.selectedBatteryName}
            onUnitSelect={deployment.handleUnitSelect}
            onUndeploy={deployment.handleUndeploy}
            onCancelSelection={deployment.handleCancelSelect}
          />
        </Panel>

        <Panel title="Signals" badge={`${signals.length}`}>
          <SignalSection signals={signals} />
        </Panel>

        {shouldShowLandingUnits && (
          <Panel title="Landing Units" badge={`${Object.keys(landingUnits).length}`}>
            <LandingUnitsSection landingUnits={landingUnits} />
          </Panel>
        )}

        <Panel
          title="Missile Batteries"
          locked={isDeploymentLocked}
          badge={`${batteries.deployedCount}/${batteries.totalCount}`}
        >
          <BatterySection
            batteryGroups={batteries.batteryGroups}
            expandedBatteryName={deployment.expandedBatteryName}
            selectedBatteryName={deployment.selectedBatteryName}
            onUnitSelect={deployment.handleUnitSelect}
            onUndeploy={deployment.handleUndeploy}
            onCancelSelection={deployment.handleCancelSelect}
          />
        </Panel>

        <Panel
          title="Aircraft Deployment"
          locked={isDeploymentLocked}
          badge={`Budget ${budget.current}`}
        >
          <AircraftBasesSection
            airbases={airbases}
            baselineAirbases={payload.airbases}
            budget={budget}
            onBudgetChange={onBudgetChange}
            onUpdateAirbase={onUpdateAirbase}
            onError={deployment.handleAircraftError}
            isReadOnly={isDeploymentLocked}
          />
        </Panel>

        {barrierPlan.areas.length > 0 && (
          <Panel
            title="Barriers"
            locked={isDeploymentLocked}
            badge={`Points ${barrierPlan.points - calculateSpentPoints(barrierPlan.areas, barrierPlacements)}`}
          >
            <BarrierSection
              plan={barrierPlan}
              shapes={barrierShapes}
              placements={barrierPlacements}
              onPlacementsChange={setBarrierPlacements}
              onError={deployment.handleAircraftError}
              isReadOnly={isDeploymentLocked}
            />
          </Panel>
        )}

        <SubmitBar onSubmit={handleSubmit} isSubmitted={isSubmitted} />
      </div>

      <ResizeHandle
        width={sidebarWidth}
        minWidth={MIN_SIDEBAR_WIDTH}
        maxWidth={MAX_SIDEBAR_WIDTH}
        onWidthChange={setSidebarWidth}
      />

      {/* Map */}
      <div className="relative min-w-0 flex-1">
        <MapStatusBar status={status} coordinates={coordinates} />
        <RangeLayerMenu
          options={rangeLayerOptions}
          hiddenLayers={hiddenRangeLayers}
          onToggle={(key) => setHiddenRangeLayers((hidden) => toggleRangeLayer(hidden, key))}
        />
        <DeploymentMap
          sideName={sideName}
          airbases={airbases}
          jammers={jammers}
          deployedBatteries={deployedBatteries}
          weaponRanges={batteries.weaponRanges}
          hiddenRangeLayers={hiddenRangeLayers}
          deployedJammers={deployedJammers}
          signals={signals}
          c2Layers={c2.layers}
          landingZones={previewLandingZones}
          barrierShapes={isBarrierEditable ? barrierShapes : []}
          onBarrierEdit={deployment.handleBarrierEdit}
          onBarrierClick={isBarrierEditable ? handleBarrierClick : undefined}
          isPlacementActive={isPlacementActive}
          mousePosition={deployment.mousePosition}
          relocatingArea={deployment.relocatingArea}
          rotatingBatteryName={deployment.rotatingBatteryName}
          relocatingJammerIndex={deployment.relocatingJammerIndex}
          placingJammerUnit={deployment.placingJammerUnit}
          deployPreview={deployment.previewData}
          rotationPreview={deployment.rotationPreviewData}
          relocatePreviewVertices={deployment.relocatePreviewVertices}
          onMapClick={deployment.handleMapClick}
          onMouseMove={deployment.handleMouseMove}
          onAreaClick={deployment.handleAreaClick}
          onRotateClick={deployment.handleRotateClick}
          onJammerRelocateClick={deployment.handleJammerRelocateClick}
        />
      </div>
    </div>
  );
}
