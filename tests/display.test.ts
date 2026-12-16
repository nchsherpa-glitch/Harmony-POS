import { describe, expect, it } from 'vitest'
import type { Menu } from '../src/api'
import type { BasketLine } from '../src/basket'
import { buildView, guestMenu, thanksView, welcomeView, type TillState } from '../src/display'

const menu = {
  categories: [], slots: [], options: [], links: [], groups: [],
  items: [
    { id: 'burger', category_id: 'c', name: 'Burger', kind: 'item', price_ore: 8500, sort: 1, active: true, ingredients: 'Smashed buff patty\nCheddar\nPickles\nOnion' },
    { id: 'cola', category_id: 'c', name: 'Cola', kind: 'item', price_ore: 3000, sort: 2, active: true },
  ],
  extras: [{ id: 'cheese', group_id: 'g', name: 'Cheese', price_ore: 1000, sort: 1, active: true }],
} as unknown as Menu

const line = (key: string, item_id: string, qty: number, extras: string[] = []): BasketLine => ({ key, item_id, qty, extras, remove: [], choices: [] })
const base = (over: Partial<TillState> = {}): TillState => ({
  shop: 'KTM Smash Burger', footer: null, basket: [], menu, discounts: [],
  priced: { amounts: [], total_ore: 0, vat_ore: 0 }, pay: null, guest: [], ...over,
})
const order = () => base({
  basket: [line('k1', 'burger', 2, ['cheese']), line('k2', 'cola', 1)],
  discounts: [{ name: 'Staff 20%', lineKey: 'k1' }, { name: 'Voucher' }],
  priced: { amounts: [3800, 1000], total_ore: 17200, vat_ore: 3440 },
})

describe('buildView', () => {
  it('welcome when the basket is empty', () => {
    expect(buildView(base())).toEqual({ state: 'welcome', shop: 'KTM Smash Burger', footer: '', menu: [] })
    const guest = [{ name: 'Burger', price_ore: 8500, recipe: 'Smashed buff patty · Cheddar' }]
    expect(buildView(base({ guest }))).toMatchObject({ state: 'welcome', menu: guest })
  })

  it('order lines with extras and line and order discounts', () => {
    expect(buildView(order())).toEqual({
      state: 'order', shop: 'KTM Smash Burger',
      lines: [
        { qty: 2, title: 'Burger', details: ['+ Cheese'], recipe: 'Smashed buff patty · Cheddar · Pickles · Onion', amount_ore: 19000, discounts: [{ name: 'Staff 20%', amount_ore: 3800 }] },
        { qty: 1, title: 'Cola', details: [], recipe: '', amount_ore: 3000, discounts: [] },
      ],
      discounts: [{ name: 'Voucher', amount_ore: 1000 }], total_ore: 17200, vat_ore: 3440,
    })
  })

  it('a gift card being bought shows as Gift card with its value', () => {
    const v = buildView(base({
      basket: [{ key: 'g', item_id: '', qty: 1, extras: [], remove: [], choices: [], giftcard: { value_ore: 50000, valid_until: '2029-12-16' } }],
      priced: { amounts: [], total_ore: 50000, vat_ore: 0 },
    }))
    expect(v.state === 'order' && v.lines[0]).toMatchObject({ title: 'Gift card', amount_ore: 50000, recipe: '' })
  })

  it('paying after a gift card shows what is still to pay', () => {
    const v = buildView({ ...order(), pay: { method: 'giftcard', to_pay_ore: 9200, gifts: [{ last4: '7KQ2', amount_ore: 8000 }], given_ore: null } })
    expect(v).toEqual({ state: 'paying', shop: 'KTM Smash Burger', method: 'giftcard', total_ore: 17200,
      gifts: [{ name: 'Gift card ••••7KQ2', amount_ore: 8000 }], to_pay_ore: 9200, given_ore: null, change_ore: null })
  })

  it('cash change only once enough is given', () => {
    const pay = (given_ore: number | null) => buildView({ ...order(), pay: { method: 'cash', to_pay_ore: 13600, gifts: [], given_ore } })
    expect(pay(20000)).toMatchObject({ state: 'paying', given_ore: 20000, change_ore: 6400 })
    expect(pay(13600)).toMatchObject({ change_ore: 0 })
    expect(pay(10000)).toMatchObject({ given_ore: 10000, change_ore: null })
    expect(pay(null)).toMatchObject({ change_ore: null })
  })

  it('never passes on anything else', () => {
    const extra = { staff: 'Pashi Sherpa', token: 'tok-123', code: 'HGC-AB23-CD45' }
    for (const s of [order(), base(), { ...order(), pay: { method: 'card' as const, to_pay_ore: 1, gifts: [{ last4: 'CD45', amount_ore: 1 }], given_ore: null } }]) {
      const json = JSON.stringify(buildView({ ...s, ...extra } as TillState))
      expect(json).not.toContain('Pashi')
      expect(json).not.toContain('tok-123')
      expect(json).not.toContain('HGC-')
    }
  })

  it('welcomeView and thanksView', () => {
    expect(welcomeView('KTM', 'Tak for besøget')).toEqual({ state: 'welcome', shop: 'KTM', footer: 'Tak for besøget', menu: [] })
    expect(thanksView('KTM', 12, 6400)).toEqual({ state: 'thanks', shop: 'KTM', order_no: 12, change_ore: 6400 })
  })
})

describe('guestMenu', () => {
  const it_ = (id: string, cat: string, sort: number, ingredients: string, active = true, kind = 'item') =>
    ({ id, category_id: cat, name: id, kind, price_ore: 1000 + sort, sort, active, ingredients })
  it('lists active items with a recipe, by category then item order, at most 12', () => {
    const m = { ...menu, items: [
      it_('b2', 'cb', 2, 'Bun, Patty'), it_('b1', 'cb', 1, 'Bun\nPatty\nOnion'), it_('cola', 'cd', 1, ''),
      it_('off', 'cb', 3, 'Bun', false), it_('fries', 'cs', 1, 'Potato, Salt'),
      ...Array.from({ length: 12 }, (_, i) => it_('x' + i, 'cx', i, 'Thing')),
    ] } as unknown as Menu
    const g = guestMenu(m, ['cs', 'cb', 'cd', 'cx'])
    expect(g.slice(0, 3)).toEqual([
      { name: 'fries', price_ore: 1001, recipe: 'Potato · Salt' },
      { name: 'b1', price_ore: 1001, recipe: 'Bun · Patty · Onion' },
      { name: 'b2', price_ore: 1002, recipe: 'Bun · Patty' },
    ])
    expect(g).toHaveLength(12)
    expect(g.map((x) => x.name)).not.toContain('off')
    expect(g.map((x) => x.name)).not.toContain('cola')
  })
})
