// What a role may do. Same keys and order as private.perm_keys() in the database.
import type { Role } from './api'
export type PermKey = 'orders_today' | 'orders_past' | 'refund_self' | 'approve' | 'kitchen' | 'bo_menu' | 'bo_ingredients'
  | 'bo_discounts' | 'bo_giftcards' | 'bo_card' | 'bo_reports' | 'bo_history' | 'bo_staff' | 'online'

export const PERMS: { key: PermKey; label: string; group: 'till' | 'backoffice' }[] = [
  { key: 'orders_today', label: "See today's orders (and reprint receipts)", group: 'till' },
  { key: 'orders_past', label: "See earlier days' orders on the till", group: 'till' },
  { key: 'refund_self', label: "Give refunds without a manager's PIN", group: 'till' },
  { key: 'approve', label: 'Approve refunds and the close of day with their PIN', group: 'till' },
  { key: 'kitchen', label: 'Use the kitchen screen', group: 'till' },
  { key: 'bo_menu', label: 'Menu (items, extras, colours, sold out)', group: 'backoffice' },
  { key: 'bo_ingredients', label: 'Ingredients', group: 'backoffice' },
  { key: 'bo_discounts', label: 'Discounts and vouchers', group: 'backoffice' },
  { key: 'bo_giftcards', label: 'Gift cards', group: 'backoffice' },
  { key: 'bo_card', label: 'Card reader', group: 'backoffice' },
  { key: 'bo_reports', label: 'Reports and food cost', group: 'backoffice' },
  { key: 'bo_history', label: 'Order history', group: 'backoffice' },
  { key: 'bo_staff', label: 'Staff (add and edit people, give them a role)', group: 'backoffice' },
  { key: 'online', label: 'Turn online orders on, off or delay them (kitchen screen)', group: 'till' },
]

type Perms = readonly string[] | null | undefined

export function can(perms: Perms, key: PermKey): boolean {
  return !!perms?.includes(key)
}

/** Any back office tab ticked. */
export function hasBackOffice(perms: Perms): boolean {
  return !!perms?.some((p) => p.startsWith('bo_'))
}

/** The kitchen screen: for the Kitchen tick, and for the Online orders tick (its control bar lives there). */
export function opensKitchen(perms: Perms): boolean {
  return can(perms, 'kitchen') || can(perms, 'online')
}

/** After the PIN: the welcome screen (kitchen / back office) instead of going straight to selling. */
export function showsWelcome(perms: Perms): boolean {
  return opensKitchen(perms) || hasBackOffice(perms)
}

/** Staff who may approve a refund or the close of day with their code: their role has the Approve tick, or is the Owner role. */
export function approvers<S extends { active: boolean; role_id: string }>(staff: S[], roles: readonly Role[]): S[] {
  const ok = new Set(roles.filter((r) => r.kind === 'owner' || r.perms.includes('approve')).map((r) => r.id))
  return staff.filter((s) => s.active && ok.has(s.role_id))
}
