// Food cost: purchase prices are excl. moms; the margin is worked out against the menu price excl. moms.
// The same sums as private.item_cost in the database (the database's stored cost is what reports use).
import { formatKr } from './money'

export type Unit = 'g' | 'ml' | 'pcs'
export interface Ingredient { id: string; name: string; unit: Unit; pack_qty: number; pack_price_ore: number; active: boolean }
export interface RecipeLine { ingredient_id: string; qty: number }

/** How you buy it → the unit it is counted in: 1 kg = 1000 g, 1 l = 1000 ml. */
export function toBase(amount: number, unit: 'kg' | 'g' | 'l' | 'ml' | 'pcs'): { qty: number; unit: Unit } {
  if (unit === 'kg') return { qty: amount * 1000, unit: 'g' }
  if (unit === 'l') return { qty: amount * 1000, unit: 'ml' }
  return { qty: amount, unit }
}

/** Øre per g, ml or piece (unrounded). */
export function unitCost(i: Ingredient): number {
  return i.pack_price_ore / i.pack_qty
}

/** Øre for one of the item (unrounded); unknown ingredients count 0. */
export function recipeCost(lines: RecipeLine[], ings: Ingredient[]): number {
  return lines.reduce((sum, l) => {
    const i = ings.find((x) => x.id === l.ingredient_id)
    return sum + (i ? l.qty * unitCost(i) : 0)
  }, 0)
}

export function priceExMoms(price_ore: number, rate: number): number {
  return Math.round((price_ore * 100) / (100 + rate))
}

export function marginPct(price_ore: number, rate: number, cost_ore: number): number | null {
  const ex = priceExMoms(price_ore, rate)
  return ex > 0 ? Math.round(((ex - cost_ore) / ex) * 100) : null
}

export function costLine(price_ore: number, rate: number, cost_ore: number): string {
  const m = marginPct(price_ore, rate, cost_ore)
  return `Cost ${formatKr(Math.round(cost_ore))} · price excl. moms ${formatKr(priceExMoms(price_ore, rate))}` +
    (m === null ? '' : ` · margin ${m} %`)
}

/** "120", "0,5" or "0.5" → a number between 0,001 and 100.000; anything else → null. */
export function parseAmount(text: string): number | null {
  const t = text.trim().replace(',', '.')
  if (!/^\d+(\.\d+)?$/.test(t)) return null
  const n = Number(t)
  return n >= 0.001 && n <= 100000 ? n : null
}
