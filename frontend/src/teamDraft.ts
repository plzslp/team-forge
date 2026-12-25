import type { DraftMember, Preview, ProfileSummary } from './domain';

export function exchangeDraftMembers(
  draft: Preview,
  sourceId: string,
  targetId: string,
  profiles: Pick<ProfileSummary, 'participantId' | 'preferredPositions'>[],
): Preview {
  if (sourceId === targetId) return draft;
  const members = draft.teams.flatMap(team => team.participants);
  const source = members.find(member => member.participantId === sourceId);
  const target = members.find(member => member.participantId === targetId);
  if (!source || !target) return draft;

  // 팀과 포지션 슬롯은 유지하고, 두 참가자의 배정만 교환한다.
  function move(player: DraftMember, slot: DraftMember): DraftMember {
    const assignedPosition = slot.assignedPosition;
    const profile = profiles.find(item => item.participantId === player.participantId);
    return { ...player, assignedPosition, preferredPosition: assignedPosition === player.assignedPosition
      ? player.preferredPosition : profile?.preferredPositions.includes(assignedPosition) ?? false };
  }

  const teams = draft.teams.map(team => {
    const participants = team.participants.map(member => member.participantId === sourceId
      ? move(target, member) : member.participantId === targetId ? move(source, member) : member);
    return { ...team, participants, totalScore: participants.reduce((sum, member) => sum + member.score, 0) };
  });
  return { ...draft, teams, warnings: [] };
}
