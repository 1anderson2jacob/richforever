/** Round to `digits` decimals; keeps the data file small and diffs stable. */
export function round(n: number, digits = 0): number {
  const f = 10 ** digits;
  const r = Math.round(n * f) / f;
  return Object.is(r, -0) ? 0 : r;
}

export function clamp(n: number, lo: number, hi: number): number {
  return Math.min(hi, Math.max(lo, n));
}

export const HOUR = 3600;
export const DAY = 86400;

export const hourStart = (unix: number): number => Math.floor(unix / HOUR) * HOUR;
export const dayStart = (unix: number): number => Math.floor(unix / DAY) * DAY;
