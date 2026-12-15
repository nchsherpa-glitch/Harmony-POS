import { describe, expect, it } from 'vitest'
import { voucherCardHtml, defaultValidUntil, usesLabel } from '../src/screens/discounts'

describe('voucher card', () => {
  it('has the shop, name, value, last day, the code in large letters and a QR code of the code', async () => {
    const html = await voucherCardHtml('KTM Smash Burger', { name: 'Welcome 50', kind: 'amount', value: 5000, valid_until: '2027-01-15' }, 'HV-7K4M-Q2XD')
    expect(html).toContain('KTM Smash Burger')
    expect(html).toContain('Welcome 50')
    expect(html).toContain('50,00 kr.')
    expect(html).toContain('15.01.2027')
    expect(html).toMatch(/class="v-code">HV-7K4M-Q2XD</)
    expect(html).toMatch(/<svg[^>]*>.*<\/svg>/s)
  })
  it('escapes names', async () => {
    const html = await voucherCardHtml('<b>', { name: '<i>x', kind: 'percent', value: 20, valid_until: '2027-01-15' }, 'HV-AAAA-BBBB')
    expect(html).not.toContain('<i>x')
    expect(html).toContain('20 %')
  })
})

describe('voucher helpers', () => {
  it('suggests 30 days from today (Copenhagen) as the last day', () => {
    expect(defaultValidUntil(Date.parse('2026-12-16T12:00:00Z'))).toBe('2027-01-15')
    expect(defaultValidUntil(Date.parse('2026-12-31T23:30:00Z'))).toBe('2027-01-31') // already 1 January in Copenhagen
  })
  it('shows uses against the limit', () => {
    expect(usesLabel(0, null)).toBe('0 used · no limit')
    expect(usesLabel(3, 5)).toBe('3 of 5 used')
    expect(usesLabel(5, 5)).toBe('Used up (5 of 5)')
  })
})
