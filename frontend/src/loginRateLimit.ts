export function parseRetryAfter(value: string | null): number | undefined {
  if (!value || !/^[0-9]+$/.test(value)) return undefined;
  const seconds = Number(value);
  return Number.isSafeInteger(seconds) && seconds > 0 && seconds <= 86400 ? seconds : undefined;
}

export function loginRetryRemaining(retryAt: number, now: number): number {
  return Math.max(0, Math.ceil((retryAt - now) / 1000));
}
