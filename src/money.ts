// Money is always whole øre (1 kr = 100 øre) so totals never get rounding errors.
const fmt = new Intl.NumberFormat('da-DK', { style: 'currency', currency: 'DKK' })
export const MAX_PRICE_ORE = 10_000_000

/** "65", "65,50", "65.5", "12,5 kr" → øre. Anything else → null. */
export function parseKr(text: string): number | null {
  const t = text.trim().replace(/\s*kr\.?$/i, '').trim()
  const m = /^(\d+)(?:[.,](\d{1,2}))?$/.exec(t)
  if (!m) return null
  const ore = Number(m[1]) * 100 + Number((m[2] ?? '').padEnd(2, '0'))
  return ore <= MAX_PRICE_ORE ? ore : null
}

export function formatKr(ore: number): string {
  return fmt.format(ore / 100).replace(/ /g, ' ')
}

/** For filling a price box: 6550 → "65,50". */
export function krInput(ore: number): string {
  return (ore / 100).toFixed(2).replace('.', ',')
}
