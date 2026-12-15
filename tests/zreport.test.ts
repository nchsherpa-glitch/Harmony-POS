import { describe, it, expect } from 'vitest'
import { cashDifference, nextOpening, validateClose, shopLines, MAX_CASH_ORE } from '../src/zreport'

describe('end of day cash', () => {
  it('works out short, over and even', () => {
    expect(cashDifference(113000, 112000)).toEqual({ ore: -1000, kind: 'short' })
    expect(cashDifference(100000, 100500)).toEqual({ ore: 500, kind: 'over' })
    expect(cashDifference(100000, 100000)).toEqual({ ore: 0, kind: 'even' })
  })
  it('keeps counted minus bank as the next opening cash', () => {
    expect(nextOpening(112000, 12000)).toBe(100000)
  })
  const ok = { counted: 112000, bank: 12000, reason: 'Wrong change', expected: 113000, first: false, starting: null }
  it('accepts a normal close', () => {
    expect(validateClose(ok)).toBeNull()
    expect(validateClose({ ...ok, counted: 113000, reason: '' })).toBeNull()
  })
  it('uses the same messages as the database', () => {
    expect(validateClose({ ...ok, counted: null })).toMatch(/counted/i)
    expect(validateClose({ ...ok, bank: 112001 })).toBe('More to the bank than is in the drawer.')
    expect(validateClose({ ...ok, reason: '  ' })).toBe('Write why the cash is short.')
    expect(validateClose({ ...ok, counted: 114000, reason: 'x' })).toBe('Write why the cash is over.')
    expect(validateClose({ ...ok, first: true, starting: null })).toMatch(/starting cash/)
    expect(validateClose({ ...ok, counted: MAX_CASH_ORE + 1 })).toMatch(/1\.000\.000/)
  })
})

describe('shop lines on receipts and reports', () => {
  it('shows address lines, CVR and phone only when set', () => {
    expect(shopLines({ address: 'Nørregade 1\n1165 København K', cvr: '12345678', phone: '+45 11 22 33 44' }))
      .toEqual(['Nørregade 1', '1165 København K', 'CVR 12345678', 'Tlf. +45 11 22 33 44'])
    expect(shopLines({ address: null, cvr: null, phone: null })).toEqual([])
  })
})
