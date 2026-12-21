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
