import { describe, expect, it } from 'vitest'
import { businessDay, refundBlocked, refundableLines, refundTotal, refundGoesBack } from '../src/refund'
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

describe('refundableLines with leave-outs', () => {
  it('shows a leave-out as No <ingredient>', () => {
    const r = refundableLines([L(1, null, 'item', 'Classic Burger', 1, 6500), L(2, 1, 'remove', 'Onion', 1, 0)], [])
    expect(r[0].details).toEqual(['No Onion'])
    expect(r[0].unit_ore).toBe(6500)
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

describe('gift cards in refunds', () => {
  const withCard = [L(1, null, 'item', 'Classic Burger', 1, 6500), L(2, null, 'giftcard', 'Gift card', 1, 20000)]
  it('a sold gift card line shows its full value and no discount share', () => {
    const r = refundableLines([{ ...withCard[0], discount_ore: 650 }, withCard[1]], [])
    expect(r[1]).toMatchObject({ line_no: 2, unit_ore: 20000, discount_ore: 0, giftcard: true })
    expect(r[0].giftcard).toBe(false)
    expect(refundTotal(r, new Map([[2, 1]]))).toBe(20000)
  })
  it('food money goes back onto the gift cards first, newest first, then the rest', () => {
    const cards = [{ card_id: 'a', last4: 'AAAA', paid_ore: 3000, returned_ore: 0 }, { card_id: 'b', last4: 'BBBB', paid_ore: 5000, returned_ore: 0 }]
    expect(refundGoesBack(10000, 0, cards, 'cash')).toEqual([
      { card_id: 'b', last4: 'BBBB', amount_ore: 5000 }, { card_id: 'a', last4: 'AAAA', amount_ore: 3000 }, { method: 'cash', amount_ore: 2000 }])
    expect(refundGoesBack(6000, 0, cards, 'cash')).toEqual([
      { card_id: 'b', last4: 'BBBB', amount_ore: 5000 }, { card_id: 'a', last4: 'AAAA', amount_ore: 1000 }])
    expect(refundGoesBack(4000, 0, [{ ...cards[0], returned_ore: 1000 }, { ...cards[1], returned_ore: 5000 }], 'card')).toEqual([
      { card_id: 'a', last4: 'AAAA', amount_ore: 2000 }, { method: 'card', amount_ore: 2000 }])
  })
  it('a refunded gift card goes back by the chosen way, never onto a card', () => {
    expect(refundGoesBack(20000, 20000, [{ card_id: 'a', last4: 'AAAA', paid_ore: 3000, returned_ore: 0 }], 'cash')).toEqual([{ method: 'cash', amount_ore: 20000 }])
  })
})

describe('refundBlocked', () => {
  it('stops online orders at the till: their money goes back through the app', () => {
    expect(refundBlocked({ channel: 'online' })).toBe("Online orders are refunded through the app's payment company — coming with the app.")
    expect(refundBlocked({ channel: 'till' })).toBeNull()
    expect(refundBlocked({})).toBeNull()
  })
})
