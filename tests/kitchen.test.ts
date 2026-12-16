import { describe, expect, it } from 'vitest'
import { amountLabel, isLate, kitchenRows, kitchenTally, newArrivals, waitLabel } from '../src/kitchen'

describe('waitLabel', () => {
  const paid = '2026-12-15T12:00:00Z'
  const at = (m: number) => Date.parse(paid) + m * 60000
  it('reads naturally', () => {
    expect(waitLabel(paid, at(0.5))).toBe('just now')
    expect(waitLabel(paid, at(1))).toBe('1 min')
    expect(waitLabel(paid, at(12))).toBe('12 min')
    expect(waitLabel(paid, at(65))).toBe('1 h 05 min')
    expect(waitLabel(paid, at(-3))).toBe('just now') // clocks slightly apart
  })
})

describe('kitchenRows', () => {
  it('shows a leave-out as NO <ingredient> under its item, and the recipe on one line', () => {
    const rows = kitchenRows([
      { line_no: 1, parent_line_no: null, line_type: 'item', slot_name: null, name: 'Classic Burger', qty: 1, item_id: 'b' },
      { line_no: 2, parent_line_no: 1, line_type: 'remove', slot_name: null, name: 'Onion', qty: 1 },
    ], { b: 'Patty\nCheddar\nOnion' })
    expect(rows).toEqual([
      { depth: 0, kind: 'item', text: '1 × Classic Burger' },
      { depth: 1, kind: 'ingredients', text: 'Patty, Cheddar, Onion' },
      { depth: 1, kind: 'remove', text: 'NO Onion' },
    ])
  })
  it('nests extras and meal choices under their item', () => {
    const rows = kitchenRows([
      { line_no: 1, parent_line_no: null, line_type: 'item', slot_name: null, name: 'Classic Burger', qty: 2 },
      { line_no: 2, parent_line_no: 1, line_type: 'extra', slot_name: null, name: 'Bacon', qty: 1 },
      { line_no: 3, parent_line_no: null, line_type: 'meal', slot_name: null, name: 'Burger Meal', qty: 1 },
      { line_no: 4, parent_line_no: 3, line_type: 'choice', slot_name: 'Burger', name: 'Classic Burger', qty: 1 },
      { line_no: 5, parent_line_no: 4, line_type: 'extra', slot_name: null, name: 'No onion', qty: 1 },
      { line_no: 6, parent_line_no: 3, line_type: 'choice', slot_name: 'Drink', name: 'Coke', qty: 1 },
    ])
    expect(rows).toEqual([
      { depth: 0, kind: 'item', text: '2 × Classic Burger' },
      { depth: 1, kind: 'extra', text: '+ Bacon' },
      { depth: 0, kind: 'meal', text: '1 × Burger Meal' },
      { depth: 1, kind: 'choice', text: 'Burger: Classic Burger' },
      { depth: 2, kind: 'extra', text: '+ No onion' },
      { depth: 1, kind: 'choice', text: 'Drink: Coke' },
    ])
  })
})

describe('newArrivals', () => {
  it('ignores the first load and finds only new tickets after that', () => {
    expect(newArrivals(null, ['a', 'b'])).toEqual([])
    expect(newArrivals(new Set(['a']), ['a', 'b', 'c'])).toEqual(['b', 'c'])
    expect(newArrivals(new Set(['a', 'b']), ['a'])).toEqual([])
  })
})

describe('kitchenRows with ingredients', () => {
  it('shows what goes in an item under it, also when chosen inside a meal', () => {
    const rows = kitchenRows([
      { line_no: 1, parent_line_no: null, line_type: 'item', item_id: 'classic', slot_name: null, name: 'Classic', qty: 1 },
      { line_no: 2, parent_line_no: 1, line_type: 'extra', item_id: null, slot_name: null, name: 'Bacon', qty: 1 },
      { line_no: 3, parent_line_no: null, line_type: 'meal', item_id: 'meal', slot_name: null, name: 'Meal', qty: 1 },
      { line_no: 4, parent_line_no: 3, line_type: 'choice', item_id: 'classic', slot_name: 'Burger', name: 'Classic', qty: 1 },
      { line_no: 5, parent_line_no: 3, line_type: 'choice', item_id: 'coke', slot_name: 'Drink', name: 'Coke', qty: 1 },
    ], { classic: 'Beef, cheddar, pickles', meal: 'never shown for a meal' })
    expect(rows).toEqual([
      { depth: 0, kind: 'item', text: '1 × Classic' },
      { depth: 1, kind: 'ingredients', text: 'Beef, cheddar, pickles' },
      { depth: 1, kind: 'extra', text: '+ Bacon' },
      { depth: 0, kind: 'meal', text: '1 × Meal' },
      { depth: 1, kind: 'choice', text: 'Burger: Classic' },
      { depth: 2, kind: 'ingredients', text: 'Beef, cheddar, pickles' },
      { depth: 1, kind: 'choice', text: 'Drink: Coke' },
    ])
  })
})

describe('kitchenTally', () => {
  const menu = {
    categories: [{ id: 'd', name: 'Drinks', sort: 2 }, { id: 'b', name: 'Burgers', sort: 1 }],
    items: [
      { id: 'classic', category_id: 'b', name: 'Classic', sort: 1 },
      { id: 'double', category_id: 'b', name: 'Double', sort: 2 },
      { id: 'meal', category_id: 'b', name: 'Meal', sort: 3 },
      { id: 'coke', category_id: 'd', name: 'Coke', sort: 1 },
      { id: 'fanta', category_id: 'd', name: 'Fanta', sort: 2 },
    ],
  }
  const line = (line_no: number, line_type: 'item' | 'meal' | 'choice' | 'extra', item_id: string | null, qty: number, parent: number | null = null) =>
    ({ line_no, parent_line_no: parent, line_type, item_id, slot_name: null, name: '', qty })
  it('counts what is waiting to be made and what was sold today, per menu group', () => {
    const waiting = [
      { status: 'new' as const, lines: [line(1, 'item', 'classic', 2), line(2, 'extra', null, 1, 1)] },
      { status: 'new' as const, lines: [line(1, 'meal', 'meal', 1), line(2, 'choice', 'double', 1, 1), line(3, 'choice', 'coke', 1, 1)] },
      { status: 'done' as const, lines: [line(1, 'item', 'classic', 9)] },
    ]
    const sold = [{ item_id: 'classic', qty: 30 }, { item_id: 'coke', qty: 12 }, { item_id: 'double', qty: 4 }]
    expect(kitchenTally(menu, waiting, sold)).toEqual([
      { name: 'Burgers', toMake: 3, sold: 34, items: [
        { name: 'Classic', toMake: 2, sold: 30 }, { name: 'Double', toMake: 1, sold: 4 }] },
      { name: 'Drinks', toMake: 1, sold: 12, items: [{ name: 'Coke', toMake: 1, sold: 12 }] },
    ])
  })
  it('is empty on a quiet morning', () => {
    expect(kitchenTally(menu, [], [])).toEqual([])
  })
})

describe('isLate', () => {
  const paid = '2026-12-15T12:00:00Z'
  const at = (m: number) => Date.parse(paid) + m * 60000
  it('turns late once the prep target is reached', () => {
    expect(isLate(paid, at(9.9), 10)).toBe(false)
    expect(isLate(paid, at(10), 10)).toBe(true)
    expect(isLate(paid, at(65), 10)).toBe(true)
    expect(isLate(paid, at(-3), 10)).toBe(false) // clocks slightly apart
  })
})

describe('amountLabel', () => {
  it('writes amounts in easy units', () => {
    expect(amountLabel(840, 'g')).toBe('840 g')
    expect(amountLabel(1000, 'g')).toBe('1 kg')
    expect(amountLabel(1350, 'g')).toBe('1.35 kg')
    expect(amountLabel(1234.5, 'g')).toBe('1.23 kg')
    expect(amountLabel(999.96, 'g')).toBe('1 kg')
    expect(amountLabel(0.4, 'g')).toBe('0.4 g')
    expect(amountLabel(840, 'ml')).toBe('840 ml')
    expect(amountLabel(2500, 'ml')).toBe('2.5 l')
    expect(amountLabel(42, 'pcs')).toBe('42 pcs')
    expect(amountLabel(2.25, 'pcs')).toBe('2.3 pcs')
  })
})
