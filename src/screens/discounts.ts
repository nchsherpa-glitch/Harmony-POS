import QRCode from 'qrcode'
import type { Api, Discount, DiscountKind, Membership, VoucherRow } from '../api'
import { discountLabel, parseDiscountValue } from '../discount'
import { krInput } from '../money'
import { busy, esc, mount, showMessage } from '../ui'

/** Today in Copenhagen + 30 days, as YYYY-MM-DD (the suggested last day for a new voucher). */
export function defaultValidUntil(nowMs: number): string {
  const today = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Copenhagen', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(new Date(nowMs))
  const [y, mo, d] = today.split('-').map(Number)
  return new Date(Date.UTC(y, mo - 1, d + 30)).toISOString().slice(0, 10)
}

export function usesLabel(uses: number, max: number | null): string {
  if (max === null) return `${uses} used · no limit`
  return uses >= max ? `Used up (${uses} of ${max})` : `${uses} of ${max} used`
}

const dkDate = (iso: string) => iso.split('-').reverse().join('.')

/** The printable voucher: shop, name, value, last day, a QR code of the code and the code in large letters. */
export async function voucherCardHtml(storeName: string, v: { name: string; kind: DiscountKind; value: number; valid_until: string },
                                      code: string): Promise<string> {
  const svg = await QRCode.toString(code, { type: 'svg', margin: 1, errorCorrectionLevel: 'M' })
  return `
    <div class="voucher-card">
      <div class="v-shop">${esc(storeName)}</div>
      <div class="v-name">${esc(v.name)}</div>
      <div class="v-value">${esc(discountLabel(v.kind, v.value))} off</div>
      <div class="v-qr">${svg}</div>
      <div class="v-code">${esc(code)}</div>
      <div class="v-until">Valid until ${esc(dkDate(v.valid_until))}</div>
    </div>`
}

/** Back office → Discounts: ready-made discounts and vouchers (managers and the owner). */
export async function discountsScreen(api: Api, m: Membership) {
  mount('<div class="card"><p class="hint">Loading discounts…</p></div>', 'office')
  let discounts: Discount[]
  let vouchers: VoucherRow[]
  try {
    ;[discounts, vouchers] = await Promise.all([api.listDiscounts(m.store_id), api.listVouchers(m.store_id)])
  } catch (e) {
    mount('<div class="card"><h1>Discounts</h1><div class="msg error"></div></div>', 'office')
    showMessage(document.querySelector('#office .msg'), (e as Error).message)
    return
  }
  const reload = () => discountsScreen(api, m)
  const onOff = (on: boolean) => `<span class="onoff ${on ? 'on' : 'off'}">${on ? 'On' : 'Off'}</span>`

  const root = mount(`
    <div class="card">
      <h1>Discounts</h1>
      <p class="hint">Cashiers can give the ready-made discounts and take vouchers. Any other discount needs a manager's code at the till.</p>
      <h2>Ready-made discounts</h2>
      <div class="list">
        ${discounts.map((d) => `<div class="list-row">
            <span><b>${esc(d.name)}</b> <span class="muted">${esc(discountLabel(d.kind, d.value))} · ${d.applies === 'order' ? 'whole order' : 'one item'}</span></span>
            <span>${onOff(d.active)} <button class="link" data-dedit="${esc(d.id)}">Edit</button></span>
          </div>`).join('') || '<p class="hint">None yet.</p>'}
      </div>
      <button class="secondary" id="d-add">Add a discount</button>
      <div id="dform"></div>
      <h2 style="margin-top:28px">Vouchers</h2>
      <div class="list">
        ${vouchers.map((v) => `<div class="list-row">
            <span><b>${esc(v.name)}</b> <span class="muted">${esc(discountLabel(v.kind, v.value))} · ${esc(usesLabel(v.uses, v.max_uses))}
              · until ${esc(dkDate(v.valid_until))} · code …${esc(v.code_last4)}</span></span>
            <span>${onOff(v.active)} <button class="link" data-vcode="${esc(v.id)}">Show code</button>
              <button class="link" data-vedit="${esc(v.id)}">Edit</button></span>
          </div>`).join('') || '<p class="hint">None yet.</p>'}
      </div>
      <button class="secondary" id="v-add">Make a voucher</button>
      <div id="vform"></div>
      <div id="vcard"></div>
      <div class="msg hidden" role="alert" id="dmsg"></div>
    </div>`, 'office')
  const msg = root.querySelector('#dmsg')

  // ----- Ready-made discount form -----
  function discountForm(d: Discount | null) {
    const box = root.querySelector('#dform')!
    box.innerHTML = `
      <form class="subform" novalidate>
        <h2>${d ? 'Edit discount' : 'New discount'}</h2>
        <label for="d-name">Name</label>
        <input id="d-name" maxlength="40" value="${esc(d?.name ?? '')}" placeholder="e.g. Student" />
        <label for="d-kind">Type</label>
        <select id="d-kind"><option value="percent">Percent off</option><option value="amount" ${d?.kind === 'amount' ? 'selected' : ''}>Kroner off</option></select>
        <label for="d-value">How much</label>
        <input id="d-value" inputmode="decimal" autocomplete="off" value="${d ? (d.kind === 'amount' ? krInput(d.value) : String(d.value)) : ''}" />
        <label for="d-applies">On</label>
        <select id="d-applies"><option value="order">The whole order</option><option value="item" ${d?.applies === 'item' ? 'selected' : ''}>One item</option></select>
        <label class="check"><input type="checkbox" id="d-active" ${d === null || d.active ? 'checked' : ''} /> On (cashiers can use it)</label>
        <button class="primary" type="submit" id="d-save">Save discount</button>
        <button class="link" type="button" id="d-cancel">Cancel</button>
        <div class="msg hidden" role="alert"></div>
      </form>`
    const fmsg = box.querySelector('.msg')
    box.querySelector('#d-cancel')!.addEventListener('click', () => { box.innerHTML = '' })
    box.querySelector('form')!.addEventListener('submit', (ev) => {
      ev.preventDefault()
      const kind = box.querySelector<HTMLSelectElement>('#d-kind')!.value as DiscountKind
      const value = parseDiscountValue(kind, box.querySelector<HTMLInputElement>('#d-value')!.value)
      const name = box.querySelector<HTMLInputElement>('#d-name')!.value.trim()
      if (!name) return showMessage(fmsg, 'Give the discount a name.')
      if (value === null) return showMessage(fmsg, kind === 'percent' ? 'A percent discount is 1 to 100.' : 'Type an amount between 0,01 and 10.000 kr.')
      busy(box.querySelector<HTMLButtonElement>('#d-save')!, fmsg, async () => {
        await api.saveDiscount(m.store_id, { id: d?.id ?? null, name, kind, value,
          applies: box.querySelector<HTMLSelectElement>('#d-applies')!.value as 'order' | 'item',
          active: box.querySelector<HTMLInputElement>('#d-active')!.checked })
        await reload()
      })
    })
    box.querySelector<HTMLInputElement>('#d-name')!.focus()
  }

  // ----- Voucher form -----
  function voucherForm(v: VoucherRow | null) {
    const box = root.querySelector('#vform')!
    root.querySelector('#vcard')!.innerHTML = ''
    const locked = v ? 'disabled title="Make a new voucher to change its value"' : ''
    box.innerHTML = `
      <form class="subform" novalidate>
        <h2>${v ? 'Edit voucher' : 'New voucher'}</h2>
        <label for="v-name">Name</label>
        <input id="v-name" maxlength="40" value="${esc(v?.name ?? '')}" placeholder="e.g. Welcome 50" />
        <label for="v-kind">Type</label>
        <select id="v-kind" ${locked}><option value="percent">Percent off</option><option value="amount" ${v?.kind === 'amount' ? 'selected' : ''}>Kroner off</option></select>
        <label for="v-value">How much</label>
        <input id="v-value" inputmode="decimal" autocomplete="off" ${locked} value="${v ? (v.kind === 'amount' ? krInput(v.value) : String(v.value)) : ''}" />
        <label for="v-max">Uses allowed (leave empty for no limit)</label>
        <input id="v-max" inputmode="numeric" autocomplete="off" value="${v?.max_uses ?? ''}" />
        <label for="v-until">Last day it can be used</label>
        <input id="v-until" type="date" value="${esc(v?.valid_until ?? defaultValidUntil(Date.now()))}" />
        <label class="check"><input type="checkbox" id="v-active" ${v === null || v.active ? 'checked' : ''} /> On (can be used)</label>
        <button class="primary" type="submit" id="v-save">${v ? 'Save voucher' : 'Make voucher'}</button>
        <button class="link" type="button" id="v-cancel">Cancel</button>
        <div class="msg hidden" role="alert"></div>
      </form>`
    const fmsg = box.querySelector('.msg')
    box.querySelector('#v-cancel')!.addEventListener('click', () => { box.innerHTML = '' })
    box.querySelector('form')!.addEventListener('submit', (ev) => {
      ev.preventDefault()
      const kind = (v?.kind ?? box.querySelector<HTMLSelectElement>('#v-kind')!.value) as DiscountKind
      const value = v ? v.value : parseDiscountValue(kind, box.querySelector<HTMLInputElement>('#v-value')!.value)
      const name = box.querySelector<HTMLInputElement>('#v-name')!.value.trim()
      const maxText = box.querySelector<HTMLInputElement>('#v-max')!.value.trim()
      const until = box.querySelector<HTMLInputElement>('#v-until')!.value
      if (!name) return showMessage(fmsg, 'Give the voucher a name.')
      if (value === null) return showMessage(fmsg, kind === 'percent' ? 'A percent discount is 1 to 100.' : 'Type an amount between 0,01 and 10.000 kr.')
      if (maxText && !/^[1-9]\d{0,5}$/.test(maxText)) return showMessage(fmsg, 'Uses allowed is a number from 1, or empty for no limit.')
      if (!/^\d{4}-\d{2}-\d{2}$/.test(until)) return showMessage(fmsg, 'Choose the last day the voucher can be used.')
      const draft = { id: v?.id ?? null, name, kind, value, max_uses: maxText ? Number(maxText) : null, valid_until: until,
                      active: box.querySelector<HTMLInputElement>('#v-active')!.checked }
      busy(box.querySelector<HTMLButtonElement>('#v-save')!, fmsg, async () => {
        const r = await api.saveVoucher(m.store_id, draft)
        if (!r.code) return reload()
        await reload()
        await showCard(draft, r.code, 'Voucher made. Print the card now, or later with "Show code".')
      })
    })
    box.querySelector<HTMLInputElement>('#v-name')!.focus()
  }

  async function showCard(v: { name: string; kind: DiscountKind; value: number; valid_until: string }, code: string, note = '') {
    const box = document.querySelector('#office #vcard')
    if (!box) return
    box.innerHTML = `${note ? `<div class="msg ok">${esc(note)}</div>` : ''}
      ${await voucherCardHtml(m.store_name, v, code)}
      <button class="primary" id="v-print">Print voucher</button>`
    box.querySelector('#v-print')!.addEventListener('click', () => printCard(box.querySelector('.voucher-card')!.outerHTML))
    box.scrollIntoView({ behavior: 'smooth' })
  }

  root.querySelector('#d-add')!.addEventListener('click', () => discountForm(null))
  root.querySelectorAll<HTMLButtonElement>('[data-dedit]').forEach((b) =>
    b.addEventListener('click', () => discountForm(discounts.find((d) => d.id === b.dataset.dedit)!)))
  root.querySelector('#v-add')!.addEventListener('click', () => voucherForm(null))
  root.querySelectorAll<HTMLButtonElement>('[data-vedit]').forEach((b) =>
    b.addEventListener('click', () => voucherForm(vouchers.find((v) => v.id === b.dataset.vedit)!)))
  root.querySelectorAll<HTMLButtonElement>('[data-vcode]').forEach((b) => b.addEventListener('click', async () => {
    const v = vouchers.find((x) => x.id === b.dataset.vcode)!
    try { await showCard(v, await api.voucherCode(m.store_id, v.id)) } catch (e) { showMessage(msg, (e as Error).message) }
  }))
}

/** Prints only the voucher card. */
function printCard(html: string) {
  document.getElementById('vprint')?.remove()
  document.body.insertAdjacentHTML('beforeend', `<div id="vprint">${html}</div>`)
  document.body.classList.add('printing-voucher')
  const done = () => { document.body.classList.remove('printing-voucher'); document.getElementById('vprint')?.remove() }
  window.addEventListener('afterprint', done, { once: true })
  window.print()
}
