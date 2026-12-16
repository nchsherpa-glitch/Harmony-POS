// Refund arithmetic for the screen. The server does the real calculation; this only shows what to expect.
import type { RefundInfo, SaleLine } from './api'

export interface RefundableLine {
  line_no: number
  title: string
  details: string[]
  /** Price of ONE of this line, including its extras and meal parts. */
  unit_ore: number
  sold: number
  left: number
  /** Discount on the whole line as sold, and how much of it earlier refunds already gave back. */
  discount_ore: number
  done: number
  discount_done: number
  /** A gift card that was sold: refundable only while unused (the database checks). */
  giftcard: boolean
}

/** The top-level lines of a sale, with how many of each can still be refunded. */
export function refundableLines(lines: SaleLine[], refunds: Pick<RefundInfo, 'lines'>[]): RefundableLine[] {
  const children = (no: number) => lines.filter((l) => l.parent_line_no === no)
  const below = (no: number): SaleLine[] => children(no).flatMap((c) => [c, ...below(c.line_no)])
  return lines.filter((l) => l.parent_line_no === null).map((l) => {
    const sub = below(l.line_no)
    const earlier = refunds.flatMap((r) => r.lines).filter((x) => x.line_no === l.line_no)
    const done = earlier.reduce((a, x) => a + x.qty, 0)
    return {
      line_no: l.line_no,
      title: l.name,
      details: sub.map((c) => (c.line_type === 'choice' ? `${c.slot_name}: ${c.name}` : c.line_type === 'remove' ? `No ${c.name}` : `+ ${c.name}`)),
      unit_ore: l.unit_price_ore + sub.reduce((a, c) => a + c.unit_price_ore, 0),
      sold: l.qty,
      left: Math.max(0, l.qty - done),
      discount_ore: l.discount_ore ?? 0,
      done,
      discount_done: earlier.reduce((a, x) => a + (x.discount_ore ?? 0), 0),
      giftcard: l.line_type === 'giftcard',
    }
  })
}

/** The line's share of its discount that goes back with q more (same rule as create_refund). */
export function refundDiscount(i: RefundableLine, q: number): number {
  if (q <= 0 || i.discount_ore === 0) return 0
  return Math.round((i.discount_ore * (i.done + q)) / i.sold) - i.discount_done
}

export function refundTotal(items: RefundableLine[], pick: Map<number, number>): number {
  return items.reduce((a, i) => {
    const q = Math.min(pick.get(i.line_no) ?? 0, i.left)
    return a + i.unit_ore * q - refundDiscount(i, q)
  }, 0)
}

export interface GiftPaid { card_id: string; last4: string; paid_ore: number; returned_ore: number }
export type GoesBack = { card_id: string; last4: string; amount_ore: number } | { method: 'cash' | 'card'; amount_ore: number }

/**
 * Where the money of a refund goes (same rule as create_refund): the food part goes back onto the gift cards that paid,
 * newest first (cards in the order they were used), each up to what it paid and has not had back; the rest by method.
 * giftOre = the part of total that is sold gift cards being refunded, which never goes onto a gift card.
 */
export function refundGoesBack(totalOre: number, giftOre: number, cards: GiftPaid[], method: 'cash' | 'card'): GoesBack[] {
  let food = totalOre - giftOre
  const out: GoesBack[] = []
  for (const c of [...cards].reverse()) {
    if (food <= 0) break
    const take = Math.min(c.paid_ore - c.returned_ore, food)
    if (take <= 0) continue
    out.push({ card_id: c.card_id, last4: c.last4, amount_ore: take })
    food -= take
  }
  const rest = totalOre - out.reduce((a, x) => a + x.amount_ore, 0)
  if (rest > 0 || out.length === 0) out.push({ method, amount_ore: rest })
  return out
}

/** Today's business day (YYYY-MM-DD) in Copenhagen; before 04:00 still counts as the day before. */
export function businessDay(nowMs: number, closeHour = 4): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Copenhagen', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(new Date(nowMs - closeHour * 3600000))
}

/** Why an order can't be refunded at the till, or null. Online orders: the money goes back through the app's payment company. */
export function refundBlocked(sale: { channel?: 'till' | 'online' }): string | null {
  return sale.channel === 'online' ? "Online orders are refunded through the app's payment company — coming with the app." : null
}
