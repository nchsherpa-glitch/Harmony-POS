// End-of-day arithmetic for the screen. The database does the real figures; this only checks input and shows what to expect.
import type { StoreSettings } from './api'

export const MAX_CASH_ORE = 100_000_000 // 1.000.000 kr.

export function cashDifference(expected: number, counted: number): { ore: number; kind: 'short' | 'over' | 'even' } {
  const ore = counted - expected
  return { ore, kind: ore < 0 ? 'short' : ore > 0 ? 'over' : 'even' }
}

export function nextOpening(counted: number, bank: number): number {
  return counted - bank
}

export interface CloseCheck {
  counted: number | null; bank: number | null; reason: string; expected: number | null; first: boolean; starting: number | null
}

/** A message for the first problem, or null when the close can be sent. */
export function validateClose(c: CloseCheck): string | null {
  if (c.first && c.starting === null) return 'Enter the starting cash (what was in the drawer when the till started).'
  if (c.counted === null) return 'Enter the counted cash.'
  if (c.bank === null) return 'Enter how much goes to the bank (0 if nothing).'
  const amounts = [c.counted, c.bank, ...(c.first ? [c.starting!] : [])]
  if (amounts.some((a) => a < 0 || a > MAX_CASH_ORE)) return 'Amounts must be between 0 and 1.000.000 kr.'
  if (c.bank > c.counted) return 'More to the bank than is in the drawer.'
  if (c.expected !== null) {
    const d = cashDifference(c.expected, c.counted)
    if (d.kind !== 'even' && c.reason.trim().length < 3) return `Write why the cash is ${d.kind}.`
  }
  return null
}

/** Address (one line per line), CVR and phone, as printed under the shop name. */
export function shopLines(s: Pick<StoreSettings, 'address' | 'cvr' | 'phone'>): string[] {
  return [
    ...(s.address ?? '').split('\n').map((l) => l.trim()).filter(Boolean),
    ...(s.cvr ? [`CVR ${s.cvr}`] : []),
    ...(s.phone ? [`Tlf. ${s.phone}`] : []),
  ]
}
