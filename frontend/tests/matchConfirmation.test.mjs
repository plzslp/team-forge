import assert from 'node:assert/strict';
import test from 'node:test';
import { resolveConfirmationAttempt, sameConfirmationAssignment } from '../src/matchConfirmation.ts';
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
  const attempts = new Map();
  let created = 0;
  const createKey = () => `attempt-${++created}`;
  const first = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, createKey);
  // 서버 저장은 성공했고 응답만 유실됐다고 가정한다. 같은 팀 딜러의 표시 순서만 바꾼다.
  const exchanged = exchangeDraftMembers(draft, 'A1', 'A2', profiles);
  assert.notDeepEqual(exchanged.teams, draft.teams);
  const retried = resolveConfirmationAttempt(attempts, 'OVERWATCH', exchanged, false, createKey);
  assert.equal(retried.key, first.key);
  assert.equal(retried, first);
  assert.equal(created, 1);
});

test('팀·참가자 표시 순서와 버전 객체의 속성 순서는 저장 의미를 바꾸지 않는다', () => {
  const { draft } = fixture();
  const attempts = new Map();
  const first = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, () => 'original');
  const reordered = structuredClone(draft);
  reordered.teams.reverse();
  reordered.teams.forEach(team => team.participants.reverse());
  reordered.participantVersions = Object.fromEntries(Object.entries(reordered.participantVersions).reverse()
    .map(([id, version]) => [id, { profileVersion: version.profileVersion, participantVersion: version.participantVersion }]));
  assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', reordered, false, () => 'new'), first);
});

test('포지션을 바꿨다가 확정 요청 없이 되돌리면 이전 시도의 키를 유지한다', () => {
  const { draft, profiles } = fixture();
  const attempts = new Map();
  const first = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, () => 'original');
  const changed = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  const restored = exchangeDraftMembers(changed, 'A0', 'A1', profiles);
  assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', restored, false, () => 'new'), first);
});

test('팀·역할·게임·허용 옵션·참가자 버전·프로필 버전 변경에는 새 키를 만든다', () => {
  const { draft, profiles } = fixture();
  const attempts = new Map();
  resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, () => 'original');
  const roleChange = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  const teamChange = exchangeDraftMembers(draft, 'A1', 'B1', profiles);
  for (const changed of [roleChange, teamChange]) {
    assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', changed, false, () => 'new').key, 'new');
  }
  assert.equal(resolveConfirmationAttempt(attempts, 'LOL', draft, false, () => 'new').key, 'new');
  assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, true, () => 'new').key, 'new');
  for (const field of ['participantVersion', 'profileVersion']) {
    const changed = structuredClone(draft);
    changed.participantVersions.A0[field]++;
    assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', changed, false, () => 'new').key, 'new');
  }
});

test('이름·점수·경고 등 표시 정보는 확정 키를 바꾸지 않는다', () => {
  const { draft } = fixture();
  const attempts = new Map();
  const first = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, () => 'original');
  const changed = structuredClone(draft);
  changed.teams[0].participants[0].name = '표시 이름';
  changed.teams[0].participants[0].score = 200;
  changed.teams[0].totalScore = 600;
  changed.warnings = ['표시 경고'];
  assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', changed, false, () => 'new'), first);
});

test('오래된 선호 정보로 화면과 서버 판정이 달라도 동일 배정 교환은 동의를 유지할 수 있다', () => {
  const { draft, profiles } = fixture();
  // 선택 목록은 이전 선호, 미리보기는 갱신된 프로필 버전을 받았던 상황이다.
  profiles[0].preferredPositions = ['OVERWATCH_DAMAGE'];
  profiles[1].preferredPositions = ['OVERWATCH_TANK'];
  const edited = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  assert.ok(edited.teams.flatMap(team => team.participants).every(member => member.preferredPosition));
  // 서버는 비선호로 거절해 동의를 요청했다. 같은 역할의 두 선수를 다시 교환한다.
  const reordered = exchangeDraftMembers(edited, 'A0', 'A2', profiles);
  assert.equal(sameConfirmationAssignment('OVERWATCH', edited, reordered), true);
  assert.equal(sameConfirmationAssignment('OVERWATCH', edited, draft), false);
  const versionChanged = structuredClone(edited);
  versionChanged.participantVersions.A0.profileVersion++;
  assert.equal(sameConfirmationAssignment('OVERWATCH', edited, versionChanged), false);
});

test('동의한 저장의 응답 유실 후 다른 허용 값 요청이 거절돼도 최초 키를 복구한다', () => {
  const { draft, profiles } = fixture();
  const attempts = new Map();
  let created = 0;
  const createKey = () => `attempt-${++created}`;
  // 최초 미동의 요청은 서버가 거절하고, 동의한 요청은 저장됐지만 응답만 유실된다.
  const denied = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, createKey);
  const uncertain = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, true, createKey);
  const reordered = exchangeDraftMembers(draft, 'A1', 'A2', profiles);
  const deniedAgain = resolveConfirmationAttempt(attempts, 'OVERWATCH', reordered, false, createKey);
  const retried = resolveConfirmationAttempt(attempts, 'OVERWATCH', reordered, true, createKey);
  assert.equal(deniedAgain.key, denied.key);
  assert.equal(retried.key, uncertain.key);
  assert.equal(created, 2);
});

test('다른 배정으로 요청한 뒤 원래 배정에 재시도해도 원래 키를 유지한다', () => {
  const { draft, profiles } = fixture();
  const attempts = new Map();
  let created = 0;
  const createKey = () => `attempt-${++created}`;
  const first = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, true, createKey);
  const changed = exchangeDraftMembers(draft, 'A0', 'A1', profiles);
  const other = resolveConfirmationAttempt(attempts, 'OVERWATCH', changed, true, createKey);
  assert.notEqual(other.key, first.key);
  assert.equal(resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, true, createKey), first);
  assert.equal(created, 2);
});

test('편성 초기화로 이력을 비우면 같은 내용도 새로운 경기 확정 키를 만든다', () => {
  const { draft } = fixture();
  const attempts = new Map();
  let created = 0;
  const createKey = () => `attempt-${++created}`;
  const first = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, createKey);
  attempts.clear();
  const next = resolveConfirmationAttempt(attempts, 'OVERWATCH', draft, false, createKey);
  assert.notEqual(next.key, first.key);
  assert.equal(attempts.size, 1);
});
