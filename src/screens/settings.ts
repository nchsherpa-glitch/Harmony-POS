import type { Api, Membership } from '../api'
import { busy, esc, mount, showMessage } from '../ui'
import { skeleton } from '../fx'
import { lookSection } from './lookSettings'

/** Owner only (the database checks it too): what prints on receipts, and how the shop's day works. */
export async function settingsScreen(api: Api, m: Membership) {
  const box = mount(skeleton('form'), 'office')
  if (m.role !== 'owner') {
    box.innerHTML = '<div class="card narrow"><p class="msg error">Only the owner can change settings.</p></div>'
    return
  }
  let s
  try { s = await api.getSettings(m.store_id) } catch (e) {
    box.innerHTML = '<div class="card narrow"><div class="msg error"></div></div>'
    return showMessage(box.querySelector('.msg'), (e as Error).message)
  }
  box.innerHTML = `
    <div class="form-page">
      <h1>Settings</h1>
      <p class="hint">The shop's details, tax and business day, and online orders.</p>
      <div class="card settings">
        <h2>Receipt and shop details</h2>
        <p class="hint">Printed on every receipt and report.</p>
        <label for="s-name">Shop name</label><input id="s-name" maxlength="80" value="${esc(m.store_name)}" />
        <label for="s-address">Address</label><textarea id="s-address" rows="2" maxlength="200" placeholder="Street and number&#10;Postcode and town">${esc(s.address ?? '')}</textarea>
        <div class="row">
          <div><label for="s-cvr">CVR number</label><input id="s-cvr" inputmode="numeric" maxlength="11" placeholder="8 digits" value="${esc(s.cvr ?? '')}" /></div>
          <div><label for="s-phone">Phone</label><input id="s-phone" maxlength="30" value="${esc(s.phone ?? '')}" /></div>
        </div>
        <label for="s-header">Extra line under the address (optional)</label><input id="s-header" maxlength="300" value="${esc(s.receipt_header ?? '')}" />
        <label for="s-footer">Receipt footer</label><input id="s-footer" maxlength="300" placeholder="e.g. Tak for besøget!" value="${esc(s.receipt_footer ?? '')}" />
      </div>
      <div class="space"></div>
      <div class="card settings">
        <h2>Tax and business day</h2>
        <p class="hint">These two can only be changed right after closing the day (Z report), before the next sale, so a day is never split.</p>
        <div class="row">
          <div><label for="s-tax">Tax rate (moms) %</label><input id="s-tax" inputmode="decimal" value="${esc(String(s.tax_rate).replace('.', ','))}" /></div>
          <div><label for="s-close">Day ends at</label><input id="s-close" type="time" value="${esc(s.business_day_close)}" /></div>
        </div>
        <p class="muted">Currency ${esc(s.currency ?? 'DKK')} · time zone ${esc(s.timezone ?? 'Europe/Copenhagen')}</p>
        <button class="primary" id="save">Save shop details, tax and day end</button>
        <div class="msg hidden" role="alert" id="s-msg"></div>
      </div>
      <div class="space"></div>
      <div class="card settings">
        <h2>Online orders</h2>
        <p class="hint">The most online orders the kitchen takes for each 15 minutes of pickup time. Pausing and delaying is done on the kitchen screen.</p>
        <div class="row" style="align-items:flex-end">
          <div><label for="s-slot">Online orders per 15 minutes</label><input id="s-slot" type="number" min="1" max="20" step="1" inputmode="numeric" value="${s.online_slot_max}" /></div>
          <div><button class="secondary" id="s-slot-save">Save</button></div>
        </div>
        <div class="msg hidden" role="alert" id="slot-msg"></div>
      </div>
      <div class="space"></div>
      <div id="look-slot"></div>
    </div>`
  lookSection(box.querySelector<HTMLElement>('#look-slot')!, api, m, s)
  const v = (id: string) => box.querySelector<HTMLInputElement | HTMLTextAreaElement>(`#${id}`)!.value
  const msg = box.querySelector('#s-msg')
  const slotBtn = box.querySelector<HTMLButtonElement>('#s-slot-save')!, slotMsg = box.querySelector('#slot-msg')
  slotBtn.addEventListener('click', () => busy(slotBtn, slotMsg, async () => {
    const n = Number(v('s-slot'))
    if (!Number.isInteger(n) || n < 1 || n > 20) throw new Error('Choose 1 to 20 orders.')
    await api.setOnlineSlotMax(m.store_id, n)
    showMessage(slotMsg, `Saved: at most ${n} online orders per 15 minutes.`, 'ok')
  }))
  const btn = box.querySelector<HTMLButtonElement>('#save')!
  btn.addEventListener('click', () => busy(btn, msg, async () => {
    const tax = Number(v('s-tax').trim().replace(',', '.'))
    const cvr = v('s-cvr').replace(/\s/g, '')
    if (!v('s-name').trim()) throw new Error('Type the shop name.')
    if (cvr && !/^\d{8}$/.test(cvr)) throw new Error('A CVR number has 8 digits.')
    if (!v('s-tax').trim() || !Number.isFinite(tax) || tax < 0 || tax > 100) throw new Error('The tax rate must be between 0 and 100.')
    await api.saveSettings(m.store_id, { name: v('s-name'), address: v('s-address'), cvr, phone: v('s-phone'),
      header: v('s-header'), footer: v('s-footer'), tax_rate: tax, day_close: v('s-close') || '04:00' })
    m.store_name = v('s-name').trim()
    showMessage(msg, 'Saved. New receipts will show this.', 'ok')
  }))
}
