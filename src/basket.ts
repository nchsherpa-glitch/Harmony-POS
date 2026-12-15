// The basket on the till. Prices here are only for showing; the server re-prices every order from the menu.
import type { Menu } from './api'

export interface BasketChoice { slot_id: string; item_id: string; extras: string[] }
export interface BasketLine { key: string; item_id: string; qty: number; extras: string[]; choices: BasketChoice[] }

const item = (menu: Menu, id: string) => menu.items.find((i) => i.id === id)
const extra = (menu: Menu, id: string) => menu.extras.find((e) => e.id === id)
const extrasOre = (menu: Menu, ids: string[]) => ids.reduce((sum, id) => sum + (extra(menu, id)?.price_ore ?? 0), 0)

export function lineUnitOre(line: BasketLine, menu: Menu): number {
  let ore = (item(menu, line.item_id)?.price_ore ?? 0) + extrasOre(menu, line.extras)
  for (const c of line.choices) {
    ore += menu.options.find((o) => o.slot_id === c.slot_id && o.item_id === c.item_id)?.price_ore ?? 0
    ore += extrasOre(menu, c.extras)
  }
  return ore
}

export function vatFromGross(totalOre: number, rate: number): number {
  return Math.round((totalOre * rate) / (100 + rate))
}

export function basketTotals(lines: BasketLine[], menu: Menu, rate: number) {
  const total_ore = lines.reduce((sum, l) => sum + lineUnitOre(l, menu) * l.qty, 0)
  return { total_ore, vat_ore: vatFromGross(total_ore, rate) }
}

export function describeLine(line: BasketLine, menu: Menu): { title: string; details: string[] } {
  const names = (ids: string[]) => ids.map((id) => extra(menu, id)?.name ?? '?')
  const details = line.choices.length
    ? line.choices.map((c) => {
        const slot = menu.slots.find((s) => s.id === c.slot_id)?.name ?? ''
        const ex = names(c.extras)
        return `${slot}: ${item(menu, c.item_id)?.name ?? '?'}${ex.length ? ' + ' + ex.join(' + ') : ''}`
      })
    : names(line.extras).map((n) => `+ ${n}`)
  return { title: item(menu, line.item_id)?.name ?? '?', details }
}

export function toSalePayload(lines: BasketLine[]) {
  return lines.map((l) => ({
    item_id: l.item_id, qty: l.qty, extras: [...l.extras],
    choices: l.choices.map((c) => ({ slot_id: c.slot_id, item_id: c.item_id, extras: [...c.extras] })),
  }))
}
