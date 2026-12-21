import type { Game, Preview } from './domain';

export type ConfirmationAttempt = { content: string; key: string };

function assignment(game: Game, preview: Preview) {
  // 서버는 표시 순서가 아니라 참가자별 팀·포지션·버전으로 같은 요청을 판단한다.
  const participants = preview.teams.flatMap(({ team, participants }) => participants.map(member => {
    const versions = preview.participantVersions[member.participantId];
    return {
      participantId: member.participantId, team, assignedPosition: member.assignedPosition,
      participantVersion: versions.participantVersion, profileVersion: versions.profileVersion,
    };
  })).sort((left, right) => left.participantId.localeCompare(right.participantId));
  return { game, participants };
}

export function sameConfirmationAssignment(game: Game, first: Preview, second: Preview) {
  return JSON.stringify(assignment(game, first)) === JSON.stringify(assignment(game, second));
}

export function resolveConfirmationAttempt(
  attempts: Map<string, ConfirmationAttempt>,
  game: Game,
  preview: Preview,
  allowNonPreferredPositions: boolean,
  createKey: () => string,
): ConfirmationAttempt {
  const content = JSON.stringify({ ...assignment(game, preview), allowNonPreferredPositions });
  const existing = attempts.get(content);
  if (existing) return existing;
  const attempt = { content, key: createKey() };
  // 응답이 유실된 요청도 다른 내용의 후속 요청 때문에 잊지 않도록 보존한다.
  attempts.set(content, attempt);
  return attempt;
}
