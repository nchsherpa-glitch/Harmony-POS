// The basket on the till. Prices here are only for showing; the server re-prices every order from the menu.
import type { Menu } from './api'
import { applyDiscounts, type DiscountReq } from './discount'
import { danishDate } from './giftcard'

/** remove: ingredients the guest wants left out (spelled as in the recipe). */
export interface BasketChoice { slot_id: string; item_id: string; extras: string[]; remove: string[] }
export interface BasketLine {
  key: string; item_id: string; qty: number; extras: string[]; remove: string[]; choices: BasketChoice[]
  /** A gift card being sold (item_id is then ''): worth its value, no moms, no discounts. */
  giftcard?: { value_ore: number; valid_until: string }
}

export const isGiftLine = (l: BasketLine) => !!l.giftcard

const item = (menu: Menu, id: string) => menu.items.find((i) => i.id === id)
const extra = (menu: Menu, id: string) => menu.extras.find((e) => e.id === id)
const extrasOre = (menu: Menu, ids: string[]) => ids.reduce((sum, id) => sum + (extra(menu, id)?.price_ore ?? 0), 0)

export function lineUnitOre(line: BasketLine, menu: Menu): number {
  if (line.giftcard) return line.giftcard.value_ore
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

/**
 * Same as create_sale: discounts and moms are on the food only. A gift card counts as 0 for the discounts (so it never
 * takes a share of an order discount) and is added to the total at full value. Throws 'nothing left to discount'.
 */
export function pricedBasket(lines: BasketLine[], menu: Menu, reqs: DiscountReq[], rate: number) {
  const calc = applyDiscounts(lines.map((l) => (isGiftLine(l) ? 0 : lineUnitOre(l, menu) * l.qty)), reqs)
  const gift_ore = lines.filter(isGiftLine).reduce((sum, l) => sum + lineUnitOre(l, menu) * l.qty, 0)
  return { amounts: calc.amounts, perLine: calc.perLine, food_ore: calc.total, gift_ore, total_ore: calc.total + gift_ore,
    vat_ore: vatFromGross(calc.total, rate) }
}

export function describeLine(line: BasketLine, menu: Menu): { title: string; details: string[] } {
  if (line.giftcard) return { title: 'Gift card', details: [`Valid until ${danishDate(line.giftcard.valid_until)}`] }
  const names = (ids: string[]) => ids.map((id) => extra(menu, id)?.name ?? '?')
  const details = line.choices.length
    ? line.choices.map((c) => {
        const slot = menu.slots.find((s) => s.id === c.slot_id)?.name ?? ''
        const ex = names(c.extras)
        const rm = c.remove.map((r) => ` · No ${r}`).join('')
        return `${slot}: ${item(menu, c.item_id)?.name ?? '?'}${ex.length ? ' + ' + ex.join(' + ') : ''}${rm}`
      })
    : [...names(line.extras).map((n) => `+ ${n}`), ...line.remove.map((r) => `No ${r}`)]
  return { title: item(menu, line.item_id)?.name ?? '?', details }
}

export function toSalePayload(lines: BasketLine[]) {
  return lines.map((l) => l.giftcard ? { giftcard: { ...l.giftcard } } : ({
    item_id: l.item_id, qty: l.qty, extras: [...l.extras], remove: [...l.remove],
    choices: l.choices.map((c) => ({ slot_id: c.slot_id, item_id: c.item_id, extras: [...c.extras], remove: [...c.remove] })),
  }))
}
