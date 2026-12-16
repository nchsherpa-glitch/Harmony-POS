// Order history helpers: the spreadsheet download and the default date range.
import type { HistoryFilters, HistoryRow } from './api'

const time = (iso: string | null) =>
  iso ? new Intl.DateTimeFormat('da-DK', { hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Copenhagen' }).format(new Date(iso)).replace('.', ':') : ''

/** 680000 → "6800,00"; −1920 → "-19,20" (no "kr.", no thousands dots, so spreadsheets read it as a number). */
function amount(ore: number): string {
  const sign = ore < 0 ? '-' : ''
  const a = Math.abs(ore)
  return `${sign}${Math.floor(a / 100)},${String(a % 100).padStart(2, '0')}`
}

/** A field that holds ; " or a line break is quoted, with " doubled; line breaks become spaces. */
function field(text: string): string {
  const t = text.replace(/[\r\n]+/g, ' ')
  return /[;"]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t
}

/** The history list as a CSV file for Numbers or Excel (Danish style: ; between fields, decimal comma). */
export function historyCsv(rows: HistoryRow[]): string {
  const head = 'Day;Time;Order;Kind;Staff;Items;Total;Sales excl. moms;Food cost;Profit;Items without cost'
  const body = rows.map((r) => [
    r.business_day, time(r.finished_at), String(r.order_no),
    r.kind === 'refund' ? `Refund of #${r.original_order_no ?? '?'}` : 'Sale',
    field(r.channel === 'online' ? `Online: ${r.customer_name ?? ''}` : r.staff_name ?? ''), field(r.summary ?? ''),
    amount(r.total_ore), amount(r.net_ex_vat_ore), amount(r.cost_ore), amount(r.profit_ore), String(r.missing),
  ].join(';'))
  return '﻿' + [head, ...body].join('\r\n')
}

/** The n business days ending on `today` (YYYY-MM-DD), today included. */
export function lastDays(today: string, n: number): { from: string; to: string } {
  const d = new Date(today + 'T00:00:00Z')
  d.setUTCDate(d.getUTCDate() - (n - 1))
  return { from: d.toISOString().slice(0, 10), to: today }
}

/** The history screen's Where choice as a filter: online orders by channel, eat in / takeaway by where they eat. */
export function whereFilter(v: string): Pick<HistoryFilters, 'dine' | 'channel'> {
  if (v === 'online') return { channel: 'online' }
  if (v === 'eat_in' || v === 'takeaway') return { dine: v }
  return {}
}
