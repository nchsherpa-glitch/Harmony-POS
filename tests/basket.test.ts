import { describe, it, expect } from 'vitest'
import { lineUnitOre, basketTotals, vatFromGross, describeLine, toSalePayload, pricedBasket, isGiftLine, type BasketLine } from '../src/basket'
import type { Menu } from '../src/api'

const menu: Menu = {
  categories: [{ id: 'c', name: 'Burgers', sort: 1, active: true }],
  items: [
    { id: 'burger', category_id: 'c', name: 'Classic Burger', kind: 'item', price_ore: 6500, sort: 1, active: true },
    { id: 'large', category_id: 'c', name: 'Large fries', kind: 'item', price_ore: 3500, sort: 2, active: true },
    { id: 'coke', category_id: 'c', name: 'Coke', kind: 'item', price_ore: 2500, sort: 3, active: true },
    { id: 'meal', category_id: 'c', name: 'Burger Meal', kind: 'meal', price_ore: 9900, sort: 4, active: true },
  ],
  groups: [{ id: 'g', name: 'Extras', max_select: null, sort: 1, active: true }],
  extras: [
    { id: 'cheese', group_id: 'g', name: 'Cheese', price_ore: 500, sort: 1, active: true },
    { id: 'bacon', group_id: 'g', name: 'Bacon', price_ore: 1000, sort: 2, active: true },
  ],
  links: [{ item_id: 'burger', group_id: 'g', sort: 1 }],
  slots: [
    { id: 's1', meal_item_id: 'meal', name: 'Burger', sort: 1 },
    { id: 's2', meal_item_id: 'meal', name: 'Side', sort: 2 },
    { id: 's3', meal_item_id: 'meal', name: 'Drink', sort: 3 },
  ],
  options: [
    { slot_id: 's1', item_id: 'burger', price_ore: 0, sort: 1 },
    { slot_id: 's2', item_id: 'large', price_ore: 500, sort: 1 },
    { slot_id: 's3', item_id: 'coke', price_ore: 0, sort: 1 },
  ],
}

const burger2: BasketLine = { key: 'a', item_id: 'burger', qty: 2, extras: ['cheese'], remove: [], choices: [] }
const meal: BasketLine = {
  key: 'b', item_id: 'meal', qty: 1, extras: [], remove: [],
  choices: [{ slot_id: 's1', item_id: 'burger', extras: ['bacon'], remove: [] }, { slot_id: 's2', item_id: 'large', extras: [], remove: [] }, { slot_id: 's3', item_id: 'coke', extras: [], remove: [] }],
}

describe('basket pricing (mirrors the server)', () => {
  it('prices an item with extras per unit', () => {
    expect(lineUnitOre(burger2, menu)).toBe(7000)
  })
  it('prices a meal with surcharges and extras on its burger', () => {
    expect(lineUnitOre(meal, menu)).toBe(9900 + 500 + 1000)
  })
  it('totals the basket and works out the moms inside the price', () => {
    expect(basketTotals([burger2, meal], menu, 25)).toEqual({ total_ore: 14000 + 11400, vat_ore: 5080 })
  })
  it('rounds moms to the nearest øre', () => {
    expect(vatFromGross(9900, 25)).toBe(1980)
    expect(vatFromGross(999, 25)).toBe(200)
    expect(vatFromGross(1000, 0)).toBe(0)
  })
})

describe('describeLine', () => {
  it('lists meal picks with their extras for staff and kitchen', () => {
    expect(describeLine(meal, menu)).toEqual({ title: 'Burger Meal', details: ['Burger: Classic Burger + Bacon', 'Side: Large fries', 'Drink: Coke'] })
    expect(describeLine(burger2, menu)).toEqual({ title: 'Classic Burger', details: ['+ Cheese'] })
  })
})

describe('toSalePayload', () => {
  it('sends only ids and quantities, never prices', () => {
    const p = toSalePayload([burger2, meal])
    expect(JSON.stringify(p)).not.toMatch(/price|ore/)
    expect(p[0]).toEqual({ item_id: 'burger', qty: 2, extras: ['cheese'], remove: [], choices: [] })
  })
})

describe('gift cards in the basket', () => {
  const card: BasketLine = { key: 'g', item_id: '', qty: 1, extras: [], remove: [], choices: [], giftcard: { value_ore: 20000, valid_until: '2029-12-16' } }
  const burger: BasketLine = { key: 'b', item_id: 'burger', qty: 1, extras: [], remove: [], choices: [] }
  it('is worth its value, has no moms, and gets no share of an order discount', () => {
    expect(lineUnitOre(card, menu)).toBe(20000)
    const t = pricedBasket([burger, card], menu, [{ kind: 'percent', value: 10 }], 25)
    expect(t.amounts).toEqual([650])
    expect(t.total_ore).toBe(25850)
    expect(t.vat_ore).toBe(1170)
    expect(t.perLine).toEqual([650, 0])
  })
  it('alone: nothing to discount', () => {
    expect(() => pricedBasket([card], menu, [{ kind: 'percent', value: 10 }], 25)).toThrow(/nothing left to discount/)
    expect(pricedBasket([card], menu, [], 25)).toMatchObject({ total_ore: 20000, vat_ore: 0 })
  })
  it('is sent as a gift card, and described with its date', () => {
    expect(toSalePayload([burger, card])[1]).toEqual({ giftcard: { value_ore: 20000, valid_until: '2029-12-16' } })
    expect(describeLine(card, menu)).toEqual({ title: 'Gift card', details: ['Valid until 16.12.2029'] })
    expect(isGiftLine(card)).toBe(true)
    expect(isGiftLine(burger)).toBe(false)
  })
})

describe('leave-outs', () => {
  const noOnion: BasketLine = { key: 'r', item_id: 'burger', qty: 1, extras: ['cheese'], remove: ['Onion'], choices: [] }
  it('shows the extras, then each leave-out', () => {
    expect(describeLine(noOnion, menu).details).toEqual(['+ Cheese', 'No Onion'])
  })
  it('sends the leave-outs with the order', () => {
    expect(toSalePayload([noOnion])[0]).toMatchObject({ item_id: 'burger', extras: ['cheese'], remove: ['Onion'] })
  })
  it('puts a meal choice\'s leave-outs in its own detail line', () => {
    const m: BasketLine = { ...meal, choices: [{ slot_id: 's1', item_id: 'burger', extras: ['cheese'], remove: ['Onion'] }, ...meal.choices.slice(1)] }
    expect(describeLine(m, menu).details[0]).toBe('Burger: Classic Burger + Cheese · No Onion')
    expect((toSalePayload([m])[0] as any).choices[0]).toEqual({ slot_id: 's1', item_id: 'burger', extras: ['cheese'], remove: ['Onion'] })
  })
  it('costs nothing', () => {
    expect(lineUnitOre(noOnion, menu)).toBe(7000)
  })
})
