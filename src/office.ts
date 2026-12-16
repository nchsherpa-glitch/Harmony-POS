// The back office side menu: which groups and pages a person sees.
import { can, type PermKey } from './perms'

export type OfficeTab = 'reports' | 'history' | 'menu' | 'ingredients' | 'discounts' | 'giftcards' | 'staff' | 'roles' | 'card' | 'settings'
export interface NavItem { tab: OfficeTab; label: string; enabled: boolean }
export interface NavGroup { title: string; items: NavItem[] }

/** 'owner' = owner only; otherwise the tick that opens the page. */
const GROUPS: { title: string; items: { tab: OfficeTab; label: string; need: PermKey | 'owner' }[] }[] = [
  { title: 'Sales', items: [
    { tab: 'reports', label: 'Reports', need: 'bo_reports' },
    { tab: 'history', label: 'Order history', need: 'bo_history' }] },
  { title: 'Menu', items: [
    { tab: 'menu', label: 'Menu items', need: 'bo_menu' },
    { tab: 'ingredients', label: 'Ingredients', need: 'bo_ingredients' },
    { tab: 'discounts', label: 'Discounts', need: 'bo_discounts' },
    { tab: 'giftcards', label: 'Gift cards', need: 'bo_giftcards' }] },
  { title: 'Team', items: [
    { tab: 'staff', label: 'Staff', need: 'bo_staff' },
    { tab: 'roles', label: 'Roles', need: 'owner' }] },
  { title: 'Shop', items: [
    { tab: 'card', label: 'Card reader', need: 'bo_card' },
    { tab: 'settings', label: 'Settings', need: 'owner' }] },
]

/** perms null = first-time setup (no staff yet): everything shows, but only Staff and Roles open. */
export function officeNav(perms: readonly string[] | null, isOwner: boolean): NavGroup[] {
  return GROUPS.map((g) => ({
    title: g.title,
    items: g.items
      .filter((i) => i.need === 'owner' ? isOwner : perms === null || can(perms, i.need))
      .map((i) => ({ tab: i.tab, label: i.label, enabled: perms !== null || i.tab === 'staff' || i.tab === 'roles' })),
  })).filter((g) => g.items.length > 0)
}
