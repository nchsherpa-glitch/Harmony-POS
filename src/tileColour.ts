// Menu button colours: the fixed list the owner picks from, and which colour a till button gets.
export type ColourKey = 'cobalt' | 'navy' | 'lime' | 'red' | 'orange' | 'green' | 'purple' | 'grey'

export const COLOURS: { key: ColourKey; name: string; hex: string; text: 'white' | 'black' }[] = [
  { key: 'cobalt', name: 'Cobalt', hex: '#0047ab', text: 'white' },
  { key: 'navy', name: 'Navy', hex: '#0b1a33', text: 'white' },
  { key: 'lime', name: 'Lime', hex: '#b0ff1a', text: 'black' },
  { key: 'red', name: 'Red', hex: '#c62828', text: 'white' },
  { key: 'orange', name: 'Orange', hex: '#f57c00', text: 'black' },
  { key: 'green', name: 'Green', hex: '#2e7d32', text: 'white' },
  { key: 'purple', name: 'Purple', hex: '#6a1b9a', text: 'white' },
  { key: 'grey', name: 'Grey', hex: '#546e7a', text: 'white' },
]

export function isColourKey(v: unknown): v is ColourKey {
  return typeof v === 'string' && COLOURS.some((c) => c.key === v)
}

/** The item's own colour, else its category's, else the automatic blue shade. */
export function tileClass(itemColour: string | null | undefined, catColour: string | null | undefined, shade: number): string {
  if (isColourKey(itemColour)) return `tile-${itemColour}`
  if (isColourKey(catColour)) return `tile-${catColour}`
  return `shade-${shade}`
}
