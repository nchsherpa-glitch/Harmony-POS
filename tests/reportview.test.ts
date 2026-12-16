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

describe('report gift cards section', () => {
  const withGifts: PeriodReport = { ...report,
    methods: { ...report.methods, giftcard_in_ore: 8000, giftcard_out_ore: 3000 },
    gift_cards: { sold_count: 2, sold_ore: 28000, refunded_count: 1, refunded_ore: 20000, redeemed_ore: 8000, returned_ore: 3000 } }
  it('keeps gift cards apart from sales: sold, refunded, paid with them, put back', () => {
    const t = view(withGifts)
    expect(t).toMatch(/Gift cards \(no moms\)/)
    expect(t).toMatch(/Sold \(2\) 280,00 kr\./)
    expect(t).toMatch(/Refunded \(1\) -200,00 kr\./)
    expect(t).toMatch(/Paid with gift cards 80,00 kr\./)
    expect(t).toMatch(/Put back on gift cards -30,00 kr\./)
    expect(t).toMatch(/Gift card in 80,00 kr\. Gift card out \(refunds\) -30,00 kr\./)
    expect(t).toMatch(/Sales \(4\) 500,00 kr\./)
  })
  it('leaves it out on older reports and periods without gift cards', () => {
    expect(view(report)).not.toMatch(/Gift card/)
    expect(view({ ...report, gift_cards: { sold_count: 0, sold_ore: 0, refunded_count: 0, refunded_ore: 0, redeemed_ore: 0, returned_ore: 0 },
      methods: { ...report.methods, giftcard_in_ore: 0, giftcard_out_ore: 0 } })).not.toMatch(/Gift card/)
  })
})

describe('online payments on the X and Z report', () => {
  it('shows online money on its own lines when there was any', () => {
    const t = view({ ...report, methods: { ...report.methods, online_in_ore: 12900, online_out_ore: 0 } })
    expect(t).toMatch(/Online in 129,00/)
    expect(t).toMatch(/Online out \(refunds\)/)
  })
  it('leaves them out otherwise', () => {
    expect(view({ ...report, methods: { ...report.methods, online_in_ore: 0, online_out_ore: 0 } })).not.toContain('Online')
    expect(view(report)).not.toContain('Online')
  })
})
