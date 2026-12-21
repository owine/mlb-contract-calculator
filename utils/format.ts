// Number formatting for the UI (moved from the former utils/calculations.ts).
import { MONEY_EPS } from './cbt/money';

/** Whole dollars. An amount that rounds to zero has no sign: never "-$0". */
export const formatMoney = (amount: number): string =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 0 }).format(Math.abs(amount) < 0.5 ? 0 : amount);

/** Millions, to two decimals. An amount that rounds to zero has no sign: never "−$0M". */
export const formatMillions = (amount: number): string => {
  const millions = Math.abs(amount / 1_000_000).toLocaleString('en-US', { maximumFractionDigits: 2 });
  return `${amount < 0 && millions !== '0' ? '−' : ''}$${millions}M`;
};

/** `a − b`, or exactly 0 when they differ by no more than MONEY_EPS (floating-point noise, not money). */
export const moneyDifference = (a: number, b: number): number => (Math.abs(a - b) <= MONEY_EPS ? 0 : a - b);

const SHORTHAND: Record<string, number> = { k: 1e3, m: 1e6, b: 1e9 };

/**
 * Parse a user-typed money string into a number; empty or unreadable → NaN. Accepts "1,250,000", "$5,000", and
 * k/m/b shorthand ("100k" → 100,000, "2.5m" → 2,500,000, case-insensitive). Shorthand amounts are rounded to the
 * cent, because 1.15 × 1e6 is 1149999.9999999998 in floating point.
 */
export const parseMoney = (text: string): number => {
  const cleaned = text.replace(/[$,\s]/g, '');
  if (cleaned === '') return NaN;
  const multiplier = SHORTHAND[cleaned.slice(-1).toLowerCase()];
  if (multiplier === undefined) return Number(cleaned);
  const base = cleaned.slice(0, -1);
  return base === '' ? NaN : Math.round(Number(base) * multiplier * 100) / 100;
};

/** Show a number in an input: thousands separators, empty string for NaN. */
export const moneyInputValue = (n: number): string => (Number.isFinite(n) ? n.toLocaleString('en-US') : '');
