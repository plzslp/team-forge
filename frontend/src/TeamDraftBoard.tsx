import { useEffect, useLayoutEffect, useRef, useState, type PointerEvent } from 'react';
import { GripVertical } from 'lucide-react';
import { createPortal } from 'react-dom';
import { positionLabels, type DraftMember, type Preview } from './domain';
import { canCommitDrop, findDropSlot, hasDragDistance, shouldCancelCaptureLoss, type DragPoint } from './teamDrag';
import './TeamDraftBoard.css';

type DragSession = {
  pointerId: number; sourceId: string; sourceSlotId: string; snapshot: Preview;
  origin: DragPoint; point: DragPoint; offset: DragPoint; width: number; height: number;
  active: boolean; targetSlotId: string | null;
};
type Props = { draft: Preview; busy: boolean; onExchange: (sourceId: string, targetId: string) => void };

export default function TeamDraftBoard({ draft, busy, onExchange }: Props) {
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [dragView, setDragView] = useState<DragSession | null>(null);
  const [message, setMessage] = useState('');
  const [reducedMotion, setReducedMotion] = useState(() => window.matchMedia('(prefers-reduced-motion: reduce)').matches);
  const root = useRef<HTMLDivElement>(null);
  const ghost = useRef<HTMLDivElement>(null);
  const session = useRef<DragSession | null>(null);
  const before = useRef(new Map<string, DOMRect>());
  const ignoreClickUntil = useRef(0);
  const focusFrame = useRef(0);
  const members = draft.teams.flatMap(team => team.participants);
  const selected = members.find(member => member.participantId === selectedId);
  const dragged = members.find(member => member.participantId === dragView?.sourceId);
  const nonPreferred = members.filter(member => !member.preferredPosition).length;

  function captureRects() {
    before.current = new Map(Array.from(root.current?.querySelectorAll<HTMLElement>('[data-draft-player]') ?? [])
      .map(element => [element.dataset.draftPlayer!, element.getBoundingClientRect()]));
  }

  useLayoutEffect(() => {
    if (before.current.size) {
      root.current?.querySelectorAll<HTMLElement>('[data-draft-player]').forEach(element => {
        const previous = before.current.get(element.dataset.draftPlayer!);
        element.getAnimations().forEach(animation => animation.cancel());
        if (!previous || reducedMotion || element.dataset.draftPlayer === dragView?.sourceId) return;
        const next = element.getBoundingClientRect();
        const x = previous.left - next.left;
        const y = previous.top - next.top;
        if (Math.abs(x) + Math.abs(y) < 1) return;
        element.animate([{ transform: `translate(${x}px, ${y}px)` }, { transform: 'translate(0, 0)' }], {
          duration: 220, easing: 'cubic-bezier(0.77, 0, 0.175, 1)',
        });
      });
      before.current.clear();
    }
    if (ghost.current && session.current) {
      const { point, offset } = session.current;
      ghost.current.style.transform = `translate3d(${point.x - offset.x}px, ${point.y - offset.y}px, 0)`;
    }
  });

  useEffect(() => {
    const media = window.matchMedia('(prefers-reduced-motion: reduce)');
    const change = () => setReducedMotion(media.matches);
    media.addEventListener('change', change);
    return () => media.removeEventListener('change', change);
  }, []);

  function targetAt(point: DragPoint, sourceSlotId: string) {
    // 이동 중인 카드 대신 고정된 포지션 행을 기준으로 판정한다.
    const areas = Array.from(root.current?.querySelectorAll<HTMLElement>('[data-draft-slot]') ?? []).map(element => {
      const rect = element.getBoundingClientRect();
      return { slotId: element.dataset.draftSlot!, left: rect.left, right: rect.right, top: rect.top, bottom: rect.bottom };
    });
    return findDropSlot(areas, point, sourceSlotId);
  }

  function focusSlot(slotId: string) {
    cancelAnimationFrame(focusFrame.current);
    focusFrame.current = requestAnimationFrame(() => root.current?.querySelector<HTMLButtonElement>(
      `[data-draft-slot="${slotId}"] .draft-select`)?.focus({ preventScroll: true }));
  }

  function finish(cancel = false, point?: DragPoint) {
    const current = session.current;
    if (!current) return;
    session.current = null;
    if (!current.active) return;
    const valid = canCommitDrop(current.snapshot, draft, busy);
    const targetSlotId = valid && !cancel ? targetAt(point ?? current.point, current.sourceSlotId) : null;
    const targetId = targetSlotId ? root.current?.querySelector<HTMLElement>(
      `[data-draft-slot="${targetSlotId}"] [data-draft-player]`)?.dataset.draftPlayer : null;
    if (valid) {
      captureRects();
      if (ghost.current) before.current.set(current.sourceId, ghost.current.getBoundingClientRect());
    } else before.current.clear();
    setDragView(null);
    setSelectedId(null);
    ignoreClickUntil.current = Date.now() + 300;
    if (targetId && targetSlotId) {
      onExchange(current.sourceId, targetId);
      const source = members.find(member => member.participantId === current.sourceId);
      const target = members.find(member => member.participantId === targetId);
      setMessage(`${source?.name} · ${target?.name} 자리 교환 완료`);
      focusSlot(targetSlotId);
    } else {
      setMessage(valid ? '교환을 취소했습니다.' : '편성이 변경되어 드래그를 취소했습니다.');
      if (valid) focusSlot(current.sourceSlotId);
    }
    if (root.current?.hasPointerCapture(current.pointerId)) root.current.releasePointerCapture(current.pointerId);
  }

  useEffect(() => {
    if (session.current && !canCommitDrop(session.current.snapshot, draft, busy)) finish(true);
    if (busy) setSelectedId(null);
  }, [draft, busy]);

  useEffect(() => {
    const keydown = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return;
      finish(true);
      setSelectedId(null);
    };
    const cancel = () => finish(true);
    const releasePending = () => { if (session.current && !session.current.active) session.current = null; };
    window.addEventListener('keydown', keydown);
    window.addEventListener('blur', cancel);
    window.addEventListener('resize', cancel);
    window.addEventListener('scroll', cancel, true);
    window.addEventListener('pointerup', releasePending);
    return () => {
      window.removeEventListener('keydown', keydown);
      window.removeEventListener('blur', cancel);
      window.removeEventListener('resize', cancel);
      window.removeEventListener('scroll', cancel, true);
      window.removeEventListener('pointerup', releasePending);
    };
  });

  useEffect(() => () => { cancelAnimationFrame(focusFrame.current); }, []);

  function move(event: PointerEvent<HTMLDivElement>) {
    const current = session.current;
    if (!current || current.pointerId !== event.pointerId) return;
    if (!canCommitDrop(current.snapshot, draft, busy)) { finish(true); return; }
    const point = { x: event.clientX, y: event.clientY };
    current.point = point;
    const starting = !current.active;
    if (starting) {
      if (!hasDragDistance(current.origin, point)) return;
      current.active = true;
      setSelectedId(null);
      setMessage('교환할 포지션에 놓으세요. Escape로 취소할 수 있습니다.');
      root.current?.setPointerCapture(current.pointerId);
    }
    if (ghost.current) ghost.current.style.transform =
      `translate3d(${point.x - current.offset.x}px, ${point.y - current.offset.y}px, 0)`;
    const targetSlotId = targetAt(point, current.sourceSlotId);
    if (starting || targetSlotId !== current.targetSlotId) {
      current.targetSlotId = targetSlotId;
      setDragView({ ...current });
    }
  }

  function select(member: DraftMember) {
    if (busy || session.current?.active) return;
    setMessage('');
    if (!selected || selected.participantId === member.participantId) {
      setSelectedId(selected ? null : member.participantId);
      return;
    }
    captureRects();
    onExchange(selected.participantId, member.participantId);
    setSelectedId(null);
    setMessage(`${selected.name} · ${member.name} 자리 교환 완료`);
  }

  return <div className="draft-board">
    <div className="draft-feedback">
      <div className="draft-status" role="status" aria-live="polite"><span>{selected
        ? `${selected.name} 선택됨. 교환할 참가자를 선택하세요.`
        : message || '선수를 드래그하거나 두 명을 선택하면 자리를 교환합니다.'}</span>
        {selected && <button type="button" className="secondary" disabled={busy}
          onClick={() => { setSelectedId(null); setMessage(''); }}>교환 취소</button>}</div>
      <p className={`draft-warning${nonPreferred ? ' has-warning' : ''}`}>{nonPreferred
        ? draft.warnings[0] ?? `선호하지 않는 포지션에 ${nonPreferred}명이 배정됐습니다.`
        : '같은 팀·상대 팀 모두 교환할 수 있습니다. 터치에서는 오른쪽 핸들을 사용하세요.'}</p>
    </div>
    <div className="teams draft-teams" ref={root} onPointerMove={move}
      onPointerUp={event => { if (event.pointerId === session.current?.pointerId) finish(false, { x: event.clientX, y: event.clientY }); }}
      onPointerCancel={event => { if (event.pointerId === session.current?.pointerId) finish(true); }}
      onLostPointerCapture={event => {
        if (shouldCancelCaptureLoss(event, session.current?.pointerId, session.current?.active ?? false)) finish(true);
      }}>
      {draft.teams.map((team, teamIndex) => <div className={`draft-team draft-team-${teamIndex}`} key={team.team}>
        <h3>{team.team}팀 <span>{team.totalScore.toLocaleString()} PT</span></h3>
        {team.participants.map((member, index) => {
          const slotId = `${team.team}-${index}`;
          return <div className={`draft-slot${dragView?.targetSlotId === slotId ? ' drop-target' : ''}`} key={slotId} data-draft-slot={slotId}>
            <span className="draft-position">{positionLabels[member.assignedPosition]}</span>
            <div className={`draft-player${selectedId === member.participantId ? ' swapping' : ''}${dragView?.sourceId === member.participantId ? ' lifted' : ''}`}
              data-draft-player={member.participantId} onDragStart={event => event.preventDefault()}
              onPointerDown={event => {
                if (busy || event.button !== 0 || !event.isPrimary || session.current) return;
                if (event.pointerType === 'touch' && !(event.target as Element).closest('[data-drag-handle]')) return;
                const rect = event.currentTarget.getBoundingClientRect();
                session.current = { pointerId: event.pointerId, sourceId: member.participantId, sourceSlotId: slotId,
                  snapshot: draft, origin: { x: event.clientX, y: event.clientY }, point: { x: event.clientX, y: event.clientY },
                  offset: { x: event.clientX - rect.left, y: event.clientY - rect.top }, width: rect.width, height: rect.height,
                  active: false, targetSlotId: null };
              }}>
              <button type="button" className="draft-select" disabled={busy}
                aria-label={`${team.team}팀 ${positionLabels[member.assignedPosition]} ${member.name}, 자리 교환`}
                aria-pressed={selectedId === member.participantId} onClick={event => {
                  if (event.detail && Date.now() < ignoreClickUntil.current) return;
                  select(member);
                }}><strong>{member.name}</strong><small>{member.score.toLocaleString()}</small>
                {!member.preferredPosition && <span className="draft-badge">비선호</span>}</button>
              <button type="button" className="draft-grip" data-drag-handle disabled={busy} tabIndex={-1}
                aria-label={`${member.name} 드래그 핸들`}><GripVertical size={17} aria-hidden="true" /></button>
            </div>
          </div>;
        })}
      </div>)}
    </div>
    {dragView && dragged && createPortal(<div className="draft-ghost" ref={ghost} aria-hidden="true"
      style={{ width: dragView.width, height: dragView.height }}><strong>{dragged.name}</strong>
      <small>{dragged.score.toLocaleString()}</small><GripVertical size={17} /></div>, document.body)}
  </div>;
}
