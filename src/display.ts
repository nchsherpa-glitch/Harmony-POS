// What the customer screen may show. The till hands its state in; only the fields below come out, built one by one,
// so no staff name, code or full gift card code can ever reach the customer's window.
import type { Menu } from './api'
import { describeLine, lineUnitOre, type BasketLine } from './basket'
import { giftCardLabel } from './giftcard'

export interface PayState { method: 'cash' | 'card' | 'giftcard'; to_pay_ore: number; gifts: { last4: string; amount_ore: number }[]; given_ore: number | null }
export interface TillState {
  shop: string; footer: string | null; basket: BasketLine[]; menu: Menu
  /** Same order as priced.amounts. */
  discounts: { name: string; lineKey?: string }[]
  priced: { amounts: number[]; total_ore: number; vat_ore: number }
  pay: PayState | null
}
export interface DisplayDiscount { name: string; amount_ore: number }
export interface DisplayLine { qty: number; title: string; details: string[]; amount_ore: number; discounts: DisplayDiscount[] }
export type DisplayView =
  | { state: 'welcome'; shop: string; footer: string }
  | { state: 'order'; shop: string; lines: DisplayLine[]; discounts: DisplayDiscount[]; total_ore: number; vat_ore: number }
  | { state: 'paying'; shop: string; method: PayState['method']; total_ore: number; gifts: DisplayDiscount[];
      to_pay_ore: number; given_ore: number | null; change_ore: number | null }
  | { state: 'thanks'; shop: string; order_no: number; change_ore: number | null }

export function welcomeView(shop: string, footer: string | null): DisplayView {
  return { state: 'welcome', shop: String(shop), footer: footer ? String(footer) : '' }
}

export function thanksView(shop: string, order_no: number, change_ore: number | null): DisplayView {
  return { state: 'thanks', shop: String(shop), order_no: Number(order_no), change_ore: change_ore === null ? null : Number(change_ore) }
}

export function buildView(s: TillState): DisplayView {
  const shop = String(s.shop)
  if (s.pay) {
    const p = s.pay
    const given = p.given_ore === null ? null : Number(p.given_ore)
    return {
      state: 'paying', shop, method: p.method, total_ore: Number(s.priced.total_ore),
      gifts: p.gifts.map((g) => ({ name: giftCardLabel(String(g.last4)), amount_ore: Number(g.amount_ore) })),
      to_pay_ore: Number(p.to_pay_ore), given_ore: given,
      change_ore: given !== null && given >= p.to_pay_ore ? given - p.to_pay_ore : null,
    }
  }
  if (!s.basket.length) return welcomeView(shop, s.footer)
  const disc = (i: number) => ({ name: String(s.discounts[i].name), amount_ore: Number(s.priced.amounts[i] ?? 0) })
  return {
    state: 'order', shop,
    lines: s.basket.map((l) => {
      const d = describeLine(l, s.menu)
      return {
        qty: l.qty, title: d.title, details: [...d.details], amount_ore: lineUnitOre(l, s.menu) * l.qty,
        discounts: s.discounts.flatMap((x, i) => (x.lineKey === l.key ? [disc(i)] : [])),
      }
    }),
    discounts: s.discounts.flatMap((x, i) => (x.lineKey ? [] : [disc(i)])),
    total_ore: Number(s.priced.total_ore), vat_ore: Number(s.priced.vat_ore),
  }
}
