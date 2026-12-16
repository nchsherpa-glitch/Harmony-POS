import { describe, expect, it } from 'vitest'
import { customerHtml } from '../src/screens/customer'
import { thanksView, welcomeView, type DisplayView } from '../src/display'
import { formatKr } from '../src/money'

const paying = (over: Partial<Extract<DisplayView, { state: 'paying' }>>): DisplayView => ({
  state: 'paying', shop: 'KTM', method: 'cash', total_ore: 17200, gifts: [], to_pay_ore: 17200, given_ore: null, change_ore: null, ...over })

describe('customerHtml', () => {
  it('welcome', () => {
    const h = customerHtml(welcomeView('KTM Smash Burger', 'Tak for besøget'))
    expect(h).toContain('Velkommen · Welcome'); expect(h).toContain('KTM Smash Burger'); expect(h).toContain('Tak for besøget')
  })
  it('welcome lists the dishes with their recipes', () => {
    const h = customerHtml(welcomeView('KTM', null, [{ name: 'Classic Buff', price_ore: 8500, recipe: 'Smashed buff patty · Cheddar' }]))
    for (const s of ['Classic Buff', formatKr(8500), 'Smashed buff patty · Cheddar', 'class="cust-recipe"']) expect(h).toContain(s)
    expect(customerHtml(welcomeView('KTM', null))).not.toContain('cust-menu')
  })
  it('order', () => {
    const h = customerHtml({ state: 'order', shop: 'KTM', total_ore: 17200, vat_ore: 3440, discounts: [{ name: 'Voucher', amount_ore: 1000 }],
      lines: [{ qty: 2, title: 'Burger', details: ['+ Cheese'], recipe: 'Bun · Patty', amount_ore: 19000, discounts: [{ name: 'Staff 20%', amount_ore: 3800 }] }] })
    for (const s of ['Burger', '+ Cheese', 'Staff 20%', 'Voucher', 'I alt · Total', formatKr(17200), 'incl. moms', formatKr(3440), '−' + formatKr(3800)])
      expect(h).toContain(s)
    expect(h).toContain('class="cust-lines"')
    expect(h).toContain('<div class="cust-recipe">Bun · Patty</div>')
  })
  it('paying with gift cards shows what is still to pay', () => {
    const h = customerHtml(paying({ method: 'giftcard', gifts: [{ name: 'Gift card ••••7KQ2', amount_ore: 8000 }], to_pay_ore: 9200 }))
    expect(h).toContain('Gift card ••••7KQ2'); expect(h).toContain('Mangler · Still to pay'); expect(h).toContain(formatKr(9200))
  })
  it('paying cash, before and after the cash is given', () => {
    expect(customerHtml(paying({}))).toContain('At betale · To pay')
    const h = customerHtml(paying({ to_pay_ore: 13600, given_ore: 20000, change_ore: 6400 }))
    expect(h).toContain('Betalt · Paid'); expect(h).toContain('Byttepenge · Change'); expect(h).toContain('64,00 kr.')
  })
  it('paying by card', () => {
    expect(customerHtml(paying({ method: 'card' }))).toContain('Betal på kortterminalen · Please pay on the card reader')
  })
  it('thank you', () => {
    const h = customerHtml(thanksView('KTM', 12, 6400))
    expect(h).toContain('Tak! · Thank you!'); expect(h).toContain('Ordre · Order #12'); expect(h).toContain('64,00 kr.')
    expect(customerHtml(thanksView('KTM', 3, null))).not.toContain('Byttepenge')
  })
  it('escapes what it shows', () => {
    const h = customerHtml(welcomeView('<b>x</b>', null))
    expect(h).not.toContain('<b>x</b>'); expect(h).toContain('&lt;b&gt;x&lt;/b&gt;')
  })
})
