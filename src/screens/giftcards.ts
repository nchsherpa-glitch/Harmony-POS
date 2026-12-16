import type { Api, GiftCardInfo, GiftCardMove, Membership } from '../api'
import { danishDate, giftCardLabel } from '../giftcard'
import { formatKr } from '../money'
import { businessDay } from '../refund'
import { scanButton } from '../scanner'
import { busy, esc, mount, showMessage } from '../ui'

const KIND: Record<GiftCardMove['kind'], string> = {
  issue: 'Sold (paid)', redeem: 'Paid with', refund: 'Put back (refund)', cancel: 'Put back (order cancelled)',
  void: 'Refunded and emptied', extend: 'Valid-until changed',
}
const PROBLEM: Record<NonNullable<GiftCardInfo['problem']>, string> = {
  not_paid: 'Its order has not been paid', expired: 'Expired', off: 'Switched off', empty: 'No money left',
}
const when = (iso: string) =>
  new Intl.DateTimeFormat('da-DK', { dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(iso))

/** Back office → Gift cards: look a card up by its code (typed or scanned), see its history, switch it off or on, change its date. */
export function giftCardsScreen(api: Api, m: Membership, startCode = '') {
  const root = mount(`
    <div class="card">
      <h1>Gift cards</h1>
      <p class="hint">Type or scan a gift card's code to see what is on it and everything that happened to it.</p>
      <label for="gcode">Gift card code</label>
      <input id="gcode" autocomplete="off" autocapitalize="characters" placeholder="HGC-XXXX-XXXX" maxlength="30" value="${esc(startCode)}" />
      <button class="primary" id="gfind">Look up</button>
      <div class="msg hidden" role="alert"></div>
      <div id="gcard-info"></div>
    </div>`, 'office')
  const input = root.querySelector<HTMLInputElement>('#gcode')!
  const go = root.querySelector<HTMLButtonElement>('#gfind')!
  const msg = root.querySelector('.msg.hidden')
  const info = root.querySelector<HTMLElement>('#gcard-info')!
  scanButton(input, 'HGC')
  input.addEventListener('scanned', () => go.click())
  input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') go.click() })

  const show = (c: GiftCardInfo, note = '') => {
    const today = businessDay(Date.now())
    const max = String(Number(today.slice(0, 4)) + 10) + today.slice(4)
    info.innerHTML = `
      <div class="gift-info">
        <h2>${esc(giftCardLabel(c.last4))}</h2>
        ${note ? `<div class="msg ok">${esc(note)}</div>` : ''}
        <div class="r-line"><span>Value when sold</span><span>${formatKr(c.value_ore)}</span></div>
        <div class="r-line"><span>On the card now</span><b>${formatKr(c.balance_ore)}</b></div>
        <div class="r-line"><span>Valid until</span><span>${esc(danishDate(c.valid_until))}</span></div>
        <div class="r-line"><span>Status</span><span class="onoff ${c.active ? 'on' : 'off'}">${c.active ? 'On' : 'Off'}</span></div>
        ${c.problem ? `<div class="msg error">Can't be used now: ${esc(PROBLEM[c.problem])}.</div>` : ''}
        <h2>History</h2>
        <table class="gift-moves"><tbody>
          ${c.moves.map((x) => `<tr><td>${esc(when(x.created_at))}</td><td>${esc(KIND[x.kind] ?? x.kind)}</td>
            <td>${x.order_no !== null ? `#${x.order_no}${x.business_day ? ` <span class="muted">${esc(x.business_day)}</span>` : ''}` : ''}</td>
            <td class="num">${x.kind === 'extend' ? '' : (x.amount_ore > 0 ? '+' : '−') + formatKr(Math.abs(x.amount_ore))}</td></tr>`).join('')
            || '<tr><td class="muted">Nothing yet.</td></tr>'}
        </tbody></table>
        <div class="row" style="margin-top:12px">
          <button class="secondary" id="gtoggle" style="margin-top:0">${c.active ? 'Switch off' : 'Switch on'}</button>
        </div>
        <label for="guntil">Change valid-until</label>
        <div class="row">
          <input id="guntil" type="date" min="${today}" max="${max}" value="${esc(c.valid_until)}" />
          <button class="secondary" id="gdate" style="margin-top:0">Save date</button>
        </div>
        <div class="msg hidden" id="gmsg" role="alert"></div>
      </div>`
    const gmsg = info.querySelector('#gmsg')
    const save = (btn: HTMLButtonElement, active: boolean, until: string, done: string) => busy(btn, gmsg, async () => {
      await api.setGiftCard(m.store_id, c.card_id, active, until)
      const fresh = await api.findGiftCard(m.store_id, input.value)
      if (fresh) show(fresh, done)
    })
    const toggle = info.querySelector<HTMLButtonElement>('#gtoggle')!
    toggle.addEventListener('click', () => save(toggle, !c.active, c.valid_until, c.active ? 'Switched off.' : 'Switched on.'))
    const dateBtn = info.querySelector<HTMLButtonElement>('#gdate')!
    dateBtn.addEventListener('click', () => {
      const until = info.querySelector<HTMLInputElement>('#guntil')!.value
      if (!/^\d{4}-\d{2}-\d{2}$/.test(until) || until < today || until > max) return showMessage(gmsg, 'Choose a valid-until date from today up to 10 years ahead.')
      void save(dateBtn, c.active, until, 'Valid-until saved.')
    })
  }

  go.addEventListener('click', () => {
    info.innerHTML = ''
    if (!input.value.trim()) return showMessage(msg, 'Type or scan the gift card code.')
    void busy(go, msg, async () => {
      const c = await api.findGiftCard(m.store_id, input.value)
      if (!c) return showMessage(msg, 'That gift card code is not known.')
      show(c)
    })
  })
  if (startCode) go.click()
  else input.focus()
}
