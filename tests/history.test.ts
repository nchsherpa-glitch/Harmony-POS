import { describe, expect, it } from 'vitest'
import { historyCsv, lastDays, whereFilter } from '../src/history'
import type { HistoryRow } from '../src/api'

const row = (o: Partial<HistoryRow>): HistoryRow => ({
  id: 'x', business_day: '2026-12-16', order_no: 7, finished_at: '2026-12-16T11:05:00Z', kind: 'sale', refers_to: null,
  original_order_no: null, original_business_day: null, staff_name: 'Pashi', summary: 'Buff Burger, Coke',
  total_ore: 11000, net_ex_vat_ore: 680000, cost_ore: 192000, profit_ore: 488000, missing: 0, ...o,
})

describe('historyCsv', () => {
  const lines = historyCsv([
    row({}),
    row({ kind: 'refund', order_no: 9, total_ore: -8500, net_ex_vat_ore: -6800, cost_ore: -1920, profit_ore: -4880, original_order_no: 7 }),
    row({ summary: 'Burger; "big"\nx', missing: 1 }),
  ]).split('\r\n')

  it('starts with a BOM and the header', () => {
    expect(lines[0]).toBe('\uFEFFDay;Time;Order;Kind;Staff;Items;Total;Sales excl. moms;Food cost;Profit;Items without cost')
  })
  it('writes Danish amounts without kr. or thousands dots, Copenhagen time', () => {
    expect(lines[1]).toBe('2026-12-16;12:05;7;Sale;Pashi;Buff Burger, Coke;110,00;6800,00;1920,00;4880,00;0')
  })
  it('writes refunds negative, pointing to their order', () => {
    expect(lines[2]).toBe('2026-12-16;12:05;9;Refund of #7;Pashi;Buff Burger, Coke;-85,00;-68,00;-19,20;-48,80;0')
  })
  it('quotes awkward item text and counts items without a cost', () => {
    expect(lines[3]).toBe('2026-12-16;12:05;7;Sale;Pashi;"Burger; ""big"" x";110,00;6800,00;1920,00;4880,00;1')
  })
})

describe('lastDays', () => {
  it('counts back including today', () => {
    expect(lastDays('2026-12-16', 7)).toEqual({ from: '2026-12-10', to: '2026-12-16' })
    expect(lastDays('2026-03-02', 7)).toEqual({ from: '2026-02-24', to: '2026-03-02' })
  })
})

describe('the Where filter', () => {
  it('asks for online orders by channel, eat in and takeaway by where they eat', () => {
    expect(whereFilter('online')).toEqual({ channel: 'online' })
    expect(whereFilter('eat_in')).toEqual({ dine: 'eat_in' })
    expect(whereFilter('takeaway')).toEqual({ dine: 'takeaway' })
    expect(whereFilter('')).toEqual({})
  })
  it('names the customer of an online order where the staff member would be', () => {
    const [, l] = historyCsv([row({ staff_name: null, channel: 'online', customer_name: 'Anna' })]).split('\r\n')
    expect(l.split(';')[4]).toBe('Online: Anna')
  })
})
