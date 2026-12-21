import assert from 'node:assert/strict';
import test from 'node:test';
import { resolveConfirmationAttempt } from '../src/matchConfirmation.ts';
import { exchangeDraftMembers } from '../src/teamDraft.ts';

function fixture() {
  const positions = ['OVERWATCH_TANK', 'OVERWATCH_DAMAGE', 'OVERWATCH_DAMAGE', 'OVERWATCH_SUPPORT', 'OVERWATCH_SUPPORT'];
  const teams = ['A', 'B'].map(team => ({
    team, totalScore: 500,
    participants: positions.map((assignedPosition, index) => ({
      participantId: `${team}${index}`, name: `${team}${index}`, score: 100,
      assignedPosition, preferredPosition: true,
    })),
  }));
  const members = teams.flatMap(team => team.participants);
  return {
    draft: { teams, warnings: [], participantVersions: Object.fromEntries(members.map(member =>
      [member.participantId, { participantVersion: 1, profileVersion: 2 }])) },
    profiles: members.map(member => ({ participantId: member.participantId, preferredPositions: [member.assignedPosition] })),
  };
}

test('응답 유실 후 동일 역할 슬롯을 교환해도 같은 경기 확정 키를 재사용한다', () => {
  const { draft, profiles } = fixture();
  let created = 0;
  const createKey = () => `attempt-${++created}`;
  const first = resolveConfirmationAttempt(null, 'OVERWATCH', draft, false, createKey);
  // 서버 저장은 성공했고 응답만 유실됐다고 가정한다. 같은 팀 딜러의 표시 순서만 바꾼다.
  const exchanged = exchangeDraftMembers(draft, 'A1', 'A2', profiles);
  assert.notDeepEqual(exchanged.teams, draft.teams);
  const retried = resolveConfirmationAttempt(first, 'OVERWATCH', exchanged, false, createKey);
  assert.equal(retried.key, first.key);
  assert.equal(retried, first);
  assert.equal(created, 1);
});

test('팀·참가자 표시 순서와 버전 객체의 속성 순서는 저장 의미를 바꾸지 않는다', () => {
  const { draft } = fixture();
  const first = resolveConfirmationAttempt(null, 'OVERWATCH', draft, false, () => 'original');
  const reordered = structuredClone(draft);
  reordered.teams.reverse();
  reordered.teams.forEach(team => team.participants.reverse());
  reordered.participantVersions = Object.fromEntries(Object.entries(reordered.participantVersions).reverse()
    .map(([id, version]) => [id, { profileVersion: version.profileVersion, participantVersion: version.participantVersion }]));
  assert.equal(resolveConfirmationAttempt(first, 'OVERWATCH', reordered, false, () => 'new'), first);
});

test('포지션을 바꿨다가 확정 요청 없이 되돌리면 이전 시도의 키를 유지한다', () => {
  const { draft, profiles } = fixture();
  const first = resolveConfirmationAttempt(null, 'OVERWATCH', draft, false, () => 'original');
  const changed = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  const restored = exchangeDraftMembers(changed, 'A0', 'A1', profiles);
  assert.equal(resolveConfirmationAttempt(first, 'OVERWATCH', restored, false, () => 'new'), first);
});

test('팀·역할·게임·허용 옵션·참가자 버전·프로필 버전 변경에는 새 키를 만든다', () => {
  const { draft, profiles } = fixture();
  const first = resolveConfirmationAttempt(null, 'OVERWATCH', draft, false, () => 'original');
  const roleChange = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  const teamChange = exchangeDraftMembers(draft, 'A1', 'B1', profiles);
  for (const changed of [roleChange, teamChange]) {
    assert.equal(resolveConfirmationAttempt(first, 'OVERWATCH', changed, false, () => 'new').key, 'new');
  }
  assert.equal(resolveConfirmationAttempt(first, 'LOL', draft, false, () => 'new').key, 'new');
  assert.equal(resolveConfirmationAttempt(first, 'OVERWATCH', draft, true, () => 'new').key, 'new');
  for (const field of ['participantVersion', 'profileVersion']) {
    const changed = structuredClone(draft);
    changed.participantVersions.A0[field]++;
    assert.equal(resolveConfirmationAttempt(first, 'OVERWATCH', changed, false, () => 'new').key, 'new');
  }
});

test('이름·점수·경고 등 표시 정보는 확정 키를 바꾸지 않는다', () => {
  const { draft } = fixture();
  const first = resolveConfirmationAttempt(null, 'OVERWATCH', draft, false, () => 'original');
  const changed = structuredClone(draft);
  changed.teams[0].participants[0].name = '표시 이름';
  changed.teams[0].participants[0].score = 200;
  changed.teams[0].totalScore = 600;
  changed.warnings = ['표시 경고'];
  assert.equal(resolveConfirmationAttempt(first, 'OVERWATCH', changed, false, () => 'new'), first);
});
