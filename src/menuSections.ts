// The till's menu on one page: each category's items under its heading, each category in its own tile shade.
import type { MenuItem } from './api'

export const SHADES = 5

export function menuSections(items: MenuItem[], cats: { id: string; name: string; colour?: string | null }[]) {
  return cats
    .map((c) => ({ cat_id: c.id, name: c.name, colour: c.colour ?? null, items: items.filter((i) => i.category_id === c.id) }))
    .filter((s) => s.items.length > 0)
    .map((s, i) => ({ ...s, shade: i % SHADES }))
}
