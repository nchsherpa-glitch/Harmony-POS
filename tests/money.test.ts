import { describe, it, expect } from 'vitest'
import { parseKr, formatKr } from '../src/money'

describe('parseKr', () => {
  it('reads kroner with comma or dot into øre', () => {
    expect(parseKr('65')).toBe(6500)
    expect(parseKr('65,50')).toBe(6550)
    expect(parseKr('65.5')).toBe(6550)
    expect(parseKr(' 0 ')).toBe(0)
    expect(parseKr('12,5 kr')).toBe(1250)
  })
  it('rejects nonsense, negatives, empty and too many decimals', () => {
    for (const bad of ['abc', '-1', '', '1,234', '1.2.3', '99999999']) expect(parseKr(bad)).toBeNull()
  })
})

describe('formatKr', () => {
  it('shows Danish kroner', () => {
    expect(formatKr(6550)).toBe('65,50 kr.')
    expect(formatKr(0)).toBe('0,00 kr.')
  })
})
