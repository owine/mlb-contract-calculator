import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import { PRESETS } from '../../data/presets';
import { calculate, defaultScenario } from '../../utils/cbt';
import { ResultCards } from '../ResultCards';

/** The card's text for a preset, with the markup stripped. */
const cardText = (id: string, optOutTakenAfter: number | null = null) => {
  const { input } = PRESETS.find((p) => p.id === id)!;
  const result = calculate(input, { ...defaultScenario(input), optOutTakenAfter });
  return renderToStaticMarkup(<ResultCards result={result} />).replace(/<[^>]*>/g, ' ');
};

describe('ResultCards: CBT against cash', () => {
  // Guerrero's totals differ by about 2e-7 dollars of floating-point noise.
  it('says they are equal when they differ only by floating-point noise', () => {
    expect(cardText('vlad')).toContain('CBT equals cash —');
  });

  it('shows a real difference, above or below', () => {
    expect(cardText('bellinger', 2028)).toContain('CBT above cash by $16.3M —');
    expect(cardText('ohtani')).toContain('CBT below cash by $239.19M —');
  });
});
