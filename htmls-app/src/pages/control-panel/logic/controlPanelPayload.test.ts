import { describe, it, expect, afterEach } from 'vitest';
import { AIRBASES_DATA, MOCK_ADD_UNIT_ACTIONS } from '@/data/controlPanelData';
import { LIVE_STATUS_DATA } from '@/data/liveStatusData';
import {
  readControlPanelPayload,
  submitDeployment,
  submitSelectedActions,
} from './controlPanelPayload';

const INJECT_KEYS = [
  '__INJECT_JAMMERS__',
  '__INJECT_AIRBASES__',
  '__INJECT_BATTERIES__',
  '__INJECT_SIDE_NAME__',
  '__INJECT_ADD_UNIT_ACTIONS__',
  '__INJECT_AMPHIBIOUS_LOCATIONS__',
  '__INJECT_C2__',
  '__INJECT_SIGNALS__',
  '__INJECT_LANDING_UNITS__',
  '__INJECT_IS_EDIT_MODE__',
  '__INJECT_IS_DEPLOY_LOCKED__',
  '__INJECT_SCHEDULE__',
  '__INJECT_LANDING_ZONES__',
] as const;

afterEach(() => {
  for (const key of INJECT_KEYS) delete window[key];
  document.body.innerHTML = '';
});

describe('readControlPanelPayload', () => {
  it('falls back to mock data and edit mode when nothing is injected', () => {
    const payload = readControlPanelPayload();

    expect(payload.sideName).toBe('Taiwan');
    expect(payload.mode).toEqual({ isEditMode: true, isDeployLocked: false });
    expect(payload.airbases).toBe(AIRBASES_DATA);
    expect(payload.c2Data).toBe(LIVE_STATUS_DATA.c2);
    expect(payload.addUnitActions).toBe(MOCK_ADD_UNIT_ACTIONS);
  });

  it('prefers injected values over mock data', () => {
    window.__INJECT_SIDE_NAME__ = 'China';
    window.__INJECT_IS_EDIT_MODE__ = 'false';
    window.__INJECT_IS_DEPLOY_LOCKED__ = 'true';
    window.__INJECT_ADD_UNIT_ACTIONS__ = '[{"id":"a","label":"A"}]';

    const payload = readControlPanelPayload();

    expect(payload.sideName).toBe('China');
    expect(payload.mode).toEqual({ isEditMode: false, isDeployLocked: true });
    expect(payload.addUnitActions).toEqual([{ id: 'a', label: 'A' }]);
  });

  it('reads every barrier area off the landing zones, for a side that may edit them', () => {
    const { barrierPlan } = readControlPanelPayload();

    expect(barrierPlan.areas.map((area) => `${area.zoneName}/${area.kind}`)).toEqual([
      'Taoyuan/obstacle',
      'Taoyuan/land-minefield',
    ]);
  });

  it('reads a landing zone whose empty lanes Lua wrote as an object back as an array', () => {
    window.__INJECT_LANDING_ZONES__ =
      '[{"name":"Alpha","obstacleArea":[{"rpName":"RP-1","latitude":25,"longitude":121}],' +
      '"landMinefieldArea":{},"seaMinefieldArea":{},"lanes":{}}]';

    const { landingZones } = readControlPanelPayload();

    expect(landingZones).toEqual([
      {
        name: 'Alpha',
        obstacleArea: [{ rpName: 'RP-1', latitude: 25, longitude: 121 }],
        landMinefieldArea: [],
        seaMinefieldArea: [],
        lanes: [],
      },
    ]);
  });

  it('reads empty schedule lists that Lua wrote as objects back as arrays', () => {
    window.__INJECT_SCHEDULE__ =
      '{"currentTime":100,"reconEntries":{},"operationBatches":[{"type":"UAV","reconTime":1,' +
      '"triggerTime":1,"windowEndTime":2,"isExecuted":true,"operations":{}}]}';

    const { schedule } = readControlPanelPayload();

    expect(schedule.currentTime).toBe(100);
    expect(schedule.reconEntries).toEqual([]);
    expect(schedule.operationBatches[0].operations).toEqual([]);
    expect(schedule.airWaves).toEqual([]);
    expect(schedule.fireSupportMatrices).toEqual([]);
  });
});

describe('host writes', () => {
  const addInput = (id: string) => {
    const input = document.createElement('input');
    input.id = id;
    document.body.appendChild(input);
    return input;
  };

  it('writes the selected actions as JSON', () => {
    const input = addInput('selectedActions');

    expect(submitSelectedActions({ actionIds: ['a'] })).toBe(true);
    expect(JSON.parse(input.value)).toEqual({ actionIds: ['a'] });
  });

  it('reports a deployment submit as failed unless both inputs exist', () => {
    addInput('summaryData');
    const result = { budget: {}, airbases: [], jammers: [], batteries: [] };

    expect(submitDeployment(result as never, { sams: [], c2Nodes: [] } as never)).toBe(false);

    addInput('emconData');
    expect(submitDeployment(result as never, { sams: [], c2Nodes: [] } as never)).toBe(true);
  });
});
