import { describe, expect, it } from 'vitest'
import { reportHtml } from '../src/screens/zreport'
import type { PeriodReport, StoreSettings } from '../src/api'

const settings = { address: '', cvr: '', phone: '' } as unknown as StoreSettings
const report: PeriodReport = {
  seq: { from: 1, to: 9 }, sales: { count: 4, total_ore: 50000, vat_ore: 10000 }, refunds: { count: 0, total_ore: 0, vat_ore: 0 },
  net_ore: 50000, vat: [], methods: { cash_in_ore: 50000, cash_out_ore: 0, card_in_ore: 0, card_out_ore: 0 },
  dine: { eat_in_ore: 50000, takeaway_ore: 0 }, staff: [], items: [], cancelled: { count: 0, total_ore: 0 }, first: null, last: null,
}
const text = (html: string) => html.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ')
const view = (r: PeriodReport) => text(reportHtml({ kind: 'X', report: r, period_start: null, period_end: '2026-12-16T20:00:00Z' }, 'KTM', settings))

describe('report discounts section', () => {
  it('shows the count and amount, per discount name and per staff member', () => {
    const t = view({ ...report, discounts: {
      count: 4, amount_ore: 9550, refunded_ore: 3150,
      by_name: [{ name: 'Custom', source: 'custom', count: 1, amount_ore: 1000 }, { name: 'Student', source: 'preset', count: 2, amount_ore: 3550 },
                { name: 'Welcome 50', source: 'voucher', count: 1, amount_ore: 5000 }],
      by_staff: [{ staff_id: 's', name: 'Cash8', count: 4, amount_ore: 9550 }],
    } })
    expect(t).toMatch(/Discounts \(4\) -95,50 kr\./)
    expect(t).toMatch(/Student \(2\) -35,50 kr\./)
    expect(t).toMatch(/Voucher: Welcome 50 \(1\) -50,00 kr\./)
    expect(t).toMatch(/Custom \(1\) -10,00 kr\./)
    expect(t).toMatch(/Cash8: 4 discounts -95,50 kr\./)
    expect(t).toMatch(/Of which on refunded items 31,50 kr\./)
  })
  it('leaves the section out on older reports and periods without discounts', () => {
    expect(view(report)).not.toMatch(/Discounts/)
    expect(view({ ...report, discounts: { count: 0, amount_ore: 0, refunded_ore: 0, by_name: [], by_staff: [] } })).not.toMatch(/Discounts/)
  })
})
