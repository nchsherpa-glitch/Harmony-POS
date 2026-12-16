import { describe, expect, it } from 'vitest'
import { receiptHtml } from '../src/screens/receipt'
import type { SaleRecord, StoreSettings } from '../src/api'

const settings = { address: '', cvr: '', phone: '', receipt_header: '', receipt_footer: '' } as unknown as StoreSettings
const base: SaleRecord = {
  id: 'abcdef123456', order_no: 7, business_day: '2026-12-16', dine: 'eat_in', status: 'paid', kind: 'sale', refers_to: null,
  total_ore: 14400, vat_rate: 25, vat_ore: 2880, created_at: '2026-12-16T12:00:00Z', finished_at: '2026-12-16T12:01:00Z', staff_id: 's',
  lines: [
    { line_no: 1, parent_line_no: null, line_type: 'item', slot_name: null, name: 'Burger', qty: 2, unit_price_ore: 6500, line_total_ore: 13000, discount_ore: 1400 },
    { line_no: 2, parent_line_no: 1, line_type: 'extra', slot_name: null, name: 'Cheese', qty: 2, unit_price_ore: 500, line_total_ore: 1000, discount_ore: 0 },
    { line_no: 3, parent_line_no: null, line_type: 'item', slot_name: null, name: 'Fries', qty: 1, unit_price_ore: 3000, line_total_ore: 3000, discount_ore: 1200 },
  ],
  payments: [{ method: 'cash', amount_ore: 14400, tendered_ore: 15000, change_ore: 600, external_ref: null }],
  discounts: [
    { n: 1, line_no: null, source: 'preset', name: 'Student', amount_ore: 1600 },
    { n: 2, line_no: 3, source: 'custom', name: 'Cold fries', amount_ore: 1000 },
  ],
}
const text = (html: string) => html.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ')

describe('receipt with discounts', () => {
  it('shows the item discount under its line, then subtotal, order discounts and the total after discounts', () => {
    const t = text(receiptHtml(base, 'KTM', 'Ann', settings))
    expect(t).toMatch(/Fries 30,00 kr\. Discount: Cold fries −10,00 kr\./)
    expect(t).toMatch(/Subtotal 170,00 kr\. Student −16,00 kr\. Total 144,00 kr\./)
    expect(t).toMatch(/Heraf moms 25% 28,80 kr\./)
  })
  it('shows no discount lines or subtotal for an order without discounts', () => {
    const plain = { ...base, discounts: [], total_ore: 17000, lines: base.lines.map((l) => ({ ...l, discount_ore: 0 })) }
    const t = text(receiptHtml(plain, 'KTM', 'Ann', settings))
    expect(t).not.toMatch(/Subtotal|Discount/)
  })
  it('on a refund shows the discount share that is taken off each line', () => {
    const refund: SaleRecord = { ...base, kind: 'refund', total_ore: 1800, vat_ore: 360, discounts: [],
      lines: [{ ...base.lines[2], line_no: 1, discount_ore: 1200 }] }
    const t = text(receiptHtml(refund, 'KTM', 'Ann', settings))
    expect(t).toMatch(/Fries 30,00 kr\. Discount given −12,00 kr\./)
    expect(t).toMatch(/Refunded −18,00 kr\./)
  })
})

describe('receipt with leave-outs', () => {
  it('labels a leave-out No <ingredient> under its item, without a price', () => {
    const r: SaleRecord = { ...base, discounts: [], total_ore: 13000, lines: [
      { ...base.lines[0], discount_ore: 0 },
      { line_no: 2, parent_line_no: 1, line_type: 'remove', slot_name: null, name: 'Onion', qty: 2, unit_price_ore: 0, line_total_ore: 0, discount_ore: 0 },
    ] }
    const t = text(receiptHtml(r, 'KTM', 'Ann', settings))
    expect(t).toMatch(/2 × Burger 130,00 kr\. No Onion/)
    expect(t).not.toMatch(/No Onion 0,00/)
  })
})

describe('receipt for an online order', () => {
  it('says it was paid online, for whom and when it is picked up', () => {
    const sale = { ...base, dine: 'takeaway' as const, staff_id: null as unknown as string, channel: 'online' as const,
      customer_name: 'Anna', pickup_at: '2026-12-16T17:30:00Z',
      payments: [{ method: 'online' as const, amount_ore: 14400, tendered_ore: null, change_ore: null, external_ref: 'pay_1' }] }
    const t = text(receiptHtml(sale as SaleRecord, 'KTM', '', settings))
    expect(t).toContain('Paid online')
    expect(t).toContain('Online order for Anna')
    expect(t).not.toContain('Cash given')
  })
})
