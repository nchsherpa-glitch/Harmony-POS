import { describe, expect, it } from 'vitest'
import { applyDiscounts, toDiscountPayload, discountLabel, parseDiscountValue, type BasketDiscount } from '../src/discount'

describe('applyDiscounts (same numbers as the database tests)', () => {
  it('takes item discounts first, then shares an order discount by line value', () => {
    // 2 burgers with cheese (140 kr) + fries (30 kr); Student 10 % on the order, 10 kr off the fries.
    const r = applyDiscounts([14000, 3000], [{ kind: 'percent', value: 10 }, { kind: 'amount', value: 1000, line: 1 }])
    expect(r).toEqual({ amounts: [1600, 1000], perLine: [1400, 1200], total: 14400 })
  })
  it('gives leftover øre to the first lines on a tie', () => {
    expect(applyDiscounts([2500, 2500, 2500], [{ kind: 'amount', value: 1000 }]).perLine).toEqual([334, 333, 333])
  })
  it('gives leftover øre to the line with the largest remainder', () => {
    // 1 øre over 2 lines of 1 kr and 2 kr: remainders 1 and 2 → the second line gets it.
    expect(applyDiscounts([100, 200], [{ kind: 'amount', value: 1 }]).perLine).toEqual([0, 1])
  })
  it('never takes more than an item is worth, and refuses an order discount when nothing is left', () => {
    expect(applyDiscounts([3000], [{ kind: 'amount', value: 5000, line: 0 }])).toEqual({ amounts: [3000], perLine: [3000], total: 0 })
    expect(() => applyDiscounts([3000], [{ kind: 'percent', value: 100, line: 0 }, { kind: 'percent', value: 10 }])).toThrow('nothing left to discount')
  })
  it('rounds percents half up and works on what is left', () => {
    expect(applyDiscounts([6500], [{ kind: 'percent', value: 20 }, { kind: 'percent', value: 15 }]).amounts).toEqual([1300, 780])
    expect(applyDiscounts([1005], [{ kind: 'percent', value: 10 }]).amounts).toEqual([101])
  })
  it('does nothing without discounts', () => {
    expect(applyDiscounts([500, 700], [])).toEqual({ amounts: [], perLine: [0, 0], total: 1200 })
  })
})

describe('toDiscountPayload', () => {
  it('sends only which discount and which line (counted from 1)', () => {
    const ds: BasketDiscount[] = [
      { source: 'preset', discount_id: 'd1', name: 'Student', kind: 'percent', value: 10 },
      { source: 'preset', discount_id: 'd2', name: 'Cold', kind: 'amount', value: 1000, line: 0 },
      { source: 'custom', name: 'Waited long', kind: 'amount', value: 500, line: 2, approval_id: 'a1' },
      { source: 'voucher', code: 'HV-AAAA-BBBB', name: 'Party', kind: 'percent', value: 20 },
    ]
    expect(toDiscountPayload(ds)).toEqual([
      { source: 'preset', discount_id: 'd1' },
      { source: 'preset', discount_id: 'd2', line: 1 },
      { source: 'custom', kind: 'amount', value: 500, reason: 'Waited long', line: 3, approval_id: 'a1' },
      { source: 'voucher', code: 'HV-AAAA-BBBB' },
    ])
  })
})

describe('discountLabel and parseDiscountValue', () => {
  it('shows percent and kroner the Danish way', () => {
    expect(discountLabel('percent', 10)).toBe('10 %')
    expect(discountLabel('amount', 1250)).toBe('12,50 kr.')
  })
  it('reads typed values', () => {
    expect(parseDiscountValue('percent', '15')).toBe(15)
    expect(parseDiscountValue('amount', '12,50')).toBe(1250)
    expect(parseDiscountValue('amount', '20')).toBe(2000)
    expect(parseDiscountValue('percent', '0')).toBeNull()
    expect(parseDiscountValue('percent', '101')).toBeNull()
    expect(parseDiscountValue('percent', '12.5')).toBeNull()
    expect(parseDiscountValue('amount', 'abc')).toBeNull()
    expect(parseDiscountValue('amount', '10001')).toBeNull()
  })
})
