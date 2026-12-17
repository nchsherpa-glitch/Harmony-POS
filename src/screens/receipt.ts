import QRCode from 'qrcode'
import type { Api, Membership, SaleLine, SaleRecord, StoreSettings } from '../api'
import { danishDate, giftCardLabel } from '../giftcard'
import { formatKr } from '../money'
import { esc, mount, showMessage } from '../ui'
import { skeleton } from '../fx'
import { shopLines } from '../zreport'

const when = (iso: string) =>
  new Intl.DateTimeFormat('da-DK', { dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(iso))

/** A gift card sold in this order, ready to print: its code and QR (as SVG) only right after payment. */
export interface PrintedCard { card_id: string; code: string; value_ore: number; valid_until: string; svg: string }

/** `refundOf`: for a refund, the original order's number (and day) it belongs to. */
export function receiptHtml(sale: SaleRecord, storeName: string, staffName: string, settings: StoreSettings,
                            refundOf?: { order_no: number; business_day: string }, printed: PrintedCard[] = []): string {
  const isRefund = sale.kind === 'refund'
  const children = (no: number) => sale.lines.filter((l) => l.parent_line_no === no)
  const discounts = sale.discounts ?? []
  const minus = (label: string, ore: number) => `<div class="r-line r-disc"><span>${esc(label)}</span><span>−${formatKr(ore)}</span></div>`
  // Under an item: its own discounts on a sale; on a refund, the share of the discount that is not paid back.
  const lineDiscounts = (l: SaleLine) => isRefund
    ? (l.discount_ore ? minus('Discount given', l.discount_ore) : '')
    : discounts.filter((d) => d.line_no === l.line_no).map((d) => minus(`Discount: ${d.name}`, d.amount_ore)).join('')
  const orderDiscounts = isRefund ? [] : discounts.filter((d) => d.line_no === null)
  const subtotal = sale.lines.reduce((a, l) => a + l.line_total_ore, 0)
  const lineHtml = (l: SaleLine, depth: number): string => {
    const label = l.line_type === 'choice' ? `${l.slot_name}: ${l.name}` : l.line_type === 'extra' ? `+ ${l.name}`
      : l.line_type === 'remove' ? `No ${l.name}` : `${l.qty} × ${l.name}`
    const price = depth === 0 || l.line_total_ore ? formatKr(l.line_total_ore) : ''
    return `<div class="r-line d${depth}"><span>${esc(label)}</span><span>${price}</span></div>` +
      children(l.line_no).map((c) => lineHtml(c, depth + 1)).join('') + (depth === 0 ? lineDiscounts(l) : '')
  }
  const cash = sale.payments.find((p) => p.method === 'cash')
  const tops = sale.lines.filter((l) => l.parent_line_no === null)
  const food = tops.filter((l) => l.line_type !== 'giftcard'), gifts = tops.filter((l) => l.line_type === 'giftcard')
  // One printed card per gift card sold: with its code and QR when it may still be shown, else only its last 4 letters.
  const cardsHtml = isRefund ? '' : (sale.sold_cards ?? []).map((c) => {
    const p = printed.find((x) => x.card_id === c.id)
    return p ? `<div class="gc-print">
        <div class="r-center"><b>GIFT CARD · GAVEKORT</b></div>
        <div class="gc-qr">${p.svg}</div>
        <div class="r-center gc-code">${esc(p.code)}</div>
        <div class="r-line"><span>Value</span><span>${formatKr(p.value_ore)}</span></div>
        <div class="r-line"><span>Valid until ${esc(danishDate(p.valid_until))}</span><span></span></div>
      </div>`
      : `<div class="gc-print"><div class="r-line"><span>${esc(giftCardLabel(c.code_last4))}</span><span>${formatKr(c.value_ore)}</span></div>
        <div class="r-line r-small"><span>Valid until ${esc(danishDate(c.valid_until))}</span><span></span></div></div>`
  }).join('')
  const giftPays = sale.payments.filter((p) => p.method === 'giftcard').map((p) => {
    const name = p.last4 ? giftCardLabel(p.last4) : 'Gift card'
    return isRefund
      ? `<div class="r-line"><span>Back to ${esc(name.replace('Gift card', 'gift card'))}</span><span>${formatKr(p.amount_ore)}</span></div>`
      : `<div class="r-line"><span>${esc(name)}</span><span>−${formatKr(p.amount_ore)}${p.balance_ore !== undefined ? ` · left ${formatKr(p.balance_ore)}` : ''}</span></div>`
  }).join('')
  return `
    <div class="receipt" id="receipt">
      <div class="r-center"><b class="r-store">${esc(storeName)}</b></div>
      ${shopLines(settings).map((l) => `<div class="r-center">${esc(l)}</div>`).join('')}
      ${settings.receipt_header ? `<div class="r-center r-pre">${esc(settings.receipt_header)}</div>` : ''}
      ${isRefund ? `<div class="r-center r-refund">REFUND · KREDITNOTA</div>` : ''}
      <div class="r-order">#${sale.order_no}</div>
      ${isRefund && refundOf ? `<div class="r-center">for order #${refundOf.order_no} of ${esc(refundOf.business_day)}</div>` : ''}
      <div class="r-center">${sale.dine === 'eat_in' ? 'Eat in' : 'Takeaway'}</div>
      <div class="r-meta"><span>${esc(when(sale.finished_at ?? sale.created_at))}</span><span>${sale.channel === 'online'
        ? `Online order for ${esc(sale.customer_name ?? '')}` : `Served by ${esc(staffName)}`}</span></div>
      ${sale.channel === 'online' && sale.pickup_at ? `<div class="r-center">Pickup ${esc(when(sale.pickup_at))}</div>` : ''}
      <hr />
      ${food.map((l) => lineHtml(l, 0)).join('')}
      ${gifts.length ? `<div class="r-sub">Gift cards (no moms)</div>${gifts.map((l) => lineHtml(l, 0)).join('')}` : ''}
      <hr />
      ${!isRefund && discounts.length ? `<div class="r-line"><span>Subtotal</span><span>${formatKr(subtotal)}</span></div>
        ${orderDiscounts.map((d) => minus(d.name, d.amount_ore)).join('')}` : ''}
      <div class="r-line r-total"><span>${isRefund ? 'Refunded' : 'Total'}</span><span>${isRefund ? '−' : ''}${formatKr(sale.total_ore)}</span></div>
      <div class="r-line"><span>Heraf moms ${String(sale.vat_rate).replace('.', ',')}%</span><span>${formatKr(sale.vat_ore)}</span></div>
      ${cash && isRefund ? `<div class="r-line"><span>Cash back</span><span>${formatKr(cash.amount_ore)}</span></div>` : ''}
      ${cash && !isRefund ? `<div class="r-line"><span>Cash given</span><span>${formatKr(cash.tendered_ore ?? cash.amount_ore)}</span></div>
                <div class="r-line"><span>Change</span><span>${formatKr(cash.change_ore ?? 0)}</span></div>` : ''}
      ${sale.payments.filter((p) => p.method === 'card').map((p) => `<div class="r-line"><span>${isRefund ? 'Back to card' : 'Card'}</span><span>${formatKr(p.amount_ore)}</span></div>
        ${p.external_ref ? `<div class="r-line r-small"><span>SumUp ref. ${esc(p.external_ref)}</span><span></span></div>` : ''}`).join('')}
      ${giftPays}
      ${sale.payments.filter((p) => p.method === 'online').map((p) => `<div class="r-line"><span>${isRefund ? 'Back online' : 'Paid online'}</span><span>${formatKr(p.amount_ore)}</span></div>`).join('')}
      ${sale.status !== 'paid' ? `<div class="r-center r-warn">${sale.status === 'cancelled' ? 'CANCELLED — NOT PAID' : 'NOT PAID'}</div>` : ''}
      <hr />
      ${settings.receipt_footer ? `<div class="r-center r-pre">${esc(settings.receipt_footer)}</div>` : ''}
      <div class="r-center r-small">Receipt ${esc(sale.business_day)}-${sale.order_no} · ${esc(sale.id.slice(0, 8))}</div>
      ${cardsHtml}
    </div>`
}

/** The codes of gift cards sold in a just-paid order, with their QR codes. Empty when they may no longer be shown. */
export async function printableCards(api: Api, token: string, saleId: string): Promise<PrintedCard[]> {
  const codes = await api.giftCardCodesForSale(token, saleId).catch(() => [])
  return Promise.all(codes.map(async (c) => ({ ...c, svg: await QRCode.toString(c.code, { type: 'svg', margin: 1, errorCorrectionLevel: 'M' }) })))
}

export async function receiptScreen(api: Api, m: Membership, saleId: string, staffName: string, settings: StoreSettings, next: () => void,
                                    token?: string) {
  mount(skeleton('lines', 8).replace('class="card ', 'class="card narrow '))
  try {
    const sale = await api.getSale(saleId, { storeId: m.store_id, token })
    const printed = token && sale.sold_cards?.length ? await printableCards(api, token, saleId) : []
    const cash = sale.payments.find((p) => p.method === 'cash')
    const root = mount(`
      <div class="receipt-page">
        <div class="paid-banner no-print">
          <div>Paid ✓ Order <b>#${sale.order_no}</b></div>
          ${cash && cash.change_ore ? `<div class="change-big">Give change: ${formatKr(cash.change_ore)}</div>` : ''}
        </div>
        ${receiptHtml(sale, m.store_name, staffName, settings, undefined, printed)}
        <div class="row no-print" style="margin-top:16px">
          <button class="secondary" id="print">Print receipt</button>
          <button class="primary" id="next" style="margin-top:0">New order</button>
        </div>
      </div>`)
    root.querySelector('#print')!.addEventListener('click', () => window.print())
    root.querySelector('#next')!.addEventListener('click', next)
    root.querySelector<HTMLButtonElement>('#next')!.focus()
  } catch (e) {
    mount('<div class="card narrow"><h1>Paid ✓</h1><p class="hint">The sale is saved, but the receipt could not be shown.</p><div class="msg error"></div><button class="primary" id="next">New order</button></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    document.getElementById('next')!.onclick = next
  }
}
