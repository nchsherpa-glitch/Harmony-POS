import { describe, expect, it } from 'vitest'
import { kitchenRows, newArrivals, waitLabel } from '../src/kitchen'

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
