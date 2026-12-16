import { describe, expect, it } from 'vitest'
import type { MenuItem } from '../src/api'
import { menuSections } from '../src/menuSections'

describe('menuSections', () => {
  it('groups items under their category, in category order, skipping empty ones', () => {
    const cats = [{ id: 'b', name: 'Burgers' }, { id: 'x', name: 'Empty' }, { id: 'd', name: 'Drinks' }]
    const items = [{ id: 'cola', category_id: 'd' }, { id: 'buff', category_id: 'b' }, { id: 'dbl', category_id: 'b' }] as MenuItem[]
    const s = menuSections(items, cats)
    expect(s.map((x) => x.cat_id)).toEqual(['b', 'd'])
    expect(s.map((x) => x.name)).toEqual(['Burgers', 'Drinks'])
    expect(s[0].items.map((i) => i.id)).toEqual(['buff', 'dbl'])
    expect(s.map((x) => x.shade)).toEqual([0, 1])
  })
  it('cycles five shades', () => {
    const cats = Array.from({ length: 7 }, (_, i) => ({ id: 'c' + i, name: 'C' + i }))
    const items = cats.map((c) => ({ id: c.id + 'i', category_id: c.id })) as MenuItem[]
    expect(menuSections(items, cats).map((x) => x.shade)).toEqual([0, 1, 2, 3, 4, 0, 1])
  })
  it('carries each category colour (null = automatic)', () => {
    const cats = [{ id: 'b', name: 'Burgers', colour: 'red' }, { id: 'd', name: 'Drinks' }]
    const items = [{ id: 'buff', category_id: 'b' }, { id: 'cola', category_id: 'd' }] as MenuItem[]
    expect(menuSections(items, cats).map((x) => x.colour)).toEqual(['red', null])
  })
})
