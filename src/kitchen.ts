// Pure helpers for the kitchen screen (no screen code, easy to test).
import { recipeList } from './recipe'
import type { KitchenLine, KitchenStatus, KitchenTicket, OnlineStatus } from './api'

/** "just now", "1 min", "12 min", "1 h 05 min" since the order was paid. */
export function waitLabel(paidIso: string, nowMs: number): string {
  const mins = Math.max(0, Math.floor((nowMs - Date.parse(paidIso)) / 60000))
  if (mins < 1) return 'just now'
  if (mins < 60) return `${mins} min`
  return `${Math.floor(mins / 60)} h ${String(mins % 60).padStart(2, '0')} min`
}

/** How the kitchen should read one line: what kind of row it is and its text. */
export interface KitchenRow { depth: number; kind: KitchenLine['line_type'] | 'ingredients'; text: string }

/** Flattens an order's lines into indented rows: items, then what goes in them, their extras and meal choices underneath.
 *  ingredients: menu item id → what goes in it (Back office → Menu). */
export function kitchenRows(lines: KitchenLine[], ingredients: Record<string, string> = {}): KitchenRow[] {
  const rows: KitchenRow[] = []
  const walk = (parent: number | null, depth: number) => {
    for (const l of lines.filter((x) => x.parent_line_no === parent)) {
      const text = l.line_type === 'choice' ? `${l.slot_name ?? ''}: ${l.name}`
        : l.line_type === 'extra' ? `+ ${l.name}`
        : l.line_type === 'remove' ? `NO ${l.name}`
        : `${l.qty} × ${l.name}`
      rows.push({ depth, kind: l.line_type, text })
      const what = l.line_type === 'item' || l.line_type === 'choice' ? recipeList(ingredients[l.item_id ?? '']).join(', ') : ''
      if (what) rows.push({ depth: depth + 1, kind: 'ingredients', text: what })
      walk(l.line_no, depth + 1)
    }
  }
  walk(null, 0)
  return rows
}

/** Ticket ids that were not on the screen before (to flash and beep). The first load never counts as new. */
export function newArrivals(before: Set<string> | null, now: string[]): string[] {
  if (!before) return []
  return now.filter((id) => !before.has(id))
}

export interface TallyItem { name: string; toMake: number; sold: number }
export interface TallyGroup extends TallyItem { items: TallyItem[] }

/** The kitchen's right-hand panel: per menu group (e.g. Burgers), how many are waiting to be made (on tickets not yet
 *  Ready) and how many were sold today. Items chosen inside a meal count as that item; meals themselves and extras don't. */
export function kitchenTally(
  menu: { categories: { id: string; name: string; sort: number }[]; items: { id: string; category_id: string; name: string; sort: number }[] },
  tickets: { status: KitchenStatus; lines: KitchenLine[] }[],
  sold: { item_id: string; qty: number }[],
): TallyGroup[] {
  const waiting = new Map<string, number>()
  for (const t of tickets) {
    if (t.status !== 'new') continue
    for (const l of t.lines) {
      if ((l.line_type === 'item' || l.line_type === 'choice') && l.item_id) waiting.set(l.item_id, (waiting.get(l.item_id) ?? 0) + l.qty)
    }
  }
  const soldBy = new Map(sold.map((s) => [s.item_id, s.qty]))
  const bySort = <T extends { sort: number; name: string }>(a: T, b: T) => a.sort - b.sort || a.name.localeCompare(b.name)
  return [...menu.categories].sort(bySort).map((c) => {
    const items = menu.items.filter((i) => i.category_id === c.id).sort(bySort)
      .map((i) => ({ name: i.name, toMake: waiting.get(i.id) ?? 0, sold: soldBy.get(i.id) ?? 0 }))
      .filter((i) => i.toMake > 0 || i.sold > 0)
    return { name: c.name, toMake: items.reduce((a, i) => a + i.toMake, 0), sold: items.reduce((a, i) => a + i.sold, 0), items }
  }).filter((g) => g.items.length > 0)
}

/** An order in New is late once the shop's prep target (minutes since it was paid) is reached. */
export function isLate(paidIso: string, nowMs: number, targetMin: number): boolean {
  return nowMs - Date.parse(paidIso) >= targetMin * 60000
}

/** "840 g", "1.35 kg", "2.5 l", "42 pcs": amounts used, in units a cook reads at a glance. */
export function amountLabel(qty: number, unit: 'g' | 'ml' | 'pcs'): string {
  const tenth = Math.round(qty * 10) / 10
  if (unit === 'pcs') return `${tenth} pcs`
  if (tenth < 1000) return `${tenth} ${unit}`
  return `${Math.round(tenth / 10) / 100} ${unit === 'g' ? 'kg' : 'l'}`
}

/** "18:45" in the till's own time. */
export function clockLabel(ms: number): string {
  const d = new Date(ms)
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
}

/** The online status in words, for the bar at the top of the kitchen screen. */
export function onlineLine(s: OnlineStatus, nowMs: number): string {
  if (s.state === 'delayed') {
    return `Delayed +${s.delay_min} min` + (s.earliest_pickup ? ` (orders ready from ${clockLabel(Date.parse(s.earliest_pickup))})` : '')
  }
  if (s.state === 'paused' && s.reopens_at) {
    const at = Date.parse(s.reopens_at)
    return `Paused – opens ${clockLabel(at)} (${Math.max(1, Math.ceil((at - nowMs) / 60000))} min left)`
  }
  if (s.state === 'closed') return 'Closed today'
  return 'Open'
}

type Due = Pick<KitchenTicket, 'channel' | 'paid_at' | 'pickup_at'>
/** When an order must be ready: the pickup time of an online order, paid time + prep target for a till order. */
export function dueMs(t: Due, targetMin: number): number {
  if (t.channel === 'online' && t.pickup_at) return Date.parse(t.pickup_at)
  return Date.parse(t.paid_at) + targetMin * 60000
}

/** Late: an online order past its pickup time; a till order once the prep target is reached. */
export function isTicketLate(t: Due, nowMs: number, targetMin: number): boolean {
  if (t.channel === 'online' && t.pickup_at) return nowMs > Date.parse(t.pickup_at)
  return isLate(t.paid_at, nowMs, targetMin)
}

/** An online order whose pickup is still more than the prep target away: shown dimmed, "starts 18:50". */
export function startsSoon(t: Due, nowMs: number, targetMin: number): boolean {
  return t.channel === 'online' && !!t.pickup_at && Date.parse(t.pickup_at) - nowMs > targetMin * 60000
}
