// Pure helpers for the kitchen screen (no screen code, easy to test).
import type { KitchenLine } from './api'

/** "just now", "1 min", "12 min", "1 h 05 min" since the order was paid. */
export function waitLabel(paidIso: string, nowMs: number): string {
  const mins = Math.max(0, Math.floor((nowMs - Date.parse(paidIso)) / 60000))
  if (mins < 1) return 'just now'
  if (mins < 60) return `${mins} min`
  return `${Math.floor(mins / 60)} h ${String(mins % 60).padStart(2, '0')} min`
}

/** How the kitchen should read one line: what kind of row it is and its text. */
export interface KitchenRow { depth: number; kind: KitchenLine['line_type']; text: string }

/** Flattens an order's lines into indented rows: items, then their extras and meal choices underneath. */
export function kitchenRows(lines: KitchenLine[]): KitchenRow[] {
  const rows: KitchenRow[] = []
  const walk = (parent: number | null, depth: number) => {
    for (const l of lines.filter((x) => x.parent_line_no === parent)) {
      const text = l.line_type === 'choice' ? `${l.slot_name ?? ''}: ${l.name}`
        : l.line_type === 'extra' ? `+ ${l.name}`
        : `${l.qty} × ${l.name}`
      rows.push({ depth, kind: l.line_type, text })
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
