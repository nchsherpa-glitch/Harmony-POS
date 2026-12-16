import { describe, expect, it } from 'vitest'
import { COLOURS, isColourKey, tileClass } from '../src/tileColour'

describe('tile colours', () => {
  it('has the eight colours in order, with readable text', () => {
    expect(COLOURS.map((c) => c.key)).toEqual(['cobalt', 'navy', 'lime', 'red', 'orange', 'green', 'purple', 'grey'])
    expect(COLOURS.filter((c) => c.text === 'black').map((c) => c.key)).toEqual(['lime', 'orange'])
    expect(COLOURS.find((c) => c.key === 'lime')).toMatchObject({ name: 'Lime', hex: '#b0ff1a' })
  })
  it('item colour wins, then the category colour, then the automatic shade', () => {
    expect(tileClass('lime', 'red', 2)).toBe('tile-lime')
    expect(tileClass(null, 'red', 2)).toBe('tile-red')
    expect(tileClass(null, null, 3)).toBe('shade-3')
  })
  it('ignores colours it does not know', () => {
    expect(tileClass('pink', null, 1)).toBe('shade-1')
    expect(tileClass(undefined, 'pink', 0)).toBe('shade-0')
    expect(tileClass('pink', 'navy', 0)).toBe('tile-navy')
    expect(isColourKey('red')).toBe(true)
    expect(isColourKey('Red')).toBe(false)
    expect(isColourKey(null)).toBe(false)
  })
})
