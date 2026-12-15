// Gift card rules for the screen. The database decides what a code is worth; these only read and show.

export const GIFT_MAX = 5

/** Same rule as private.gift_code_norm: no spaces or dashes, capitals, and a full HGC code loses its HGC. */
export function normalizeGiftCode(text: string): string {
  const n = (text ?? '').replace(/[\s-]/g, '').toUpperCase()
  return n.length === 11 && n.startsWith('HGC') ? n.slice(3) : n
}

/** Three years on (as the database does it: 29 February becomes 28 February), as YYYY-MM-DD. */
export function defaultValidUntil(today: Date): string {
  const y = today.getFullYear() + 3, m = today.getMonth()
  const last = new Date(y, m + 1, 0).getDate()
  const d = Math.min(today.getDate(), last)
  return `${y}-${String(m + 1).padStart(2, '0')}-${String(d).padStart(2, '0')}`
}

export function giftCardLabel(last4: string): string {
  return 'Gift card ••••' + last4
}

/** YYYY-MM-DD → DD.MM.YYYY */
export function danishDate(iso: string): string {
  const [y, m, d] = iso.slice(0, 10).split('-')
  return `${d}.${m}.${y}`
}
