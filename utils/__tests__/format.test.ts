import { describe, expect, it } from 'vitest';
import { formatMillions, formatMoney, moneyDifference, moneyInputValue, parseMoney } from '../format';

describe('parseMoney', () => {
  it.each([
    ['1,250,000', 1_250_000],
    ['$5,000', 5_000],
    [' 42 ', 42],
    ['1234.56', 1234.56],
    ['-500', -500],
  ])('plain amount %j → %d', (text, n) => expect(parseMoney(text)).toBe(n));

  it.each([
    ['100k', 100_000],
    ['100K', 100_000],
    ['100m', 100_000_000],
    ['100M', 100_000_000],
    ['1b', 1_000_000_000],
    ['$2.5m', 2_500_000],
    ['1.15m', 1_150_000], // 1.15 * 1e6 is 1149999.9999999998 in floating point
    ['0.1k', 100],
    ['.5m', 500_000],
    ['1,500k', 1_500_000],
    ['25 m', 25_000_000],
    ['-2m', -2_000_000],
    ['1.234567k', 1234.57], // rounds to the cent
  ])('shorthand %j → %d', (text, n) => expect(parseMoney(text)).toBe(n));

  it.each(['', '   ', '$', 'k', 'm', '5mm', '5km', 'm5', '5x', 'abc', '1.2.3m'])('rejects %j as NaN', (text) =>
    expect(parseMoney(text)).toBeNaN(),
  );

  it('expands to the separator form the field shows on blur', () => {
    expect(moneyInputValue(parseMoney('100k'))).toBe('100,000');
    expect(moneyInputValue(parseMoney('100m'))).toBe('100,000,000');
  });
});

describe('formatMoney', () => {
  it.each([
    [0, '$0'],
    [1_234_567, '$1,234,567'],
    [28_690_024.49, '$28,690,024'],
    [28_690_024.5, '$28,690,025'],
    [-1_234.4, '-$1,234'],
    [-1_234.6, '-$1,235'],
  ])('rounds %d to whole dollars', (n, text) => expect(formatMoney(n)).toBe(text));
});

describe('formatMillions', () => {
  it.each([
    [0, '$0M'],
    [20_000_000, '$20M'],
    [20_500_000, '$20.5M'],
    [46_081_476.5, '$46.08M'],
    [12_346_000, '$12.35M'],
    [999_999_999, '$1,000M'],
  ])('shows %d with at most two decimals', (n, text) => expect(formatMillions(n)).toBe(text));

  it('writes negative amounts with U+2212, not a hyphen', () => {
    expect(formatMillions(-20_500_000)).toBe('\u2212$20.5M');
    expect(formatMillions(-12_346_000)).toBe('\u2212$12.35M');
  });
});

describe('moneyInputValue', () => {
  it('shows an unreadable amount as an empty field', () => expect(moneyInputValue(NaN)).toBe(''));
});

describe('amounts that round to zero', () => {
  it.each([-0, -9.3e-10, -0.4])('formatMoney drops the minus sign: %d', (n) => expect(formatMoney(n)).toBe('$0'));
  it('formatMoney keeps the sign once the amount rounds to a dollar', () => expect(formatMoney(-0.5)).toBe('-$1'));

  it.each([-0, -9.3e-10, -4_999])('formatMillions drops the minus sign: %d', (n) => expect(formatMillions(n)).toBe('$0M'));
  it('formatMillions keeps the sign once the amount rounds to $0.01M', () => expect(formatMillions(-5_000)).toBe('−$0.01M'));
});

describe('moneyDifference', () => {
  it('ignores floating-point noise, in both directions', () => {
    expect(moneyDifference(500_000_000.0000002, 500_000_000)).toBe(0);
    expect(moneyDifference(500_000_000, 500_000_000.0000002)).toBe(0);
  });

  it('keeps a real difference of one cent, with its sign', () => {
    expect(moneyDifference(10.01, 10)).toBeCloseTo(0.01, 9);
    expect(moneyDifference(10, 10.01)).toBeCloseTo(-0.01, 9);
  });
});
