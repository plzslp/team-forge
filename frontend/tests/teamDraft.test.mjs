import assert from 'node:assert/strict';
import test from 'node:test';
import { exchangeDraftMembers } from '../src/teamDraft.ts';

function fixture(game = 'LOL') {
  const positions = game === 'LOL'
    ? ['LOL_TOP', 'LOL_JUNGLE', 'LOL_MID', 'LOL_BOTTOM', 'LOL_SUPPORT']
    : ['OVERWATCH_TANK', 'OVERWATCH_DAMAGE', 'OVERWATCH_DAMAGE', 'OVERWATCH_SUPPORT', 'OVERWATCH_SUPPORT'];
  const teams = ['A', 'B'].map((team, teamIndex) => {
    const participants = positions.map((assignedPosition, index) => ({
      participantId: `${team}${index}`, name: `${team}${index}`, score: (teamIndex * 5 + index + 1) * 100,
      assignedPosition, preferredPosition: true,
    }));
    return { team, participants, totalScore: participants.reduce((sum, member) => sum + member.score, 0) };
  });
  const members = teams.flatMap(team => team.participants);
  return {
    draft: { teams, warnings: ['이전 경고'], participantVersions: Object.fromEntries(members.map(member =>
      [member.participantId, { participantVersion: 1, profileVersion: 2 }])) },
    profiles: members.map(member => ({ participantId: member.participantId, preferredPositions: [member.assignedPosition] })),
  };
}

function assertSlotsAndParticipantsPreserved(before, after) {
  for (let index = 0; index < before.teams.length; index++) {
    assert.equal(after.teams[index].team, before.teams[index].team);
    assert.deepEqual(after.teams[index].participants.map(member => member.assignedPosition),
      before.teams[index].participants.map(member => member.assignedPosition));
  }
  assert.deepEqual(after.teams.flatMap(team => team.participants.map(member => member.participantId)).sort(),
    before.teams.flatMap(team => team.participants.map(member => member.participantId)).sort());
  assert.deepEqual(after.participantVersions, before.participantVersions);
}

for (const game of ['LOL', 'OVERWATCH']) {
  test(`${game}: 같은 팀의 포지션 교환은 팀 점수·역할별 인원·원본을 유지한다`, () => {
    const { draft, profiles } = fixture(game);
    const original = structuredClone(draft);
    const next = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
    assertSlotsAndParticipantsPreserved(draft, next);
    assert.equal(next.teams[0].participants[0].participantId, 'A1');
    assert.equal(next.teams[0].participants[1].participantId, 'A0');
    assert.equal(next.teams[0].totalScore, draft.teams[0].totalScore);
    assert.equal(next.teams[0].participants[0].preferredPosition, false);
    assert.equal(next.teams[0].participants[1].preferredPosition, false);
    assert.deepEqual(next.warnings, []);
    assert.deepEqual(draft, original);
    const restored = exchangeDraftMembers(next, 'A0', 'A1', profiles);
    assert.deepEqual(restored.teams, draft.teams);
  });

  test(`${game}: 상대 팀 교환은 포지션 슬롯을 유지하고 양 팀 점수를 다시 계산한다`, () => {
    const { draft, profiles } = fixture(game);
    const next = exchangeDraftMembers(draft, 'A0', 'B1', profiles);
    assertSlotsAndParticipantsPreserved(draft, next);
    assert.equal(next.teams[0].participants[0].participantId, 'B1');
    assert.equal(next.teams[1].participants[1].participantId, 'A0');
    assert.equal(next.teams[0].totalScore, 2100);
    assert.equal(next.teams[1].totalScore, 3400);
  });
}

test('오버워치 동일 역할의 두 슬롯도 참가자 ID로 구별해 교환한다', () => {
  const { draft, profiles } = fixture('OVERWATCH');
  const next = exchangeDraftMembers(draft, 'A1', 'A2', profiles);
  assertSlotsAndParticipantsPreserved(draft, next);
  assert.equal(next.teams[0].participants[1].participantId, 'A2');
  assert.equal(next.teams[0].participants[2].participantId, 'A1');
  assert.equal(next.teams[0].participants[1].preferredPosition, true);
  assert.equal(next.teams[0].participants[2].preferredPosition, true);
});

test('복수 선호 포지션에 포함된 자리로 이동하면 비선호로 표시하지 않는다', () => {
  const { draft, profiles } = fixture();
  profiles[0].preferredPositions.push('LOL_JUNGLE');
  const next = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  assert.equal(next.teams[0].participants[1].preferredPosition, true);
  assert.equal(next.teams[0].participants[0].preferredPosition, false);
});

test('자기 자신 또는 존재하지 않는 참가자와 교환하면 편성을 변경하지 않는다', () => {
  const { draft, profiles } = fixture();
  assert.equal(exchangeDraftMembers(draft, 'A0', 'A0', profiles), draft);
  assert.equal(exchangeDraftMembers(draft, 'missing', 'A0', profiles), draft);
  assert.equal(exchangeDraftMembers(draft, 'A0', 'missing', profiles), draft);
});
