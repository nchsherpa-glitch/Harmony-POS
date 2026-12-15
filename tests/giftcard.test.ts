import { describe, expect, it } from 'vitest'
import { defaultValidUntil, GIFT_MAX, giftCardLabel, normalizeGiftCode } from '../src/giftcard'

describe('gift card rules', () => {
  it('reads a code however it was typed, the same way as the database', () => {
    expect(normalizeGiftCode(' hgc 7k4m-q2xd ')).toBe('7K4MQ2XD')
    expect(normalizeGiftCode('7K4M-Q2XD')).toBe('7K4MQ2XD')
    expect(normalizeGiftCode('HGC7K4MQ2XD')).toBe('7K4MQ2XD')
    // Only a full HGC code loses its HGC: anything else is left as typed (and simply won't be found).
    expect(normalizeGiftCode('hgc12')).toBe('HGC12')
    expect(normalizeGiftCode('')).toBe('')
  })
  it('is valid for 3 years by default', () => {
    expect(defaultValidUntil(new Date(2026, 11, 16))).toBe('2029-12-16')
    expect(defaultValidUntil(new Date(2028, 1, 29))).toBe('2031-02-28')
  })
  it('names a card by its last 4 letters', () => {
    expect(giftCardLabel('Q2XD')).toBe('Gift card ••••Q2XD')
    expect(GIFT_MAX).toBe(5)
  })
})
