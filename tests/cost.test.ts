import { describe, expect, it } from 'vitest'
import { costLine, marginPct, parseAmount, priceExMoms, recipeCost, toBase, unitCost, type Ingredient } from '../src/cost'

const ing = (id: string, unit: Ingredient['unit'], pack_qty: number, pack_price_ore: number): Ingredient =>
  ({ id, name: id, unit, pack_qty, pack_price_ore, active: true })
const ings = [ing('mince', 'g', 1000, 12000), ing('bun', 'pcs', 48, 9600), ing('cheddar', 'pcs', 10, 2500), ing('onion', 'g', 1000, 1500)]
const burger = [{ ingredient_id: 'mince', qty: 120 }, { ingredient_id: 'bun', qty: 1 }, { ingredient_id: 'cheddar', qty: 1 }, { ingredient_id: 'onion', qty: 20 }]

describe('food cost', () => {
  it('turns kg and l into g and ml', () => {
    expect(toBase(1, 'kg')).toEqual({ qty: 1000, unit: 'g' })
    expect(toBase(2, 'l')).toEqual({ qty: 2000, unit: 'ml' })
    expect(toBase(48, 'pcs')).toEqual({ qty: 48, unit: 'pcs' })
  })
  it('costs a unit and a recipe like the database', () => {
    expect(unitCost(ings[0])).toBe(12)
    expect(recipeCost(burger, ings)).toBe(1920)
    expect(recipeCost([], ings)).toBe(0)
  })
  it('works out the margin without moms', () => {
    expect(priceExMoms(8500, 25)).toBe(6800)
    expect(marginPct(8500, 25, 1920)).toBe(72)
    expect(marginPct(0, 25, 10)).toBeNull()
    expect(costLine(8500, 25, 1920)).toBe('Cost 19,20 kr. · price excl. moms 68,00 kr. · margin 72 %')
  })
  it('reads amounts with a comma or a point', () => {
    expect(parseAmount('0,5')).toBe(0.5)
    expect(parseAmount('120')).toBe(120)
    expect(parseAmount(' 1.25 ')).toBe(1.25)
    for (const bad of ['', 'abc', '0', '-1', '100001', '1,2,3']) expect(parseAmount(bad)).toBeNull()
  })
})
