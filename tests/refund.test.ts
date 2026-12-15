import { describe, expect, it } from 'vitest'
import { businessDay, refundableLines, refundTotal } from '../src/refund'
import type { SaleLine } from '../src/api'

const L = (line_no: number, parent_line_no: number | null, line_type: SaleLine['line_type'], name: string, qty: number, unit: number, slot_name: string | null = null): SaleLine =>
  ({ line_no, parent_line_no, line_type, name, qty, unit_price_ore: unit, line_total_ore: unit * qty, slot_name })

const sale = [
  L(1, null, 'item', 'Classic Burger', 2, 6500), L(2, 1, 'extra', 'Cheese', 2, 500),
  L(3, null, 'meal', 'Burger Meal', 1, 9900), L(4, 3, 'choice', 'Classic Burger', 1, 0, 'Burger'), L(5, 4, 'extra', 'Bacon', 1, 1000),
  L(6, 3, 'choice', 'Large fries', 1, 500, 'Side'),
]

describe('refundableLines', () => {
  it('prices one of each line with everything under it, and subtracts earlier refunds', () => {
    const r = refundableLines(sale, [{ lines: [{ line_no: 1, qty: 1 }] }])
    expect(r.map((x) => [x.line_no, x.unit_ore, x.sold, x.left])).toEqual([[1, 7000, 2, 1], [3, 11400, 1, 1]])
    expect(r[1].details).toEqual(['Burger: Classic Burger', '+ Bacon', 'Side: Large fries'])
  })
  it('never goes below zero', () => {
    expect(refundableLines(sale, [{ lines: [{ line_no: 3, qty: 1 }] }, { lines: [{ line_no: 3, qty: 1 }] }])[1].left).toBe(0)
  })
})

describe('refundTotal', () => {
  it('adds the chosen quantities, capped at what is left', () => {
    const r = refundableLines(sale, [])
    expect(refundTotal(r, new Map([[1, 1], [3, 1]]))).toBe(18400)
    expect(refundTotal(r, new Map([[1, 5]]))).toBe(14000)
    expect(refundTotal(r, new Map())).toBe(0)
  })
})

describe('businessDay', () => {
  it('uses Copenhagen time with a 04:00 day change, summer and winter', () => {
    expect(businessDay(Date.parse('2026-12-15T02:30:00Z'))).toBe('2026-12-14') // 03:30 local
    expect(businessDay(Date.parse('2026-12-15T03:30:00Z'))).toBe('2026-12-15') // 04:30 local
    expect(businessDay(Date.parse('2026-07-01T01:30:00Z'))).toBe('2026-06-30') // 03:30 summer time
  })
})

describe('refunds of discounted lines', () => {
  const disc = [{ ...L(1, null, 'item', 'Coke', 3, 2500), discount_ore: 1000 }]
  it('takes off the line share of the discount, counted on everything refunded so far', () => {
    const r = refundableLines(disc, [])
    expect(refundTotal(r, new Map([[1, 1]]))).toBe(2167)
    const after1 = refundableLines(disc, [{ lines: [{ line_no: 1, qty: 1, discount_ore: 333 }] }])
    expect(refundTotal(after1, new Map([[1, 1]]))).toBe(2166)
    const after2 = refundableLines(disc, [{ lines: [{ line_no: 1, qty: 2, discount_ore: 667 }] }])
    expect(refundTotal(after2, new Map([[1, 1]]))).toBe(2167)
    expect(refundTotal(r, new Map([[1, 3]]))).toBe(6500)
  })
  it('treats old lines without a discount as 0', () => {
    expect(refundTotal(refundableLines(sale, []), new Map([[1, 1]]))).toBe(7000)
  })
})
