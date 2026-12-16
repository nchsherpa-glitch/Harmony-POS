import { describe, expect, it } from 'vitest'
import { PERMS, can, hasBackOffice, showsWelcome, approvers, opensKitchen } from '../src/perms'

describe('permissions', () => {
  it('lists the 14 keys in the same order as the database', () => {
    expect(PERMS.map((p) => p.key)).toEqual(['orders_today', 'orders_past', 'refund_self', 'approve', 'kitchen', 'bo_menu',
      'bo_ingredients', 'bo_discounts', 'bo_giftcards', 'bo_card', 'bo_reports', 'bo_history', 'bo_staff', 'online'])
    expect(PERMS.find((p) => p.key === 'online')).toEqual({ key: 'online', label: 'Turn online orders on, off or delay them (kitchen screen)', group: 'till' })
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
    expect(showsWelcome(['online'])).toBe(true)
  })
  it('opens the kitchen screen with the Kitchen or the Online orders tick', () => {
    expect(can(['online'], 'online')).toBe(true)
    expect(opensKitchen(['online'])).toBe(true)
    expect(opensKitchen(['kitchen'])).toBe(true)
    expect(opensKitchen(['orders_today', 'bo_menu'])).toBe(false)
    expect(opensKitchen(null)).toBe(false)
  })
})

describe('approvers', () => {
  it('lists active staff whose role has the Approve tick, or is the Owner role', () => {
    const roles = [
      { id: 'ro', name: 'Owner', kind: 'owner' as const, perms: [], sort: 0 },
      { id: 'rm', name: 'Manager', kind: 'custom' as const, perms: ['approve'], sort: 1 },
      { id: 'rc', name: 'Cashier', kind: 'custom' as const, perms: ['orders_today'], sort: 2 },
    ]
    const s = (id: string, role_id: string, active = true) => ({ id, store_id: 's', display_name: id, role: 'cashier', role_id, active })
    expect(approvers([s('a', 'ro'), s('b', 'rm'), s('c', 'rc'), s('d', 'rm', false)], roles).map((x) => x.id)).toEqual(['a', 'b'])
  })
})
