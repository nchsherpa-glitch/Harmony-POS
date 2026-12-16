import { describe, expect, it } from 'vitest'
import { recipeList } from '../src/recipe'

describe('recipeList (same rule as the database)', () => {
  it('splits on new lines and commas, trims, drops empties and counts a repeat once, keeping the first spelling', () => {
    expect(recipeList(' A \n\nB, b ,C')).toEqual(['A', 'B', 'C'])
    expect(recipeList('Potato, Salt, salt')).toEqual(['Potato', 'Salt'])
    expect(recipeList('Bun\r\nPatty')).toEqual(['Bun', 'Patty'])
  })
  it('is empty for no recipe', () => {
    expect(recipeList('')).toEqual([])
    expect(recipeList(null)).toEqual([])
    expect(recipeList(undefined)).toEqual([])
  })
})
