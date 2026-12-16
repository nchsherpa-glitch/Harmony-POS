import { describe, expect, it } from 'vitest'
import { officeNav } from '../src/office'

const ALL = ['bo_menu', 'bo_ingredients', 'bo_discounts', 'bo_giftcards', 'bo_card', 'bo_reports', 'bo_history', 'bo_staff']
const tabs = (g: ReturnType<typeof officeNav>) => g.flatMap((x) => x.items.map((i) => i.tab))

describe('back office menu', () => {
  it('shows the owner four groups in order', () => {
    const nav = officeNav(ALL, true)
    expect(nav.map((g) => g.title)).toEqual(['Sales', 'Menu', 'Team', 'Shop'])
    expect(tabs(nav)).toEqual(['reports', 'history', 'menu', 'ingredients', 'discounts', 'giftcards', 'staff', 'roles', 'card', 'settings'])
    const labels = nav.flatMap((g) => g.items.map((i) => i.label))
    expect(labels).toContain('Order history')
    expect(labels).toContain('Menu items')
    expect(nav.every((g) => g.items.every((i) => i.enabled))).toBe(true)
  })
  it('drops groups with nothing in them', () => {
    expect(officeNav(['bo_history'], false)).toEqual([
      { title: 'Sales', items: [{ tab: 'history', label: 'Order history', enabled: true }] }])
  })
  it('keeps Roles and Settings for the owner', () => {
    const nav = officeNav(ALL, false)
    expect(tabs(nav)).not.toContain('roles')
    expect(tabs(nav)).not.toContain('settings')
    expect(nav.find((g) => g.title === 'Team')!.items.map((i) => i.tab)).toEqual(['staff'])
    expect(nav.find((g) => g.title === 'Shop')!.items.map((i) => i.tab)).toEqual(['card'])
  })
  it('lets first-time setup open only Staff and Roles', () => {
    const nav = officeNav(null, true)
    expect(tabs(nav)).toHaveLength(10)
    const on = nav.flatMap((g) => g.items.filter((i) => i.enabled).map((i) => i.tab))
    expect(on).toEqual(['staff', 'roles'])
  })
})
