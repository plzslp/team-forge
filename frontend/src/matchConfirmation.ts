import type { Game, Preview } from './domain';

export type ConfirmationAttempt = { content: string; key: string };

export function resolveConfirmationAttempt(
  previous: ConfirmationAttempt | null,
  game: Game,
  preview: Preview,
  allowNonPreferredPositions: boolean,
  createKey: () => string,
): ConfirmationAttempt {
  // 서버는 표시 순서가 아니라 참가자별 팀·포지션·버전으로 같은 요청을 판단한다.
  const participants = preview.teams.flatMap(({ team, participants }) => participants.map(member => {
    const versions = preview.participantVersions[member.participantId];
    return {
      participantId: member.participantId, team, assignedPosition: member.assignedPosition,
      participantVersion: versions.participantVersion, profileVersion: versions.profileVersion,
    };
  })).sort((left, right) => left.participantId.localeCompare(right.participantId));
  const content = JSON.stringify({ game, allowNonPreferredPositions, participants });
  return previous?.content === content ? previous : { content, key: createKey() };
}
