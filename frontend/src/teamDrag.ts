import type { Preview } from './domain';

export type DragPoint = { x: number; y: number };
export type DropArea = { slotId: string; left: number; right: number; top: number; bottom: number };

export function hasDragDistance(origin: DragPoint, point: DragPoint) {
  return Math.hypot(point.x - origin.x, point.y - origin.y) >= 6;
}

export function findDropSlot(areas: DropArea[], point: DragPoint, sourceSlotId: string): string | null {
  const hit = areas.find(area => point.x >= area.left && point.x <= area.right
    && point.y >= area.top && point.y <= area.bottom);
  return hit && hit.slotId !== sourceSlotId ? hit.slotId : null;
}

export function canCommitDrop(snapshot: Preview, current: Preview, busy: boolean) {
  return snapshot === current && !busy;
}

export function shouldCancelCaptureLoss(
  event: { target: EventTarget | null; currentTarget: EventTarget | null; pointerId: number },
  activePointerId: number | undefined,
  active: boolean,
) {
  return active && event.target === event.currentTarget && event.pointerId === activePointerId;
}
