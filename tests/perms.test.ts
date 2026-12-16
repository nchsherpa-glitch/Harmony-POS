import { describe, expect, it } from 'vitest'
import { PERMS, can, hasBackOffice, showsWelcome } from '../src/perms'

describe('permissions', () => {
  it('lists the 13 keys in the same order as the database', () => {
    expect(PERMS.map((p) => p.key)).toEqual(['orders_today', 'orders_past', 'refund_self', 'approve', 'kitchen', 'bo_menu',
      'bo_ingredients', 'bo_discounts', 'bo_giftcards', 'bo_card', 'bo_reports', 'bo_history', 'bo_staff'])
    expect(PERMS.find((p) => p.key === 'refund_self')?.label).toBe("Give refunds without a manager's PIN")
    expect(PERMS.filter((p) => p.group === 'backoffice').every((p) => p.key.startsWith('bo_'))).toBe(true)
  })
  it('checks a tick', () => {
    expect(can(['bo_menu'], 'bo_menu')).toBe(true)
    expect(can(['bo_menu'], 'bo_staff')).toBe(false)
    expect(can(null, 'bo_menu')).toBe(false)
  })
  it('knows who sees the back office and the welcome screen', () => {
    expect(hasBackOffice(['orders_today'])).toBe(false)
    expect(hasBackOffice(['bo_history'])).toBe(true)
    expect(showsWelcome(['kitchen'])).toBe(true)
    expect(showsWelcome(['orders_today', 'approve'])).toBe(false)
    expect(showsWelcome(undefined)).toBe(false)
  })
})
