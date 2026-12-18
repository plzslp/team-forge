import assert from 'node:assert/strict';
import test from 'node:test';
import { canCommitDrop, findDropSlot, hasDragDistance } from '../src/teamDrag.ts';

test('클릭은 유지하고 6px 이상 이동한 경우에만 드래그를 시작한다', () => {
  assert.equal(hasDragDistance({ x: 10, y: 10 }, { x: 13, y: 14 }), false);
  assert.equal(hasDragDistance({ x: 10, y: 10 }, { x: 10, y: 16 }), true);
});

test('포지션 영역으로 대상을 판정하고 원래 자리·영역 밖은 교환하지 않는다', () => {
  const areas = [
    { slotId: 'A-0', left: 0, right: 100, top: 0, bottom: 50 },
    { slotId: 'A-1', left: 0, right: 100, top: 60, bottom: 110 },
    { slotId: 'B-0', left: 120, right: 220, top: 0, bottom: 50 },
  ];
  assert.equal(findDropSlot(areas, { x: 20, y: 20 }, 'A-0'), null);
  assert.equal(findDropSlot(areas, { x: 20, y: 70 }, 'A-0'), 'A-1');
  assert.equal(findDropSlot(areas, { x: 140, y: 20 }, 'A-0'), 'B-0');
  assert.equal(findDropSlot(areas, { x: 110, y: 20 }, 'A-0'), null);
  assert.equal(findDropSlot(areas, { x: 20, y: 55 }, 'A-0'), null);
});

test('드래그 이후 편성이 교체됐거나 처리 중이면 확정하지 않는다', () => {
  const snapshot = { teams: [], warnings: [], participantVersions: {} };
  assert.equal(canCommitDrop(snapshot, snapshot, false), true);
  assert.equal(canCommitDrop(snapshot, snapshot, true), false);
  assert.equal(canCommitDrop(snapshot, structuredClone(snapshot), false), false);
});
