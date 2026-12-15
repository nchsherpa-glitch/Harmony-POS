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
      details: sub.map((c) => (c.line_type === 'choice' ? `${c.slot_name}: ${c.name}` : `+ ${c.name}`)),
      unit_ore: l.unit_price_ore + sub.reduce((a, c) => a + c.unit_price_ore, 0),
      sold: l.qty,
      left: Math.max(0, l.qty - done),
      discount_ore: l.discount_ore ?? 0,
      done,
      discount_done: earlier.reduce((a, x) => a + (x.discount_ore ?? 0), 0),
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

/** Today's business day (YYYY-MM-DD) in Copenhagen; before 04:00 still counts as the day before. */
export function businessDay(nowMs: number, closeHour = 4): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Copenhagen', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(new Date(nowMs - closeHour * 3600000))
}
