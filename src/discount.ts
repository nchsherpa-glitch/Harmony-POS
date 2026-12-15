// Discounts on the till. The database works out the real amounts (create_sale); this mirrors the same rule only
// so the screen can show the right total before paying. Keep both in step: supabase/migrations/*_discounts.sql.
import { formatKr, parseKr } from './money'

export type DiscountKind = 'percent' | 'amount'
/** line = index of the basket line (0 = first); no line = whole order. */
export interface DiscountReq { kind: DiscountKind; value: number; line?: number }

export type BasketDiscount =
  | { source: 'preset'; discount_id: string; name: string; kind: DiscountKind; value: number; line?: number }
  | { source: 'custom'; name: string; kind: DiscountKind; value: number; line?: number; approval_id: string }
  | { source: 'voucher'; code: string; name: string; kind: DiscountKind; value: number }

export const MAX_DISCOUNTS = 5

/**
 * groups: value of each basket line (with its extras). Item discounts first, each capped at what is left of its line;
 * then order discounts in turn on what is left, shared by line value, leftover øre to the largest remainder (first on a tie).
 */
export function applyDiscounts(groups: number[], reqs: DiscountReq[]): { amounts: number[]; perLine: number[]; total: number } {
  const taken = groups.map(() => 0)
  const amounts = reqs.map(() => 0)
  const cut = (base: number, r: DiscountReq) => (r.kind === 'percent' ? Math.round((base * r.value) / 100) : Math.min(r.value, base))
  reqs.forEach((r, k) => {
    if (r.line === undefined) return
    const amt = cut(groups[r.line] - taken[r.line], r)
    taken[r.line] += amt
    amounts[k] = amt
  })
  reqs.forEach((r, k) => {
    if (r.line !== undefined) return
    const left = groups.map((g, i) => g - taken[i])
    const base = left.reduce((a, b) => a + b, 0)
    if (base === 0) throw new Error('nothing left to discount')
    const amt = cut(base, r)
    const share = left.map((l) => Math.floor((amt * l) / base))
    let over = amt - share.reduce((a, b) => a + b, 0)
    const order = left.map((l, i) => ({ rest: (amt * l) % base, i })).sort((a, b) => b.rest - a.rest || a.i - b.i)
    for (const { i } of order) { if (over-- <= 0) break; share[i] += 1 }
    share.forEach((s, i) => { taken[i] += s })
    amounts[k] = amt
  })
  const total = groups.reduce((a, b) => a + b, 0) - taken.reduce((a, b) => a + b, 0)
  return { amounts, perLine: taken, total }
}

export function toDiscountReqs(ds: BasketDiscount[]): DiscountReq[] {
  return ds.map((d) => ({ kind: d.kind, value: d.value, ...(d.source !== 'voucher' && d.line !== undefined ? { line: d.line } : {}) }))
}

/** What goes to create_sale: which discount and which line (counted from 1), never an amount for presets or vouchers. */
export function toDiscountPayload(ds: BasketDiscount[]): unknown[] {
  return ds.map((d) => {
    const line = d.source !== 'voucher' && d.line !== undefined ? { line: d.line + 1 } : {}
    if (d.source === 'preset') return { source: 'preset', discount_id: d.discount_id, ...line }
    if (d.source === 'custom') return { source: 'custom', kind: d.kind, value: d.value, reason: d.name, ...line, approval_id: d.approval_id }
    return { source: 'voucher', code: d.code }
  })
}

export function discountLabel(kind: DiscountKind, value: number): string {
  return kind === 'percent' ? `${value} %` : formatKr(value)
}

/** Typed value → percent 1–100 (whole numbers) or øre 0,01–10.000 kr. Anything else → null. */
export function parseDiscountValue(kind: DiscountKind, text: string): number | null {
  if (kind === 'percent') {
    if (!/^\s*\d{1,3}\s*%?\s*$/.test(text)) return null
    const n = parseInt(text, 10)
    return n >= 1 && n <= 100 ? n : null
  }
  const ore = parseKr(text)
  return ore !== null && ore >= 1 && ore <= 1_000_000 ? ore : null
}
