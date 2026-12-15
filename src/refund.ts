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
}

/** The top-level lines of a sale, with how many of each can still be refunded. */
export function refundableLines(lines: SaleLine[], refunds: Pick<RefundInfo, 'lines'>[]): RefundableLine[] {
  const children = (no: number) => lines.filter((l) => l.parent_line_no === no)
  const below = (no: number): SaleLine[] => children(no).flatMap((c) => [c, ...below(c.line_no)])
  return lines.filter((l) => l.parent_line_no === null).map((l) => {
    const sub = below(l.line_no)
    const done = refunds.flatMap((r) => r.lines).filter((x) => x.line_no === l.line_no).reduce((a, x) => a + x.qty, 0)
    return {
      line_no: l.line_no,
      title: l.name,
      details: sub.map((c) => (c.line_type === 'choice' ? `${c.slot_name}: ${c.name}` : `+ ${c.name}`)),
      unit_ore: l.unit_price_ore + sub.reduce((a, c) => a + c.unit_price_ore, 0),
      sold: l.qty,
      left: Math.max(0, l.qty - done),
    }
  })
}

export function refundTotal(items: RefundableLine[], pick: Map<number, number>): number {
  return items.reduce((a, i) => a + i.unit_ore * Math.min(pick.get(i.line_no) ?? 0, i.left), 0)
}

/** Today's business day (YYYY-MM-DD) in Copenhagen; before 04:00 still counts as the day before. */
export function businessDay(nowMs: number, closeHour = 4): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Copenhagen', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(new Date(nowMs - closeHour * 3600000))
}
